// Pure-Fish POSIX process, startup argv, and child-spawning runtime core.
//
// Child spawning prepares every C-string array (argv, envp, optional cwd) and
// every pipe descriptor in the parent BEFORE calling `fork()`. The code executed
// in the child between `fork()` and `execve()`/`_exit(127)` is isolated in
// `childPostForkExec` and performs zero heap allocations, acquires zero locks,
// and invokes only async-signal-safe POSIX syscalls.

declare function getpid(): i32;
declare function getppid(): i32;
declare function getenv(name: Ptr<u8>): Ptr<u8>;
declare function setenv(name: Ptr<u8>, value: Ptr<u8>, overwrite: i32): i32;
declare function unsetenv(name: Ptr<u8>): i32;
declare function getcwd(buf: MutPtr<u8>, size: usize): Ptr<u8>;
declare function chdir(path: Ptr<u8>): i32;
declare function exit(status: i32): void;
declare function _exit(status: i32): void;
declare function pipe(fds: MutPtr<i32>): i32;
declare function fork(): i32;
declare function dup2(oldfd: i32, newfd: i32): i32;
declare function close(fd: i32): i32;
declare function execve(
  path: Ptr<u8>,
  argv: Ptr<Ptr<u8>>,
  envp: Ptr<Ptr<u8>>,
): i32;
declare function waitpid(pid: i32, status: MutPtr<i32>, options: i32): i32;
declare function kill(pid: i32, sig: i32): i32;
declare function read(fd: i32, buf: MutPtr<u8>, count: i64): i64;
declare function fcntl(fd: i32, cmd: i32, ...args: CVarArgs): i32;

// ============================================================================
// Constants and Types
// ============================================================================

export const PROC_PATH_MAX: usize = 4096;
export const PROC_MAX_ARGC: i32 = 16384;
export const PROC_MAX_ARG_BYTES: usize = 131072;
export const PROC_WNOHANG: i32 = 1;

const F_GETFD: i32 = 1;
const F_SETFD: i32 = 2;
const FD_CLOEXEC: i32 = 1;

export type WaitResult = {
  pid: i32;
  exited: boolean;
  exitCode: i32;
  signal: i32;
};

export type ChildCaptureResult = {
  pid: i32;
  exited: boolean;
  exitCode: i32;
  signal: i32;
  stdout: u8[];
  stderr: u8[];
};

// ============================================================================
// Internal Helpers
// ============================================================================

function toCBytes(s: string, allowEmpty: boolean): u8[] | undefined {
  if (!allowEmpty && s.length === 0) return undefined;
  const encoded = new TextEncoder().encode(s);
  for (let i: usize = 0; i < encoded.length; i += 1) {
    if (encoded[i]! === (0 as u8)) return undefined;
  }
  let out: u8[] = new Array<u8>(encoded.length + 1).fill(0 as u8);
  for (let i: usize = 0; i < encoded.length; i += 1) {
    out[i] = encoded[i]!;
  }
  out[encoded.length] = 0 as u8;
  return out;
}

function readCString(p: Ptr<u8>, maxLen: usize): string {
  let bytes: u8[] = [];
  for (let i: usize = 0; i < maxLen; i += 1) {
    const b = unsafe { p.offset(i as i64).read() };
    if (b === (0 as u8)) break;
    bytes.push(b);
  }
  return new TextDecoder().decode(bytes);
}

function cStrLen(p: Ptr<u8>, maxLen: usize): usize {
  let n: usize = 0;
  while (n < maxLen) {
    const b = unsafe { p.offset(n as i64).read() };
    if (b === (0 as u8)) break;
    n += 1;
  }
  return n;
}

function setFdCloexec(fd: i32): void {
  if (fd < 0) return;
  const flags = unsafe { fcntl(fd, F_GETFD) };
  if (flags >= 0) {
    unsafe { fcntl(fd, F_SETFD, flags | FD_CLOEXEC); }
  }
}

