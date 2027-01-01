import { which as bunWhich } from "bun";

declare function fsh_rt_signal_name(n: i64): Ptr<u8>;
declare function fsh_rt_kill(pid: i64, signal: i64): i64;
declare function fsh_rt_spawn_write(fd: i64, data: Ptr<u8>, length: i64): i64;
declare function fsh_rt_fd_read(
  fd: i64,
  at: MutPtr<u8>,
  length: i64,
  position: i64,
): i64;
declare function fsh_rt_errno_keep(): void;
declare function fsh_rt_last_error(
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): i64;
declare function fsh_rt_errno_words(
  number: i64,
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): void;
declare function pipe(fds: MutPtr<i32>): i32;
declare function fcntl(fd: i32, cmd: i32, ...args: CVarArgs): i32;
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
declare function kill(pid: i32, sig: i32): i32;
declare function waitpid(pid: i32, status: MutPtr<i32>, options: i32): i32;
declare function access(path: Ptr<u8>, mode: i32): i32;
declare function sysconf(name: i32): i64;
declare function setpgid(pid: i32, pgid: i32): i32;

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

const STREAM_CHUNK_BYTES: i64 = 4096;
const STREAM_CHANNEL_CAPACITY: i64 = 16;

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

function streamSignalName(n: i64): string {
  return unsafe {
    fsh_rt_signal_name(n).isNull()
      ? "SIG" + n
      : fromCString(fsh_rt_signal_name(n))
  };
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

function streamCloseFd(fd: i32): void {
  if (fd >= 0)
    unsafe {
      close(fd);
    }
}

function streamSetCloexec(fd: i32): void {
  if (fd >= 0)
    unsafe {
      fcntl(fd, 2, 1 as i32);
    }
}

function streamCstrBytes(s: string): u8[] {
  let bytes = new TextEncoder().encode(s);
  bytes.push(0 as u8);
  return bytes;
}

function streamNulFree(s: string, what: string): void throws IoError {
  if (!s.includes("\0")) return;
  let bad = new IoError(
    "The " +
      what +
      " must be a string without null bytes. Received " +
      JSON.stringify(s),
  );
  bad.code = "ERR_INVALID_ARG_VALUE";
  throw bad;
}

function streamIsExecutable(path: string): boolean {
  if (path === "" || path.includes("\0")) return false;
  const bytes = streamCstrBytes(path);
  return unsafe { access(ptrOf(bytes[0]!), 1) === 0 };
}

function streamResolveExecutable(
  command: string,
  pathEnv: string,
): string | null {
  if (command === "" || command.includes("\0")) return null;
  if (command.includes("/"))
    return streamIsExecutable(command) ? command : null;
  for (const dir of pathEnv.split(":")) {
    if (dir === "") continue;
    const candidate = dir.endsWith("/") ? dir + command : dir + "/" + command;
    if (streamIsExecutable(candidate)) return candidate;
  }
  return null;
}

// Holds the running child's pid, pipe descriptors, exit status, and bounded output channels.
// Each piped output stream is pumped on the blocking pool once its reader attaches, decoded
// with a streaming UTF-8 TextDecoder, and pushed to a bounded Channel with backpressure. When
// child.exited is awaited without a reader attached, unconsumed pipes are drained to EOF so the
// child can finish without blocking on a full pipe.
class StreamChildState {
  readonly pid: i64;
  readonly ownGroup: boolean;
  readonly exitStarted: Atomic<boolean> = new Atomic(false);
  readonly status: Atomic<i64> = new Atomic(-1);
  readonly signal: Atomic<i64> = new Atomic(0);
  readonly ended: Atomic<boolean> = new Atomic(false);
  readonly killed: Atomic<boolean> = new Atomic(false);
  readonly exit: Channel<i64> = new Channel<i64>(1);
  readonly outFd: Atomic<i64>;
  readonly errFd: Atomic<i64>;
  readonly outChan: Channel<string> = new Channel<string>(
    STREAM_CHANNEL_CAPACITY,
  );
  readonly errChan: Channel<string> = new Channel<string>(
    STREAM_CHANNEL_CAPACITY,
  );
  readonly outConsumed: Atomic<boolean> = new Atomic(false);
  readonly errConsumed: Atomic<boolean> = new Atomic(false);
  readonly outAbandoned: Atomic<boolean> = new Atomic(false);
  readonly errAbandoned: Atomic<boolean> = new Atomic(false);
  readonly input: Atomic<i64>;
  readonly pending: Lock<u8[]> = new Lock<u8[]>([]);
  readonly writing: Semaphore = new Semaphore(1);
  readonly failed: Atomic<i64> = new Atomic(0);

  constructor(
    pid: i64,
    inFd: i64,
    outFd: i64,
    errFd: i64,
    ownGroup: boolean = false,
  ) {
    this.pid = pid;
    this.input = new Atomic(inFd);
    this.outFd = new Atomic(outFd);
    this.errFd = new Atomic(errFd);
    this.ownGroup = ownGroup;
    if (outFd < 0) this.outChan.close();
    if (errFd < 0) this.errChan.close();
  }

  [Symbol.dispose](): void {
    const infd = this.input.exchange(-1);
    if (infd >= 0) streamCloseFd(infd as i32);
    const ofd = this.outFd.exchange(-1);
    if (ofd >= 0) streamCloseFd(ofd as i32);
    const efd = this.errFd.exchange(-1);
    if (efd >= 0) streamCloseFd(efd as i32);
    if (!this.exitStarted.load() && !this.ended.load() && this.pid > 0) {
      let statusBox: i32[] = [0];
      const pid = this.pid as i32;
      const w = unsafe { waitpid(pid, mutPtrOf(statusBox[0]!), 1) };
      if (w === 0) {
        setTimeout(() => streamReapDropped(pid), 0);
      }
    }
  }
}

async function streamReapDropped(pid: i32): Promise<void> {
  const _status = await spawnBlocking(() => streamWaitPidBlocking(pid));
}

function streamReadPipeChunk(fd: i32): u8[] {
  let buf: u8[] = new Array(STREAM_CHUNK_BYTES as usize).fill(0 as u8);
  const n = unsafe {
    fsh_rt_fd_read(fd as i64, mutPtrOf(buf[0]!), STREAM_CHUNK_BYTES, -1)
  };
  if (n > 0) {
    let out: u8[] = [];
    out.reserve(n);
    for (let i: usize = 0; i < (n as usize); i++) out.push(buf[i]!);
    return out;
  }
  return [];
}

function streamDrainPipeToEof(fd: i32): void {
  let buf: u8[] = new Array(STREAM_CHUNK_BYTES as usize).fill(0 as u8);
  while (true) {
    const n = unsafe {
      fsh_rt_fd_read(fd as i64, mutPtrOf(buf[0]!), STREAM_CHUNK_BYTES, -1)
    };
    if (n <= 0) break;
  }
  streamCloseFd(fd);
}

function streamWaitPidBlocking(pid: i32): i32 {
  let statusBox: i32[] = [0];
  let codeBuf: u8[] = new Array(32).fill(0 as u8);
  let textBuf: u8[] = new Array(200).fill(0 as u8);
  while (true) {
    let w: i32;
    unsafe {
      w = waitpid(pid, mutPtrOf(statusBox[0]!), 0);
      if (w < 0) fsh_rt_errno_keep();
    }
    if (w === pid) return statusBox[0]!;
    if (w < 0) {
      const err = unsafe {
        fsh_rt_last_error(mutPtrOf(codeBuf[0]!), 32, mutPtrOf(textBuf[0]!), 200)
      };
      if (err === 4) continue;
      return -1;
    }
    return -1;
  }
}

async function streamDeliverChunk(
  chan: Channel<string>,
  abandoned: Ref<Atomic<boolean>>,
  text: string,
): Promise<void> {
  if (text === "" || abandoned.load()) return;
  const unsent = chan.trySend(text);
  if (unsent === null) return;
  if (abandoned.load() || chan.isClosed) return;
  await chan.send(unsent);
}

async function streamDrainUnread(
  state: shared<StreamChildState>,
  fd: i32,
  err: boolean,
): Promise<void> {
  await spawnBlocking(() => streamDrainPipeToEof(fd));
  if (err) state.errChan.close();
  else state.outChan.close();
}

async function streamPumpPipe(
  state: shared<StreamChildState>,
  fd: i32,
  err: boolean,
): Promise<void> {
  const chan = err ? state.errChan.clone() : state.outChan.clone();
  const decoder = new TextDecoder();
  while (true) {
    const isAbandoned = err
      ? state.errAbandoned.load()
      : state.outAbandoned.load();
    if (isAbandoned) {
      await spawnBlocking(() => streamDrainPipeToEof(fd));
      chan.close();
      return;
    }
    const bytes = await spawnBlocking(() => streamReadPipeChunk(fd));
    if (bytes.length === 0) {
      streamCloseFd(fd);
      const empty: u8[] = [];
      const tail = decoder.decode(empty, { stream: false });
      if (tail !== "") {
        if (err) {
          await streamDeliverChunk(chan.clone(), state.errAbandoned, tail);
        } else {
          await streamDeliverChunk(chan.clone(), state.outAbandoned, tail);
        }
      }
      chan.close();
      return;
    }
    const text = decoder.decode(bytes, { stream: true });
    if (text !== "") {
      if (err) {
        await streamDeliverChunk(chan.clone(), state.errAbandoned, text);
      } else {
        await streamDeliverChunk(chan.clone(), state.outAbandoned, text);
      }
    }
  }
}

async function streamWaitExit(state: shared<StreamChildState>): Promise<void> {
  const pid = state.pid as i32;
  const rawStatus = await spawnBlocking(() => streamWaitPidBlocking(pid));
  let code: i64 = 1;
  if (rawStatus >= 0) {
    const termSig = rawStatus & 0x7f;
    if (termSig === 0) {
      const exitStatus = ((rawStatus >> 8) & 0xff) as i64;
      state.status.store(exitStatus);
      state.signal.store(0);
      code = exitStatus;
    } else if (termSig !== 0x7f) {
      const sigNum = termSig as i64;
      state.status.store(-1);
      state.signal.store(sigNum);
      code = 128 + sigNum;
    }
  } else {
    state.status.store(-1);
    state.signal.store(0);
  }
  state.ended.store(true);
  await state.exit.send(code);
}

async function streamEnsureExitStarted(
  state: shared<StreamChildState>,
): Promise<void> {
  if (state.exitStarted.exchange(true)) return;
  spawn(streamWaitExit(state));
}

async function streamAwaitExitOnly(
  state: shared<StreamChildState>,
): Promise<i64> {
  await streamEnsureExitStarted(state.clone());
  while (true) {
    const code = await state.exit.receive();
    if (code !== null) {
      await state.exit.send(code);
      return code;
    }
  }
}

async function streamChildExited(
  state: shared<StreamChildState>,
): Promise<i64> {
  await streamEnsureExitStarted(state.clone());
  if (!state.outConsumed.load()) {
    const ofd = state.outFd.exchange(-1);
    if (ofd >= 0) spawn(streamDrainUnread(state.clone(), ofd as i32, false));
  }
  if (!state.errConsumed.load()) {
    const efd = state.errFd.exchange(-1);
    if (efd >= 0) spawn(streamDrainUnread(state.clone(), efd as i32, true));
  }
  return await streamAwaitExitOnly(state);
}

async function streamStartPipe(
  state: shared<StreamChildState>,
  err: boolean,
): Promise<void> {
  await streamEnsureExitStarted(state.clone());
  const fd = err ? state.errFd.exchange(-1) : state.outFd.exchange(-1);
  if (fd >= 0) spawn(streamPumpPipe(state, fd as i32, err));
}

async function* streamOutput(
  state: shared<StreamChildState>,
  err: boolean,
): AsyncGenerator<string> {
  await streamStartPipe(state.clone(), err);
  const chan = err ? state.errChan.clone() : state.outChan.clone();
  try {
    while (true) {
      const chunk = await chan.receive();
      if (chunk === null) break;
      yield chunk;
    }
  } finally {
    if (err) state.errAbandoned.store(true);
    else state.outAbandoned.store(true);
    while (chan.tryReceive() !== null) {}
  }
}

function streamSinkError(errno: i64): IoError {
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(errno, mutPtrOf(code[0]!), 32, mutPtrOf(text[0]!), 200);
  }
  const name = unsafe { fromCString(ptrOf(code[0]!)) };
  let e = new IoError(
    name + ": " + unsafe { fromCString(ptrOf(text[0]!)) } + ", write",
  );
  e.code = name;
  e.syscall = "write";
  return e;
}

