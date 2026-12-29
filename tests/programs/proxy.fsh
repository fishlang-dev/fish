// case: proxy_strangler
// expect: 200 fish users
// expect: 201 old POST /orders?x=1 body=hi proto=http
// expect: 302 /elsewhere
// expect: 502
// A Router serves the routes ported so far and hands every other request to the service it
// replaces: the path, query, method and body go on, its answer comes back as it was, a redirect
// included, and a service that can't be reached is a 502.
import { proxyTo } from "std:proxy";
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/moved") {
      let res = new Response(null, { status: 302 });
      res.headers.set("location", "/elsewhere");
      return res;
    }
    const body = await req.text();
    return new Response(`old ${req.method} ${req.url.slice(req.url.indexOf("/", 8))} body=${body} proto=${req.headers.get("x-forwarded-proto") ?? ""}`, { status: 201 });
  }));
  while (found.port.load() === 0) await sleep(1);
  let app = new Router();
  app.get("/users", async (_req) => new Response("fish users"));
  app.notFound(proxyTo(`http://127.0.0.1:${found.port.load()}`));
  const a = await app.handle(new Request("http://h/users"));
  console.log(a.status, await a.text());
  const b = await app.handle(new Request("http://h/orders?x=1", { method: "POST", body: "hi" }));
  console.log(b.status, await b.text());
  const c = await app.handle(new Request("http://h/moved"));
  console.log(c.status, c.headers.get("location") ?? "");
  let gone = new Router();
  gone.notFound(proxyTo("http://127.0.0.1:1"));
  const d = await gone.handle(new Request("http://h/x"));
  console.log(d.status);
}
// case: proxy_shadow
// expect: 200 old /same
// expect: 200 {"b":1,"a":[1,2]}
// expect: 404 no
// expect: 201 old POST
// expect: 200 old /text
// expect: GET /gone: status 200 here, 404 there
// expect: GET /text: body "new /text" here, "old /text" there
// expect: port saw POST: false
// The service answers every request; the read-only ones are also run through the port and each
// difference reported, JSON bodies compared by value, so key order alone isn't one. A request that
// changes something reaches the service only.
import { shadowTo } from "std:proxy";
function json(text: string): Response {
  let res = new Response(text);
  res.headers.set("content-type", "application/json");
  return res;
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    if (req.path === "/json") return json('{"b":1,"a":[1,2]}');
    if (req.path === "/gone") return new Response("no", { status: 404 });
    if (req.method === "POST") return new Response("old POST", { status: 201 });
    return new Response("old " + req.path);
  }));
  while (found.port.load() === 0) await sleep(1);
  const posted = shared({ n: new Atomic(0) });
  const counted = posted.clone();
  let app = new Router();
  app.get("/same", async (_req) => new Response("old /same"));
  app.get("/json", async (_req) => json('{"a":[1,2],"b":1}'));
  app.get("/gone", async (_req) => new Response("here"));
  app.get("/text", async (_req) => new Response("new /text"));
  app.post("/orders", async (_req) => {
    counted.n.add(1);
    return new Response("new POST");
  });
  const lines = shared({ all: new Lock<string[]>([]) });
  const kept = lines.clone();
  const handler = shadowTo(app, `http://127.0.0.1:${found.port.load()}`, (line) => {
    kept.all.update((l) => { l.push(line); });
  });
  for (const asked of [{ method: "GET", path: "/same" }, { method: "GET", path: "/json" }, { method: "GET", path: "/gone" }, { method: "POST", path: "/orders" }, { method: "GET", path: "/text" }]) {
    const res = await handler(new Request("http://h" + asked.path, { method: asked.method }));
    console.log(res.status, await res.text());
  }
  for (const line of lines.all.update((l) => l.clone())) console.log(line);
  console.log("port saw POST:", posted.n.load() > 0);
}
// case: proxy_headers
// Through a real serve() connection, proxyTo strips hop-by-hop headers and Connection-listed
// headers in both directions, replaces client x-forwarded-host and x-forwarded-proto, and appends
// remoteAddr to x-forwarded-for.
// expect: req-dropped-all true
// expect: req-keep yes
// expect: req-xfh-replaced true
// expect: req-xff 203.0.113.5, 127.0.0.1
// expect: req-xfp http
// expect: res-leaked none
// expect: res-keep ok
import { proxyTo } from "std:proxy";
import { listen, type ListenInfo } from "std:net";