export function decodeWaitStatus(pid: i32, rawStatus: i32): WaitResult {
  const termSig = rawStatus & 0x7f;
  const exited = termSig === 0;
  const exitCode = exited ? ((rawStatus >> 8) & 0xff) : -1;
  const signal = termSig !== 0 && termSig !== 0x7f ? termSig : 0;
  return { pid, exited, exitCode, signal };
}

// ============================================================================
// Startup argv Storage (start.c equivalent)
// ============================================================================

type StartupArgsState = {
  args: string[];
};

const gStartupArgs = lazy(
  () =>
    new Lock<StartupArgsState>({
      args: [],
    }),
);

export function procInitArgs(argc: i32, argv: Ptr<Ptr<u8>>): i32 {
  if (argc < 0 || argc > PROC_MAX_ARGC) return -1;
  if (argc > 0 && unsafe { argv.isNull() }) return -1;
  let parsed: string[] = [];
  for (let i: i32 = 0; i < argc; i += 1) {
    const item = unsafe { argv.offset(i as i64).read() };
    if (unsafe { item.isNull() }) {
      parsed.push("");
    } else {
      parsed.push(readCString(item, PROC_MAX_ARG_BYTES));
    }
  }
  const count = parsed.length as i32;
  gStartupArgs.update((st: Mut<StartupArgsState>) => {
    st.args = parsed;
  });
  return count;
}

export function procArgc(): i64 {
  return gStartupArgs.update((st: Mut<StartupArgsState>) => st.args.length as i64);
}

export function procArgAt(index: i64): string | undefined {
  if (index < 0) return undefined;
  return gStartupArgs.update((st: Mut<StartupArgsState>): string | undefined => {
    const idx = index as usize;
    if (idx >= st.args.length) return undefined;
    return st.args[idx]!.clone();
  });
}

export function procArgs(): string[] {
  return gStartupArgs.update((st: Mut<StartupArgsState>): string[] => {
    let copy: string[] = [];
    for (let i: usize = 0; i < st.args.length; i += 1) {
      copy.push(st.args[i]!.clone());
    }
    return copy;
  });
}

// ============================================================================
// Process Identity, Environment, Working Directory, and Exit
// ============================================================================

export function procPid(): i32 {
  return unsafe { getpid() };
}

export function procPpid(): i32 {
  return unsafe { getppid() };
}

export function procGetenv(name: string): string | undefined {
  const cname = toCBytes(name, false);
  if (cname === undefined) return undefined;
  const val = unsafe { getenv(ptrOf(cname![0])) };
  if (unsafe { val.isNull() }) return undefined;
  return readCString(val, PROC_MAX_ARG_BYTES);
}

export function procSetenv(
  name: string,
  value: string,
  overwrite: boolean = true,
): boolean {
  if (name.includes("=")) return false;
  const cname = toCBytes(name, false);
  const cval = toCBytes(value, true);
  if (cname === undefined || cval === undefined) return false;
  return (
    unsafe { setenv(ptrOf(cname![0]), ptrOf(cval![0]), overwrite ? 1 : 0) } ===
    0
  );
}

export function procUnsetenv(name: string): boolean {
  if (name.includes("=")) return false;
  const cname = toCBytes(name, false);
  if (cname === undefined) return false;
  return unsafe { unsetenv(ptrOf(cname![0])) } === 0;
}

export function procGetcwd(): string | undefined {
  let buf: u8[] = new Array<u8>(PROC_PATH_MAX).fill(0 as u8);
  const res = unsafe { getcwd(mutPtrOf(buf[0]), PROC_PATH_MAX) };
  if (unsafe { res.isNull() }) return undefined;
  return readCString(res, PROC_PATH_MAX);
}

export function procChdir(path: string): boolean {
  const cpath = toCBytes(path, false);
  if (cpath === undefined) return false;
  return unsafe { chdir(ptrOf(cpath![0])) } === 0;
}

export function procExit(status: i32): void {
  unsafe { exit(status); }
}

export function procKill(pid: i32, sig: i32): i32 {
  if (pid <= 0 || sig < 0) return -1;
  return unsafe { kill(pid, sig) };
}

