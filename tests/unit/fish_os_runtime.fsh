// Unit tests for the pure-Fish OS runtime units:
// - Filesystem (src/runtime/fish/fs_core.fsh & src/runtime/fish/fs.fsh)
// - Sockets (src/runtime/fish/net_core.fsh & src/runtime/fish/net.fsh)
// - Processes, Children & Startup (src/runtime/fish/process_core.fsh & src/runtime/fish/process.fsh)
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, rmSync, statSync } from "std:fs";
import { tmpdir } from "std:os";
import { join, resolve } from "std:path";
import {
  fsh_fish_fs_close,
  fsh_fish_fs_fstat,
  fsh_fish_fs_getcwd,
  fsh_fish_fs_mkdir,
  fsh_fish_fs_open,
  fsh_fish_fs_read,
  fsh_fish_fs_realpath,
  fsh_fish_fs_rename,
  fsh_fish_fs_rmdir,
  fsh_fish_fs_stat,
  fsh_fish_fs_unlink,
  fsh_fish_fs_write,
} from "../../src/runtime/fish/fs.fsh";
import {
  FS_O_RDONLY,
  fsClose,
  fsCwd,
  fsFstat,
  fsMkdir,
  fsOpen,
  fsRead,
  fsReadDir,
  fsReadFile,
  fsRealpath,
  fsRename,
  fsRmdir,
  fsStat,
  fsUnlink,
  fsWrite,
  fsWriteFile,
  pathToCBytes,
} from "../../src/runtime/fish/fs_core.fsh";
import {
  fsh_fish_net_accept,
  fsh_fish_net_bind_ipv4,
  fsh_fish_net_close,
  fsh_fish_net_connect_ipv4,
  fsh_fish_net_listen,
  fsh_fish_net_local_port,
  fsh_fish_net_recv,
  fsh_fish_net_send,
  fsh_fish_net_set_reuseaddr,
  fsh_fish_net_shutdown,
  fsh_fish_net_socket,
} from "../../src/runtime/fish/net.fsh";
import {
  NET_AF_INET,
  NET_SHUT_RDWR,
  NET_SOCK_STREAM,
  netAccept,
  netBindIpv4,
  netClose,
  netConnectIpv4,
  netListen,
  netLocalPort,
  netRecv,
  netSend,
  netSetReuseAddr,
  netShutdown,
  netSocketTcp,
  packSockaddrIn,
  parseIpv4,
  SOCKADDR_IN_SIZE,
  unpackSockaddrIn,
} from "../../src/runtime/fish/net_core.fsh";
import {
  fsh_fish_proc_arg,
  fsh_fish_proc_argc,
  fsh_fish_proc_chdir,
  fsh_fish_proc_getcwd,
  fsh_fish_proc_getenv,
  fsh_fish_proc_init_args,
  fsh_fish_proc_kill,
  fsh_fish_proc_pid,
  fsh_fish_proc_ppid,
  fsh_fish_proc_setenv,
  fsh_fish_proc_spawn_raw,
  fsh_fish_proc_unsetenv,
  fsh_fish_proc_waitpid,
} from "../../src/runtime/fish/process.fsh";
import {
  decodeWaitStatus,
  procArgAt,
  procArgc,
  procArgs,
  procGetcwd,
  procGetenv,
  procInitArgs,
  procPid,
  procPpid,
  procSetenv,
  procSpawnCapture,
  procUnsetenv,
} from "../../src/runtime/fish/process_core.fsh";
import {
  isKnownRuntimeUnit,
  parseRuntimeUnitFlags,
  resolveRuntimeUnitBackend,
} from "../../src/runtime_units.fsh";

declare function pipe(fds: MutPtr<i32>): i32;

// ============================================================================
// 1. Filesystem Operations
// ============================================================================

