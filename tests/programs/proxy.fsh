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
