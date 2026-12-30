import { shutdown } from "std:process";

// An Express-compatible HTTP layer built on Fish's Router and serve, imported as "express" or
// "std:express".
//
// Supported subset:
// - Application and sub-routers: default export `express()` returning `ExpressApp`, and
//   `express.Router()` returning `ExpressRouter` (mounted with `app.mount(prefix, router)`).
// - Routing: `get`, `post`, `put`, `patch`, `delete`, `all`, with `:param` path segments,
//   trailing `*` wildcards, multiple handlers per route, and HEAD fallback to GET routes.
// - Middleware: `app.use(...handlers)` for global middleware, `app.usePath(prefix, ...handlers)`
//   for path-prefixed middleware, `app.mount(prefix, router)` for sub-routers, `next()` chaining
//   (sync and async handlers/middleware), and short-circuiting when a middleware sends a response
//   without calling `next()`.
// - Built-in body parsers: `express.json(options?)` and `express.text(options?)`.
// - Request (`ExpressRequest`): `method`, `path`, `baseUrl`, `url`, `originalUrl`, `headers`,
//   `params`, `query`, `body`, `rawBody`, `hostname`, `ip`, `get(name)` / `header(name)`,
//   and typed `json<T>()`.
// - Response (`ExpressResponse`): chainable `status(code)`, `set(name, value)` /
//   `header(name, value)`, `type(contentType)`, plus `send(body)`, `json(value)`,
//   `sendStatus(code)`, `redirect(url)` / `redirect(status, url)`, `end(body?)`, `get(name)`,
//   `headersSent`, and `statusCode`.
// - Serving and testing: `app.listen(port, callback?)` / `app.listen(options, callback?)`
//   on `serve`, plus `app.handle(req)`, `app.fetch(input, init?)`, and `app.handler()` for
//   in-process testing without opening a socket.
//
// Outside this subset: error-handling middleware `(err, req, res, next)`, `app.set` / `app.locals`,
// view engines (`res.render`), `res.cookie` / `res.sendFile` / `res.download`, `express.static`
// (use Fish's `Router.static`), and `express.urlencoded`.

export type NextFunction = () => void;

export type RequestHandler = (
  req: ExpressRequest,
  res: ExpressResponse,
  next: NextFunction,
) => void;

export type JsonOptions = {
  type?: string;
};

export type TextOptions = {
  type?: string;
};

export type ListenOptions = {
  port?: i64;
  host?: string;
  signal?: AbortSignal;
};

type __expressReqData = {
  method: string;
  path: string;
  baseUrl: string;
  url: string;
  originalUrl: string;
  hostname: string;
  ip: string;
  headers: Record<string, string>;
  params: Record<string, string>;
  query: Record<string, string>;
  rawBody: string;
  body: Json;
};

type __expressReqState = shared<{
  data: Lock<__expressReqData>;
}>;

type __expressReply = {
  status: i64;
  names: string[];
  values: string[][];
  body: u8[];
  ended: boolean;
};

type __expressResState = shared<{
  reply: Lock<__expressReply>;
  events: Channel<i64>;
}>;

type __expressLayer = {
  isMiddleware: boolean;
  method: string;
  prefix: string;
  pattern: string[];
  handler: RequestHandler;
};

type __expressStack = shared<{
  layers: Lock<__expressLayer[]>;
}>;

export class ExpressRequest {
  #state: __expressReqState;

  constructor(state: __expressReqState) {
    this.#state = state;
  }

  get method(): string {
    return this.#state.data.update((d) => d.method.clone());
  }

  get path(): string {
    return this.#state.data.update((d) => d.path.clone());
  }

  get baseUrl(): string {
    return this.#state.data.update((d) => d.baseUrl.clone());
  }

  get url(): string {
    return this.#state.data.update((d) => d.url.clone());
  }

  get originalUrl(): string {
    return this.#state.data.update((d) => d.originalUrl.clone());
  }

  get hostname(): string {
    return this.#state.data.update((d) => d.hostname.clone());
  }

  get ip(): string {
    return this.#state.data.update((d) => d.ip.clone());
  }

