// Node's node:worker_threads over Fish's process-isolated worker model and Unix-socket JSON
// channels: Worker, MessageChannel, MessagePort, parentPort, workerData, isMainThread and
// threadId. SharedArrayBuffer and non-empty transferList are explicitly refused with a TypeError
// because Fish isolates workers by process and passes values over channels rather than sharing
// mutable memory or detaching buffers across threads.
import { mkdtempSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { env, execPath, exit } from "std:process";
import { fileURLToPath } from "std:url";
import { spawn as spawnProcess, Subprocess } from "bun";

// Maximum single message size (64 MiB), matching std:worker.
const MAX_MESSAGE_BYTES: i64 = 67108864;

const TRANSFER_LIST_REASON =
  "node:worker_threads: transferList is not supported; Fish passes messages by value over typed channels rather than detaching buffers across threads";
const SHARED_ARRAY_BUFFER_REASON =
  "node:worker_threads: SharedArrayBuffer is not supported; Fish isolates workers by process and transfers data over typed message channels rather than shared mutable memory";
const MOVE_PORT_REASON =
  "node:worker_threads: moveMessagePortToContext is not supported; Fish has no VM contexts and does not transfer MessagePorts between realms";
const EVAL_WORKER_REASON =
  "node:worker_threads: eval workers are not supported; Fish compiles ahead of time, so pass a worker module path as a string literal";

// Sentinel matching Node's worker_threads.SHARE_ENV.
export function SHARE_ENV(): string {
  return "__FISH_SHARE_ENV__";
}

// Explicit refusal stub for SharedArrayBuffer when imported from node:worker_threads.
export class SharedArrayBuffer {
  readonly byteLength: i64;

  constructor(_byteLength: i64 = 0) throws TypeError {
    if (_byteLength >= 0 || _byteLength < 0)
      throw new TypeError(SHARED_ARRAY_BUFFER_REASON);
    this.byteLength = 0;
  }
}

function __wtRefuseTransferList<X>(
  transferList: Ref<X[] | undefined>,
): void throws TypeError {
  if (transferList !== undefined && transferList.length > 0)
    throw new TypeError(TRANSFER_LIST_REASON);
}

function __wtWakeBool(ch: Channel<boolean>): void {
  ch.trySend(true);
  ch.close();
}

function __wtWakeI64(ch: Channel<i64>, code: i64): void {
  ch.trySend(code);
  ch.close();
}

// One direction of a MessagePort's inbox and listener tables.
class __WtSide {
  queue: string[] = [];
  closed: boolean = false;
  peerClosed: boolean = false;
  listeners: ((raw: string) => void)[] = [];
  onceListeners: ((raw: string) => void)[] = [];
  closeListeners: (() => void)[] = [];
  onceCloseListeners: (() => void)[] = [];
  closeFired: boolean = false;
  waiters: Channel<boolean>[] = [];
}

// Shared state for a paired MessageChannel (sides[0] = port1 inbox, sides[1] = port2 inbox) or a
// single-ended IPC-backed MessagePort (sides[0] = local inbox). Holding both sides in one shared
// box avoids reference cycles between port1 and port2.
class __WtPair {
  lock: Lock<{ sides: __WtSide[] }>;

  constructor() {
    this.lock = new Lock<{ sides: __WtSide[] }>({
      sides: [new __WtSide(), new __WtSide()],
    });
  }
}

// Outgoing Unix-socket line writer shared by parentPort (child side) and Worker (parent side).
class __WtIpcInner {
  stream: UnixStream | null = null;
  outbox: string[] = [];
  writing: boolean = false;
  closed: boolean = false;
  writeWaiters: Channel<boolean>[] = [];
  flushWaiters: Channel<boolean>[] = [];
}

class __WtIpc {
  lock: Lock<__WtIpcInner> = new Lock<__WtIpcInner>(new __WtIpcInner());
}

async function __wtIpcWriteLoop(ipc: shared<__WtIpc>): Promise<void> {
  while (true) {
    const step = ipc.lock.update(
      (
        s: Mut<__WtIpcInner>,
      ):
        | { kind: "send"; line: string; stream: UnixStream }
        | { kind: "wait"; bell: Channel<boolean> }
        | { kind: "done" } => {
        if (s.closed || s.stream === null) {
          s.writing = false;
          while (s.flushWaiters.length > 0)
            __wtWakeBool(s.flushWaiters.pop()!);
          return { kind: "done" };
        }
        if (s.outbox.length > 0) {
          s.writing = true;
          const line = s.outbox.shift()!;
          return { kind: "send", line, stream: s.stream.clone() };
        }
        s.writing = false;
        while (s.flushWaiters.length > 0)
          __wtWakeBool(s.flushWaiters.pop()!);
        const bell = new Channel<boolean>(1);
        s.writeWaiters.push(bell.clone());
        return { kind: "wait", bell };
      },
    );
    if (step.kind === "done") return;
    if (step.kind === "wait") {
      await step.bell.receive();
      continue;
    }
    const bytes = new TextEncoder().encode(step.line);
    try {
      await step.stream.write(bytes);
    } catch (_e) {
      ipc.lock.update((s: Mut<__WtIpcInner>) => {
        s.closed = true;
        s.writing = false;
        s.outbox = [];
        if (s.stream !== null) {
          s.stream.shutdown("both");
          s.stream = null;
        }
        while (s.writeWaiters.length > 0)
          __wtWakeBool(s.writeWaiters.pop()!);
        while (s.flushWaiters.length > 0)
          __wtWakeBool(s.flushWaiters.pop()!);
      });
      return;
    }
  }
}

function __wtIpcEnqueue(ipc: Ref<shared<__WtIpc>>, line: string): void {
  ipc.lock.update((s: Mut<__WtIpcInner>) => {
    if (s.closed) return;
    s.outbox.push(line.clone());
    while (s.writeWaiters.length > 0) __wtWakeBool(s.writeWaiters.pop()!);
  });
}

function __wtIpcAttach(ipc: Ref<shared<__WtIpc>>, stream: UnixStream): boolean {
  const ok = ipc.lock.update((s: Mut<__WtIpcInner>): boolean => {
    if (s.closed) return false;
    s.stream = stream.clone();
    return true;
  });
  if (!ok) {
    stream.shutdown("both");
    return false;
  }
  return true;
}

async function __wtIpcFlush(ipc: Ref<shared<__WtIpc>>): Promise<void> {
  while (true) {
    const bell = ipc.lock.update(
      (s: Mut<__WtIpcInner>): Channel<boolean> | null => {
        if (s.closed || (s.outbox.length === 0 && !s.writing)) return null;
        const ch = new Channel<boolean>(1);
        s.flushWaiters.push(ch.clone());
        return ch;
      },
    );
    if (bell === null) return;
    await bell.receive();
  }
}

function __wtIpcClose(ipc: Ref<shared<__WtIpc>>): void {
  const stream = ipc.lock.update((s: Mut<__WtIpcInner>): UnixStream | null => {
    s.closed = true;
    s.outbox = [];
    const old = s.stream === null ? null : s.stream.clone();
    s.stream = null;
    while (s.writeWaiters.length > 0) __wtWakeBool(s.writeWaiters.pop()!);
    while (s.flushWaiters.length > 0) __wtWakeBool(s.flushWaiters.pop()!);
    return old;
  });
  if (stream !== null) stream.shutdown("both");
}

function __wtDeliverRaw(
  pair: Ref<shared<__WtPair>>,
  sideIndex: usize,
  raw: string,
): void {
  const dispatch = pair.lock.update(
    (st: Mut<{ sides: __WtSide[] }>): ((raw: string) => void)[] => {
      if (st.sides[sideIndex]!.closed) return [];
      if (
        st.sides[sideIndex]!.listeners.length > 0 ||
        st.sides[sideIndex]!.onceListeners.length > 0
      ) {
        let fns: ((raw: string) => void)[] = [];
        for (const fn of st.sides[sideIndex]!.listeners) fns.push(fn.clone());
        while (st.sides[sideIndex]!.onceListeners.length > 0)
          fns.push(st.sides[sideIndex]!.onceListeners.shift()!);
        return fns;
      }
      st.sides[sideIndex]!.queue.push(raw.clone());
      if (st.sides[sideIndex]!.waiters.length > 0)
        __wtWakeBool(st.sides[sideIndex]!.waiters.shift()!);
      return [];
    },
  );
  for (const fn of dispatch) fn(raw.clone());
}

function __wtMarkPeerClosed(
  pair: Ref<shared<__WtPair>>,
  sideIndex: usize,
): void {
  const closeFns = pair.lock.update(
    (st: Mut<{ sides: __WtSide[] }>): (() => void)[] => {
      st.sides[sideIndex]!.peerClosed = true;
      st.sides[sideIndex]!.listeners = [];
      st.sides[sideIndex]!.onceListeners = [];
      while (st.sides[sideIndex]!.waiters.length > 0)
        st.sides[sideIndex]!.waiters.pop()!.close();
      let fns: (() => void)[] = [];
      if (!st.sides[sideIndex]!.closeFired) {
        st.sides[sideIndex]!.closeFired = true;
        for (const fn of st.sides[sideIndex]!.closeListeners)
          fns.push(fn.clone());
        while (st.sides[sideIndex]!.onceCloseListeners.length > 0)
          fns.push(st.sides[sideIndex]!.onceCloseListeners.shift()!);
        st.sides[sideIndex]!.closeListeners = [];
      }
      return fns;
    },
  );
  for (const fn of closeFns) fn();
}

async function __wtReadLoop(
  stream: UnixStream,
  pair: shared<__WtPair>,
  sideIndex: usize,
  onEof: () => void,
): Promise<void> {
  let pending: u8[] = [];
  let at: usize = 0;
  let scan: usize = 0;
  while (true) {
    while (true) {
      const n = pending.length;
      let found: i64 = -1;
      for (let i = scan; i < n; i++) {
        if (pending[i] === 10) {
          found = i as i64;
          break;
        }
      }
      if (found >= 0) {
        const start = at as i64;
        if (found - start > MAX_MESSAGE_BYTES) {
          onEof();
          return;
        }
        const line = new TextDecoder().decode(pending.slice(start, found));
        at = (found + 1) as usize;
        if (at === pending.length) {
          pending = [];
          at = 0;
          scan = 0;
        } else if (at >= 65536 && at * 2 >= pending.length) {
          pending = pending.slice(at as i64);
          at = 0;
          scan = 0;
        } else {
          scan = at;
        }
        __wtDeliverRaw(pair, sideIndex, line);
        continue;
      }
      if ((n as i64) - (at as i64) > MAX_MESSAGE_BYTES) {
        onEof();
        return;
      }
      break;
    }
    let more: u8[] = [];
    try {
      more = await stream.read(65536);
    } catch (_e) {
      break;
    }
    if (more.length === 0) break;
    scan = pending.length;
    for (const b of more) pending.push(b);
  }
  onEof();
}

// One end of a MessageChannel or a worker's parentPort.
export class MessagePort<T = Json> {
  #pair: shared<__WtPair>;
  #mySide: usize;
  #peerSide: usize;
  #ipc: shared<__WtIpc> | null;

  constructor(
    pair: shared<__WtPair>,
    mySide: usize,
    peerSide: usize,
    ipc: shared<__WtIpc> | null = null,
  ) {
    this.#pair = pair;
    this.#mySide = mySide;
    this.#peerSide = peerSide;
    this.#ipc = ipc;
  }

  clone(): MessagePort<T> {
    return new MessagePort<T>(
      this.#pair.clone(),
      this.#mySide,
      this.#peerSide,
      this.#ipc === null ? null : this.#ipc.clone(),
    );
  }

  postMessage<M, X = unknown>(
    value: M,
    transferList?: X[],
  ): void throws TypeError {
    __wtRefuseTransferList(transferList);
    const mySide = this.#mySide;
    const closed = this.#pair.lock.update(
      (st: Mut<{ sides: __WtSide[] }>): boolean => st.sides[mySide]!.closed,
    );
    if (closed) return;
    const raw = JSON.stringify(value);
    if (this.#ipc !== null) {
      __wtIpcEnqueue(this.#ipc, raw + "\n");
      return;
    }
    __wtDeliverRaw(this.#pair, this.#peerSide, raw);
  }

  on(event: string, listener: (msg: T) => void): MessagePort<T> {
    if (event !== "message") return this.clone();
    const mySide = this.#mySide;
    const cb = listener;
    const wrapped: (raw: string) => void = move (raw: string): void => {
      try {
        cb(JSON.parse<T>(raw));
      } catch (_e) {}
    };
    while (true) {
      const batch = this.#pair.lock.update(
        (st: Mut<{ sides: __WtSide[] }>): string[] | null => {
          if (st.sides[mySide]!.queue.length > 0) {
            let drained: string[] = [];
            while (st.sides[mySide]!.queue.length > 0)
              drained.push(st.sides[mySide]!.queue.shift()!);
            return drained;
          }
          if (!st.sides[mySide]!.closed)
            st.sides[mySide]!.listeners.push(wrapped.clone());
          return null;
        },
      );
      if (batch === null) break;
      for (const raw of batch) wrapped(raw);
    }
    return this.clone();
  }

  addListener(event: string, listener: (msg: T) => void): MessagePort<T> {
    return this.on(event, listener);
  }

  once(event: string, listener: (msg: T) => void): MessagePort<T> {
    if (event !== "message") return this.clone();
    const mySide = this.#mySide;
    const cb = listener;
    const wrapped: (raw: string) => void = move (raw: string): void => {
      try {
        cb(JSON.parse<T>(raw));
      } catch (_e) {}
    };
    const first = this.#pair.lock.update(
      (st: Mut<{ sides: __WtSide[] }>): string | null => {
        if (st.sides[mySide]!.queue.length > 0)
          return st.sides[mySide]!.queue.shift()!;
        if (!st.sides[mySide]!.closed)
          st.sides[mySide]!.onceListeners.push(wrapped.clone());
        return null;
      },
    );
    if (first !== null) wrapped(first);
    return this.clone();
  }

  onClose(listener: () => void): MessagePort<T> {
    const mySide = this.#mySide;
    const already = this.#pair.lock.update(
      (st: Mut<{ sides: __WtSide[] }>): boolean => {
        if (st.sides[mySide]!.closeFired) return true;
        st.sides[mySide]!.closeListeners.push(listener.clone());
        return false;
      },
    );
    if (already) listener();
    return this.clone();
  }

  onceClose(listener: () => void): MessagePort<T> {
    const mySide = this.#mySide;
    const already = this.#pair.lock.update(
      (st: Mut<{ sides: __WtSide[] }>): boolean => {
        if (st.sides[mySide]!.closeFired) return true;
        st.sides[mySide]!.onceCloseListeners.push(listener.clone());
        return false;
      },
    );
    if (already) listener();
    return this.clone();
  }

  removeAllListeners(event?: string): MessagePort<T> {
    const mySide = this.#mySide;
    this.#pair.lock.update((st: Mut<{ sides: __WtSide[] }>) => {
      if (event === undefined || event === "message") {
        st.sides[mySide]!.listeners = [];
        st.sides[mySide]!.onceListeners = [];
      }
      if (event === undefined || event === "close") {
        st.sides[mySide]!.closeListeners = [];
        st.sides[mySide]!.onceCloseListeners = [];
      }
    });
    return this.clone();
  }

  async receive(): Promise<T | null> throws JsonError {
    const mySide = this.#mySide;
    while (true) {
      const step = this.#pair.lock.update(
        (
          st: Mut<{ sides: __WtSide[] }>,
        ):
          | { kind: "msg"; raw: string }
          | { kind: "closed" }
          | { kind: "wait"; bell: Channel<boolean> } => {
          if (st.sides[mySide]!.queue.length > 0)
            return { kind: "msg", raw: st.sides[mySide]!.queue.shift()! };
          if (st.sides[mySide]!.closed || st.sides[mySide]!.peerClosed)
            return { kind: "closed" };
          const bell = new Channel<boolean>(1);
          st.sides[mySide]!.waiters.push(bell.clone());
          return { kind: "wait", bell };
        },
      );
      if (step.kind === "msg") return JSON.parse<T>(step.raw);
      if (step.kind === "closed") return null;
      await step.bell.receive();
    }
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<T> {
    while (true) {
      try {
        const next = await this.receive();
        if (next === null) return;
        yield next;
      } catch (_e) {
        return;
      }
    }
  }

  __tryReceiveRaw(): string | null {
    const mySide = this.#mySide;
    return this.#pair.lock.update(
      (st: Mut<{ sides: __WtSide[] }>): string | null => {
        if (st.sides[mySide]!.queue.length > 0)
          return st.sides[mySide]!.queue.shift()!;
        return null;
      },
    );
  }

  __hasMessageListeners(): boolean {
    const mySide = this.#mySide;
    return this.#pair.lock.update((st: Mut<{ sides: __WtSide[] }>): boolean => {
      return (
        !st.sides[mySide]!.closed &&
        !st.sides[mySide]!.peerClosed &&
        (st.sides[mySide]!.listeners.length > 0 ||
          st.sides[mySide]!.onceListeners.length > 0)
      );
    });
  }

  close(cb?: () => void): void {
    const mySide = this.#mySide;
    const peerSide = this.#peerSide;
    const isInProcess = this.#ipc === null;
    const closeFns = this.#pair.lock.update(
      (st: Mut<{ sides: __WtSide[] }>): (() => void)[] => {
        st.sides[mySide]!.closed = true;
        st.sides[peerSide]!.peerClosed = true;
        while (st.sides[mySide]!.waiters.length > 0)
          st.sides[mySide]!.waiters.pop()!.close();
        while (st.sides[peerSide]!.waiters.length > 0)
          st.sides[peerSide]!.waiters.pop()!.close();
        st.sides[mySide]!.listeners = [];
        st.sides[mySide]!.onceListeners = [];
        let fns: (() => void)[] = [];
        if (!st.sides[mySide]!.closeFired) {
          st.sides[mySide]!.closeFired = true;
          for (const fn of st.sides[mySide]!.closeListeners)
            fns.push(fn.clone());
          while (st.sides[mySide]!.onceCloseListeners.length > 0)
            fns.push(st.sides[mySide]!.onceCloseListeners.shift()!);
          st.sides[mySide]!.closeListeners = [];
        }
        if (isInProcess) {
          st.sides[peerSide]!.listeners = [];
          st.sides[peerSide]!.onceListeners = [];
          if (!st.sides[peerSide]!.closeFired) {
            st.sides[peerSide]!.closeFired = true;
            for (const fn of st.sides[peerSide]!.closeListeners)
              fns.push(fn.clone());
            while (st.sides[peerSide]!.onceCloseListeners.length > 0)
              fns.push(st.sides[peerSide]!.onceCloseListeners.shift()!);
            st.sides[peerSide]!.closeListeners = [];
          }
        }
        return fns;
      },
    );
    if (this.#ipc !== null) __wtIpcClose(this.#ipc);
    for (const fn of closeFns) fn();
    if (cb !== undefined) cb();
  }

  start(): void {}

  ref(): MessagePort<T> {
    return this.clone();
  }

  unref(): MessagePort<T> {
    return this.clone();
  }
}

