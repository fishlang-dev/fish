// case: faults_rules
// env: FISH_FAULTS=1
// expect: /slow 200 waited true
// expect: 503 200 200 503 503 503 503 503 503 503
// expect: /gone 0
// expect: POST 405
// With the guard set, a rule's latency is waited, a 50% error rule fires on the seed's draws the
// same way every run, a drop rule answers with the network error serve drops, and a rule for GET
// leaves a POST alone.
import { faults } from "std:faults";
async function main(): Promise<void> {
  let router = new Router();
  router.use(faults({ seed: 7, rules: [
    { path: "/slow", latencyMs: 30 },
    { path: "/users/:id", method: "get", percent: 50.0, status: 503 },
    { path: "/gone", drop: true },
  ] }));
  router.get("/slow", async (_req: Request) => new Response("slow"));
  router.get("/users/:id", async (_req: Request) => new Response("user"));
  router.get("/gone", async (_req: Request) => new Response("gone"));
  const began = Date.now();
  const slow = await router.handle(new Request("http://h/slow"));
  console.log("/slow", slow.status, "waited", Date.now() - began >= 30);
  let line: string[] = [];
  for (let i = 0; i < 10; i++) {
    const res = await router.handle(new Request("http://h/users/1"));
    line.push(String(res.status));
  }
  console.log(line.join(" "));
  const gone = await router.handle(new Request("http://h/gone"));
  console.log("/gone", gone.status);
  const posted = await router.handle(new Request("http://h/users/1", { method: "POST" }));
  console.log("POST", posted.status);
}
// case: faults_unguarded
// expect: 200 ok
// expect: 200 ok
// Without its guard variable set the middleware only runs the next handler: neither the default
// FISH_FAULTS nor a variable named by env is set here.
import { faults } from "std:faults";
async function main(): Promise<void> {
  let router = new Router();
  router.use(faults({ rules: [{ status: 500 }, { drop: true }] }));
  router.use(faults({ env: "FISH_FAULTS_NAMED", rules: [{ status: 500 }] }));
  router.get("/", async (_req: Request) => new Response("ok"));
  for (let i = 0; i < 2; i++) {
    const res = await router.handle(new Request("http://h/"));
    console.log(res.status, await res.text());
  }
}
// case: faults_dropped_connection
// env: FISH_FAULTS=1
// expect: /ok 200 fine
// expect: /gone dropped
// expect: /injected 418 Injected fault
// serve closes a dropped request's connection without answering, so the client's fetch fails.
import { faults } from "std:faults";
async function main(): Promise<void> throws IoError | AbortError {
  let router = new Router();
  router.use(faults({ seed: 1, rules: [{ path: "/gone", drop: true }, { path: "/injected", status: 418 }] }));
  router.get("/ok", async (_req: Request) => new Response("fine"));
  router.get("/gone", async (_req: Request) => new Response("never"));
  router.get("/injected", async (_req: Request) => new Response("never"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, router.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  const ok = await fetch(base + "/ok");
  console.log("/ok", ok.status, await ok.text());
  try {
    const res = await fetch(base + "/gone");
    console.log("/gone answered", res.status);
  } catch (e) {
    console.log("/gone dropped");
  }
  const injected = await fetch(base + "/injected");
  console.log("/injected", injected.status, await injected.text());
}
