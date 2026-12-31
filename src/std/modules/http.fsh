import { shutdown } from "std:process";

// Node's http server and client, on serve and fetch: createServer's listener is called with each
// request and its response, and request/get send over fetch giving an IncomingMessage whose body
// is read with for await.
// ponytail: client request writes are buffered until end(); server responses stream on write() or
// flushHeaders().

// Sorted standard HTTP method names, matching Node's http.METHODS.
export const METHODS: string[] = [
  "ACL",
  "BIND",
  "CHECKOUT",
  "CONNECT",
  "COPY",
  "DELETE",
  "GET",
  "HEAD",
  "LINK",
  "LOCK",
  "M-SEARCH",
  "MERGE",
  "MKACTIVITY",
  "MKCALENDAR",
  "MKCOL",
  "MOVE",
  "NOTIFY",
  "OPTIONS",
  "PATCH",
  "POST",
  "PROPFIND",
  "PROPPATCH",
  "PURGE",
  "PUT",
  "QUERY",
  "REBIND",
  "REPORT",
  "SEARCH",
  "SOURCE",
  "SUBSCRIBE",
  "TRACE",
  "UNBIND",
  "UNLINK",
  "UNLOCK",
  "UNSUBSCRIBE",
];

// Standard HTTP status codes mapped to their reason phrases, matching Node's http.STATUS_CODES.
export const STATUS_CODES: Record<string, string> = {
  "100": "Continue",
  "101": "Switching Protocols",
  "102": "Processing",
  "103": "Early Hints",
  "200": "OK",
  "201": "Created",
  "202": "Accepted",
  "203": "Non-Authoritative Information",
  "204": "No Content",
  "205": "Reset Content",
  "206": "Partial Content",
  "207": "Multi-Status",
  "208": "Already Reported",
  "226": "IM Used",
  "300": "Multiple Choices",
  "301": "Moved Permanently",
  "302": "Found",
  "303": "See Other",
  "304": "Not Modified",
  "305": "Use Proxy",
  "307": "Temporary Redirect",
  "308": "Permanent Redirect",
  "400": "Bad Request",
  "401": "Unauthorized",
  "402": "Payment Required",
  "403": "Forbidden",
  "404": "Not Found",
  "405": "Method Not Allowed",
  "406": "Not Acceptable",
  "407": "Proxy Authentication Required",
  "408": "Request Timeout",
  "409": "Conflict",
  "410": "Gone",
  "411": "Length Required",
  "412": "Precondition Failed",
  "413": "Payload Too Large",
  "414": "URI Too Long",
  "415": "Unsupported Media Type",
  "416": "Range Not Satisfiable",
  "417": "Expectation Failed",
  "418": "I'm a Teapot",
  "421": "Misdirected Request",
  "422": "Unprocessable Entity",
  "423": "Locked",
  "424": "Failed Dependency",
  "425": "Too Early",
  "426": "Upgrade Required",
  "428": "Precondition Required",
  "429": "Too Many Requests",
  "431": "Request Header Fields Too Large",
  "451": "Unavailable For Legal Reasons",
  "500": "Internal Server Error",
  "501": "Not Implemented",
  "502": "Bad Gateway",
  "503": "Service Unavailable",
  "504": "Gateway Timeout",
  "505": "HTTP Version Not Supported",
  "506": "Variant Also Negotiates",
  "507": "Insufficient Storage",
  "508": "Loop Detected",
  "509": "Bandwidth Limit Exceeded",
  "510": "Not Extended",
  "511": "Network Authentication Required",
};

// RFC 9110 tchar: token characters allowed in an HTTP header field-name.
function __httpIsTokenChar(c: i64): boolean {
  if (c >= 48 && c <= 57) return true;
  if (c >= 65 && c <= 90) return true;
  if (c >= 97 && c <= 122) return true;
  return (
    c === 33 ||
    c === 35 ||
    c === 36 ||
    c === 37 ||
    c === 38 ||
    c === 39 ||
    c === 42 ||
    c === 43 ||
    c === 45 ||
    c === 46 ||
    c === 94 ||
    c === 95 ||
    c === 96 ||
    c === 124 ||
    c === 126
  );
}

// Validates an HTTP header field-name against RFC 9110 token syntax, throwing TypeError on
// empty names, whitespace, control characters, separators, or non-ASCII characters.
export function validateHeaderName(name: string): void throws TypeError {
  if (name.length === 0)
    throw new TypeError("Header name must be a valid HTTP token []");
  for (let i: usize = 0; i < name.length; i++) {
    const c = name.charCodeAt(i) as i64;
    if (!__httpIsTokenChar(c))
      throw new TypeError(
        "Header name must be a valid HTTP token [" + name + "]",
      );
  }
}

function __httpCheckHeaderString(
  name: Ref<string>,
  s: Ref<string>,
): void throws TypeError {
  for (let i: usize = 0; i < s.length; i++) {
    const c = s.charCodeAt(i) as i64;
    const ok = c === 9 || (c >= 32 && c <= 126) || (c >= 128 && c <= 255);
    if (!ok)
      throw new TypeError(
        'Invalid character in header content ["' + name + '"]',
      );
  }
}

