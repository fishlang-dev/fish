import { shutdown } from "std:process";
import { listen as tlsListen } from "std:tls";
import {
  IncomingMessage,
  ServerResponse,
  STATUS_CODES,
  validateHeaderName,
  validateHeaderValue,
  type AddressInfo,
  type AsyncRequestListener,
  type OutgoingHttpHeaders,
  type RequestListener,
  type ResponseCallback,
  type ServerListenOptions,
} from "std:http";

// Node's https server and client, over tls.listen, serve, and HTTPS fetch:
// createServer({ key, cert }, handler) serves HTTP/1.1 and HTTP/2 over TLS, and
// request()/get() send HTTPS requests (default protocol "https:", default port 443)
// returning an IncomingMessage whose body is read with for await.

export type HttpsServerOptions = {
  key?: string | u8[];
  cert?: string | u8[];
  ca?: string | u8[];
  pass?: string;
  passphrase?: string;
  requestCert?: boolean;
  rejectUnauthorized?: boolean;
  maxHeaderSize?: i64;
  maxBodySize?: i64;
  idleTimeout?: i64;
};

export type ServerOptions = HttpsServerOptions;

export type AgentOptions = {
  keepAlive?: boolean;
  keepAliveMsecs?: i64;
  maxSockets?: i64;
  maxFreeSockets?: i64;
  timeout?: i64;
  ca?: string | u8[];
  cert?: string | u8[];
  key?: string | u8[];
  passphrase?: string;
  rejectUnauthorized?: boolean;
  servername?: string;
};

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
  ca?: string | u8[];
  cert?: string | u8[];
  key?: string | u8[];
  passphrase?: string;
  rejectUnauthorized?: boolean;
  servername?: string;
  agent?: Agent | boolean;
};

export class Agent {
  protocol: string;
  defaultPort: i64;
  keepAlive: boolean;
  keepAliveMsecs: i64;
  maxSockets: i64;
  maxFreeSockets: i64;
  timeout: i64;
  options: AgentOptions;
  #destroyed: Atomic<i64>;

  constructor(options: AgentOptions = {}) throws TypeError {
    if (options.servername !== null && options.servername!.length > 0) {
      throw new TypeError("https.Agent servername override is not supported");
    }
    if (options.passphrase !== null && options.passphrase!.length > 0) {
      throw new TypeError(
        "https.Agent encrypted private key passphrase is not supported",
      );
    }
    this.protocol = "https:";
    this.defaultPort = 443;
    this.keepAlive = options.keepAlive ?? false;
    this.keepAliveMsecs = options.keepAliveMsecs ?? 1000;
    this.maxSockets = options.maxSockets ?? 256;
    this.maxFreeSockets = options.maxFreeSockets ?? 256;
    this.timeout = options.timeout ?? 0;
    this.options = options;
    this.#destroyed = new Atomic(0);
  }

  destroy(): void {
    this.#destroyed.store(1);
  }
}

function __httpsMakeGlobalAgent(): Agent {
  try {
    return new Agent({ keepAlive: true });
  } catch (e) {
    panic(e.message);
  }
}

export const globalAgent: Agent = __httpsMakeGlobalAgent();

function __httpsValidateServerOptions(
  options: Ref<HttpsServerOptions>,
): void throws TypeError {
  if (options.requestCert === true) {
    throw new TypeError(
      "https server requestCert (client certificate verification) is not supported",
    );
  }
  if (
    (options.pass !== null && options.pass!.length > 0) ||
    (options.passphrase !== null && options.passphrase!.length > 0)
  ) {
    throw new TypeError(
      "https server encrypted private key passphrase is not supported",
    );
  }
}

function __httpsPemOf(input: Ref<string | u8[] | null>): string {
  if (input === null) return "";
  if (typeof input === "string") return input.clone();
  return new TextDecoder().decode(input);
}

function __httpsFamily(host: Ref<string>): string {
  return host.includes(":") ? "IPv6" : "IPv4";
}

