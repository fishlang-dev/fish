import { randomUUID } from "std:crypto";
import { NatsConnection, Subscription as NatsSubscription } from "std:nats";
import { Pool as PostgresPool } from "std:postgres";
import { shutdown } from "std:process";
import { RedisClient } from "std:redis";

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
    const cleanup = this.#state.reply.update(
      (
        r,
      ): {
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
      },
    );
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
    const step = state.reply.update(
      (
        r,
      ): {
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
      },
    );
    if (step.hasChunk) {
      const sentLen = step.chunk.length as i64;
      yield step.chunk;
      const drained = state.reply.update(
        (
          r,
        ): {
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
        },
      );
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
  const snap = state.reply.update(
    (
      r,
    ): {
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
    },
  );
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
  setHeader(name: string, value: string | i64 | string[]): void throws IoError {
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
    const outcome = this.#state.reply.update(
      (
        r,
      ): {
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
      },
    );
    if (outcome.firstCommit) this.#state.committed.close();
    if (outcome.wake) this.#state.wake.trySend(true);
    return outcome.ok;
  }

  // Waits until buffered bytes drop below highWaterMark so the caller can resume writing.
  // Returns true if drained while still open, or false if the response ended or the client
  // disconnected.
  async drain(): Promise<boolean> {
    const wait = this.#state.reply.update(
      (
        r,
      ): {
        waiter: Channel<boolean> | null;
        open: boolean;
      } => {
        if (r.ended || r.aborted) return { waiter: null, open: false };
        if (r.bufferedBytes < r.highWaterMark)
          return { waiter: null, open: true };
        const ch = new Channel<boolean>(1);
        r.drainWaiters.push(ch.clone());
        return { waiter: ch, open: true };
      },
    );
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
    const outcome = this.#state.reply.update(
      (
        r,
      ): {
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
      },
    );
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

function __httpExtractHeaders(source: Ref<Headers>): {
  headers: Record<string, string>;
  rawHeaders: string[];
} {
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
    const preEnd = this.#state.draft.update(
      (
        d,
      ): {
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
      },
    );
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
      authority = authority + ":" + (typeof p === "string" ? p : String(p));
    }
  } else if (options.host !== null && options.host!.length > 0) {
    authority = options.host!;
    if (options.port !== null && !authority.includes(":")) {
      const p = options.port!;
      authority = authority + ":" + (typeof p === "string" ? p : String(p));
    }
  } else {
    authority = "localhost";
    if (options.port !== null) {
      const p = options.port!;
      authority = authority + ":" + (typeof p === "string" ? p : String(p));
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

// ============================================================================
// Cross-server WebSocket room fanout and pub/sub adapters
// ============================================================================

// A message transported across server copies by a RoomAdapter.
// payload holds the serialized room envelope carrying the originating nodeId,
// room name, frame kind (text or binary), and message body.
export type RoomMessage = {
  room: string;
  payload: string;
};

// Transport adapter for cross-server WebSocket room fanout.
// Any class implementing these methods can be passed as Dyn<RoomAdapter>.
// publish() returns null on success or an Error when the link between copies is down;
// messages sent while the link is down are dropped rather than buffered and counted
// on both the adapter (droppedCount) and the server/hub (droppedRoomMessages).
// subscribe() delivers incoming transport messages onto inbox until close() is called.
export interface RoomAdapter {
  publish(room: string, payload: string): Promise<null | Error>;
  subscribe(inbox: Channel<RoomMessage>): Promise<null | Error>;
  close(): Promise<void>;
}

export type WsRoomAdapter = RoomAdapter;

// Wire envelope sent through a RoomAdapter so each server copy can ignore its own
// published messages and reconstruct text or binary WebSocket frames on remote copies.
export type RoomEnvelope = {
  v: i64;
  nodeId: string;
  room: string;
  binary: boolean;
  data: string;
};

// Counters and state snapshot for a RoomHub or RoomServer.
export type RoomStats = {
  nodeId: string;
  rooms: i64;
  connections: i64;
  publishedLocal: i64;
  publishedRemote: i64;
  receivedRemote: i64;
  ignoredSelf: i64;
  droppedRemote: i64;
};

// Options for constructing a RoomHub.
// Without an adapter, rooms stay in one process with zero serialization or network overhead.
export type RoomHubOptions = {
  adapter?: Dyn<RoomAdapter>;
  nodeId?: string;
};

// Options for serveRooms(), extending ServeOptions with an optional cross-server RoomAdapter
// and explicit nodeId.
export type ServeRoomsOptions = ServeOptions & {
  adapter?: Dyn<RoomAdapter>;
  nodeId?: string;
};

// Encodes a text or binary WebSocket room message into a JSON envelope stamped with nodeId.
export function encodeRoomEnvelope(
  nodeId: string,
  room: string,
  data: string | u8[],
): string {
  const env: RoomEnvelope =
    typeof data === "string"
      ? { v: 1, nodeId: nodeId, room: room, binary: false, data: data }
      : {
          v: 1,
          nodeId: nodeId,
          room: room,
          binary: true,
          data: data.toBase64(),
        };
  return JSON.stringify(env);
}

// Decodes a serialized room envelope, returning null if malformed or unsupported.
export function decodeRoomEnvelope(raw: Ref<string>): RoomEnvelope | null {
  try {
    const env = JSON.parse<RoomEnvelope>(raw);
    if (env.v !== 1 || env.nodeId.length === 0 || env.room.length === 0)
      return null;
    return env;
  } catch (_e) {
    return null;
  }
}

async function __roomWaitAbort(signal: AbortSignal): Promise<void> {
  while (!signal.aborted) {
    try {
      await sleep(86400000, signal.clone());
    } catch (_e) {}
  }
}

// Zero-overhead in-process RoomAdapter default. Keeps rooms strictly inside one process:
// publish(), subscribe(), and close() are no-ops and never allocate network resources.
export class InProcessRoomAdapter {
  get droppedCount(): i64 {
    return 0;
  }

  async publish(
    this: Ref<this>,
    _room: string,
    _payload: string,
  ): Promise<null | Error> {
    return null;
  }

  async subscribe(
    this: Ref<this>,
    _inbox: Channel<RoomMessage>,
  ): Promise<null | Error> {
    return null;
  }

  async close(this: Ref<this>): Promise<void> {}
}

export function inProcessRoomAdapter(): InProcessRoomAdapter {
  return new InProcessRoomAdapter();
}

type __memSub = {
  id: i64;
  inbox: Channel<RoomMessage>;
};

type __memBusState = {
  subs: __memSub[];
  nextId: i64;
  linkDown: boolean;
  published: i64;
  delivered: i64;
};

// In-memory pub/sub broker for multi-server room tests without external daemons.
// Mirrors Redis, NATS, and Postgres pub/sub semantics: every published message is fanned out
// to all active subscribers including the publisher itself, so self-origin deduplication is
// exercised end to end. setLinkDown(true) simulates a network partition between copies.
export class MemoryRoomBus {
  #state: shared<{ bus: Lock<__memBusState> }>;

  constructor() {
    this.#state = shared({
      bus: new Lock<__memBusState>({
        subs: [],
        nextId: 1,
        linkDown: false,
        published: 0,
        delivered: 0,
      }),
    });
  }

  // Creates a new MemoryRoomAdapter attached to this bus (one per server copy).
  adapter(this: Ref<this>): MemoryRoomAdapter {
    return new MemoryRoomAdapter(this.#state.clone());
  }

  // Toggles a simulated link outage across the bus. While down, adapter publishes fail
  // immediately, drop the remote message, and increment the dropped-message counters.
  setLinkDown(this: Ref<this>, down: boolean): void {
    this.#state.bus.update((b) => {
      b.linkDown = down;
    });
  }

  get linkDown(): boolean {
    return this.#state.bus.update((b): boolean => b.linkDown);
  }

  get publishedCount(): i64 {
    return this.#state.bus.update((b): i64 => b.published);
  }

  get deliveredCount(): i64 {
    return this.#state.bus.update((b): i64 => b.delivered);
  }

  get subscriberCount(): i64 {
    return this.#state.bus.update((b): i64 => b.subs.length as i64);
  }
}