export function procWaitpid(pid: i32, options: i32 = 0): WaitResult | undefined {
  if (pid <= 0 && pid !== -1) return undefined;
  let statusBuf: i32[] = [0];
  const r = unsafe { waitpid(pid, mutPtrOf(statusBuf[0]), options) };
  if (r < 0) return undefined;
  if (r === 0) {
    return { pid: 0, exited: false, exitCode: -1, signal: 0 };
  }
  return decodeWaitStatus(r, statusBuf[0]!);
}

// ============================================================================
// Async-Signal-Safe Post-Fork Child Execution (@noalloc)
// ============================================================================

// Strictly async-signal-safe helper invoked ONLY in the child immediately after
// `fork()`. Uses only raw pointer/integer operations and async-signal-safe
// POSIX syscalls (`close`, `dup2`, `chdir`, `execve`, `_exit`), with zero heap
// allocations and zero locks.
function childPostForkExec(
  execPath: Ptr<u8>,
  argvPtr: Ptr<Ptr<u8>>,
  envpPtr: Ptr<Ptr<u8>>,
  cwdPtr: Ptr<u8>,
  stdinFd: i32,
  stdoutFd: i32,
  stderrFd: i32,
  closeFd0: i32,
  closeFd1: i32,
  closeFd2: i32,
): void {
  unsafe {
    if (closeFd0 >= 0) close(closeFd0);
    if (closeFd1 >= 0) close(closeFd1);
    if (closeFd2 >= 0) close(closeFd2);
    if (stdinFd >= 0) {
      if (stdinFd !== 0) {
        if (dup2(stdinFd, 0) < 0) _exit(127);
        close(stdinFd);
      }
    }
    if (stdoutFd >= 0) {
      if (stdoutFd !== 1) {
        if (dup2(stdoutFd, 1) < 0) _exit(127);
        close(stdoutFd);
      }
    }
    if (stderrFd >= 0) {
      if (stderrFd !== 2) {
        if (dup2(stderrFd, 2) < 0) _exit(127);
        close(stderrFd);
      }
    }
    if (!cwdPtr.isNull()) {
      if (chdir(cwdPtr) !== 0) _exit(127);
    }
    execve(execPath, argvPtr, envpPtr);
    _exit(127);
  }
}

function drainFdToBytes(fd: i32): u8[] {
  let out: u8[] = [];
  let buf: u8[] = new Array<u8>(4096).fill(0 as u8);
  while (true) {
    const n = unsafe { read(fd, mutPtrOf(buf[0]), 4096) };
    if (n <= 0) break;
    const got = n as usize;
    for (let i: usize = 0; i < got; i += 1) {
      out.push(buf[i]!);
    }
  }
  return out;
}

