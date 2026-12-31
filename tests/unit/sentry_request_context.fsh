// Unit tests for std:sentry request context, task-local isolation, bounded breadcrumbs
// (logs, outgoing fetch, DB queries), privacy defaults and opt-in flags, beforeSend hook,
// sentryMiddleware, and serve panic context, all verified under FISH_LEAKS=1.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync } from "std:child_process";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, scratch, text } from "./support.fsh";

function compileProg(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  const bin = join(dir, name);
  try {
    writeFileSync(file, src);
    build(cachedSession(), file, bin);
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
  }
  return bin;
}

function runProg(
  bin: string,
  envVars: string[],
): { stdout: string; stderr: string } {
  let cmdArgs: string[] = [
    "-u",
    "SENTRY_DSN",
    "-u",
    "SENTRY_ENVIRONMENT",
    "-u",
    "SENTRY_RELEASE",
    "FISH_LEAKS=1",
  ];
  for (const e of envVars) cmdArgs.push(e);
  cmdArgs.push(bin);
  const run = spawnSync("env", cmdArgs);
  const out = text(run.stdout);
  const err = text(run.stderr);
  assert(
    run.status === 0,
    `exit ${String(run.status ?? -1)}\nstdout:\n${out}\nstderr:\n${err}`,
  );
  assert(
    !err.includes("leaked") && !out.includes("leaked"),
    `memory leak detected:\nstdout:\n${out}\nstderr:\n${err}`,
  );
  return { stdout: out, stderr: err };
}