type __memAdapterInner = {
  closed: boolean;
  linkDown: boolean;
  subId: i64;
  inbox: Channel<RoomMessage> | null;
};

// Per-server adapter backed by a MemoryRoomBus.
export class MemoryRoomAdapter {
  #bus: shared<{ bus: Lock<__memBusState> }>;
  #inner: shared<{
    state: Lock<__memAdapterInner>;
    dropped: Atomic<i64>;
  }>;

  constructor(bus: shared<{ bus: Lock<__memBusState> }>) {
    this.#bus = bus;
    this.#inner = shared({
      state: new Lock<__memAdapterInner>({
        closed: false,
        linkDown: false,
        subId: 0,
        inbox: null,
      }),
      dropped: new Atomic(0),
    });
  }

  // Simulates a link failure for this server copy alone.
  setLinkDown(this: Ref<this>, down: boolean): void {
    this.#inner.state.update((s) => {
      s.linkDown = down;
    });
  }

  // Number of remote room publishes dropped because the link was down or closed.
  get droppedCount(): i64 {
    return this.#inner.dropped.load();
  }

  async publish(
    this: Ref<this>,
    room: string,
    payload: string,
  ): Promise<null | Error> {
    const localDown = this.#inner.state.update(
      (s): boolean => s.closed || s.linkDown,
    );
    if (localDown) {
      this.#inner.dropped.add(1);
      return new Error("room adapter link is down");
    }
    const result = this.#bus.bus.update(
      (
        b,
      ): {
        ok: boolean;
        targets: Channel<RoomMessage>[];
      } => {
        if (b.linkDown) {
          const empty: Channel<RoomMessage>[] = [];
          return { ok: false, targets: empty };
        }
        b.published += 1;
        let targets: Channel<RoomMessage>[] = [];
        for (let i: usize = 0; i < b.subs.length; i++) {
          targets.push(b.subs[i].inbox.clone());
        }
        b.delivered += targets.length as i64;
        return { ok: true, targets: targets };
      },
    );
    if (!result.ok) {
      this.#inner.dropped.add(1);
      return new Error("room adapter link is down");
    }
    for (const ch of result.targets) {
      ch.trySend({ room: room.clone(), payload: payload.clone() });
    }
    return null;
  }

  async subscribe(
    this: Ref<this>,
    inbox: Channel<RoomMessage>,
  ): Promise<null | Error> {
    const id = this.#bus.bus.update((b): i64 => {
      const assigned = b.nextId;
      b.nextId += 1;
      b.subs.push({ id: assigned, inbox: inbox.clone() });
      return assigned;
    });
    const accepted = this.#inner.state.update((s): boolean => {
      if (s.closed) return false;
      s.subId = id;
      s.inbox = inbox.clone();
      return true;
    });
    if (!accepted) {
      this.#bus.bus.update((b) => {
        for (let i: usize = 0; i < b.subs.length; i++) {
          if (b.subs[i].id === id) {
            b.subs.splice(i as i64, 1);
            break;
          }
        }
      });
      return new Error("MemoryRoomAdapter is closed");
    }
    return null;
  }

  async close(this: Ref<this>): Promise<void> {
    const snap = this.#inner.state.update(
      (
        s,
      ): {
        subId: i64;
        inbox: Channel<RoomMessage> | null;
      } => {
        s.closed = true;
        const subId = s.subId;
        const inbox = s.inbox !== null ? s.inbox!.clone() : null;
        s.subId = 0;
        s.inbox = null;
        return { subId: subId, inbox: inbox };
      },
    );
    if (snap.subId !== 0) {
      this.#bus.bus.update((b) => {
        for (let i: usize = 0; i < b.subs.length; i++) {
          if (b.subs[i].id === snap.subId) {
            b.subs.splice(i as i64, 1);
            break;
          }
        }
      });
    }
    if (snap.inbox !== null) snap.inbox!.close();
  }
}

