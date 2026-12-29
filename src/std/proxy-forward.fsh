// Hop-by-hop headers, which RFC 9110 says a proxy doesn't pass on, and those fetch sets itself or
// undoes by decoding the body.
function __proxyDropped(name: string): boolean {
  return [
    "connection",
    "keep-alive",
    "proxy-connection",
    "proxy-authenticate",
    "proxy-authentication-info",
    "proxy-authorization",
    "transfer-encoding",
    "upgrade",
    "te",
    "trailer",
    "host",
    "content-length",
    "content-encoding",
  ].includes(name);
}
function __proxyHeaders(given: Ref<Headers>): Headers {
  let listed: string[] = [];
  for (let i: usize = 0; i < given.names.length; i++) {
    if (given.names[i] !== "connection") continue;
    for (const part of given.__values[i].split(",")) {
      const name = part.trim().toLowerCase();
      if (name.length > 0 && !listed.includes(name)) listed.push(name);
    }
  }
  let out = new Headers();
  for (let i: usize = 0; i < given.names.length; i++) {
    const name = given.names[i];
    if (!__proxyDropped(name) && !listed.includes(name))
      out.append(name.clone(), given.__values[i].clone());
  }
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
  if (req.remoteAddr !== "")
    headers.append("x-forwarded-for", req.remoteAddr.clone());
  headers.set(
    "x-forwarded-proto",
    req.url.startsWith("https:") ? "https" : "http",
  );
  const method = req.method.clone();
  let body: u8[] | null = null;
  if (method !== "GET" && method !== "HEAD") body = await req.bytes();
  try {
    const url =
      (base.endsWith("/") ? base.slice(0, -1) : base) + __proxyTarget(req.url);
    let init: RequestInit = { method, headers, redirect: "manual" };
    if (body !== null) init.body = body!;
    const res = await fetch(url, init);
    const kept = __proxyHeaders(res.headers);
    const status = res.status;
    const bytes = await res.bytes();
    return new Response(bytes.length === 0 ? null : bytes, {
      status,
      headers: kept,
    });
  } catch (e) {
    return new Response("Bad Gateway: " + e.message + "\n", { status: 502 });
  }
}

// Shadow traffic: each request is answered by the service at `base`, and a read-only one (GET,
// HEAD, OPTIONS) is also run through `ours`, the port, whose answer is compared with the service's
// and thrown away. A difference in status, content type or body, JSON compared by value, is given
// to `report` as one line. Requests that change something reach only the service, once.
function __proxyMirrored(method: string): boolean {
  return method === "GET" || method === "HEAD" || method === "OPTIONS";
}
// JSON text with every object's keys sorted, so two encodings of one value compare equal.
function __proxyCanonical(v: Ref<JsonValue>): string {
  if (v instanceof Map) {
    let keys: string[] = [];
    for (const [k, _] of v) keys.push(k.clone());
    keys.sort();
    let parts: string[] = [];
    for (const k of keys)
      parts.push(JSON.stringify(k) + ":" + __proxyCanonical(v.get(k)!));
    return "{" + parts.join(",") + "}";
  }
  if (Array.isArray(v)) {
    let parts: string[] = [];
    for (const x of v) parts.push(__proxyCanonical(x));
    return "[" + parts.join(",") + "]";
  }
  return JSON.stringify(v);
}
function __proxyComparable(body: string, type: string): string {
  if (!type.includes("json")) return body;
  try {
    const v = JSON.parse(body);
    return __proxyCanonical(v);
  } catch (_e) {
    return body;
  }
}
function __proxyShort(s: string): string {
  return s.length > 200
    ? JSON.stringify(s.slice(0, 200)) + "..."
    : JSON.stringify(s);
}
// What differs between the port's answer and the service's, or "" when nothing does.
function __proxyDifference(
  oursStatus: i64,
  oursType: string,
  oursBody: string,
  theirsStatus: i64,
  theirsType: string,
  theirsBody: string,
): string {
  if (oursStatus !== theirsStatus)
    return (
      "status " +
      String(oursStatus) +
      " here, " +
      String(theirsStatus) +
      " there"
    );
  const here = oursType.split(";")[0].trim().toLowerCase();
  const there = theirsType.split(";")[0].trim().toLowerCase();
  if (here !== there)
    return (
      "content-type " +
      JSON.stringify(here) +
      " here, " +
      JSON.stringify(there) +
      " there"
    );
  if (
    __proxyComparable(oursBody, here) !== __proxyComparable(theirsBody, there)
  )
    return (
      "body " +
      __proxyShort(oursBody) +
      " here, " +
      __proxyShort(theirsBody) +
      " there"
    );
  return "";
}
async function __proxySend(
  handler: ServeHandler,
  req: Request,
): Promise<Response> {
  const res = await handler(req);
  return res;
}
async function __proxyShadow(
  base: string,
  ours: ServeHandler,
  req: Request,
  report: (line: string) => void,
): Promise<Response> {
  const method = req.method.clone();
  if (!__proxyMirrored(method)) {
    const res = await __proxyForward(base, req);
    return res;
  }
  const target = __proxyTarget(req.url);
  const theirs = await __proxyForward(base, req.clone());
  const status = theirs.status;
  const kept = theirs.headers.clone();
  const type = theirs.headers.get("content-type") ?? "";
  const bytes = await theirs.bytes();
  const body = new TextDecoder().decode(bytes);
  let line = "";
  try {
    const mine = await spawn(__proxySend(ours, req)).join();
    const mineStatus = mine.status;
    const mineType = mine.headers.get("content-type") ?? "";
    const mineBody = await mine.text();
    line = __proxyDifference(
      mineStatus,
      mineType,
      mineBody,
      status,
      type,
      body,
    );
  } catch (e) {
    line = "panicked here: " + e.message;
  }
  if (line !== "") report(method + " " + target + ": " + line);
  return new Response(bytes.length === 0 ? null : bytes, {
    status,
    headers: kept,
  });
}
