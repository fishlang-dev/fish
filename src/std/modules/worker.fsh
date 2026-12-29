// Fish code run in a child process: `spawnWorker<Send, Receive>("./job.fsh")` starts this program's
// binary again to run the module's `worker` function, the compiler having linked that module in and
// passed its `worker` here, so a crash, a leak or a runaway loop there ends that process alone.
// Messages cross a Unix socket as lines of JSON, the parent sending Send and receiving Receive and
// the worker the other way round. The child's stdout and stderr are this process's own.
import { mkdtempSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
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

// What a `spawnWorker(path)` call is lowered to: `number` tells the child which module's worker to
// run, and `_entry` is that module's `worker`, passed so its type is checked against Send and
// Receive.
export async function spawnWorker<Send, Receive>(
  number: i64,
  _entry: (parent: WorkerChannel<Receive, Send>) => Promise<void>,
): Promise<Worker<Send, Receive>> throws IoError {
  const dir = mkdtempSync(tmpdir() + "/fish-worker-");
  const path = dir + "/socket";
  const listener: UnixListener = await UnixListener.bind(path);
  const vars: { [name: string]: string } = {
    ...process.env,
    FISH_WORKER: String(number),
    FISH_WORKER_SOCKET: path,
  };
  const child = spawnProcess([execPath()], {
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