// Options for RedisRoomAdapter.
// channel names the Redis pub/sub channel shared by every copy of the service.
export type RedisRoomAdapterOptions = {
  channel?: string;
};

type __redisRoomState = {
  closed: boolean;
  stopper: AbortController;
  done: Channel<boolean> | null;
};

// Cross-server room adapter over std:redis PUBLISH and SUBSCRIBE.
// Messages sent while the Redis link is down fail without buffering and increment droppedCount.
export class RedisRoomAdapter {
  #client: RedisClient;
  #channel: string;
  #shared: shared<{
    state: Lock<__redisRoomState>;
    dropped: Atomic<i64>;
  }>;

  constructor(client: RedisClient, options: RedisRoomAdapterOptions = {}) {
    this.#client = client;
    this.#channel = options.channel ?? "fish:ws:rooms";
    this.#shared = shared({
      state: new Lock<__redisRoomState>({
        closed: false,
        stopper: new AbortController(),
        done: null,
      }),
      dropped: new Atomic(0),
    });
  }

  get channel(): string {
    return this.#channel.clone();
  }

  get droppedCount(): i64 {
    return this.#shared.dropped.load();
  }

  async publish(
    this: Ref<this>,
    _room: string,
    payload: string,
  ): Promise<null | Error> {
    const sharedState = this.#shared.clone();
    const isClosed = sharedState.state.update((s): boolean => s.closed);
    if (isClosed) {
      sharedState.dropped.add(1);
      return new Error("RedisRoomAdapter is closed");
    }
    const client = this.#client.clone();
    const channel = this.#channel.clone();
    try {
      await client.publish(channel, payload);
      return null;
    } catch (e) {
      sharedState.dropped.add(1);
      return new Error(e.message);
    }
  }

  async subscribe(
    this: Ref<this>,
    inbox: Channel<RoomMessage>,
  ): Promise<null | Error> {
    const done = new Channel<boolean>(1);
    const stop = this.#shared.state.update((s): AbortSignal | null => {
      if (s.closed) return null;
      s.done = done.clone();
      return s.stopper.signal;
    });
    if (stop === null) {
      done.close();
      return new Error("RedisRoomAdapter is closed");
    }
    const client = this.#client.clone();
    const channel = this.#channel.clone();
    const stopSig = stop!;
    spawn(async () => {
      const localDone = new AbortController();
      const raceStop = AbortSignal.any([stopSig.clone(), localDone.signal]);
      await Promise.race([
        __redisRoomReadLoop(client, channel, inbox, stopSig.clone()),
        __roomWaitAbort(raceStop),
      ]);
      localDone.abort();
      done.close();
    });
    return null;
  }

  async close(this: Ref<this>): Promise<void> {
    const snap = this.#shared.state.update(
      (
        s,
      ): {
        stopper: AbortController;
        done: Channel<boolean> | null;
      } => {
        s.closed = true;
        const done = s.done !== null ? s.done!.clone() : null;
        s.done = null;
        return { stopper: s.stopper.clone(), done: done };
      },
    );
    snap.stopper.abort();
    if (snap.done !== null) {
      await snap.done!.receive();
    }
  }
}

async function __redisRoomReadLoop(
  client: RedisClient,
  channel: string,
  inbox: Channel<RoomMessage>,
  stop: AbortSignal,
): Promise<void> {
  try {
    for await (const msg of client.subscribe(channel)) {
      if (stop.aborted) break;
      inbox.trySend({ room: "", payload: msg.message });
    }
  } catch (_e) {}
}

export function redisRoomAdapter(
  client: RedisClient,
  options: RedisRoomAdapterOptions = {},
): RedisRoomAdapter {
  return new RedisRoomAdapter(client, options);
}

// Options for NatsRoomAdapter.
// subject names the NATS subject shared by every copy of the service.
export type NatsRoomAdapterOptions = {
  subject?: string;
};

type __natsRoomState = {
  closed: boolean;
  sub: NatsSubscription | null;
  done: Channel<boolean> | null;
};

