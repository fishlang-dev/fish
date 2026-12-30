declare function pipe(fds: MutPtr<i32>): i32;
declare function fork(): i32;
declare function dup2(oldfd: i32, newfd: i32): i32;
declare function open(path: Ptr<u8>, oflag: i32): i32;
declare function close(fd: i32): i32;
declare function chdir(path: Ptr<u8>): i32;
declare function execve(
  path: Ptr<u8>,
  argv: Ptr<Ptr<u8>>,
  envp: Ptr<Ptr<u8>>,
): i32;
declare function _exit(status: i32): void;
declare function read(fd: i32, buf: MutPtr<u8>, count: usize): isize;
declare function poll(fds: MutPtr<i32>, nfds: u32, timeout: i32): i32;
declare function kill(pid: i32, sig: i32): i32;
declare function waitpid(pid: i32, status: MutPtr<i32>, options: i32): i32;
declare function access(path: Ptr<u8>, mode: i32): i32;
declare function sysconf(name: i32): i64;

export type ExecStdioMode = "pipe" | "inherit" | "ignore";

export type ExecOptions = {
  cwd?: string;
  env?: { [name: string]: string };
  timeout?: i64;
  killSignal?: string;
  maxBuffer?: i64;
  stdio?: ExecStdioMode | [ExecStdioMode, ExecStdioMode, ExecStdioMode];
  encoding?: string | null;
  shell?: string | boolean;
};

export type ExecResult = {
  stdout: string;
  stderr: string;
};

// A command started by exec or execFile that exited non-zero, was ended by a signal, or timed out.
export class ExecException extends Error {
  code: i64 | null;
  signal: string | null;
  killed: boolean;
  cmd: string;
  stdout: string;
  stderr: string;
  constructor(
    message: string,
    code: i64 | null,
    signal: string | null,
    killed: boolean,
    cmd: string,
    stdout: string,
    stderr: string,
  ) {
    super(message);
    this.code = code;
    this.signal = signal;
    this.killed = killed;
    this.cmd = cmd;
    this.stdout = stdout;
    this.stderr = stderr;
  }
}

type ExecOutcome = {
  stdout: string;
  stderr: string;
  exitCode: i64 | null;
  signal: string | null;
  timedOut: boolean;
  maxBufferStream: string;
  ioCode: string;
  ioMessage: string;
  ioPath: string;
};

function defaultShell(): [string, string[]] {
  if (process.platform === "win32") return ["cmd.exe", ["/d", "/s", "/c"]];
  return ["/bin/sh", ["-c"]];
}

function shellCommandLine(
  shell: string | boolean | null,
  command: string,
): string[] {
  if (typeof shell === "string" && shell !== "") {
    if (process.platform === "win32" && shell.toLowerCase().endsWith("cmd.exe"))
      return [shell, "/d", "/s", "/c", command];
    return [shell, "-c", command];
  }
  const [bin, flags] = defaultShell();
  return [bin, ...flags, command];
}

function execSignalNumber(name: string): i32 {
  switch (name) {
    case "SIGHUP":
      return 1;
    case "SIGINT":
      return 2;
    case "SIGQUIT":
      return 3;
    case "SIGABRT":
      return 6;
    case "SIGKILL":
      return 9;
    case "SIGPIPE":
      return 13;
    case "SIGALRM":
      return 14;
    case "SIGTERM":
      return 15;
    case "SIGUSR1":
      return process.platform === "darwin" ? 30 : 10;
    case "SIGUSR2":
      return process.platform === "darwin" ? 31 : 12;
    default:
      return 15;
  }
}

function execSignalName(n: i32): string {
  switch (n) {
    case 1:
      return "SIGHUP";
    case 2:
      return "SIGINT";
    case 3:
      return "SIGQUIT";
    case 6:
      return "SIGABRT";
    case 9:
      return "SIGKILL";
    case 13:
      return "SIGPIPE";
    case 14:
      return "SIGALRM";
    case 15:
      return "SIGTERM";
    default:
      if (process.platform === "darwin") {
        if (n === 30) return "SIGUSR1";
        if (n === 31) return "SIGUSR2";
      } else {
        if (n === 10) return "SIGUSR1";
        if (n === 12) return "SIGUSR2";
      }
      return "SIG" + n;
  }
}