async function main(): Promise<void> throws IoError {
  const up = shared({ port: new Atomic(0) });
  const upSeen = up.clone();
  spawn(listen({ port: 0, hostname: "127.0.0.1", onListen: (info: ListenInfo) => { upSeen.port.store(info.port); } }, async (conn: TcpStream) => {
    try {
      let raw: u8[] = [];
      while (true) {
        const part = await conn.read(4096);
        if (part.length === 0) break;
        for (const b of part) raw.push(b);
        if (new TextDecoder().decode(raw).includes("\r\n\r\n")) break;
      }
      const text = new TextDecoder().decode(raw);
      const lines = text.slice(0, text.indexOf("\r\n\r\n")).split("\r\n");
      let hdrs = new Map<string, string>();
      for (let i: usize = 1; i < lines.length; i++) {
        const colon = lines[i].indexOf(":");
        if (colon > 0) {
          const k = lines[i].slice(0, colon).trim().toLowerCase();
          const v = lines[i].slice(colon + 1).trim();
          const prev = hdrs.get(k);
          hdrs.set(k, prev === undefined ? v : prev + ", " + v);
        }
      }
      const hopNames = [
        "keep-alive",
        "proxy-connection",
        "proxy-authenticate",
        "proxy-authentication-info",
        "proxy-authorization",
        "upgrade",
        "te",
        "trailer",
        "x-req-hop",
      ];
      let droppedAll = true;
      for (const h of hopNames) {
        if (hdrs.has(h)) droppedAll = false;
      }
      const body = [
        "dropped=" + String(droppedAll),
        "keep=" + (hdrs.get("x-keep") ?? ""),
        "xfh=" + (hdrs.get("x-forwarded-host") ?? ""),
        "xff=" + (hdrs.get("x-forwarded-for") ?? ""),
        "xfp=" + (hdrs.get("x-forwarded-proto") ?? ""),
      ].join("\n");
      const bodyBytes = new TextEncoder().encode(body);
      const resp = [
        "HTTP/1.1 200 OK",
        `Content-Length: ${bodyBytes.length}`,
        "Connection: close, X-Res-Hop",
        "X-Res-Hop: strip-me",
        "Keep-Alive: timeout=5",
        "Proxy-Connection: keep-alive",
        "Proxy-Authenticate: Basic",
        "Proxy-Authentication-Info: nextnonce=1",
        "TE: trailers",
        "Trailer: x-end",
        "Upgrade: h2c",
        "X-Res-Keep: ok",
        "",
        body,
      ].join("\r\n");
      await conn.write(new TextEncoder().encode(resp));
    } catch (_e) {}
  }));
  while (up.port.load() === 0) await sleep(1);

  const px = shared({ port: new Atomic(0) });
  const pxSeen = px.clone();
  const forward = proxyTo(`http://127.0.0.1:${up.port.load()}`);
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { pxSeen.port.store(info.port); } }, async (req: Request) => {
    return await forward(req);
  }));
  while (px.port.load() === 0) await sleep(1);

  const proxyHost = `127.0.0.1:${px.port.load()}`;
  let sock = await TcpStream.connect("127.0.0.1", px.port.load());
  const rawReq = [
    "GET /check HTTP/1.1",
    `Host: ${proxyHost}`,
    "Connection: close, X-Req-Hop",
    "X-Req-Hop: secret",
    "Keep-Alive: timeout=5",
    "Proxy-Connection: keep-alive",
    "Proxy-Authenticate: Basic",
    "Proxy-Authentication-Info: nextnonce=1",
    "Proxy-Authorization: Basic dXNlcjpwYXNz",
    "Upgrade: h2c",
    "TE: trailers",
    "Trailer: X-End",
    "X-Forwarded-Host: evil.example",
    "X-Forwarded-For: 203.0.113.5",
    "X-Forwarded-Proto: https",
    "X-Keep: yes",
    "",
    "",
  ].join("\r\n");
  await sock.write(new TextEncoder().encode(rawReq));
  let chunks: u8[] = [];
  while (true) {
    const part = await sock.read(4096);
    if (part.length === 0) break;
    for (const b of part) chunks.push(b);
  }
  const rawRes = new TextDecoder().decode(chunks);
  const splitAt = rawRes.indexOf("\r\n\r\n");
  const headText = rawRes.slice(0, splitAt).toLowerCase();
  const bodyText = rawRes.slice(splitAt + 4);

  let map = new Map<string, string>();
  for (const line of bodyText.split("\n")) {
    const eq = line.indexOf("=");
    if (eq > 0) map.set(line.slice(0, eq), line.slice(eq + 1));
  }
  console.log("req-dropped-all", map.get("dropped") ?? "");
  console.log("req-keep", map.get("keep") ?? "");
  console.log("req-xfh-replaced", (map.get("xfh") ?? "") === proxyHost);
  console.log("req-xff", map.get("xff") ?? "");
  console.log("req-xfp", map.get("xfp") ?? "");

  const resHop = [
    "x-res-hop:",
    "keep-alive:",
    "proxy-authenticate:",
    "proxy-authentication-info:",
    "te:",
    "trailer:",
    "upgrade:",
  ];
  let leaked: string[] = [];
  for (const h of resHop) {
    if (headText.includes("\r\n" + h)) leaked.push(h);
  }
  console.log("res-leaked", leaked.length === 0 ? "none" : leaked.join(","));
  console.log("res-keep", headText.includes("\r\nx-res-keep: ok") ? "ok" : "missing");
}