function streamWriteBlocking(fd: i64, bytes: u8[], closing: boolean): i64 {
  let failed: i64 = 0;
  const n = bytes.length as i64;
  if (n > 0) {
    if (fd < 0) failed = 32;
    else failed = unsafe { fsh_rt_spawn_write(fd, ptrOf(bytes[0]!), n) };
  }
  if (closing && fd >= 0) streamCloseFd(fd as i32);
  return failed;
}

async function streamSinkSent(
  state: shared<StreamChildState>,
  closing: boolean,
): Promise<i64> {
  const _turn = await state.writing.acquire();
  const before = state.failed.load();
  if (before !== 0) return -before;
  const bytes = state.pending.update((p): u8[] => p.splice(0));
  const n = bytes.length as i64;
  const fd = closing ? state.input.exchange(-1) : state.input.load();
  const failed = await spawnBlocking(() =>
    streamWriteBlocking(fd, bytes, closing),
  );
  if (failed !== 0) return -failed;
  return n;
}

async function streamSinkSend(
  state: shared<StreamChildState>,
  closing: boolean,
): Promise<i64> throws IoError {
  await streamEnsureExitStarted(state.clone());
  const n = await spawn(streamSinkSent(state.clone(), closing));
  if (n >= 0) return n;
  state.failed.store(0);
  throw streamSinkError(-n);
}