test("sentry attaches request context, release, tags, user, breadcrumbs and enforces privacy defaults", () => {
  const dir = scratch("sentry_req_ctx");
  try {
  const src = `
import {
  addBreadcrumb,
  captureException,
  init,
  setTag,
  setTags,
  setUser,
} from "std:sentry";
import * as log from "std:log";
import { Database } from "std:sqlite";

async function main(): Promise<void> throws IoError | AbortError {
  const events = shared({ port: new Atomic(0), items: new Lock<string[]>([]) });
  const serverEvents = events.clone();

  let app = new Router();
  const sink = serverEvents.clone();
  app.post("/api/99/envelope/", async (req) => {
    const body = await req.text();
    const lines = body.split("\\n");
    if (lines.length >= 3) {
      sink.items.update((list) => { list.push(lines[2].clone()); });
    }
    return new Response("{}");
  });

  app.get("/upstream", async (_req) => {
    return new Response("ok");
  });

  const portHolder = serverEvents.clone();
  app.get("/users/:id", async (_req) => {
    setTag("region", "eu-west-1");
    setTags({ tier: "gold" });
    setUser({ id: "u-42", username: "ada" });
    log.info("loading user profile");
    const p = String(portHolder.port.load());
    const up = await fetch("http://127.0.0.1:" + p + "/upstream?api_key=hidden_fetch_key");
    await up.text();
    try {
      const db = await Database.open(":memory:");
      await db.exec("CREATE TABLE items (id INTEGER, secret TEXT)");
      await db.exec("SELECT id FROM items WHERE secret = 'super_secret_sql'");
    } catch (_e) {}
    addBreadcrumb({ type: "default", category: "app", message: "custom crumb" });
    const eventId = await captureException({
      name: "CheckoutError",
      message: "card declined",
    });
    return new Response(eventId);
  });

  const seen = events.clone();
  const server = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    },
    app.handler(),
  );
  while (events.port.load() === 0) await sleep(1);
  const port = String(events.port.load());

  init({
    dsn: "http://pub@127.0.0.1:" + port + "/99",
    environment: "prod",
    release: "api@1.2.3",
    maxBreadcrumbs: 20,
  });

  let reqHeaders = new Headers();
  reqHeaders.set("x-request-id", "req-abc-123");
  reqHeaders.set("authorization", "Bearer top-secret-token");
  const res = await fetch(
    "http://127.0.0.1:" + port + "/users/42?token=super_secret_query&debug=1",
    { headers: reqHeaders },
  );
  const eventId = await res.text();
  assert(eventId.length === 32, "expected 32-char event id, got " + eventId);

  while (events.items.update((list): usize => list.length) < 1) await sleep(5);
  const ev = events.items.update((list) => list[0].clone());

  // Release, environment, transaction/route, method, sanitized path
  assert(ev.includes('"release":"api@1.2.3"'), "missing release: " + ev);
  assert(ev.includes('"environment":"prod"'), "missing environment: " + ev);
  assert(ev.includes('"transaction":"GET /users/:id"'), "missing transaction: " + ev);
  assert(ev.includes('"method":"GET"'), "missing method: " + ev);
  assert(ev.includes('"url":"/users/42"'), "missing sanitized url: " + ev);

  // Tags and user
  assert(ev.includes('"request_id":"req-abc-123"'), "missing request_id tag: " + ev);
  assert(ev.includes('"route":"/users/:id"'), "missing route tag: " + ev);
  assert(ev.includes('"region":"eu-west-1"'), "missing region tag: " + ev);
  assert(ev.includes('"tier":"gold"'), "missing tier tag: " + ev);
  assert(ev.includes('"id":"u-42"'), "missing user id: " + ev);
  assert(ev.includes('"username":"ada"'), "missing username: " + ev);

  // Automatic breadcrumbs: log, outgoing fetch, DB query, plus manual crumb
  assert(ev.includes('"loading user profile"'), "missing log breadcrumb: " + ev);
  assert(ev.includes('"category":"http"'), "missing http breadcrumb: " + ev);
  assert(ev.includes('/upstream"'), "missing upstream path in http breadcrumb: " + ev);
  assert(ev.includes('"category":"db.sqlite"'), "missing db breadcrumb: " + ev);
  assert(ev.includes("SELECT id FROM items WHERE secret = '?'"), "missing sanitized sql breadcrumb: " + ev);
  assert(ev.includes('"custom crumb"'), "missing custom breadcrumb: " + ev);

  // Privacy defaults: NO headers, NO query values, NO remote address, NO secrets
  assert(!ev.includes("super_secret_query"), "query value leaked: " + ev);
  assert(!ev.includes("hidden_fetch_key"), "fetch query value leaked: " + ev);
  assert(!ev.includes("super_secret_sql"), "sql literal leaked: " + ev);
  assert(!ev.includes("top-secret-token"), "auth header leaked: " + ev);
  assert(!ev.includes('"headers":'), "headers included by default: " + ev);
  assert(!ev.includes('"query_string":'), "query_string included by default: " + ev);
  assert(!ev.includes('"REMOTE_ADDR"'), "remote addr included by default: " + ev);
  assert(!ev.includes('"data":"'), "request body included by default: " + ev);

  server.stop();
  await server.finished;
  console.log("ok");
}
`;
  const bin = compileProg(dir, "req_ctx", src);
  const { stdout } = runProg(bin, ["FISH_LOG=info"]);
  assert(stdout.trim() === "ok", stdout);
  } finally {
    removed(dir);
  }
});

