// case: testclient_methods
// expect: 200 hello fish GET
// expect: 201 ping POST
// expect: 204 DELETE
// expect: 404
// expect: 200 hello full
// expect: 405
// A path goes to http://localhost through the router's middleware and routes; a Request is sent as
// it is; a helper's method wins over the one init gives.
import { testClient } from "std:testclient";
async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    const method = req.method.clone();
    let res = await next(req);
    res.headers.set("x-seen", method);
    return res;
  });
  app.get("/hello/:name", async (req) => new Response("hello " + req.params.name));
  app.post("/echo", async (req) => new Response(await req.text(), { status: 201 }));
  app.delete("/item", async (_req) => new Response(null, { status: 204 }));
  const client = testClient(app);
  const a = await client.get("/hello/fish");
  console.log(a.status, await a.text(), a.headers.get("x-seen"));
  const b = await client.post("/echo", { body: "ping" });
  console.log(b.status, await b.text(), b.headers.get("x-seen"));
  const c = await client.delete("/item");
  console.log(c.status, c.headers.get("x-seen"));
  const d = await client.fetch("/missing");
  console.log(d.status);
  const e = await client.fetch(new Request("http://example.com/hello/full"));
  console.log(e.status, await e.text());
  const f = await client.get("/echo", { method: "POST", body: "x" });
  console.log(f.status);
}
// case: testclient_middleware
// expect: 200 nosniff
// expect: 200 nosniff
// expect: 429 60 nosniff
// expect: route ran 2
// std:ratelimit and std:security run around the routes as they would under serve; every request
// from the test client has the same empty address, so they share one bucket.
import { testClient } from "std:testclient";
import { rateLimit } from "std:ratelimit";
import { securityHeaders } from "std:security";
async function main(): Promise<void> {
  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let app = new Router();
  app.use(securityHeaders());
  app.use(rateLimit({ limit: 2, windowMs: 120000 }));
  app.get("/hello", async (_req) => {
    seen.n.add(1);
    return new Response("ok");
  });
  const client = testClient(app);
  for (let i = 0; i < 3; i++) {
    const res = await client.get("/hello");
    if (res.status === 429) console.log(res.status, res.headers.get("retry-after"), res.headers.get("x-content-type-options"));
    else console.log(res.status, res.headers.get("x-content-type-options"));
  }
  console.log("route ran", ran.n.load());
}
// case: testclient_panic_of
// expect: panic: attempt to divide by zero
// expect: answered: []
// expect: 200 5
// panicOf runs the request on a task of its own and gives the panic's message, or "" when the
// router answers; the client goes on answering after a panic.
import { testClient } from "std:testclient";
async function main(): Promise<void> {
  let app = new Router();
  app.get("/div/:n", async (req) => {
    const n = parseInt(req.params.n) ?? 1;
    return new Response(String(10 / n));
  });
  const client = testClient(app);
  const panic = await client.panicOf("/div/0");
  console.log("panic:", panic);
  const answered = await client.panicOf(new Request("http://localhost/div/2"));
  console.log("answered: [" + answered + "]");
  const res = await client.get("/div/2");
  console.log(res.status, await res.text());
}