  get headers(): Record<string, string> {
    return this.#state.data.update((d) => d.headers.clone());
  }

  get params(): Record<string, string> {
    return this.#state.data.update((d) => d.params.clone());
  }

  get query(): Record<string, string> {
    return this.#state.data.update((d) => d.query.clone());
  }

  get rawBody(): string {
    return this.#state.data.update((d) => d.rawBody.clone());
  }

  get body(): Json {
    return this.#state.data.update((d) => d.body.clone());
  }

  set body(value: Json) {
    this.#state.data.update((d) => {
      d.body = value.clone();
    });
  }

  // Case-insensitive request header lookup.
  get(name: string): string | undefined {
    const key = name.toLowerCase();
    return this.#state.data.update((d): string | undefined => {
      const v = d.headers[key];
      return v === undefined ? undefined : v.clone();
    });
  }

  header(name: string): string | undefined {
    return this.get(name);
  }

  // Parses the raw request body into a typed Fish value.
  json<T>(): T throws JsonError {
    const raw = this.rawBody;
    return JSON.parse<T>(raw);
  }
}

export class ExpressResponse {
  #state: __expressResState;

  constructor(state: __expressResState) {
    this.#state = state;
  }

  get statusCode(): i64 {
    return this.#state.reply.update((r) => r.status);
  }

  get headersSent(): boolean {
    return this.#state.reply.update((r) => r.ended);
  }

  status(code: i64): ExpressResponse {
    this.#state.reply.update((r) => {
      if (r.ended) return;
      r.status = code;
    });
    return new ExpressResponse(this.#state.clone());
  }

  set(name: string, value: string | i64 | string[]): ExpressResponse {
    let values: string[] = [];
    if (typeof value === "string") values.push(value);
    else if (Array.isArray(value)) values = value;
    else values.push(String(value));
    this.#state.reply.update((r) => {
      if (r.ended) return;
      __expressSetHeader(r, name.clone(), values.clone());
    });
    return new ExpressResponse(this.#state.clone());
  }

  header(name: string, value: string | i64 | string[]): ExpressResponse {
    return this.set(name, value);
  }

  get(name: string): string | undefined {
    const key = name.toLowerCase();
    return this.#state.reply.update((r): string | undefined => {
      for (let i: usize = 0; i < r.names.length; i++) {
        if (r.names[i].toLowerCase() === key) {
          return r.values[i].join(", ");
        }
      }
      return undefined;
    });
  }

  type(contentType: string): ExpressResponse {
    const resolved = __expressContentType(contentType);
    return this.set("Content-Type", resolved);
  }

  send(body: string | u8[]): ExpressResponse {
    const isString = typeof body === "string";
    const bytes = isString
      ? new TextEncoder().encode(body as string)
      : (body as u8[]);
    const first = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      if (!__expressHasHeader(r, "content-type")) {
        __expressSetHeader(r, "Content-Type", [
          isString ? "text/html; charset=utf-8" : "application/octet-stream",
        ]);
      }
      r.body = bytes.clone();
      r.ended = true;
      return true;
    });
    if (first) this.#state.events.trySend(0);
    return new ExpressResponse(this.#state.clone());
  }

  json<T>(value: T): ExpressResponse {
    const text = JSON.stringify(value);
    const bytes = new TextEncoder().encode(text);
    const first = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      __expressSetHeader(r, "Content-Type", [
        "application/json; charset=utf-8",
      ]);
      r.body = bytes.clone();
      r.ended = true;
      return true;
    });
    if (first) this.#state.events.trySend(0);
    return new ExpressResponse(this.#state.clone());
  }

  sendStatus(code: i64): ExpressResponse {
    const text = __expressStatusText(code);
    const bytes = new TextEncoder().encode(text);
    const first = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      r.status = code;
      __expressSetHeader(r, "Content-Type", ["text/plain; charset=utf-8"]);
      r.body = bytes.clone();
      r.ended = true;
      return true;
    });
    if (first) this.#state.events.trySend(0);
    return new ExpressResponse(this.#state.clone());
  }

  redirect(url: string): ExpressResponse;
  redirect(status: i64, url: string): ExpressResponse;
  redirect(a: i64 | string, b?: string): ExpressResponse {
    const code: i64 = typeof a === "number" ? a : 302;
    const target = typeof a === "string" ? a : (b ?? "/");
    const first = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      r.status = code;
      __expressSetHeader(r, "Location", [target.clone()]);
      r.body = [];
      r.ended = true;
      return true;
    });
    if (first) this.#state.events.trySend(0);
    return new ExpressResponse(this.#state.clone());
  }

  end(chunk?: string | u8[]): ExpressResponse {
    let bytes: u8[] = [];
    if (typeof chunk === "string") bytes = new TextEncoder().encode(chunk);
    else if (chunk !== null) bytes = chunk;
    const first = this.#state.reply.update((r): boolean => {
      if (r.ended) return false;
      if (bytes.length > 0) r.body = bytes.clone();
      r.ended = true;
      return true;
    });
    if (first) this.#state.events.trySend(0);
    return new ExpressResponse(this.#state.clone());
  }
}