// A pair of connected in-process MessagePorts.
export class MessageChannel<T = Json> {
  readonly port1: MessagePort<T>;
  readonly port2: MessagePort<T>;

  constructor() {
    const pair = shared(new __WtPair());
    this.port1 = new MessagePort<T>(pair.clone(), 0, 1, null);
    this.port2 = new MessagePort<T>(pair, 1, 0, null);
  }
}

// Synchronously pops one already-queued message from a MessagePort, or undefined when empty.
export function receiveMessageOnPort<T>(
  port: Ref<MessagePort<T>>,
): { message: T } | undefined throws JsonError {
  const raw = port.__tryReceiveRaw();
  if (raw === null) return undefined;
  return { message: JSON.parse<T>(raw) };
}

export function moveMessagePortToContext<T, C>(
  _port: Ref<MessagePort<T>>,
  _context: C,
): MessagePort<T> throws TypeError {
  throw new TypeError(MOVE_PORT_REASON);
}

export function markAsUntransferable<T>(_object: Ref<T>): void {}

export function isMarkedAsUntransferable<T>(_object: Ref<T>): boolean {
  return true;
}

// Environment data shared across worker spawns via FISH_NODE_WORKER_ENV_DATA.
const __WT_ENV_DATA = new Lock<Map<string, string>>(new Map<string, string>());