// Cross-server room adapter over std:nats publish and subscribe.
// Messages sent while the NATS link is down fail without buffering and increment droppedCount.
export class NatsRoomAdapter {
  #conn: NatsConnection;
  #subject: string;
  #shared: shared<{
    state: Lock<__natsRoomState>;
    dropped: Atomic<i64>;
  }>;

  constructor(conn: NatsConnection, options: NatsRoomAdapterOptions = {}) {
    this.#conn = conn;
    this.#subject = options.subject ?? "fish.ws.rooms";
    this.#shared = shared({
      state: new Lock<__natsRoomState>({
        closed: false,
        sub: null,
        done: null,
      }),
      dropped: new Atomic(0),
    });
  }

  get subject(): string {
    return this.#subject.clone();
  }

  get droppedCount(): i64 {
    return this.#shared.dropped.load();
  }

  async publish(
    this: Ref<this>,
    _room: string,
    payload: string,
  ): Promise<null | Error> {
    const sharedState = this.#shared.clone();
    const isClosed = sharedState.state.update((s): boolean => s.closed);
    if (isClosed) {
      sharedState.dropped.add(1);
      return new Error("NatsRoomAdapter is closed");
    }
    const conn = this.#conn.clone();
    const subject = this.#subject.clone();
    try {
      await conn.publish(subject, payload);
      return null;
    } catch (e) {
      sharedState.dropped.add(1);
      return new Error(e.message);
    }
  }

  async subscribe(
    this: Ref<this>,
    inbox: Channel<RoomMessage>,
  ): Promise<null | Error> {
    const sharedState = this.#shared.clone();
    const isClosed = sharedState.state.update((s): boolean => s.closed);
    if (isClosed) return new Error("NatsRoomAdapter is closed");
    const conn = this.#conn.clone();
    const subject = this.#subject.clone();
    try {
      const sub = await conn.subscribe(subject);
      const done = new Channel<boolean>(1);
      const kept = sharedState.state.update((s): boolean => {
        if (s.closed) return false;
        s.sub = sub.clone();
        s.done = done.clone();
        return true;
      });
      if (!kept) {
        try {
          await sub.unsubscribe();
        } catch (_e) {}
        done.close();
        return new Error("NatsRoomAdapter is closed");
      }
      spawn(async () => {
        for await (const msg of sub.messages()) {
          inbox.trySend({ room: "", payload: msg.string() });
        }
        done.close();
      });
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async close(this: Ref<this>): Promise<void> {
    const snap = this.#shared.state.update(
      (
        s,
      ): {
        sub: NatsSubscription | null;
        done: Channel<boolean> | null;
      } => {
        s.closed = true;
        const sub = s.sub !== null ? s.sub!.clone() : null;
        const done = s.done !== null ? s.done!.clone() : null;
        s.sub = null;
        s.done = null;
        return { sub: sub, done: done };
      },
    );
    if (snap.sub !== null) {
      try {
        await snap.sub!.unsubscribe();
      } catch (_e) {}
    }
    if (snap.done !== null) {
      await snap.done!.receive();
    }
  }
}

export function natsRoomAdapter(
  conn: NatsConnection,
  options: NatsRoomAdapterOptions = {},
): NatsRoomAdapter {
  return new NatsRoomAdapter(conn, options);
}

// Options for PostgresRoomAdapter.
// channel names the Postgres LISTEN/NOTIFY channel shared by every copy of the service.
export type PostgresRoomAdapterOptions = {
  channel?: string;
};

type __pgRoomState = {
  closed: boolean;
  stopper: AbortController;
  done: Channel<boolean> | null;
};

// Cross-server room adapter over std:postgres LISTEN and NOTIFY.
// Postgres NOTIFY payloads are limited to 8000 bytes; oversized messages or link failures
// are dropped without buffering and increment droppedCount.
export class PostgresRoomAdapter {
  #pool: PostgresPool;
  #channel: string;
  #shared: shared<{
    state: Lock<__pgRoomState>;
    dropped: Atomic<i64>;
  }>;

  constructor(pool: PostgresPool, options: PostgresRoomAdapterOptions = {}) {
    this.#pool = pool;
    this.#channel = options.channel ?? "fish_ws_rooms";
    this.#shared = shared({
      state: new Lock<__pgRoomState>({
        closed: false,
        stopper: new AbortController(),
        done: null,
      }),
      dropped: new Atomic(0),
    });
  }

  get channel(): string {
    return this.#channel.clone();
  }

  get droppedCount(): i64 {
    return this.#shared.dropped.load();
  }

  async publish(
    this: Ref<this>,
    _room: string,
    payload: string,
  ): Promise<null | Error> {
    const sharedState = this.#shared.clone();
    const isClosed = sharedState.state.update((s): boolean => s.closed);
    if (isClosed) {
      sharedState.dropped.add(1);
      return new Error("PostgresRoomAdapter is closed");
    }
    const pool = this.#pool.clone();
    const channel = this.#channel.clone();
    try {
      await pool.notify(channel, payload);
      return null;
    } catch (e) {
      sharedState.dropped.add(1);
      return new Error(e.message);
    }
  }

  async subscribe(
    this: Ref<this>,
    inbox: Channel<RoomMessage>,
  ): Promise<null | Error> {
    const done = new Channel<boolean>(1);
    const stop = this.#shared.state.update((s): AbortSignal | null => {
      if (s.closed) return null;
      s.done = done.clone();
      return s.stopper.signal;
    });
    if (stop === null) {
      done.close();
      return new Error("PostgresRoomAdapter is closed");
    }
    const pool = this.#pool.clone();
    const channel = this.#channel.clone();
    const stopSig = stop!;
    spawn(async () => {
      const localDone = new AbortController();
      const raceStop = AbortSignal.any([stopSig.clone(), localDone.signal]);
      await Promise.race([
        __pgRoomListenLoop(pool, channel, inbox, stopSig.clone()),
        __roomWaitAbort(raceStop),
      ]);
      localDone.abort();
      done.close();
    });
    return null;
  }

  async close(this: Ref<this>): Promise<void> {
    const snap = this.#shared.state.update(
      (
        s,
      ): {
        stopper: AbortController;
        done: Channel<boolean> | null;
      } => {
        s.closed = true;
        const done = s.done !== null ? s.done!.clone() : null;
        s.done = null;
        return { stopper: s.stopper.clone(), done: done };
      },
    );
    snap.stopper.abort();
    if (snap.done !== null) {
      await snap.done!.receive();
    }
  }
}