export class ExpressRouter {
  #stack: __expressStack;

  constructor() {
    const initial: __expressLayer[] = [];
    this.#stack = shared({ layers: new Lock(initial) });
  }

  __layers(): __expressLayer[] {
    return this.#stack.layers.update((ls) => {
      let out: __expressLayer[] = [];
      for (const l of ls) {
        const copy: __expressLayer = {
          isMiddleware: l.isMiddleware,
          method: l.method.clone(),
          prefix: l.prefix.clone(),
          pattern: l.pattern.clone(),
          handler: l.handler.clone(),
        };
        out.push(copy);
      }
      return out;
    });
  }

  use(...handlers: RequestHandler[]): void {
    this.#pushUse("", handlers);
  }

  usePath(prefix: string, ...handlers: RequestHandler[]): void {
    this.#pushUse(__expressNormPrefix(prefix), handlers);
  }

  mount(prefix: string, router: ExpressRouter): void {
    this.#mount(__expressNormPrefix(prefix), router);
  }

  get(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("GET", path, handlers);
  }

  post(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("POST", path, handlers);
  }

  put(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("PUT", path, handlers);
  }

  patch(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("PATCH", path, handlers);
  }

  delete(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("DELETE", path, handlers);
  }

  all(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("", path, handlers);
  }

  #pushUse(prefix: string, handlers: RequestHandler[]): void {
    const empty: string[] = [];
    this.#stack.layers.update((ls) => {
      for (const h of handlers) {
        const layer: __expressLayer = {
          isMiddleware: true,
          method: "",
          prefix: prefix.clone(),
          pattern: empty.clone(),
          handler: h.clone(),
        };
        ls.push(layer);
      }
    });
  }

  #addRoute(method: string, path: string, handlers: RequestHandler[]): void {
    const pattern = __expressSplitPath(path);
    this.#stack.layers.update((ls) => {
      for (const h of handlers) {
        const layer: __expressLayer = {
          isMiddleware: false,
          method: method.clone(),
          prefix: "",
          pattern: pattern.clone(),
          handler: h.clone(),
        };
        ls.push(layer);
      }
    });
  }

  #mount(prefix: string, child: ExpressRouter): void {
    const childLayers = child.__layers();
    const empty: string[] = [];
    this.#stack.layers.update((ls) => {
      for (const l of childLayers) {
        if (l.isMiddleware) {
          const layer: __expressLayer = {
            isMiddleware: true,
            method: "",
            prefix: __expressJoinPrefix(prefix, l.prefix),
            pattern: empty.clone(),
            handler: l.handler.clone(),
          };
          ls.push(layer);
        } else {
          const layer: __expressLayer = {
            isMiddleware: false,
            method: l.method.clone(),
            prefix: "",
            pattern: __expressJoinPattern(prefix, l.pattern.clone()),
            handler: l.handler.clone(),
          };
          ls.push(layer);
        }
      }
    });
  }
}

export class ExpressApp {
  #stack: __expressStack;
  #handler: ServeHandler;

