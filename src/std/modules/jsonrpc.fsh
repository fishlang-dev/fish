// JSON-RPC 2.0: a server whose methods take and give typed values, answering single requests,
// notifications and batches, over HTTP, WebSocket or standard input and output; and clients
// calling a server over HTTP, WebSocket, or a spawned child process's stdin and stdout.
import {
  spawn as spawnChild,
  type ChildExit,
  type ChildProcess,
  type StopOptions,
} from "std:child_process";

// Framing mode for JSON-RPC over a child process's stdio pipes:
// - "line": one JSON-RPC message per newline-delimited line (NDJSON)
// - "content-length": LSP-style `Content-Length: N\r\n\r\n<body>` framing using UTF-8 byte lengths
export type RpcFraming = "line" | "content-length";

// Options for spawning a JSON-RPC child process.
export type RpcSpawnOptions = {
  cwd?: string;
  env?: { [name: string]: string };
  framing?: RpcFraming;
  maxMessageBytes?: i64;
  stopGrace?: i64;
  onStderr?: (chunk: string) => void;
};

// Options for an individual JSON-RPC call.
export type RpcCallOptions = {
  timeoutMs?: i64;
  signal?: AbortSignal;
};

const DEFAULT_MAX_MESSAGE_BYTES: i64 = 16 * 1024 * 1024;
const MAX_HEADER_BYTES: i64 = 16 * 1024;

// An error a method returns to answer with, or what a call throws for one: code is
// JSON-RPC's, -32700 to -32600 for the protocol's own and -32000 to -32099 for a server's; data
// is any detail, as JSON text, "" for none.
export class RpcError extends Error {
  code: i64;
  data: string;
  constructor(code: i64, message: string, data?: string) {
    super(message);
    this.name = "RpcError";
    this.code = code;
    this.data = data ?? "";
  }
}

// A method as the server holds it: the params' JSON text in, the result's JSON text out.
type __rpcRun = (params: string) => Promise<string | RpcError>;
// The methods by name, shared so the handlers a server gives out see methods added later.
type __rpcTable = { names: RwLock<string[]>; runs: RwLock<__rpcRun[]> };

export class RpcServer {
  #table: shared<__rpcTable>;

  constructor() {
    // Named first: an empty array literal for a field of callables is typed 'never[]'.
    const runs: __rpcRun[] = [];
    this.#table = shared<__rpcTable>({
      names: new RwLock<string[]>([]),
      runs: new RwLock<__rpcRun[]>(runs),
    });
  }

  // Adds a method: its params are read as P, answered -32602 when they don't fit, and its result
  // written as R. A handler answers with an error by returning an RpcError, as a Rust handler
  // returns Err.
  method<P, R>(
    this: Mut<this>,
    name: string,
    handler: (params: P) => Promise<R | RpcError>,
  ) {
    assert(
      !name.startsWith("rpc."),
      "JSON-RPC keeps method names starting 'rpc.' for itself",
    );
    const run: __rpcRun = async (
      params: string,
    ): Promise<string | RpcError> => {
      // Not `P | null`: a P that admits null, as Json does for absent params, would read as unset.
      let given: P;
      try {
        given = JSON.parse<P>(params);
      } catch (e) {
        return new RpcError(
          -32602,
          "Invalid params",
          JSON.stringify(e.message),
        );
      }
      const result = await handler(given);
      if (result instanceof RpcError) return result;
      return JSON.stringify(result);
    };
    this.#table.names.update((n) => {
      n.push(name);
    });
    this.#table.runs.update((r) => {
      r.push(run);
    });
  }

  // The answer to one message, a request or a batch, as JSON text, or null when nothing needs
  // answering: notifications, and batches of them.
  async handle(text: string): Promise<string | null> {
    let parsed: Json = null;
    try {
      parsed = JSON.parse(text);
    } catch (e) {
      return __rpcAnswer("null", null, new RpcError(-32700, "Parse error"));
    }
    if (!Array.isArray(parsed)) return await this.__rpcOne(parsed);
    if (parsed.length === 0)
      return __rpcAnswer("null", null, new RpcError(-32600, "Invalid Request"));
    let answers: string[] = [];
    for (const item of parsed) {
      const one = await this.__rpcOne(item.clone());
      if (one !== null) answers.push(one);
    }
    return answers.length > 0 ? "[" + answers.join(",") + "]" : null;
  }

  // A handler for serve or a Router's post route: each POST body answered, 204 for one that
  // needs no answer.
  handler(): (req: Request) => Promise<Response> {
    const server = this.clone();
    return async (req: Request): Promise<Response> => {
      if (req.method !== "POST")
        return new Response("JSON-RPC takes POST\n", { status: 405 });
      const body = await req.text();
      const answer = await server.handle(body);
      if (answer === null) return new Response(null, { status: 204 });
      let headers = new Headers();
      headers.set("content-type", "application/json");
      return new Response(answer, { headers: headers });
    };
  }

  // Answers each message a WebSocket connection sends, until it closes.
  async serveWebSocket(ws: ServerWebSocket): Promise<void> {
    for await (const m of ws) {
      if (typeof m !== "string") continue;
      const answer = await this.handle(m);
      if (answer !== null) ws.send(answer);
    }
  }

  // Answers messages on standard input, one per line, on standard output, until input ends, as
  // newline-delimited JSON-RPC tools speak it.
  async serveStdio(): Promise<void> {
    while (true) {
      const line = await readLine();
      if (line === null) return;
      if (line.trim().length === 0) continue;
      const answer = await this.handle(line);
      if (answer !== null) process.stdout.write(answer + "\n");
    }
  }

  // Another handle on the same methods.
  clone(): RpcServer {
    let copy = new RpcServer();
    copy.#table = this.#table.clone();
    return copy;
  }

  async __rpcOne(message: Json): Promise<string | null> {
    if (!(message instanceof Map))
      return __rpcAnswer("null", null, new RpcError(-32600, "Invalid Request"));
    const id = message.get("id");
    const hasId = message.has("id");
    const idText = hasId ? JSON.stringify(id) : "null";
    const method = message.get("method");
    if (
      message.get("jsonrpc") !== "2.0" ||
      typeof method !== "string" ||
      (hasId && id !== null && typeof id !== "string" && typeof id !== "number")
    )
      return __rpcAnswer(idText, null, new RpcError(-32600, "Invalid Request"));
    const params = message.get("params");
    if (params !== null && !Array.isArray(params) && !(params instanceof Map))
      return __rpcAnswer(idText, null, new RpcError(-32600, "Invalid Request"));
    const at = this.#table.names.read((n) => n.indexOf(method));
    if (at < 0)
      return hasId
        ? __rpcAnswer(idText, null, new RpcError(-32601, "Method not found"))
        : null;
    const run = this.#table.runs.read((r) => r[at as usize].clone());
    const given = message.has("params") ? JSON.stringify(params) : "null";
    const result = await run(given);
    if (!hasId) return null;
    if (typeof result === "string") return __rpcAnswer(idText, result, null);
    return __rpcAnswer(idText, null, result);
  }
}

