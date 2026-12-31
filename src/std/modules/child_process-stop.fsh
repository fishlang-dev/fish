import {
  spawn as bunSpawn,
  which as bunWhich,
  type FileSink,
  type Subprocess,
} from "bun";

declare function fsh_rt_signal_name(n: i64): Ptr<u8>;
declare function fsh_rt_kill(pid: i64, signal: i64): i64;

export type StdioMode = "pipe" | "inherit" | "ignore";

// Node's spawn options this subset takes: stdio is one mode for all three streams or one each, piped
// unless given; env, when given, is the child's whole environment. Setting processGroup or detached
// starts the child in a process group of its own (PGID equals its PID), required for child.stop().
// Passing signal stops the child when the signal aborts (using process-group stop with stopGrace
// when in its own group, or SIGTERM on the child otherwise).
export type SpawnOptions = {
  cwd?: string;
  env?: { [name: string]: string };
  stdio?: StdioMode | [StdioMode, StdioMode, StdioMode];
  detached?: boolean;
  processGroup?: boolean;
  signal?: AbortSignal;
  stopGrace?: i64;
};

// How a stopped child ended: either an exit code or the terminating signal name.
export type ChildExit = {
  code: i64 | null;
  signal: string | null;
};

// Options for stopping a child's process group: grace is milliseconds between SIGTERM and SIGKILL
// (default 5000); aborting signal during grace escalates to SIGKILL immediately.
export type StopOptions = {
  grace?: i64;
  signal?: AbortSignal;
};

function childSignalNumber(name: string): i64 {
  for (let n: i64 = 1; n < 65; n++) {
    const got = unsafe {
      fsh_rt_signal_name(n).isNull() ? "" : fromCString(fsh_rt_signal_name(n))
    };
    if (got === name) return n;
  }
  assert(false, "Unknown signal: " + name);
  return 0;
}

const MAX_VALID_PGID: i64 = 2147483647;

function isValidProcessGroupId(pgid: i64): boolean {
  return pgid > 1 && pgid <= MAX_VALID_PGID;
}

// Sends a signal to an entire process group. Rejects pgid <= 1 or pgid > INT_MAX (2147483647) so
// -pgid can never target all processes (-1), this process's own group (0 via truncation), or
// overflow signed pid_t. Returns 0 on success or the errno on failure.
export function killProcessGroup(
  pgid: i64,
  signal: string | i64 = "SIGTERM",
): i64 {
  if (!isValidProcessGroupId(pgid)) return 22;
  const n = typeof signal === "string" ? childSignalNumber(signal) : signal;
  return unsafe { fsh_rt_kill(-pgid, n) };
}

class ReapFlag {
  readonly reaped: Atomic<boolean> = new Atomic(false);
}

async function awaitReapedExit(
  waitExit: Promise<ChildExit>,
  flag: shared<ReapFlag>,
): Promise<ChildExit | null> {
  const status = await waitExit;
  flag.reaped.store(true);
  return status;
}

async function awaitStopGrace(
  grace: i64,
  signal: AbortSignal | null,
): Promise<ChildExit | null> {
  if (grace <= 0) return null;
  if (signal !== null) {
    if (signal.aborted) return null;
    try {
      await sleep(grace, signal);
    } catch (_e) {
      // Signal aborted during grace: escalate to SIGKILL immediately.
    }
    return null;
  }
  await sleep(grace);
  return null;
}

// Stops a process group by sending SIGTERM to `-pgid`, waiting up to `grace` milliseconds
// (default 5000) for the leader to exit, and escalating to SIGKILL if it has not exited.
// Never signals once `isEnded()` reports the leader has been reaped, preventing PID-reuse races.
// Note: a descendant that starts its own session (for example via `setsid`) leaves this process
// group and is out of reach of process-group signalling.
export async function stopProcessGroup(
  pgid: i64,
  waitExit: () => Promise<ChildExit>,
  isEnded: () => boolean,
  options: StopOptions = {},
): Promise<ChildExit> throws IoError {
  if (!isValidProcessGroupId(pgid)) {
    let err = new IoError(
      "stopProcessGroup() requires a valid process group id (2..2147483647)",
    );
    err.code = "EINVAL";
    err.syscall = "kill";
    throw err;
  }
  const grace = options.grace ?? 5000;
  if (grace < 0) {
    let err = new IoError("stop() grace must be non-negative");
    err.code = "ERR_INVALID_ARG_VALUE";
    throw err;
  }
  const signal = options.signal;
  if (isEnded()) return await waitExit();
  const flag = shared(new ReapFlag());
  const _termErr = killProcessGroup(pgid, "SIGTERM");
  if (grace > 0 && (signal === null || !signal.aborted)) {
    const early = await Promise.race([
      awaitReapedExit(waitExit(), flag.clone()),
      awaitStopGrace(grace, signal),
    ]);
    if (early !== null) return early;
  }
  if (!flag.reaped.load() && !isEnded()) {
    const _killErr = killProcessGroup(pgid, "SIGKILL");
  }
  const done = await waitExit();
  flag.reaped.store(true);
  return done;
}