function streamExitCodeOf(state: Ref<shared<StreamChildState>>): i64 | null {
  const status = state.status.load();
  return state.ended.load() && status >= 0 ? status : null;
}

function streamSignalCodeOf(
  state: Ref<shared<StreamChildState>>,
): string | null {
  const n = state.signal.load();
  return n === 0 ? null : streamSignalName(n);
}

async function childExitOf(
  state: shared<StreamChildState>,
): Promise<ChildExit> {
  const _code = await streamAwaitExitOnly(state.clone());
  return {
    code: streamExitCodeOf(state),
    signal: streamSignalCodeOf(state),
  };
}

async function runStopChild(
  state: shared<StreamChildState>,
  stopState: shared<StopState>,
  grace: i64,
  signal: AbortSignal | null,
): Promise<void> {
  const pgid = state.pid;
  const waitState = state.clone();
  const checkState = state.clone();
  let result: ChildExit;
  try {
    result = await stopProcessGroup(
      pgid,
      () => childExitOf(waitState.clone()),
      () => checkState.ended.load(),
      { grace, signal },
    );
  } catch (_e) {
    result = await childExitOf(state);
  }
  await stopState.done.send(result);
}

async function watchAbortStop(
  state: shared<StreamChildState>,
  stopState: shared<StopState>,
  ownGroup: boolean,
  signal: AbortSignal,
  grace: i64,
): Promise<void> {
  if (!signal.aborted) {
    try {
      const _done = await select([streamAwaitExitOnly(state.clone()), signal]);
      return;
    } catch (_e) {
      // Signal aborted while child was running.
    }
  }
  if (state.ended.load()) return;
  if (ownGroup) {
    if (!stopState.started.exchange(true)) {
      await runStopChild(state, stopState, grace, null);
    }
  } else {
    const n = childSignalNumber("SIGTERM");
    if (unsafe { fsh_rt_kill(state.pid, n) } === 0) state.killed.store(true);
  }
}

