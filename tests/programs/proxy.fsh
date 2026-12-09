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