function __rpcAnswer(
  id: string,
  result: string | null,
  error: RpcError | null,
): string {
  if (error !== null)
    return (
      '{"jsonrpc":"2.0","error":{"code":' +
      String(error.code) +
      ',"message":' +
      JSON.stringify(error.message) +
      (error.data.length > 0 ? ',"data":' + error.data : "") +
      '},"id":' +
      id +
      "}"
    );
  return '{"jsonrpc":"2.0","result":' + result! + ',"id":' + id + "}";
}

type __rpcError = { code: i64; message: string; data?: Json };
type __rpcReply = { result?: Json; error?: __rpcError; id?: Json };

// A client calling a server over HTTP, a POST per call, over a WebSocket, or over a spawned
// child process's stdin and stdout, whose answers are matched to calls by id.
export class RpcClient {
  #url: string;
  #socket: shared<__rpcSocket> | null;
  #child: shared<__rpcChild> | null;
  #next: Atomic<i64>;

  constructor(
    url: string,
    socket: shared<__rpcSocket> | null,
    child: shared<__rpcChild> | null = null,
  ) {
    this.#url = url;
    this.#socket = socket;
    this.#child = child;
    this.#next = new Atomic(0);
  }

  // A client posting each call to an HTTP endpoint.
  static http(url: string): RpcClient {
    return new RpcClient(url, null, null);
  }

  // A client over a WebSocket connection to the URL, with a task reading its answers.
  static async webSocket(url: string): Promise<RpcClient> throws IoError {
    let ws = new WebSocket(url.clone());
    await ws.opened();
    const socket = shared<__rpcSocket>({
      ws: ws,
      waiting: new Lock<__rpcWaiter[]>([]),
      closed: new Atomic(false),
    });
    spawn(__rpcReader(socket.clone()));
    return new RpcClient(url, socket, null);
  }