function cstrBytes(s: string): u8[] {
  let bytes = new TextEncoder().encode(s);
  bytes.push(0 as u8);
  return bytes;
}

function isExecutable(path: string): boolean {
  if (path === "" || path.includes("\0")) return false;
  const bytes = cstrBytes(path);
  return unsafe { access(ptrOf(bytes[0]), 1) === 0 };
}

function resolveExecutable(command: string, pathEnv: string): string | null {
  if (command === "" || command.includes("\0")) return null;
  if (command.includes("/")) return isExecutable(command) ? command : null;
  for (const dir of pathEnv.split(":")) {
    if (dir === "") continue;
    const candidate = dir.endsWith("/") ? dir + command : dir + "/" + command;
    if (isExecutable(candidate)) return candidate;
  }
  return null;
}

function closeFd(fd: i32): void {
  if (fd >= 0)
    unsafe {
      close(fd);
    }
}

function runExecBlocking(
  argv: string[],
  cwd: string,
  envPairs: string[],
  pathEnv: string,
  modes: [ExecStdioMode, ExecStdioMode, ExecStdioMode],
  timeout: i64,
  killSignal: string,
  maxBuffer: i64,
): ExecOutcome {
  const empty = (
    ioCode: string,
    ioMessage: string,
    ioPath: string,
  ): ExecOutcome => ({
    stdout: "",
    stderr: "",
    exitCode: null,
    signal: null,
    timedOut: false,
    maxBufferStream: "",
    ioCode,
    ioMessage,
    ioPath,
  });

  if (argv.length === 0)
    return empty("EINVAL", "command must not be empty", "");
  for (const a of argv)
    if (a.includes("\0"))
      return empty(
        "ERR_INVALID_ARG_VALUE",
        "argument must not contain null bytes",
        argv[0]!,
      );
  if (cwd.includes("\0"))
    return empty(
      "ERR_INVALID_ARG_VALUE",
      "cwd must not contain null bytes",
      cwd,
    );

  const command = argv[0]!;
  const exePath = resolveExecutable(command, pathEnv);
  if (exePath === null)
    return empty(
      "ENOENT",
      'Executable not found in $PATH: "' + command + '"',
      command,
    );

  if (cwd !== "") {
    const cwdCheck = cstrBytes(cwd);
    const ok = unsafe { access(ptrOf(cwdCheck[0]), 1) === 0 };
    if (!ok)
      return empty("ENOENT", "ENOENT: no such file or directory, chdir", cwd);
  }

  let outPipe: i32[] = [-1, -1];
  let errPipe: i32[] = [-1, -1];
  if (modes[1] === "pipe") {
    if (unsafe { pipe(mutPtrOf(outPipe[0])) } !== 0)
      return empty("EMFILE", "pipe failed for stdout", command);
  }
  if (modes[2] === "pipe") {
    if (unsafe { pipe(mutPtrOf(errPipe[0])) } !== 0) {
      closeFd(outPipe[0]!);
      closeFd(outPipe[1]!);
      return empty("EMFILE", "pipe failed for stderr", command);
    }
  }

  // Prepare all C strings and pointer arrays before fork so the child does no allocations.
  const exeBuf = cstrBytes(exePath);
  const cwdBuf = cwd !== "" ? cstrBytes(cwd) : cstrBytes(".");
  const devNullBuf = cstrBytes("/dev/null");

  let argBufs: u8[][] = [];
  for (const a of argv) argBufs.push(cstrBytes(a));
  let argvPtrs: Ptr<u8>[] = [];
  unsafe {
    for (let i: usize = 0; i < argBufs.length; i++)
      argvPtrs.push(ptrOf(argBufs[i]![0]!));
    argvPtrs.push(nullPtr<u8>());
  }

  let envBufs: u8[][] = [];
  for (const p of envPairs) envBufs.push(cstrBytes(p));
  let envPtrs: Ptr<u8>[] = [];
  unsafe {
    for (let i: usize = 0; i < envBufs.length; i++)
      envPtrs.push(ptrOf(envBufs[i]![0]!));
    envPtrs.push(nullPtr<u8>());
  }

  const inMode: i32 = modes[0] === "inherit" ? 1 : 2;
  const outMode: i32 = modes[1] === "pipe" ? 0 : modes[1] === "inherit" ? 1 : 2;
  const errMode: i32 = modes[2] === "pipe" ? 0 : modes[2] === "inherit" ? 1 : 2;
  const hasCwd = cwd !== "";
  const rawMax = unsafe { sysconf(process.platform === "darwin" ? 5 : 4) };
  const closeTop: i32 = rawMax > 3 && rawMax < 4096 ? (rawMax as i32) : 4096;

  const pid = unsafe { fork() };
  if (pid < 0) {
    closeFd(outPipe[0]!);
    closeFd(outPipe[1]!);
    closeFd(errPipe[0]!);
    closeFd(errPipe[1]!);
    return empty("EAGAIN", "fork failed", command);
  }

  if (pid === 0) {
    unsafe {
      if (inMode === 2) {
        const dn = open(ptrOf(devNullBuf[0]!), 0);
        if (dn >= 0) {
          dup2(dn, 0);
          if (dn > 2) close(dn);
        }
      }
      if (outMode === 0) {
        dup2(outPipe[1]!, 1);
      } else if (outMode === 2) {
        const dn = open(ptrOf(devNullBuf[0]!), 1);
        if (dn >= 0) {
          dup2(dn, 1);
          if (dn > 2) close(dn);
        }
      }
      if (errMode === 0) {
        dup2(errPipe[1]!, 2);
      } else if (errMode === 2) {
        const dn = open(ptrOf(devNullBuf[0]!), 1);
        if (dn >= 0) {
          dup2(dn, 2);
          if (dn > 2) close(dn);
        }
      }
      // Close all descriptors >= 3 so concurrent spawns never inherit each other's pipe ends.
      for (let fd: i32 = 3; fd < closeTop; fd++) close(fd);
      if (outPipe[0]! >= closeTop) close(outPipe[0]!);
      if (outPipe[1]! >= closeTop) close(outPipe[1]!);
      if (errPipe[0]! >= closeTop) close(errPipe[0]!);
      if (errPipe[1]! >= closeTop) close(errPipe[1]!);
      if (hasCwd && chdir(ptrOf(cwdBuf[0]!)) !== 0) _exit(127);
      execve(ptrOf(exeBuf[0]!), ptrOf(argvPtrs[0]!), ptrOf(envPtrs[0]!));
      _exit(127);
    }
  }

  // Parent process: close write ends and read pipes incrementally with strict maxBuffer cap.
  closeFd(outPipe[1]!);
  closeFd(errPipe[1]!);
  let outFd = outPipe[0]!;
  let errFd = errPipe[0]!;

  const killSigNum = execSignalNumber(killSignal);
  const deadline: i64 = timeout > 0 ? (Date.now() as i64) + timeout : 0;
  let timedOut = false;
  let maxBufferStream = "";
  let outBytes: u8[] = [];
  let errBytes: u8[] = [];
  let scratch: u8[] = new Array(4096).fill(0 as u8);
  let pfds: i32[] = [-1, 0, -1, 0];

  while (outFd >= 0 || errFd >= 0) {
    let waitMs: i32 = -1;
    if (deadline > 0) {
      const left = deadline - (Date.now() as i64);
      if (left <= 0) {
        timedOut = true;
        unsafe {
          kill(pid, killSigNum);
        }
        closeFd(outFd);
        closeFd(errFd);
        outFd = -1;
        errFd = -1;
        break;
      }
      waitMs = left > 1000 ? 1000 : (left as i32);
    }

    pfds[0] = outFd;
    pfds[1] = outFd >= 0 ? 1 : 0;
    pfds[2] = errFd;
    pfds[3] = errFd >= 0 ? 1 : 0;
    const ready = unsafe { poll(mutPtrOf(pfds[0]!), 2 as u32, waitMs) };
    if (ready < 0) continue;

    if (outFd >= 0 && ((pfds[1]! >> 16) & 0xffff) !== 0) {
      const n = unsafe {
        read(outFd, mutPtrOf(scratch[0]!), scratch.length as usize)
      };
      if (n > 0) {
        if (
          maxBuffer > 0 &&
          (outBytes.length as i64) + (n as i64) > maxBuffer
        ) {
          maxBufferStream = "stdout";
          unsafe {
            kill(pid, killSigNum);
          }
          closeFd(outFd);
          closeFd(errFd);
          outFd = -1;
          errFd = -1;
        } else {
          for (let i: usize = 0; i < (n as usize); i++)
            outBytes.push(scratch[i]!);
        }
      } else {
        closeFd(outFd);
        outFd = -1;
      }
    }

    if (maxBufferStream !== "") break;

    if (errFd >= 0 && ((pfds[3]! >> 16) & 0xffff) !== 0) {
      const n = unsafe {
        read(errFd, mutPtrOf(scratch[0]!), scratch.length as usize)
      };
      if (n > 0) {
        if (
          maxBuffer > 0 &&
          (errBytes.length as i64) + (n as i64) > maxBuffer
        ) {
          maxBufferStream = "stderr";
          unsafe {
            kill(pid, killSigNum);
          }
          closeFd(outFd);
          closeFd(errFd);
          outFd = -1;
          errFd = -1;
        } else {
          for (let i: usize = 0; i < (n as usize); i++)
            errBytes.push(scratch[i]!);
        }
      } else {
        closeFd(errFd);
        errFd = -1;
      }
    }
  }

  // Reap the child; if no pipes were open and a timeout is set, poll until deadline.
  let statusBox: i32[] = [0];
  let reaped = false;
  while (!reaped && deadline > 0 && !timedOut && maxBufferStream === "") {
    const w = unsafe { waitpid(pid, mutPtrOf(statusBox[0]!), 1) };
    if (w === pid) {
      reaped = true;
    } else if (w < 0) {
      if (unsafe { kill(pid, 0) } !== 0) break;
    } else {
      const left = deadline - (Date.now() as i64);
      if (left <= 0) {
        timedOut = true;
        unsafe {
          kill(pid, killSigNum);
        }
        break;
      }
      const step: i32 = left < 10 ? (left as i32) : 10;
      unsafe {
        poll(mutPtrOf(pfds[0]!), 0 as u32, step);
      }
    }
  }

  while (!reaped) {
    const w = unsafe { waitpid(pid, mutPtrOf(statusBox[0]!), 0) };
    if (w === pid) {
      reaped = true;
    } else if (w < 0 && unsafe { kill(pid, 0) } !== 0) {
      break;
    }
  }

  if (!reaped && !timedOut && maxBufferStream === "") {
    return empty("ECHILD", "ECHILD: no child processes, waitpid", command);
  }

  const rawStatus = statusBox[0]!;
  const termSig = rawStatus & 0x7f;
  let exitCode: i64 | null = null;
  let signal: string | null = null;
  if (termSig === 0) {
    exitCode = ((rawStatus >> 8) & 0xff) as i64;
  } else if (termSig !== 0x7f) {
    signal = execSignalName(termSig);
  }

  const dec = new TextDecoder();
  return {
    stdout: dec.decode(outBytes),
    stderr: dec.decode(errBytes),
    exitCode,
    signal,
    timedOut,
    maxBufferStream,
    ioCode: "",
    ioMessage: "",
    ioPath: "",
  };
}