// Validates an HTTP header field-value, rejecting CR, LF, NUL, other control characters, and
// code units outside HTAB / visible ASCII / obs-text to prevent header injection.
export function validateHeaderValue(
  name: string,
  value: string | i64 | string[],
): void throws TypeError {
  if (typeof value === "string") {
    __httpCheckHeaderString(name, value);
  } else if (Array.isArray(value)) {
    for (const item of value) __httpCheckHeaderString(name, item);
  }
}

type __httpStreamBox = shared<{
  stream: Lock<ReadableStream<u8[]>[]>;
}>;

// An incoming HTTP message: a server request (with method and url) or a client response (with
// statusCode and statusMessage). headers' names are lowercase with repeated values joined by
// ", "; rawHeaders keeps each name and value pair in order; for await reads the body chunks.
export class IncomingMessage {
  method: string;
  url: string;
  headers: Record<string, string>;
  rawHeaders: string[];
  httpVersion: string;
  statusCode: i64;
  statusMessage: string;
  #body: __httpStreamBox;

  constructor(
    method: string,
    url: string,
    headers: Record<string, string>,
    rawHeaders: string[],
    httpVersion: string,
    statusCode: i64,
    statusMessage: string,
    body: ReadableStream<u8[]> | null,
  ) {
    this.method = method;
    this.url = url;
    this.headers = headers;
    this.rawHeaders = rawHeaders;
    this.httpVersion = httpVersion;
    this.statusCode = statusCode;
    this.statusMessage = statusMessage;
    let list: ReadableStream<u8[]>[] = [];
    if (body !== null) list.push(body);
    this.#body = shared({ stream: new Lock<ReadableStream<u8[]>[]>(list) });
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<u8[]> {
    const stream = this.#body.stream.update((s) => s.pop());
    if (stream === null) return;
    for await (const chunk of stream) {
      yield chunk;
    }
  }

  async bytes(): Promise<u8[]> {
    const stream = this.#body.stream.update((s) => s.pop());
    if (stream === null) return [];
    let out: u8[] = [];
    for await (const chunk of stream) {
      for (const b of chunk) out.push(b);
    }
    return out;
  }

  async text(): Promise<string> {
    const bytes = await this.bytes();
    return new TextDecoder().decode(bytes);
  }
}

export type RequestListener = (
  req: IncomingMessage,
  res: ServerResponse,
) => void;
// A listener that awaits: createServer given an async function written in place is linked to
// createServerAsync, which takes one.
export type AsyncRequestListener = (
  req: IncomingMessage,
  res: ServerResponse,
) => Promise<void>;
export type OutgoingHttpHeaders = Record<string, string | i64>;
export type ServerListenOptions = {
  port?: i64;
  host?: string;
  signal?: AbortSignal;
};
export type AddressInfo = { address: string; family: string; port: i64 };
export type RequestOptions = {
  protocol?: string;
  host?: string;
  hostname?: string;
  port?: i64 | string;
  path?: string;
  method?: string;
  headers?: Record<string, string>;
  body?: string | u8[];
  timeout?: i64;
  signal?: AbortSignal;
};
export type ResponseCallback = (res: IncomingMessage) => void;

const __HTTP_HIGH_WATER_MARK: i64 = 16384;

type __httpReply = {
  status: i64;
  statusMessage: string;
  names: string[];
  values: string[][];
  body: u8[];
  chunks: u8[][];
  bufferedBytes: i64;
  highWaterMark: i64;
  needDrain: boolean;
  headersSent: boolean;
  streamed: boolean;
  ended: boolean;
  aborted: boolean;
  drainWaiters: Channel<boolean>[];
  drainListeners: (() => void)[];
  onceDrainListeners: (() => void)[];
  closeListeners: (() => void)[];
  onceCloseListeners: (() => void)[];
};
type __httpState = shared<{
  reply: Lock<__httpReply>;
  committed: Channel<boolean>;
  wake: Channel<boolean>;
}>;
type __httpLive = shared<{
  stopper: AbortController;
  port: Atomic<i64>;
  host: Lock<string[]>;
}>;

function __httpHeadersSentError(action: string): IoError {
  let e = new IoError(
    "Cannot " + action + " headers after they are sent to the client",
  );
  e.code = "ERR_HTTP_HEADERS_SENT";
  return e;
}

export function __httpCreateState(): __httpState {
  return shared({
    reply: new Lock<__httpReply>({
      status: 200,
      statusMessage: "",
      names: [],
      values: [],
      body: [],
      chunks: [],
      bufferedBytes: 0,
      highWaterMark: __HTTP_HIGH_WATER_MARK,
      needDrain: false,
      headersSent: false,
      streamed: false,
      ended: false,
      aborted: false,
      drainWaiters: [],
      drainListeners: [],
      onceDrainListeners: [],
      closeListeners: [],
      onceCloseListeners: [],
    }),
    committed: new Channel<boolean>(1),
    wake: new Channel<boolean>(1),
  });
}

class __HttpStreamGuard {
  #state: __httpState;

