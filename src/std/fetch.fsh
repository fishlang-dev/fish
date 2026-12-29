const __FETCH_MAX_RESPONSE_BYTES: i64 = 104857600;

// Fetches a URL over HTTP/1.1, or HTTPS, as the Fetch API does, keeping HTTP/1.1 connections alive
// for the next request to the same origin unless init says keepalive: false, and speaking HTTP/2
// when an https: server's ALPN picks it: a
// 4xx or 5xx is a response, not an error, and a redirect is followed unless redirect says otherwise.
async function fetch(
  input: string | Request | URL,
  init?: RequestInit | Request,
): Promise<Response> throws IoError | AbortError {
  let unix: string | null = null;
  let ca = "";
  let keep = true;
  let jar: CookieJar | null = null;
  let maxBytes: i64 = __FETCH_MAX_RESPONSE_BYTES;
  // A Request given as init has none of the options that are fetch's own.
  if (init instanceof Request) {
    if (init.__spent())
      throw new IoError(
        "can't fetch: the body of the Request given has been read or taken, so it can't be sent; clone the request first",
      );
  } else if (init !== null) {
    unix = init.unix;
    ca = __fetchTls(init);
    keep = init.keepalive !== false;
    if (init.cookieJar !== null) jar = init.cookieJar!.clone();
    if (init.maxResponseBytes !== null) {
      const given = init.maxResponseBytes!;
      if (given < 0)
        throw new IoError(
          "can't fetch: maxResponseBytes must be 0 or positive, not " +
            String(given),
        );
      maxBytes = given;
    }
  }
  let req = __urlFetchRequest(input, init);
  const active = __httpRequestSignal();
  if (active !== null) req.signal = AbortSignal.any([req.signal, active]);
  if (!req.__streaming()) await req.__drain();
  const taping = __fetchTapeMode();
  if (taping === 1) return __fetchReplay(req.method.clone(), req.url.clone());
  const method = req.method.clone();
  const asked = req.url.clone();
  const to = __urlFetchAddress(req.url);
  let traced = __traceFetch(
    req.method.clone(),
    to.url.clone(),
    to.host.clone(),
    to.port,
  );
  const parent = __traceHeader(traced);
  if (parent.length > 0) req.headers.set("traceparent", parent);
  if (!req.headers.has("accept-encoding"))
    req.headers.set("accept-encoding", __fetchCodings());
  try {
    let res = await __fetchFollow(req, unix, ca, keep, jar, maxBytes);
    res.type = "basic";
    __fetchDecode(res, maxBytes);
    if (taping === 2) {
      if (res.__streamed()) {
        const whole = await res.bytes();
        res.__setBody(whole);
      }
      __fetchRecord(method, asked, res);
    }
    __traceFetched(traced, res.status);
    return res;
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

// One exchange a cassette holds: the request's method and URL, the URL the response came from,
// and the response, its body as text or, when it isn't UTF-8, as base64. Request headers and
// bodies are never kept.
type __FetchExchange = {
  method: string;
  url: string;
  final: string;
  status: i64;
  statusText: string;
  headers: string[][];
  body: string;
  base64: boolean;
};

// What a cassette scrubs before keeping an exchange: secret values wherever they appear, and the
// values of the response headers and URL query parameters named, in lowercase.
type __FetchScrub = { secrets: string[]; headers: string[]; params: string[] };

// The cassette std:cassette put in: recording, or replaying the exchanges it read, each at most
// once and in order.
type __FetchTape = {
  path: string;
  recording: boolean;
  exchanges: __FetchExchange[];
  played: boolean[];
  scrub: __FetchScrub;
};

// At most one cassette, lazy as the connection pool is.
const __fetchTapes = lazy(() => new Lock<__FetchTape[]>([]));

// Puts a cassette in, or gives false when one already is.
function __fetchTapeStart(tape: __FetchTape): boolean {
  return __fetchTapes.update((t): boolean => {
    if (t.length > 0) return false;
    t.push(tape);
    return true;
  });
}

// Takes the cassette out, or gives null when none is in.
function __fetchTapeStop(): __FetchTape | null {
  return __fetchTapes.update((t) => t.pop());
}

// 0 with no cassette in, 1 replaying one, 2 recording one.
function __fetchTapeMode(): i64 {
  return __fetchTapes.update((t): i64 =>
    t.length === 0 ? 0 : t[0].recording ? 2 : 1,
  );
}

// The first exchange not yet replayed with the request's method and scrubbed URL, as a Response.
// The error names the scrubbed URL, so a secret in it isn't printed either.
function __fetchReplay(method: string, url: string): Response throws IoError {
  const found = __fetchTapes.update((t): __FetchExchange | string => {
    if (t.length === 0)
      return "can't fetch '" + url + "': its cassette was taken out";
    const key = __fetchScrubbedUrl(t[0].scrub, url);
    for (let i: usize = 0; i < t[0].exchanges.length; i++) {
      if (
        !t[0].played[i] &&
        t[0].exchanges[i].method === method &&
        t[0].exchanges[i].url === key
      ) {
        t[0].played[i] = true;
        return t[0].exchanges[i].clone();
      }
    }
    return (
      "can't fetch '" +
      key +
      "': the cassette '" +
      t[0].path +
      "' has no recorded " +
      method +
      " of it left to replay; delete the cassette to record it again"
    );
  });
  if (typeof found === "string") throw new IoError(found);
  let headers = new Headers();
  for (const pair of found.headers)
    if (pair.length === 2) headers.append(pair[0], pair[1]);
  let bytes: u8[] = [];
  if (found.base64) {
    try {
      bytes = u8.fromBase64(found.body);
    } catch (e) {
      throw new IoError(
        "can't replay " +
          method +
          " '" +
          found.url +
          "': its recorded body isn't valid base64",
      );
    }
  } else bytes = new TextEncoder().encode(found.body);
  let res = new Response(bytes, {
    status: found.status,
    statusText: found.statusText,
    headers,
  });
  res.url = found.final.clone();
  res.redirected = found.final !== found.url;
  res.type = "basic";
  return res;
}

// Keeps a response fetch gave, scrubbed, in the cassette being recorded.
function __fetchRecord(method: string, url: string, res: Ref<Response>): void {
  const scrub = __fetchTapes.update((t): __FetchScrub | null =>
    t.length === 0
      ? null
      : {
          secrets: t[0].scrub.secrets.clone(),
          headers: t[0].scrub.headers.clone(),
          params: t[0].scrub.params.clone(),
        },
  );
  if (scrub === null) return;
  let headers: string[][] = [];
  for (const [name, value] of res.headers.entries())
    headers.push([
      name,
      scrub.headers.includes(name)
        ? "[scrubbed]"
        : __fetchScrubbed(scrub, value),
    ]);
  const bytes = res.__bytes();
  const text = new TextDecoder().decode(bytes);
  const back = new TextEncoder().encode(text);
  let utf8 = back.length === bytes.length;
  for (let i: usize = 0; utf8 && i < back.length; i++)
    utf8 = back[i] === bytes[i];
  const one: __FetchExchange = {
    method: method,
    url: __fetchScrubbedUrl(scrub, url),
    final: __fetchScrubbedUrl(scrub, res.url.clone()),
    status: res.status,
    statusText: __fetchScrubbed(scrub, res.statusText.clone()),
    headers: headers,
    body: utf8 ? __fetchScrubbed(scrub, text) : bytes.toBase64(),
    base64: !utf8,
  };
  __fetchTapes.update((t) => {
    if (t.length === 0) return;
    t[0].exchanges.push(one);
    t[0].played.push(true);
  });
}

// Text with every secret replaced by [scrubbed].
function __fetchScrubbed(scrub: Ref<__FetchScrub>, text: string): string {
  let out = text;
  for (const secret of scrub.secrets)
    if (secret.length > 0) out = out.replaceAll(secret, "[scrubbed]");
  return out;
}

// A URL scrubbed: the values of the query parameters named, then every secret.
function __fetchScrubbedUrl(scrub: Ref<__FetchScrub>, url: string): string {
  const at = url.indexOf("?");
  if (at < 0) return __fetchScrubbed(scrub, url);
  let parts: string[] = [];
  for (const pair of url.slice(at + 1).split("&")) {
    const eq = pair.indexOf("=");
    const name = (eq < 0 ? pair : pair.slice(0, eq)).toLowerCase();
    parts.push(
      eq >= 0 && scrub.params.includes(name)
        ? pair.slice(0, eq + 1) + "[scrubbed]"
        : pair,
    );
  }
  return __fetchScrubbed(scrub, url.slice(0, at + 1) + parts.join("&"));
}

// What a typed router client's method throws: the status a request was answered with and the text
// it came with, or status 0 and why when no answer came or it wasn't the JSON its type reads.
class ClientError extends Error {
  status: i64;
  body: string;
  constructor(status: i64, body: string) {
    super(
      status === 0
        ? body
        : "request failed with " + String(status) + ": " + body,
    );
    this.name = "ClientError";
    this.status = status;
    this.body = body;
  }
}

// A typed router client's request: `path` below `base`, with a JSON body when there is one,
// answered ok or thrown as a ClientError.
async function __routerClientSend(
  base: string,
  method: string,
  path: string,
  body: string | null,
): Promise<Response> throws ClientError {
  let headers = new Headers();
  if (body !== null) headers.set("content-type", "application/json");
  const init: RequestInit =
    body === null ? { method, headers } : { method, headers, body };
  let res: Response;
  try {
    res = await fetch(
      (base.endsWith("/") ? base.slice(0, -1) : base) + path,
      init,
    );
  } catch (e) {
    throw new ClientError(0, e.message);
  }
  if (!res.ok) {
    const text = await res.text();
    throw new ClientError(res.status, text);
  }
  return res;
}

// Aborts a linked service call's request when its caller stops waiting before the answer came, as
// serve aborts a request's signal when its client hangs up.
class __RouterServiceGuard {
  controller: AbortController;
  answered: boolean = false;

  constructor(controller: AbortController) {
    this.controller = controller;
  }

  [Symbol.dispose](this: Mut<this>) {
    if (!this.answered) this.controller.abort();
  }
}

async function __routerServiceRun(
  handler: ServeHandler,
  req: Request,
): Promise<Response> {
  const res = await handler(req);
  return res;
}

// The service's router answering in process, on a task of its own as serve runs a handler: a
// caller that stops waiting leaves it running with its request's signal aborted, and a panic in it
// is the bare 500 serve answers with.
async function __routerServiceLinked(
  handler: ServeHandler,
  req: Request,
  controller: AbortController,
): Promise<Response> {
  let guard = new __RouterServiceGuard(controller);
  const running = spawn(__routerServiceRun(handler, req));
  let res: Response;
  try {
    res = await running.join();
  } catch (_e) {
    res = new Response("", { status: 500 });
  }
  guard.answered = true;
  return res;
}

// A service client's request: to the router linked into this binary when there is one, else over
// HTTP below `base`, answered ok or thrown as a ClientError the same way.
async function __routerServiceCall(
  linked: Ref<ServeHandler | undefined>,
  base: string,
  method: string,
  path: string,
  body: string | null,
): Promise<Response> throws ClientError {
  if (linked === undefined) {
    const sent = await __routerClientSend(base, method, path, body);
    return sent;
  }
  let headers = new Headers();
  if (body !== null) headers.set("content-type", "application/json");
  const controller = new AbortController();
  const signal = controller.signal.clone();
  const init: RequestInit =
    body === null
      ? { method, headers, signal }
      : { method, headers, body, signal };
  const res = await __routerServiceLinked(
    linked.clone(),
    new Request("http://localhost" + path, init),
    controller,
  );
  if (!res.ok) {
    const text = await res.text();
    throw new ClientError(res.status, text);
  }
  return res;
}

async function __routerServiceTimer(
  ms: i64,
): Promise<Response> throws ClientError {
  await sleep(ms);
  throw new ClientError(0, "no answer came within " + String(ms) + " ms");
}

// A service client's request given up after `timeout` milliseconds when that is above 0, the same
// timer raced whichever way the service is reached.
async function __routerServiceSend(
  linked: Ref<ServeHandler | undefined>,
  base: string,
  timeout: i64,
  method: string,
  path: string,
  body: string | null,
): Promise<Response> throws ClientError {
  if (timeout <= 0) {
    const res = await __routerServiceCall(linked, base, method, path, body);
    return res;
  }
  const res = await Promise.race([
    __routerServiceCall(linked, base, method, path, body),
    __routerServiceTimer(timeout),
  ]);
  return res;
}

// A path parameter as one segment, as encodeURIComponent writes it.
function __routerClientSegment(value: string): string {
  return __urlEncoded(value, "component");
}

// fetch's exchanges for a request whose body is whole: one, and one more for each redirect
// followed, at most 20 as the Fetch standard allows. As it says, a 301 or 302 to a POST and a 303
// to anything but GET or HEAD turn into a GET without the body or the headers describing it, and
// a redirect to another origin drops the credentials, Authorization, Cookie and
// Proxy-Authorization, as undici does. A cookie jar adds the cookies matching each URL to the
// request, after any it has, and keeps those each response sets.
async function __fetchFollow(
  first: Request,
  unix: string | null,
  ca: string,
  keep: boolean,
  jar: CookieJar | null,
  maxBytes: i64,
): Promise<Response> throws IoError | AbortError {
  let req = first;
  const url = req.url.clone();
  // A streamed body is read as it is sent, so only a 303, which drops it, can be followed.
  const streamed = req.__streaming();
  let hops = 0;
  while (true) {
    const to = __urlFetchAddress(req.url.clone());
    const origin =
      (to.secure ? "https " : "http ") + to.host + " " + String(to.port);
    const proxy =
      unix === null ? __fetchProxy(to.secure, to.host.clone(), to.port) : null;
    let one = req.__sharing();
    if (proxy !== null && !to.secure && proxy.auth.length > 0)
      one.headers.set("proxy-authorization", proxy.auth.clone());
    if (jar !== null) {
      const kept = jar.getCookieString(to.url.clone());
      const own = one.headers.get("cookie");
      if (kept.length > 0)
        one.headers.set("cookie", own === null ? kept : own + "; " + kept);
    }
    let res = await __fetchOver(one, to, unix, ca, keep, proxy, maxBytes);
    if (jar !== null)
      for (const line of res.headers.getSetCookie())
        jar.setCookie(line, res.url.clone());
    res.redirected = hops > 0;
    const location = res.headers.get("location");
    if (location === null) return res;
    const status = res.status;
    if (
      req.redirect === "manual" ||
      (status !== 301 &&
        status !== 302 &&
        status !== 303 &&
        status !== 307 &&
        status !== 308)
    )
      return res;
    if (req.redirect === "error")
      throw new IoError(
        "can't fetch '" +
          url +
          "': it redirected with a " +
          String(status) +
          ', and redirect is "error"',
      );
    if (hops >= 20)
      throw new IoError(
        "can't fetch '" + url + "': it redirected more than 20 times",
      );
    if (streamed && status !== 303)
      throw new IoError(
        "can't fetch '" +
          url +
          "': it redirected with a " +
          String(status) +
          ", and its streamed body can't be sent again",
      );
    hops++;
    let next = "";
    try {
      next = new URL(location, res.url).href;
    } catch (e) {
      throw new IoError(
        "can't fetch '" +
          url +
          "': it redirected to '" +
          location +
          "', which isn't a valid URL",
      );
    }
    const there = __urlFetchAddress(next.clone());
    if (
      origin !==
      (there.secure ? "https " : "http ") +
        there.host +
        " " +
        String(there.port)
    ) {
      for (const name of ["authorization", "cookie", "proxy-authorization"])
        req.headers.delete(name);
    }
    if (
      ((status === 301 || status === 302) && req.method === "POST") ||
      (status === 303 &&
        (streamed || (req.method !== "GET" && req.method !== "HEAD")))
    ) {
      req.method = "GET";
      req.__setBody("");
      for (const name of [
        "content-encoding",
        "content-language",
        "content-location",
        "content-type",
      ])
        req.headers.delete(name);
    }
    req.url = next;
  }
}

// fetch's exchange, once its request is whole and its URL read.
async function __fetchOver(
  req: Request,
  to: {
    host: string;
    port: i64;
    secure: boolean;
    authority: string;
    path: string;
    url: string;
  },
  unix: string | null,
  ca: string,
  keep: boolean,
  proxy: __fetchProxied | null,
  maxBytes: i64,
): Promise<Response> throws IoError | AbortError {
  const signal = req.signal.clone();
  const streaming = req.__streaming();
  // A request through a proxy names the whole URL, unless it goes through a CONNECT tunnel.
  const sent = Http1.requestBytes(
    req,
    to.authority,
    proxy !== null && !to.secure ? to.url.clone() : to.path.clone(),
    keep,
    streaming,
  );
  const via = proxy !== null ? proxy.host + " " + String(proxy.port) : "";
  const key =
    (to.secure ? "https " : "http ") +
    to.authority +
    " " +
    (unix ?? "") +
    " " +
    ca +
    " " +
    via;
  // A streamed body is read as it is sent, so it can't be sent again: it never goes over a kept
  // connection, whose failure would have it retried, and takes a new one.
  if (keep && !streaming) {
    const reused = await __fetchReused(
      key.clone(),
      sent.clone(),
      req.method.clone(),
      signal.clone(),
      to.url.clone(),
      maxBytes,
    );
    if (reused !== null) return reused;
  }
  let conn: TcpStream;
  if (unix !== null) conn = await TcpStream.unix(unix, signal.clone());
  else if (proxy !== null)
    conn = await __fetchThrough(
      proxy,
      to.secure,
      to.host.clone(),
      to.port,
      signal.clone(),
    );
  else conn = await TcpStream.connect(to.host, to.port, signal.clone());
  if (to.secure) {
    const chosen = await __tlsClientOffering(
      conn,
      to.host,
      ca,
      "h2,http/1.1",
      signal.clone(),
    );
    if (chosen === "h2") {
      // ponytail: HTTP/2 sends a streamed body once it has all of it; DATA frames as the stream
      // gives chunks would need Http2.exchange to take a stream.
      if (streaming) {
        await req.__drain();
        __fetchWhole(req.__origin());
      }
      const reply = await Http2.exchange(
        conn,
        "https",
        req.method,
        to.authority,
        to.path,
        req.headers,
        req.__bytes(),
        signal.clone(),
        maxBytes,
      );
      let body = reply.body;
      if (req.method === "HEAD") body = [];
      let res = new Response(body, {
        status: reply.status,
        headers: reply.headers,
      });
      res.url = to.url;
      return res;
    }
  }
  await conn.write(sent, signal.clone());
  if (streaming) {
    const body = req.body;
    if (body !== null) await __fetchChunked(conn, body, signal);
  }
  let res = await __fetchReceive(
    conn,
    req.method === "HEAD",
    signal,
    [],
    maxBytes,
    keep ? key : "",
  );
  res.url = to.url;
  return res;
}

// fetch's idle HTTP/1.1 connections, oldest first, each under its origin's key: scheme,
// authority, unix socket path and CA. Lazy, since a top-level const is otherwise computed while
// compiling, and a connection can't be.
type __fetchIdle = { key: string; conn: TcpStream; since: i64 };
const __fetchPool = lazy(() => new Lock<__fetchIdle[]>([]));

// A response over a connection an earlier fetch kept alive, or null when the request should go on a
// new one: none is open, or the one tried closed before any answer. A server may close an idle
// connection as the request goes out, but it may also have acted on the request first, so only a
// method RFC 9110 calls idempotent is sent again; any other throws.
async function __fetchReused(
  key: string,
  sent: u8[],
  method: string,
  signal: AbortSignal,
  url: string,
  maxBytes: i64,
): Promise<Response | null> throws IoError | AbortError {
  const conn = __fetchKept(key.clone());
  if (conn === null) return null;
  const again = ["GET", "HEAD", "OPTIONS", "TRACE", "PUT", "DELETE"].includes(
    method,
  );
  let start: u8[] = [];
  try {
    await conn.write(sent, signal.clone());
    start = await Http1.more(conn, signal, "the response's headers ended");
  } catch (e) {
    if (
      again &&
      e instanceof IoError &&
      (e.code === "ECONNRESET" ||
        e.code === "EPIPE" ||
        e.message.startsWith("the connection closed before"))
    )
      return null;
    throw e;
  }
  const head = method === "HEAD";
  let res = await __fetchReceive(conn, head, signal, start, maxBytes, key);
  res.url = url;
  return res;
}

// Whether Content-Encoding names a coding fetch decodes, so the body must be buffered and decoded.
function __fetchHasEncoding(headers: Ref<Headers>): boolean {
  const named = headers.get("content-encoding");
  if (named === null) return false;
  for (const part of named.split(",")) {
    const coding = part.trim().toLowerCase();
    if (
      coding === "gzip" ||
      coding === "x-gzip" ||
      coding === "deflate" ||
      coding === "br"
    )
      return true;
  }
  return false;
}

// Reads an HTTP/1.x response for fetch: headers first, then either buffers small/compressed
// bodies (bounded by maxBytes) or streams chunked, close-delimited, and multi-read bodies on
// demand so endless responses never grow in memory and stop when cancelled.
async function __fetchReceive(
  conn: TcpStream,
  head: boolean,
  signal: AbortSignal,
  start: u8[],
  maxBytes: i64,
  keepKey: string,
): Promise<Response> throws IoError | AbortError {
  const h = await Http1.receiveHead(conn, signal.clone(), start);
  const headers = h.headers;
  const status = h.status;
  const coding = headers.get("transfer-encoding");
  const chunked = coding !== null && Http1.hasToken(coding, "chunked");
  const bodiless = head || status < 200 || status === 204 || status === 304;
  if (bodiless) {
    let res = new Response([], {
      status: status,
      statusText: h.statusText,
      headers: headers,
    });
    if (keepKey.length > 0) __fetchKeep(keepKey, conn, res, h.old, head);
    return res;
  }
  if (__fetchHasEncoding(headers)) {
    let body: u8[] = [];
    if (chunked) {
      body = await Http1.chunked(conn, h.rest, signal, maxBytes);
    } else if (coding === null && headers.has("content-length")) {
      const length = Http1.contentLength(headers);
      if (length < 0)
        throw new IoError("the response's Content-Length isn't a number");
      if (maxBytes > 0 && length > maxBytes)
        throw new IoError(
          "the response's body is over " + String(maxBytes) + " bytes",
        );
      let buffer = h.rest;
      while ((buffer.length as i64) < length) {
        const got = await Http1.more(conn, signal, "the response's body ended");
        for (const b of got) buffer.push(b);
      }
      body = buffer;
      body.splice(length);
    } else {
      body = h.rest;
      if (maxBytes > 0 && (body.length as i64) > maxBytes)
        throw new IoError(
          "the response's body is over " + String(maxBytes) + " bytes",
        );
      while (true) {
        const got = await conn.read(16384, signal.clone());
        if (got.length === 0) break;
        if (maxBytes > 0 && ((body.length + got.length) as i64) > maxBytes)
          throw new IoError(
            "the response's body is over " + String(maxBytes) + " bytes",
          );
        for (const b of got) body.push(b);
      }
    }
    let res = new Response(body, {
      status: status,
      statusText: h.statusText,
      headers: headers,
    });
    if (keepKey.length > 0) __fetchKeep(keepKey, conn, res, h.old, head);
    return res;
  }
  if (!chunked && coding === null && headers.has("content-length")) {
    const length = Http1.contentLength(headers);
    if (length < 0)
      throw new IoError("the response's Content-Length isn't a number");
    if (maxBytes > 0 && length > maxBytes)
      throw new IoError(
        "the response's body is over " + String(maxBytes) + " bytes",
      );
    if ((h.rest.length as i64) >= length) {
      let body = h.rest;
      body.splice(length);
      let res = new Response(body, {
        status: status,
        statusText: h.statusText,
        headers: headers,
      });
      if (keepKey.length > 0) __fetchKeep(keepKey, conn, res, h.old, head);
      return res;
    }
    const failure = __streamCell();
    const stream = ReadableStream.__of(
      __fetchLengthBody(
        conn,
        h.rest,
        length,
        signal,
        keepKey,
        status,
        headers.clone(),
        h.old,
        head,
        failure.clone(),
      ),
      { failed: [failure], ready: false },
    );
    let res = new Response(stream, {
      status: status,
      statusText: h.statusText,
      headers: headers,
    });
    res.__setMaxBytes(maxBytes);
    return res;
  }
  const failure = __streamCell();
  const stream = chunked
    ? ReadableStream.__of(
        __fetchChunkedBody(
          conn,
          h.rest,
          signal,
          keepKey,
          status,
          headers.clone(),
          h.old,
          head,
          failure.clone(),
        ),
        { failed: [failure], ready: false },
      )
    : ReadableStream.__of(
        __fetchEofBody(conn, h.rest, signal, failure.clone()),
        { failed: [failure], ready: false },
      );
  let res = new Response(stream, {
    status: status,
    statusText: h.statusText,
    headers: headers,
  });
  res.__setMaxBytes(maxBytes);
  return res;
}

async function* __fetchLengthBody(
  conn: TcpStream,
  start: u8[],
  length: i64,
  signal: AbortSignal,
  keepKey: string,
  status: i64,
  headers: Headers,
  old: boolean,
  head: boolean,
  failure: shared<{ failed: Lock<string[]> }>,
): AsyncGenerator<u8[]> {
  let left = length;
  if (start.length > 0) {
    let first = start;
    if ((first.length as i64) > left) first.splice(left);
    left -= first.length as i64;
    if (first.length > 0) yield first;
  }
  try {
    while (left > 0) {
      const got = await Http1.more(
        conn,
        signal,
        "the response's body ended",
      );
      let piece = got;
      if ((piece.length as i64) > left) piece.splice(left);
      left -= piece.length as i64;
      if (piece.length > 0) yield piece;
    }
    if (keepKey.length > 0)
      __fetchKeepHeaders(keepKey, conn, status, headers, old, head);
  } catch (e) {
    failure.failed.update((s) => s.push(e.message));
  }
}

async function* __fetchChunkedBody(
  conn: TcpStream,
  start: u8[],
  signal: AbortSignal,
  keepKey: string,
  status: i64,
  headers: Headers,
  old: boolean,
  head: boolean,
  failure: shared<{ failed: Lock<string[]> }>,
): AsyncGenerator<u8[]> {
  let buffer = start;
  let at: i64 = 0;
  try {
    while (true) {
      let line = Http1.lineEnd(buffer, at);
      while (line < 0) {
        if ((buffer.length as i64) - at > 1024)
          throw new IoError("the response's chunk size line is over 1 KiB");
        const from = (buffer.length as i64) - 1;
        const got = await Http1.more(
          conn,
          signal,
          "the response's chunked body ended",
        );
        for (const b of got) buffer.push(b);
        line = Http1.lineEnd(buffer, from < at ? at : from);
      }
      if (line - at > 1024)
        throw new IoError("the response's chunk size line is over 1 KiB");
      let sizeText = new TextDecoder().decode(Http1.take(buffer, at, line));
      const ext = sizeText.indexOf(";");
      if (ext >= 0) sizeText = sizeText.slice(0, ext);
      const size = Http1.hex(sizeText.trim());
      if (size < 0)
        throw new IoError(
          "the response's chunk size '" +
            sizeText +
            "' isn't a hexadecimal number",
        );
      at = line + 2;
      if (size === 0) {
        await Http1.trailers(conn, buffer, at, signal);
        if (keepKey.length > 0)
          __fetchKeepHeaders(keepKey, conn, status, headers, old, head);
        return;
      }
      let remaining = size;
      while (remaining > 0) {
        const avail = (buffer.length as i64) - at;
        if (avail > 0) {
          const take = avail < remaining ? avail : remaining;
          const piece = Http1.take(buffer, at, at + take);
          at += take;
          remaining -= take;
          if (at > 65536 && at === (buffer.length as i64)) {
            buffer = [];
            at = 0;
          }
          yield piece;
        } else {
          buffer = await Http1.more(
            conn,
            signal,
            "the response's chunked body ended",
          );
          at = 0;
        }
      }
      while ((buffer.length as i64) < at + 2) {
        const got = await Http1.more(
          conn,
          signal,
          "the response's chunked body ended",
        );
        for (const b of got) buffer.push(b);
      }
      if (buffer[at as usize] !== 13 || buffer[(at + 1) as usize] !== 10)
        throw new IoError(
          "the response's chunk of " +
            String(size) +
            " bytes isn't followed by CR LF",
        );
      at += 2;
      if (at > 65536) {
        buffer = buffer.splice(at);
        at = 0;
      }
    }
  } catch (e) {
    failure.failed.update((s) => s.push(e.message));
  }
}

async function* __fetchEofBody(
  conn: TcpStream,
  start: u8[],
  signal: AbortSignal,
  failure: shared<{ failed: Lock<string[]> }>,
): AsyncGenerator<u8[]> {
  if (start.length > 0) yield start;
  try {
    while (true) {
      const got = await conn.read(16384, signal.clone());
      if (got.length === 0) return;
      yield got;
    }
  } catch (e) {
    failure.failed.update((s) => s.push(e.message));
  }
}

// The newest idle connection kept for key that is still open, or null.
function __fetchKept(key: string): TcpStream | null {
  while (true) {
    const conn = __fetchTake(key.clone());
    if (conn === null) return null;
    if (__fetchQuiet(conn)) return conn;
  }
}

// Takes the newest idle connection kept for key out of the pool, closing on the way those idle
// for 4 seconds, undici's default, under the 5 servers commonly wait before closing one.
function __fetchTake(key: string): TcpStream | null {
  const now = nowMs();
  return __fetchPool.update((idle): TcpStream | null => {
    while (idle.length > 0 && now - idle[0].since >= 4000) idle.splice(0, 1);
    for (let i = (idle.length as i64) - 1; i >= 0; i--) {
      if (idle[i as usize].key === key) {
        let taken = idle.splice(i, 1);
        const one = taken.pop();
        if (one !== null) return one.conn;
      }
    }
    return null;
  });
}

// Whether a kept connection is open with nothing waiting on it, checked without blocking.
function __fetchQuiet(conn: Ref<TcpStream>): boolean {
  return conn.isQuiet();
}

// Keeps conn for the next fetch to key when its response leaves it reusable: framed by its length
// or chunks, or with no body, and not ending with Connection: close, or Proxy-Connection: close
// from an older proxy. An HTTP/1.0 server closes after its answer unless that says keep-alive, and
// chunks, which 1.0 doesn't have, leave its framing in doubt. An origin keeps at most 8 idle
// connections and the pool 64, the oldest closed first.
function __fetchKeep(
  key: string,
  conn: TcpStream,
  res: Ref<Response>,
  old: boolean,
  head: boolean,
): void {
  __fetchKeepHeaders(key, conn, res.status, res.headers, old, head);
}

function __fetchKeepHeaders(
  key: string,
  conn: TcpStream,
  status: i64,
  headers: Ref<Headers>,
  old: boolean,
  head: boolean,
): void {
  const said = headers.get("connection") ?? "";
  if (
    status === 101 ||
    Http1.hasToken(said, "close") ||
    Http1.hasToken(headers.get("proxy-connection") ?? "", "close") ||
    (old &&
      (!Http1.hasToken(said, "keep-alive") ||
        headers.has("transfer-encoding")))
  )
    return;
  if (
    !head &&
    status !== 204 &&
    status !== 304 &&
    !headers.has("content-length") &&
    !headers.has("transfer-encoding")
  )
    return;
  const now = nowMs();
  __fetchPool.update((idle) => {
    let same = 0;
    let oldest: i64 = -1;
    for (let i: usize = 0; i < idle.length; i++) {
      if (idle[i].key === key) {
        if (oldest < 0) oldest = i as i64;
        same++;
      }
    }
    if (same >= 8) idle.splice(oldest, 1);
    idle.push({ key: key, conn: conn, since: now });
    if (idle.length > 64) idle.splice(0, 1);
  });
}

// fetch's request, made from what it is given.
function __urlFetchRequest(
  input: string | Request | URL,
  init?: RequestInit | Request,
): Request {
  if (typeof input === "string") return new Request(input, init);
  if (input instanceof URL) return new Request(input.href, init);
  return __requestWith(input, init);
}

// Where an http: or https: URL points: host and port to connect to, the Host header, the path and query
// sent, and the URL without its fragment.
function __urlFetchAddress(url: string): {
  host: string;
  port: i64;
  secure: boolean;
  authority: string;
  path: string;
  url: string;
} throws IoError {
  const parsed = __urlFetchTarget(url);
  if (typeof parsed === "string")
    throw new IoError("can't fetch '" + url + "': " + parsed);
  const authority =
    parsed.port >= 0
      ? parsed.host + ":" + String(parsed.port)
      : parsed.host.clone();
  const query = parsed.hasQuery ? "?" + parsed.query : "";
  // An IPv6 host connects without the brackets it has in the URL and the Host header.
  const host = parsed.host.startsWith("[")
    ? parsed.host.slice(1, (parsed.host.length as i64) - 1)
    : parsed.host.clone();
  const secure = parsed.scheme === "https";
  return {
    host: host,
    port: parsed.port >= 0 ? parsed.port : secure ? 443 : 80,
    secure: secure,
    authority: authority,
    path: __urlPathText(parsed) + query,
    url: __urlHref(
      parsed,
      parsed.hasQuery ? parsed.query.clone() : null,
      false,
    ),
  };
}

// An HTTP proxy: its address, and the Proxy-Authorization its URL's user name and password make,
// or "".
type __fetchProxied = { host: string; port: i64; auth: string };

// The proxy the environment names for a URL's scheme, http_proxy or HTTP_PROXY for http: and
// https_proxy or HTTPS_PROXY for https:, the lowercase name first as curl and undici read them, or
// null when none is named or no_proxy or NO_PROXY covers the host. A proxy written without a
// scheme is an http: one.
function __fetchProxy(
  secure: boolean,
  host: string,
  port: i64,
): __fetchProxied | null throws IoError {
  let given = __traceEnv(secure ? "https_proxy" : "http_proxy");
  if (given.length === 0)
    given = __traceEnv(secure ? "HTTPS_PROXY" : "HTTP_PROXY");
  if (given.length === 0) return null;
  let skip = __traceEnv("no_proxy");
  if (skip.length === 0) skip = __traceEnv("NO_PROXY");
  if (__fetchBypass(skip, host, port)) return null;
  const parsed = __urlParse(
    given.includes("://") ? given.clone() : "http://" + given,
    null,
  );
  if (typeof parsed === "string" || !parsed.hasHost || parsed.host.length === 0)
    throw new IoError(
      "can't use the proxy '" + given + "': it isn't a valid URL",
    );
  if (parsed.scheme !== "http")
    throw new IoError(
      "can't use the proxy '" + given + "': only http: proxies are supported",
    );
  let auth = "";
  if (parsed.username.length > 0 || parsed.password.length > 0) {
    let pair = __urlPercentDecode(new TextEncoder().encode(parsed.username));
    pair.push(58);
    for (const b of __urlPercentDecode(
      new TextEncoder().encode(parsed.password),
    ))
      pair.push(b);
    auth = "Basic " + __arrayBase64Text(pair, false, true);
  }
  const name = parsed.host.startsWith("[")
    ? parsed.host.slice(1, (parsed.host.length as i64) - 1)
    : parsed.host.clone();
  return { host: name, port: parsed.port >= 0 ? parsed.port : 80, auth: auth };
}

// Whether a no_proxy list covers a host, as curl reads one: "*" covers every host, and each entry
// separated by commas, a name or address with an optional port, covers that host and the names
// under it, a leading "." or "*." aside.
function __fetchBypass(list: string, host: string, port: i64): boolean {
  const name = host.toLowerCase();
  for (const raw of list.split(",")) {
    let entry = raw.trim().toLowerCase();
    if (entry === "*") return true;
    let wanted: i64 = -1;
    if (entry.startsWith("[")) {
      const close = entry.indexOf("]");
      if (close < 0) continue;
      if (entry.slice(close + 1).startsWith(":"))
        wanted = Http1.digits(entry.slice(close + 2));
      entry = entry.slice(1, close);
    } else if (entry.split(":").length === 2) {
      const colon = entry.indexOf(":");
      wanted = Http1.digits(entry.slice(colon + 1));
      entry = entry.slice(0, colon);
    }
    if (entry.startsWith("*.")) entry = entry.slice(2);
    else if (entry.startsWith(".")) entry = entry.slice(1);
    if (entry.length === 0 || (wanted >= 0 && wanted !== port)) continue;
    if (name === entry || name.endsWith("." + entry)) return true;
  }
  return false;
}

// A connection to a proxy, and for an https: URL a CONNECT tunnel through it to host and port, for
// the TLS that follows to run in.
async function __fetchThrough(
  proxy: Ref<__fetchProxied>,
  secure: boolean,
  host: string,
  port: i64,
  signal: AbortSignal,
): Promise<TcpStream> throws IoError | AbortError {
  const conn = await TcpStream.connect(
    proxy.host.clone(),
    proxy.port,
    signal.clone(),
  );
  if (!secure) return conn;
  const target =
    (host.includes(":") ? "[" + host + "]" : host) + ":" + String(port);
  let text = "CONNECT " + target + " HTTP/1.1\r\nhost: " + target + "\r\n";
  if (proxy.auth.length > 0)
    text = text + "proxy-authorization: " + proxy.auth + "\r\n";
  await conn.write(new TextEncoder().encode(text + "\r\n"), signal.clone());
  let got: u8[] = [];
  let end: i64 = -1;
  while (end < 0) {
    if ((got.length as i64) > 65536)
      throw new IoError("the proxy's answer to CONNECT is over 64 KiB");
    const more = await Http1.more(conn, signal, "the proxy answered CONNECT");
    for (const b of more) got.push(b);
    end = Http1.headEnd(got, 0);
  }
  const line = new TextDecoder()
    .decode(Http1.take(got, 0, end))
    .split("\r\n")[0];
  const parts = line.split(" ");
  const status = parts.length >= 2 ? Http1.digits(parts[1]) : -1;
  if (status < 200 || status > 299)
    throw new IoError("the proxy refused a tunnel to " + target + ": " + line);
  return conn;
}

declare function fsh_rt_brotli_run(
  decoding: i64,
  params: Ptr<i64>,
  count: i64,
  data: Ptr<u8>,
  length: i64,
  limit: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_brotli_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_brotli_ready(): i64;

// The codings fetch asks for when a request names none, as undici does: br only where libbrotli
// was linked, since a program built without it can't decode br.
function __fetchCodings(): string {
  return unsafe { fsh_rt_brotli_ready() } === 1
    ? "gzip, deflate, br"
    : "gzip, deflate";
}

// A response's body decoded from the codings its Content-Encoding names, the last applied first.
// Content-Encoding and Content-Length then go, unlike the Fetch standard's, since they describe
// bytes the body no longer holds: a server sending the response on would mislabel it. A coding
// fetch doesn't know leaves the response as it came.
function __fetchDecode(res: Mut<Response>, limit: i64): void throws IoError {
  const named = res.headers.get("content-encoding");
  if (named === null || res.__streamed() || res.__bytes().length === 0) return;
  const codings = named.split(",");
  let body = res.__bytes().clone();
  for (let i = (codings.length as i64) - 1; i >= 0; i--) {
    const coding = codings[i as usize].trim().toLowerCase();
    if (coding === "" || coding === "identity") continue;
    if (
      coding !== "gzip" &&
      coding !== "x-gzip" &&
      coding !== "deflate" &&
      coding !== "br"
    )
      return;
    if (body.length > 0) body = __fetchDecoded(coding, body, limit);
  }
  res.__setBody(body);
  res.headers.delete("content-encoding");
  res.headers.delete("content-length");
}

// One coding's bytes decoded whole. deflate is zlib's format, but some servers send it raw, which
// browsers accept too.
function __fetchDecoded(
  coding: string,
  body: Ref<u8[]>,
  limit: i64,
): u8[] throws IoError {
  if (coding === "br") {
    if (unsafe { fsh_rt_brotli_ready() } !== 1)
      throw new IoError(
        "can't decode the response's br body: this program was built without libbrotli",
      );
    return __fetchRun(coding, -1, body, limit);
  }
  if (coding !== "deflate") return __fetchRun(coding, 47, body, limit);
  const zlib = __fetchTry(15, body, limit);
  return zlib !== null ? zlib : __fetchRun(coding, -15, body, limit);
}

// zlib's inflate with windowBits bits, or brotli's decoder for -1, over the whole body.
function __fetchRun(
  coding: string,
  bits: i64,
  body: Ref<u8[]>,
  limit: i64,
): u8[] throws IoError {
  const { failed, bytes } = __fetchInflate(bits, body, limit);
  if (failed)
    throw new IoError(
      "can't decode the response's " +
        coding +
        " body: " +
        new TextDecoder().decode(bytes),
    );
  return bytes;
}

function __fetchTry(bits: i64, body: Ref<u8[]>, limit: i64): u8[] | null {
  const { failed, bytes } = __fetchInflate(bits, body, limit);
  if (failed) return null;
  return bytes;
}

// The decoded bytes, or the decoder's message when failed. The body is never empty here, so its
// first element can be pointed to.
function __fetchInflate(
  bits: i64,
  body: Ref<u8[]>,
  limit: i64,
): { failed: boolean; bytes: u8[] } {
  const none: u8[] = [0 as u8];
  const params: i64[] = [-1];
  let result: i64[] = [0, 0, 0];
  const cap = limit > 0 ? limit : 9007199254740991;
  const done =
    bits === -1
      ? unsafe {
          fsh_rt_brotli_run(
            1,
            ptrOf(params[0]),
            0,
            ptrOf(body[0]),
            body.length as i64,
            cap,
            mutPtrOf(result[0]),
          )
        }
      : unsafe {
          fsh_rt_zlib_run(
            1,
            bits,
            -1,
            8,
            0,
            ptrOf(none[0]),
            0,
            ptrOf(body[0]),
            body.length as i64,
            cap,
            mutPtrOf(result[0]),
          )
        };
  let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
  if (bits === -1) {
    unsafe {
      fsh_rt_brotli_take(done, mutPtrOf(out[0]));
    }
  } else {
    unsafe {
      fsh_rt_zlib_take(done, mutPtrOf(out[0]));
    }
  }
  if (result[2] === 0) out = [];
  if (result[0] === 2)
    out = new TextEncoder().encode("it is over " + String(limit) + " bytes");
  else if (result[0] === 3) out = new TextEncoder().encode("it ends early");
  return { failed: result[0] !== 0, bytes: out };
}

// A streamed request body sent a chunk at a time as the stream gives them, then the last, empty
// chunk, which ends it.
async function __fetchChunked(
  conn: Ref<TcpStream>,
  body: ReadableStream<u8[]>,
  signal: Ref<AbortSignal>,
): Promise<void> throws IoError | AbortError {
  const origin = body.__origin();
  for await (const chunk of body.__values()) {
    if (chunk.length === 0) continue;
    let framed = new TextEncoder().encode(
      Http1.hexOf(chunk.length as i64) + "\r\n",
    );
    for (const b of chunk) framed.push(b);
    framed.push(13);
    framed.push(10);
    await conn.write(framed, signal.clone());
  }
  __fetchWhole(origin);
  await conn.write(new TextEncoder().encode("0\r\n\r\n"), signal.clone());
}

// Throws the error a request body's stream ended with, so a part of it isn't sent as the whole.
function __fetchWhole(origin: Ref<__streamOrigin>): void throws IoError {
  const broken = __streamBroken(origin);
  if (broken !== null)
    throw new IoError("the request's body failed: " + broken);
}

// fetch's TLS options as the runtime takes them: the CA certificates, then, when there is more,
// the client's certificate, its key and "1" for insecure, each after a 0x01 byte.
function __fetchTls(init: Ref<RequestInit>): string throws IoError {
  const ca = init.tls?.ca ?? "";
  const cert = init.tls?.cert ?? "";
  const key = init.tls?.key ?? "";
  const insecure = init.tls?.insecure ?? false;
  if (cert.length > 0 !== key.length > 0)
    throw new IoError(
      "fetch's tls.cert and tls.key go together: give both for a client certificate",
    );
  if (cert.length === 0 && !insecure) return ca;
  return ca + "\x01" + cert + "\x01" + key + "\x01" + (insecure ? "1" : "");
}

// A WebSocket client, as RFC 6455 has a client speak it over HTTP/1.1 and the WHATWG WebSocket is
// made: 'new WebSocket(url)' connects in the background, sends queue until it opens, and
// 'for await (const m of ws)' reads each message the server sends, a string for text and bytes
// for binary, until the socket closes. With reconnect, a connection that drops or that the server
// closes is opened again after a wait, the messages arriving on the same loop and the sends queued
// meanwhile going out once it reopens; only close() or running out of attempts ends it.

// protocols are the subprotocols offered, of which the server picks one or none; headers go with
// the handshake; tls is fetch's ca and insecure; reconnect turns reconnecting on.
type WebSocketInit = {
  protocols?: string[];
  headers?: Headers;
  tls?: { ca?: string; insecure?: boolean };
  reconnect?: WebSocketReconnect;
};
// delay is the first wait before reconnecting in milliseconds, 1000 by default, doubled after each
// attempt that fails up to maxDelay, 30000; attempts is how many tries in a row may fail before the
// socket gives up and closes, 0 for no limit, the default. A connection that ends within 5 seconds
// of opening, having given no message, is a try that failed; one that gave a message starts the
// count over but not the delay, and one that lasted longer starts both over.
type WebSocketReconnect = { attempts?: i64; delay?: i64; maxDelay?: i64 };
const __reconnectSteadyMs: i64 = 5000;
// readyState as the WHATWG numbers it, 0 connecting to 3 closed; the subprotocol the server chose;
// the close's code, 1006 when the connection dropped, and reason; why it never opened, or ""; the
// masked frames waiting to be written; whether close() was called, and when; whether the current
// connection gave a message; the bell a send aborts to wake the writer.
type __wscInfo = {
  ready: i64;
  ever: boolean;
  protocol: string;
  code: i64;
  reason: string;
  error: string;
  frames: u8[];
  closing: boolean;
  gave: boolean;
  bell: AbortController;
};
// The connection is held in an array of at most one, given up as it ends. opened aborts once the
// socket first opens or closes for good, stop once close() is called, done once it is closed.
type __wscState = {
  info: Lock<__wscInfo>;
  conn: Lock<TcpStream[]>;
  writing: Semaphore;
  opened: AbortController;
  stop: AbortController;
  done: AbortController;
};
type __wscOpen = { conn: TcpStream; rest: u8[]; protocol: string };

class WebSocket {
  #state: shared<__wscState>;
  #incoming: Channel<string | u8[]>;
  #url: string;

  constructor(url: string, init?: WebSocketInit) {
    const attempts = init?.reconnect?.attempts ?? 0;
    const first = init?.reconnect?.delay ?? 1000;
    const most = init?.reconnect?.maxDelay ?? 30000;
    assert(
      attempts >= 0 && first >= 0 && most >= 0,
      "a WebSocket's reconnect.attempts, delay and maxDelay can't be negative",
    );
    const incoming = new Channel<string | u8[]>(16);
    const state = shared<__wscState>({
      info: new Lock<__wscInfo>({
        ready: 0,
        ever: false,
        protocol: "",
        code: 0,
        reason: "",
        error: "",
        frames: [],
        closing: false,
        gave: false,
        bell: new AbortController(),
      }),
      conn: new Lock<TcpStream[]>([]),
      writing: new Semaphore(1),
      opened: new AbortController(),
      stop: new AbortController(),
      done: new AbortController(),
    });
    this.#state = state.clone();
    this.#incoming = incoming.clone();
    this.#url = url.clone();
    spawn(__wscRun(url, init, state, incoming));
  }

  // Queues a message, text for a string and binary for bytes, sent once the socket is open; one
  // sent after close() is dropped.
  send(data: string | u8[]) {
    __wscQueue(
      this.#state.clone(),
      typeof data === "string" ? 1 : 2,
      __httpBody(data),
    );
  }

  // Starts the close handshake with a code, 1000 or one of 3000 to 4999, and a reason of at most
  // 123 bytes; messages that arrive before the server answers are still read, and the connection
  // ends when it does, or 5 seconds later.
  close(code?: i64, reason?: string) {
    const c = code ?? 1000;
    const r = reason ?? "";
    assert(
      c === 1000 || (c >= 3000 && c <= 4999),
      "a WebSocket close code is 1000 or one of 3000 to 4999, not " + String(c),
    );
    assert(
      new TextEncoder().encode(r).length <= 123,
      "a WebSocket close reason takes at most 123 bytes of UTF-8",
    );
    __wscQueue(this.#state.clone(), 8, __wsClosing(c, r));
    this.#state.info.update((i) => {
      if (i.ready === 1) i.ready = 2;
    });
    this.#state.stop.abort();
  }

  // Waits until the socket first opens, or throws why it never did.
  async opened(): Promise<void> throws IoError {
    const signal = this.#state.opened.signal;
    await Http1.abortOf(signal);
    const error = this.#state.info.update((i) =>
      i.ever ? "" : i.error.clone(),
    );
    if (error.length > 0) throw new IoError(error);
  }

  get url(): string {
    return this.#url.clone();
  }
  get readyState(): i64 {
    return this.#state.info.update((i) => i.ready);
  }
  get protocol(): string {
    return this.#state.info.update((i) => i.protocol.clone());
  }
  get bufferedAmount(): i64 {
    return this.#state.info.update((i) => i.frames.length as i64);
  }
  // The close's code once the socket is closed, 1005 when the server's close gave none and 1006
  // when the connection dropped or never opened, or 0 before.
  get closeCode(): i64 {
    return this.#state.info.update((i) => i.code);
  }
  get closeReason(): string {
    return this.#state.info.update((i) => i.reason.clone());
  }

  // What 'for await' over the socket reads: the messages, until it closes.
  __wsMessages(): Channel<string | u8[]> {
    return this.#incoming.clone();
  }
}

// Queues a masked frame and wakes the writer; nothing is queued after a close frame.
function __wscQueue(state: shared<__wscState>, opcode: i64, payload: u8[]) {
  const frame = __wscFrame(opcode, payload);
  state.info.update((i) => {
    if (i.closing) return;
    if (opcode === 8) i.closing = true;
    for (const b of frame) i.frames.push(b);
    i.bell.abort();
  });
}

// A frame from the client, which is always masked, with a fresh random key.
function __wscFrame(opcode: i64, payload: Ref<u8[]>): u8[] {
  const n = payload.length as i64;
  let mask: u8[] = [0, 0, 0, 0];
  unsafe {
    fsh_rt_random_fill(mutPtrOf(mask[0]), 4 as usize);
  }
  let out: u8[] = [];
  out.reserve(n + 14);
  out.push((128 | opcode) as u8);
  if (n < 126) out.push((128 | n) as u8);
  else if (n < 65536) {
    out.push(254 as u8);
    out.push((n >> 8) as u8);
    out.push((n & 255) as u8);
  } else {
    out.push(255 as u8);
    for (let shift = 56; shift >= 0; shift -= 8)
      out.push(((n >> shift) & 255) as u8);
  }
  for (const b of mask) out.push(b);
  for (let i = 0; i < n; i++)
    out.push(payload[i as usize] ^ mask[(i & 3) as usize]);
  return out;
}

// The socket's life: connecting, reading each connection's frames until it ends, and reconnecting
// after a doubling delay while reconnect allows, until close() or the last attempt.
async function __wscRun(
  url: string,
  init: WebSocketInit | null,
  state: shared<__wscState>,
  incoming: Channel<string | u8[]>,
): Promise<void> {
  const reconnecting = init !== null && init.reconnect !== null;
  const attempts = init?.reconnect?.attempts ?? 0;
  const first = init?.reconnect?.delay ?? 1000;
  const most = init?.reconnect?.maxDelay ?? 30000;
  assert(
    attempts >= 0 && first >= 0 && most >= 0,
    "a WebSocket's reconnect.attempts, delay and maxDelay can't be negative",
  );
  let wait = first;
  let failed: i64 = 0;
  while (true) {
    const open = await __wscTry(url.clone(), init, state.stop.signal.clone());
    failed++;
    if (typeof open === "string") {
      state.info.update((i) => {
        i.error = open.clone();
      });
    } else {
      const since = nowMs();
      const { conn, rest, protocol } = open;
      state.conn.update((c) => {
        c.push(conn.clone());
      });
      const chosen = protocol.clone();
      state.info.update((i) => {
        i.ready = 1;
        i.ever = true;
        i.protocol = chosen.clone();
        i.error = "";
        i.gave = false;
      });
      state.opened.abort();
      const ending = new AbortController();
      spawn(__wscWriter(state.clone(), ending.signal));
      const why = await __wscRead(
        conn,
        rest,
        state.clone(),
        incoming.clone(),
        ending.signal,
      );
      ending.abort();
      state.conn.update((c) => {
        c.pop();
      });
      const code = why !== null ? why.code : 1006;
      const reason = why !== null ? why.reason.clone() : "";
      state.info.update((i) => {
        i.code = code;
        i.reason = reason.clone();
        // The close this connection ended with stops sends only until the next one opens.
        if (reconnecting && !state.stop.signal.aborted) {
          i.ready = 0;
          i.closing = false;
        } else i.ready = 3;
      });
      if (state.info.update((i) => i.gave)) failed = 0;
      if (nowMs() - since >= __reconnectSteadyMs) {
        failed = 0;
        wait = first;
      }
    }
    if (
      !reconnecting ||
      state.stop.signal.aborted ||
      (attempts > 0 && failed >= attempts)
    )
      break;
    const either = AbortSignal.any([
      state.stop.signal.clone(),
      AbortSignal.timeout(wait),
    ]);
    await Http1.abortOf(either);
    wait = wait * 2 > most ? most : wait * 2;
  }
  state.info.update((i) => {
    i.ready = 3;
    i.closing = true;
    i.frames = [];
    if (i.code === 0) i.code = 1006;
  });
  incoming.close();
  state.opened.abort();
  state.done.abort();
}

// The connection __wscConnect opens, or why it couldn't.
async function __wscTry(
  url: string,
  init: Ref<WebSocketInit | null>,
  signal: AbortSignal,
): Promise<__wscOpen | string> {
  try {
    return await __wscConnect(url, init, signal);
  } catch (e) {
    return e.message;
  }
}

// Opens a connection and makes the handshake: the stream, the bytes read past the server's 101,
// and the subprotocol it chose.
async function __wscConnect(
  url: string,
  init: Ref<WebSocketInit | null>,
  signal: AbortSignal,
): Promise<__wscOpen> throws IoError | AbortError {
  const lower = url.toLowerCase();
  let target = url.clone();
  if (lower.startsWith("ws://")) target = "http://" + url.slice(5);
  else if (lower.startsWith("wss://")) target = "https://" + url.slice(6);
  else if (!lower.startsWith("http://") && !lower.startsWith("https://"))
    throw new IoError(
      "can't open a WebSocket to '" + url + "': its scheme must be ws: or wss:",
    );
  if (target.includes("#"))
    throw new IoError(
      "can't open a WebSocket to '" + url + "': its URL can't have a fragment",
    );
  const to = __urlFetchAddress(target);
  let ca = "";
  let protocols: string[] = [];
  let text = "GET " + to.path + " HTTP/1.1\r\nhost: " + to.authority + "\r\n";
  let bad = "";
  let agent = false;
  if (init !== null) {
    ca = init.tls?.ca ?? "";
    if (init.tls?.insecure ?? false) ca = ca + "\x01\x01\x01" + "1";
    let offered: string[] = [];
    if (init.protocols !== null) offered = init.protocols!.clone();
    for (const p of offered) {
      if (!Http1.isToken(p) || protocols.includes(p))
        throw new IoError(
          "can't open a WebSocket to '" +
            url +
            "': '" +
            p +
            "' isn't a subprotocol name, or is offered twice",
        );
      protocols.push(p.clone());
    }
    let headers = new Headers();
    if (init.headers !== null) headers = init.headers!.clone();
    headers.forEach((value: string, name: string) => {
      if (!Http1.isToken(name) || Http1.hasBreak(value)) bad = name;
      else if (name === "user-agent") agent = true;
      if (
        name !== "host" &&
        name !== "connection" &&
        name !== "upgrade" &&
        !name.startsWith("sec-websocket-")
      )
        text = text + name + ": " + value + "\r\n";
    });
  }
  if (bad.length > 0)
    throw new IoError(
      "can't open a WebSocket to '" +
        url +
        "': header '" +
        bad +
        "' holds a line break or isn't a header name",
    );
  if (!agent) text = text + "user-agent: fish\r\n";
  let nonce: u8[] = new Array(16).fill(0 as u8);
  unsafe {
    fsh_rt_random_fill(mutPtrOf(nonce[0]), 16 as usize);
  }
  const key = nonce.toBase64();
  const accept = __wsAccept(key.clone());
  if (accept === null)
    throw new IoError(
      "can't open a WebSocket: this program was built without OpenSSL, which its handshake needs",
    );
  text =
    text +
    "upgrade: websocket\r\nconnection: Upgrade\r\nsec-websocket-key: " +
    key +
    "\r\nsec-websocket-version: 13\r\n";
  if (protocols.length > 0)
    text = text + "sec-websocket-protocol: " + protocols.join(", ") + "\r\n";
  const conn = await TcpStream.connect(to.host, to.port, signal.clone());
  if (to.secure)
    await __tlsClientOffering(conn, to.host, ca, "http/1.1", signal.clone());
  await conn.write(new TextEncoder().encode(text + "\r\n"), signal.clone());
  let got: u8[] = [];
  let end: i64 = -1;
  while (end < 0) {
    if ((got.length as i64) > 65536)
      throw new IoError("the WebSocket handshake's answer is over 64 KiB");
    const more = await Http1.more(
      conn,
      signal,
      "the WebSocket handshake was answered",
    );
    Http1.append(got, more);
    end = Http1.headEnd(got, 0);
  }
  const lines = new TextDecoder().decode(Http1.take(got, 0, end)).split("\r\n");
  const parts = lines[0].split(" ");
  const status = parts.length >= 2 ? Http1.digits(parts[1]) : -1;
  if (!lines[0].startsWith("HTTP/1.1 ") || status !== 101)
    throw new IoError(
      "can't open a WebSocket to '" +
        url +
        "': the server answered '" +
        lines[0] +
        "', not 101 Switching Protocols",
    );
  const headers = Http1.parseFields(lines);
  if (headers === null)
    throw new IoError(
      "can't open a WebSocket to '" +
        url +
        "': the server's headers are malformed",
    );
  const upgrade = headers.get("upgrade") ?? "";
  const connection = headers.get("connection") ?? "";
  if (
    !Http1.hasToken(upgrade, "websocket") ||
    !Http1.hasToken(connection, "upgrade")
  )
    throw new IoError(
      "can't open a WebSocket to '" +
        url +
        "': the server's 101 doesn't upgrade to websocket",
    );
  if (headers.get("sec-websocket-accept") !== accept)
    throw new IoError(
      "can't open a WebSocket to '" +
        url +
        "': the server's Sec-WebSocket-Accept doesn't match the key sent",
    );
  if (headers.has("sec-websocket-extensions"))
    throw new IoError(
      "can't open a WebSocket to '" +
        url +
        "': the server agreed to an extension none was offered",
    );
  const chosen = headers.get("sec-websocket-protocol") ?? "";
  if (chosen.length > 0 && !protocols.includes(chosen))
    throw new IoError(
      "can't open a WebSocket to '" +
        url +
        "': the server chose the subprotocol '" +
        chosen +
        "', which wasn't offered",
    );
  return {
    conn: conn,
    rest: Http1.take(got, end + 4, got.length as i64),
    protocol: chosen,
  };
}

// Writes what sends queue while the connection is open.
async function __wscWriter(
  state: shared<__wscState>,
  ending: AbortSignal,
): Promise<void> {
  while (!ending.aborted) {
    const bell = state.info.update((i): AbortSignal | null => {
      if (i.frames.length > 0) return null;
      i.bell = new AbortController();
      return i.bell.signal;
    });
    if (bell !== null) {
      const either = AbortSignal.any([bell, ending.clone()]);
      await Http1.abortOf(either);
    } else {
      const ok = await __wscFlush(state.clone());
      if (!ok) return;
    }
  }
}

// Writes what is queued, one writer at a time so frames never interleave: false once a write
// fails or takes over 30 seconds, which ends the connection, the frames it held lost.
async function __wscFlush(state: shared<__wscState>): Promise<boolean> {
  const _turn = await state.writing.acquire();
  const conn = state.conn.update((c) => (c.length > 0 ? c[0].clone() : null));
  if (conn === null) return false;
  const bytes = state.info.update((i) => i.frames.splice(0));
  if (bytes.length === 0) return true;
  try {
    await conn.write(bytes, AbortSignal.timeout(30000));
    return true;
  } catch (e) {
    conn.shutdown("both");
    return false;
  }
}

// Reads one connection's frames: messages go to the loop and pings are answered. Returns the code
// and reason the server closed with, the close answered, or the code a frame breaking the protocol
// earned, that close sent; null once the connection dropped.
async function __wscRead(
  conn: TcpStream,
  start: u8[],
  state: shared<__wscState>,
  incoming: Channel<string | u8[]>,
  ending: AbortSignal,
): Promise<__wsWhy | null> {
  const why = await __wscHeard(
    conn,
    start,
    state.clone(),
    incoming,
    ending.clone(),
  );
  if (why === null) return null;
  // A server's close is echoed with its code, unless close() already sent one; a protocol error
  // closes with its own code. Either way the stream ends once the close is written.
  const reply = why.heard ? (why.code === 1005 ? 1000 : why.code) : why.code;
  __wscQueue(state.clone(), 8, __wsClosing(reply, why.heard ? "" : why.reason));
  await __wscFlush(state.clone());
  conn.shutdown("both");
  return why;
}

async function __wscHeard(
  conn: Ref<TcpStream>,
  start: u8[],
  state: shared<__wscState>,
  incoming: Channel<string | u8[]>,
  ending: AbortSignal,
): Promise<__wsWhy | null> {
  let buffer = start;
  try {
    return await __wscFrames(conn, buffer, state, incoming, ending);
  } catch (e) {
    return null;
  }
}

// Masked frames, frames breaking the protocol and messages over 16 MiB end the connection with
// the code RFC 6455 gives each.
async function __wscFrames(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
  state: Ref<shared<__wscState>>,
  incoming: Ref<Channel<string | u8[]>>,
  ending: Ref<AbortSignal>,
): Promise<__wsWhy | null> throws IoError | AbortError {
  let message: u8[] = [];
  let kind: i64 = 0;
  while (true) {
    const started = await __wscFill(conn, buffer, 2, state, ending);
    if (!started) return null;
    const first = buffer[0] as i64;
    const second = buffer[1] as i64;
    const fin = (first & 128) !== 0;
    const opcode = first & 15;
    if ((first & 112) !== 0)
      return { code: 1002, reason: "reserved bits are set", heard: false };
    if ((second & 128) !== 0)
      return {
        code: 1002,
        reason: "a server's frames must not be masked",
        heard: false,
      };
    if (opcode > 10 || (opcode > 2 && opcode < 8))
      return { code: 1002, reason: "unknown opcode", heard: false };
    let length = second & 127;
    let head: i64 = 2;
    if (length >= 126) {
      head = length === 126 ? 4 : 10;
      const sized = await __wscFill(conn, buffer, head, state, ending);
      if (!sized) return null;
      if (head === 10 && ((buffer[2] as i64) & 128) !== 0)
        return { code: 1009, reason: "message too big", heard: false };
      length = 0;
      for (let i = 2; i < head; i++)
        length = (length << 8) | (buffer[i as usize] as i64);
    }
    if (opcode >= 8 && (!fin || length > 125))
      return {
        code: 1002,
        reason: "control frames are whole and at most 125 bytes",
        heard: false,
      };
    if (opcode < 8 && length > 16777216 - (message.length as i64))
      return { code: 1009, reason: "message too big", heard: false };
    const whole = await __wscFill(conn, buffer, head + length, state, ending);
    if (!whole) return null;
    const payload = Http1.take(buffer, head, head + length);
    const rest = buffer.splice(head + length);
    buffer.splice(0);
    Http1.append(buffer, rest);
    if (opcode === 9) __wscQueue(state.clone(), 10, payload);
    else if (opcode === 8) {
      if (length === 1)
        return {
          code: 1002,
          reason: "a close frame's code takes two bytes",
          heard: false,
        };
      if (length === 0) return { code: 1005, reason: "", heard: true };
      const code = ((payload[0] as i64) << 8) | (payload[1] as i64);
      const allowed =
        (code >= 1000 && code <= 1003) ||
        (code >= 1007 && code <= 1014) ||
        (code >= 3000 && code <= 4999);
      if (!allowed)
        return {
          code: 1002,
          reason: "a close code the protocol doesn't allow",
          heard: false,
        };
      const said = payload.slice(2);
      if (!__wsUtf8(said))
        return {
          code: 1007,
          reason: "a close reason must be UTF-8",
          heard: false,
        };
      return {
        code: code,
        reason: new TextDecoder().decode(said),
        heard: true,
      };
    } else if (opcode !== 10) {
      if (opcode === 0 && kind === 0)
        return {
          code: 1002,
          reason: "a continuation frame with no message to continue",
          heard: false,
        };
      if (opcode !== 0 && kind !== 0)
        return {
          code: 1002,
          reason: "a new message began before the last one ended",
          heard: false,
        };
      if (opcode !== 0) kind = opcode;
      Http1.append(message, payload);
      if (fin) {
        const done = message.splice(0);
        const text = kind === 1;
        kind = 0;
        if (text && !__wsUtf8(done))
          return {
            code: 1007,
            reason: "a text message must be UTF-8",
            heard: false,
          };
        if (text)
          await incoming.send(new TextDecoder().decode(done), ending.clone());
        else await incoming.send(done, ending.clone());
        state.info.update((i) => {
          i.gave = true;
        });
      }
    }
  }
}

// Whether the buffer holds need bytes, reading more until it does: false once the connection ends.
// After close() a read waits for the server's answer at most 5 seconds.
async function __wscFill(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
  need: i64,
  state: Ref<shared<__wscState>>,
  ending: Ref<AbortSignal>,
): Promise<boolean> throws IoError {
  let deadline: i64 = 0;
  while ((buffer.length as i64) < need) {
    const stopped = state.stop.signal.aborted;
    if (stopped && deadline === 0) deadline = nowMs() + 5000;
    const got = await __wscNext(conn, ending, state.stop.signal, deadline);
    if (got === null) return false;
    if (got.length === 0) {
      if (!stopped && !ending.aborted && state.stop.signal.aborted) continue;
      return false;
    }
    Http1.append(buffer, got);
  }
  return true;
}

// The next bytes, as Http1.readBy reads them: until the deadline once there is one, else until the
// connection ends or close() is called.
async function __wscNext(
  conn: Ref<TcpStream>,
  ending: Ref<AbortSignal>,
  stop: AbortSignal,
  deadline: i64,
): Promise<u8[] | null> throws IoError {
  if (deadline > 0) return await Http1.readBy(conn, ending, deadline);
  const either = AbortSignal.any([ending.clone(), stop]);
  return await Http1.readBy(conn, either, 0);
}

// An EventSource, as the HTML standard has a client read server-sent events, given with
// 'for await (const e of source)' rather than onmessage: it connects in the background with
// Accept: text/event-stream, gives each event as it arrives, and when the connection drops
// reconnects after the server's retry delay, 3000 ms until one is named, sending the last event's
// ID as Last-Event-ID so the server can resume. An answer that isn't a 200 of text/event-stream, a
// 204 among them, closes it for good, as do close() and running out of attempts.

// headers go with each request; tls is fetch's ca and insecure; lastEventId resumes from an ID
// already seen; retry is the first reconnection delay in milliseconds; attempts is how many
// connections in a row may fail before it gives up, 0 for no limit, the default. One that opens
// but ends within 5 seconds, having given no event, failed too.
type EventSourceInit = {
  headers?: Headers;
  tls?: { ca?: string; insecure?: boolean };
  lastEventId?: string;
  retry?: i64;
  attempts?: i64;
};
// An event: its type, "message" unless the stream named one, its data, and the last ID the stream
// set, which a reconnection resumes from.
type MessageEvent = { type: string; data: string; lastEventId: string };
// readyState as the HTML standard numbers it, 0 connecting, 1 open and 2 closed; the last ID and
// the reconnection delay the stream set; why the last connection failed, or "".
type __sseInfo = {
  ready: i64;
  ever: boolean;
  lastId: string;
  retry: i64;
  error: string;
};
type __sseState = {
  info: Lock<__sseInfo>;
  opened: AbortController;
  stop: AbortController;
};
// What a stream's lines build up: the event's type, its data so far, whether a CR ended the last
// line, so an LF after it ends nothing, and whether the byte order mark was looked for.
type __sseParse = {
  type: string;
  data: string;
  sawData: boolean;
  cr: boolean;
  begun: boolean;
  line: u8[];
};

class EventSource {
  #state: shared<__sseState>;
  #incoming: Channel<MessageEvent>;
  #url: string;

  constructor(url: string, init?: EventSourceInit) {
    const attempts = init?.attempts ?? 0;
    assert(
      attempts >= 0 && (init?.retry ?? 0) >= 0,
      "an EventSource's retry and attempts can't be negative",
    );
    const incoming = new Channel<MessageEvent>(16);
    const state = shared<__sseState>({
      info: new Lock<__sseInfo>({
        ready: 0,
        ever: false,
        lastId: init?.lastEventId ?? "",
        retry: init?.retry ?? 3000,
        error: "",
      }),
      opened: new AbortController(),
      stop: new AbortController(),
    });
    this.#state = state.clone();
    this.#incoming = incoming.clone();
    this.#url = url.clone();
    spawn(__sseRun(url, init, state, incoming));
  }

  // Closes it for good: the loop over it ends, and it never reconnects.
  close() {
    this.#state.stop.abort();
  }

  // Waits until the first connection opens, or throws why the source closed before one did.
  async opened(): Promise<void> throws IoError {
    const signal = this.#state.opened.signal;
    await Http1.abortOf(signal);
    const error = this.#state.info.update((i) =>
      i.ever ? "" : i.error.clone(),
    );
    if (error.length > 0) throw new IoError(error);
  }

  get url(): string {
    return this.#url.clone();
  }
  get readyState(): i64 {
    return this.#state.info.update((i) => i.ready);
  }
  get lastEventId(): string {
    return this.#state.info.update((i) => i.lastId.clone());
  }

  // What 'for await' over the source reads: its events, until it closes.
  __sseEvents(): Channel<MessageEvent> {
    return this.#incoming.clone();
  }
}

