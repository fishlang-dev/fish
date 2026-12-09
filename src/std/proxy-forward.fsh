
// Hop-by-hop headers, which RFC 9110 says a proxy doesn't pass on, and those fetch sets itself or
// undoes by decoding the body.
function __proxyDropped(name: string): boolean {
  return ["connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade", "te", "trailer", "host", "content-length", "content-encoding"].includes(name);
}
function __proxyHeaders(given: Ref<Headers>): Headers {
  let out = new Headers();
  for (let i: usize = 0; i < given.names.length; i++) if (!__proxyDropped(given.names[i])) out.append(given.names[i].clone(), given.__values[i].clone());
  return out;
}
// The request's path and query, as its target was written.
function __proxyTarget(url: string): string {
  const scheme = url.indexOf("://");
  const at = url.indexOf("/", scheme < 0 ? 0 : scheme + 3);
  return at < 0 ? "/" : url.slice(at);
}
// A request sent on to the service at `base`, the same path and query, method, headers and body,
// with the X-Forwarded headers added, and its answer given back as it came, redirects included;
// a service that can't be reached is a 502. std:proxy's proxyTo and `fishc proxy` forward this way.
async function __proxyForward(base: string, req: Request): Promise<Response> {
  let headers = __proxyHeaders(req.headers);
  const host = req.headers.get("host");
  if (host !== null) headers.set("x-forwarded-host", host);
  if (req.remoteAddr !== "") headers.append("x-forwarded-for", req.remoteAddr.clone());
  headers.set("x-forwarded-proto", req.url.startsWith("https:") ? "https" : "http");
  const method = req.method.clone();
  let body: u8[] | null = null;
  if (method !== "GET" && method !== "HEAD") body = await req.bytes();
  try {
    const url = (base.endsWith("/") ? base.slice(0, -1) : base) + __proxyTarget(req.url);
    let init: RequestInit = { method, headers, redirect: "manual" };
    if (body !== null) init.body = body!;
    const res = await fetch(url, init);
    const kept = __proxyHeaders(res.headers);
    const status = res.status;
    const bytes = await res.bytes();
    return new Response(bytes.length === 0 ? null : bytes, { status, headers: kept });
  } catch (e) {
    return new Response("Bad Gateway: " + e.message + "\n", { status: 502 });
  }
}