async function __pgRoomListenLoop(
  pool: PostgresPool,
  channel: string,
  inbox: Channel<RoomMessage>,
  stop: AbortSignal,
): Promise<void> {
  try {
    for await (const note of pool.listen(channel)) {
      if (stop.aborted) break;
      inbox.trySend({ room: "", payload: note.payload });
    }
  } catch (_e) {}
}

export function postgresRoomAdapter(
  pool: PostgresPool,
  options: PostgresRoomAdapterOptions = {},
): PostgresRoomAdapter {
  return new PostgresRoomAdapter(pool, options);
}

type __roomTable = {
  rooms: Map<string, Map<i64, WebSocketSender>>;
  byConn: Map<i64, Set<string>>;
};

type __roomOutbound = {
  room: string;
  envelope: string;
};

type __roomAdapterSlot = {
  adapter: Dyn<RoomAdapter>[];
  started: boolean;
  closed: boolean;
  inbox: Channel<RoomMessage> | null;
  outbound: Channel<__roomOutbound> | null;
  inDone: Channel<boolean> | null;
  outDone: Channel<boolean> | null;
  inFlight: i64;
  drainWaiters: Channel<boolean>[];
};

type __roomHubState = shared<{
  nodeId: string;
  nextConnId: Atomic<i64>;
  table: Lock<__roomTable>;
  transport: Lock<__roomAdapterSlot>;
  publishedLocal: Atomic<i64>;
  publishedRemote: Atomic<i64>;
  receivedRemote: Atomic<i64>;
  ignoredSelf: Atomic<i64>;
  droppedRemote: Atomic<i64>;
}>;

// Per-connection handle bound to a RoomHub.
// Implements Symbol.dispose so `using conn = hub.attach(ws)` automatically removes the
// connection from every room it joined when the WebSocket handler returns.
export class RoomConnection {
  id: i64;
  #hub: RoomHub;
  #sender: WebSocketSender;

  constructor(id: i64, hub: RoomHub, sender: WebSocketSender) {
    this.id = id;
    this.#hub = hub;
    this.#sender = sender;
  }

  subscribe(this: Ref<this>, room: string): void {
    this.#hub.subscribeSender(this.id, this.#sender.clone(), room);
  }

  unsubscribe(this: Ref<this>, room: string): void {
    this.#hub.unsubscribeId(this.id, room);
  }

  isSubscribed(this: Ref<this>, room: string): boolean {
    return this.#hub.isSubscribedId(this.id, room);
  }

  send(this: Ref<this>, data: string | u8[]): void {
    this.#sender.send(data);
  }

  // Publishes to every other local connection in room and fans out across the adapter.
  publish(this: Ref<this>, room: string, data: string | u8[]): i64 {
    return this.#hub.publishExcluding(room, data, this.id);
  }

  // Like publish(), awaiting the remote adapter publish before returning.
  async publishAsync(
    this: Ref<this>,
    room: string,
    data: string | u8[],
  ): Promise<i64> {
    return await this.#hub.publishExcludingAsync(room, data, this.id);
  }

  leave(this: Ref<this>): void {
    this.#hub.leaveId(this.id);
  }

  [Symbol.dispose](this: Mut<this>): void {
    this.#hub.leaveId(this.id);
  }
}

// Per-server WebSocket room registry with optional cross-server fanout over a RoomAdapter.
// Without an adapter, rooms stay strictly in-process with zero serialization or background tasks.
// With an adapter, each hub stamps outgoing envelopes with its unique nodeId and ignores
// incoming envelopes carrying its own nodeId, so local connections receive each message once
// and never echoed back through the originating server.
// If publishing to the adapter fails because the link between copies is down, local connections
// still receive the message, the remote delivery is dropped (never buffered), and
// droppedRoomMessages increments.
export class RoomHub {
  #state: __roomHubState;