// The source's life: a connection, its events read until it ends, and the next after the delay,
// until close(), an answer that isn't an event stream, or the last attempt.
async function __sseRun(
  url: string,
  init: EventSourceInit | null,
  state: shared<__sseState>,
  incoming: Channel<MessageEvent>,
): Promise<void> {
  const attempts = init?.attempts ?? 0;
  assert(
    attempts >= 0 && (init?.retry ?? 0) >= 0,
    "an EventSource's retry and attempts can't be negative",
  );
  let failed: i64 = 0;
  while (!state.stop.signal.aborted) {
    const lastId = state.info.update((i) => i.lastId.clone());
    const open = await __sseTry(
      url.clone(),
      init,
      lastId,
      state.stop.signal.clone(),
    );
    failed++;
    if (typeof open === "string") {
      const fatal = open.startsWith("!");
      const why = fatal ? open.slice(1) : open.clone();
      state.info.update((i) => {
        i.error = why.clone();
      });
      if (fatal) break;
    } else {
      const since = nowMs();
      state.info.update((i) => {
        i.ready = 1;
        i.ever = true;
        i.error = "";
      });
      state.opened.abort();
      const { conn, rest, chunked } = open;
      const gave = await __sseRead(
        conn,
        rest,
        chunked,
        state.clone(),
        incoming.clone(),
      );
      if (gave || nowMs() - since >= __reconnectSteadyMs) failed = 0;
      state.info.update((i) => {
        i.ready = 0;
      });
    }
    if (state.stop.signal.aborted || (attempts > 0 && failed >= attempts))
      break;
    const wait = state.info.update((i) => i.retry);
    const either = AbortSignal.any([
      state.stop.signal.clone(),
      AbortSignal.timeout(wait),
    ]);
    await Http1.abortOf(either);
  }
  state.info.update((i) => {
    i.ready = 2;
  });
  incoming.close();
  state.opened.abort();
}