  // Spawns a child process and speaks JSON-RPC 2.0 over its stdin and stdout, keeping stderr
  // separate, handling incoming requests and notifications from the child, enforcing
  // maxMessageBytes, and stopping the child cleanly through child.stop() on close/dispose.
  static spawn(
    command: string,
    args: string[] = [],
    options: RpcSpawnOptions = {},
  ): RpcClient throws IoError {
    const maxMessageBytes =
      options.maxMessageBytes ?? DEFAULT_MAX_MESSAGE_BYTES;
    if (maxMessageBytes <= 0) {
      let err = new IoError("maxMessageBytes must be positive");
      err.code = "ERR_INVALID_ARG_VALUE";
      throw err;
    }
    const stopGrace = options.stopGrace ?? 5000;
    if (stopGrace < 0) {
      let err = new IoError("stopGrace must be non-negative");
      err.code = "ERR_INVALID_ARG_VALUE";
      throw err;
    }
    const framing: RpcFraming = options.framing ?? "line";
    const child = spawnChild(command, args, {
      cwd: options.cwd,
      env: options.env,
      stdio: ["pipe", "pipe", "pipe"],
      processGroup: true,
    });
    const reqRuns: __rpcRun[] = [];
    const notifRuns: __rpcNotifRun[] = [];
    const state = shared<__rpcChild>({
      child: child,
      framing: framing,
      maxMessageBytes: maxMessageBytes,
      stopGrace: stopGrace,
      outgoing: new Channel<string>(64),
      waiting: new Lock<__rpcChildWaiter[]>([]),
      reqNames: new RwLock<string[]>([]),
      reqRuns: new RwLock<__rpcRun[]>(reqRuns),
      notifNames: new RwLock<string[]>([]),
      notifRuns: new RwLock<__rpcNotifRun[]>(notifRuns),
      notifChan: new Channel<__rpcIncomingNotif>(64),
      stderrChan: new Channel<string>(64),
      stderrConsumed: new Atomic(false),
      onStderr: new RwLock<((chunk: string) => void) | null>(options.onStderr),
      closed: new Atomic(false),
      stopStarted: new Atomic(false),
      fatal: new Lock<RpcError[]>([]),
      exitReady: new Channel<ChildExit>(1),
    });
    const startState = state.clone();
    setTimeout(() => __rpcStartChildTasks(startState.clone()), 0);
    return new RpcClient("", null, state);
  }

  // Registers a handler for incoming JSON-RPC requests initiated by a spawned child process.
  onRequest<P, R>(
    method: string,
    handler: (params: P) => Promise<R | RpcError>,
  ): void {
    const child = this.#child.clone();
    if (child === null) return;
    const run: __rpcRun = async (
      params: string,
    ): Promise<string | RpcError> => {
      let given: P;
      try {
        given = JSON.parse<P>(params);
      } catch (e) {
        return new RpcError(
          -32602,
          "Invalid params",
          JSON.stringify(e.message),
        );
      }
      const result = await handler(given);
      if (result instanceof RpcError) return result;
      return JSON.stringify(result);
    };
    child.reqNames.update((n) => {
      const at = n.indexOf(method);
      if (at >= 0) {
        child.reqRuns.update((r) => {
          r[at as usize] = run;
        });
      } else {
        n.push(method);
        child.reqRuns.update((r) => {
          r.push(run);
        });
      }
    });
  }

  // Registers a handler for incoming JSON-RPC notifications from a spawned child process.
  onNotification<P>(
    method: string,
    handler: (params: P) => Promise<void>,
  ): void {
    const child = this.#child.clone();
    if (child === null) return;
    const run: __rpcNotifRun = async (params: string): Promise<void> => {
      let given: P;
      try {
        given = JSON.parse<P>(params);
      } catch (_e) {
        return;
      }
      await handler(given);
    };
    child.notifNames.update((n) => {
      const at = n.indexOf(method);
      if (at >= 0) {
        child.notifRuns.update((r) => {
          r[at as usize] = run;
        });
      } else {
        n.push(method);
        child.notifRuns.update((r) => {
          r.push(run);
        });
      }
    });
  }

  // Stream of decoded UTF-8 chunks from a spawned child's stderr, kept separate from JSON-RPC.
  get stderr(): Dyn<AsyncGenerator<string>> {
    const child = this.#child.clone();
    return __rpcStderrStream(child);
  }

  // Resolves to the child process's exit code/signal once it exits, or null for non-child clients.
  get exited(): Promise<ChildExit | null> {
    const child = this.#child.clone();
    return __rpcChildExited(child);
  }

  // Calls a method with params, which serialize as JSON, and reads its result as R; an error the
  // server answers is thrown as an RpcError, and one reaching it as an IoError.
  async call<P, R>(
    method: string,
    params: P,
    options: RpcCallOptions = {},
  ): Promise<R> throws RpcError | IoError {
    if (options.signal !== null && options.signal.aborted) {
      throw new RpcError(-32000, "JSON-RPC call aborted");
    }
    if (options.timeoutMs !== null && options.timeoutMs <= 0) {
      throw new RpcError(-32000, "JSON-RPC call timed out");
    }
    const id = this.#next.add(1) + 1;
    const text =
      '{"jsonrpc":"2.0","method":' +
      JSON.stringify(method) +
      ',"params":' +
      JSON.stringify(params) +
      ',"id":' +
      String(id) +
      "}";
    const child = this.#child.clone();
    if (child !== null) {
      const reply = await __rpcChildCall(child, text, id, options);
      return __rpcResult<R>(reply);
    }
    const reply = await this.__rpcSend(text, id);
    return __rpcResult<R>(reply ?? "");
  }

  // Sends a notification, which gets no answer.
  async notify<P>(method: string, params: P): Promise<void> throws IoError {
    const text =
      '{"jsonrpc":"2.0","method":' +
      JSON.stringify(method) +
      ',"params":' +
      JSON.stringify(params) +
      "}";
    const child = this.#child.clone();
    if (child !== null) {
      await __rpcChildNotify(child, text);
      return;
    }
    await this.__rpcSend(text, 0);
  }