  constructor(options: RoomHubOptions = {}) {
    let adapters: Dyn<RoomAdapter>[] = [];
    if (options.adapter !== null) adapters.push(options.adapter!);
    const nodeId = options.nodeId ?? randomUUID();
    this.#state = shared({
      nodeId: nodeId,
      nextConnId: new Atomic(1),
      table: new Lock<__roomTable>({
        rooms: new Map<string, Map<i64, WebSocketSender>>(),
        byConn: new Map<i64, Set<string>>(),
      }),
      transport: new Lock<__roomAdapterSlot>({
        adapter: adapters,
        started: false,
        closed: false,
        inbox: null,
        outbound: null,
        inDone: null,
        outDone: null,
        inFlight: 0,
        drainWaiters: [],
      }),
      publishedLocal: new Atomic(0),
      publishedRemote: new Atomic(0),
      receivedRemote: new Atomic(0),
      ignoredSelf: new Atomic(0),
      droppedRemote: new Atomic(0),
    });
  }

  get nodeId(): string {
    return this.#state.nodeId.clone();
  }

  // Count of remote room publishes lost because the adapter link was down or errored.
  get droppedRoomMessages(): i64 {
    return this.#state.droppedRemote.load();
  }

  // Snapshot of current room membership and delivery counters.
  roomStats(this: Ref<this>): RoomStats {
    const counts = this.#state.table.update(
      (
        t,
      ): {
        rooms: i64;
        connections: i64;
      } => ({
        rooms: t.rooms.size as i64,
        connections: t.byConn.size as i64,
      }),
    );
    return {
      nodeId: this.#state.nodeId.clone(),
      rooms: counts.rooms,
      connections: counts.connections,
      publishedLocal: this.#state.publishedLocal.load(),
      publishedRemote: this.#state.publishedRemote.load(),
      receivedRemote: this.#state.receivedRemote.load(),
      ignoredSelf: this.#state.ignoredSelf.load(),
      droppedRemote: this.#state.droppedRemote.load(),
    };
  }

  // Attaches a ServerWebSocket to this hub and returns a disposable RoomConnection handle.
  attach(this: Ref<this>, ws: Ref<ServerWebSocket>): RoomConnection {
    const id = this.#state.nextConnId.add(1);
    return new RoomConnection(id, this.clone(), ws.sender());
  }

  // Subscribes a connection sender to room. Joining twice is a no-op.
  subscribeSender(
    this: Ref<this>,
    id: i64,
    sender: WebSocketSender,
    room: string,
  ): void {
    if (sender.closed) return;
    this.#state.table.update((t) => {
      let members = t.rooms.get(room) ?? new Map<i64, WebSocketSender>();
      if (members.has(id)) return;
      members.set(id, sender.clone());
      t.rooms.set(room.clone(), members);
      let joined = t.byConn.get(id) ?? new Set<string>();
      joined.add(room.clone());
      t.byConn.set(id, joined);
    });
  }

  // Removes a connection from one room.
  unsubscribeId(this: Ref<this>, id: i64, room: string): void {
    this.#state.table.update((t) => {
      const members = t.rooms.get(room);
      if (members !== null) {
        let updated = members!;
        updated.delete(id);
        if (updated.size === 0) t.rooms.delete(room);
        else t.rooms.set(room.clone(), updated);
      }
      const joined = t.byConn.get(id);
      if (joined !== null) {
        let set = joined!;
        set.delete(room);
        if (set.size === 0) t.byConn.delete(id);
        else t.byConn.set(id, set);
      }
    });
  }

  // Whether a connection is currently subscribed to room.
  isSubscribedId(this: Ref<this>, id: i64, room: string): boolean {
    return this.#state.table.update((t): boolean => {
      const members = t.rooms.get(room);
      if (members === null) return false;
      return members!.has(id);
    });
  }

  // Removes a connection from every room it joined.
  leaveId(this: Ref<this>, id: i64): void {
    this.#state.table.update((t) => {
      const joined = t.byConn.get(id);
      if (joined === null) return;
      for (const room of joined!) {
        const members = t.rooms.get(room);
        if (members !== null) {
          let updated = members!;
          updated.delete(id);
          if (updated.size === 0) t.rooms.delete(room);
          else t.rooms.set(room.clone(), updated);
        }
      }
      t.byConn.delete(id);
    });
  }

  // Starts listening on the configured RoomAdapter and starts the outbound publisher worker.
  // Idempotent; no-op when no adapter is configured.
  async start(this: Ref<this>): Promise<void> throws IoError {
    const inbox = new Channel<RoomMessage>(256);
    const outbound = new Channel<__roomOutbound>(256);
    const inDone = new Channel<boolean>(1);
    const outDone = new Channel<boolean>(1);
    const adapter = this.#state.transport.update(
      (slot): Dyn<RoomAdapter> | null => {
        if (slot.closed || slot.started || slot.adapter.length === 0)
          return null;
        slot.started = true;
        slot.inbox = inbox.clone();
        slot.outbound = outbound.clone();
        slot.inDone = inDone.clone();
        slot.outDone = outDone.clone();
        return slot.adapter[0].clone();
      },
    );
    if (adapter === null) {
      inbox.close();
      outbound.close();
      inDone.close();
      outDone.close();
      return;
    }
    const err = await adapter!.subscribe(inbox.clone());
    if (err !== null) {
      this.#state.transport.update((slot) => {
        slot.started = false;
        slot.inbox = null;
        slot.outbound = null;
        slot.inDone = null;
        slot.outDone = null;
      });
      inbox.close();
      outbound.close();
      inDone.close();
      outDone.close();
      throw new IoError("room adapter subscribe failed: " + err.message);
    }
    const inState = this.#state.clone();
    spawn(async () => {
      while (true) {
        const msg = await inbox.receive();
        if (msg === null) break;
        __roomHandleRemote(inState.clone(), msg);
      }
      inDone.close();
    });
    const outState = this.#state.clone();
    const outAdapter = adapter!;
    spawn(async () => {
      while (true) {
        const item = await outbound.receive();
        if (item === null) break;
        await __roomPublishRemote(
          outState.clone(),
          outAdapter.clone(),
          item.room,
          item.envelope,
        );
      }
      outDone.close();
    });
  }

  // Sends data to every local connection in room and fans out to remote copies if an adapter
  // is configured. Returns the number of local connections delivered to.
  publish(this: Ref<this>, room: string, data: string | u8[]): i64 {
    return this.publishExcluding(room, data, 0);
  }

  // Like publish(), awaiting remote adapter delivery so callers can observe remote completion
  // or link-down drops deterministically.
  async publishAsync(
    this: Ref<this>,
    room: string,
    data: string | u8[],
  ): Promise<i64> {
    return await this.publishExcludingAsync(room, data, 0);
  }

  // Sends data to every local connection in room except skipId, and fans out remotely.
  publishExcluding(
    this: Ref<this>,
    room: string,
    data: string | u8[],
    skipId: i64,
  ): i64 {
    const local = __roomDeliverLocal(this.#state, room, data, skipId);
    this.#state.publishedLocal.add(1);
    const outCh = this.#state.transport.update(
      (slot): { hasAdapter: boolean; ch: Channel<__roomOutbound> | null } => {
        if (slot.adapter.length === 0) return { hasAdapter: false, ch: null };
        if (slot.closed || slot.outbound === null)
          return { hasAdapter: true, ch: null };
        slot.inFlight += 1;
        return { hasAdapter: true, ch: slot.outbound!.clone() };
      },
    );
    if (!outCh.hasAdapter) return local;
    if (outCh.ch === null) {
      this.#state.droppedRemote.add(1);
      return local;
    }
    const envelope = encodeRoomEnvelope(
      this.#state.nodeId.clone(),
      room.clone(),
      data,
    );
    const unsent = outCh.ch!.trySend({
      room: room.clone(),
      envelope: envelope,
    });
    if (unsent !== null) {
      this.#state.droppedRemote.add(1);
      __roomFinishFlight(this.#state);
    }
    return local;
  }

  // Like publishExcluding(), awaiting the remote adapter publish before returning.
  async publishExcludingAsync(
    this: Ref<this>,
    room: string,
    data: string | u8[],
    skipId: i64,
  ): Promise<i64> {
    const local = __roomDeliverLocal(this.#state, room, data, skipId);
    this.#state.publishedLocal.add(1);
    const adapter = this.#state.transport.update(
      (slot): Dyn<RoomAdapter> | null => {
        if (slot.closed || slot.adapter.length === 0) return null;
        slot.inFlight += 1;
        return slot.adapter[0].clone();
      },
    );
    if (adapter === null) return local;
    const envelope = encodeRoomEnvelope(
      this.#state.nodeId.clone(),
      room.clone(),
      data,
    );
    await __roomPublishRemote(
      this.#state.clone(),
      adapter!,
      room.clone(),
      envelope,
    );
    return local;
  }

  // Waits for any in-flight background adapter publishes triggered by sync publish() to settle.
  async flush(this: Ref<this>): Promise<void> {
    const waiter = this.#state.transport.update(
      (slot): Channel<boolean> | null => {
        if (slot.inFlight === 0) return null;
        const ch = new Channel<boolean>(1);
        slot.drainWaiters.push(ch.clone());
        return ch;
      },
    );
    if (waiter !== null) {
      await waiter!.receive();
    }
  }

  // Waits for in-flight publishes, closes the adapter (unsubscribing and stopping background
  // tasks cleanly), and clears local room memberships. Idempotent.
  async close(this: Ref<this>): Promise<void> {
    const snap = this.#state.transport.update(
      (
        slot,
      ): {
        adapter: Dyn<RoomAdapter> | null;
        inbox: Channel<RoomMessage> | null;
        outbound: Channel<__roomOutbound> | null;
        inDone: Channel<boolean> | null;
        outDone: Channel<boolean> | null;
      } => {
        if (slot.closed) {
          return {
            adapter: null,
            inbox: null,
            outbound: null,
            inDone: null,
            outDone: null,
          };
        }
        slot.closed = true;
        const adapter =
          slot.adapter.length > 0 ? slot.adapter[0].clone() : null;
        const inbox = slot.inbox !== null ? slot.inbox!.clone() : null;
        const outbound = slot.outbound !== null ? slot.outbound!.clone() : null;
        const inDone = slot.inDone !== null ? slot.inDone!.clone() : null;
        const outDone = slot.outDone !== null ? slot.outDone!.clone() : null;
        slot.inbox = null;
        slot.outbound = null;
        slot.inDone = null;
        slot.outDone = null;
        return {
          adapter: adapter,
          inbox: inbox,
          outbound: outbound,
          inDone: inDone,
          outDone: outDone,
        };
      },
    );
    this.#state.table.update((t) => {
      t.rooms = new Map<string, Map<i64, WebSocketSender>>();
      t.byConn = new Map<i64, Set<string>>();
    });
    if (snap.outbound !== null) snap.outbound!.close();
    if (snap.outDone !== null) await snap.outDone!.receive();
    await this.flush();
    if (snap.adapter !== null) {
      await snap.adapter!.close();
    }
    if (snap.inbox !== null) snap.inbox!.close();
    if (snap.inDone !== null) await snap.inDone!.receive();
  }
}

