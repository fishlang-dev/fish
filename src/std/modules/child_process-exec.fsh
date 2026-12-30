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

async function execTimeout(ms: i64): Promise<i64> {
  await sleep(ms);
  return -1;
}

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
  const child = Bun.spawn(argv, {
    cwd: options.cwd,
    env: options.env,
    stdio: modes,
  });
  let timedOut = false;
  const timeout = options.timeout ?? 0;
  const killSignal = options.killSignal ?? "SIGTERM";
  if (timeout > 0) {
    const winner = await Promise.race([child.exited, execTimeout(timeout)]);
    if (winner === -1) {
      timedOut = true;
      child.kill(killSignal);
      const _waited = await child.exited;
    }
  } else {
    const _waited = await child.exited;
  }
  let stdout = "";
  for await (const chunk of child.stdout) stdout += chunk;
  let stderr = "";
  for await (const chunk of child.stderr) stderr += chunk;
  const maxBuffer = options.maxBuffer ?? 1024 * 1024;
  if (maxBuffer > 0) {
    const enc = new TextEncoder();
    if ((enc.encode(stdout).length as i64) > maxBuffer) {
      let err = new IoError("stdout maxBuffer length exceeded");
      err.code = "ERR_CHILD_PROCESS_STDIO_MAXBUFFER";
      throw err;
    }
    if ((enc.encode(stderr).length as i64) > maxBuffer) {
      let err = new IoError("stderr maxBuffer length exceeded");
      err.code = "ERR_CHILD_PROCESS_STDIO_MAXBUFFER";
      throw err;
    }
  }
  if (timedOut) {
    const sig = child.signalCode ?? killSignal;
    const msg =
      stderr.length > 0
        ? "Command timed out: " + named + "\n" + stderr
        : "Command timed out: " + named;
    throw new ExecException(msg, null, sig, true, named, stdout, stderr);
  }
  const code = child.exitCode;
  const signal = child.signalCode;
  if (code !== 0) {
    const msg =
      stderr.length > 0
        ? "Command failed: " + named + "\n" + stderr
        : "Command failed: " + named;
    throw new ExecException(
      msg,
      code,
      signal,
      child.killed,
      named,
      stdout,
      stderr,
    );
  }
  return { stdout, stderr };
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
    shell !== null && shell !== false
      ? shellCommandLine(shell, named)
      : [file, ...args];
  return await runExec(argv, named, options);
}