export function setEnvironmentData<V>(key: string, value: V): void {
  const encoded = JSON.stringify(value);
  __WT_ENV_DATA.update((m: Mut<Map<string, string>>) => {
    m.set(key.clone(), encoded.clone());
  });
}

export function getEnvironmentData(key: string): Json | undefined {
  const encoded = __WT_ENV_DATA.update(
    (m: Mut<Map<string, string>>): string | null => m.get(key) ?? null,
  );
  if (encoded === null) return undefined;
  try {
    return JSON.parse(encoded);
  } catch (_e) {
    return undefined;
  }
}

function __wtSerializeEnvData(): string {
  return __WT_ENV_DATA.update((m: Mut<Map<string, string>>): string => {
    if (m.size === 0) return "";
    let obj = new Map<string, string>();
    for (const [k, v] of m) obj.set(k.clone(), v.clone());
    return JSON.stringify(obj);
  });
}

function __wtLoadEnvData(raw: string): void {
  if (raw === "") return;
  try {
    const parsed = JSON.parse<Map<string, string>>(raw);
    __WT_ENV_DATA.update((m: Mut<Map<string, string>>) => {
      for (const [k, v] of parsed) m.set(k.clone(), v.clone());
    });
  } catch (_e) {}
}

// Current thread context (main thread by default; populated by __runNodeWorker in a worker child).
class __WtContext {
  isMain: boolean = true;
  threadId: i64 = 0;
  workerDataJson: string = "null";
  parentPair: shared<__WtPair> | null = null;
  parentIpc: shared<__WtIpc> | null = null;
}