  constructor(state: __httpState) {
    this.#state = state;
  }

  [Symbol.dispose](this: Mut<this>) {
    const cleanup = this.#state.reply.update((r): {
      waiters: Channel<boolean>[];
      closeCbs: (() => void)[];
    } => {
      if (!r.ended) r.aborted = true;
      r.chunks = [];
      r.bufferedBytes = 0;
      r.needDrain = false;
      let waiters: Channel<boolean>[] = [];
      for (let i: usize = 0; i < r.drainWaiters.length; i++) {
        waiters.push(r.drainWaiters[i].clone());
      }
      r.drainWaiters = [];
      r.drainListeners = [];
      r.onceDrainListeners = [];
      let closeCbs: (() => void)[] = [];
      for (let i: usize = 0; i < r.closeListeners.length; i++) {
        closeCbs.push(r.closeListeners[i].clone());
      }
      for (let i: usize = 0; i < r.onceCloseListeners.length; i++) {
        closeCbs.push(r.onceCloseListeners[i].clone());
      }
      r.closeListeners = [];
      r.onceCloseListeners = [];
      return { waiters: waiters, closeCbs: closeCbs };
    });
    for (const w of cleanup.waiters) {
      w.trySend(false);
      w.close();
    }
    for (const cb of cleanup.closeCbs) {
      cb();
    }
  }
}

async function* __httpBodyStream(state: __httpState): AsyncGenerator<u8[]> {
  using _guard = new __HttpStreamGuard(state.clone());
  while (true) {
    const step = state.reply.update((r): {
      hasChunk: boolean;
      chunk: u8[];
      done: boolean;
    } => {
      if (r.chunks.length > 0) {
        const next = r.chunks.shift()!;
        return { hasChunk: true, chunk: next, done: false };
      }
      const emptyChunk: u8[] = [];
      return {
        hasChunk: false,
        chunk: emptyChunk,
        done: r.ended || r.aborted,
      };
    });
    if (step.hasChunk) {
      const sentLen = step.chunk.length as i64;
      yield step.chunk;
      const drained = state.reply.update((r): {
        waiters: Channel<boolean>[];
        listeners: (() => void)[];
      } => {
        if (r.bufferedBytes >= sentLen) r.bufferedBytes -= sentLen;
        else r.bufferedBytes = 0;
        if (r.bufferedBytes < r.highWaterMark) {
          const fireDrain = r.needDrain;
          r.needDrain = false;
          let waiters: Channel<boolean>[] = [];
          for (let i: usize = 0; i < r.drainWaiters.length; i++) {
            waiters.push(r.drainWaiters[i].clone());
          }
          r.drainWaiters = [];
          let listeners: (() => void)[] = [];
          if (fireDrain) {
            for (let i: usize = 0; i < r.drainListeners.length; i++) {
              listeners.push(r.drainListeners[i].clone());
            }
            for (let i: usize = 0; i < r.onceDrainListeners.length; i++) {
              listeners.push(r.onceDrainListeners[i].clone());
            }
            r.onceDrainListeners = [];
          }
          return { waiters: waiters, listeners: listeners };
        }
        const emptyWaiters: Channel<boolean>[] = [];
        const emptyListeners: (() => void)[] = [];
        return {
          waiters: emptyWaiters,
          listeners: emptyListeners,
        };
      });
      for (const w of drained.waiters) {
        w.trySend(true);
        w.close();
      }
      for (const cb of drained.listeners) {
        cb();
      }
      continue;
    }
    if (step.done) break;
    const _woke = await state.wake.receive();
  }
}

export function __httpBuildResponse(state: __httpState): Response {
  const snap = state.reply.update((r): {
    status: i64;
    statusMessage: string;
    names: string[];
    values: string[][];
    streamed: boolean;
    body: u8[];
  } => {
    const emptyBody: u8[] = [];
    const body = r.streamed ? emptyBody : r.body.clone();
    if (!r.streamed) {
      r.body = [];
    }
    return {
      status: r.status,
      statusMessage: r.statusMessage.clone(),
      names: r.names.clone(),
      values: r.values.clone(),
      streamed: r.streamed,
      body: body,
    };
  });
  let out = new Headers();
  for (let i: usize = 0; i < snap.names.length; i++) {
    for (const v of snap.values[i]) {
      out.append(snap.names[i].clone(), v.clone());
    }
  }
  const init: ResponseInit = {
    status: snap.status,
    statusText: snap.statusMessage,
    headers: out,
  };
  if (snap.streamed) {
    return new Response(ReadableStream.from(__httpBodyStream(state)), init);
  }
  return new Response(snap.body, init);
}

// A response's state is shared behind a lock, so its methods borrow it read-only and a task the
// listener starts can hold a copy and end it later.
export class ServerResponse {
  #state: __httpState;

  constructor(state: __httpState) {
    this.#state = state;
  }

  get headersSent(): boolean {
    return this.#state.reply.update((r): boolean => r.headersSent);
  }

  get statusCode(): i64 {
    return this.#state.reply.update((r): i64 => r.status);
  }