type __sseOpen = { conn: TcpStream; rest: u8[]; chunked: boolean };

// The connection __sseConnect opens, or why it couldn't, after a "!" when no reconnection should
// follow.
async function __sseTry(
  url: string,
  init: Ref<EventSourceInit | null>,
  lastId: string,
  signal: AbortSignal,
): Promise<__sseOpen | string> {
  try {
    return await __sseConnect(url, init, lastId, signal);
  } catch (e) {
    return e.message;
  }
}

// Sends the GET and reads the answer's head: the stream, the body's bytes read with it, and
// whether they come in chunks.
async function __sseConnect(
  url: string,
  init: Ref<EventSourceInit | null>,
  lastId: string,
  signal: AbortSignal,
): Promise<__sseOpen | string> throws IoError | AbortError {
  const lower = url.toLowerCase();
  if (!lower.startsWith("http://") && !lower.startsWith("https://"))
    return (
      "!can't open an EventSource to '" +
      url +
      "': its scheme must be http: or https:"
    );
  const to = __urlFetchAddress(url.clone());
  let ca = "";
  let text = "GET " + to.path + " HTTP/1.1\r\nhost: " + to.authority + "\r\n";
  let bad = "";
  let agent = false;
  if (init !== null) {
    ca = init.tls?.ca ?? "";
    if (init.tls?.insecure ?? false) ca = ca + "\x01\x01\x01" + "1";
    let headers = new Headers();
    if (init.headers !== null) headers = init.headers!.clone();
    headers.forEach((value: string, name: string) => {
      if (!Http1.isToken(name) || Http1.hasBreak(value)) bad = name;
      else if (name === "user-agent") agent = true;
      if (
        name !== "host" &&
        name !== "connection" &&
        name !== "accept" &&
        name !== "last-event-id" &&
        name !== "cache-control"
      )
        text = text + name + ": " + value + "\r\n";
    });
  }
  if (bad.length > 0)
    return (
      "!can't open an EventSource to '" +
      url +
      "': header '" +
      bad +
      "' holds a line break or isn't a header name"
    );
  if (Http1.hasBreak(lastId) || lastId.includes("\x00"))
    return (
      "!can't open an EventSource to '" +
      url +
      "': its last event ID holds a line break"
    );
  if (!agent) text = text + "user-agent: fish\r\n";
  text = text + "accept: text/event-stream\r\ncache-control: no-cache\r\n";
  if (lastId.length > 0) text = text + "last-event-id: " + lastId + "\r\n";
  const conn = await TcpStream.connect(to.host, to.port, signal.clone());
  if (to.secure)
    await __tlsClientOffering(conn, to.host, ca, "http/1.1", signal.clone());
  await conn.write(
    new TextEncoder().encode(text + "connection: keep-alive\r\n\r\n"),
    signal.clone(),
  );
  let got: u8[] = [];
  let end: i64 = -1;
  while (end < 0) {
    if ((got.length as i64) > 65536)
      throw new IoError("the event stream's head is over 64 KiB");
    const more = await Http1.more(
      conn,
      signal,
      "the event stream's headers ended",
    );
    Http1.append(got, more);
    end = Http1.headEnd(got, 0);
  }
  const lines = new TextDecoder().decode(Http1.take(got, 0, end)).split("\r\n");
  const parts = lines[0].split(" ");
  const status = parts.length >= 2 ? Http1.digits(parts[1]) : -1;
  if (!lines[0].startsWith("HTTP/1.") || status < 100)
    throw new IoError(
      "the event stream's status line '" + lines[0] + "' isn't HTTP/1.x",
    );
  const headers = Http1.parseFields(lines);
  if (headers === null)
    throw new IoError("the event stream's headers are malformed");
  if (status !== 200)
    return (
      "!can't open an EventSource to '" +
      url +
      "': the server answered " +
      String(status)
    );
  const type = (headers.get("content-type") ?? "")
    .split(";")[0]
    .trim()
    .toLowerCase();
  if (type !== "text/event-stream")
    return (
      "!can't open an EventSource to '" +
      url +
      "': the server's answer is '" +
      type +
      "', not text/event-stream"
    );
  const coding = headers.get("transfer-encoding");
  return {
    conn: conn,
    rest: Http1.take(got, end + 4, got.length as i64),
    chunked: coding !== null && Http1.hasToken(coding, "chunked"),
  };
}