test("sentry isolates concurrent async requests without tag, user, or breadcrumb bleed", () => {
  const dir = scratch("sentry_concurrent");
  try {
  const src = `
import {
  addBreadcrumb,
  captureException,
  init,
  setTag,
  setUser,
} from "std:sentry";

async function main(): Promise<void> throws IoError | AbortError | TaskPanic {
  const events = shared({ port: new Atomic(0), items: new Lock<string[]>([]) });
  const sink = events.clone();

  let app = new Router();
  app.post("/api/1/envelope/", async (req) => {
    const body = await req.text();
    const lines = body.split("\\n");
    if (lines.length >= 3) {
      sink.items.update((list) => { list.push(lines[2].clone()); });
    }
    return new Response("{}");
  });

  app.get("/work/:tenant", async (req) => {
    const tenant = req.param("tenant");
    setTag("tenant", tenant.clone());
    setUser({ id: "user-" + tenant });
    addBreadcrumb({ category: "step", message: "start-" + tenant });
    // Yield so both concurrent requests overlap in flight.
    await sleep(tenant === "alpha" ? 25 : 10);
    addBreadcrumb({ category: "step", message: "end-" + tenant });
    const id = await captureException({
      name: "WorkError",
      message: "failed-" + tenant,
    });
    return new Response(id);
  });

  const seen = events.clone();
  const server = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    },
    app.handler(),
  );
  while (events.port.load() === 0) await sleep(1);
  const port = String(events.port.load());

  init({ dsn: "http://k@127.0.0.1:" + port + "/1" });

  const t1 = spawn(async () => {
    let h = new Headers();
    h.set("x-request-id", "rid-alpha");
    const r = await fetch("http://127.0.0.1:" + port + "/work/alpha", { headers: h });
    await r.text();
  });
  const t2 = spawn(async () => {
    let h = new Headers();
    h.set("x-request-id", "rid-beta");
    const r = await fetch("http://127.0.0.1:" + port + "/work/beta", { headers: h });
    await r.text();
  });
  await t1.join();
  await t2.join();

  while (events.items.update((list): usize => list.length) < 2) await sleep(5);
  const all = events.items.update((list) => list.clone());
  let alphaEv = "";
  let betaEv = "";
  for (const ev of all) {
    if (ev.includes("failed-alpha")) alphaEv = ev;
    if (ev.includes("failed-beta")) betaEv = ev;
  }
  assert(alphaEv.length > 0 && betaEv.length > 0, "expected both events");

  assert(alphaEv.includes('"tenant":"alpha"'), alphaEv);
  assert(alphaEv.includes('"id":"user-alpha"'), alphaEv);
  assert(alphaEv.includes('"request_id":"rid-alpha"'), alphaEv);
  assert(alphaEv.includes('"start-alpha"') && alphaEv.includes('"end-alpha"'), alphaEv);
  assert(!alphaEv.includes("beta"), "beta leaked into alpha: " + alphaEv);

  assert(betaEv.includes('"tenant":"beta"'), betaEv);
  assert(betaEv.includes('"id":"user-beta"'), betaEv);
  assert(betaEv.includes('"request_id":"rid-beta"'), betaEv);
  assert(betaEv.includes('"start-beta"') && betaEv.includes('"end-beta"'), betaEv);
  assert(!betaEv.includes("alpha"), "alpha leaked into beta: " + betaEv);

  server.stop();
  await server.finished;
  console.log("ok");
}
`;
  const bin = compileProg(dir, "concurrent", src);
  const { stdout } = runProg(bin, []);
  assert(stdout.trim() === "ok", stdout);
  } finally {
    removed(dir);
  }
});