// A disposable guard that stops a child's process group (SIGTERM, then SIGKILL after grace)
// when dropped while the child is still running, including when the owning task is cancelled.
export class ChildStopGuard {
  #state: shared<StreamChildState>;
  #stop: shared<StopState>;
  #grace: i64;

  constructor(
    state: shared<StreamChildState>,
    stop: shared<StopState>,
    grace: i64,
  ) {
    this.#state = state;
    this.#stop = stop;
    this.#grace = grace;
  }

  [Symbol.dispose](): void {
    if (this.#state.ended.load()) return;
    if (!this.#stop.started.exchange(true)) {
      const state = this.#state.clone();
      const stop = this.#stop.clone();
      const grace = this.#grace;
      setTimeout(
        () => runStopChild(state.clone(), stop.clone(), grace, null),
        0,
      );
    }
  }
}

// A running child's stdin, when spawn piped it. Unlike Node's, write and end are awaited, since
// they send on the blocking pool; a write has gone to the child once its await ends.
export class ChildStdin {
  #state: shared<StreamChildState>;

  constructor(state: shared<StreamChildState>) {
    this.#state = state;
  }

  async write(chunk: string | u8[]): Promise<boolean> throws IoError {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    this.#state.pending.update((p) => {
      for (const b of bytes) p.push(b);
    });
    const _sent = await streamSinkSend(this.#state.clone(), false);
    return true;
  }