const __WT_CONTEXT = lazy(() => new Lock<__WtContext>(new __WtContext()));
const __WT_NEXT_THREAD_ID = new Atomic<i64>(1);

export function isMainThread(): boolean {
  return __WT_CONTEXT.update((c: Mut<__WtContext>): boolean => c.isMain);
}

export function threadId(): i64 {
  return __WT_CONTEXT.update((c: Mut<__WtContext>): i64 => c.threadId);
}

export function workerData(): Json {
  const raw = __WT_CONTEXT.update(
    (c: Mut<__WtContext>): string => c.workerDataJson.clone(),
  );
  try {
    return JSON.parse(raw);
  } catch (_e) {
    return null;
  }
}

export function parentPort(): MessagePort<Json> | null {
  const handles = __WT_CONTEXT.update(
    (
      c: Mut<__WtContext>,
    ): { pair: shared<__WtPair>; ipc: shared<__WtIpc> } | null => {
      if (c.parentPair === null || c.parentIpc === null) return null;
      return { pair: c.parentPair.clone(), ipc: c.parentIpc.clone() };
    },
  );
  if (handles === null) return null;
  return new MessagePort<Json>(handles.pair, 0, 1, handles.ipc);
}

// Worker options matching Node's node:worker_threads.
export type WorkerOptions<D = Json, X = unknown> = {
  workerData?: D;
  eval?: boolean;
  env?: Record<string, string> | string;
  argv?: string[];
  transferList?: X[];
};