class StopState {
  readonly started: Atomic<boolean> = new Atomic(false);
  readonly done: Channel<ChildExit> = new Channel<ChildExit>(1);
}

async function childExitOf(child: Subprocess): Promise<ChildExit> {
  const _code = await child.exited;
  return { code: child.exitCode, signal: child.signalCode };
}

async function runStopChild(
  child: Subprocess,
  stopState: shared<StopState>,
  grace: i64,
  signal: AbortSignal | null,
): Promise<void> {
  const pgid = child.pid;
  const waitChild = child.clone();
  const checkChild = child.clone();
  let result: ChildExit;
  try {
    result = await stopProcessGroup(
      pgid,
      () => childExitOf(waitChild.clone()),
      () => checkChild.exitCode !== null || checkChild.signalCode !== null,
      { grace, signal },
    );
  } catch (_e) {
    result = await childExitOf(child);
  }
  await stopState.done.send(result);
}

async function watchAbortStop(
  child: Subprocess,
  stopState: shared<StopState>,
  ownGroup: boolean,
  signal: AbortSignal,
  grace: i64,
): Promise<void> {
  if (!signal.aborted) {
    try {
      const _done = await select([child.exited, signal]);
      return;
    } catch (_e) {
      // Signal aborted while child was running.
    }
  }
  if (child.exitCode !== null || child.signalCode !== null) return;
  if (ownGroup) {
    if (!stopState.started.exchange(true)) {
      await runStopChild(child, stopState, grace, null);
    }
  } else {
    child.kill("SIGTERM");
  }
}

// A disposable guard that stops a child's process group (SIGTERM, then SIGKILL after grace)
// when dropped while the child is still running, including when the owning task is cancelled.
export class ChildStopGuard {
  #child: Subprocess;
  #stop: shared<StopState>;
  #grace: i64;

  constructor(child: Subprocess, stop: shared<StopState>, grace: i64) {
    this.#child = child;
    this.#stop = stop;
    this.#grace = grace;
  }

  [Symbol.dispose](): void {
    if (this.#child.exitCode !== null || this.#child.signalCode !== null)
      return;
    if (!this.#stop.started.exchange(true)) {
      const child = this.#child.clone();
      const stop = this.#stop.clone();
      const grace = this.#grace;
      setTimeout(
        () => runStopChild(child.clone(), stop.clone(), grace, null),
        0,
      );
    }
  }
}

// A running child's stdin, when spawn piped it. Unlike Node's, write and end are awaited, since
// they send on the blocking pool; a write has gone to the child once its await ends.
export class ChildStdin {
  #sink: FileSink;

  constructor(sink: FileSink) {
    this.#sink = sink;
  }

  async write(chunk: string | u8[]): Promise<boolean> throws IoError {
    const _kept = this.#sink.write(chunk);
    const _sent = await this.#sink.flush();
    return true;
  }

  // Sends the last chunk, if given, and closes the pipe, so the child reads to its end.
  async end(chunk: string | u8[] | null = null): Promise<void> throws IoError {
    if (chunk !== null) {
      const _kept = this.#sink.write(chunk);
    }
    const _sent = await this.#sink.end();
  }
}

// A child spawn started, running beside the program. Node's events have no counterpart yet: exited
// is awaited for the exit code in place of 'exit', and stdout and stderr give what the child wrote
// as text, whole, once it ends.
export class ChildProcess {
  readonly pid: i64;
  readonly stdin: ChildStdin;
  readonly ownGroup: boolean;
  #child: Subprocess;
  #stop: shared<StopState>;

  constructor(
    child: Subprocess,
    ownGroup: boolean = false,
    stop: shared<StopState> = shared(new StopState()),
  ) {
    this.pid = child.pid;
    this.stdin = new ChildStdin(child.stdin.clone());
    this.ownGroup = ownGroup;
    this.#child = child;
    this.#stop = stop;
  }

  // The child's exit code, or 128 and the signal that ended it.
  get exited(): Promise<i64> {
    return this.#child.exited;
  }

  get exitCode(): i64 | null {
    return this.#child.exitCode;
  }

  get signalCode(): string | null {
    return this.#child.signalCode;
  }

  get killed(): boolean {
    return this.#child.killed;
  }

  get stdout(): Dyn<AsyncGenerator<string>> {
    return this.#child.stdout;
  }

  get stderr(): Dyn<AsyncGenerator<string>> {
    return this.#child.stderr;
  }