  set statusCode(code: i64) {
    this.#state.reply.update((r) => {
      if (!r.headersSent) r.status = code;
    });
  }

  get statusMessage(): string {
    return this.#state.reply.update((r): string => r.statusMessage.clone());
  }

  set statusMessage(msg: string) {
    this.#state.reply.update((r) => {
      if (!r.headersSent) r.statusMessage = msg.clone();
    });
  }

  get writableEnded(): boolean {
    return this.#state.reply.update((r): boolean => r.ended);
  }

  get writableLength(): i64 {
    return this.#state.reply.update((r): i64 => r.bufferedBytes);
  }

  get writableHighWaterMark(): i64 {
    return this.#state.reply.update((r): i64 => r.highWaterMark);
  }

  get writableNeedDrain(): boolean {
    return this.#state.reply.update((r): boolean => r.needDrain);
  }

  get destroyed(): boolean {
    return this.#state.reply.update((r): boolean => r.aborted);
  }

  // Replaces any value the header had; an array is sent as one header line per value.
  // Throws ERR_HTTP_HEADERS_SENT once headers have been committed.
  setHeader(
    name: string,
    value: string | i64 | string[],
  ): void throws IoError {
    let values: string[] = [];
    if (typeof value === "string") values.push(value);
    else if (Array.isArray(value)) values = value;
    else values.push(String(value));
    const sent = this.#state.reply.update((r): boolean => {
      if (r.headersSent) return true;
      __httpSet(r, name.clone(), values.clone());
      return false;
    });
    if (sent) throw __httpHeadersSentError("set");
  }

  // Returns the current value of a response header (case-insensitive), or null if not set.
  getHeader(name: string): string | null {
    const key = name.toLowerCase();
    return this.#state.reply.update((r): string | null => {
      for (let i: usize = 0; i < r.names.length; i++) {
        if (r.names[i].toLowerCase() === key) {
          return r.values[i].join(", ");
        }
      }
      return null;
    });
  }

  // Returns true if the named header is set (case-insensitive).
  hasHeader(name: string): boolean {
    const key = name.toLowerCase();
    return this.#state.reply.update((r): boolean => {
      for (let i: usize = 0; i < r.names.length; i++) {
        if (r.names[i].toLowerCase() === key) return true;
      }
      return false;
    });
  }

  // Returns the lowercase names of all headers currently set.
  getHeaderNames(): string[] {
    return this.#state.reply.update((r): string[] => {
      let out: string[] = [];
      for (let i: usize = 0; i < r.names.length; i++) {
        out.push(r.names[i].toLowerCase());
      }
      return out;
    });
  }

  // Removes a response header before headers are sent; throws ERR_HTTP_HEADERS_SENT after.
  removeHeader(name: string): void throws IoError {
    const key = name.toLowerCase();
    const sent = this.#state.reply.update((r): boolean => {
      if (r.headersSent) return true;
      for (let i: usize = 0; i < r.names.length; i++) {
        if (r.names[i].toLowerCase() === key) {
          r.names.splice(i as i64, 1);
          r.values.splice(i as i64, 1);
          return false;
        }
      }
      return false;
    });
    if (sent) throw __httpHeadersSentError("remove");
  }

  // Its headers join those setHeader set, replacing any of the same name.
  // Throws ERR_HTTP_HEADERS_SENT once headers have been committed.
  // ponytail: writeHead(status, statusMessage, headers) isn't taken, as an object literal can't
  // fit a union of string and Record yet; the status's standard reason is sent.
  writeHead(
    statusCode: i64,
    headers?: OutgoingHttpHeaders,
  ): void throws IoError {
    let given: [string, string][] = [];
    if (headers !== null)
      for (const [k, v] of Object.entries(headers))
        given.push([k, typeof v === "string" ? v : String(v)]);
    const sent = this.#state.reply.update((r): boolean => {
      if (r.headersSent) return true;
      r.status = statusCode;
      for (const pair of given)
        __httpSet(r, pair[0].clone(), [pair[1].clone()]);
      return false;
    });
    if (sent) throw __httpHeadersSentError("write");
  }

  // Commits status and headers immediately into a streamed Response so the client receives them
  // before any body chunks are written. A no-op if headers were already sent.
  flushHeaders(): void {
    const first = this.#state.reply.update((r): boolean => {
      if (r.headersSent) return false;
      r.headersSent = true;
      r.streamed = true;
      return true;
    });
    if (first) this.#state.committed.close();
  }

  // Sends a chunk immediately over a streamed Response, committing status and headers on the
  // first call. Returns false when the response has ended/aborted or when buffered bytes reach
  // highWaterMark (signaling backpressure; await drain() or listen for "drain").
  write(chunk: string | u8[]): boolean {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    const outcome = this.#state.reply.update((r): {
      ok: boolean;
      firstCommit: boolean;
      wake: boolean;
    } => {
      if (r.ended || r.aborted) {
        return { ok: false, firstCommit: false, wake: false };
      }
      const firstCommit = !r.headersSent;
      r.headersSent = true;
      r.streamed = true;
      const hasBytes = bytes.length > 0;
      if (hasBytes) {
        r.chunks.push(bytes.clone());
        r.bufferedBytes += bytes.length as i64;
      }
      const ok = r.bufferedBytes < r.highWaterMark;
      if (!ok) r.needDrain = true;
      return { ok: ok, firstCommit: firstCommit, wake: hasBytes };
    });
    if (outcome.firstCommit) this.#state.committed.close();
    if (outcome.wake) this.#state.wake.trySend(true);
    return outcome.ok;
  }

  // Waits until buffered bytes drop below highWaterMark so the caller can resume writing.
  // Returns true if drained while still open, or false if the response ended or the client
  // disconnected.
  async drain(): Promise<boolean> {
    const wait = this.#state.reply.update((r): {
      waiter: Channel<boolean> | null;
      open: boolean;
    } => {
      if (r.ended || r.aborted) return { waiter: null, open: false };
      if (r.bufferedBytes < r.highWaterMark) return { waiter: null, open: true };
      const ch = new Channel<boolean>(1);
      r.drainWaiters.push(ch.clone());
      return { waiter: ch, open: true };
    });
    if (wait.waiter === null) return wait.open;
    const ok = await wait.waiter!.receive();
    return ok === true;
  }

  // Registers a listener for "drain" or "close".
  on(event: string, listener: () => void): void {
    this.#state.reply.update((r) => {
      if (r.ended || r.aborted) return;
      if (event === "drain") r.drainListeners.push(listener);
      else if (event === "close") r.closeListeners.push(listener);
    });
  }

  // Registers a one-shot listener for "drain" or "close".
  once(event: string, listener: () => void): void {
    this.#state.reply.update((r) => {
      if (r.ended || r.aborted) return;
      if (event === "drain") r.onceDrainListeners.push(listener);
      else if (event === "close") r.onceCloseListeners.push(listener);
    });
  }

  // Adds a last chunk, if given, and finishes the response; a second end() does nothing.
  // If neither write() nor flushHeaders() was called, the response is sent whole with Content-Length.
  end(chunk?: string | u8[]): void {
    let bytes: u8[] = [];
    if (typeof chunk === "string") bytes = new TextEncoder().encode(chunk);
    else if (chunk !== null) bytes = chunk;
    const outcome = this.#state.reply.update((r): {
      firstEnd: boolean;
      firstCommit: boolean;
      streamed: boolean;
      waiters: Channel<boolean>[];
    } => {
      if (r.ended) {
        const emptyWaiters: Channel<boolean>[] = [];
        return {
          firstEnd: false,
          firstCommit: false,
          streamed: false,
          waiters: emptyWaiters,
        };
      }
      const firstCommit = !r.headersSent;
      r.headersSent = true;
      r.ended = true;
      r.drainListeners = [];
      r.onceDrainListeners = [];
      if (r.streamed) {
        if (!r.aborted && bytes.length > 0) {
          r.chunks.push(bytes.clone());
          r.bufferedBytes += bytes.length as i64;
        }
        const emptyWaiters: Channel<boolean>[] = [];
        return {
          firstEnd: true,
          firstCommit: firstCommit,
          streamed: true,
          waiters: emptyWaiters,
        };
      }
      for (const b of bytes) r.body.push(b);
      let waiters: Channel<boolean>[] = [];
      for (let i: usize = 0; i < r.drainWaiters.length; i++) {
        waiters.push(r.drainWaiters[i].clone());
      }
      r.drainWaiters = [];
      r.closeListeners = [];
      r.onceCloseListeners = [];
      return {
        firstEnd: true,
        firstCommit: firstCommit,
        streamed: false,
        waiters: waiters,
      };
    });
    if (outcome.firstCommit) this.#state.committed.close();
    if (outcome.firstEnd && outcome.streamed) this.#state.wake.close();
    for (const w of outcome.waiters) {
      w.trySend(false);
      w.close();
    }
  }
}