function __roomDeliverLocal(
  state: Ref<__roomHubState>,
  room: Ref<string>,
  data: Ref<string | u8[]>,
  skipId: i64,
): i64 {
  const targets = state.table.update((t): WebSocketSender[] => {
    const members = t.rooms.get(room);
    if (members === null) return [];
    let out: WebSocketSender[] = [];
    for (const [id, sender] of members!) {
      if (id !== skipId && !sender.closed) out.push(sender.clone());
    }
    return out;
  });
  for (const sender of targets) {
    sender.send(data.clone());
  }
  return targets.length as i64;
}

function __roomFinishFlight(state: Ref<__roomHubState>): void {
  const waiters = state.transport.update((slot): Channel<boolean>[] => {
    if (slot.inFlight > 0) slot.inFlight -= 1;
    if (slot.inFlight > 0) return [];
    let out: Channel<boolean>[] = [];
    for (let i: usize = 0; i < slot.drainWaiters.length; i++) {
      out.push(slot.drainWaiters[i].clone());
    }
    slot.drainWaiters = [];
    return out;
  });
  for (const w of waiters) w.close();
}

async function __roomPublishRemote(
  state: __roomHubState,
  adapter: Dyn<RoomAdapter>,
  room: string,
  envelope: string,
): Promise<void> {
  const err = await adapter.publish(room, envelope);
  if (err !== null) {
    state.droppedRemote.add(1);
  } else {
    state.publishedRemote.add(1);
  }
  __roomFinishFlight(state);
}