  constructor() {
    const initial: __expressLayer[] = [];
    const stack: __expressStack = shared({ layers: new Lock(initial) });
    const held = stack.clone();
    let router = new Router();
    router.notFound(async (req: Request) => {
      const res = await __expressDispatch(held.clone(), req);
      return res;
    });
    this.#stack = stack;
    this.#handler = router.handler();
  }

  use(...handlers: RequestHandler[]): void {
    this.#pushUse("", handlers);
  }

  usePath(prefix: string, ...handlers: RequestHandler[]): void {
    this.#pushUse(__expressNormPrefix(prefix), handlers);
  }

  mount(prefix: string, router: ExpressRouter): void {
    this.#mount(__expressNormPrefix(prefix), router);
  }

  get(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("GET", path, handlers);
  }

  post(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("POST", path, handlers);
  }

  put(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("PUT", path, handlers);
  }

  patch(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("PATCH", path, handlers);
  }

  delete(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("DELETE", path, handlers);
  }

  all(path: string, ...handlers: RequestHandler[]): void {
    this.#addRoute("", path, handlers);
  }

  // Dispatches a Fetch Request through the underlying Router.
  async handle(req: Request): Promise<Response> {
    const run = this.#handler.clone();
    const res = await run(req);
    return res;
  }

  // Convenience helper for in-process testing without a socket.
  async fetch(
    input: string | Request,
    init?: RequestInit | Request,
  ): Promise<Response> {
    const req =
      input instanceof Request
        ? init === null
          ? input
          : new Request(input.url, init)
        : new Request(
            input.startsWith("/") ? "http://localhost" + input : input,
            init,
          );
    const res = await this.handle(req);
    return res;
  }

  // Returns a ServeHandler backed by the underlying Router.
  handler(): ServeHandler {
    return this.#handler.clone();
  }

  // Starts an HTTP server on Fish's serve and resolves with the running HttpServer.
  async listen(
    portOrOptions: i64 | ListenOptions,
    callback?: (info: ServeInfo) => void,
  ): Promise<HttpServer> throws IoError {
    const port: i64 =
      typeof portOrOptions === "number"
        ? portOrOptions
        : (portOrOptions.port ?? 0);
    const host =
      typeof portOrOptions === "number"
        ? "0.0.0.0"
        : (portOrOptions.host ?? "0.0.0.0");
    const signal =
      typeof portOrOptions === "number"
        ? shutdown()
        : (portOrOptions.signal ?? shutdown());
    const ready = callback;
    const server = await serve(
      {
        port: port,
        hostname: host,
        signal: signal,
        onListen: (info: ServeInfo) => {
          if (ready !== null) ready(info);
        },
      },
      this.#handler.clone(),
    );
    return server;
  }

  #pushUse(prefix: string, handlers: RequestHandler[]): void {
    const empty: string[] = [];
    this.#stack.layers.update((ls) => {
      for (const h of handlers) {
        const layer: __expressLayer = {
          isMiddleware: true,
          method: "",
          prefix: prefix.clone(),
          pattern: empty.clone(),
          handler: h.clone(),
        };
        ls.push(layer);
      }
    });
  }

  #addRoute(method: string, path: string, handlers: RequestHandler[]): void {
    const pattern = __expressSplitPath(path);
    this.#stack.layers.update((ls) => {
      for (const h of handlers) {
        const layer: __expressLayer = {
          isMiddleware: false,
          method: method.clone(),
          prefix: "",
          pattern: pattern.clone(),
          handler: h.clone(),
        };
        ls.push(layer);
      }
    });
  }

  #mount(prefix: string, child: ExpressRouter): void {
    const childLayers = child.__layers();
    const empty: string[] = [];
    this.#stack.layers.update((ls) => {
      for (const l of childLayers) {
        if (l.isMiddleware) {
          const layer: __expressLayer = {
            isMiddleware: true,
            method: "",
            prefix: __expressJoinPrefix(prefix, l.prefix),
            pattern: empty.clone(),
            handler: l.handler.clone(),
          };
          ls.push(layer);
        } else {
          const layer: __expressLayer = {
            isMiddleware: false,
            method: l.method.clone(),
            prefix: "",
            pattern: __expressJoinPattern(prefix, l.pattern.clone()),
            handler: l.handler.clone(),
          };
          ls.push(layer);
        }
      }
    });
  }
}