  // Closes the WebSocket or stops the spawned child process via child.stop(); an HTTP client
  // has nothing to close.
  close(): void {
    const socket = this.#socket.clone();
    if (socket !== null && !socket.closed.exchange(true)) socket.ws.close();
    const child = this.#child.clone();
    if (child !== null) __rpcChildCloseSync(child);
  }

  // Stops a spawned child process via child.stop() and waits for it to exit; returns null for
  // HTTP/WebSocket clients after closing them.
  async stop(
    options: StopOptions = {},
  ): Promise<ChildExit | null> throws IoError {
    const child = this.#child.clone();
    if (child === null) {
      this.close();
      return null;
    }
    __rpcChildBeginShutdown(
      child.clone(),
      new RpcError(-32000, "JSON-RPC client closed"),
    );
    const grace = options.grace ?? child.stopGrace;
    return await child.child.stop({ grace, signal: options.signal });
  }

  [Symbol.dispose](): void {
    this.close();
  }

  async __rpcSend(
    text: string,
    id: i64,
  ): Promise<string | null> throws IoError {
    const socket = this.#socket.clone();
    if (socket === null) {
      let headers = new Headers();
      headers.set("content-type", "application/json");
      const posted = await __rpcPost(this.#url.clone(), text, headers);
      if (typeof posted === "string") throw new IoError(posted);
      const res = posted;
      const body = await res.text();
      if (id === 0) return null;
      if (res.status !== 200)
        throw new IoError("the JSON-RPC server answered " + String(res.status));
      return body;
    }
    if (id === 0) {
      socket.ws.send(text);
      return null;
    }
    const answer = new Channel<string>(1);
    socket.waiting.update((w) => {
      w.push({ id: id, answer: answer.clone() });
    });
    using _turn = new __rpcTurn(socket.clone(), id);
    socket.ws.send(text);
    const got = await answer.receive();
    if (got === null)
      throw new IoError(
        "the JSON-RPC WebSocket closed before the call was answered",
      );
    return got;
  }
}

type __rpcWaiter = { id: i64; answer: Channel<string> };
type __rpcSocket = {
  ws: WebSocket;
  waiting: Lock<__rpcWaiter[]>;
  closed: Atomic<boolean>;
};

type __rpcOutcome = { reply: string | null; error: RpcError | null };
type __rpcChildWaiter = { id: i64; answer: Channel<__rpcOutcome> };
type __rpcNotifRun = (params: string) => Promise<void>;
type __rpcIncomingNotif = { method: string; params: string };
type __rpcChild = {
  child: ChildProcess;
  framing: RpcFraming;
  maxMessageBytes: i64;
  stopGrace: i64;
  outgoing: Channel<string>;
  waiting: Lock<__rpcChildWaiter[]>;
  reqNames: RwLock<string[]>;
  reqRuns: RwLock<__rpcRun[]>;
  notifNames: RwLock<string[]>;
  notifRuns: RwLock<__rpcNotifRun[]>;
  notifChan: Channel<__rpcIncomingNotif>;
  stderrChan: Channel<string>;
  stderrConsumed: Atomic<boolean>;
  onStderr: RwLock<((chunk: string) => void) | null>;
  closed: Atomic<boolean>;
  stopStarted: Atomic<boolean>;
  fatal: Lock<RpcError[]>;
  exitReady: Channel<ChildExit>;
};

class __rpcChildTurn {
  private state: shared<__rpcChild>;
  private id: i64;
  constructor(state: shared<__rpcChild>, id: i64) {
    this.state = state;
    this.id = id;
  }
  [Symbol.dispose]() {
    this.state.waiting.update((w) => {
      const at = w.findIndex((one) => one.id === this.id);
      if (at >= 0) w.splice(at, 1);
    });
  }
}

function __rpcCloneError(err: Ref<RpcError>): RpcError {
  return new RpcError(err.code, err.message.clone(), err.data.clone());
}

function __rpcFatalError(state: Ref<shared<__rpcChild>>): RpcError | null {
  return state.fatal.update((f): RpcError | null =>
    f.length > 0 ? __rpcCloneError(f[0]!) : null,
  );
}

function __rpcChildBeginShutdown(
  state: shared<__rpcChild>,
  err: RpcError,
): void {
  state.fatal.update((f) => {
    if (f.length === 0) f.push(__rpcCloneError(err));
  });
  state.closed.store(true);
  state.outgoing.close();
  state.waiting.update((w) => {
    for (const one of w) {
      const _drop = one.answer.trySend({
        reply: null,
        error: __rpcCloneError(err),
      });
      one.answer.close();
    }
    w.splice(0);
  });
}

async function __rpcStartChildTasks(state: shared<__rpcChild>): Promise<void> {
  // Attach stdout and stderr readers before observing exited so no output is drained unread.
  const outStream = state.child.stdout;
  const errStream = state.child.stderr;
  const exitPromise = state.child.exited;
  spawn(__rpcChildWriter(state.clone()));
  spawn(__rpcChildReader(state.clone(), outStream));
  spawn(__rpcChildStderrPump(state.clone(), errStream));
  spawn(__rpcChildNotifLoop(state.clone()));
  spawn(__rpcChildExitWatcher(state, exitPromise));
}

async function __rpcStopChildBg(
  state: shared<__rpcChild>,
  grace: i64,
): Promise<void> {
  try {
    const _exit = await state.child.stop({ grace });
  } catch (_e) {}
}

function __rpcChildCloseSync(state: shared<__rpcChild>): void {
  __rpcChildBeginShutdown(
    state.clone(),
    new RpcError(-32000, "JSON-RPC client closed"),
  );
  if (!state.stopStarted.exchange(true)) {
    const grace = state.stopGrace;
    setTimeout(() => __rpcStopChildBg(state.clone(), grace), 0);
  }
}

function __rpcFrameMessage(
  text: string,
  framing: RpcFraming,
  maxMessageBytes: i64,
): string | null {
  const byteLen = new TextEncoder().encode(text).length as i64;
  if (byteLen > maxMessageBytes) return null;
  if (framing === "content-length") {
    return "Content-Length: " + String(byteLen) + "\r\n\r\n" + text;
  }
  return text + "\n";
}

async function __rpcEnqueueFrame(
  state: shared<__rpcChild>,
  framed: string,
): Promise<boolean> {
  if (state.closed.load() || state.outgoing.isClosed) return false;
  await state.outgoing.send(framed);
  return !state.closed.load();
}

async function __rpcWaitOutcome(
  answer: Channel<__rpcOutcome>,
): Promise<__rpcOutcome | null> {
  return await answer.receive();
}

async function __rpcWaitTimeout(
  ms: i64,
  signal: AbortSignal | null,
): Promise<__rpcOutcome | null> {
  if (signal !== null) {
    if (signal.aborted) {
      return {
        reply: null,
        error: new RpcError(-32000, "JSON-RPC call aborted"),
      };
    }
    try {
      await sleep(ms, signal);
    } catch (_e) {
      return {
        reply: null,
        error: new RpcError(-32000, "JSON-RPC call aborted"),
      };
    }
    return {
      reply: null,
      error: new RpcError(
        -32000,
        "JSON-RPC call timed out after " + String(ms) + "ms",
      ),
    };
  }
  await sleep(ms);
  return {
    reply: null,
    error: new RpcError(
      -32000,
      "JSON-RPC call timed out after " + String(ms) + "ms",
    ),
  };
}

async function __rpcWaitSignal(
  signal: AbortSignal,
): Promise<__rpcOutcome | null> {
  while (!signal.aborted) {
    try {
      await sleep(60000, signal);
    } catch (_e) {
      break;
    }
  }
  return { reply: null, error: new RpcError(-32000, "JSON-RPC call aborted") };
}

async function __rpcChildCall(
  state: shared<__rpcChild>,
  text: string,
  id: i64,
  options: RpcCallOptions,
): Promise<string> throws RpcError | IoError {
  const existingFatal = __rpcFatalError(state);
  if (existingFatal !== null) throw existingFatal;
  if (state.closed.load()) {
    throw new RpcError(-32000, "JSON-RPC child process is closed");
  }
  const framed = __rpcFrameMessage(text, state.framing, state.maxMessageBytes);
  if (framed === null) {
    throw new RpcError(
      -32600,
      "JSON-RPC message exceeds maxMessageBytes (" +
        String(state.maxMessageBytes) +
        ")",
    );
  }
  const answer = new Channel<__rpcOutcome>(1);
  state.waiting.update((w) => {
    w.push({ id: id, answer: answer.clone() });
  });
  using _turn = new __rpcChildTurn(state.clone(), id);
  if (state.closed.load()) {
    const fatal = __rpcFatalError(state);
    if (fatal !== null) throw fatal;
    throw new RpcError(-32000, "JSON-RPC child process is closed");
  }
  const sent = await __rpcEnqueueFrame(state.clone(), framed);
  if (!sent) {
    const fatal = __rpcFatalError(state);
    if (fatal !== null) throw fatal;
    throw new RpcError(-32000, "JSON-RPC child process closed before sending");
  }
  let got: __rpcOutcome | null;
  if (options.timeoutMs !== null) {
    got = await Promise.race([
      __rpcWaitOutcome(answer),
      __rpcWaitTimeout(options.timeoutMs, options.signal),
    ]);
  } else if (options.signal !== null) {
    got = await Promise.race([
      __rpcWaitOutcome(answer),
      __rpcWaitSignal(options.signal),
    ]);
  } else {
    got = await answer.receive();
  }
  if (got === null) {
    const fatal = __rpcFatalError(state);
    if (fatal !== null) throw fatal;
    throw new RpcError(
      -32000,
      "JSON-RPC child process closed before the call was answered",
    );
  }
  if (got.error !== null) throw got.error;
  return got.reply ?? "";
}

async function __rpcChildNotify(
  state: shared<__rpcChild>,
  text: string,
): Promise<void> throws IoError {
  if (state.closed.load()) {
    throw new IoError("JSON-RPC child process is closed");
  }
  const framed = __rpcFrameMessage(text, state.framing, state.maxMessageBytes);
  if (framed === null) {
    throw new IoError(
      "JSON-RPC message exceeds maxMessageBytes (" +
        String(state.maxMessageBytes) +
        ")",
    );
  }
  const sent = await __rpcEnqueueFrame(state.clone(), framed);
  if (!sent) {
    throw new IoError("JSON-RPC child process is closed");
  }
}

async function __rpcChildWriter(state: shared<__rpcChild>): Promise<void> {
  while (true) {
    const framed = await state.outgoing.receive();
    if (framed === null) break;
    try {
      await state.child.stdin.write(framed);
    } catch (e) {
      __rpcChildBeginShutdown(
        state.clone(),
        new RpcError(-32000, "JSON-RPC child stdin write failed: " + e.message),
      );
      break;
    }
  }
  try {
    await state.child.stdin.end();
  } catch (_e) {}
}

async function __rpcChildStderrPump(
  state: shared<__rpcChild>,
  errStream: Dyn<AsyncGenerator<string>>,
): Promise<void> {
  for await (const chunk of errStream) {
    state.onStderr.read((cb) => {
      if (cb !== null) cb(chunk.clone());
    });
    if (state.stderrConsumed.load()) {
      if (!state.stderrChan.isClosed) {
        await state.stderrChan.send(chunk);
      }
    } else {
      const _dropped = state.stderrChan.trySend(chunk);
    }
  }
  state.stderrChan.close();
}

async function* __rpcStderrStream(
  state: shared<__rpcChild> | null,
): AsyncGenerator<string> {
  if (state === null) return;
  state.stderrConsumed.store(true);
  try {
    while (true) {
      const chunk = await state.stderrChan.receive();
      if (chunk === null) break;
      yield chunk;
    }
  } finally {
    state.stderrConsumed.store(false);
    while (state.stderrChan.tryReceive() !== null) {}
  }
}

function __rpcExitError(exit: Ref<ChildExit>): RpcError {
  if (exit.signal !== null) {
    return new RpcError(
      -32000,
      "JSON-RPC child process exited (signal " + exit.signal + ")",
    );
  }
  if (exit.code !== null) {
    return new RpcError(
      -32000,
      "JSON-RPC child process exited (code " + String(exit.code) + ")",
    );
  }
  return new RpcError(-32000, "JSON-RPC child process exited");
}

async function __rpcChildExitWatcher(
  state: shared<__rpcChild>,
  exitPromise: Promise<i64>,
): Promise<void> {
  const _raw = await exitPromise;
  const info: ChildExit = {
    code: state.child.exitCode,
    signal: state.child.signalCode,
  };
  await state.exitReady.send(info.clone());
  __rpcChildBeginShutdown(state, __rpcExitError(info));
}

async function __rpcChildExited(
  state: shared<__rpcChild> | null,
): Promise<ChildExit | null> {
  if (state === null) return null;
  while (true) {
    const info = await state.exitReady.receive();
    if (info !== null) {
      await state.exitReady.send(info.clone());
      return info;
    }
  }
}

async function __rpcAwaitExitBrief(
  state: shared<__rpcChild>,
): Promise<ChildExit | null> {
  return await __rpcChildExited(state);
}

async function __rpcSleepNull(ms: i64): Promise<ChildExit | null> {
  await sleep(ms);
  return null;
}

async function __rpcChildNotifLoop(state: shared<__rpcChild>): Promise<void> {
  while (true) {
    const item = await state.notifChan.receive();
    if (item === null) break;
    const at = state.notifNames.read((n) => n.indexOf(item.method));
    if (at < 0) continue;
    const run = state.notifRuns.read((r) => r[at as usize].clone());
    await run(item.params);
  }
}

async function __rpcHandleChildRequest(
  state: shared<__rpcChild>,
  method: string,
  idText: string,
  paramsText: string,
): Promise<void> {
  const at = state.reqNames.read((n) => n.indexOf(method));
  let answerText: string;
  if (at < 0) {
    answerText = __rpcAnswer(
      idText,
      null,
      new RpcError(-32601, "Method not found"),
    );
  } else {
    const run = state.reqRuns.read((r) => r[at as usize].clone());
    const result = await run(paramsText);
    if (typeof result === "string") {
      answerText = __rpcAnswer(idText, result, null);
    } else {
      answerText = __rpcAnswer(idText, null, result);
    }
  }
  const framed = __rpcFrameMessage(
    answerText,
    state.framing,
    state.maxMessageBytes,
  );
  if (framed !== null) {
    const _sent = await __rpcEnqueueFrame(state, framed);
  }
}

async function __rpcDispatchChildMessage(
  state: shared<__rpcChild>,
  text: string,
): Promise<void> {
  let parsed: Json;
  try {
    parsed = JSON.parse(text);
  } catch (_e) {
    return;
  }
  if (!(parsed instanceof Map)) return;
  const method = parsed.get("method");
  if (typeof method === "string") {
    const paramsText = parsed.has("params")
      ? JSON.stringify(parsed.get("params"))
      : "null";
    if (parsed.has("id")) {
      const idText = JSON.stringify(parsed.get("id"));
      spawn(__rpcHandleChildRequest(state, method, idText, paramsText));
    } else {
      if (!state.notifChan.isClosed) {
        await state.notifChan.send({ method: method, params: paramsText });
      }
    }
    return;
  }
  if (!parsed.has("id")) return;
  const given = parsed.get("id");
  if (typeof given !== "number") return;
  const id = given as i64;
  const waiter = state.waiting.update((w): Channel<__rpcOutcome> | null => {
    for (let i: usize = 0; i < w.length; i++) {
      if (w[i].id === id) {
        let taken = w.splice(i as i64, 1);
        return taken.pop()!.answer;
      }
    }
    return null;
  });
  if (waiter !== null) {
    await waiter.send({ reply: text, error: null });
  }
}

// Finds `\r\n\r\n` starting at `from` in `buf`, or -1 if not yet present.
function __rpcHeadersEnd(buf: Ref<u8[]>, from: usize): i64 {
  for (let i = from; i < buf.length && buf.length - i >= 4; i++) {
    if (
      buf[i] === 13 &&
      buf[i + 1] === 10 &&
      buf[i + 2] === 13 &&
      buf[i + 3] === 10
    ) {
      return i as i64;
    }
  }
  return -1;
}

// Parses Content-Length from an LSP header block. Returns >= 0 on success, -1 for missing,
// duplicate, or malformed Content-Length, or -2 when the declared length exceeds maxMessageBytes.
function __rpcParseContentLength(headerText: string, maxBytes: i64): i64 {
  const lines = headerText.split("\r\n");
  let found: i64 = -1;
  for (const line of lines) {
    const colon = line.indexOf(":");
    if (colon <= 0) continue;
    const name = line.slice(0, colon).trim().toLowerCase();
    if (name !== "content-length") continue;
    if (found >= 0) return -1;
    const digits = line.slice(colon + 1).trim();
    if (digits.length === 0) return -1;
    let value: i64 = 0;
    for (let i: usize = 0; i < digits.length; i++) {
      const ch = digits.charCodeAt(i);
      if (ch < 48 || ch > 57) return -1;
      const d = (ch - 48) as i64;
      if (d > maxBytes || value > (maxBytes - d) / 10) return -2;
      value = value * 10 + d;
    }
    found = value;
  }
  return found;
}

async function __rpcChildReader(
  state: shared<__rpcChild>,
  outStream: Dyn<AsyncGenerator<string>>,
): Promise<void> {
  const maxBytes = state.maxMessageBytes;
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();
  let failed: RpcError | null = null;

  if (state.framing === "line") {
    let lineBuf: u8[] = [];
    for await (const chunk of outStream) {
      const bytes = encoder.encode(chunk);
      for (const b of bytes) {
        if (b === 10) {
          if (lineBuf.length > 0 && lineBuf[lineBuf.length - 1] === 13) {
            lineBuf.pop();
          }
          if ((lineBuf.length as i64) > maxBytes) {
            failed = new RpcError(
              -32600,
              "JSON-RPC message exceeds maxMessageBytes (" +
                String(maxBytes) +
                ")",
            );
            break;
          }
          const line = decoder.decode(lineBuf);
          lineBuf = [];
          if (line.trim().length > 0) {
            await __rpcDispatchChildMessage(state.clone(), line);
          }
        } else {
          lineBuf.push(b);
          if ((lineBuf.length as i64) > maxBytes + 1) {
            failed = new RpcError(
              -32600,
              "JSON-RPC message exceeds maxMessageBytes (" +
                String(maxBytes) +
                ")",
            );
            break;
          }
        }
      }
      if (failed !== null) break;
    }
    if (failed === null && lineBuf.length > 0) {
      if (lineBuf[lineBuf.length - 1] === 13) lineBuf.pop();
      if ((lineBuf.length as i64) > maxBytes) {
        failed = new RpcError(
          -32600,
          "JSON-RPC message exceeds maxMessageBytes (" + String(maxBytes) + ")",
        );
      } else {
        const line = decoder.decode(lineBuf);
        if (line.trim().length > 0) {
          await __rpcDispatchChildMessage(state.clone(), line);
        }
      }
    }
  } else {
    let buf: u8[] = [];
    let at: usize = 0;
    for await (const chunk of outStream) {
      const bytes = encoder.encode(chunk);
      for (const b of bytes) buf.push(b);
      while (true) {
        const end = __rpcHeadersEnd(buf, at);
        if (end < 0) {
          if (((buf.length - at) as i64) > MAX_HEADER_BYTES) {
            failed = new RpcError(
              -32600,
              "JSON-RPC header exceeds limit (" +
                String(MAX_HEADER_BYTES) +
                " bytes)",
            );
          }
          break;
        }
        const headerLen = (end as usize) - at;
        if ((headerLen as i64) > MAX_HEADER_BYTES) {
          failed = new RpcError(
            -32600,
            "JSON-RPC header exceeds limit (" +
              String(MAX_HEADER_BYTES) +
              " bytes)",
          );
          break;
        }
        const headerBytes = buf.slice(at as i64, end);
        const headerText = decoder.decode(headerBytes);
        const contentLen = __rpcParseContentLength(headerText, maxBytes);
        if (contentLen === -2) {
          failed = new RpcError(
            -32600,
            "JSON-RPC message exceeds maxMessageBytes (" +
              String(maxBytes) +
              ")",
          );
          break;
        }
        if (contentLen < 0) {
          failed = new RpcError(
            -32700,
            "invalid or missing Content-Length header",
          );
          break;
        }
        const bodyStart = (end as usize) + 4;
        if (buf.length - bodyStart < (contentLen as usize)) {
          if (((buf.length - bodyStart) as i64) > maxBytes) {
            failed = new RpcError(
              -32600,
              "JSON-RPC message exceeds maxMessageBytes (" +
                String(maxBytes) +
                ")",
            );
          }
          break;
        }
        const bodyEnd = bodyStart + (contentLen as usize);
        const bodyBytes = buf.slice(bodyStart as i64, bodyEnd as i64);
        at = bodyEnd;
        const body = decoder.decode(bodyBytes);
        await __rpcDispatchChildMessage(state.clone(), body);
      }
      if (failed !== null) break;
      if (at > 0) {
        buf = buf.slice(at as i64);
        at = 0;
      }
    }
  }

  state.notifChan.close();
  if (failed !== null) {
    __rpcChildBeginShutdown(state.clone(), failed);
    return;
  }
  // Stdout closed: give exit watcher a brief moment to capture the exit code/signal if the child
  // exited at the same time, then fail any remaining pending calls immediately.
  const exit = await Promise.race([
    __rpcAwaitExitBrief(state.clone()),
    __rpcSleepNull(50),
  ]);
  if (exit !== null) {
    __rpcChildBeginShutdown(state, __rpcExitError(exit));
  } else {
    __rpcChildBeginShutdown(
      state,
      new RpcError(
        -32000,
        "JSON-RPC child process closed stdout before answering",
      ),
    );
  }
}
// A call waiting for its answer: dropped before it comes, as by a timeout, it leaves the list.
class __rpcTurn {
  private socket: shared<__rpcSocket>;
  private id: i64;
  constructor(socket: shared<__rpcSocket>, id: i64) {
    this.socket = socket;
    this.id = id;
  }
  [Symbol.dispose]() {
    this.socket.waiting.update((w) => {
      const at = w.findIndex((one) => one.id === this.id);
      if (at >= 0) w.splice(at, 1);
    });
  }
}

// Hands each answer on the WebSocket to the call waiting for its id; once it closes, every call
// still waiting fails.
async function __rpcReader(socket: shared<__rpcSocket>): Promise<void> {
  const messages = socket.ws.__wsMessages();
  for await (const m of messages) {
    if (typeof m !== "string") continue;
    let id: i64 = -1;
    try {
      const reply = JSON.parse<__rpcReply>(m);
      const given = reply.id;
      if (typeof given === "number") id = given as i64;
    } catch (e) {}
    const waiter = socket.waiting.update((w): Channel<string> | null => {
      for (let i: usize = 0; i < w.length; i++) {
        if (w[i].id === id) {
          let taken = w.splice(i as i64, 1);
          return taken.pop()!.answer;
        }
      }
      return null;
    });
    if (waiter !== null) await waiter.send(m.clone());
  }
  socket.waiting.update((w) => {
    for (const one of w) one.answer.close();
    w.splice(0);
  });
}

function __rpcResult<R>(text: string): R throws RpcError {
  let reply: __rpcReply | null = null;
  try {
    reply = JSON.parse<__rpcReply>(text);
  } catch (e) {
    throw new RpcError(
      -32700,
      "the server's answer isn't JSON-RPC: " + e.message,
    );
  }
  const r = reply!;
  const error = r.error;
  if (error !== null)
    throw new RpcError(
      error.code,
      error.message,
      error.data !== null ? JSON.stringify(error.data) : "",
    );
  try {
    return JSON.parse<R>(JSON.stringify(r.result));
  } catch (e) {
    throw new RpcError(
      -32603,
      "the result doesn't fit the type asked for: " + e.message,
    );
  }
}

async function __rpcPost(
  url: string,
  text: string,
  headers: Headers,
): Promise<Response | string> {
  try {
    return await fetch(url, { method: "POST", headers: headers, body: text });
  } catch (e) {
    return e.message;
  }
}