function __roomHandleRemote(state: __roomHubState, msg: RoomMessage): void {
  const env = decodeRoomEnvelope(msg.payload);
  if (env === null) return;
  if (env.nodeId === state.nodeId) {
    state.ignoredSelf.add(1);
    return;
  }
  state.receivedRemote.add(1);
  if (env.binary) {
    try {
      const bytes = u8.fromBase64(env.data);
      __roomDeliverLocal(state, env.room, bytes, 0);
    } catch (_e) {}
  } else {
    __roomDeliverLocal(state, env.room, env.data, 0);
  }
}

// Running HTTP/WebSocket server paired with a RoomHub for cross-server room fanout.
export class RoomServer {
  port: i64;
  #server: HttpServer;
  #hub: RoomHub;

  constructor(server: HttpServer, hub: RoomHub) {
    this.port = server.port;
    this.#server = server;
    this.#hub = hub;
  }

  get nodeId(): string {
    return this.#hub.nodeId;
  }

  get hub(): RoomHub {
    return this.#hub.clone();
  }

  get droppedRoomMessages(): i64 {
    return this.#hub.droppedRoomMessages;
  }

  roomStats(this: Ref<this>): RoomStats {
    return this.#hub.roomStats();
  }

  // Publishes to every local WebSocket connection in room and fans out through the adapter.
  publish(this: Ref<this>, room: string, data: string | u8[]): i64 {
    return this.#hub.publish(room, data);
  }

  // Like publish(), awaiting remote adapter delivery before returning.
  async publishAsync(
    this: Ref<this>,
    room: string,
    data: string | u8[],
  ): Promise<i64> {
    return await this.#hub.publishAsync(room, data);
  }

  // Waits for any background adapter publishes triggered by sync publish() to settle.
  async flushRooms(this: Ref<this>): Promise<void> {
    await this.#hub.flush();
  }

  // Stops accepting new connections; the hub and adapter close automatically once the
  // server finishes stopping.
  stop(this: Ref<this>): void {
    this.#server.stop();
  }

  // Stops the HTTP server, unsubscribes and closes the room adapter cleanly, and waits until
  // all connections and adapter tasks have ended.
  async close(this: Ref<this>): Promise<void> {
    this.#server.stop();
    await this.#hub.close();
    await this.#server.finished;
  }

  get finished(): Promise<void> {
    return this.#server.finished;
  }
}

// Starts an HTTP/WebSocket server paired with a RoomHub.
// When options.adapter or a hub with an adapter is provided, rooms fan out across every copy
// of the service sharing that transport; otherwise rooms stay in one process with zero overhead.
export async function serveRooms(
  options: ServeRoomsOptions,
  handler: (req: Request) => Promise<Response>,
  hub?: RoomHub,
): Promise<RoomServer> throws IoError {
  const activeHub =
    hub !== null
      ? hub!
      : new RoomHub({
          adapter: options.adapter,
          nodeId: options.nodeId,
        });
  await activeHub.start();
  let serveOpts: ServeOptions = {
    reusePort: options.reusePort,
    listen: options.listen,
    port: options.port,
    hostname: options.hostname,
    unix: options.unix,
    tls: options.tls,
    listener: options.listener,
    signal: options.signal,
    onListen: options.onListen,
    maxBodySize: options.maxBodySize,
    maxHeaderSize: options.maxHeaderSize,
    headerTimeout: options.headerTimeout,
    idleTimeout: options.idleTimeout,
    writeTimeout: options.writeTimeout,
    trace: options.trace,
    restart: options.restart,
    trustProxy: options.trustProxy,
    server: options.server,
    limits: options.limits,
    maxConnections: options.maxConnections,
    serverTiming: options.serverTiming,
    error: options.error,
  };
  try {
    const server = await serve(serveOpts, handler);
    const cleanupHub = activeHub.clone();
    const serverDone = server.finished;
    spawn(async () => {
      await serverDone;
      await cleanupHub.close();
    });
    return new RoomServer(server, activeHub);
  } catch (e) {
    await activeHub.close();
    throw e;
  }
}