// Built-in JSON body parser middleware.
export function json(options?: JsonOptions): RequestHandler {
  const want =
    options !== null && options.type !== null
      ? options.type.toLowerCase()
      : "";
  return (req: ExpressRequest, res: ExpressResponse, next: NextFunction) => {
    const ct = (req.get("content-type") ?? "").toLowerCase();
    const matches =
      want !== ""
        ? ct.includes(want)
        : ct.includes("application/json") || ct.includes("+json");
    if (!matches) {
      next();
      return;
    }
    const raw = req.rawBody;
    if (raw.trim() === "") {
      req.body = new Map<string, Json>();
      next();
      return;
    }
    try {
      const parsed = JSON.parse(raw);
      req.body = parsed;
      next();
    } catch (_e) {
      res.status(400).json({ error: "Invalid JSON" });
    }
  };
}

// Built-in plain-text body parser middleware.
export function text(options?: TextOptions): RequestHandler {
  const want =
    options !== null && options.type !== null
      ? options.type.toLowerCase()
      : "";
  return (req: ExpressRequest, _res: ExpressResponse, next: NextFunction) => {
    const ct = (req.get("content-type") ?? "").toLowerCase();
    const matches = want !== "" ? ct.includes(want) : ct.startsWith("text/");
    if (matches) {
      req.body = req.rawBody;
    }
    next();
  };
}

// Creates a mountable ExpressRouter.
export function createRouter(): ExpressRouter {
  return new ExpressRouter();
}

export { createRouter as Router };

// Creates an Express application.
export default function express(): ExpressApp {
  return new ExpressApp();
}

async function __expressDispatch(
  stack: __expressStack,
  req: Request,
): Promise<Response> {
  const rawBody = await req.text();
  const parsedUrl = __expressParseUrl(req.url, req.path);
  let headers: Record<string, string> = {};
  for (const name of req.headers.names) {
    headers[name.toLowerCase()] = req.headers.get(name) ?? "";
  }
  const hostHeader = headers["host"] ?? "";
  const colon = hostHeader.indexOf(":");
  const hostname = colon < 0 ? hostHeader.clone() : hostHeader.slice(0, colon);

  const reqState: __expressReqState = shared({
    data: new Lock<__expressReqData>({
      method: req.method.clone(),
      path: parsedUrl.path.clone(),
      baseUrl: "",
      url: parsedUrl.url.clone(),
      originalUrl: parsedUrl.url.clone(),
      hostname: hostname,
      ip: req.remoteAddr.clone(),
      headers: headers,
      params: {},
      query: parsedUrl.query,
      rawBody: rawBody,
      body: null,
    }),
  });

  const events = new Channel<i64>(16);
  const resState: __expressResState = shared({
    reply: new Lock<__expressReply>({
      status: 200,
      names: [],
      values: [],
      body: [],
      ended: false,
    }),
    events: events.clone(),
  });

  const layers = stack.layers.update((ls) => {
    let copy: __expressLayer[] = [];
    for (const l of ls) {
      const one: __expressLayer = {
        isMiddleware: l.isMiddleware,
        method: l.method.clone(),
        prefix: l.prefix.clone(),
        pattern: l.pattern.clone(),
        handler: l.handler.clone(),
      };
      copy.push(one);
    }
    return copy;
  });

  const fullPath = parsedUrl.path.clone();
  const fullUrl = parsedUrl.url.clone();
  const search = parsedUrl.search.clone();
  const method = req.method.clone();
  const segments = __expressSplitPath(fullPath);

  const eReq = new ExpressRequest(reqState.clone());
  const eRes = new ExpressResponse(resState.clone());

  for (let i: usize = 0; i < layers.length; i++) {
    if (eRes.headersSent) break;
    const isMiddleware = layers[i].isMiddleware;
    const layerMethod = layers[i].method.clone();
    const layerPrefix = layers[i].prefix.clone();
    const layerPattern = layers[i].pattern.clone();
    const layerHandler = layers[i].handler.clone();

    let matched = false;
    let params: Record<string, string> = {};
    let mountPrefix = "";
    let subPath = fullPath.clone();

    if (isMiddleware) {
      const m = __expressMatchPrefix(layerPrefix, fullPath);
      if (m !== null) {
        matched = true;
        mountPrefix = layerPrefix.clone();
        subPath = m;
      }
    } else {
      const methodOk =
        layerMethod === "" ||
        layerMethod === method ||
        (method === "HEAD" && layerMethod === "GET");
      if (methodOk) {
        const m = __expressMatchRoute(layerPattern, segments);
        if (m !== null) {
          matched = true;
          params = m;
        }
      }
    }

    if (!matched) continue;

    reqState.data.update((d) => {
      d.baseUrl = mountPrefix.clone();
      d.path = subPath.clone();
      d.url = subPath.clone() + search.clone();
      d.params = params.clone();
    });

    const step = (i as i64) + 1;
    const fired = shared({ once: new Atomic(0) });
    const ev = events.clone();
    const next: NextFunction = () => {
      if (fired.once.add(1) === 0) {
        ev.trySend(step);
      }
    };

    layerHandler(eReq.clone(), eRes.clone(), next);

    while (true) {
      if (eRes.headersSent) break;
      const msg = await events.receive();
      if (msg === null || msg === 0) break;
      if (msg === step) break;
    }

    if (eRes.headersSent) break;

    reqState.data.update((d) => {
      d.baseUrl = "";
      d.path = fullPath.clone();
      d.url = fullUrl.clone();
      d.params = {};
    });
  }

  return resState.reply.update((r): Response => {
    if (!r.ended) {
      return new Response("Cannot " + method + " " + fullPath + "\n", {
        status: 404,
      });
    }
    let out = new Headers();
    for (let i: usize = 0; i < r.names.length; i++) {
      for (const v of r.values[i]) {
        out.append(r.names[i].clone(), v.clone());
      }
    }
    const body: u8[] = method === "HEAD" ? [] : r.body.clone();
    return new Response(body, { status: r.status, headers: out });
  });
}