class __WtWorkerInner {
  child: Subprocess | null = null;
  terminated: boolean = false;
  exited: boolean = false;
  exitCode: i64 = 0;
  onlineFired: boolean = false;
  exitWaiters: Channel<i64>[] = [];
  exitListeners: ((code: i64) => void)[] = [];
  onceExitListeners: ((code: i64) => void)[] = [];
  errorListeners: ((err: Error) => void)[] = [];
  onceErrorListeners: ((err: Error) => void)[] = [];
  onlineListeners: (() => void)[] = [];
  onceOnlineListeners: (() => void)[] = [];
}

class __WtWorkerState {
  threadId: i64;
  pair: shared<__WtPair>;
  ipc: shared<__WtIpc>;
  lock: Lock<__WtWorkerInner> = new Lock<__WtWorkerInner>(
    new __WtWorkerInner(),
  );

  constructor(tid: i64) {
    this.threadId = tid;
    this.pair = shared(new __WtPair());
    this.ipc = shared(new __WtIpc());
  }
}

async function __wtAbortOnExit(
  exited: Promise<i64>,
  ended: AbortController,
): Promise<void> {
  await exited;
  ended.abort();
}

async function __wtAccept(
  listener: Ref<UnixListener>,
  signal: AbortSignal,
): Promise<UnixStream | null> {
  try {
    return await listener.accept(signal);
  } catch (_e) {
    return null;
  }
}

function __wtEmitError(state: Ref<shared<__WtWorkerState>>, err: Error): void {
  const fns = state.lock.update(
    (s: Mut<__WtWorkerInner>): ((err: Error) => void)[] => {
      let out: ((err: Error) => void)[] = [];
      for (const fn of s.errorListeners) out.push(fn.clone());
      while (s.onceErrorListeners.length > 0)
        out.push(s.onceErrorListeners.shift()!);
      return out;
    },
  );
  for (const fn of fns) fn(new Error(err.message));
}

function __wtEmitOnline(state: Ref<shared<__WtWorkerState>>): void {
  const fns = state.lock.update((s: Mut<__WtWorkerInner>): (() => void)[] => {
    if (s.onlineFired) return [];
    s.onlineFired = true;
    let out: (() => void)[] = [];
    for (const fn of s.onlineListeners) out.push(fn.clone());
    while (s.onceOnlineListeners.length > 0)
      out.push(s.onceOnlineListeners.shift()!);
    s.onlineListeners = [];
    return out;
  });
  for (const fn of fns) fn();
}

function __wtFinishWorker(
  state: Ref<shared<__WtWorkerState>>,
  code: i64,
): void {
  __wtIpcClose(state.ipc);
  __wtMarkPeerClosed(state.pair, 0);
  const exitFns = state.lock.update(
    (s: Mut<__WtWorkerInner>): ((code: i64) => void)[] => {
      if (s.exited) return [];
      s.exited = true;
      s.exitCode = code;
      s.child = null;
      while (s.exitWaiters.length > 0)
        __wtWakeI64(s.exitWaiters.pop()!, code);
      let out: ((code: i64) => void)[] = [];
      for (const fn of s.exitListeners) out.push(fn.clone());
      while (s.onceExitListeners.length > 0)
        out.push(s.onceExitListeners.shift()!);
      s.exitListeners = [];
      s.errorListeners = [];
      s.onceErrorListeners = [];
      s.onlineListeners = [];
      s.onceOnlineListeners = [];
      return out;
    },
  );
  for (const fn of exitFns) fn(code);
}

