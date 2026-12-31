// Fish code run in a child process: `spawnWorker<Send, Receive>("./job.fsh")` starts this program's
// binary again to run the module's `worker` function, the compiler having linked that module in and
// passed its `worker` here, so a crash, a leak or a runaway loop there ends that process alone.
// Messages cross a Unix socket as lines of JSON, the parent sending Send and receiving Receive and
// the worker the other way round. The child's stdout and stderr are this process's own.
import { mkdtempSync, rmSync } from "std:fs";
import { availableParallelism, tmpdir } from "std:os";
import { env, execPath, exit } from "std:process";
import { spawn as spawnProcess, Subprocess } from "bun";

// An end's socket and its turn to write, shut down once the last channel holding it closes or is
// dropped: a dropped send may still be writing, and holds the stream too.
class End {
  stream: UnixStream;
  gate: Semaphore = new Semaphore(1);

  constructor(stream: UnixStream) {
    this.stream = stream;
  }

  [Symbol.dispose](): void {
    this.stream.shutdown("both");
  }
}

// Maximum single message size (64 MiB) accepted from a worker channel.
const MAX_MESSAGE_BYTES: i64 = 67108864;

// One end of a worker's connection: send gives the other end a message, and receive waits for the
// next, null once the other end has closed it or its process has ended.
export class WorkerChannel<Send, Receive> {
  // Empty once closed.
  #end: shared<End>[];
  #pending: u8[] = [];
  #at: usize = 0;

  constructor(stream: UnixStream) {
    this.#end = [shared(new End(stream))];
  }

  // A send dropped part way, as one losing a race with a timeout is, still finishes its message, and
  // the next one waits for that.
  async send(this: Mut<this>, message: Send): Promise<void> throws IoError {
    const line = new TextEncoder().encode(JSON.stringify(message) + "\n");
    await this.__sendRaw(line);
  }

