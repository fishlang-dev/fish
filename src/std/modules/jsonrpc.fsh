// JSON-RPC 2.0: a server whose methods take and give typed values, answering single requests,
// notifications and batches, over HTTP, WebSocket or standard input and output; and clients
// calling a server over HTTP or WebSocket.

// An error a method returns to answer with, or what a call throws for one: code is
// JSON-RPC's, -32700 to -32600 for the protocol's own and -32000 to -32099 for a server's; data
// is any detail, as JSON text, "" for none.
export class RpcError {
  name: string = "RpcError";
  code: i64;
  message: string;
  data: string;
  constructor(code: i64, message: string, data?: string) {
    this.code = code;
    this.message = message;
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
      if (answer !== null) console.log(answer);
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

// A client calling a server over HTTP, a POST per call, or over a WebSocket, whose answers are
// matched to calls by id.
export class RpcClient {
  #url: string;
  #socket: shared<__rpcSocket> | null;
  #next: Atomic<i64>;

  constructor(url: string, socket: shared<__rpcSocket> | null) {
    this.#url = url;
    this.#socket = socket;
    this.#next = new Atomic(0);
  }

  // A client posting each call to an HTTP endpoint.
  static http(url: string): RpcClient {
    return new RpcClient(url, null);
  }

  // A client over a WebSocket connection to the URL, with a task reading its answers.
  static async webSocket(url: string): Promise<RpcClient> throws IoError {
    let ws = new WebSocket(url.clone());
    await ws.opened();
    const socket = shared<__rpcSocket>({
      ws: ws,
      waiting: new Lock<__rpcWaiter[]>([]),
    });
    spawn(__rpcReader(socket.clone()));
    return new RpcClient(url, socket);
  }

  // Calls a method with params, which serialize as JSON, and reads its result as R; an error the
  // server answers is thrown as an RpcError, and one reaching it as an IoError.
  async call<P, R>(
    method: string,
    params: P,
  ): Promise<R> throws RpcError | IoError {
    const id = this.#next.add(1) + 1;
    const text =
      '{"jsonrpc":"2.0","method":' +
      JSON.stringify(method) +
      ',"params":' +
      JSON.stringify(params) +
      ',"id":' +
      String(id) +
      "}";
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
    await this.__rpcSend(text, 0);
  }

  // Closes the WebSocket a client made; an HTTP client has nothing to close.
  close() {
    const socket = this.#socket.clone();
    if (socket !== null) socket.ws.close();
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
type __rpcSocket = { ws: WebSocket; waiting: Lock<__rpcWaiter[]> };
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