  // Sends the child a signal, SIGTERM unless named, giving whether it was sent.
  kill(signal: string | i64 = "SIGTERM"): boolean {
    this.#child.kill(signal);
    return this.#child.killed;
  }

  // Stops this child and everything it started in its process group: sends SIGTERM to the group,
  // waits up to `grace` milliseconds (default 5000), then sends SIGKILL to anything left and
  // returns the child's exit code or terminating signal.
  // Refused with an IoError when the child shares this process's process group (spawn without
  // `processGroup: true` or `detached: true`).
  // Runs the escalation in a detached task so cancelling the caller awaiting `stop()` still
  // completes the SIGTERM -> SIGKILL sequence without leaving orphans.
  // A descendant that starts its own session (for example via `setsid`) leaves the child's
  // process group and is out of reach of process-group signalling.
  async stop(options: StopOptions = {}): Promise<ChildExit> throws IoError {
    if (!this.ownGroup) {
      let err = new IoError(
        "child.stop() requires a child spawned in its own process group (pass { processGroup: true } or { detached: true } to spawn); refusing to signal this process's own group",
      );
      err.code = "EINVAL";
      err.syscall = "kill";
      throw err;
    }
    if (!isValidProcessGroupId(this.pid)) {
      let err = new IoError("child.stop() requires a valid child pid (2..2147483647)");
      err.code = "EINVAL";
      err.syscall = "kill";
      throw err;
    }
    const grace = options.grace ?? 5000;
    if (grace < 0) {
      let err = new IoError("stop() grace must be non-negative");
      err.code = "ERR_INVALID_ARG_VALUE";
      throw err;
    }
    if (this.#child.exitCode !== null || this.#child.signalCode !== null) {
      return { code: this.#child.exitCode, signal: this.#child.signalCode };
    }
    if (!this.#stop.started.exchange(true)) {
      spawn(
        runStopChild(
          this.#child.clone(),
          this.#stop.clone(),
          grace,
          options.signal,
        ),
      );
    }
    while (true) {
      const done = await this.#stop.done.receive();
      if (done !== null) {
        await this.#stop.done.send(done.clone());
        return done;
      }
    }
  }

  // Returns a `using` guard that stops this child's process group with the same SIGTERM -> grace
  // -> SIGKILL sequence if dropped while the child is still running (for example when the owning
  // task is cancelled). Refused when the child shares this process's group.
  stopOnCancel(options: StopOptions = {}): ChildStopGuard throws IoError {
    if (!this.ownGroup) {
      let err = new IoError(
        "child.stopOnCancel() requires a child spawned in its own process group (pass { processGroup: true } or { detached: true } to spawn)",
      );
      err.code = "EINVAL";
      err.syscall = "kill";
      throw err;
    }
    if (!isValidProcessGroupId(this.pid)) {
      let err = new IoError(
        "child.stopOnCancel() requires a valid child pid (2..2147483647)",
      );
      err.code = "EINVAL";
      err.syscall = "kill";
      throw err;
    }
    const grace = options.grace ?? 5000;
    if (grace < 0) {
      let err = new IoError("stop() grace must be non-negative");
      err.code = "ERR_INVALID_ARG_VALUE";
      throw err;
    }
    return new ChildStopGuard(this.#child.clone(), this.#stop.clone(), grace);
  }
}

// Starts a command with its arguments and gives the running child at once, its streams piped
// unless options.stdio says otherwise.
function spawnChildProcess(
  command: string,
  args: string[] = [],
  options: SpawnOptions = {},
): ChildProcess throws IoError {
  const stdio = options.stdio ?? "pipe";
  const modes: [StdioMode, StdioMode, StdioMode] =
    typeof stdio === "string" ? [stdio, stdio, stdio] : stdio;
  const ownGroup = options.processGroup === true || options.detached === true;
  const stopGrace = options.stopGrace ?? 5000;
  if (stopGrace < 0) {
    let err = new IoError("spawn() stopGrace must be non-negative");
    err.code = "ERR_INVALID_ARG_VALUE";
    throw err;
  }
  const child = bunSpawn([command, ...args], {
    cwd: options.cwd,
    env: options.env,
    stdio: modes,
    detached: ownGroup,
  });
  const stopState = shared(new StopState());
  const signal = options.signal;
  if (signal !== null) {
    const watchChild = child.clone();
    const watchStop = stopState.clone();
    setTimeout(
      () =>
        watchAbortStop(
          watchChild.clone(),
          watchStop.clone(),
          ownGroup,
          signal.clone(),
          stopGrace,
        ),
      0,
    );
  }
  return new ChildProcess(child, ownGroup, stopState);
}

export { spawnChildProcess as spawn };

// The executable file a command names, as an absolute path: a path given with a slash, or the
// first on PATH; null when there is none. Fish's own, so only `std:child_process` exports it.
export function which(command: string): string | null {
  return bunWhich(command);
}