test("sentry bounds breadcrumbs as a ring buffer, supports privacy opt-in, beforeSend mutate/drop, and sentryMiddleware", () => {
  const dir = scratch("sentry_hooks_privacy");
  try {
  const src = `
import {
  addBreadcrumb,
  captureException,
  captureMessage,
  init,
  sentryMiddleware,
  setRequestContext,
  setTag,
  setUser,
  withScopeAsync,
  type SentryEvent,
} from "std:sentry";

async function main(): Promise<void> throws IoError | AbortError {
  const events = shared({ port: new Atomic(0), items: new Lock<string[]>([]) });
  const sink = events.clone();

  let app = new Router();
  app.post("/api/7/envelope/", async (req) => {
    const body = await req.text();
    const lines = body.split("\\n");
    if (lines.length >= 3) {
      sink.items.update((list) => { list.push(lines[2].clone()); });
    }
    return new Response("{}");
  });

  const seen = events.clone();
  const server = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    },
    app.handler(),
  );
  while (events.port.load() === 0) await sleep(1);
  const port = String(events.port.load());
  const dsn = "http://k@127.0.0.1:" + port + "/7";

  // 1. Bounded ring buffer (maxBreadcrumbs: 3)
  init({ dsn: dsn.clone(), maxBreadcrumbs: 3 });
  await withScopeAsync(async () => {
    addBreadcrumb({ message: "b1" });
    addBreadcrumb({ message: "b2" });
    addBreadcrumb({ message: "b3" });
    addBreadcrumb({ message: "b4" });
    addBreadcrumb({ message: "b5" });
    const id = await captureMessage("ring-check");
    assert(id.length === 32, "ring-check id");
  });

  while (events.items.update((l): usize => l.length) < 1) await sleep(5);
  const ringEv = events.items.update((l) => l[0].clone());
  assert(!ringEv.includes('"b1"') && !ringEv.includes('"b2"'), "oldest crumbs not evicted: " + ringEv);
  const p3 = ringEv.indexOf('"b3"');
  const p4 = ringEv.indexOf('"b4"');
  const p5 = ringEv.indexOf('"b5"');
  assert(p3 > 0 && p4 > p3 && p5 > p4, "ring order wrong: " + ringEv);

  // 2. Privacy opt-in flags
  init({
    dsn: dsn.clone(),
    includeHeaders: true,
    includeQueryValues: true,
    includeRemoteAddress: true,
    includeBody: true,
  });
  await withScopeAsync(async () => {
    let hdrs: Record<string, string> = {};
    hdrs["x-custom"] = "val-99";
    setRequestContext({
      method: "POST",
      url: "/orders?coupon=SAVE20",
      route: "/orders",
      requestId: "req-optin",
      headers: hdrs,
      body: '{"qty":2}',
      remoteAddr: "203.0.113.5",
    });
    const id = await captureMessage("optin-check");
    assert(id.length === 32, "optin-check id");
  });

  while (events.items.update((l): usize => l.length) < 2) await sleep(5);
  const optEv = events.items.update((l) => l[1].clone());
  assert(optEv.includes('"url":"/orders?coupon=SAVE20"'), "opt-in url missing query: " + optEv);
  assert(optEv.includes('"query_string":"coupon=SAVE20"'), "opt-in query_string missing: " + optEv);
  assert(optEv.includes('"x-custom":"val-99"'), "opt-in header missing: " + optEv);
  assert(optEv.includes('"REMOTE_ADDR":"203.0.113.5"'), "opt-in remote addr missing: " + optEv);
  assert(optEv.includes('"data":"{\\\\"qty\\\\":2}"'), "opt-in body missing: " + optEv);

  // 3. beforeSend: drop (null & undefined) and mutate
  init({
    dsn: dsn.clone(),
    beforeSend: (event: SentryEvent): SentryEvent | null | undefined => {
      if (event.message !== null && event.message!.formatted === "drop-null") {
        return null;
      }
      if (event.message !== null && event.message!.formatted === "drop-undef") {
        return undefined;
      }
      let next = event;
      next.level = "warning";
      next.tags["mutated"] = "yes";
      next.user = undefined;
      return next;
    },
  });
  const dropped1 = await captureMessage("drop-null");
  const dropped2 = await captureMessage("drop-undef");
  assert(dropped1 === "", "expected drop-null to return empty id");
  assert(dropped2 === "", "expected drop-undef to return empty id");

  await withScopeAsync(async () => {
    setUser({ id: "scrub-me" });
    const kept = await captureMessage("keep-me", "info");
    assert(kept.length === 32, "expected keep-me to be sent");
  });

  while (events.items.update((l): usize => l.length) < 3) await sleep(5);
  const mutEv = events.items.update((l) => l[2].clone());
  assert(mutEv.includes('"level":"warning"'), "beforeSend level mutation missing: " + mutEv);
  assert(mutEv.includes('"mutated":"yes"'), "beforeSend tag mutation missing: " + mutEv);
  assert(!mutEv.includes("scrub-me"), "beforeSend user scrub failed: " + mutEv);

  // 4. sentryMiddleware on standalone Router (without serve)
  init({ dsn: dsn.clone(), release: "mw@2.0.0" });
  let mwRouter = new Router();
  mwRouter.use(sentryMiddleware());
  mwRouter.get("/items/:itemId", async (_req) => {
    setTag("mw", "active");
    addBreadcrumb({ message: "inside-mw" });
    await captureException({ name: "ItemError", message: "missing item" });
    return new Response("handled");
  });
  let mwHeaders = new Headers();
  mwHeaders.set("x-request-id", "mw-req-77");
  const mwRes = await mwRouter.handle(
    new Request("http://local/items/99?secret=nope", {
      method: "GET",
      headers: mwHeaders,
    }),
  );
  assert((await mwRes.text()) === "handled", "mw response");

  while (events.items.update((l): usize => l.length) < 4) await sleep(5);
  const mwEv = events.items.update((l) => l[3].clone());
  assert(mwEv.includes('"release":"mw@2.0.0"'), mwEv);
  assert(mwEv.includes('"transaction":"GET /items/:itemId"'), mwEv);
  assert(mwEv.includes('"url":"/items/99"'), mwEv);
  assert(!mwEv.includes("secret=nope"), "mw leaked query: " + mwEv);
  assert(mwEv.includes('"request_id":"mw-req-77"'), mwEv);
  assert(mwEv.includes('"mw":"active"'), mwEv);
  assert(mwEv.includes('"inside-mw"'), mwEv);

  // Confirm total sent count is exactly 4 (the 2 dropped events were never sent).
  await sleep(20);
  const total = events.items.update((l): usize => l.length);
  assert(total === 4, "expected exactly 4 events, got " + String(total));

  server.stop();
  await server.finished;
  console.log("ok");
}
`;
  const bin = compileProg(dir, "hooks_privacy", src);
  const { stdout } = runProg(bin, []);
  assert(stdout.trim() === "ok", stdout);
  } finally {
    removed(dir);
  }
});