function __httpsExtractHeaders(
  source: Ref<Headers>,
): { headers: Record<string, string>; rawHeaders: string[] } {
  let headers: Record<string, string> = {};
  let rawHeaders: string[] = [];
  source.forEach((value, name) => {
    rawHeaders.push(name.clone());
    rawHeaders.push(value.clone());
  });
  for (const name of source.names) {
    headers[name.clone()] = source.get(name) ?? "";
  }
  return { headers: headers, rawHeaders: rawHeaders };
}

type __httpsReply = {
  status: i64;
  names: string[];
  values: string[][];
  body: u8[];
  ended: boolean;
};

type __httpsState = shared<{ reply: Lock<__httpsReply>; done: Channel<boolean> }>;

type __httpsServerLive = shared<{
  stopper: AbortController;
  port: Atomic<i64>;
  listening: Atomic<i64>;
  host: Lock<string[]>;
  cert: Lock<string[]>;
  key: Lock<string[]>;
  tlsListener: Lock<TlsListener[]>;
  requestListeners: Lock<AsyncRequestListener[]>;
  onceRequestListeners: Lock<AsyncRequestListener[]>;
  listeningListeners: Lock<(() => void)[]>;
  onceListeningListeners: Lock<(() => void)[]>;
  closeListeners: Lock<(() => void)[]>;
  onceCloseListeners: Lock<(() => void)[]>;
  errorListeners: Lock<((err: Error) => void)[]>;
  onceErrorListeners: Lock<((err: Error) => void)[]>;
}>;

export class Server {
  #live: __httpsServerLive;
  #maxHeaderSize: i64;
  #maxBodySize: i64;
  #idleTimeout: i64;