  async __sendRaw(this: Mut<this>, line: u8[]): Promise<void> throws IoError {
    if (this.#end.length === 0)
      throw new IoError("the worker channel is closed");
    const end: Ref<shared<End>> = this.#end[0];
    const permit = await end.gate.acquire();
    await spawn(written(end.stream.clone(), line, permit));
  }

  async receive(
    this: Mut<this>,
  ): Promise<Receive | null> throws IoError | JsonError {
    let scan = this.#at;
    while (true) {
      const n = this.#pending.length;
      let found: i64 = -1;
      for (let i = scan; i < n; i++) {
        if (this.#pending[i] === 10) {
          found = i as i64;
          break;
        }
      }
      if (found >= 0) {
        const start = this.#at as i64;
        if (found - start > MAX_MESSAGE_BYTES)
          throw new IoError(
            "the worker message exceeded the 64 MiB size limit",
          );
        const line = new TextDecoder().decode(
          this.#pending.slice(start, found),
        );
        this.#at = (found + 1) as usize;
        if (this.#at === this.#pending.length) {
          this.#pending = [];
          this.#at = 0;
        } else if (this.#at >= 65536 && this.#at * 2 >= this.#pending.length) {
          this.#pending = this.#pending.slice(this.#at as i64);
          this.#at = 0;
        }
        return JSON.parse<Receive>(line);
      }
      if ((n as i64) - (this.#at as i64) > MAX_MESSAGE_BYTES)
        throw new IoError("the worker message exceeded the 64 MiB size limit");
      if (this.#end.length === 0) return null;
      const end: Ref<shared<End>> = this.#end[0];
      const more = await end.stream.read(65536);
      if (more.length === 0) return null;
      scan = n;
      for (const b of more) this.#pending.push(b);
    }
  }

  // Closes this end; the other end's receive then gives null.
  close(this: Mut<this>): void {
    this.#end = [];
  }
}

// Ends the connection when a write stops part way, by a panic, as nothing sent after it could be read.
class Whole {
  stream: UnixStream;
  over: boolean = false;

  constructor(stream: UnixStream) {
    this.stream = stream;
  }

  [Symbol.dispose](): void {
    if (!this.over) this.stream.shutdown("both");
  }
}

async function written(
  stream: UnixStream,
  line: u8[],
  _permit: Permit,
): Promise<void> throws IoError {
  using whole = new Whole(stream.clone());
  try {
    await stream.write(line);
  } catch (e) {
    whole.over = true;
    throw e;
  }
  whole.over = true;
}

// A worker spawnWorker started: its channel's send, receive and close, and its process's exit.
export class Worker<Send, Receive> {
  readonly pid: i64;
  #channel: WorkerChannel<Send, Receive>;
  #child: Subprocess;

  constructor(channel: WorkerChannel<Send, Receive>, child: Subprocess) {
    this.pid = child.pid;
    this.#channel = channel;
    this.#child = child;
  }

  async send(this: Mut<this>, message: Send): Promise<void> throws IoError {
    await this.#channel.send(message);
  }

  async __sendRaw(this: Mut<this>, line: u8[]): Promise<void> throws IoError {
    await this.#channel.__sendRaw(line);
  }

  async receive(
    this: Mut<this>,
  ): Promise<Receive | null> throws IoError | JsonError {
    return await this.#channel.receive();
  }

  close(this: Mut<this>): void {
    this.#channel.close();
  }

  // The worker's exit code, or 128 and the signal that ended it; a panic there gives 101.
  get exited(): Promise<i64> {
    return this.#child.exited;
  }

  kill(signal: string | i64 = "SIGTERM"): void {
    this.#child.kill(signal);
  }
}

async function abortOnExit(
  exited: Promise<i64>,
  ended: AbortController,
): Promise<void> {
  await exited;
  ended.abort();
}

async function accepted(
  listener: Ref<UnixListener>,
  signal: AbortSignal,
): Promise<UnixStream | null> {
  try {
    return await listener.accept(signal);
  } catch (_e) {
    return null;
  }
}

async function spawnWorkerCommand<Send, Receive>(
  cmd: string[],
  number: i64,
): Promise<Worker<Send, Receive>> throws IoError {
  const dir = mkdtempSync(tmpdir() + "/fish-worker-");
  const path = dir + "/socket";
  const listener: UnixListener = await UnixListener.bind(path);
  const vars: { [name: string]: string } = {
    ...process.env,
    FISH_WORKER: String(number),
    FISH_WORKER_SOCKET: path,
  };
  const child = spawnProcess(cmd, {
    env: vars,
    stdout: "inherit",
    stderr: "inherit",
  });
  // A child that ends before it connects, as one killed at once does, isn't waited for.
  const ended = new AbortController();
  spawn(abortOnExit(child.exited, ended.clone()));
  const stream = await accepted(listener, ended.signal);
  rmSync(dir, { recursive: true, force: true });
  if (stream === null)
    throw new IoError("the worker exited before it connected");
  return new Worker<Send, Receive>(
    new WorkerChannel<Send, Receive>(stream),
    child,
  );
}

async function spawnWorkerRaw<Send, Receive>(
  number: i64,
): Promise<Worker<Send, Receive>> throws IoError {
  return await spawnWorkerCommand<Send, Receive>([execPath()], number);
}

// What a `spawnWorker(path)` call is lowered to: `number` tells the child which module's worker to
// run, and `_entry` is that module's `worker`, passed so its type is checked against Send and
// Receive.
export async function spawnWorker<Send, Receive>(
  number: i64,
  _entry: (parent: WorkerChannel<Receive, Send>) => Promise<void>,
): Promise<Worker<Send, Receive>> throws IoError {
  return await spawnWorkerRaw<Send, Receive>(number);
}

export type WorkerErrorCode =
  | "WORKER_CRASHED"
  | "WORKER_TIMEOUT"
  | "WORKER_CLOSED"
  | "WORKER_SPAWN_FAILED"
  | "WORKER_PROTOCOL_ERROR";

// Error raised when a pooled worker job fails because its worker crashed, timed out, returned
// malformed JSON, or the pool was already shutting down.
export class WorkerError extends Error {
  readonly code: WorkerErrorCode;
  readonly exitCode: i64 | null;

  constructor(
    message: string,
    code: WorkerErrorCode = "WORKER_CRASHED",
    exitCode: i64 | null = null,
  ) {
    super(message);
    this.name = "WorkerError";
    this.code = code;
    this.exitCode = exitCode;
  }
}

export type WorkerPoolOptions = {
  size?: i64;
  timeoutMs?: i64;
  retryOnCrash?: boolean;
};

export type WorkerRunOptions = {
  timeoutMs?: i64;
  retryOnCrash?: boolean;
};

type JobOutcome<Receive> =
  | { ok: true; value: Receive }
  | { ok: false; error: WorkerError };

type PoolJob<Receive> = {
  line: u8[];
  timeoutMs: i64;
  retryOnCrash: boolean;
  retriesLeft: i64;
  reply: Channel<JobOutcome<Receive>>;
};

type PoolQueue<Receive> = {
  closed: boolean;
  handles: i64;
  queue: PoolJob<Receive>[];
  waiters: Channel<boolean>[];
  aliveWorkers: i64;
  drainWaiters: Channel<boolean>[];
};

type PoolShared<Receive> = {
  lock: Lock<PoolQueue<Receive>>;
};

type RunStep<Receive> =
  | { kind: "ok"; value: Receive }
  | { kind: "eof" }
  | { kind: "io"; message: string }
  | { kind: "json"; message: string }
  | { kind: "timeout" };

async function waitTimeout<Receive>(ms: i64): Promise<RunStep<Receive>> {
  await sleep(ms);
  return { kind: "timeout" };
}

async function runOnWorker<Send, Receive>(
  w: Mut<Worker<Send, Receive>>,
  line: u8[],
): Promise<RunStep<Receive>> {
  try {
    await w.__sendRaw(line);
    const res = await w.receive();
    if (res === null) return { kind: "eof" };
    return { kind: "ok", value: res };
  } catch (e) {
    if (e instanceof JsonError) return { kind: "json", message: e.message };
    return { kind: "io", message: e.message };
  }
}

async function exitedCode(exited: Promise<i64>): Promise<i64 | null> {
  return await exited;
}

async function exitTimeout(ms: i64): Promise<i64 | null> {
  await sleep(ms);
  return null;
}

async function reapDeadWorker<Send, Receive>(
  w: Mut<Worker<Send, Receive>>,
): Promise<i64> {
  w.close();
  const code = await Promise.race([exitedCode(w.exited), exitTimeout(200)]);
  if (code !== null) return code;
  w.kill("SIGKILL");
  return await w.exited;
}

async function terminateWorker<Send, Receive>(
  w: Mut<Worker<Send, Receive>>,
): Promise<i64> {
  w.close();
  w.kill("SIGKILL");
  return await w.exited;
}

async function shutdownWorkerGracefully<Send, Receive>(
  w: Mut<Worker<Send, Receive>>,
): Promise<i64> {
  w.close();
  const code = await Promise.race([exitedCode(w.exited), exitTimeout(5000)]);
  if (code !== null) return code;
  w.kill("SIGKILL");
  return await w.exited;
}

function shouldKeepWorker<Receive>(state: Ref<shared<PoolShared<Receive>>>): boolean {
  return state.lock.update((q): boolean => !q.closed || q.queue.length > 0);
}

async function workerSlot<Send, Receive>(
  cmd: string[],
  workerNumber: i64,
  initial: Worker<Send, Receive>,
  state: shared<PoolShared<Receive>>,
): Promise<void> {
  let current: Worker<Send, Receive>[] = [initial];

  while (true) {
    let nextJob: PoolJob<Receive>[] = [];
    let bellToWait: Channel<boolean>[] = [];
    let done = false;
    state.lock.update((q) => {
      if (q.queue.length > 0) {
        nextJob.push(q.queue.shift()!);
      } else if (q.closed) {
        done = true;
      } else {
        const bell = new Channel<boolean>(1);
        q.waiters.push(bell.clone());
        bellToWait.push(bell);
      }
    });
    if (done) break;
    if (nextJob.length === 0) {
      const _woke = await bellToWait[0].receive();
      continue;
    }

    let job = nextJob.pop()!;
    if (current.length === 0) {
      try {
        current.push(
          await spawnWorkerCommand<Send, Receive>(cmd.clone(), workerNumber),
        );
      } catch (e) {
        job.reply.trySend({
          ok: false,
          error: new WorkerError(
            `failed to spawn replacement worker: ${e.message}`,
            "WORKER_SPAWN_FAILED",
            null,
          ),
        });
        job.reply.close();
        continue;
      }
    }

    while (true) {
      let w = current.pop()!;
      let step: RunStep<Receive> = { kind: "eof" };
      if (job.timeoutMs > 0) {
        step = await Promise.race([
          runOnWorker(w, job.line.clone()),
          waitTimeout<Receive>(job.timeoutMs),
        ]);
      } else {
        step = await runOnWorker(w, job.line.clone());
      }

      if (step.kind === "ok") {
        current.push(w);
        job.reply.trySend({ ok: true, value: step.value });
        job.reply.close();
        break;
      }

      if (step.kind === "timeout") {
        await terminateWorker(w);
        job.reply.trySend({
          ok: false,
          error: new WorkerError(
            `worker job timed out after ${job.timeoutMs}ms`,
            "WORKER_TIMEOUT",
            null,
          ),
        });
        job.reply.close();
        if (shouldKeepWorker<Receive>(state)) {
          try {
            current.push(
              await spawnWorkerCommand<Send, Receive>(
                cmd.clone(),
                workerNumber,
              ),
            );
          } catch (_e) {}
        }
        break;
      }

      if (step.kind === "json") {
        await terminateWorker(w);
        job.reply.trySend({
          ok: false,
          error: new WorkerError(
            `worker returned invalid JSON: ${step.message}`,
            "WORKER_PROTOCOL_ERROR",
            null,
          ),
        });
        job.reply.close();
        if (shouldKeepWorker<Receive>(state)) {
          try {
            current.push(
              await spawnWorkerCommand<Send, Receive>(
                cmd.clone(),
                workerNumber,
              ),
            );
          } catch (_e) {}
        }
        break;
      }

      // Worker died (EOF or IO error).
      const exitCode = await reapDeadWorker(w);
      if (job.retryOnCrash && job.retriesLeft > 0) {
        job.retriesLeft -= 1;
        try {
          current.push(
            await spawnWorkerCommand<Send, Receive>(cmd.clone(), workerNumber),
          );
          continue;
        } catch (e) {
          job.reply.trySend({
            ok: false,
            error: new WorkerError(
              `worker exited with code ${exitCode} and replacement failed: ${e.message}`,
              "WORKER_SPAWN_FAILED",
              exitCode,
            ),
          });
          job.reply.close();
          break;
        }
      }

      job.reply.trySend({
        ok: false,
        error: new WorkerError(
          `worker exited with code ${exitCode} while running job`,
          "WORKER_CRASHED",
          exitCode,
        ),
      });
      job.reply.close();
      if (shouldKeepWorker<Receive>(state)) {
        try {
          current.push(
            await spawnWorkerCommand<Send, Receive>(cmd.clone(), workerNumber),
          );
        } catch (_e) {}
      }
      break;
    }
  }

  while (current.length > 0) {
    let w = current.pop()!;
    await shutdownWorkerGracefully(w);
  }

  const waitersToWake = state.lock.update((q): Channel<boolean>[] => {
    q.aliveWorkers -= 1;
    if (q.aliveWorkers === 0) {
      let out: Channel<boolean>[] = [];
      while (q.drainWaiters.length > 0) out.push(q.drainWaiters.shift()!);
      return out;
    }
    return [];
  });
  for (const bell of waitersToWake) {
    bell.trySend(true);
    bell.close();
  }
}

// A fixed-size pool of child worker processes over spawnWorker: dispatches jobs in FIFO order to
// idle workers, replaces workers that crash or time out, and drains in-flight and queued jobs at
// shutdown.
export class WorkerPool<Send, Receive> {
  readonly size: i64;
  #defaultTimeoutMs: i64;
  #defaultRetryOnCrash: boolean;
  #state: shared<PoolShared<Receive>>;

  constructor(
    size: i64,
    defaultTimeoutMs: i64,
    defaultRetryOnCrash: boolean,
    state: shared<PoolShared<Receive>>,
  ) {
    this.size = size;
    this.#defaultTimeoutMs = defaultTimeoutMs;
    this.#defaultRetryOnCrash = defaultRetryOnCrash;
    this.#state = state;
  }

  get closed(): boolean {
    return this.#state.lock.update((q): boolean => q.closed);
  }

  async run(
    this: Ref<this>,
    job: Send,
    options?: WorkerRunOptions,
  ): Promise<Receive> throws WorkerError | TypeError {
    const timeoutMs =
      options !== undefined && options.timeoutMs !== undefined
        ? options.timeoutMs
        : this.#defaultTimeoutMs;
    if (options !== undefined && options.timeoutMs !== undefined && timeoutMs <= 0)
      throw new TypeError("workerPool timeoutMs must be greater than 0");
    const retryOnCrash =
      options !== undefined && options.retryOnCrash !== undefined
        ? options.retryOnCrash
        : this.#defaultRetryOnCrash;

    const line = new TextEncoder().encode(JSON.stringify(job) + "\n");
    const reply = new Channel<JobOutcome<Receive>>(1);
    const replyTx = reply.clone();
    let accepted = false;
    let waiterToWake: Channel<boolean>[] = [];

    this.#state.lock.update((q) => {
      if (q.closed) return;
      accepted = true;
      q.queue.push({
        line,
        timeoutMs,
        retryOnCrash,
        retriesLeft: retryOnCrash ? 1 : 0,
        reply: replyTx,
      });
      if (q.waiters.length > 0) waiterToWake.push(q.waiters.shift()!);
    });

    if (!accepted)
      throw new WorkerError("the worker pool is closed", "WORKER_CLOSED", null);

    if (waiterToWake.length > 0) {
      waiterToWake[0].trySend(true);
      waiterToWake[0].close();
    }

    const outcome = await reply.receive();
    if (outcome === null)
      throw new WorkerError(
        "worker pool shut down before job completed",
        "WORKER_CLOSED",
        null,
      );
    if (!outcome.ok) throw outcome.error;
    return outcome.value;
  }

  async submit(
    this: Ref<this>,
    job: Send,
    options?: WorkerRunOptions,
  ): Promise<Receive> throws WorkerError | TypeError {
    return await this.run(job, options);
  }

  // Stops accepting new jobs, waits for all in-flight and queued jobs to complete, then closes and
  // reaps every worker process.
  async close(this: Ref<this>): Promise<void> {
    let waitersToWake: Channel<boolean>[] = [];
    let drainBell: Channel<boolean>[] = [];
    this.#state.lock.update((q) => {
      q.closed = true;
      while (q.waiters.length > 0) waitersToWake.push(q.waiters.shift()!);
      if (q.aliveWorkers > 0) {
        const bell = new Channel<boolean>(1);
        q.drainWaiters.push(bell.clone());
        drainBell.push(bell);
      }
    });
    for (const bell of waitersToWake) {
      bell.trySend(true);
      bell.close();
    }
    if (drainBell.length > 0) {
      const _done = await drainBell[0].receive();
    }
  }