function __httpSet(r: Mut<__httpReply>, name: string, values: string[]): void {
  const key = name.toLowerCase();
  for (let i: usize = 0; i < r.names.length; i++) {
    if (r.names[i].toLowerCase() === key) {
      r.names[i] = name;
      r.values[i] = values;
      return;
    }
  }
  r.names.push(name);
  r.values.push(values);
}

export class Server {
  #listener: AsyncRequestListener;
  #live: __httpLive;

  constructor(listener: AsyncRequestListener) {
    this.#listener = listener;
    this.#live = shared({
      stopper: new AbortController(),
      port: new Atomic(0),
      host: new Lock<string[]>([]),
    });
  }

  // Serves until close(), the options' signal, or the first SIGINT or SIGTERM, and settles once
  // the server has stopped, as Node's process runs while it listens. The callback runs once it
  // listens, given what address() then gives. Port 0, the default, picks a free one, which
  // address() gives; host defaults to 0.0.0.0.
  async listen(
    port: i64 | ServerListenOptions,
    callback?: (address: AddressInfo) => void,
  ): Promise<void> throws IoError {
    let options: ServerListenOptions = {};
    if (typeof port === "number") options.port = port;
    else options = port;
    const host = options.host ?? "0.0.0.0";
    const live = this.#live.clone();
    live.host.update((h) => {
      h.pop();
      h.push(host.clone());
    });
    const told = live.clone();
    const ready = callback;
    const listener = this.#listener.clone();
    const stop = AbortSignal.any([
      options.signal ?? shutdown(),
      live.stopper.signal,
    ]);
    const server = await serve(
      {
        port: options.port ?? 0,
        hostname: host.clone(),
        signal: stop,
        onListen: (info: ServeInfo) => {
          told.port.store(info.port);
          if (ready !== null)
            ready({
              address: host.clone(),
              family: __httpFamily(host),
              port: info.port,
            });
        },
      },
      async (req: Request) => {
        const res = await __httpAnswer(listener.clone(), req);
        return res;
      },
    );
    await server.finished;
  }

  // Stops accepting; requests in flight are answered, and listen settles once they are.
  close(): void {
    this.#live.stopper.abort();
  }

  // Where the server listens, once it does: port is 0 before then.
  address(): AddressInfo {
    const host = this.#live.host.update((h): string =>
      h.length === 0 ? "0.0.0.0" : h[0].clone(),
    );
    return {
      address: host.clone(),
      family: __httpFamily(host),
      port: this.#live.port.load(),
    };
  }
}

