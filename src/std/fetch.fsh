
// Fetches a URL over HTTP/1.1, or HTTPS, as the Fetch API does, keeping HTTP/1.1 connections alive
// for the next request to the same origin unless init says keepalive: false, and speaking HTTP/2
// when an https: server's ALPN picks it: a
// 4xx or 5xx is a response, not an error, and a redirect is followed unless redirect says otherwise.
async function fetch(input: string | Request | URL, init?: RequestInit): Promise<Response> throws IoError | AbortError {
  const unix = init !== null ? init.unix : null;
  const ca = init !== null ? __fetchTls(init) : "";
  const keep = init !== null ? init.keepalive !== false : true;
  const jar = init !== null && init.cookieJar !== null ? init.cookieJar!.clone() : null;
  let req = __urlFetchRequest(input, init);
  if (!req.__streaming()) await req.__drain();
  const taping = __fetchTapeMode();
  if (taping === 1) return __fetchReplay(req.method.clone(), req.url.clone());
  const method = req.method.clone();
  const asked = req.url.clone();
  const to = __urlFetchAddress(req.url);
  let traced = __traceFetch(req.method.clone(), to.url.clone(), to.host.clone(), to.port);
  const parent = __traceHeader(traced);
  if (parent.length > 0) req.headers.set("traceparent", parent);
  if (!req.headers.has("accept-encoding")) req.headers.set("accept-encoding", __fetchCodings());
  try {
    let res = await __fetchFollow(req, unix, ca, keep, jar);
    __fetchDecode(res);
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
type __FetchExchange = { method: string; url: string; final: string; status: i64; statusText: string; headers: string[][]; body: string; base64: boolean };

// What a cassette scrubs before keeping an exchange: secret values wherever they appear, and the
// values of the response headers and URL query parameters named, in lowercase.
type __FetchScrub = { secrets: string[]; headers: string[]; params: string[] };

// The cassette std:cassette put in: recording, or replaying the exchanges it read, each at most
// once and in order.
type __FetchTape = { path: string; recording: boolean; exchanges: __FetchExchange[]; played: boolean[]; scrub: __FetchScrub };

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
  return __fetchTapes.update((t): i64 => t.length === 0 ? 0 : t[0].recording ? 2 : 1);
}

// The first exchange not yet replayed with the request's method and scrubbed URL, as a Response.
// The error names the scrubbed URL, so a secret in it isn't printed either.
function __fetchReplay(method: string, url: string): Response throws IoError {
  const found = __fetchTapes.update((t): __FetchExchange | string => {
    if (t.length === 0) return "can't fetch '" + url + "': its cassette was taken out";
    const key = __fetchScrubbedUrl(t[0].scrub, url);
    for (let i: usize = 0; i < t[0].exchanges.length; i++) {
      if (!t[0].played[i] && t[0].exchanges[i].method === method && t[0].exchanges[i].url === key) {
        t[0].played[i] = true;
        return t[0].exchanges[i].clone();
      }
    }
    return "can't fetch '" + key + "': the cassette '" + t[0].path + "' has no recorded " + method + " of it left to replay; delete the cassette to record it again";
  });
  if (typeof found === "string") throw new IoError(found);
  let headers = new Headers();
  for (const pair of found.headers) if (pair.length === 2) headers.append(pair[0], pair[1]);
  let bytes: u8[] = [];
  if (found.base64) {
    try {
      bytes = u8.fromBase64(found.body);
    } catch (e) {
      throw new IoError("can't replay " + method + " '" + found.url + "': its recorded body isn't valid base64");
    }
  } else bytes = new TextEncoder().encode(found.body);
  let res = new Response(bytes, { status: found.status, statusText: found.statusText, headers });
  res.url = found.final.clone();
  res.redirected = found.final !== found.url;
  return res;
}

// Keeps a response fetch gave, scrubbed, in the cassette being recorded.
function __fetchRecord(method: string, url: string, res: Ref<Response>): void {
  const scrub = __fetchTapes.update((t): __FetchScrub | null => t.length === 0 ? null : { secrets: t[0].scrub.secrets.clone(), headers: t[0].scrub.headers.clone(), params: t[0].scrub.params.clone() });
  if (scrub === null) return;
  let headers: string[][] = [];
  for (const [name, value] of res.headers.entries()) headers.push([name, scrub.headers.includes(name) ? "[scrubbed]" : __fetchScrubbed(scrub, value)]);
  const bytes = res.__bytes();
  const text = new TextDecoder().decode(bytes);
  const back = new TextEncoder().encode(text);
  let utf8 = back.length === bytes.length;
  for (let i: usize = 0; utf8 && i < back.length; i++) utf8 = back[i] === bytes[i];
  const one: __FetchExchange = { method: method, url: __fetchScrubbedUrl(scrub, url), final: __fetchScrubbedUrl(scrub, res.url.clone()), status: res.status, statusText: __fetchScrubbed(scrub, res.statusText.clone()), headers: headers, body: utf8 ? __fetchScrubbed(scrub, text) : bytes.toBase64(), base64: !utf8 };
  __fetchTapes.update((t) => {
    if (t.length === 0) return;
    t[0].exchanges.push(one);
    t[0].played.push(true);
  });
}

// Text with every secret replaced by [scrubbed].
function __fetchScrubbed(scrub: Ref<__FetchScrub>, text: string): string {
  let out = text;
  for (const secret of scrub.secrets) if (secret.length > 0) out = out.replaceAll(secret, "[scrubbed]");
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
    parts.push(eq >= 0 && scrub.params.includes(name) ? pair.slice(0, eq + 1) + "[scrubbed]" : pair);
  }
  return __fetchScrubbed(scrub, url.slice(0, at + 1) + parts.join("&"));
}