function __expressParseUrl(
  rawUrl: string,
  fallbackPath: string,
): { path: string; search: string; url: string; query: Record<string, string> } {
  const scheme = rawUrl.indexOf("://");
  let pathAndQuery = fallbackPath;
  if (scheme >= 0) {
    const slash = rawUrl.indexOf("/", scheme + 3);
    pathAndQuery = slash < 0 ? "/" : rawUrl.slice(slash);
  } else if (rawUrl.startsWith("/")) {
    pathAndQuery = rawUrl;
  }
  const qmark = pathAndQuery.indexOf("?");
  const path = qmark < 0 ? pathAndQuery : pathAndQuery.slice(0, qmark);
  const search = qmark < 0 ? "" : pathAndQuery.slice(qmark);
  let query: Record<string, string> = {};
  if (search.length > 1) {
    const params = new URLSearchParams(search.slice(1));
    for (const [k, v] of params.entries()) {
      query[k] = v;
    }
  }
  return {
    path: path === "" ? "/" : path,
    search: search,
    url: (path === "" ? "/" : path) + search,
    query: query,
  };
}

function __expressNormPrefix(prefix: string): string {
  if (prefix === "" || prefix === "/") return "";
  let p = prefix.startsWith("/") ? prefix : "/" + prefix;
  while (p.length > 1 && p.endsWith("/")) {
    p = p.slice(0, (p.length as i64) - 1);
  }
  return p === "/" ? "" : p;
}

function __expressJoinPrefix(a: string, b: string): string {
  const na = __expressNormPrefix(a);
  const nb = __expressNormPrefix(b);
  if (na === "") return nb;
  if (nb === "") return na;
  return na + nb;
}

function __expressSplitPath(path: string): string[] {
  let p = path.startsWith("/") ? path : "/" + path;
  if (p.length > 1 && p.endsWith("/")) {
    p = p.slice(0, (p.length as i64) - 1);
  }
  return p.split("/");
}

