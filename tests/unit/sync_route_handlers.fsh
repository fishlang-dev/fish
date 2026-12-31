// Synchronous route handlers, middleware, notFound, and serve handlers returning Response,
// converted at the call site, compiled and run under FISH_LEAKS=1, plus OpenAPI parity.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build, indented } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { openapiOf } from "../../src/openapi.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

// Compiles a program with the compiler in src/, runs it under FISH_LEAKS=1, and asserts
// zero warnings, zero stderr, exit status 0, and exact stdout.
function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-sync-route-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(
      ran.status === 0,
      `${name} exited with status ${ran.status ?? -1}`,
    );
    same(text(ran.stdout), expected, `${name} stdout`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

function fails(name: string, src: string, code: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-sync-route-err-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    let got = "";
    try {
      analyze(cachedSession(), src, program);
    } catch (e) {
      if (e instanceof CompileError) got = e.code;
      else assert(false, `${name}: unexpected error: ${e.message}`);
    }
    same(got, code, `${name} error code`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

function openapiDocument(src: string): string {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-sync-route-openapi-"));
    const program = join(dir, "main.fsh");
    writeFileSync(program, src);
    const made = analyze(cachedSession(), src, program);
    const got = openapiOf(made.checked.tables, "demo", "1.0.0");
    return indented(got.document);
  } catch (e) {
    assert(false, `openapi check failed: ${e.message}`);
    return "";
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

test(
  "sync Router handlers (arrow, block, named, local, route, params, captures, passthrough) run with testClient under FISH_LEAKS=1",
  () => {
    const src = `import { testClient } from "std:testclient";

function namedSync(req: Request): Response {
  return new Response("named:" + req.path);
}

function zeroSync(): Response {
  return new Response("zero");
}

function namedNotFound(req: Request): Response {
  return new Response("missing:" + req.path, { status: 404 });
}

function buildSubRouter(prefix: string): Router {
  let sub = new Router();
  const captured = prefix + "!";
  sub.get("/from-helper", () => new Response(captured.clone()));
  const localRouteFn = (req: Request) => new Response("route-local:" + req.path);
  sub.route("get", "/route-local", localRouteFn);
  return sub;
}

async function main(): Promise<void> {
  let inner = new Router();
  inner.get("/proxy", () => new Response("proxied"));

  let app = new Router();
  const greeting = "hello ";
  app.get("/health", () => new Response("ok"));
  app.post("/echo", (req) => {
    return new Response(req.method + " " + req.path);
  });
  app.put("/named", namedSync);
  app.delete("/zero", zeroSync);
  const localFn = (req: Request) => new Response("local:" + req.path);
  app.patch("/local", localFn);
  app.all("/explicit", (): Response => new Response("explicit"));
  app.route("get", "/custom", () => new Response(greeting + "world"));
  app.route("/sub", buildSubRouter("helper"));
  app.get("/users/:id", (req) => new Response("user:" + req.params.id));
  app.get("/posts/:year/:slug", (req) => new Response(req.params.year + "/" + req.params.slug));
  app.get("/proxy", async (req) => {
    const res = await inner.handle(req);
    return res;
  });
  app.notFound(namedNotFound);

  const client = testClient(app);
  const r1 = await client.get("/health");
  console.log(r1.status, await r1.text());
  const r2 = await client.post("/echo");
  console.log(r2.status, await r2.text());
  const r3 = await client.put("/named");
  console.log(r3.status, await r3.text());
  const r4 = await client.delete("/zero");
  console.log(r4.status, await r4.text());
  const r5 = await client.patch("/local");
  console.log(r5.status, await r5.text());
  const r6 = await client.get("/explicit");
  console.log(r6.status, await r6.text());
  const r7 = await client.get("/custom");
  console.log(r7.status, await r7.text());
  const r8 = await client.get("/users/42");
  console.log(r8.status, await r8.text());
  const r9 = await client.get("/posts/2026/fish");
  console.log(r9.status, await r9.text());
  const r10 = await client.get("/proxy");
  console.log(r10.status, await r10.text());
  const r11 = await client.get("/nowhere");
  console.log(r11.status, await r11.text());
  const r12 = await client.get("/sub/from-helper");
  console.log(r12.status, await r12.text());
  const r13 = await client.get("/sub/route-local");
  console.log(r13.status, await r13.text());
}
`;
    runs(
      "router_sync",
      src,
      [
        "200 ok",
        "200 POST /echo",
        "200 named:/named",
        "200 zero",
        "200 local:/local",
        "200 explicit",
        "200 hello world",
        "200 user:42",
        "200 2026/fish",
        "200 proxied",
        "404 missing:/nowhere",
        "200 helper!",
        "200 route-local:/sub/route-local",
        "",
      ].join("\n"),
    );
  },
  { timeout: 120_000 },
);

test(
  "sync throwing route handlers, sync notFound arrow, sync middleware, and StateRouter sync handlers run under FISH_LEAKS=1",
  () => {
    const src = `import { testClient } from "std:testclient";

class NotFound {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
  intoResponse(): Response {
    return new Response("nf:" + this.msg, { status: 404 });
  }
}

function boomFn(): Response throws NotFound {
  throw new NotFound("fn");
}

function mustHaveKey(req: Ref<Request>): void throws NotFound {
  if (!req.headers.has("x-key")) throw new NotFound("nokey");
}

async function loadAsync(req: Request): Promise<Response> {
  return new Response("loaded:" + req.path);
}

class Validator {
  validate(req: Ref<Request>): void throws NotFound {
    if (!req.headers.has("x-valid")) throw new NotFound("method");
  }
}

function blockMw(_req: Request, _next: (req: Request) => Promise<Response>): Response {
  return new Response("blocked-fn", { status: 403 });
}

type AppState = { tag: string };

async function main(): Promise<void> {
  let app = new Router();
  app.use(async (req, next) => {
    const res = await next(req);
    return res;
  });
  app.get("/boom", () => {
    throw new NotFound("arrow");
  });
  app.get("/boom-fn", boomFn);
  app.get("/boom-call", (req) => {
    mustHaveKey(req);
    return new Response("allowed");
  });
  app.get("/boom-catch", () => {
    try {
      boomFn();
    } catch (_e) {
      throw new NotFound("rethrow");
    }
    return new Response("unreachable");
  });
  app.get("/boom-method", (req) => {
    const v = new Validator();
    v.validate(req);
    return new Response("valid");
  });
  app.get("/boom-ctor", () => {
    const u = new URL("not a valid url");
    return new Response(u.href);
  });
  app.get("/boom-async", (req) => {
    mustHaveKey(req);
    return loadAsync(req);
  });
  app.get("/boom-boxed", (req) => {
    mustHaveKey(req);
    const p: Promise<Response> = loadAsync(req);
    return p;
  });
  app.notFound(() => new Response("nope", { status: 404 }));

  const c1 = testClient(app);
  const b1 = await c1.get("/boom");
  console.log(b1.status, await b1.text());
  const b2 = await c1.get("/boom-fn");
  console.log(b2.status, await b2.text());
  const b3 = await c1.get("/boom-call");
  console.log(b3.status, await b3.text());
  const b4 = await c1.get("/boom-catch");
  console.log(b4.status, await b4.text());
  const b5 = await c1.get("/boom-method");
  console.log(b5.status, await b5.text());
  const b6 = await c1.get("/boom-ctor");
  console.log(b6.status, await b6.text());
  const b7 = await c1.get("/boom-async");
  console.log(b7.status, await b7.text());
  let okHeaders = new Headers();
  okHeaders.set("x-key", "1");
  const b8 = await c1.get("/boom-async", { headers: okHeaders });
  console.log(b8.status, await b8.text());
  const b9 = await c1.get("/boom-boxed");
  console.log(b9.status, await b9.text());
  let okHeaders2 = new Headers();
  okHeaders2.set("x-key", "1");
  const b10 = await c1.get("/boom-boxed", { headers: okHeaders2 });
  console.log(b10.status, await b10.text());
  const nf = await c1.get("/missing");
  console.log(nf.status, await nf.text());

  let guarded = new Router();
  guarded.use((_req, _next) => new Response("blocked-arrow", { status: 403 }));
  guarded.get("/x", () => new Response("x"));
  const c2 = testClient(guarded);
  const g1 = await c2.get("/x");
  console.log(g1.status, await g1.text());

  let guarded2 = new Router();
  guarded2.use(blockMw);
  guarded2.get("/x", () => new Response("x"));
  const c3 = testClient(guarded2);
  const g2 = await c3.get("/x");
  console.log(g2.status, await g2.text());

  let stated = new Router().state<AppState>({ tag: "s1" });
  stated.get("/item/:id", (req, state) => new Response(state.tag + ":" + req.params.id));
  stated.get("/zero", () => new Response("s-zero"));
  stated.notFound((_req, state) => new Response("s-nf:" + state.tag, { status: 404 }));
  const r1 = await stated.handle(new Request("http://h/item/9"));
  console.log(r1.status, await r1.text());
  const r2 = await stated.handle(new Request("http://h/zero"));
  console.log(r2.status, await r2.text());
  const r3 = await stated.handle(new Request("http://h/missing"));
  console.log(r3.status, await r3.text());

  let statedMw = new Router().state<AppState>({ tag: "s2" });
  statedMw.use((_req, state, _next) => new Response("s-mw:" + state.tag, { status: 403 }));
  statedMw.get("/x", () => new Response("x"));
  const r4 = await statedMw.handle(new Request("http://h/x"));
  console.log(r4.status, await r4.text());
}
`;
    runs(
      "throws_mw_state",
      src,
      [
        "404 nf:arrow",
        "404 nf:fn",
        "404 nf:nokey",
        "404 nf:rethrow",
        "404 nf:method",
        '500 {"error":"Internal Server Error"}',
        "404 nf:nokey",
        "200 loaded:/boom-async",
        "404 nf:nokey",
        "200 loaded:/boom-boxed",
        "404 nope",
        "403 blocked-arrow",
        "403 blocked-fn",
        "200 s1:9",
        "200 s-zero",
        "404 s-nf:s1",
        "403 s-mw:s2",
        "",
      ].join("\n"),
    );
  },
  { timeout: 120_000 },
);

test(
  "sync serve handler (arrow, zero-param arrow, named function) serves HTTP requests under FISH_LEAKS=1",
  () => {
    const src = `function namedServe(req: Request): Response {
  return new Response("fn:" + req.path);
}

async function main(): Promise<void> throws IoError | AbortError {
  const s1 = await serve({ port: 0, hostname: "127.0.0.1" }, (req) => new Response("arrow:" + req.path));
  const r1 = await fetch(\`http://127.0.0.1:\${s1.port}/hi\`);
  console.log(r1.status, await r1.text());
  s1.stop();
  await s1.finished;

  const s2 = await serve({ port: 0, hostname: "127.0.0.1" }, () => new Response("zero"));
  const r2 = await fetch(\`http://127.0.0.1:\${s2.port}/any\`);
  console.log(r2.status, await r2.text());
  s2.stop();
  await s2.finished;

  const s3 = await serve({ port: 0, hostname: "127.0.0.1" }, namedServe);
  const r3 = await fetch(\`http://127.0.0.1:\${s3.port}/named\`);
  console.log(r3.status, await r3.text());
  s3.stop();
  await s3.finished;
}
`;
    runs(
      "serve_sync",
      src,
      ["200 arrow:/hi", "200 zero", "200 fn:/named", ""].join("\n"),
    );
  },
  { timeout: 120_000 },
);

test(
  "OpenAPI document for sync handlers matches async handlers byte-for-byte",
  () => {
    const syncSrc = `type User = { id: string; name: string };

function health(): Response {
  return new Response("ok");
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/health", health);
  app.get("/ping", () => new Response("pong"));
  app.get("/users/:id", (req) => new Response(req.params.id));
  app.post("/users", (_req, body: User): User => body);
  const res = await app.handle(new Request("http://h/health"));
  console.log(res.status);
}
`;
    const asyncSrc = `type User = { id: string; name: string };

async function health(): Promise<Response> {
  return new Response("ok");
}

async function main(): Promise<void> {
  let app = new Router();
  app.get("/health", health);
  app.get("/ping", async () => new Response("pong"));
  app.get("/users/:id", async (req) => new Response(req.params.id));
  app.post("/users", async (_req, body: User): Promise<User> => body);
  const res = await app.handle(new Request("http://h/health"));
  console.log(res.status);
}
`;
    same(
      openapiDocument(syncSrc),
      openapiDocument(asyncSrc),
      "OpenAPI document matches",
    );
  },
  { timeout: 60_000 },
);

test(
  "invalid sync handler return type and unknown route param are still rejected",
  () => {
    fails(
      "bad_return",
      `async function main(): Promise<void> {
  let app = new Router();
  app.get("/bad", () => 42);
}
`,
      "E0101",
    );
    fails(
      "bad_param",
      `async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", (req) => new Response(req.params.typo));
}
`,
      "E0502",
    );
  },
  { timeout: 60_000 },
);