async function __wtSpawnAndRun(
  state: shared<__WtWorkerState>,
  target: string,
  workerDataJson: string,
  customEnv: Map<string, string> | null,
  extraArgs: string[],
): Promise<void> {
  const alreadyTerminated = state.lock.update(
    (s: Mut<__WtWorkerInner>): boolean => s.terminated,
  );
  if (alreadyTerminated) {
    __wtFinishWorker(state, 1);
    return;
  }

  let cmd: string[] = [];
  let workerNumber = "";
  if (target.startsWith("__fish_worker:")) {
    workerNumber = target.slice("__fish_worker:".length as i64);
    cmd.push(execPath());
  } else {
    cmd.push(target);
  }
  for (const a of extraArgs) cmd.push(a.clone());

  let dir = "";
  let sockPath = "";
  let listener: UnixListener | null = null;
  try {
    dir = mkdtempSync(tmpdir() + "/fish-wt-");
    sockPath = dir + "/socket";
    listener = await UnixListener.bind(sockPath);
  } catch (e) {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e2) {}
    }
    __wtEmitError(
      state,
      new Error(
        "node:worker_threads: failed to create worker socket: " + e.message,
      ),
    );
    __wtFinishWorker(state, 1);
    return;
  }

  let vars: { [name: string]: string } = {};
  if (customEnv !== null) {
    for (const [k, v] of customEnv) vars[k] = v;
  } else {
    vars = { ...process.env };
  }
  if (workerNumber !== "") vars["FISH_NODE_WORKER"] = workerNumber;
  vars["FISH_NODE_WORKER_SOCKET"] = sockPath;
  vars["FISH_NODE_WORKER_THREAD_ID"] = String(state.threadId);
  vars["FISH_NODE_WORKER_DATA"] = workerDataJson;
  const envDataJson = __wtSerializeEnvData();
  if (envDataJson !== "") vars["FISH_NODE_WORKER_ENV_DATA"] = envDataJson;

  let child: Subprocess | null = null;
  try {
    child = spawnProcess(cmd, {
      env: vars,
      stdout: "inherit",
      stderr: "inherit",
    });
  } catch (e) {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e2) {}
    __wtEmitError(
      state,
      new Error("node:worker_threads: failed to spawn worker: " + e.message),
    );
    __wtFinishWorker(state, 1);
    return;
  }

  const spawned = child!;
  const exitedForAbort = spawned.exited;
  const exitedPromise = spawned.exited;
  const killNow = state.lock.update((s: Mut<__WtWorkerInner>): boolean => {
    if (s.terminated) {
      spawned.kill("SIGTERM");
      return true;
    }
    s.child = spawned;
    return false;
  });
  if (killNow) {
    const code = await exitedPromise;
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e2) {}
    __wtFinishWorker(state, code);
    return;
  }

  const ended = new AbortController();
  spawn(__wtAbortOnExit(exitedForAbort, ended.clone()));
  const stream = await __wtAccept(listener!, ended.signal);
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e2) {}

  if (stream === null) {
    const code = await exitedPromise;
    const wasTerminated = state.lock.update(
      (s: Mut<__WtWorkerInner>): boolean => s.terminated,
    );
    if (!wasTerminated) {
      __wtEmitError(
        state,
        new Error("node:worker_threads: worker exited before connecting"),
      );
    }
    __wtFinishWorker(state, code);
    return;
  }

  const attached = __wtIpcAttach(state.ipc, stream.clone());
  if (!attached) {
    const code = await exitedPromise;
    __wtFinishWorker(state, code);
    return;
  }
  spawn(__wtIpcWriteLoop(state.ipc.clone()));

  __wtEmitOnline(state);

  const readDone = new Channel<boolean>(1);
  const readDoneSend = readDone.clone();
  const pairForRead = state.pair.clone();
  spawn(
    __wtReadLoop(
      stream,
      pairForRead,
      0,
      move () => {
        __wtWakeBool(readDoneSend.clone());
      },
    ),
  );

  const code = await exitedPromise;
  await readDone.receive();
  __wtFinishWorker(state, code);
}

// A worker process exposing Node's worker_threads.Worker API over std:worker's Unix-socket
// newline-JSON channel.
export class Worker<T = Json, D = Json> {
  readonly threadId: i64;
  #state: shared<__WtWorkerState>;

  constructor(
    filename: string | URL,
    options?: WorkerOptions<D>,
  ) throws TypeError {
    if (options !== undefined) {
      __wtRefuseTransferList(options.transferList);
      if (options.eval === true) throw new TypeError(EVAL_WORKER_REASON);
    }

    let target = "";
    if (typeof filename === "string") {
      target = filename;
    } else {
      try {
        target = fileURLToPath(filename.clone());
      } catch (_e) {
        target = filename.pathname;
      }
    }

    let dataJson = "null";
    if (options !== undefined && options.workerData !== undefined)
      dataJson = JSON.stringify(options.workerData);

    let customEnv: Map<string, string> | null = null;
    if (options !== undefined && options.env !== undefined) {
      if (typeof options.env !== "string") {
        let m = new Map<string, string>();
        for (const [k, v] of Object.entries(options.env)) m.set(k, v);
        customEnv = m;
      }
    }

    let extraArgs: string[] = [];
    if (options !== undefined && options.argv !== undefined) {
      for (const a of options.argv) extraArgs.push(a.clone());
    }

    const tid = __WT_NEXT_THREAD_ID.add(1);
    this.threadId = tid;
    this.#state = shared(new __WtWorkerState(tid));
    const st = this.#state.clone();
    setTimeout(async () => {
      await __wtSpawnAndRun(
        st.clone(),
        target.clone(),
        dataJson.clone(),
        customEnv === null ? null : customEnv.clone(),
        extraArgs.clone(),
      );
    }, 0);
  }