  // Sends the last chunk, if given, and closes the pipe, so the child reads to its end.
  async end(chunk: string | u8[] | null = null): Promise<void> throws IoError {
    if (chunk !== null) {
      const bytes =
        typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
      this.#state.pending.update((p) => {
        for (const b of bytes) p.push(b);
      });
    }
    const _sent = await streamSinkSend(this.#state.clone(), true);
  }
}

// A child spawn started, running beside the program. stdout and stderr yield decoded UTF-8 text
// chunks as they arrive while the child runs, and exited resolves to the exit code (or 128 +
// terminating signal number).
export class ChildProcess {
  readonly pid: i64;
  readonly stdin: ChildStdin;
  readonly ownGroup: boolean;
  #state: shared<StreamChildState>;
  #stop: shared<StopState>;

  constructor(
    state: shared<StreamChildState>,
    ownGroup: boolean = false,
    stop: shared<StopState> = shared(new StopState()),
  ) {
    this.pid = state.pid;
    this.stdin = new ChildStdin(state.clone());
    this.ownGroup = ownGroup;
    this.#state = state;
    this.#stop = stop;
  }

  // The child's exit code, or 128 and the signal that ended it.
  get exited(): Promise<i64> {
    return streamChildExited(this.#state.clone());
  }

  get exitCode(): i64 | null {
    return streamExitCodeOf(this.#state);
  }

  get signalCode(): string | null {
    return streamSignalCodeOf(this.#state);
  }

  get killed(): boolean {
    return this.#state.killed.load();
  }

  get stdout(): Dyn<AsyncGenerator<string>> {
    this.#state.outConsumed.store(true);
    return streamOutput(this.#state.clone(), false);
  }

  get stderr(): Dyn<AsyncGenerator<string>> {
    this.#state.errConsumed.store(true);
    return streamOutput(this.#state.clone(), true);
  }

  // Sends the child a signal, SIGTERM unless named, giving whether it was sent.
  kill(signal: string | i64 = "SIGTERM"): boolean {
    if (this.#state.ended.load()) return this.#state.killed.load();
    const n = typeof signal === "string" ? childSignalNumber(signal) : signal;
    if (unsafe { fsh_rt_kill(this.pid, n) } === 0)
      this.#state.killed.store(true);
    return this.#state.killed.load();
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
      let err = new IoError(
        "child.stop() requires a valid child pid (2..2147483647)",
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
    if (this.#state.ended.load()) {
      return {
        code: streamExitCodeOf(this.#state),
        signal: streamSignalCodeOf(this.#state),
      };
    }
    await streamEnsureExitStarted(this.#state.clone());
    if (!this.#stop.started.exchange(true)) {
      spawn(
        runStopChild(
          this.#state.clone(),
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
    return new ChildStopGuard(this.#state.clone(), this.#stop.clone(), grace);
  }
}

// Starts a command with its arguments and gives the running child at once, its streams piped
// unless options.stdio says otherwise.
function spawnChildProcess(
  command: string,
  args: string[] = [],
  options: SpawnOptions = {},
): ChildProcess throws IoError {
  if (command === "") throw new IoError("cmd must not be empty");
  streamNulFree(command, "argument 'args[0]'");
  for (let i: usize = 0; i < args.length; i++)
    streamNulFree(args[i]!, "argument 'args[" + (i + 1) + "]'");
  const cwd = options.cwd ?? "";
  if (cwd !== "") streamNulFree(cwd, "property 'options.cwd'");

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

  let pathEnv = process.env.PATH ?? "";
  let envPairs: string[] = [];
  const givenEnv: Ref<{ [name: string]: string } | null> = options.env;
  if (givenEnv !== null) {
    for (const [key, value] of Object.entries(givenEnv)) {
      streamNulFree(key, "property 'options.env['" + key + "']'");
      streamNulFree(value, "property 'options.env['" + key + "']'");
      if (key === "PATH") pathEnv = value;
      envPairs.push(key + "=" + value);
    }
  } else {
    for (const [key, value] of Object.entries(process.env)) {
      envPairs.push(key + "=" + value);
    }
  }

  const exePath =
    givenEnv === null
      ? (bunWhich(command) ?? streamResolveExecutable(command, pathEnv))
      : streamResolveExecutable(command, pathEnv);
  if (exePath === null) {
    let missing = new IoError(
      'Executable not found in $PATH: "' + command + '"',
    );
    missing.code = "ENOENT";
    missing.path = command;
    throw missing;
  }

  if (cwd !== "") {
    const cwdCheck = streamCstrBytes(cwd);
    const ok = unsafe { access(ptrOf(cwdCheck[0]!), 1) === 0 };
    if (!ok) {
      let bad = new IoError("ENOENT: no such file or directory, chdir");
      bad.code = "ENOENT";
      bad.path = cwd;
      throw bad;
    }
  }

  let inPipe: i32[] = [-1, -1];
  let outPipe: i32[] = [-1, -1];
  let errPipe: i32[] = [-1, -1];
  if (modes[0] === "pipe") {
    if (unsafe { pipe(mutPtrOf(inPipe[0]!)) } !== 0) {
      let err = new IoError("pipe failed for stdin");
      err.code = "EMFILE";
      throw err;
    }
    streamSetCloexec(inPipe[0]!);
    streamSetCloexec(inPipe[1]!);
  }
  if (modes[1] === "pipe") {
    if (unsafe { pipe(mutPtrOf(outPipe[0]!)) } !== 0) {
      streamCloseFd(inPipe[0]!);
      streamCloseFd(inPipe[1]!);
      let err = new IoError("pipe failed for stdout");
      err.code = "EMFILE";
      throw err;
    }
    streamSetCloexec(outPipe[0]!);
    streamSetCloexec(outPipe[1]!);
  }
  if (modes[2] === "pipe") {
    if (unsafe { pipe(mutPtrOf(errPipe[0]!)) } !== 0) {
      streamCloseFd(inPipe[0]!);
      streamCloseFd(inPipe[1]!);
      streamCloseFd(outPipe[0]!);
      streamCloseFd(outPipe[1]!);
      let err = new IoError("pipe failed for stderr");
      err.code = "EMFILE";
      throw err;
    }
    streamSetCloexec(errPipe[0]!);
    streamSetCloexec(errPipe[1]!);
  }

  const exeBuf = streamCstrBytes(exePath);
  const cwdBuf = cwd !== "" ? streamCstrBytes(cwd) : streamCstrBytes(".");
  const devNullBuf = streamCstrBytes("/dev/null");

  let argBufs: u8[][] = [streamCstrBytes(command)];
  for (const a of args) argBufs.push(streamCstrBytes(a));
  let argvPtrs: Ptr<u8>[] = [];
  unsafe {
    for (let i: usize = 0; i < argBufs.length; i++)
      argvPtrs.push(ptrOf(argBufs[i]![0]!));
    argvPtrs.push(nullPtr<u8>());
  }

  let envBufs: u8[][] = [];
  for (const p of envPairs) envBufs.push(streamCstrBytes(p));
  let envPtrs: Ptr<u8>[] = [];
  unsafe {
    for (let i: usize = 0; i < envBufs.length; i++)
      envPtrs.push(ptrOf(envBufs[i]![0]!));
    envPtrs.push(nullPtr<u8>());
  }

  const inMode: i32 = modes[0] === "pipe" ? 0 : modes[0] === "inherit" ? 1 : 2;
  const outMode: i32 = modes[1] === "pipe" ? 0 : modes[1] === "inherit" ? 1 : 2;
  const errMode: i32 = modes[2] === "pipe" ? 0 : modes[2] === "inherit" ? 1 : 2;
  const hasCwd = cwd !== "";
  const rawMax = unsafe { sysconf(process.platform === "darwin" ? 5 : 4) };
  const closeTop: i32 = rawMax > 3 && rawMax < 4096 ? (rawMax as i32) : 4096;

  const pid = unsafe { fork() };
  if (pid < 0) {
    streamCloseFd(inPipe[0]!);
    streamCloseFd(inPipe[1]!);
    streamCloseFd(outPipe[0]!);
    streamCloseFd(outPipe[1]!);
    streamCloseFd(errPipe[0]!);
    streamCloseFd(errPipe[1]!);
    let err = new IoError("fork failed");
    err.code = "EAGAIN";
    throw err;
  }

  if (pid === 0) {
    unsafe {
      if (ownGroup) setpgid(0, 0);
      if (inMode === 0) {
        if (inPipe[0]! === 0) fcntl(0, 2, 0);
        else dup2(inPipe[0]!, 0);
      } else if (inMode === 2) {
        const dn = open(ptrOf(devNullBuf[0]!), 0);
        if (dn >= 0) {
          if (dn === 0) fcntl(0, 2, 0);
          else dup2(dn, 0);
          if (dn > 2) close(dn);
        }
      }
      if (outMode === 0) {
        if (outPipe[1]! === 1) fcntl(1, 2, 0);
        else dup2(outPipe[1]!, 1);
      } else if (outMode === 2) {
        const dn = open(ptrOf(devNullBuf[0]!), 1);
        if (dn >= 0) {
          if (dn === 1) fcntl(1, 2, 0);
          else dup2(dn, 1);
          if (dn > 2) close(dn);
        }
      }
      if (errMode === 0) {
        if (errPipe[1]! === 2) fcntl(2, 2, 0);
        else dup2(errPipe[1]!, 2);
      } else if (errMode === 2) {
        const dn = open(ptrOf(devNullBuf[0]!), 1);
        if (dn >= 0) {
          if (dn === 2) fcntl(2, 2, 0);
          else dup2(dn, 2);
          if (dn > 2) close(dn);
        }
      }
      for (let fd: i32 = 3; fd < closeTop; fd++) close(fd);
      if (inPipe[0]! >= closeTop) close(inPipe[0]!);
      if (inPipe[1]! >= closeTop) close(inPipe[1]!);
      if (outPipe[0]! >= closeTop) close(outPipe[0]!);
      if (outPipe[1]! >= closeTop) close(outPipe[1]!);
      if (errPipe[0]! >= closeTop) close(errPipe[0]!);
      if (errPipe[1]! >= closeTop) close(errPipe[1]!);
      if (hasCwd && chdir(ptrOf(cwdBuf[0]!)) !== 0) _exit(127);
      execve(ptrOf(exeBuf[0]!), ptrOf(argvPtrs[0]!), ptrOf(envPtrs[0]!));
      _exit(127);
    }
  }

  streamCloseFd(inPipe[0]!);
  streamCloseFd(outPipe[1]!);
  streamCloseFd(errPipe[1]!);
  if (ownGroup) {
    unsafe {
      setpgid(pid, pid);
    }
  }

  const state = shared(
    new StreamChildState(
      pid as i64,
      inPipe[1]! as i64,
      outPipe[0]! as i64,
      errPipe[0]! as i64,
      ownGroup,
    ),
  );
  const stopState = shared(new StopState());
  const signal = options.signal;
  if (signal !== null) {
    const watchState = state.clone();
    const watchStop = stopState.clone();
    setTimeout(
      () =>
        watchAbortStop(
          watchState.clone(),
          watchStop.clone(),
          ownGroup,
          signal.clone(),
          stopGrace,
        ),
      0,
    );
  }
  return new ChildProcess(state, ownGroup, stopState);
}

export { spawnChildProcess as spawn };

// The executable file a command names, as an absolute path: a path given with a slash, or the
// first on PATH; null when there is none. Fish's own, so only `std:child_process` exports it.
export function which(command: string): string | null {
  return bunWhich(command);
}
