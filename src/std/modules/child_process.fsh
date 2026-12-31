declare function write(fd: i32, data: Ptr<u8>, length: usize): isize;

// A "utf8" encoding is read from the call's literal, which then gives text; an options value held
// elsewhere can't ask for text, its encoding only null. stdio sets all three streams, as Node's
// string form does: piped, this process's own, or /dev/null; input still pipes stdin. A child still
// running timeout milliseconds after it started is sent SIGTERM, and the call fails with ETIMEDOUT.
// env, when given, is the child's whole environment, as `{ ...process.env, NAME: value }` writes
// one that changes a variable for that child alone; the command is still looked for on this
// process's PATH.
export type SpawnSyncOptions = {
  cwd?: string;
  input?: string | u8[];
  encoding?: "buffer" | null;
  timeout?: i64;
  stdio?: "pipe" | "inherit" | "ignore";
  env?: { [name: string]: string };
};

export class SpawnSyncReturns<T> {
  pid: i64;
  status: i64 | null;
  signal: string | null;
  stdout: T;
  stderr: T;
  error: IoError | null;
  constructor(
    pid: i64,
    status: i64 | null,
    signal: string | null,
    stdout: T,
    stderr: T,
    error: IoError | null,
  ) {
    this.pid = pid;
    this.status = status;
    this.signal = signal;
    this.stdout = stdout;
    this.stderr = stderr;
    this.error = error;
  }
}

@blocking
export function spawnSync(
  command: string,
  args: string[] = [],
  options: SpawnSyncOptions = {},
): SpawnSyncReturns<u8[]> {
  const given = options.input !== null;
  const input = options.input ?? "";
  const bytes =
    typeof input === "string" ? new TextEncoder().encode(input) : input;
  // Two bits a stream, stdin first: 0 piped, 1 inherited, 2 /dev/null.
  const mode =
    options.stdio === "inherit" ? 1 : options.stdio === "ignore" ? 2 : 0;
  let flags = mode * 21;
  if (given) flags = flags - mode;
  const timeout = options.timeout ?? 0;
  if (timeout > 0) flags = flags + timeout * 4096;
  let pairs: string[] = [];
  const env: Ref<{ [name: string]: string } | null> = options.env;
  if (env !== null) {
    flags = flags + 64;
    for (const [key, value] of Object.entries(env))
      pairs.push(key + "=" + value);
  }
  try {
    const [pid, status, signo, stdout, stderr] = processSpawn(
      command,
      args,
      options.cwd ?? "",
      bytes,
      flags,
      pairs,
    );
    const name =
      signo === 0
        ? null
        : unsafe {
            fsh_rt_signal_name(signo).isNull()
              ? "SIG" + signo
              : fromCString(fsh_rt_signal_name(signo))
          };
    if (status === -2) {
      let late = new IoError("spawnSync " + command + " ETIMEDOUT");
      late.code = "ETIMEDOUT";
      late.syscall = "spawnSync " + command;
      late.path = command.clone();
      return new SpawnSyncReturns<u8[]>(pid, null, name, stdout, stderr, late);
    }
    return new SpawnSyncReturns<u8[]>(
      pid,
      status < 0 ? null : status,
      name,
      stdout,
      stderr,
      null,
    );
  } catch (e) {
    return new SpawnSyncReturns<u8[]>(0, null, null, [], [], e);
  }
}

// A command that ran but exited with a code other than 0, or was ended by a signal.
export class ExecError extends Error {
  status: i64 | null;
  signal: string | null;
  stdout: u8[];
  stderr: u8[];
  constructor(
    message: string,
    status: i64 | null,
    signal: string | null,
    stdout: u8[],
    stderr: u8[],
  ) {
    super(message);
    this.status = status;
    this.signal = signal;
    this.stdout = stdout;
    this.stderr = stderr;
  }
}

// What the exec calls give: the child's stdout, after its stderr has gone on to this process's;
// or the error, its message naming the command as it was given.
function executed(
  r: SpawnSyncReturns<u8[]>,
  command: string,
): u8[] throws IoError | ExecError {
  if (r.stderr.length > 0)
    unsafe {
      write(2, ptrOf(r.stderr[0]), r.stderr.length as usize);
    }
  const failed = r.error;
  if (failed !== null) throw failed;
  if (r.status === 0) return r.stdout;
  const text = new TextDecoder();
  const message =
    r.stderr.length > 0
      ? "Command failed: " + command + "\n" + text.decode(r.stderr)
      : "Command failed: " + command;
  throw new ExecError(message, r.status, r.signal, r.stdout, r.stderr);
}

@blocking
export function execFileSync(
  file: string,
  args: string[] = [],
  options: SpawnSyncOptions = {},
): u8[] throws IoError | ExecError {
  const named = [file, ...args].join(" ");
  return executed(spawnSync(file, args, options), named);
}

@blocking
export function execFileSyncText(
  file: string,
  args: string[] = [],
  options: SpawnSyncOptions = {},
): string throws IoError | ExecError {
  return new TextDecoder().decode(execFileSync(file, args, options));
}

@blocking
export function execSync(
  shellCommand: string,
  options: SpawnSyncOptions = {},
): u8[] throws IoError | ExecError {
  return executed(
    spawnSync("/bin/sh", ["-c", shellCommand], options),
    shellCommand,
  );
}

@blocking
export function execSyncText(
  shellCommand: string,
  options: SpawnSyncOptions = {},
): string throws IoError | ExecError {
  return new TextDecoder().decode(execSync(shellCommand, options));
}

@blocking
export function spawnSyncText(
  command: string,
  args: string[] = [],
  options: SpawnSyncOptions = {},
): SpawnSyncReturns<string> {
  const r = spawnSync(command, args, options);
  const text = new TextDecoder();
  return new SpawnSyncReturns<string>(
    r.pid,
    r.status,
    r.signal,
    text.decode(r.stdout),
    text.decode(r.stderr),
    r.error,
  );
}