function __httpFamily(host: Ref<string>): string {
  return host.includes(":") ? "IPv6" : "IPv4";
}

export function createServer(listener: RequestListener): Server {
  return new Server(async (req: IncomingMessage, res: ServerResponse) => {
    listener(req, res);
  });
}

export function createServerAsync(listener: AsyncRequestListener): Server {
  return new Server(listener);
}

function __httpExtractHeaders(
  source: Ref<Headers>,
): { headers: Record<string, string>; rawHeaders: string[] } {
  let headers: Record<string, string> = {};
  let rawHeaders: string[] = [];
  source.forEach((value, name) => {
    rawHeaders.push(name.clone());
    rawHeaders.push(value.clone());
  });
  for (const name of source.names)
    headers[name.clone()] = source.get(name) ?? "";
  return { headers: headers, rawHeaders: rawHeaders };
}

async function __httpAnswer(
  listener: AsyncRequestListener,
  req: Request,
): Promise<Response> {
  const scheme = req.url.indexOf("://");
  const slash = scheme < 0 ? -1 : req.url.indexOf("/", scheme + 3);
  const extracted = __httpExtractHeaders(req.headers);
  const message = new IncomingMessage(
    req.method.clone(),
    slash < 0 ? "/" : req.url.slice(slash),
    extracted.headers,
    extracted.rawHeaders,
    "1.1",
    0,
    "",
    req.body,
  );
  const state = __httpCreateState();
  const committed = state.committed.clone();
  const response = new ServerResponse(state.clone());
  spawn(async () => {
    await listener(message, response);
  });
  await committed.receive();
  return __httpBuildResponse(state);
}

type __httpClientOutcome = {
  response: IncomingMessage | null;
  aborted: boolean;
  message: string;
};

type __httpClientDraft = {
  url: string;
  method: string;
  names: string[];
  values: string[][];
  body: u8[];
  timeout: i64;
  signal: AbortSignal | null;
  ended: boolean;
  destroyed: boolean;
  settled: __httpClientOutcome | null;
  onResponse: ResponseCallback[];
  onError: ((err: Error) => void)[];
};

type __httpClientState = shared<{
  draft: Lock<__httpClientDraft>;
  stopper: AbortController;
  outcome: Channel<boolean>;
}>;

// An outgoing HTTP client request backed by fetch. Buffers writes until end() dispatches the
// request; callers can either pass a response callback to request()/get() or await response().
export class ClientRequest {
  #state: __httpClientState;

  constructor(state: __httpClientState) {
    this.#state = state;
  }