  constructor(options: HttpsServerOptions) throws TypeError {
    __httpsValidateServerOptions(options);
    const cert = __httpsPemOf(options.cert);
    const key = __httpsPemOf(options.key);
    if (cert.length === 0 || key.length === 0) {
      throw new TypeError("https.createServer requires non-empty cert and key");
    }
    this.#maxHeaderSize = options.maxHeaderSize ?? 0;
    this.#maxBodySize = options.maxBodySize ?? 0;
    this.#idleTimeout = options.idleTimeout ?? 0;
    this.#live = shared({
      stopper: new AbortController(),
      port: new Atomic(0),
      listening: new Atomic(0),
      host: new Lock<string[]>([]),
      cert: new Lock<string[]>([cert]),
      key: new Lock<string[]>([key]),
      tlsListener: new Lock<TlsListener[]>([]),
      requestListeners: new Lock<AsyncRequestListener[]>([]),
      onceRequestListeners: new Lock<AsyncRequestListener[]>([]),
      listeningListeners: new Lock<(() => void)[]>([]),
      onceListeningListeners: new Lock<(() => void)[]>([]),
      closeListeners: new Lock<(() => void)[]>([]),
      onceCloseListeners: new Lock<(() => void)[]>([]),
      errorListeners: new Lock<((err: Error) => void)[]>([]),
      onceErrorListeners: new Lock<((err: Error) => void)[]>([]),
    });
  }

  get listening(): boolean {
    return this.#live.listening.load() !== 0;
  }

  // Registers a synchronous "request" listener.
  on(event: string, listener: RequestListener): void {
    if (event !== "request") return;
    this.#live.requestListeners.update((list) => {
      list.push(async (req: IncomingMessage, res: ServerResponse) => {
        listener(req, res);
      });
    });
  }

  // Registers a one-shot synchronous "request" listener.
  once(event: string, listener: RequestListener): void {
    if (event !== "request") return;
    this.#live.onceRequestListeners.update((list) => {
      list.push(async (req: IncomingMessage, res: ServerResponse) => {
        listener(req, res);
      });
    });
  }

  // Registers an async "request" listener.
  onRequest(listener: AsyncRequestListener): void {
    this.#live.requestListeners.update((list) => {
      list.push(listener);
    });
  }

  // Registers a callback invoked when the server starts listening.
  onListening(listener: () => void): void {
    this.#live.listeningListeners.update((list) => {
      list.push(listener);
    });
  }

  // Registers a callback invoked when the server closes.
  onClose(listener: () => void): void {
    this.#live.closeListeners.update((list) => {
      list.push(listener);
    });
  }

  // Registers a callback invoked if the server encounters an error.
  onError(listener: (err: Error) => void): void {
    this.#live.errorListeners.update((list) => {
      list.push(listener);
    });
  }

  // Updates the server's TLS certificate and private key, reloading live if listening.
  setSecureContext(options: HttpsServerOptions): void throws TypeError | IoError {
    __httpsValidateServerOptions(options);
    const cert = __httpsPemOf(options.cert);
    const key = __httpsPemOf(options.key);
    if (cert.length === 0 || key.length === 0) {
      throw new TypeError("setSecureContext requires non-empty cert and key");
    }
    this.#live.cert.update((c) => {
      c.pop();
      c.push(cert.clone());
    });
    this.#live.key.update((k) => {
      k.pop();
      k.push(key.clone());
    });
    const active = this.#live.tlsListener.update((list): TlsListener | null =>
      list.length > 0 ? list[0].clone() : null,
    );
    if (active !== null) {
      active.reload(cert, key);
    }
  }

  // Serves HTTPS until close(), options.signal, or SIGINT/SIGTERM, settling once closed.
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
    const cert = live.cert.update((c): string =>
      c.length > 0 ? c[0].clone() : "",
    );
    const key = live.key.update((k): string =>
      k.length > 0 ? k[0].clone() : "",
    );
    let listener: TlsListener;
    try {
      listener = await tlsListen(host.clone(), options.port ?? 0, {
        cert: cert,
        key: key,
      });
    } catch (e) {
      const errCbs = live.errorListeners.update((list): ((err: Error) => void)[] => {
        let out: ((err: Error) => void)[] = [];
        for (let i: usize = 0; i < list.length; i++) out.push(list[i].clone());
        return out;
      });
      const onceErrCbs = live.onceErrorListeners.update(
        (list): ((err: Error) => void)[] => {
          let out: ((err: Error) => void)[] = [];
          for (let i: usize = 0; i < list.length; i++) out.push(list[i].clone());
          list.splice(0);
          return out;
        },
      );
      for (const cb of errCbs) cb(new Error(e.message.clone()));
      for (const cb of onceErrCbs) cb(new Error(e.message.clone()));
      throw e;
    }
    live.tlsListener.update((list) => {
      list.pop();
      list.push(listener.clone());
    });

    const told = live.clone();
    const ready = callback;
    const stop = AbortSignal.any([
      options.signal ?? shutdown(),
      live.stopper.signal,
    ]);
    let serveOpts: ServeOptions = {
      listener: listener,
      signal: stop,
      onListen: (info: ServeInfo) => {
        told.port.store(info.port);
        told.listening.store(1);
        if (ready !== null) {
          ready({
            address: host.clone(),
            family: __httpsFamily(host),
            port: info.port,
          });
        }
        const listenCbs = told.listeningListeners.update(
          (list): (() => void)[] => {
            let out: (() => void)[] = [];
            for (let i: usize = 0; i < list.length; i++)
              out.push(list[i].clone());
            return out;
          },
        );
        const onceListenCbs = told.onceListeningListeners.update(
          (list): (() => void)[] => {
            let out: (() => void)[] = [];
            for (let i: usize = 0; i < list.length; i++)
              out.push(list[i].clone());
            list.splice(0);
            return out;
          },
        );
        for (const cb of listenCbs) cb();
        for (const cb of onceListenCbs) cb();
      },
    };
    if (this.#maxHeaderSize > 0) serveOpts.maxHeaderSize = this.#maxHeaderSize;
    if (this.#maxBodySize > 0) serveOpts.maxBodySize = this.#maxBodySize;
    if (this.#idleTimeout > 0) serveOpts.idleTimeout = this.#idleTimeout;

    const handlerLive = live.clone();
    try {
      const server = await serve(serveOpts, async (req: Request) => {
        return await __httpsAnswer(handlerLive.clone(), req);
      });
      await server.finished;
    } finally {
      live.listening.store(0);
      live.port.store(0);
      live.tlsListener.update((list) => {
        list.pop();
      });
    }
    const closeCbs = live.closeListeners.update((list): (() => void)[] => {
      let out: (() => void)[] = [];
      for (let i: usize = 0; i < list.length; i++) out.push(list[i].clone());
      return out;
    });
    const onceCloseCbs = live.onceCloseListeners.update(
      (list): (() => void)[] => {
        let out: (() => void)[] = [];
        for (let i: usize = 0; i < list.length; i++) out.push(list[i].clone());
        list.splice(0);
        return out;
      },
    );
    for (const cb of closeCbs) cb();
    for (const cb of onceCloseCbs) cb();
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
      family: __httpsFamily(host),
      port: this.#live.port.load(),
    };
  }
}