// Spawns `execPath` with pre-built `argv`, `envp`, and optional `cwd`,
// capturing stdout and stderr pipes and reaping the child with `waitpid`.
// All C-string buffers and pointer arrays are allocated in the parent before
// `fork()`.
export function procSpawnCapture(
  execPath: string,
  argv: Ref<string[]>,
  envp: Ref<string[]>,
  cwd?: string,
): ChildCaptureResult | undefined {
  const cExec = toCBytes(execPath, false);
  if (cExec === undefined) return undefined;

  let argvStorage: u8[][] = [];
  if (argv.length === 0) {
    argvStorage.push(cExec!.clone());
  } else {
    for (let i: usize = 0; i < argv.length; i += 1) {
      const argBytes = toCBytes(argv[i]!, true);
      if (argBytes === undefined) return undefined;
      argvStorage.push(argBytes!);
    }
  }
  let argvPtrs: Ptr<u8>[] = [];
  for (let i: usize = 0; i < argvStorage.length; i += 1) {
    argvPtrs.push(ptrOf(argvStorage[i]![0]));
  }
  argvPtrs.push(unsafe { nullPtr<u8>() as Ptr<u8> });

  let envpStorage: u8[][] = [];
  for (let i: usize = 0; i < envp.length; i += 1) {
    const envBytes = toCBytes(envp[i]!, true);
    if (envBytes === undefined) return undefined;
    envpStorage.push(envBytes!);
  }
  let envpPtrs: Ptr<u8>[] = [];
  for (let i: usize = 0; i < envpStorage.length; i += 1) {
    envpPtrs.push(ptrOf(envpStorage[i]![0]));
  }
  envpPtrs.push(unsafe { nullPtr<u8>() as Ptr<u8> });

  let cwdStorage: u8[] = [];
  let cwdPtr: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  if (cwd !== undefined && cwd!.length > 0) {
    const cCwd = toCBytes(cwd!, false);
    if (cCwd === undefined) return undefined;
    cwdStorage = cCwd!;
    cwdPtr = ptrOf(cwdStorage[0]);
  }

  let outPipe: i32[] = [-1, -1];
  let errPipe: i32[] = [-1, -1];
  if (unsafe { pipe(mutPtrOf(outPipe[0])) } !== 0) return undefined;
  if (unsafe { pipe(mutPtrOf(errPipe[0])) } !== 0) {
    unsafe {
      close(outPipe[0]!);
      close(outPipe[1]!);
    }
    return undefined;
  }

  const outRead = outPipe[0]!;
  const outWrite = outPipe[1]!;
  const errRead = errPipe[0]!;
  const errWrite = errPipe[1]!;
  setFdCloexec(outRead);
  setFdCloexec(errRead);

  const execPtr = ptrOf(cExec![0]);
  const argvBase = ptrOf(argvPtrs[0]);
  const envpBase = ptrOf(envpPtrs[0]);

  const pid = unsafe { fork() };
  if (pid < 0) {
    unsafe {
      close(outRead);
      close(outWrite);
      close(errRead);
      close(errWrite);
    }
    return undefined;
  }

  if (pid === 0) {
    // Strictly async-signal-safe, @noalloc child path.
    childPostForkExec(
      execPtr,
      argvBase,
      envpBase,
      cwdPtr,
      -1,
      outWrite,
      errWrite,
      outRead,
      errRead,
      -1,
    );
  }

  // Parent path: close child write ends, drain stdout/stderr, and reap child.
  unsafe {
    close(outWrite);
    close(errWrite);
  }
  let stdoutBytes: u8[] = [];
  let stderrBytes: u8[] = [];
  try {
    stdoutBytes = drainFdToBytes(outRead);
    stderrBytes = drainFdToBytes(errRead);
  } finally {
    unsafe {
      close(outRead);
      close(errRead);
    }
  }

  const waited = procWaitpid(pid, 0);
  if (waited === undefined) {
    return {
      pid,
      exited: false,
      exitCode: -1,
      signal: 0,
      stdout: stdoutBytes,
      stderr: stderrBytes,
    };
  }
  return {
    pid: waited!.pid,
    exited: waited!.exited,
    exitCode: waited!.exitCode,
    signal: waited!.signal,
    stdout: stdoutBytes,
    stderr: stderrBytes,
  };
}

// ============================================================================
// Flat C-ABI Helpers (called by src/runtime/fish/process.fsh)
// ============================================================================

export function rtProcPid(): i32 {
  return procPid();
}

export function rtProcPpid(): i32 {
  return procPpid();
}

export function rtProcGetenv(
  name: Ptr<u8>,
  outBuf: MutPtr<u8>,
  cap: i64,
): i64 {
  if (unsafe { name.isNull() || outBuf.isNull() } || cap <= 1) return -1;
  if (unsafe { name.read() } === (0 as u8)) return -1;
  const val = unsafe { getenv(name) };
  if (unsafe { val.isNull() }) return -1;
  const n = cStrLen(val, PROC_MAX_ARG_BYTES);
  if ((n as i64) + 1 > cap) return -1;
  for (let i: usize = 0; i < n; i += 1) {
    unsafe { outBuf.offset(i as i64).write(val.offset(i as i64).read()); }
  }
  unsafe { outBuf.offset(n as i64).write(0 as u8); }
  return n as i64;
}

