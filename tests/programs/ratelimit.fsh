// case: ratelimit_buckets
// expect: 0 0 0 1
// expect: 0 0 1
// expect: 0 0
// expect: 0 60 0
// A bucket holds limit requests and refills evenly over the window; Retry-After is the whole
// seconds until one request's worth is back, and a clock that went back refills nothing.
import { TokenBuckets } from "std:ratelimit";
function main() {
  const b = new TokenBuckets(3, 3000);
  console.log(b.take("a", 0), b.take("a", 0), b.take("a", 0), b.take("a", 0));
  console.log(b.take("a", 1000), b.take("b", 1000), b.take("a", 1500));
  console.log(b.take("a", 4000), b.take("a", 4000));
  const slow = new TokenBuckets(1, 60000);
  console.log(slow.take("k", 100000), slow.take("k", 50000), slow.take("k", 130000));
}
// case: ratelimit_bad_options
// expect: 1 1
// expect: 0 1
// A limit or window under one is one.
import { TokenBuckets } from "std:ratelimit";
function main() {
  const b = new TokenBuckets(0, -5);
  console.log(b.limit, b.windowMs);
  console.log(b.take("a", 0), b.take("a", 0));
}
// case: ratelimit_sweep
// expect: 0 0 0
// Buckets that have refilled are dropped once the table grows, and a dropped key starts full.
import { TokenBuckets } from "std:ratelimit";
function main() {
  const b = new TokenBuckets(1, 10);
  for (let i = 0; i < 3000; i++) b.take(String(i), i);
  console.log(b.take("0", 5000), b.take("2999", 5000), b.take("new", 5000));
}
// case: ratelimit_router
// expect: 1.1.1.1 200 ok -
// expect: 1.1.1.1 200 ok -
// expect: 2.2.2.2 200 ok -
// expect: 1.1.1.1 429 Too Many Requests 60
// expect: route ran 3
// By default each client address has its own bucket, and a request past its limit gets 429 with
// Retry-After without the route running.
import { rateLimit } from "std:ratelimit";
async function ask(app: Ref<Router>, addr: string): Promise<void> {
  let req = new Request("http://h/hello");
  req.remoteAddr = addr;
  const res = await app.handle(req);
  const status = res.status;
  const wait = res.headers.get("retry-after") ?? "-";
  console.log(addr, status, await res.text(), wait);
}

async function main(): Promise<void> {
  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let app = new Router();
  app.use(rateLimit({ limit: 2, windowMs: 120000 }));
  app.get("/hello", async (_req) => {
    seen.n.add(1);
    return new Response("ok");
  });
  await ask(app, "1.1.1.1");
  await ask(app, "1.1.1.1");
  await ask(app, "2.2.2.2");
  await ask(app, "1.1.1.1");
  console.log("route ran", ran.n.load());
}
// case: ratelimit_key
// mode: sim
// expect: alice 200
// expect: bob 200
// expect: alice 429
// expect: alice 404
// A key function picks the bucket, here an API key header, and the router's 404 counts too.
import { rateLimit } from "std:ratelimit";
async function ask(app: Ref<Router>, user: string, path: string): Promise<void> {
  let headers = new Headers();
  headers.set("x-api-key", user);
  const res = await app.handle(new Request("http://h" + path, { headers: headers }));
  console.log(user, res.status);
}

async function main(): Promise<void> {
  let app = new Router();
  app.use(rateLimit({ limit: 1, windowMs: 1000, key: (req) => req.headers.get("x-api-key") ?? "" }));
  app.get("/", async (_req) => new Response("ok"));
  await ask(app, "alice", "/");
  await ask(app, "bob", "/");
  await ask(app, "alice", "/");
  await sleep(1100);
  await ask(app, "alice", "/nowhere");
}
// case: ratelimit_sweep_and_clock_bounds
// Sweeping full buckets at threshold removes them from the map, and large elapsed times cap at
// a full bucket without overflowing.
// expect: swept 0
// expect: huge-elapsed 0
import { TokenBuckets } from "std:ratelimit";

function main() {
  const b = new TokenBuckets(1, 1000);
  b.take("target", 0);
  for (let i = 0; i < 1023; i++) b.take("k" + String(i), 0);
  b.take("trigger", 2000);
  // If target was swept at t=2000, taking at t=0 starts full (0) instead of seeing the empty t=0 bucket (1).
  console.log("swept", b.take("target", 0));

  const big = new TokenBuckets(2000, 1000);
  big.take("x", 0);
  console.log("huge-elapsed", big.take("x", 9000000000000000));
}