async function runExec(
  argv: string[],
  named: string,
  options: ExecOptions,
): Promise<ExecResult> throws IoError | ExecException {
  const encoding = options.encoding;
  if (
    encoding !== null &&
    encoding !== "utf8" &&
    encoding !== "utf-8" &&
    encoding !== "UTF8" &&
    encoding !== "UTF-8"
  ) {
    let bad = new IoError(
      "Unknown or unsupported encoding: '" + encoding + "'",
    );
    bad.code = "ERR_INVALID_ARG_VALUE";
    throw bad;
  }
  const stdio = options.stdio;
  const modes: [ExecStdioMode, ExecStdioMode, ExecStdioMode] =
    stdio === null
      ? ["ignore", "pipe", "pipe"]
      : typeof stdio === "string"
        ? [stdio, stdio, stdio]
        : stdio;

  let pathEnv = process.env.PATH ?? "";
  let envPairs: string[] = [];
  const givenEnv: Ref<{ [name: string]: string } | null> = options.env;
  if (givenEnv !== null) {
    for (const [k, v] of Object.entries(givenEnv)) {
      if (k === "PATH") pathEnv = v;
      envPairs.push(k + "=" + v);
    }
  } else {
    for (const [k, v] of Object.entries(process.env)) {
      envPairs.push(k + "=" + v);
    }
  }

  const cwd = options.cwd ?? "";
  const timeout = options.timeout ?? 0;
  const killSignal = options.killSignal ?? "SIGTERM";
  const maxBuffer = options.maxBuffer ?? 1024 * 1024;

  const outcome = await spawnBlocking(() =>
    runExecBlocking(
      argv,
      cwd,
      envPairs,
      pathEnv,
      modes,
      timeout,
      killSignal,
      maxBuffer,
    ),
  );

  if (outcome.ioCode !== "") {
    let err = new IoError(outcome.ioMessage);
    err.code = outcome.ioCode;
    err.path = outcome.ioPath;
    throw err;
  }

  if (outcome.maxBufferStream !== "") {
    let err = new IoError(
      outcome.maxBufferStream + " maxBuffer length exceeded",
    );
    err.code = "ERR_CHILD_PROCESS_STDIO_MAXBUFFER";
    throw err;
  }

  if (outcome.timedOut) {
    const sig = outcome.signal ?? killSignal;
    const msg =
      outcome.stderr.length > 0
        ? "Command timed out: " + named + "\n" + outcome.stderr
        : "Command timed out: " + named;
    throw new ExecException(
      msg,
      null,
      sig,
      true,
      named,
      outcome.stdout,
      outcome.stderr,
    );
  }

  if (outcome.exitCode !== 0) {
    const msg =
      outcome.stderr.length > 0
        ? "Command failed: " + named + "\n" + outcome.stderr
        : "Command failed: " + named;
    throw new ExecException(
      msg,
      outcome.exitCode,
      outcome.signal,
      false,
      named,
      outcome.stdout,
      outcome.stderr,
    );
  }

  return { stdout: outcome.stdout, stderr: outcome.stderr };
}

// Runs a command string through the platform shell, resolving to its stdout and stderr.
export async function exec(
  shellCommand: string,
  options: ExecOptions = {},
): Promise<ExecResult> throws IoError | ExecException {
  const argv = shellCommandLine(options.shell, shellCommand);
  return await runExec(argv, shellCommand, options);
}

// Runs an executable directly with its arguments, without a shell unless options.shell is set.
export async function execFile(
  file: string,
  args: string[] = [],
  options: ExecOptions = {},
): Promise<ExecResult> throws IoError | ExecException {
  const named = [file, ...args].join(" ");
  const shell = options.shell;
  const argv =
    shell !== null && shell !== false && shell !== ""
      ? shellCommandLine(shell, named)
      : [file, ...args];
  return await runExec(argv, named, options);
}