  // Sets or replaces a request header before end(), validating name and value.
  setHeader(
    name: string,
    value: string | i64 | string[],
  ): void throws TypeError {
    validateHeaderName(name.clone());
    validateHeaderValue(name.clone(), value.clone());
    let values: string[] = [];
    if (typeof value === "string") values.push(value);
    else if (Array.isArray(value)) values = value;
    else values.push(String(value));
    this.#state.draft.update((d) => {
      if (d.ended) return;
      const key = name.toLowerCase();
      for (let i: usize = 0; i < d.names.length; i++) {
        if (d.names[i].toLowerCase() === key) {
          d.names[i] = name.clone();
          d.values[i] = values.clone();
          return;
        }
      }
      d.names.push(name.clone());
      d.values.push(values.clone());
    });
  }

  // Returns the current value of a request header, or null if not set.
  getHeader(name: string): string | null {
    const key = name.toLowerCase();
    return this.#state.draft.update((d): string | null => {
      for (let i: usize = 0; i < d.names.length; i++) {
        if (d.names[i].toLowerCase() === key) {
          return d.values[i].join(", ");
        }
      }
      return null;
    });
  }

  // Removes a request header before end().
  removeHeader(name: string): void {
    const key = name.toLowerCase();
    this.#state.draft.update((d) => {
      if (d.ended) return;
      for (let i: usize = 0; i < d.names.length; i++) {
        if (d.names[i].toLowerCase() === key) {
          d.names.splice(i as i64, 1);
          d.values.splice(i as i64, 1);
          return;
        }
      }
    });
  }

  // Appends a chunk to the outgoing request body; returns false after end() or destroy().
  write(chunk: string | u8[]): boolean {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    return this.#state.draft.update((d): boolean => {
      if (d.ended || d.destroyed) return false;
      for (const b of bytes) d.body.push(b);
      return true;
    });
  }

  // Finishes the request body (with an optional final chunk), dispatches the fetch, invokes
  // any registered response callback, and resolves to the IncomingMessage.
  async end(
    chunk?: string | u8[],
  ): Promise<IncomingMessage> throws IoError | AbortError {
    let bytes: u8[] = [];
    if (typeof chunk === "string") bytes = new TextEncoder().encode(chunk);
    else if (chunk !== null) bytes = chunk;
    const first = this.#state.draft.update((d): boolean => {
      if (d.ended) return false;
      for (const b of bytes) d.body.push(b);
      d.ended = true;
      return true;
    });
    if (first) return await __httpSend(this.#state.clone());
    return await this.response();
  }

  // Aborts the outgoing request.
  abort(): void {
    this.destroy();
  }

  // Destroys the request and aborts any in-flight fetch. If end() has not yet dispatched,
  // settles immediately with AbortError so awaiting response() or end() never hangs.
  destroy(): void {
    const preEnd = this.#state.draft.update((d): {
      settledNow: boolean;
      errCallbacks: ((err: Error) => void)[];
    } => {
      d.destroyed = true;
      if (!d.ended && d.settled === null) {
        d.ended = true;
        d.settled = {
          response: null,
          aborted: true,
          message: "request aborted",
        };
        let out: ((err: Error) => void)[] = [];
        for (let i: usize = 0; i < d.onError.length; i++)
          out.push(d.onError[i].clone());
        d.onError = [];
        d.onResponse = [];
        return { settledNow: true, errCallbacks: out };
      }
      return { settledNow: false, errCallbacks: [] };
    });
    this.#state.stopper.abort();
    if (preEnd.settledNow) {
      for (const cb of preEnd.errCallbacks) cb(new Error("request aborted"));
      this.#state.outcome.close();
    }
  }

  // Registers a callback invoked when the response headers arrive.
  onResponse(callback: ResponseCallback): void {
    this.#state.draft.update((d) => {
      d.onResponse.push(callback);
    });
  }

  // Registers a callback invoked if the request fails.
  onError(callback: (err: Error) => void): void {
    this.#state.draft.update((d) => {
      d.onError.push(callback);
    });
  }

  // Awaits the IncomingMessage once end() has been called and the server responds.
  async response(): Promise<IncomingMessage> throws IoError | AbortError {
    const _done = await this.#state.outcome.receive();
    const got = this.#state.draft.update((d): __httpClientOutcome | null =>
      d.settled !== null ? d.settled!.clone() : null,
    );
    if (got === null) throw new AbortError();
    if (got.response !== null) return got.response!;
    if (got.aborted) throw new AbortError();
    throw new IoError(got.message);
  }
}

function __httpIncomingFromResponse(res: Response): IncomingMessage {
  const extracted = __httpExtractHeaders(res.headers);
  const statusText =
    res.statusText.length > 0
      ? res.statusText.clone()
      : (STATUS_CODES[String(res.status)] ?? "");
  return new IncomingMessage(
    "",
    res.url.clone(),
    extracted.headers,
    extracted.rawHeaders,
    "1.1",
    res.status,
    statusText,
    res.body,
  );
}

async function __httpSend(
  state: __httpClientState,
): Promise<IncomingMessage> throws IoError | AbortError {
  const snap = state.draft.update((d) => ({
    url: d.url.clone(),
    method: d.method.clone(),
    names: d.names.clone(),
    values: d.values.clone(),
    body: d.body.clone(),
    timeout: d.timeout,
    signal: d.signal !== null ? d.signal.clone() : null,
  }));
  let headers = new Headers();
  for (let i: usize = 0; i < snap.names.length; i++) {
    for (const v of snap.values[i]) {
      headers.append(snap.names[i].clone(), v.clone());
    }
  }
  let signals: AbortSignal[] = [state.stopper.signal];
  if (snap.signal !== null) signals.push(snap.signal);
  if (snap.timeout > 0) signals.push(AbortSignal.timeout(snap.timeout));
  const combined = AbortSignal.any(signals);
  let init: RequestInit = {
    method: snap.method,
    headers: headers,
    signal: combined,
    redirect: "manual",
  };
  if (snap.body.length > 0) {
    init.body = snap.body;
  }
  try {
    const res = await fetch(snap.url, init);
    const msg = __httpIncomingFromResponse(res);
    const callbacks = state.draft.update((d): ResponseCallback[] => {
      if (d.settled === null) {
        d.settled = {
          response: msg.clone(),
          aborted: false,
          message: "",
        };
      }
      let out: ResponseCallback[] = [];
      for (let i: usize = 0; i < d.onResponse.length; i++)
        out.push(d.onResponse[i].clone());
      d.onResponse = [];
      d.onError = [];
      return out;
    });
    for (const cb of callbacks) cb(msg.clone());
    state.outcome.close();
    return msg;
  } catch (e) {
    const aborted = e instanceof AbortError;
    const message = e.message.clone();
    const errCallbacks = state.draft.update((d): ((err: Error) => void)[] => {
      if (d.settled === null) {
        d.settled = {
          response: null,
          aborted: aborted,
          message: message.clone(),
        };
      }
      let out: ((err: Error) => void)[] = [];
      for (let i: usize = 0; i < d.onError.length; i++)
        out.push(d.onError[i].clone());
      d.onError = [];
      d.onResponse = [];
      return out;
    });
    for (const cb of errCallbacks) cb(new Error(message.clone()));
    state.outcome.close();
    if (aborted) throw new AbortError();
    throw new IoError(message);
  }
}