  postMessage<M, X = unknown>(
    value: M,
    transferList?: X[],
  ): void throws TypeError {
    __wtRefuseTransferList(transferList);
    const raw = JSON.stringify(value);
    __wtIpcEnqueue(this.#state.ipc, raw + "\n");
  }

  on(event: string, listener: (msg: T) => void): void {
    if (event !== "message") return;
    const cb = listener;
    const wrapped: (raw: string) => void = move (raw: string): void => {
      try {
        cb(JSON.parse<T>(raw));
      } catch (_e) {}
    };
    while (true) {
      const batch = this.#state.pair.lock.update(
        (st: Mut<{ sides: __WtSide[] }>): string[] | null => {
          if (st.sides[0]!.queue.length > 0) {
            let drained: string[] = [];
            while (st.sides[0]!.queue.length > 0)
              drained.push(st.sides[0]!.queue.shift()!);
            return drained;
          }
          if (!st.sides[0]!.closed)
            st.sides[0]!.listeners.push(wrapped.clone());
          return null;
        },
      );
      if (batch === null) break;
      for (const raw of batch) wrapped(raw);
    }
  }

  addListener(event: string, listener: (msg: T) => void): void {
    this.on(event, listener);
  }

  once(event: string, listener: (msg: T) => void): void {
    if (event !== "message") return;
    const cb = listener;
    const wrapped: (raw: string) => void = move (raw: string): void => {
      try {
        cb(JSON.parse<T>(raw));
      } catch (_e) {}
    };
    const first = this.#state.pair.lock.update(
      (st: Mut<{ sides: __WtSide[] }>): string | null => {
        if (st.sides[0]!.queue.length > 0)
          return st.sides[0]!.queue.shift()!;
        if (!st.sides[0]!.closed)
          st.sides[0]!.onceListeners.push(wrapped.clone());
        return null;
      },
    );
    if (first !== null) wrapped(first);
  }

  onExit(listener: (code: i64) => void): void {
    const done = this.#state.lock.update(
      (s: Mut<__WtWorkerInner>): { exited: boolean; code: i64 } => {
        if (s.exited) return { exited: true, code: s.exitCode };
        s.exitListeners.push(listener.clone());
        return { exited: false, code: 0 };
      },
    );
    if (done.exited) listener(done.code);
  }

  onceExit(listener: (code: i64) => void): void {
    const done = this.#state.lock.update(
      (s: Mut<__WtWorkerInner>): { exited: boolean; code: i64 } => {
        if (s.exited) return { exited: true, code: s.exitCode };
        s.onceExitListeners.push(listener.clone());
        return { exited: false, code: 0 };
      },
    );
    if (done.exited) listener(done.code);
  }

  onError(listener: (err: Error) => void): void {
    this.#state.lock.update((s: Mut<__WtWorkerInner>) => {
      if (!s.exited) s.errorListeners.push(listener.clone());
    });
  }

  onceError(listener: (err: Error) => void): void {
    this.#state.lock.update((s: Mut<__WtWorkerInner>) => {
      if (!s.exited) s.onceErrorListeners.push(listener.clone());
    });
  }

  onOnline(listener: () => void): void {
    const already = this.#state.lock.update(
      (s: Mut<__WtWorkerInner>): boolean => {
        if (s.onlineFired) return true;
        if (!s.exited) s.onlineListeners.push(listener.clone());
        return false;
      },
    );
    if (already) listener();
  }

  onceOnline(listener: () => void): void {
    const already = this.#state.lock.update(
      (s: Mut<__WtWorkerInner>): boolean => {
        if (s.onlineFired) return true;
        if (!s.exited) s.onceOnlineListeners.push(listener.clone());
        return false;
      },
    );
    if (already) listener();
  }

  removeAllListeners(event?: string): void {
    if (event === undefined || event === "message") {
      this.#state.pair.lock.update((st: Mut<{ sides: __WtSide[] }>) => {
        st.sides[0]!.listeners = [];
        st.sides[0]!.onceListeners = [];
      });
    }
    this.#state.lock.update((s: Mut<__WtWorkerInner>) => {
      if (event === undefined || event === "exit") {
        s.exitListeners = [];
        s.onceExitListeners = [];
      }
      if (event === undefined || event === "error") {
        s.errorListeners = [];
        s.onceErrorListeners = [];
      }
      if (event === undefined || event === "online") {
        s.onlineListeners = [];
        s.onceOnlineListeners = [];
      }
    });
  }

  async receive(): Promise<T | null> throws JsonError {
    while (true) {
      const step = this.#state.pair.lock.update(
        (
          st: Mut<{ sides: __WtSide[] }>,
        ):
          | { kind: "msg"; raw: string }
          | { kind: "closed" }
          | { kind: "wait"; bell: Channel<boolean> } => {
          if (st.sides[0]!.queue.length > 0)
            return { kind: "msg", raw: st.sides[0]!.queue.shift()! };
          if (st.sides[0]!.closed || st.sides[0]!.peerClosed)
            return { kind: "closed" };
          const bell = new Channel<boolean>(1);
          st.sides[0]!.waiters.push(bell.clone());
          return { kind: "wait", bell };
        },
      );
      if (step.kind === "msg") return JSON.parse<T>(step.raw);
      if (step.kind === "closed") return null;
      await step.bell.receive();
    }
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<T> {
    while (true) {
      try {
        const next = await this.receive();
        if (next === null) return;
        yield next;
      } catch (_e) {
        return;
      }
    }
  }

  async terminate(): Promise<i64> {
    __wtIpcClose(this.#state.ipc);
    const step = this.#state.lock.update(
      (
        s: Mut<__WtWorkerInner>,
      ):
        | { kind: "done"; code: i64 }
        | { kind: "wait"; bell: Channel<i64> } => {
        s.terminated = true;
        if (s.exited) return { kind: "done", code: s.exitCode };
        if (s.child !== null) s.child.kill("SIGTERM");
        const bell = new Channel<i64>(1);
        s.exitWaiters.push(bell.clone());
        return { kind: "wait", bell };
      },
    );
    if (step.kind === "done") return step.code;
    const got = await step.bell.receive();
    return got ?? 143;
  }

  ref(): void {}

  unref(): void {}
}