export type HttpsServer = Server;

async function __httpsAnswer(
  live: __httpsServerLive,
  req: Request,
): Promise<Response> {
  const scheme = req.url.indexOf("://");
  const slash = scheme < 0 ? -1 : req.url.indexOf("/", scheme + 3);
  const extracted = __httpsExtractHeaders(req.headers);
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
  const done = new Channel<boolean>(1);
  const state: __httpsState = shared({
    reply: new Lock<__httpsReply>({
      status: 200,
      names: [],
      values: [],
      body: [],
      ended: false,
    }),
    done: done.clone(),
  });
  const listeners = live.requestListeners.update(
    (list): AsyncRequestListener[] => {
      let out: AsyncRequestListener[] = [];
      for (let i: usize = 0; i < list.length; i++) out.push(list[i].clone());
      return out;
    },
  );
  const onceListeners = live.onceRequestListeners.update(
    (list): AsyncRequestListener[] => {
      let out: AsyncRequestListener[] = [];
      for (let i: usize = 0; i < list.length; i++) out.push(list[i].clone());
      list.splice(0);
      return out;
    },
  );
  if (listeners.length === 0 && onceListeners.length === 0) {
    return new Response("", { status: 404 });
  }
  const response = new ServerResponse(state.clone());
  for (const fn of listeners) {
    await fn(message.clone(), response.clone());
  }
  for (const fn of onceListeners) {
    await fn(message.clone(), response.clone());
  }
  await done.receive();
  return state.reply.update((r): Response => {
    let out = new Headers();
    for (let i: usize = 0; i < r.names.length; i++) {
      for (const v of r.values[i]) out.append(r.names[i].clone(), v.clone());
    }
    return new Response(r.body.clone(), { status: r.status, headers: out });
  });
}

// Creates an HTTPS server with a synchronous (or optional) request listener.
// An inline async listener is rewritten to createServerAsync by the compiler.
export function createServer(
  options: HttpsServerOptions,
  requestListener?: RequestListener,
): Server throws TypeError {
  const server = new Server(options);
  if (requestListener !== null) {
    server.on("request", requestListener);
  }
  return server;
}

// Creates an HTTPS server with an async request listener.
export function createServerAsync(
  options: HttpsServerOptions,
  requestListener: AsyncRequestListener,
): Server throws TypeError {
  const server = new Server(options);
  server.onRequest(requestListener);
  return server;
}

type __httpsClientOutcome = {
  response: IncomingMessage | null;
  aborted: boolean;
  message: string;
};

type __httpsClientDraft = {
  url: string;
  method: string;
  names: string[];
  values: string[][];
  body: u8[];
  timeout: i64;
  signal: AbortSignal | null;
  ca: string;
  cert: string;
  key: string;
  rejectUnauthorized: boolean;
  keepalive: boolean;
  ended: boolean;
  destroyed: boolean;
  settled: __httpsClientOutcome | null;
  onResponse: ResponseCallback[];
  onError: ((err: Error) => void)[];
  onTimeout: (() => void)[];
};

type __httpsClientState = shared<{
  draft: Lock<__httpsClientDraft>;
  stopper: AbortController;
  outcome: Channel<boolean>;
}>;

// An outgoing HTTPS client request backed by HTTPS fetch. Buffers writes until end()
// dispatches the request; callers can use a response callback or await end()/response().
export class ClientRequest {
  #state: __httpsClientState;