function __expressJoinPattern(prefix: string, pattern: string[]): string[] {
  const np = __expressNormPrefix(prefix);
  if (np === "") return pattern.clone();
  const base = np.split("/");
  if (pattern.length === 2 && pattern[1] === "") return base;
  return base.concat(pattern.slice(1));
}

function __expressMatchPrefix(prefix: string, path: string): string | null {
  if (prefix === "") return path.clone();
  if (path === prefix) return "/";
  if (path.startsWith(prefix + "/")) {
    const rest = path.slice(prefix.length as i64);
    return rest === "" ? "/" : rest;
  }
  return null;
}

function __expressMatchRoute(
  pattern: Ref<string[]>,
  have: Ref<string[]>,
): Record<string, string> | null {
  const wildcard = pattern.length > 1 && pattern[pattern.length - 1] === "*";
  if (!wildcard && pattern.length !== have.length) return null;
  if (wildcard && have.length < pattern.length - 1) return null;
  const limit = wildcard ? pattern.length - 1 : pattern.length;
  let params: Record<string, string> = {};
  for (let i: usize = 0; i < limit; i++) {
    const seg = pattern[i];
    const got = have[i];
    if (seg.startsWith(":")) {
      if (got === "") return null;
      const name = seg.slice(1);
      try {
        params[name] = decodeURIComponent(got);
      } catch (_e) {
        return null;
      }
    } else if (seg !== got) {
      return null;
    }
  }
  return params;
}

function __expressHasHeader(
  r: Ref<__expressReply>,
  lowerName: string,
): boolean {
  for (let i: usize = 0; i < r.names.length; i++) {
    if (r.names[i].toLowerCase() === lowerName) return true;
  }
  return false;
}

function __expressValidHeaderName(name: string): boolean {
  if (name.length === 0) return false;
  for (let i: usize = 0; i < name.length; i++) {
    const c = name.charCodeAt(i);
    if (c <= 0x20 || c >= 0x7f || c === 0x3a) return false;
  }
  return true;
}

function __expressSanitizeHeaderValue(value: string): string {
  return value
    .replaceAll("\r", "")
    .replaceAll("\n", "")
    .replaceAll("\0", "");
}

function __expressSetHeader(
  r: Mut<__expressReply>,
  name: string,
  values: string[],
): void {
  if (!__expressValidHeaderName(name)) return;
  let clean: string[] = [];
  for (const v of values) clean.push(__expressSanitizeHeaderValue(v));
  const key = name.toLowerCase();
  for (let i: usize = 0; i < r.names.length; i++) {
    if (r.names[i].toLowerCase() === key) {
      r.names[i] = name;
      r.values[i] = clean;
      return;
    }
  }
  r.names.push(name);
  r.values.push(clean);
}

function __expressContentType(input: string): string {
  const low = input.toLowerCase();
  if (low === "json") return "application/json; charset=utf-8";
  if (low === "html") return "text/html; charset=utf-8";
  if (low === "text" || low === "txt") return "text/plain; charset=utf-8";
  if (low === "bin" || low === "binary") return "application/octet-stream";
  if (low === "xml") return "application/xml; charset=utf-8";
  return input;
}

function __expressStatusText(code: i64): string {
  switch (code) {
    case 200:
      return "OK";
    case 201:
      return "Created";
    case 202:
      return "Accepted";
    case 204:
      return "No Content";
    case 301:
      return "Moved Permanently";
    case 302:
      return "Found";
    case 304:
      return "Not Modified";
    case 400:
      return "Bad Request";
    case 401:
      return "Unauthorized";
    case 403:
      return "Forbidden";
    case 404:
      return "Not Found";
    case 405:
      return "Method Not Allowed";
    case 409:
      return "Conflict";
    case 415:
      return "Unsupported Media Type";
    case 422:
      return "Unprocessable Entity";
    case 429:
      return "Too Many Requests";
    case 500:
      return "Internal Server Error";
    case 502:
      return "Bad Gateway";
    case 503:
      return "Service Unavailable";
    default:
      return String(code);
  }
}