export function rtProcSetenv(
  name: Ptr<u8>,
  value: Ptr<u8>,
  overwrite: i32,
): i32 {
  if (unsafe { name.isNull() || value.isNull() }) return -1;
  if (unsafe { name.read() } === (0 as u8)) return -1;
  return unsafe { setenv(name, value, overwrite !== 0 ? 1 : 0) };
}

export function rtProcUnsetenv(name: Ptr<u8>): i32 {
  if (unsafe { name.isNull() }) return -1;
  if (unsafe { name.read() } === (0 as u8)) return -1;
  return unsafe { unsetenv(name) };
}

export function rtProcGetcwd(outBuf: MutPtr<u8>, cap: i64): i64 {
  if (unsafe { outBuf.isNull() } || cap <= 1) return -1;
  const res = unsafe { getcwd(outBuf, cap as usize) };
  if (unsafe { res.isNull() }) return -1;
  return cStrLen(res, cap as usize) as i64;
}

export function rtProcChdir(path: Ptr<u8>): i32 {
  if (unsafe { path.isNull() }) return -1;
  if (unsafe { path.read() } === (0 as u8)) return -1;
  return unsafe { chdir(path) };
}

export function rtProcInitArgs(argc: i32, argv: Ptr<Ptr<u8>>): i32 {
  return procInitArgs(argc, argv);
}

export function rtProcArgc(): i64 {
  return procArgc();
}

export function rtProcArg(index: i64, outBuf: MutPtr<u8>, cap: i64): i64 {
  if (index < 0 || unsafe { outBuf.isNull() } || cap <= 1) return -1;
  const val = procArgAt(index);
  if (val === undefined) return -1;
  const encoded = new TextEncoder().encode(val!);
  if ((encoded.length as i64) + 1 > cap) return -1;
  for (let i: usize = 0; i < encoded.length; i += 1) {
    unsafe { outBuf.offset(i as i64).write(encoded[i]!); }
  }
  unsafe { outBuf.offset(encoded.length as i64).write(0 as u8); }
  return encoded.length as i64;
}

// Raw C-ABI spawn where the caller has already prepared NUL-terminated
// `execPath`, `argv`, `envp`, optional `cwd`, and stdio descriptors.
export function rtProcSpawnRaw(
  execPath: Ptr<u8>,
  argv: Ptr<Ptr<u8>>,
  envp: Ptr<Ptr<u8>>,
  cwd: Ptr<u8>,
  stdinFd: i32,
  stdoutFd: i32,
  stderrFd: i32,
): i32 {
  if (unsafe { execPath.isNull() || argv.isNull() || envp.isNull() }) {
    return -1;
  }
  if (unsafe { execPath.read() } === (0 as u8)) return -1;
  const pid = unsafe { fork() };
  if (pid < 0) return -1;
  if (pid === 0) {
    childPostForkExec(
      execPath,
      argv,
      envp,
      cwd,
      stdinFd,
      stdoutFd,
      stderrFd,
      -1,
      -1,
      -1,
    );
  }
  return pid;
}

export function rtProcWaitpid(
  pid: i32,
  outExitCode: MutPtr<i32>,
  outSignal: MutPtr<i32>,
  options: i32,
): i32 {
  if (pid <= 0 && pid !== -1) return -1;
  let statusBuf: i32[] = [0];
  const r = unsafe { waitpid(pid, mutPtrOf(statusBuf[0]), options) };
  if (r <= 0) return r;
  const decoded = decodeWaitStatus(r, statusBuf[0]!);
  if (unsafe { !outExitCode.isNull() }) {
    unsafe { outExitCode.write(decoded.exitCode); }
  }
  if (unsafe { !outSignal.isNull() }) {
    unsafe { outSignal.write(decoded.signal); }
  }
  return r;
}

export function rtProcKill(pid: i32, sig: i32): i32 {
  return procKill(pid, sig);
}