  constructor(state: __httpsClientState) {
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

  // Sets the request timeout in milliseconds and an optional timeout listener.
  setTimeout(msecs: i64, callback?: () => void): void {
    this.#state.draft.update((d) => {
      if (d.ended) return;
      d.timeout = msecs;
      if (callback !== null) d.onTimeout.push(callback);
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

  // Finishes the request body (with an optional final chunk), dispatches the HTTPS fetch,
  // invokes any registered response callback, and resolves to the IncomingMessage.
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
    if (first) return await __httpsSend(this.#state.clone());
    return await this.response();
  }

  // Aborts the outgoing request.
  abort(): void {
    this.destroy();
  }

  // Destroys the request and aborts any in-flight fetch.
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
        d.onTimeout = [];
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
    const got = this.#state.draft.update((d): __httpsClientOutcome | null =>
      d.settled !== null ? d.settled!.clone() : null,
    );
    if (got === null) throw new AbortError();
    if (got.response !== null) return got.response!;
    if (got.aborted) throw new AbortError();
    throw new IoError(got.message);
  }
}

function __httpsIncomingFromResponse(res: Response): IncomingMessage {
  const extracted = __httpsExtractHeaders(res.headers);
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

async function __httpsSend(
  state: __httpsClientState,
): Promise<IncomingMessage> throws IoError | AbortError {
  const snap = state.draft.update((d) => ({
    url: d.url.clone(),
    method: d.method.clone(),
    names: d.names.clone(),
    values: d.values.clone(),
    body: d.body.clone(),
    timeout: d.timeout,
    signal: d.signal !== null ? d.signal.clone() : null,
    ca: d.ca.clone(),
    cert: d.cert.clone(),
    key: d.key.clone(),
    rejectUnauthorized: d.rejectUnauthorized,
    keepalive: d.keepalive,
  }));
  let headers = new Headers();
  for (let i: usize = 0; i < snap.names.length; i++) {
    for (const v of snap.values[i]) {
      headers.append(snap.names[i].clone(), v.clone());
    }
  }
  let signals: AbortSignal[] = [state.stopper.signal];
  if (snap.signal !== null) signals.push(snap.signal);
  let timeoutSig: AbortSignal | null = null;
  if (snap.timeout > 0) {
    timeoutSig = AbortSignal.timeout(snap.timeout);
    signals.push(timeoutSig.clone());
  }
  const combined = AbortSignal.any(signals);
  let tlsOpts: { ca?: string; cert?: string; key?: string; insecure?: boolean } = {};
  if (snap.ca.length > 0) tlsOpts.ca = snap.ca;
  if (snap.cert.length > 0) tlsOpts.cert = snap.cert;
  if (snap.key.length > 0) tlsOpts.key = snap.key;
  if (!snap.rejectUnauthorized) tlsOpts.insecure = true;

  let init: RequestInit = {
    method: snap.method,
    headers: headers,
    signal: combined,
    redirect: "manual",
    keepalive: snap.keepalive,
    tls: tlsOpts,
  };
  if (snap.body.length > 0) {
    init.body = snap.body;
  }
  try {
    const res = await fetch(snap.url, init);
    const msg = __httpsIncomingFromResponse(res);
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
      d.onTimeout = [];
      return out;
    });
    for (const cb of callbacks) cb(msg.clone());
    state.outcome.close();
    return msg;
  } catch (e) {
    const aborted = e instanceof AbortError;
    const timedOut = timeoutSig !== null && timeoutSig.aborted;
    const message = e.message.clone();
    const hooks = state.draft.update((d): {
      errCallbacks: ((err: Error) => void)[];
      timeoutCallbacks: (() => void)[];
    } => {
      if (d.settled === null) {
        d.settled = {
          response: null,
          aborted: aborted,
          message: message.clone(),
        };
      }
      let errOut: ((err: Error) => void)[] = [];
      for (let i: usize = 0; i < d.onError.length; i++)
        errOut.push(d.onError[i].clone());
      let timeoutOut: (() => void)[] = [];
      for (let i: usize = 0; i < d.onTimeout.length; i++)
        timeoutOut.push(d.onTimeout[i].clone());
      d.onError = [];
      d.onResponse = [];
      d.onTimeout = [];
      return { errCallbacks: errOut, timeoutCallbacks: timeoutOut };
    });
    if (timedOut) {
      for (const cb of hooks.timeoutCallbacks) cb();
    }
    for (const cb of hooks.errCallbacks) cb(new Error(message.clone()));
    state.outcome.close();
    if (aborted) throw new AbortError();
    throw new IoError(message);
  }
}