  async drain(this: Ref<this>): Promise<void> {
    await this.close();
  }

  async shutdown(this: Ref<this>): Promise<void> {
    await this.close();
  }

  // Another handle on the same worker pool, sharing its workers and job queue.
  clone(this: Ref<this>): WorkerPool<Send, Receive> {
    this.#state.lock.update((q) => {
      q.handles += 1;
    });
    return new WorkerPool<Send, Receive>(
      this.size,
      this.#defaultTimeoutMs,
      this.#defaultRetryOnCrash,
      this.#state.clone(),
    );
  }

  [Symbol.dispose](this: Mut<this>): void {
    let waitersToWake: Channel<boolean>[] = [];
    this.#state.lock.update((q) => {
      q.handles -= 1;
      if (q.handles <= 0) {
        q.closed = true;
        while (q.waiters.length > 0) waitersToWake.push(q.waiters.shift()!);
      }
    });
    for (const bell of waitersToWake) {
      bell.trySend(true);
      bell.close();
    }
  }
}

async function createWorkerPool<Send, Receive>(
  cmd: string[],
  number: i64,
  options?: WorkerPoolOptions,
): Promise<WorkerPool<Send, Receive>> throws IoError | TypeError {
  const defaultSize = availableParallelism();
  const size =
    options !== undefined && options.size !== undefined
      ? options.size
      : defaultSize > 0
        ? defaultSize
        : 4;
  if (size < 1) throw new TypeError("workerPool size must be at least 1");

  const timeoutMs =
    options !== undefined && options.timeoutMs !== undefined
      ? options.timeoutMs
      : 0;
  if (options !== undefined && options.timeoutMs !== undefined && timeoutMs <= 0)
    throw new TypeError("workerPool timeoutMs must be greater than 0");

  const retryOnCrash =
    options !== undefined && options.retryOnCrash !== undefined
      ? options.retryOnCrash
      : false;

  let initial: Worker<Send, Receive>[] = [];
  try {
    for (let i: i64 = 0; i < size; i++) {
      initial.push(
        await spawnWorkerCommand<Send, Receive>(cmd.clone(), number),
      );
    }
  } catch (e) {
    while (initial.length > 0) {
      let w = initial.pop()!;
      await shutdownWorkerGracefully(w);
    }
    throw e;
  }

  const state = shared<PoolShared<Receive>>({
    lock: new Lock<PoolQueue<Receive>>({
      closed: false,
      handles: 1,
      queue: [],
      waiters: [],
      aliveWorkers: size,
      drainWaiters: [],
    }),
  });

  while (initial.length > 0) {
    const w = initial.pop()!;
    spawn(workerSlot<Send, Receive>(cmd.clone(), number, w, state.clone()));
  }

  return new WorkerPool<Send, Receive>(size, timeoutMs, retryOnCrash, state);
}