// What a typed router client's method throws: the status a request was answered with and the text
// it came with, or status 0 and why when no answer came or it wasn't the JSON its type reads.
class ClientError extends Error {
  status: i64;
  body: string;
  constructor(status: i64, body: string) {
    super(status === 0 ? body : "request failed with " + String(status) + ": " + body);
    this.name = "ClientError";
    this.status = status;
    this.body = body;
  }
}

// A typed router client's request: `path` below `base`, with a JSON body when there is one,
// answered ok or thrown as a ClientError.
async function __routerClientSend(base: string, method: string, path: string, body: string | null): Promise<Response> throws ClientError {
  let headers = new Headers();
  if (body !== null) headers.set("content-type", "application/json");
  const init: RequestInit = body === null ? { method, headers } : { method, headers, body };
  let res: Response;
  try {
    res = await fetch((base.endsWith("/") ? base.slice(0, -1) : base) + path, init);
  } catch (e) {
    throw new ClientError(0, e.message);
  }
  if (!res.ok) {
    const text = await res.text();
    throw new ClientError(res.status, text);
  }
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
async function __fetchFollow(first: Request, unix: string | null, ca: string, keep: boolean, jar: CookieJar | null): Promise<Response> throws IoError | AbortError {
  let req = first;
  const url = req.url.clone();
  // A streamed body is read as it is sent, so only a 303, which drops it, can be followed.
  const streamed = req.__streaming();
  let hops = 0;
  while (true) {
    const to = __urlFetchAddress(req.url.clone());
    const origin = (to.secure ? "https " : "http ") + to.host + " " + String(to.port);
    const proxy = unix === null ? __fetchProxy(to.secure, to.host.clone(), to.port) : null;
    let one = req.clone();
    if (proxy !== null && !to.secure && proxy.auth.length > 0) one.headers.set("proxy-authorization", proxy.auth.clone());
    if (jar !== null) {
      const kept = jar.getCookieString(to.url.clone());
      const own = one.headers.get("cookie");
      if (kept.length > 0) one.headers.set("cookie", own === null ? kept : own + "; " + kept);
    }
    let res = await __fetchOver(one, to, unix, ca, keep, proxy);
    if (jar !== null) for (const line of res.headers.getSetCookie()) jar.setCookie(line, res.url.clone());
    res.redirected = hops > 0;
    const location = res.headers.get("location");
    if (location === null) return res;
    const status = res.status;
    if (req.redirect === "manual" || (status !== 301 && status !== 302 && status !== 303 && status !== 307 && status !== 308)) return res;
    if (req.redirect === "error") throw new IoError("can't fetch '" + url + "': it redirected with a " + String(status) + ", and redirect is \"error\"");
    if (hops >= 20) throw new IoError("can't fetch '" + url + "': it redirected more than 20 times");
    if (streamed && status !== 303) throw new IoError("can't fetch '" + url + "': it redirected with a " + String(status) + ", and its streamed body can't be sent again");
    hops++;
    let next = "";
    try {
      next = new URL(location, res.url).href;
    } catch (e) {
      throw new IoError("can't fetch '" + url + "': it redirected to '" + location + "', which isn't a valid URL");
    }
    const there = __urlFetchAddress(next.clone());
    if (origin !== (there.secure ? "https " : "http ") + there.host + " " + String(there.port)) {
      for (const name of ["authorization", "cookie", "proxy-authorization"]) req.headers.delete(name);
    }
    if (((status === 301 || status === 302) && req.method === "POST") || (status === 303 && (streamed || (req.method !== "GET" && req.method !== "HEAD")))) {
      req.method = "GET";
      req.__setBody("");
      for (const name of ["content-encoding", "content-language", "content-location", "content-type"]) req.headers.delete(name);
    }
    req.url = next;
  }
}

// fetch's exchange, once its request is whole and its URL read.
async function __fetchOver(req: Request, to: { host: string; port: i64; secure: boolean; authority: string; path: string; url: string }, unix: string | null, ca: string, keep: boolean, proxy: __fetchProxied | null): Promise<Response> throws IoError | AbortError {
  const signal = req.signal.clone();
  const streaming = req.__streaming();
  // A request through a proxy names the whole URL, unless it goes through a CONNECT tunnel.
  const sent = Http1.requestBytes(req, to.authority, proxy !== null && !to.secure ? to.url.clone() : to.path.clone(), keep, streaming);
  const via = proxy !== null ? proxy.host + " " + String(proxy.port) : "";
  const key = (to.secure ? "https " : "http ") + to.authority + " " + (unix ?? "") + " " + ca + " " + via;
  // A streamed body is read as it is sent, so it can't be sent again: it never goes over a kept
  // connection, whose failure would have it retried, and takes a new one.
  if (keep && !streaming) {
    const reused = await __fetchReused(key.clone(), sent.clone(), req.method === "HEAD", signal.clone(), to.url.clone());
    if (reused !== null) return reused;
  }
  let conn: TcpStream;
  if (unix !== null) conn = await TcpStream.unix(unix, signal.clone());
  else if (proxy !== null) conn = await __fetchThrough(proxy, to.secure, to.host.clone(), to.port, signal.clone());
  else conn = await TcpStream.connect(to.host, to.port, signal.clone());
  if (to.secure) {
    const chosen = await __tlsClientOffering(conn, to.host, ca, "h2,http/1.1", signal.clone());
    if (chosen === "h2") {
      // ponytail: HTTP/2 sends a streamed body once it has all of it; DATA frames as the stream
      // gives chunks would need Http2.exchange to take a stream.
      if (streaming) await req.__drain();
      const reply = await Http2.exchange(conn, "https", req.method, to.authority, to.path, req.headers, req.__bytes(), signal.clone());
      let body = reply.body;
      if (req.method === "HEAD") body = [];
      let res = new Response(body, { status: reply.status, headers: reply.headers });
      res.url = to.url;
      return res;
    }
  }
  await conn.write(sent, signal.clone());
  if (streaming) {
    const body = req.body;
    if (body !== null) await __fetchChunked(conn, body, signal);
  }
  let res = await Http1.receive(conn.clone(), req.method === "HEAD", signal);
  if (keep) __fetchKeep(key, conn, res, req.method === "HEAD");
  res.url = to.url;
  return res;
}

// fetch's idle HTTP/1.1 connections, oldest first, each under its origin's key: scheme,
// authority, unix socket path and CA. Lazy, since a top-level const is otherwise computed while
// compiling, and a connection can't be.
type __fetchIdle = { key: string; conn: TcpStream; since: i64 };
const __fetchPool = lazy(() => new Lock<__fetchIdle[]>([]));

// A response over a connection an earlier fetch kept alive, or null when none is open, or the one
// tried fails before any response: a server may close an idle connection as the request goes out,
// and then nothing was answered, so the request goes again on a new connection, as Go's does.
async function __fetchReused(key: string, sent: u8[], head: boolean, signal: AbortSignal, url: string): Promise<Response | null> throws IoError | AbortError {
  const conn = await __fetchKept(key.clone());
  if (conn === null) return null;
  try {
    await conn.write(sent, signal.clone());
    let res = await Http1.receive(conn.clone(), head, signal);
    __fetchKeep(key, conn, res, head);
    res.url = url;
    return res;
  } catch (e) {
    if (e instanceof IoError && (e.code === "ECONNRESET" || e.code === "EPIPE" || e.message.startsWith("the connection closed before the response's headers"))) return null;
    throw e;
  }
}

// The newest idle connection kept for key that is still open, or null.
async function __fetchKept(key: string): Promise<TcpStream | null> {
  while (true) {
    const conn = __fetchTake(key.clone());
    if (conn === null) return null;
    const quiet = await __fetchQuiet(conn);
    if (quiet) return conn;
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

// Whether a kept connection is open with nothing waiting on it: a read timing out within a
// millisecond finds it so, where one ending or giving bytes finds the server closed it or sent
// what no request asked for.
async function __fetchQuiet(conn: Ref<TcpStream>): Promise<boolean> {
  try {
    conn.setReadTimeout(1);
    await conn.read(1);
    return false;
  } catch (e) {
    try {
      conn.setReadTimeout(0);
    } catch (again) {
      return false;
    }
    return e instanceof IoError && e.code === "ETIMEDOUT";
  }
}

// Keeps conn for the next fetch to key when its response leaves it reusable: framed by its length
// or chunks, or with no body, and not ending with Connection: close. An origin keeps at most 8
// idle connections and the pool 64, the oldest closed first.
function __fetchKeep(key: string, conn: TcpStream, res: Ref<Response>, head: boolean): void {
  const said = res.headers.get("connection");
  if (res.status === 101 || (said !== null && Http1.hasToken(said, "close"))) return;
  if (!head && res.status !== 204 && res.status !== 304 && !res.headers.has("content-length") && !res.headers.has("transfer-encoding")) return;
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

// fetch's request: a Request given, with what init sets in place of its own.
function __urlFetchRequest(input: string | Request | URL, init?: RequestInit): Request {
  if (typeof input === "string") return new Request(input, init);
  if (input instanceof URL) return new Request(input.href, init);
  let req = input;
  if (init !== null) {
    const m = init.method;
    if (m !== null) req.method = m.toUpperCase();
    const h = init.headers;
    if (h !== null) req.headers = h;
    const b = init.body;
    if (b !== null) req.__setBody(b);
    const s = init.signal;
    if (s !== null) req.signal = s;
    const r = init.redirect;
    if (r !== null) req.redirect = r;
  }
  return req;
}

// Where an http: or https: URL points: host and port to connect to, the Host header, the path and query
// sent, and the URL without its fragment.
function __urlFetchAddress(url: string): { host: string; port: i64; secure: boolean; authority: string; path: string; url: string } throws IoError {
  const parsed = __urlFetchTarget(url);
  if (typeof parsed === "string") throw new IoError("can't fetch '" + url + "': " + parsed);
  const authority = parsed.port >= 0 ? parsed.host + ":" + String(parsed.port) : parsed.host.clone();
  const query = parsed.hasQuery ? "?" + parsed.query : "";
  // An IPv6 host connects without the brackets it has in the URL and the Host header.
  const host = parsed.host.startsWith("[") ? parsed.host.slice(1, (parsed.host.length as i64) - 1) : parsed.host.clone();
  const secure = parsed.scheme === "https";
  return { host: host, port: parsed.port >= 0 ? parsed.port : secure ? 443 : 80, secure: secure, authority: authority, path: __urlPathText(parsed) + query, url: __urlHref(parsed, parsed.hasQuery ? parsed.query.clone() : null, false) };
}

// An HTTP proxy: its address, and the Proxy-Authorization its URL's user name and password make,
// or "".
type __fetchProxied = { host: string; port: i64; auth: string };

// The proxy the environment names for a URL's scheme, http_proxy or HTTP_PROXY for http: and
// https_proxy or HTTPS_PROXY for https:, the lowercase name first as curl and undici read them, or
// null when none is named or no_proxy or NO_PROXY covers the host. A proxy written without a
// scheme is an http: one.
function __fetchProxy(secure: boolean, host: string, port: i64): __fetchProxied | null throws IoError {
  let given = __traceEnv(secure ? "https_proxy" : "http_proxy");
  if (given.length === 0) given = __traceEnv(secure ? "HTTPS_PROXY" : "HTTP_PROXY");
  if (given.length === 0) return null;
  let skip = __traceEnv("no_proxy");
  if (skip.length === 0) skip = __traceEnv("NO_PROXY");
  if (__fetchBypass(skip, host, port)) return null;
  const parsed = __urlParse(given.includes("://") ? given.clone() : "http://" + given, null);
  if (typeof parsed === "string" || !parsed.hasHost || parsed.host.length === 0) throw new IoError("can't use the proxy '" + given + "': it isn't a valid URL");
  if (parsed.scheme !== "http") throw new IoError("can't use the proxy '" + given + "': only http: proxies are supported");
  let auth = "";
  if (parsed.username.length > 0 || parsed.password.length > 0) {
    let pair = __urlPercentDecode(new TextEncoder().encode(parsed.username));
    pair.push(58);
    for (const b of __urlPercentDecode(new TextEncoder().encode(parsed.password))) pair.push(b);
    auth = "Basic " + __arrayBase64Text(pair, false, true);
  }
  const name = parsed.host.startsWith("[") ? parsed.host.slice(1, (parsed.host.length as i64) - 1) : parsed.host.clone();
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
      if (entry.slice(close + 1).startsWith(":")) wanted = Http1.digits(entry.slice(close + 2));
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
async function __fetchThrough(proxy: Ref<__fetchProxied>, secure: boolean, host: string, port: i64, signal: AbortSignal): Promise<TcpStream> throws IoError | AbortError {
  const conn = await TcpStream.connect(proxy.host.clone(), proxy.port, signal.clone());
  if (!secure) return conn;
  const target = (host.includes(":") ? "[" + host + "]" : host) + ":" + String(port);
  let text = "CONNECT " + target + " HTTP/1.1\r\nhost: " + target + "\r\n";
  if (proxy.auth.length > 0) text = text + "proxy-authorization: " + proxy.auth + "\r\n";
  await conn.write(new TextEncoder().encode(text + "\r\n"), signal.clone());
  let got: u8[] = [];
  let end: i64 = -1;
  while (end < 0) {
    if ((got.length as i64) > 65536) throw new IoError("the proxy's answer to CONNECT is over 64 KiB");
    const more = await Http1.more(conn, signal, "the proxy answered CONNECT");
    for (const b of more) got.push(b);
    end = Http1.headEnd(got, 0);
  }
  const line = new TextDecoder().decode(Http1.take(got, 0, end)).split("\r\n")[0];
  const parts = line.split(" ");
  const status = parts.length >= 2 ? Http1.digits(parts[1]) : -1;
  if (status < 200 || status > 299) throw new IoError("the proxy refused a tunnel to " + target + ": " + line);
  return conn;
}

declare function fsh_rt_zlib_run(inflating: i64, bits: i64, level: i64, memLevel: i64, strategy: i64, dictionary: Ptr<u8>, words: i64, data: Ptr<u8>, length: i64, limit: i64, result: MutPtr<i64>): Ptr<u8>;
declare function fsh_rt_zlib_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_brotli_run(decoding: i64, params: Ptr<i64>, count: i64, data: Ptr<u8>, length: i64, limit: i64, result: MutPtr<i64>): Ptr<u8>;
declare function fsh_rt_brotli_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_brotli_ready(): i64;

// The codings fetch asks for when a request names none, as undici does: br only where libbrotli
// was linked, since a program built without it can't decode br.
function __fetchCodings(): string {
  return unsafe { fsh_rt_brotli_ready() } === 1 ? "gzip, deflate, br" : "gzip, deflate";
}

// A response's body decoded from the codings its Content-Encoding names, the last applied first.
// Content-Encoding and Content-Length then go, unlike the Fetch standard's, since they describe
// bytes the body no longer holds: a server sending the response on would mislabel it. A coding
// fetch doesn't know leaves the response as it came.
function __fetchDecode(res: Mut<Response>): void throws IoError {
  const named = res.headers.get("content-encoding");
  if (named === null || res.__streamed() || res.__bytes().length === 0) return;
  const codings = named.split(",");
  let body = res.__bytes().clone();
  for (let i = (codings.length as i64) - 1; i >= 0; i--) {
    const coding = codings[i as usize].trim().toLowerCase();
    if (coding === "" || coding === "identity") continue;
    if (coding !== "gzip" && coding !== "x-gzip" && coding !== "deflate" && coding !== "br") return;
    if (body.length > 0) body = __fetchDecoded(coding, body);
  }
  res.__setBody(body);
  res.headers.delete("content-encoding");
  res.headers.delete("content-length");
}

// One coding's bytes decoded whole. deflate is zlib's format, but some servers send it raw, which
// browsers accept too.
function __fetchDecoded(coding: string, body: Ref<u8[]>): u8[] throws IoError {
  if (coding === "br") {
    if (unsafe { fsh_rt_brotli_ready() } !== 1) throw new IoError("can't decode the response's br body: this program was built without libbrotli");
    return __fetchRun(coding, -1, body);
  }
  if (coding !== "deflate") return __fetchRun(coding, 47, body);
  const zlib = __fetchTry(15, body);
  return zlib !== null ? zlib : __fetchRun(coding, -15, body);
}

// zlib's inflate with windowBits bits, or brotli's decoder for -1, over the whole body.
function __fetchRun(coding: string, bits: i64, body: Ref<u8[]>): u8[] throws IoError {
  const { failed, bytes } = __fetchInflate(bits, body);
  if (failed) throw new IoError("can't decode the response's " + coding + " body: " + new TextDecoder().decode(bytes));
  return bytes;
}

function __fetchTry(bits: i64, body: Ref<u8[]>): u8[] | null {
  const { failed, bytes } = __fetchInflate(bits, body);
  if (failed) return null;
  return bytes;
}

// The decoded bytes, or the decoder's message when failed. The body is never empty here, so its
// first element can be pointed to.
function __fetchInflate(bits: i64, body: Ref<u8[]>): { failed: boolean; bytes: u8[] } {
  const none: u8[] = [0 as u8];
  const params: i64[] = [-1];
  let result: i64[] = [0, 0, 0];
  const done = bits === -1
    ? unsafe { fsh_rt_brotli_run(1, ptrOf(params[0]), 0, ptrOf(body[0]), body.length as i64, 9007199254740991, mutPtrOf(result[0])) }
    : unsafe { fsh_rt_zlib_run(1, bits, -1, 8, 0, ptrOf(none[0]), 0, ptrOf(body[0]), body.length as i64, 9007199254740991, mutPtrOf(result[0])) };
  let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
  if (bits === -1) {
    unsafe { fsh_rt_brotli_take(done, mutPtrOf(out[0])) };
  } else {
    unsafe { fsh_rt_zlib_take(done, mutPtrOf(out[0])) };
  }
  if (result[2] === 0) out = [];
  if (result[0] === 3) out = new TextEncoder().encode("it ends early");
  return { failed: result[0] !== 0, bytes: out };
}

// A streamed request body sent a chunk at a time as the stream gives them, then the last, empty
// chunk, which ends it.
async function __fetchChunked(conn: Ref<TcpStream>, body: ReadableStream<u8[]>, signal: Ref<AbortSignal>): Promise<void> throws IoError | AbortError {
  let chunks = body;
  for await (const chunk of chunks) {
    if (chunk.length === 0) continue;
    let framed = new TextEncoder().encode(Http1.hexOf(chunk.length as i64) + "\r\n");
    for (const b of chunk) framed.push(b);
    framed.push(13);
    framed.push(10);
    await conn.write(framed, signal.clone());
  }
  await conn.write(new TextEncoder().encode("0\r\n\r\n"), signal.clone());
}

// fetch's TLS options as the runtime takes them: the CA certificates, then, when there is more,
// the client's certificate, its key and "1" for insecure, each after a 0x01 byte.
function __fetchTls(init: Ref<RequestInit>): string throws IoError {
  const ca = init.tls?.ca ?? "";
  const cert = init.tls?.cert ?? "";
  const key = init.tls?.key ?? "";
  const insecure = init.tls?.insecure ?? false;
  if ((cert.length > 0) !== (key.length > 0)) throw new IoError("fetch's tls.cert and tls.key go together: give both for a client certificate");
  if (cert.length === 0 && !insecure) return ca;
  return ca + "\x01" + cert + "\x01" + key + "\x01" + (insecure ? "1" : "");
}