function __httpsBuildUrl(options: Ref<RequestOptions>): string {
  let protocol = options.protocol ?? "https:";
  if (!protocol.endsWith(":")) protocol = protocol + ":";
  let authority = "";
  if (options.hostname !== null && options.hostname!.length > 0) {
    const host = options.hostname!;
    authority =
      host.includes(":") && !host.startsWith("[") ? "[" + host + "]" : host;
    if (options.port !== null) {
      const p = options.port!;
      authority = authority + ":" + (typeof p === "string" ? p : String(p));
    } else if (protocol === "https:") {
      authority = authority + ":443";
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
    } else if (protocol === "https:") {
      authority = authority + ":443";
    }
  }
  let path = options.path ?? "/";
  if (!path.startsWith("/")) path = "/" + path;
  return protocol + "//" + authority + path;
}

// Creates an outgoing HTTPS request over fetch (default protocol "https:", default port 443).
// Call write()/end() to send, and read the IncomingMessage either in the callback or via
// await req.end() / await req.response().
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
    url = __httpsBuildUrl(opts);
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

  let agentCa = "";
  let agentCert = "";
  let agentKey = "";
  let agentReject: boolean | null = null;
  let agentTimeout: i64 = 0;
  let keepalive = true;

  if (opts.servername !== null && opts.servername!.length > 0) {
    throw new TypeError("https.request servername override is not supported");
  }
  if (opts.passphrase !== null && opts.passphrase!.length > 0) {
    throw new TypeError(
      "https.request encrypted private key passphrase is not supported",
    );
  }

  if (opts.agent !== null) {
    const a = opts.agent!;
    if (typeof a === "boolean") {
      keepalive = a;
    } else {
      if (a.options.servername !== null && a.options.servername!.length > 0) {
        throw new TypeError("https.request servername override is not supported");
      }
      if (a.options.passphrase !== null && a.options.passphrase!.length > 0) {
        throw new TypeError(
          "https.request encrypted private key passphrase is not supported",
        );
      }
      keepalive = a.keepAlive;
      agentCa = __httpsPemOf(a.options.ca);
      agentCert = __httpsPemOf(a.options.cert);
      agentKey = __httpsPemOf(a.options.key);
      agentReject = a.options.rejectUnauthorized;
      agentTimeout = a.timeout;
    }
  }

  const optCa = __httpsPemOf(opts.ca);
  const optCert = __httpsPemOf(opts.cert);
  const optKey = __httpsPemOf(opts.key);
  const ca = optCa.length > 0 ? optCa : agentCa;
  const cert = optCert.length > 0 ? optCert : agentCert;
  const key = optKey.length > 0 ? optKey : agentKey;
  const rejectUnauthorized =
    opts.rejectUnauthorized !== null
      ? opts.rejectUnauthorized!
      : agentReject !== null
        ? agentReject!
        : true;
  const timeout =
    opts.timeout !== null ? opts.timeout! : agentTimeout;

  let callbacks: ResponseCallback[] = [];
  if (cb !== null) callbacks.push(cb);

  const state: __httpsClientState = shared({
    draft: new Lock<__httpsClientDraft>({
      url: url,
      method: method,
      names: names,
      values: values,
      body: body,
      timeout: timeout,
      signal: opts.signal,
      ca: ca,
      cert: cert,
      key: key,
      rejectUnauthorized: rejectUnauthorized,
      keepalive: keepalive,
      ended: false,
      destroyed: false,
      settled: null,
      onResponse: callbacks,
      onError: [],
      onTimeout: [],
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