// What a `workerPool(path, options)` call is lowered to: `number` tells each child which module's
// worker to run, and `_entry` is that module's `worker`, passed so its type is checked against
// Send and Receive.
export async function workerPool<Send, Receive>(
  number: i64,
  _entry: (parent: WorkerChannel<Receive, Send>) => Promise<void>,
  options?: WorkerPoolOptions,
): Promise<WorkerPool<Send, Receive>> throws IoError | TypeError {
  return await createWorkerPool<Send, Receive>([execPath()], number, options);
}

// Internal entry point allowing tests to exercise WorkerPool over a custom worker executable
// speaking the std:worker Unix-socket JSON-lines protocol.
export async function __workerPoolWithCommand<Send, Receive>(
  cmd: string[],
  number: i64,
  options?: WorkerPoolOptions,
): Promise<WorkerPool<Send, Receive>> throws IoError | TypeError {
  return await createWorkerPool<Send, Receive>(cmd, number, options);
}

// The worker number this process was started to run, or -1 in a process no spawnWorker started.
export function __workerNumber(): i64 {
  const given = env("FISH_WORKER");
  if (given === null) return -1;
  return parseInt(given) ?? -1;
}

// Runs the worker this process was started for, then ends the process, so the program's `main`
// never goes on past it. The variables naming it are taken out of the environment first, so a
// program the worker starts isn't mistaken for a worker too.
export async function __runWorker<Send, Receive>(
  entry: (parent: WorkerChannel<Send, Receive>) => Promise<void>,
): Promise<void> {
  const path = env("FISH_WORKER_SOCKET") ?? "";
  delete process.env.FISH_WORKER;
  delete process.env.FISH_WORKER_SOCKET;
  try {
    const stream: UnixStream = await UnixStream.connect(path);
    await entry(new WorkerChannel<Send, Receive>(stream));
  } catch (e) {
    console.error("worker couldn't connect to its parent:", e.message);
    exit(1);
  }
  exit(0);
}

// Ends a process started for a worker number this build has no worker for, as a binary other than
// the one that spawned it would be, rather than run its `main` and spawn again.
export function __noWorker(): void {
  if (__workerNumber() < 0) return;
  console.error(
    "this program has no worker numbered " + (env("FISH_WORKER") ?? ""),
  );
  exit(1);
}
