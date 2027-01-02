// case: timeout_router
// mode: sim
// expect: /fast 200 ok
// expect: /slow 503 Service Unavailable
// expect: aborted 1
// A route answering within the deadline is untouched; one past it gets 503, its future is dropped,
// and a task it spawned with the request's signal sees that signal abort.
import { timeout } from "std:timeout";
async function ask(app: Ref<Router>, path: string): Promise<void> {
  const res = await app.handle(new Request("http://h" + path));
  const status = res.status;
  const text = await res.text();
  console.log(path, status, text);
}

async function watcher(signal: AbortSignal, seen: shared<{ n: Atomic<i64> }>): Promise<void> {
  try {
    await sleep(10000, signal);
  } catch (e) {
    seen.n.add(1);
  }
}

async function main(): Promise<void> {
  const aborted = shared({ n: new Atomic(0) });
  const seen = aborted.clone();
  let app = new Router();
  app.use(timeout(50));
  app.get("/fast", async (_req) => new Response("ok"));
  app.get("/slow", async (req) => {
    spawn(watcher(req.signal.clone(), seen.clone()));
    await sleep(10000);
    return new Response("late");
  });
  await ask(app, "/fast");
  await ask(app, "/slow");
  await sleep(20);
  console.log("aborted", aborted.n.load());
}
// case: timeout_options
// mode: sim
// expect: 504 too slow
// The status and body are options, and a deadline under one millisecond is one.
import { timeout } from "std:timeout";
async function main(): Promise<void> {
  let app = new Router();
  app.use(timeout(0, { status: 504, body: "too slow" }));
  app.get("/", async (_req) => {
    await sleep(10000);
    return new Response("late");
  });
  const res = await app.handle(new Request("http://h/"));
  const status = res.status;
  const text = await res.text();
  console.log(status, text);
}
