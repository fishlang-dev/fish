// case: idempotency_replay
// expect: POST a 201 - paid 10 #1
// expect: POST a 201 true paid 10 #1
// expect: POST a 422 - Unprocessable Content: this Idempotency-Key was used with a different request
// expect: POST b 201 - paid 10 #2
// expect: POST - 201 - paid 10 #3
// expect: POST  400 - Bad Request: Idempotency-Key must be 1 to 255 characters
// expect: GET a 200 - listed
// expect: PATCH c 500 - boom
// expect: PATCH c 500 - boom
// expect: route ran 3
// The first response per key is replayed marked Idempotent-Replayed; the key on another body is
// 422; no key, or a GET, runs as usual; a 5xx isn't stored, so the retry runs again.
import { idempotency } from "std:idempotency";
async function ask(app: Ref<Router>, method: string, key: string | null, body: string): Promise<void> {
  let headers = new Headers();
  if (key !== null) headers.set("idempotency-key", key);
  const res = await app.handle(new Request("http://h/pay", { method, headers, body: method === "GET" ? null : body }));
  const status = res.status;
  const replayed = res.headers.get("idempotent-replayed") ?? "-";
  const text = await res.text();
  console.log(method, key ?? "-", status, replayed, text);
}

async function main(): Promise<void> {
  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let app = new Router();
  app.use(idempotency());
  app.post("/pay", async (req) => {
    const n = seen.n.add(1);
    const body = await req.text();
    return new Response("paid " + body + " #" + String(n + 1), { status: 201 });
  });
  app.get("/pay", async (_req) => new Response("listed"));
  app.patch("/pay", async (_req) => new Response("boom", { status: 500 }));
  await ask(app, "POST", "a", "10");
  await ask(app, "POST", "a", "10");
  await ask(app, "POST", "a", "11");
  await ask(app, "POST", "b", "10");
  await ask(app, "POST", null, "10");
  await ask(app, "POST", "", "10");
  await ask(app, "GET", "a", "");
  await ask(app, "PATCH", "c", "1");
  await ask(app, "PATCH", "c", "1");
  console.log("route ran", ran.n.load());
}
// case: idempotency_concurrent
// expect: false 200 - done 1 | 409 - Conflict: a request with this Idempotency-Key is still being processed | ran 1
// expect: true 200 - done 1 | 200 true done 1 | ran 1
// A duplicate arriving while the first runs is refused with 409, or with wait gets its response.
import { idempotency } from "std:idempotency";
async function post(app: Ref<Router>, key: string): Promise<string> {
  let headers = new Headers();
  headers.set("idempotency-key", key);
  const res = await app.handle(new Request("http://h/slow", { method: "POST", headers }));
  const status = res.status;
  const replayed = res.headers.get("idempotent-replayed") ?? "-";
  const text = await res.text();
  return String(status) + " " + replayed + " " + text;
}

function app(wait: boolean, seen: shared<{ n: Atomic<i64> }>): Router {
  let r = new Router();
  r.use(idempotency({ wait }));
  r.post("/slow", async (_req) => {
    const n = seen.n.add(1);
    await sleep(100);
    return new Response("done " + String(n + 1));
  });
  return r;
}

async function main(): Promise<void> {
  for (const wait of [false, true]) {
    const ran = shared({ n: new Atomic(0) });
    const routes = shared({ r: app(wait, ran.clone()) });
    const a = routes.clone();
    const first = spawn(async () => await post(a.r, "k"));
    await sleep(30);
    const second = await post(routes.r, "k");
    const one = await first;
    console.log(wait, one, "|", second, "| ran", ran.n.load());
  }
}
// case: idempotency_scope
// expect: alice 200 order 1
// expect: bob 200 order 2
// expect: alice 200 order 1
// A scope keeps each client's keys apart, so two clients sending one key never share a response.
import { idempotency } from "std:idempotency";
async function ask(app: Ref<Router>, user: string): Promise<void> {
  let headers = new Headers();
  headers.set("idempotency-key", "same");
  headers.set("x-user", user);
  const res = await app.handle(new Request("http://h/", { method: "POST", headers }));
  const status = res.status;
  const text = await res.text();
  console.log(user, status, text);
}