test("sentry panic handler in serve preserves request route, tags, user and breadcrumbs", () => {
  const dir = scratch("sentry_panic_ctx");
  try {
  const src = `
import { addBreadcrumb, init, setTag, setUser } from "std:sentry";

async function main(): Promise<void> throws IoError | AbortError {
  const events = shared({ port: new Atomic(0), items: new Lock<string[]>([]) });
  const sink = events.clone();

  let app = new Router();
  app.post("/api/5/envelope/", async (req) => {
    const body = await req.text();
    const lines = body.split("\\n");
    if (lines.length >= 3) {
      sink.items.update((list) => { list.push(lines[2].clone()); });
    }
    return new Response("{}");
  });

  app.get("/panic/:id", async (_req) => {
    setTag("handler", "panic-route");
    setUser({ id: "u-panic" });
    addBreadcrumb({ category: "step", message: "about-to-panic" });
    assert(false, "boom-in-handler");
    return new Response("never");
  });

  const seen = events.clone();
  const server = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    },
    app.handler(),
  );
  while (events.port.load() === 0) await sleep(1);
  const port = String(events.port.load());

  init({ dsn: "http://k@127.0.0.1:" + port + "/5", release: "srv@3.0.0" });

  let hdrs = new Headers();
  hdrs.set("x-request-id", "panic-req-1");
  const res = await fetch(
    "http://127.0.0.1:" + port + "/panic/55?pw=dontleak",
    { headers: hdrs },
  );
  assert(res.status === 500, "expected 500 on panic");
  await res.text();

  while (events.items.update((l): usize => l.length) < 1) await sleep(5);
  const ev = events.items.update((l) => l[0].clone());
  assert(ev.includes('"type":"TaskPanic"'), ev);
  assert(ev.includes('"level":"fatal"'), ev);
  assert(ev.includes('"release":"srv@3.0.0"'), ev);
  assert(ev.includes('"transaction":"GET /panic/:id"'), ev);
  assert(ev.includes('"request":{"method":"GET","url":"/panic/55"}'), ev);
  assert(ev.includes('"request_id":"panic-req-1"'), ev);
  assert(ev.includes('"handler":"panic-route"'), ev);
  assert(ev.includes('"id":"u-panic"'), ev);
  assert(ev.includes('"about-to-panic"'), ev);
  assert(!ev.includes("dontleak"), "panic leaked query value: " + ev);

  server.stop();
  await server.finished;
  console.log("ok");
}
`;
  const bin = compileProg(dir, "panic_ctx", src);
  const { stdout } = runProg(bin, []);
  assert(stdout.trim() === "ok", stdout);
  } finally {
    removed(dir);
  }
});