function __httpBuildUrl(options: Ref<RequestOptions>): string {
  let protocol = options.protocol ?? "http:";
  if (!protocol.endsWith(":")) protocol = protocol + ":";
  let authority = "";
  if (options.hostname !== null && options.hostname!.length > 0) {
    const host = options.hostname!;
    authority =
      host.includes(":") && !host.startsWith("[") ? "[" + host + "]" : host;
    if (options.port !== null) {
      const p = options.port!;
      authority =
        authority + ":" + (typeof p === "string" ? p : String(p));
    }
  } else if (options.host !== null && options.host!.length > 0) {
    authority = options.host!;
    if (options.port !== null && !authority.includes(":")) {
      const p = options.port!;
      authority =
        authority + ":" + (typeof p === "string" ? p : String(p));
    }
  } else {
    authority = "localhost";
    if (options.port !== null) {
      const p = options.port!;
      authority =
        authority + ":" + (typeof p === "string" ? p : String(p));
    }
  }
  let path = options.path ?? "/";
  if (!path.startsWith("/")) path = "/" + path;
  return protocol + "//" + authority + path;
}

// Creates an outgoing HTTP request over fetch. Call write()/end() to send, and read the
// IncomingMessage either in the callback or via await req.response().
export function request(
  urlOrOptions: string | URL | RequestOptions,
  optionsOrCallback?: RequestOptions | ResponseCallback,
  callback?: ResponseCallback,
): ClientRequest throws TypeError {
  let url = "";
  let opts: RequestOptions = {};
  let cb: ResponseCallback | null = callback;

  if (typeof urlOrOptions === "string") {
    url = urlOrOptions;
    if (optionsOrCallback !== null) {
      if (typeof optionsOrCallback === "function") cb = optionsOrCallback;
      else opts = optionsOrCallback;
    }
  } else if (urlOrOptions instanceof URL) {
    url = urlOrOptions.toString();
    if (optionsOrCallback !== null) {
      if (typeof optionsOrCallback === "function") cb = optionsOrCallback;
      else opts = optionsOrCallback;
    }
  } else {
    opts = urlOrOptions;
    url = __httpBuildUrl(opts);
    if (optionsOrCallback !== null) {
      if (typeof optionsOrCallback === "function") cb = optionsOrCallback;
      else opts = optionsOrCallback;
    }
  }

  const method = (opts.method ?? "GET").toUpperCase();
  let names: string[] = [];
  let values: string[][] = [];
  if (opts.headers !== null) {
    for (const [k, v] of Object.entries(opts.headers!)) {
      validateHeaderName(k.clone());
      validateHeaderValue(k.clone(), v.clone());
      const lower = k.toLowerCase();
      let replaced = false;
      for (let i: usize = 0; i < names.length; i++) {
        if (names[i].toLowerCase() === lower) {
          names[i] = k.clone();
          values[i] = [v.clone()];
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        names.push(k.clone());
        values.push([v.clone()]);
      }
    }
  }

  let body: u8[] = [];
  if (opts.body !== null) {
    const b = opts.body!;
    body = typeof b === "string" ? new TextEncoder().encode(b) : b;
  }

  let callbacks: ResponseCallback[] = [];
  if (cb !== null) callbacks.push(cb);

  const state: __httpClientState = shared({
    draft: new Lock<__httpClientDraft>({
      url: url,
      method: method,
      names: names,
      values: values,
      body: body,
      timeout: opts.timeout ?? 0,
      signal: opts.signal,
      ended: false,
      destroyed: false,
      settled: null,
      onResponse: callbacks,
      onError: [],
    }),
    stopper: new AbortController(),
    outcome: new Channel<boolean>(1),
  });
  return new ClientRequest(state);
}

// Like request(), but defaults to GET and sends immediately, resolving to the IncomingMessage.
export async function get(
  urlOrOptions: string | URL | RequestOptions,
  optionsOrCallback?: RequestOptions | ResponseCallback,
  callback?: ResponseCallback,
): Promise<IncomingMessage> throws TypeError | IoError | AbortError {
  const req = request(urlOrOptions, optionsOrCallback, callback);
  return await req.end();
}