async function main(): Promise<void> {
  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let app = new Router();
  app.use(idempotency({ scope: (req) => req.headers.get("x-user") ?? "" }));
  app.post("/", async (_req) => {
    const n = seen.n.add(1);
    return new Response("order " + String(n + 1));
  });
  await ask(app, "alice");
  await ask(app, "bob");
  await ask(app, "alice");
}
// case: idempotency_store
// expect: run busy mismatch run
// expect: done 201 a=1
// expect: run
// An entry older than ttlMs is gone; a finished one gives its status, headers and cookies back.
import { IdempotencyStore } from "std:idempotency";
function main() {
  const s = new IdempotencyStore(100);
  console.log(s.claim("k", "f", 0).state, s.claim("k", "f", 50).state, s.claim("k", "g", 50).state, s.claim("k", "g", 100).state);
  let res = new Response("made", { status: 201 });
  res.cookies.set("a", "1");
  s.finish("k", res, 120);
  const got = s.claim("k", "g", 200);
  const back = got.response;
  console.log(got.state, back === null ? 0 : back.status, back === null ? "" : back.cookies.get("a") === null ? "" : "a=" + back.cookies.get("a")!);
  s.release("k");
  console.log(s.claim("k", "f", 210).state);
}
// case: idempotency_handler_panics
// expect: panicked: the till is stuck
// expect: 200 paid
// expect: 200 paid
// A handler that panics lets its key go, so the retry runs rather than being refused.
import { idempotency } from "std:idempotency";
async function pay(app: shared<{ router: Router }>): Promise<string> {
  const res = await app.router.handle(new Request("http://h/pay", { method: "POST", headers: { "idempotency-key": "k" }, body: "1" }));
  const text = await res.text();
  return String(res.status) + " " + text;
}
async function main(): Promise<void> {
  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let router = new Router();
  router.use(idempotency());
  router.post("/pay", async (_req) => {
    if (seen.n.add(1) === 0) panic("the till is stuck");
    return new Response("paid");
  });
  const app = shared({ router });
  try {
    console.log(await spawn(pay(app.clone())).join());
  } catch (e) {
    console.log("panicked:", e.message);
  }
  console.log(await pay(app.clone()));
  console.log(await pay(app));
}

// case: idempotency_late_claim
// expect: run run
// expect: busy
// expect: done 201
// A request outliving ttlMs neither frees nor answers for the claim that took its key after it.
import { IdempotencyStore } from "std:idempotency";
function main() {
  const s = new IdempotencyStore(100);
  console.log(s.claim("k", "f", 0).state, s.claim("k", "g", 100).state);
  s.release("k", 0);
  s.finish("k", new Response("old"), 110, 0);
  console.log(s.claim("k", "g", 120).state);
  s.finish("k", new Response("new", { status: 201 }), 130, 100);
  const got = s.claim("k", "g", 140);
  const res = got.response;
  console.log(got.state, res === null ? 0 : res.status);
}
// case: idempotency_bounds_fingerprint_and_sweep
// Empty or over-long keys get 400; reusing a key across method or URL gets 422; and sweeping
// stale entries at threshold removes them from the store.
// expect: empty 400 long 400
// expect: post 200 patch-same-key 422 other-url 422
// expect: swept run
import { idempotency, IdempotencyStore } from "std:idempotency";

async function main(): Promise<void> {
  let app = new Router();
  app.use(idempotency());
  app.post("/a", async (_req) => new Response("ok"));
  app.patch("/a", async (_req) => new Response("ok"));
  app.post("/b", async (_req) => new Response("ok"));

  const empty = await app.handle(new Request("http://h/a", { method: "POST", headers: { "idempotency-key": "" }, body: "x" }));
  const tooLong = await app.handle(new Request("http://h/a", { method: "POST", headers: { "idempotency-key": "k".repeat(256) }, body: "x" }));
  console.log("empty", empty.status, "long", tooLong.status);

  const first = await app.handle(new Request("http://h/a", { method: "POST", headers: { "idempotency-key": "k1" }, body: "same" }));
  const diffMethod = await app.handle(new Request("http://h/a", { method: "PATCH", headers: { "idempotency-key": "k1" }, body: "same" }));
  const diffUrl = await app.handle(new Request("http://h/b", { method: "POST", headers: { "idempotency-key": "k1" }, body: "same" }));
  console.log("post", first.status, "patch-same-key", diffMethod.status, "other-url", diffUrl.status);

  const store = new IdempotencyStore(100);
  store.claim("target", "fp1", 0);
  for (let i = 0; i < 1023; i++) store.claim("k" + String(i), "fp", 0);
  store.claim("trigger", "fp", 200);
  // If target was swept at t=200, reclaiming it at t=50 with another fingerprint runs instead of mismatching.
  console.log("swept", store.claim("target", "fp2", 50).state);
}