test("1a. Real filesystem lifecycle: mkdir, write, read, stat, fstat, rename, readdir, realpath, unlink, rmdir", () => {
  const baseDir = join(tmpdir(), `fish-os-fs-${String(process.pid)}`);
  const fileA = join(baseDir, "alpha.txt");
  const fileB = join(baseDir, "beta.txt");
  const payloadStr = "hello pure-fish posix fs\n";
  const payload = new TextEncoder().encode(payloadStr);

  // Clean up any leftover directory from an interrupted previous run.
  if (existsSync(baseDir)) {
    try {
      rmSync(baseDir, { recursive: true, force: true });
    } catch (_e) {}
  }

  try {
    assert(fsMkdir(baseDir, 0o755), "fsMkdir must create temp directory");
    const dirStat = fsStat(baseDir);
    assert(dirStat !== undefined, "fsStat(baseDir) must succeed");
    assert(dirStat!.isDir && !dirStat!.isFile, "baseDir must be a directory");

    // Write and read file.
    assert(fsWriteFile(fileA, payload, 0o644), "fsWriteFile must succeed");
    const readBack = fsReadFile(fileA);
    assert(readBack !== undefined, "fsReadFile must succeed");
    assert(
      new TextDecoder().decode(readBack!) === payloadStr,
      "fsReadFile contents must match written bytes",
    );

    // stat and fstat must agree on size and type.
    const stPath = fsStat(fileA);
    assert(stPath !== undefined, "fsStat(fileA) must succeed");
    assert(stPath!.isFile && !stPath!.isDir, "fileA must be a regular file");
    assert(
      stPath!.size === (payload.length as i64),
      `expected size ${String(payload.length)}, got ${String(stPath!.size)}`,
    );
    assert(stPath!.mtimeSec > 0, "mtimeSec must be > 0");

    const fd = fsOpen(fileA, FS_O_RDONLY, 0);
    assert(fd >= 0, "fsOpen(fileA, RDONLY) must succeed");
    try {
      const stFd = fsFstat(fd);
      assert(stFd !== undefined, "fsFstat must succeed");
      assert(stFd!.size === stPath!.size, "fstat size must match stat size");
      assert(stFd!.ino === stPath!.ino, "fstat inode must match stat inode");
    } finally {
      assert(fsClose(fd) === 0, "fsClose must return 0");
    }

    // Rename alpha.txt -> beta.txt and verify via readdir.
    assert(fsRename(fileA, fileB), "fsRename must succeed");
    assert(fsStat(fileA) === undefined, "old path must not exist after rename");
    assert(fsStat(fileB) !== undefined, "new path must exist after rename");

    const entries = fsReadDir(baseDir);
    assert(entries !== undefined, "fsReadDir must succeed");
    assert(
      entries!.length === 1 && entries![0]!.name === "beta.txt",
      "fsReadDir must list only beta.txt",
    );

    // realpath and getcwd.
    const resolved = fsRealpath(fileB);
    assert(
      resolved !== undefined && resolved!.endsWith("beta.txt"),
      "fsRealpath must resolve beta.txt",
    );
    const cwd = fsCwd();
    assert(cwd !== undefined && cwd!.length > 0, "fsCwd must return non-empty path");

    // Unlink file and rmdir directory.
    assert(fsUnlink(fileB), "fsUnlink must remove beta.txt");
    assert(fsRmdir(baseDir), "fsRmdir must remove empty baseDir");
    assert(fsStat(baseDir) === undefined, "baseDir must not exist after rmdir");

    // Invalid paths must be rejected safely.
    assert(pathToCBytes("") === undefined, "empty path must be rejected");
    assert(pathToCBytes("abc\0def") === undefined, "embedded NUL must be rejected");
    assert(fsStat("/nonexistent/fish_path_1344") === undefined, "missing path returns undefined");
  } finally {
    if (existsSync(baseDir)) {
      try {
        rmSync(baseDir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

// ============================================================================
// 2. Loopback TCP Sockets
// ============================================================================

test("2a. Loopback TCP server + client on 127.0.0.1:0 with getsockname, send, recv, shutdown, close", () => {
  // Verify sockaddr_in packing/unpacking and IPv4 parsing first.
  const parsedIp = parseIpv4("127.0.0.1");
  assert(
    parsedIp !== undefined &&
      parsedIp![0]! === (127 as u8) &&
      parsedIp![1]! === (0 as u8) &&
      parsedIp![2]! === (0 as u8) &&
      parsedIp![3]! === (1 as u8),
    "parseIpv4('127.0.0.1') must parse",
  );
  assert(parseIpv4("999.0.0.1") === undefined, "out-of-range octet rejected");
  assert(parseIpv4("127.0.1") === undefined, "short IPv4 rejected");

  let sa: u8[] = new Array<u8>(SOCKADDR_IN_SIZE).fill(0 as u8);
  packSockaddrIn(sa, 127 as u8, 0 as u8, 0 as u8, 1 as u8, 8080 as u16);
  const info = unpackSockaddrIn(sa);
  assert(info.family === (NET_AF_INET as u16), "sockaddr_in family must be AF_INET");
  assert(info.port === (8080 as u16), "sockaddr_in port must be 8080");
  assert(info.ip0 === (127 as u8) && info.ip3 === (1 as u8), "sockaddr_in IP must be 127.0.0.1");

  let serverFd: i32 = -1;
  let clientFd: i32 = -1;
  let acceptedFd: i32 = -1;
  try {
    serverFd = netSocketTcp();
    assert(serverFd >= 0, "netSocketTcp() for server must succeed");
    assert(netSetReuseAddr(serverFd, true), "SO_REUSEADDR must succeed");
    assert(netBindIpv4(serverFd, "127.0.0.1", 0 as u16), "bind(127.0.0.1:0) must succeed");
    assert(netListen(serverFd, 8), "listen() must succeed");

    const port = netLocalPort(serverFd);
    assert(port > 0 && port <= 65535, `expected ephemeral port, got ${String(port)}`);

    clientFd = netSocketTcp();
    assert(clientFd >= 0, "netSocketTcp() for client must succeed");
    assert(
      netConnectIpv4(clientFd, "127.0.0.1", port as u16),
      "connect() to loopback server must succeed",
    );

    acceptedFd = netAccept(serverFd);
    assert(acceptedFd >= 0, "accept() must return connected client fd");

    // Client -> Server.
    const msg = new TextEncoder().encode("ping-fish-net");
    const sent = netSend(clientFd, msg, 0, msg.length);
    assert(sent === (msg.length as i64), "client netSend must send all bytes");

    let srvBuf: u8[] = new Array<u8>(64).fill(0 as u8);
    const gotSrv = netRecv(acceptedFd, srvBuf, 64);
    assert(gotSrv === (msg.length as i64), "server netRecv must receive all bytes");
    assert(
      new TextDecoder().decode(srvBuf.slice(0, gotSrv)) === "ping-fish-net",
      "server received payload must match",
    );

    // Server -> Client echo.
    const reply = new TextEncoder().encode("pong-fish-net");
    const sentReply = netSend(acceptedFd, reply, 0, reply.length);
    assert(sentReply === (reply.length as i64), "server netSend must send all bytes");

    let cliBuf: u8[] = new Array<u8>(64).fill(0 as u8);
    const gotCli = netRecv(clientFd, cliBuf, 64);
    assert(gotCli === (reply.length as i64), "client netRecv must receive reply");
    assert(
      new TextDecoder().decode(cliBuf.slice(0, gotCli)) === "pong-fish-net",
      "client received reply must match",
    );

    assert(netShutdown(clientFd, NET_SHUT_RDWR), "netShutdown must succeed");
  } finally {
    if (acceptedFd >= 0) netClose(acceptedFd);
    if (clientFd >= 0) netClose(clientFd);
    if (serverFd >= 0) netClose(serverFd);
  }
});

// ============================================================================
// 3. Process, Environment, Startup Args, and Child Spawn (@noalloc post-fork)
// ============================================================================

test("3a. Process pid/ppid, env get/set/unset, getcwd, and startup argv parsing", () => {
  assert(procPid() > 0, "procPid must be > 0");
  assert(procPpid() > 0, "procPpid must be > 0");
  const cwd = procGetcwd();
  assert(cwd !== undefined && cwd!.length > 0, "procGetcwd must return non-empty path");

  const key = `FISH_OS_RT_TEST_${String(process.pid)}`;
  try {
    assert(procGetenv(key) === undefined, "fresh env var must be undefined");
    assert(procSetenv(key, "value-1", true), "procSetenv must succeed");
    assert(procGetenv(key) === "value-1", "procGetenv must return set value");
    assert(procSetenv(key, "value-2", false), "procSetenv(overwrite=false) must succeed");
    assert(procGetenv(key) === "value-1", "overwrite=false must preserve value-1");
    assert(procSetenv(key, "value-3", true), "procSetenv(overwrite=true) must succeed");
    assert(procGetenv(key) === "value-3", "overwrite=true must update to value-3");
    assert(procUnsetenv(key), "procUnsetenv must succeed");
    assert(procGetenv(key) === undefined, "unset env var must be undefined");
    assert(!procSetenv("BAD=NAME", "x", true), "env name with '=' must be rejected");
  } finally {
    procUnsetenv(key);
  }

  // Startup argv parsing (start.c equivalent).
  const a0 = pathToCBytes("fish-prog")!;
  const a1 = pathToCBytes("--flag")!;
  const a2 = pathToCBytes("hello")!;
  let rawArgv: Ptr<u8>[] = [
    ptrOf(a0[0]),
    ptrOf(a1[0]),
    ptrOf(a2[0]),
    unsafe { nullPtr<u8>() as Ptr<u8> },
  ];
  const count = procInitArgs(3, ptrOf(rawArgv[0]));
  assert(count === 3, `expected procInitArgs=3, got ${String(count)}`);
  assert(procArgc() === 3, "procArgc must be 3");
  assert(procArgAt(0) === "fish-prog", "arg[0] must match");
  assert(procArgAt(1) === "--flag", "arg[1] must match");
  assert(procArgAt(2) === "hello", "arg[2] must match");
  assert(procArgAt(3) === undefined, "out-of-bounds arg must be undefined");
  assert(procArgAt(-1) === undefined, "negative index arg must be undefined");
  const all = procArgs();
  assert(all.length === 3 && all[2]! === "hello", "procArgs must clone all entries");

  // Wait status decoding.
  const ex = decodeWaitStatus(123, 42 << 8);
  assert(ex.exited && ex.exitCode === 42 && ex.signal === 0, "decode exited(42)");
  const sg = decodeWaitStatus(124, 9);
  assert(!sg.exited && sg.exitCode === -1 && sg.signal === 9, "decode signaled(9)");
});

test("3b. Child spawn via fork + async-signal-safe dup2/execve/_exit + waitpid (stdout, stderr, env, exit 127)", () => {
  // Capture stdout, stderr, and custom env variable from real child process.
  const res = procSpawnCapture(
    "/bin/sh",
    ["/bin/sh", "-c", "printf 'out:%s' \"$FISH_CHILD_ENV\" && printf 'err:ok' >&2"],
    ["FISH_CHILD_ENV=fish1344"],
  );
  assert(res !== undefined, "procSpawnCapture must succeed");
  assert(res!.pid > 0, "child pid must be > 0");
  assert(res!.exited, "child must exit normally");
  assert(res!.exitCode === 0, `expected exitCode 0, got ${String(res!.exitCode)}`);
  assert(res!.signal === 0, "child signal must be 0");
  assert(
    new TextDecoder().decode(res!.stdout) === "out:fish1344",
    `unexpected stdout: ${new TextDecoder().decode(res!.stdout)}`,
  );
  assert(
    new TextDecoder().decode(res!.stderr) === "err:ok",
    `unexpected stderr: ${new TextDecoder().decode(res!.stderr)}`,
  );

  // Non-zero exit code propagation.
  const nonZero = procSpawnCapture("/bin/sh", ["/bin/sh", "-c", "exit 7"], []);
  assert(nonZero !== undefined && nonZero!.exited && nonZero!.exitCode === 7, "expected exitCode 7");

  // Non-existent binary must cleanly _exit(127) in the post-fork child.
  const missing = procSpawnCapture(
    "/nonexistent/fish_missing_binary_1344",
    ["/nonexistent/fish_missing_binary_1344"],
    [],
  );
  assert(missing !== undefined, "procSpawnCapture on missing binary must still fork/wait");
  assert(missing!.exited, "missing binary child must exit via _exit(127)");
  assert(
    missing!.exitCode === 127,
    `expected exitCode 127 for missing binary, got ${String(missing!.exitCode)}`,
  );
});

test("3c. Regression: stdoutFd === stderrFd (2>&1) merged redirection and >128KB stderr without deadlock", () => {
  // (a) Shared stdoutFd === stderrFd redirection (2>&1) via fsh_fish_proc_spawn_raw.
  let mergedPipe: i32[] = [-1, -1];
  assert(unsafe { pipe(mutPtrOf(mergedPipe[0])) } === 0, "pipe() for merged 2>&1 must succeed");
  const rfd = mergedPipe[0]!;
  const wfd = mergedPipe[1]!;
  try {
    const sh = pathToCBytes("/bin/sh")!;
    const flag = pathToCBytes("-c")!;
    const cmd = pathToCBytes("printf 'OUT1;' && printf 'ERR2;' >&2 && printf 'OUT3'")!;
    let argv: Ptr<u8>[] = [
      ptrOf(sh[0]),
      ptrOf(flag[0]),
      ptrOf(cmd[0]),
      unsafe { nullPtr<u8>() as Ptr<u8> },
    ];
    let envp: Ptr<u8>[] = [unsafe { nullPtr<u8>() as Ptr<u8> }];
    const nullU8 = unsafe { nullPtr<u8>() as Ptr<u8> };
    const pid = fsh_fish_proc_spawn_raw(
      ptrOf(sh[0]),
      ptrOf(argv[0]),
      ptrOf(envp[0]),
      nullU8,
      -1,
      wfd,
      wfd,
    );
    assert(pid > 0, "fsh_fish_proc_spawn_raw with shared stdoutFd === stderrFd must succeed");
    assert(fsClose(wfd) === 0, "parent close of write end must succeed");
    let merged: u8[] = [];
    let chunk: u8[] = new Array<u8>(256).fill(0 as u8);
    while (true) {
      const n = fsRead(rfd, chunk, 256);
      if (n <= 0) break;
      for (let i: usize = 0; i < (n as usize); i += 1) merged.push(chunk[i]!);
    }
    let exitCodeBuf: i32[] = [-1];
    let sigBuf: i32[] = [-1];
    const waited = fsh_fish_proc_waitpid(
      pid,
      mutPtrOf(exitCodeBuf[0]),
      mutPtrOf(sigBuf[0]),
      0,
    );
    assert(waited === pid, "waitpid must reap merged-fd child");
    assert(exitCodeBuf[0]! === 0 && sigBuf[0]! === 0, "merged-fd child must exit 0");
    const text = new TextDecoder().decode(merged);
    assert(
      text === "OUT1;ERR2;OUT3",
      `expected merged output 'OUT1;ERR2;OUT3', got '${text}'`,
    );
  } finally {
    fsClose(rfd);
  }

  // (b) Child writing > 128KB to stderr BEFORE writing to stdout (must not deadlock).
  const bigRes = procSpawnCapture(
    "/bin/sh",
    [
      "/bin/sh",
      "-c",
      "dd if=/dev/zero bs=1024 count=160 2>/dev/null | tr '\\0' 'E' >&2 && printf 'DONE-OUT'",
    ],
    [],
  );
  assert(bigRes !== undefined, "procSpawnCapture with >128KB stderr must succeed");
  assert(bigRes!.exited && bigRes!.exitCode === 0, "big-stderr child must exit 0");
  assert(
    bigRes!.stderr.length === 160 * 1024,
    `expected 163840 bytes on stderr, got ${String(bigRes!.stderr.length)}`,
  );
  assert(
    new TextDecoder().decode(bigRes!.stdout) === "DONE-OUT",
    "stdout after >128KB stderr must arrive intact",
  );

  // (c) fsRead/fsWrite/netRecv/netSend: fd = -1 returns -1, empty buffer returns 0.
  let emptyBuf: u8[] = [];
  let nonEmptyBuf: u8[] = [1 as u8, 2 as u8];
  assert(fsRead(-1, nonEmptyBuf, 2) === -1, "fsRead(-1) must return -1");
  assert(fsWrite(-1, nonEmptyBuf, 0, 2) === -1, "fsWrite(-1) must return -1");
  assert(netRecv(-1, nonEmptyBuf, 2) === -1, "netRecv(-1) must return -1");
  assert(netSend(-1, nonEmptyBuf, 0, 2) === -1, "netSend(-1) must return -1");
  assert(fsRead(0, emptyBuf, 16) === 0, "fsRead(emptyBuf) must return 0");
  assert(fsWrite(1, emptyBuf, 0, 16) === 0, "fsWrite(emptyBuf) must return 0");
  assert(netRecv(0, emptyBuf, 16) === 0, "netRecv(emptyBuf) must return 0");
  assert(netSend(1, emptyBuf, 0, 16) === 0, "netSend(emptyBuf) must return 0");
});

// ============================================================================
// 4. Flat C-ABI Bounds/Null Safety and Valid Smoke Calls
// ============================================================================

test("4a. C-ABI null-pointer, invalid-handle, and bounds checks across fs, net, and process", () => {
  const nullU8 = unsafe { nullPtr<u8>() as Ptr<u8> };
  const nullMutU8 = unsafe { nullPtr<u8>() as MutPtr<u8> };
  const nullMutI64 = unsafe { nullPtr<i64>() as MutPtr<i64> };
  const nullMutU32 = unsafe { nullPtr<u32>() as MutPtr<u32> };
  const nullMutI32 = unsafe { nullPtr<i32>() as MutPtr<i32> };
  const nullArgv = unsafe { nullPtr<Ptr<u8>>() as Ptr<Ptr<u8>> };

  // fs C-ABI guards.
  assert(fsh_fish_fs_open(nullU8, FS_O_RDONLY, 0) === -1, "fs_open(null) -> -1");
  assert(fsh_fish_fs_read(-1, nullMutU8, 16) === -1, "fs_read(-1) -> -1");
  assert(fsh_fish_fs_read(0, nullMutU8, 16) === -1, "fs_read(null) -> -1");
  assert(fsh_fish_fs_write(-1, nullU8, 16) === -1, "fs_write(-1) -> -1");
  assert(fsh_fish_fs_write(1, nullU8, 16) === -1, "fs_write(null) -> -1");
  assert(fsh_fish_fs_close(-1) === -1, "fs_close(-1) -> -1");
  assert(fsh_fish_fs_stat(nullU8, nullMutI64, nullMutU32, nullMutI64) === -1, "fs_stat(null) -> -1");
  assert(fsh_fish_fs_fstat(-1, nullMutI64, nullMutU32, nullMutI64) === -1, "fs_fstat(-1) -> -1");
  assert(fsh_fish_fs_mkdir(nullU8, 0o755) === -1, "fs_mkdir(null) -> -1");
  assert(fsh_fish_fs_unlink(nullU8) === -1, "fs_unlink(null) -> -1");
  assert(fsh_fish_fs_rmdir(nullU8) === -1, "fs_rmdir(null) -> -1");
  assert(fsh_fish_fs_rename(nullU8, nullU8) === -1, "fs_rename(null) -> -1");
  assert(fsh_fish_fs_realpath(nullU8, nullMutU8, 64) === -1, "fs_realpath(null) -> -1");
  assert(fsh_fish_fs_getcwd(nullMutU8, 64) === -1, "fs_getcwd(null) -> -1");
  let cwdBuf: u8[] = new Array<u8>(4096).fill(0 as u8);
  assert(fsh_fish_fs_getcwd(mutPtrOf(cwdBuf[0]), 4096) > 0, "fs_getcwd(valid) > 0");

  // net C-ABI guards.
  assert(fsh_fish_net_socket(-1, NET_SOCK_STREAM, 0) === -1, "net_socket(-1) -> -1");
  assert(fsh_fish_net_set_reuseaddr(-1, 1) === -1, "net_set_reuseaddr(-1) -> -1");
  assert(fsh_fish_net_bind_ipv4(-1, 0x7f000001 as u32, 0 as u16) === -1, "net_bind(-1) -> -1");
  assert(fsh_fish_net_listen(-1, 8) === -1, "net_listen(-1) -> -1");
  assert(fsh_fish_net_local_port(-1) === -1, "net_local_port(-1) -> -1");
  assert(fsh_fish_net_accept(-1) === -1, "net_accept(-1) -> -1");
  assert(fsh_fish_net_connect_ipv4(-1, 0x7f000001 as u32, 80 as u16) === -1, "net_connect(-1) -> -1");
  assert(fsh_fish_net_send(-1, nullU8, 8, 0) === -1, "net_send(-1) -> -1");
  assert(fsh_fish_net_recv(-1, nullMutU8, 8, 0) === -1, "net_recv(-1) -> -1");
  assert(fsh_fish_net_shutdown(-1, 0) === -1, "net_shutdown(-1) -> -1");
  assert(fsh_fish_net_close(-1) === -1, "net_close(-1) -> -1");
  const sock = fsh_fish_net_socket(NET_AF_INET, NET_SOCK_STREAM, 0);
  assert(sock >= 0, "fsh_fish_net_socket(AF_INET, SOCK_STREAM, 0) must succeed");
  assert(fsh_fish_net_close(sock) === 0, "fsh_fish_net_close(sock) must succeed");

  // process C-ABI guards.
  assert(fsh_fish_proc_pid() > 0, "fsh_fish_proc_pid() > 0");
  assert(fsh_fish_proc_ppid() > 0, "fsh_fish_proc_ppid() > 0");
  assert(fsh_fish_proc_getenv(nullU8, nullMutU8, 64) === -1, "proc_getenv(null) -> -1");
  assert(fsh_fish_proc_setenv(nullU8, nullU8, 1) === -1, "proc_setenv(null) -> -1");
  assert(fsh_fish_proc_unsetenv(nullU8) === -1, "proc_unsetenv(null) -> -1");
  assert(fsh_fish_proc_getcwd(nullMutU8, 64) === -1, "proc_getcwd(null) -> -1");
  assert(fsh_fish_proc_chdir(nullU8) === -1, "proc_chdir(null) -> -1");
  assert(fsh_fish_proc_init_args(-1, nullArgv) === -1, "proc_init_args(-1) -> -1");
  assert(fsh_fish_proc_init_args(2, nullArgv) === -1, "proc_init_args(2, null) -> -1");
  assert(fsh_fish_proc_arg(-1, nullMutU8, 64) === -1, "proc_arg(-1) -> -1");
  assert(fsh_fish_proc_argc() >= 0, "proc_argc() >= 0");
  assert(
    fsh_fish_proc_spawn_raw(nullU8, nullArgv, nullArgv, nullU8, -1, -1, -1) === -1,
    "proc_spawn_raw(null) -> -1",
  );
  assert(fsh_fish_proc_waitpid(0, nullMutI32, nullMutI32, 0) === -1, "proc_waitpid(0) -> -1");
  assert(fsh_fish_proc_kill(-1, 0) === -1, "proc_kill(-1) -> -1");
});

// ============================================================================
// 5. Runtime Unit Registration & Standalone Object Compilation
// ============================================================================

test("5a. --runtime-unit fs=fish,net=fish,process=fish parses cleanly while defaulting to c", () => {
  const repoRoot = resolve(import.meta.dir, "../..");
  for (const unit of ["fs", "net", "process"]) {
    assert(isKnownRuntimeUnit(unit), `${unit} must be registered in RUNTIME_UNITS`);
    assert(
      resolveRuntimeUnitBackend(unit, []) === "c",
      `${unit} must default to c`,
    );
  }
  const parsed = parseRuntimeUnitFlags(["fs=fish,net=fish,process=fish"], {
    sourceRoot: repoRoot,
  });
  assert(parsed.ok, "parseRuntimeUnitFlags(['fs=fish,net=fish,process=fish']) must succeed");
  if (!parsed.ok) return;
  assert(resolveRuntimeUnitBackend("fs", parsed.overrides) === "fish", "fs -> fish");
  assert(resolveRuntimeUnitBackend("net", parsed.overrides) === "fish", "net -> fish");
  assert(resolveRuntimeUnitBackend("process", parsed.overrides) === "fish", "process -> fish");
});

test(
  "5b. fs.fsh, net.fsh, and process.fsh compile cleanly with --lib --runtime-unit-obj --emit-obj",
  () => {
    const repoRoot = resolve(import.meta.dir, "../..");
    const fishc = process.env.FISHC ?? join(repoRoot, "build/fishc");
    const tmpDir = join(tmpdir(), `fish-os-rt-obj-${String(process.pid)}`);
    const units = ["fs", "net", "process"];
    try {
      mkdirSync(tmpDir, { recursive: true });
      for (const unit of units) {
        const srcPath = join(repoRoot, `src/runtime/fish/${unit}.fsh`);
        const objPath = join(tmpDir, `runtime-fish-${unit}.o`);
        const res = spawnSync(fishc, [
          "build",
          "--lib",
          "--runtime-unit-obj",
          "--emit-obj",
          srcPath,
          "-o",
          objPath,
        ]);
        assert(
          res.status === 0,
          `${unit}.fsh --emit-obj failed (${String(res.status ?? -1)}):\n${new TextDecoder().decode(res.stderr)}`,
        );
        assert(existsSync(objPath), `${unit} object file must exist`);
        assert(statSync(objPath).size > 0, `${unit} object file must be non-empty`);
      }
    } catch (e) {
      assert(false, `runtime-unit-obj compilation threw: ${e.message}`);
    } finally {
      try {
        rmSync(tmpDir, { recursive: true, force: true });
      } catch (_e) {}
    }
  },
  { timeout: 180_000 },
);
