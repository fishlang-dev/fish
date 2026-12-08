
// Fetches a URL over HTTP/1.1, or HTTPS, as the Fetch API does, keeping HTTP/1.1 connections alive
// for the next request to the same origin unless init says keepalive: false, and speaking HTTP/2
// when an https: server's ALPN picks it: a
// 4xx or 5xx is a response, not an error, and a redirect is followed unless redirect says otherwise.
async function fetch(input: string | Request | URL, init?: RequestInit): Promise<Response> throws IoError | AbortError {
  const unix = init !== null ? init.unix : null;
  const ca = init !== null ? init.tls?.ca ?? "" : "";
  const keep = init !== null ? init.keepalive !== false : true;
  let req = __urlFetchRequest(input, init);
  await req.__drain();
  const to = __urlFetchAddress(req.url);
  let traced = __traceFetch(req.method.clone(), to.url.clone(), to.host.clone(), to.port);
  const parent = __traceHeader(traced);
  if (parent.length > 0) req.headers.set("traceparent", parent);
  try {
    const res = await __fetchFollow(req, unix, ca, keep);
    __traceFetched(traced, res.status);
    return res;
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

// fetch's exchanges for a request whose body is whole: one, and one more for each redirect
// followed, at most 20 as the Fetch standard allows. As it says, a 301 or 302 to a POST and a 303
// to anything but GET or HEAD turn into a GET without the body or the headers describing it, and
// a redirect to another origin drops the credentials, Authorization, Cookie and
// Proxy-Authorization, as undici does.
async function __fetchFollow(first: Request, unix: string | null, ca: string, keep: boolean): Promise<Response> throws IoError | AbortError {
  let req = first;
  const url = req.url.clone();
  let hops = 0;
  while (true) {
    const to = __urlFetchAddress(req.url.clone());
    const origin = (to.secure ? "https " : "http ") + to.host + " " + String(to.port);
    let res = await __fetchOver(req.clone(), to, unix, ca, keep);
    res.redirected = hops > 0;
    const location = res.headers.get("location");
    if (location === null) return res;
    const status = res.status;
    if (req.redirect === "manual" || (status !== 301 && status !== 302 && status !== 303 && status !== 307 && status !== 308)) return res;
    if (req.redirect === "error") throw new IoError("can't fetch '" + url + "': it redirected with a " + String(status) + ", and redirect is \"error\"");
    if (hops >= 20) throw new IoError("can't fetch '" + url + "': it redirected more than 20 times");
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
    if (((status === 301 || status === 302) && req.method === "POST") || (status === 303 && req.method !== "GET" && req.method !== "HEAD")) {
      req.method = "GET";
      req.__setBody("");
      for (const name of ["content-encoding", "content-language", "content-location", "content-type"]) req.headers.delete(name);
    }
    req.url = next;
  }
}

// fetch's exchange, once its request is whole and its URL read.
async function __fetchOver(req: Request, to: { host: string; port: i64; secure: boolean; authority: string; path: string; url: string }, unix: string | null, ca: string, keep: boolean): Promise<Response> throws IoError | AbortError {
  const signal = req.signal.clone();
  const sent = Http1.requestBytes(req, to.authority, to.path, keep);
  const key = (to.secure ? "https " : "http ") + to.authority + " " + (unix ?? "") + " " + ca;
  if (keep) {
    const reused = await __fetchReused(key.clone(), sent.clone(), req.method === "HEAD", signal.clone(), to.url.clone());
    if (reused !== null) return reused;
  }
  let conn: TcpStream;
  if (unix !== null) conn = await TcpStream.unix(unix, signal.clone());
  else conn = await TcpStream.connect(to.host, to.port, signal.clone());
  if (to.secure) {
    const chosen = await __tlsClientOffering(conn, to.host, ca, "h2,http/1.1", signal.clone());
    if (chosen === "h2") {
      const reply = await Http2.exchange(conn, "https", req.method, to.authority, to.path, req.headers, req.__bytes(), signal.clone());
      let body = reply.body;
      if (req.method === "HEAD") body = [];
      let res = new Response(body, { status: reply.status, headers: reply.headers });
      res.url = to.url;
      return res;
    }
  }
  await conn.write(sent, signal.clone());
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
