// Client pool helper for long-lived `fishc worker` child processes used by `tests/run.fsh`.
// Each runner worker keeps one `fishc worker` process alive over stdin/stdout JSON lines,
// restarting it automatically if it ever crashes unexpectedly and falling back cleanly when
// the configured `fishc` binary does not support worker mode.
import { spawn as spawnChild, spawnSync } from "std:child_process";
import { rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { environment, ran, type Outcome } from "./harness.fsh";

export type WorkerRequest = {
  id: string;
  command: string;
  file: string;
  cwd?: string;
  out?: string;
  emitLlvm?: boolean;
  release?: boolean;
  overflowChecks?: boolean;
  panic?: string;
  allErrors?: boolean;
  noCache?: boolean;
  target?: string;
  sysroot?: string;
  links?: string[];
  flags?: string[];
  runtimeUnits?: string[];
  leaks?: boolean;
  debug?: boolean;
  locked?: boolean;
  offline?: boolean;
  colour?: boolean;
  errorFormat?: string;
  explain?: boolean;
  denyWarnings?: boolean;
};

export type WorkerResponse = {
  id: string;
  exitCode: i64;
  stdout: string;
  stderr: string;
};

function emptyOutcome(): Outcome {
  return {
    failed: false,
    printed: "",
    warnings: [],
    notes: [],
    stdout: "",
    stderr: "",
    exitCode: 0,
    signal: "",
    timedOut: false,
  };
}

// Translates a `fishc parse|check|build ...` CLI argument vector into a WorkerRequest,
// or returns undefined if any argument is not supported by the batch-worker protocol.
export function workerRequestFromCliArgs(
  id: string,
  args: Ref<string[]>,
  cwd: string,
): WorkerRequest | undefined {
  if (args.length < 3) return undefined;
  const cmd = args[1]!;
  if (cmd !== "build" && cmd !== "check" && cmd !== "parse") return undefined;
  let file = "";
  let out: string | undefined = undefined;
  let emitLlvm = false;
  let release = false;
  let overflowChecks: boolean | undefined = undefined;
  let panic = "unwind";
  let allErrors = false;
  let noCache = false;
  let target: string | undefined = undefined;
  let sysroot: string | undefined = undefined;
  let links: string[] = [];
  let flags: string[] = [];
  let runtimeUnits: string[] = [];
  let leaks = false;
  let debug = false;
  let locked = false;
  let offline = false;

  for (let i: usize = 2; i < args.length; i++) {
    const a = args[i]!;
    if (a === "-o" || a === "--out") {
      if (i + 1 >= args.length) return undefined;
      out = args[++i]!.clone();
    } else if (a === "--emit-llvm") {
      emitLlvm = true;
    } else if (a === "--release") {
      release = true;
    } else if (a === "--overflow-checks") {
      overflowChecks = true;
    } else if (a === "--panic=abort") {
      panic = "abort";
    } else if (a === "--panic=unwind") {
      panic = "unwind";
    } else if (a === "--panic") {
      if (i + 1 >= args.length) return undefined;
      panic = args[++i]!.clone();
    } else if (a === "--all-errors") {
      allErrors = true;
    } else if (a === "--no-check-cache") {
      noCache = true;
    } else if (a === "--target") {
      if (i + 1 >= args.length) return undefined;
      target = args[++i]!.clone();
    } else if (a === "--sysroot") {
      if (i + 1 >= args.length) return undefined;
      sysroot = args[++i]!.clone();
    } else if (a === "--link") {
      if (i + 1 >= args.length) return undefined;
      links.push(args[++i]!.clone());
    } else if (a === "--flag") {
      if (i + 1 >= args.length) return undefined;
      flags.push(args[++i]!.clone());
    } else if (a === "--runtime-unit") {
      if (i + 1 >= args.length) return undefined;
      runtimeUnits.push(args[++i]!.clone());
    } else if (a === "--leaks") {
      leaks = true;
    } else if (a === "-g" || a === "--debug") {
      debug = true;
    } else if (a === "--locked") {
      locked = true;
    } else if (a === "--offline") {
      offline = true;
    } else if (a.startsWith("-")) {
      return undefined;
    } else if (file === "") {
      file = a.clone();
    } else {
      return undefined;
    }
  }
  if (file === "") return undefined;
  return {
    id,
    command: cmd.clone(),
    file,
    cwd,
    out,
    emitLlvm,
    release,
    overflowChecks,
    panic,
    allErrors,
    noCache,
    target,
    sysroot,
    links,
    flags,
    runtimeUnits,
    leaks,
    debug,
    locked,
    offline,
    colour: false,
  };
}

// Probes whether `fishc` supports the `fishc worker` JSON-lines mode by sending a ping + quit.
export async function probeWorkerSupport(fishc: string): Promise<boolean> {
  try {
    const payload =
      '{"id":"probe","command":"ping","file":""}\n{"id":"quit","command":"quit","file":""}\n';
    const res = spawnSync(fishc, ["worker"], {
      cwd: process.cwd(),
      env: environment("NO_COLOR"),
      input: payload,
      timeout: 15000,
    });
    if ((res.status ?? -1) !== 0 || res.error !== null) return false;
    const out = new TextDecoder().decode(res.stdout);
    for (const raw of out.split("\n")) {
      const line = raw.trim();
      if (line === "") continue;
      const resp = JSON.parse<WorkerResponse>(line);
      return (
        resp.id === "probe" && resp.exitCode === 0 && resp.stdout === "pong"
      );
    }
    return false;
  } catch (_e) {
    return false;
  }
}

type RequestWatch = { timedOut: Atomic<boolean> };

const WORKER_SOCKET_SEQ = new Atomic<i64>(0);

function removeSocketFile(path: string): void {
  try {
    rmSync(path, { force: true });
  } catch (_e) {}
}

async function drainStream(stream: Dyn<AsyncGenerator<string>>): Promise<void> {
  for await (const _chunk of stream) {}
}

async function watchChildExit(
  exited: Promise<i64>,
  done: Channel<i64>,
): Promise<void> {
  const code = await exited;
  await done.send(code);
  done.close();
}

async function readSocketLine(
  conn: Ref<UnixStream>,
  initialPending: string,
): Promise<{ line: string | null; pending: string }> {
  const decoder = new TextDecoder();
  let buf = initialPending;
  while (true) {
    const nl = buf.indexOf("\n");
    if (nl >= 0) {
      let line = buf.slice(0, nl);
      if (line.endsWith("\r"))
        line = line.slice(0, (line.length as i64) - 1);
      return { line, pending: buf.slice(nl + 1) };
    }
    try {
      const got = await conn.read(65536);
      if (got.length === 0) {
        if (buf === "") return { line: null, pending: "" };
        let line = buf;
        if (line.endsWith("\r"))
          line = line.slice(0, (line.length as i64) - 1);
        return { line, pending: "" };
      }
      buf = buf + decoder.decode(got);
    } catch (_e) {
      return { line: null, pending: "" };
    }
  }
}

type ActiveWorker = {
  pid: i64;
  socketPath: string;
  conn: UnixStream;
  done: Channel<i64>;
};

// One long-lived `fishc worker` process owned by a single runner worker.
// Communicates over a per-worker Unix domain socket (`--socket <path>`) using JSON lines so live
// bidirectional request/response works across both stage-0 and current compiler builds.
// When `enabled` is false, `runArgs` falls back directly to spawning `fishc` per request.
export class FishcWorker {
  fishc: string;
  env: { [name: string]: string };
  workerArgs: string[];
  enabled: boolean;
  nextId: i64;
  restarts: i64;
  pending: string;
  active: ActiveWorker | undefined;

  constructor(
    fishc: string,
    env: { [name: string]: string },
    workerArgs: string[] = ["worker"],
    enabled = true,
  ) {
    this.fishc = fishc;
    this.env = env;
    this.workerArgs = workerArgs;
    this.enabled = enabled;
    this.nextId = 0;
    this.restarts = 0;
    this.pending = "";
    this.active = undefined;
  }

  private async start(this: Mut<this>): Promise<void> throws IoError {
    const seq = WORKER_SOCKET_SEQ.add(1);
    const socketPath = join(tmpdir(), `fishw-${process.pid}-${seq}.sock`);
    removeSocketFile(socketPath);
    const listener = await UnixListener.bind(socketPath);
    let args = this.workerArgs.clone();
    args.push("--socket");
    args.push(socketPath.clone());
    const child = spawnChild(this.fishc.clone(), args, {
      cwd: process.cwd(),
      env: this.env.clone(),
    });
    const done = new Channel<i64>(1);
    const pid = child.pid;
    spawn(drainStream(child.stdout));
    spawn(drainStream(child.stderr));
    spawn(watchChildExit(child.exited, done.clone()));
    const conn = await listener.accept();
    this.pending = "";
    this.active = {
      pid,
      socketPath,
      conn,
      done,
    };
  }

  private killActive(this: Mut<this>): void {
    if (this.active === undefined) return;
    const pid = this.active!.pid;
    const socketPath = this.active!.socketPath.clone();
    this.active = undefined;
    this.pending = "";
    try {
      process.kill(pid, "SIGKILL");
    } catch (_e) {}
    removeSocketFile(socketPath);
  }

  async runRequest(
    this: Mut<this>,
    req: WorkerRequest,
    timeoutMs: i64 = 300000,
  ): Promise<Outcome> throws IoError {
    const encoder = new TextEncoder();
    for (let attempt = 0; attempt < 2; attempt++) {
      if (this.active === undefined) await this.start();
      const pid = this.active!.pid;
      const w = shared<RequestWatch>({
        timedOut: new Atomic(false),
      });
      const wTimer = w.clone();
      const timer = setTimeout(() => {
        wTimer.timedOut.store(true);
        try {
          process.kill(pid, "SIGKILL");
        } catch (_e) {}
      }, timeoutMs);
      let wrote = true;
      try {
        await this.active!.conn.write(
          encoder.encode(`${JSON.stringify(req)}\n`),
        );
      } catch (_e) {
        wrote = false;
      }
      if (!wrote) {
        clearTimeout(timer);
        this.killActive();
        if (attempt === 0) {
          this.restarts++;
          continue;
        }
        return {
          ...emptyOutcome(),
          exitCode: 1,
          stderr: "fishc worker socket write failed\n",
        };
      }
      const readRes = await readSocketLine(
        this.active!.conn,
        this.pending.clone(),
      );
      this.pending = readRes.pending;
      const line = readRes.line;
      clearTimeout(timer);
      if (w.timedOut.load()) {
        this.killActive();
        return {
          ...emptyOutcome(),
          exitCode: 1,
          timedOut: true,
        };
      }
      if (line === null) {
        this.killActive();
        if (attempt === 0) {
          this.restarts++;
          continue;
        }
        return {
          ...emptyOutcome(),
          exitCode: 1,
          stderr: "fishc worker exited unexpectedly\n",
        };
      }
      try {
        const resp = JSON.parse<WorkerResponse>(line!);
        return {
          ...emptyOutcome(),
          stdout: resp.stdout,
          stderr: resp.stderr,
          exitCode: resp.exitCode,
        };
      } catch (e) {
        this.killActive();
        return {
          ...emptyOutcome(),
          exitCode: 1,
          stderr: `invalid worker response JSON: ${(e as { message: string }).message}\n`,
        };
      }
    }
    return {
      ...emptyOutcome(),
      exitCode: 1,
      stderr: "fishc worker failed after restart\n",
    };
  }

  async runArgs(
    this: Mut<this>,
    args: Ref<string[]>,
    cwd: string,
    timeoutMs: i64 = 300000,
  ): Promise<Outcome> throws IoError {
    if (!this.enabled) {
      return await ran(
        args.clone(),
        cwd,
        this.env.clone(),
        null,
        timeoutMs,
      );
    }
    this.nextId++;
    const req = workerRequestFromCliArgs(`r${this.nextId}`, args, cwd);
    if (req === undefined) {
      return await ran(
        args.clone(),
        cwd,
        this.env.clone(),
        null,
        timeoutMs,
      );
    }
    return await this.runRequest(req!, timeoutMs);
  }

  async close(this: Mut<this>): Promise<void> {
    if (this.active === undefined) return;
    const pid = this.active!.pid;
    const socketPath = this.active!.socketPath.clone();
    const done = this.active!.done.clone();
    try {
      await this.active!.conn.write(
        new TextEncoder().encode(
          '{"id":"quit","command":"quit","file":""}\n',
        ),
      );
      await done.receive();
    } catch (_e) {
      try {
        process.kill(pid, "SIGKILL");
      } catch (_k) {}
    }
    this.active = undefined;
    removeSocketFile(socketPath);
  }
}
