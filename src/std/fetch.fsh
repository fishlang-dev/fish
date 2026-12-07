
// Fetches a URL over HTTP/1.1, or HTTPS, one connection per request, as the Fetch API does,
// speaking HTTP/2 when an https: server's ALPN picks it: a
// 4xx or 5xx is a response, not an error, and a redirect is returned rather than followed.
async function fetch(input: string | Request | URL, init?: RequestInit): Promise<Response> throws IoError | AbortError {
  const unix = init !== null ? init.unix : null;
  const ca = init !== null ? init.tls?.ca ?? "" : "";
  let req = __urlFetchRequest(input, init);
  await req.__drain();
  const to = __urlFetchAddress(req.url);
  let traced = __traceFetch(req.method.clone(), to.url.clone(), to.host.clone(), to.port);
  const parent = __traceHeader(traced);
  if (parent.length > 0) req.headers.set("traceparent", parent);
  try {
    const res = await __fetchOver(req, to, unix, ca);
    __traceFetched(traced, res.status);
    return res;
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

// fetch's exchange, once its request is whole and its URL read.
async function __fetchOver(req: Request, to: { host: string; port: i64; secure: boolean; authority: string; path: string; url: string }, unix: string | null, ca: string): Promise<Response> throws IoError | AbortError {
  const signal = req.signal.clone();
  const sent = Http1.requestBytes(req, to.authority, to.path);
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
  let res = await Http1.receive(conn, req.method === "HEAD", signal);
  res.url = to.url;
  return res;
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