// Reads the stream's events until it ends, close() is called, or the loop stops reading: whether
// it gave any.
async function __sseRead(
  conn: TcpStream,
  start: u8[],
  chunked: boolean,
  state: shared<__sseState>,
  incoming: Channel<MessageEvent>,
): Promise<boolean> {
  let raw = start;
  let gave = false;
  let body: u8[] = [];
  // In chunks, the bytes left of the chunk being read, or -1 when its size line is next.
  let left: i64 = -1;
  let parse: __sseParse = {
    type: "",
    data: "",
    sawData: false,
    cr: false,
    begun: false,
    line: [],
  };
  const stop = state.stop.signal.clone();
  while (true) {
    if (chunked) left = __sseUnchunk(raw, body, left);
    else Http1.append(body, raw.splice(0));
    let events = __sseLines(parse, body.splice(0), state.clone());
    while (events.length > 0) {
      const e = events.shift()!;
      const ok = await __sseSend(incoming, e, stop.clone());
      if (!ok) return gave;
      gave = true;
    }
    if (left === -2) return gave;
    const more = await __sseMore(conn, stop.clone());
    if (more.length === 0) return gave;
    Http1.append(raw, more);
  }
}

async function __sseSend(
  incoming: Ref<Channel<MessageEvent>>,
  e: MessageEvent,
  stop: AbortSignal,
): Promise<boolean> {
  try {
    await incoming.send(e, stop);
    return true;
  } catch (e) {
    return false;
  }
}