// Internal hooks called by the compiler's startNodeWorkers lowering in main().
export function __nodeWorkerNumber(): i64 {
  const given = env("FISH_NODE_WORKER");
  if (given === null) return -1;
  return parseInt(given) ?? -1;
}

async function __wtBootstrapChild(): Promise<{
  pair: shared<__WtPair>;
  ipc: shared<__WtIpc>;
  readDone: Channel<boolean>;
}> throws IoError {
  const sockPath = env("FISH_NODE_WORKER_SOCKET") ?? "";
  const tidStr = env("FISH_NODE_WORKER_THREAD_ID") ?? "1";
  const dataJson = env("FISH_NODE_WORKER_DATA") ?? "null";
  const envDataJson = env("FISH_NODE_WORKER_ENV_DATA") ?? "";
  delete process.env.FISH_NODE_WORKER;
  delete process.env.FISH_NODE_WORKER_SOCKET;
  delete process.env.FISH_NODE_WORKER_THREAD_ID;
  delete process.env.FISH_NODE_WORKER_DATA;
  delete process.env.FISH_NODE_WORKER_ENV_DATA;

  __wtLoadEnvData(envDataJson);

  const stream: UnixStream = await UnixStream.connect(sockPath);
  const pair = shared(new __WtPair());
  const ipc = shared(new __WtIpc());
  __wtIpcAttach(ipc, stream.clone());
  spawn(__wtIpcWriteLoop(ipc.clone()));

  const tid = parseInt(tidStr) ?? 1;
  __WT_CONTEXT.update((c: Mut<__WtContext>) => {
    c.isMain = false;
    c.threadId = tid;
    c.workerDataJson = dataJson;
    c.parentPair = pair.clone();
    c.parentIpc = ipc.clone();
  });

  const readDone = new Channel<boolean>(1);
  const readDoneSend = readDone.clone();
  const pairForRead = pair.clone();
  const pairForClose = pair.clone();
  spawn(
    __wtReadLoop(
      stream,
      pairForRead,
      0,
      move () => {
        __wtMarkPeerClosed(pairForClose, 0);
        __wtWakeBool(readDoneSend.clone());
      },
    ),
  );

  return { pair, ipc, readDone };
}

async function __wtFinishChild(
  pair: shared<__WtPair>,
  ipc: shared<__WtIpc>,
  readDone: Channel<boolean>,
): Promise<void> {
  const port = new MessagePort<Json>(pair.clone(), 0, 1, ipc.clone());
  if (port.__hasMessageListeners()) {
    await readDone.receive();
  }
  await __wtIpcFlush(ipc);
  __wtIpcClose(ipc);
  __WT_CONTEXT.update((c: Mut<__WtContext>) => {
    c.parentPair = null;
    c.parentIpc = null;
  });
}

export async function __runNodeWorker(entry: () => Promise<void>): Promise<void> {
  try {
    const boot = await __wtBootstrapChild();
    await entry();
    await __wtFinishChild(boot.pair, boot.ipc, boot.readDone);
  } catch (e) {
    console.error("worker failed:", e.message);
    exit(1);
  }
  exit(0);
}

export async function __runNodeWorkerSync(entry: () => void): Promise<void> {
  try {
    const boot = await __wtBootstrapChild();
    entry();
    await __wtFinishChild(boot.pair, boot.ipc, boot.readDone);
  } catch (e) {
    console.error("worker failed:", e.message);
    exit(1);
  }
  exit(0);
}

export async function __runNodeWorkerPort(
  entry: (port: MessagePort<Json>) => Promise<void>,
): Promise<void> {
  try {
    const boot = await __wtBootstrapChild();
    const port = new MessagePort<Json>(boot.pair.clone(), 0, 1, boot.ipc.clone());
    await entry(port);
    await __wtFinishChild(boot.pair, boot.ipc, boot.readDone);
  } catch (e) {
    console.error("worker failed:", e.message);
    exit(1);
  }
  exit(0);
}

export async function __runNodeWorkerPortSync(
  entry: (port: MessagePort<Json>) => void,
): Promise<void> {
  try {
    const boot = await __wtBootstrapChild();
    const port = new MessagePort<Json>(boot.pair.clone(), 0, 1, boot.ipc.clone());
    entry(port);
    await __wtFinishChild(boot.pair, boot.ipc, boot.readDone);
  } catch (e) {
    console.error("worker failed:", e.message);
    exit(1);
  }
  exit(0);
}

export function __noNodeWorker(): void {
  if (__nodeWorkerNumber() < 0) return;
  console.error(
    "this program has no worker_threads worker numbered " +
      (env("FISH_NODE_WORKER") ?? ""),
  );
  exit(1);
}
