
// Fetches a URL over HTTP/1.1, or HTTPS, one connection per request, as the Fetch API does,
// speaking HTTP/2 when an https: server's ALPN picks it: a
// 4xx or 5xx is a response, not an error, and a redirect is returned rather than followed.
async function fetch(input: string | Request | URL, init?: RequestInit): Promise<Response> throws IoError | AbortError {
  const unix = init !== null ? init.unix : null;
  const ca = init !== null ? __fetchTls(init) : "";
  let req = __urlFetchRequest(input, init);
  if (!req.__streaming()) await req.__drain();
  const to = __urlFetchAddress(req.url);
  let traced = __traceFetch(req.method.clone(), to.url.clone(), to.host.clone(), to.port);
  const parent = __traceHeader(traced);
  if (parent.length > 0) req.headers.set("traceparent", parent);
  if (!req.headers.has("accept-encoding")) req.headers.set("accept-encoding", __fetchCodings());
  try {
    let res = await __fetchOver(req, to, unix, ca);
    __fetchDecode(res);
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
  const streaming = req.__streaming();
  const sent = Http1.requestBytes(req, to.authority, to.path, streaming);
  let conn: TcpStream;
  if (unix !== null) conn = await TcpStream.unix(unix, signal.clone());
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