// The next bytes, nothing once the stream ends, breaks, or close() is called.
async function __sseMore(
  conn: Ref<TcpStream>,
  stop: AbortSignal,
): Promise<u8[]> {
  try {
    const got = await Http1.readBy(conn, stop, 0);
    if (got === null) return [];
    return got;
  } catch (e) {
    return [];
  }
}

// Moves the data of whole or partial chunks from raw to body: the bytes left of the chunk being
// read, -1 when a size line is next, or -2 once the last chunk came or the framing broke.
function __sseUnchunk(raw: Mut<u8[]>, body: Mut<u8[]>, start: i64): i64 {
  let left = start;
  while (true) {
    if (left < 0) {
      const eol = Http1.lineEnd(raw, 0);
      if (eol < 0) return raw.length > 4096 ? -2 : -1;
      const line = new TextDecoder()
        .decode(Http1.take(raw, 0, eol))
        .split(";")[0]
        .trim();
      const size = Http1.hex(line);
      const rest = raw.splice(eol + 2);
      raw.splice(0);
      Http1.append(raw, rest);
      if (size <= 0) return -2;
      // The size counts the CR LF after the data too, which is dropped below.
      left = size + 2;
    }
    if (raw.length === 0) return left;
    const n = (raw.length as i64) < left ? (raw.length as i64) : left;
    const rest = raw.splice(n);
    let piece = raw.splice(0);
    Http1.append(raw, rest);
    left -= n;
    // Only the data goes to the body: the chunk's trailing CR LF is the last 2 of its count.
    const data = left >= 2 ? n : n - (2 - left);
    if (data > 0) {
      piece.splice(data);
      Http1.append(body, piece);
    }
    if (left > 0) return left;
    left = -1;
  }
}

// The events whole lines of the stream finish, as the HTML standard reads them: lines end at
// CR LF, CR or LF; a line starting ':' is a comment; a field's value follows its colon and one
// space; a blank line dispatches what data and event lines gathered. id sets the last event ID,
// unless it holds a NUL, and retry the reconnection delay, when it is all digits.
function __sseLines(
  parse: Mut<__sseParse>,
  bytes: u8[],
  state: shared<__sseState>,
): MessageEvent[] {
  let out: MessageEvent[] = [];
  for (const b of bytes) {
    if (b === 10 && parse.cr) {
      parse.cr = false;
      continue;
    }
    parse.cr = b === 13;
    if (b !== 10 && b !== 13) {
      parse.line.push(b);
      continue;
    }
    let line = new TextDecoder().decode(parse.line.splice(0));
    if (!parse.begun) {
      parse.begun = true;
      if (line.startsWith("﻿")) line = line.slice(1);
    }
    if (line.length === 0) {
      if (parse.sawData) {
        let data = parse.data.clone();
        if (data.endsWith("\n")) data = data.slice(0, (data.length as i64) - 1);
        const lastId = state.info.update((i) => i.lastId.clone());
        out.push({
          type: parse.type.length > 0 ? parse.type.clone() : "message",
          data: data,
          lastEventId: lastId,
        });
      }
      parse.type = "";
      parse.data = "";
      parse.sawData = false;
      continue;
    }
    if (line.startsWith(":")) continue;
    const colon = line.indexOf(":");
    const field = colon < 0 ? line.clone() : line.slice(0, colon);
    let value = colon < 0 ? "" : line.slice(colon + 1);
    if (value.startsWith(" ")) value = value.slice(1);
    if (field === "data") {
      parse.data = parse.data + value + "\n";
      parse.sawData = true;
    } else if (field === "event") parse.type = value;
    else if (field === "id") {
      if (!value.includes("\x00"))
        state.info.update((i) => {
          i.lastId = value.clone();
        });
    } else if (field === "retry") {
      const ms = Http1.digits(value);
      if (ms >= 0 && value.length > 0)
        state.info.update((i) => {
          i.retry = ms;
        });
    }
  }
  return out;
}
