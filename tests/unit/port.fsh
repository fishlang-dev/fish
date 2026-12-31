// `fishc port --skeleton` and `--tests` over a small project in a fresh directory, removed at the
// test's end.
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { formatPort, portTests, skeleton } from "../../src/port.fsh";
import { isTestFile, portSuite } from "../../src/suites.fsh";
import { fishc, removed, root, scratch, type Ran } from "./support.fsh";

// A skeleton checked as a program, since fishc check wants a main and a skeleton is a module.
function checkedAsProgram(dir: string, name: string): Ran {
  const program = join(dir, `${name.slice(0, -4)}_main.fsh`);
  try {
    writeFileSync(
      program,
      `${readFileSync(join(dir, name), "utf8")}\nfunction main() {\n}\n`,
    );
  } catch (e) {
    assert(false, `can't write ${program}: ${e.message}`);
  }
  return fishc(root(), ["check", program]);
}

const A = `export type User = { name: string; nick?: string };

export function rename(user: User, name: string): void {
  user.name = name;
}

export function count(xs: number[]): number {
  var n: number = 0;
  for (const x of xs) n += x;
  return n;
}

export function names(users: User[]): string[] {
  const out = [];
  for (const u of users) out.push(u.name);
  return out;
}

export function later(): string {
  return eval("'x'");
}
`;

const B = `import { rename, type User } from "./a.ts";

export function renamed(user: User): void {
  rename(user, "b");
}
`;

test("fishc port --skeleton writes .fsh files that check, with the fixes, borrows and todo()", () => {
  const dir = scratch("port-");
  try {
    writeFileSync(join(dir, "a.ts"), A);
    writeFileSync(join(dir, "b.ts"), B);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    const a = readFileSync(join(dir, "a.fsh"), "utf8");
    assert(a.includes("nick: Option<string>"), a);
    assert(a.includes("user: Mut<User> /* fish: review */"), a);
    assert(a.includes("let n"), a);
    assert(a.includes("todo("), a);
    assert(!a.includes("eval("), a);
    const b = readFileSync(join(dir, "b.fsh"), "utf8");
    assert(b.includes(`from "./a.fsh"`), b);
    assert(report.includes("a.fsh") && report.includes("todo() later"), report);
    for (const s of p.skeletons)
      assert(s.unchecked === undefined, `${s.file}: ${s.unchecked ?? ""}`);
    const checked = checkedAsProgram(dir, "b.fsh");
    assert(checked.code === 0, checked.err);
    // A second run would overwrite the skeleton, so it writes nothing.
    const again = fishc(root(), ["port", "--skeleton", dir]);
    assert(
      again.code !== 0 && again.err.includes("is already there"),
      again.err,
    );
    const elsewhere = join(dir, "out");
    const moved = fishc(root(), ["port", "--skeleton", dir, "-o", elsewhere]);
    assert(moved.code === 0 && existsSync(join(elsewhere, "a.fsh")), moved.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

const HONO = `import { Hono } from "hono";

const app = new Hono();

app.get("/users/:id", (c) => c.json({ id: c.req.param("id") }));
app.post("/echo", async (c) => {
  const body = await c.req.text();
  return c.text(body, 201);
});
`;

const EXPRESS = `import express from "express";

export function make() {
  const app = express();
  app.get("/items/:id", (req, res) => {
    res.status(404).json({ missing: req.params.id });
  });
  return app;
}
`;

const FASTIFY = `import Fastify from "fastify";

export function make() {
  const f = Fastify({ logger: true });
  f.get("/", async (request, reply) => ({ hello: request.query.name }));
  return f;
}
`;

test("fishc port --skeleton writes Hono, Express and Fastify routes as Router handlers", () => {
  const dir = scratch("port-routes-");
  try {
    writeFileSync(join(dir, "hono.ts"), HONO);
    writeFileSync(join(dir, "express.ts"), EXPRESS);
    writeFileSync(join(dir, "fastify.ts"), FASTIFY);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 3, report);
    for (const s of p.skeletons)
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );
    const hono = readFileSync(join(dir, "hono.fsh"), "utf8");
    assert(!hono.includes(`from "hono"`), hono);
    assert(
      hono.includes("function app(): Router {\n  let app = new Router();\n"),
      hono,
    );
    assert(
      hono.includes(
        `app.get("/users/:id", async (req) => Response.json({ id: req.param("id") }));`,
      ),
      hono,
    );
    assert(
      hono.includes("const body = await req.text();") &&
        hono.includes("return new Response(body, { status: 201 });"),
      hono,
    );
    const express = readFileSync(join(dir, "express.fsh"), "utf8");
    assert(express.includes("let app = new Router();"), express);
    assert(
      express.includes(
        `return Response.json({ missing: req.param("id") }, { status: 404 });`,
      ),
      express,
    );
    const fastify = readFileSync(join(dir, "fastify.fsh"), "utf8");
    assert(
      fastify.includes(
        `f.get("/", async (request) => Response.json({ hello: new URL(request.url).searchParams.get("name") }));`,
      ),
      fastify,
    );
    for (const name of ["hono.fsh", "express.fsh", "fastify.fsh"]) {
      const checked = checkedAsProgram(dir, name);
      assert(checked.code === 0, checked.err);
    }
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

const KOA = `import Koa from "koa";
import Router from "@koa/router";

const app = new Koa();
const router = new Router({ prefix: "/api" });

app.use(async (ctx, next) => {
  const path = ctx.path;
  await next();
  console.log(path);
});

router.get("/users/:id", async (ctx) => {
  const id = ctx.params.id;
  const q = ctx.query.q;
  const token = ctx.get("x-token");
  const trace = ctx.headers["x-trace"];
  ctx.body = { id, q, token, trace };
});

router.post("/items", async (ctx) => {
  const body = ctx.request.body;
  ctx.status = 201;
  ctx.body = { body };
});

router.delete("/items/:id", async (ctx) => {
  if (ctx.params.id === "0") {
    ctx.throw(404, "missing");
  }
  ctx.status = 204;
});

router.get("/old", (ctx) => {
  ctx.redirect("/new");
});

app.use(router.routes());
app.use(router.allowedMethods());
app.use(async (ctx) => {
  ctx.status = 404;
  ctx.body = "nope";
});
app.listen(3000);
`;

const KOA_ROUTER = `import Router from "koa-router";

export function make(): Router {
  const r = new Router({ prefix: "/v1/" });
  r.get("/", (ctx) => {
    if (ctx.query.empty === "1") {
      ctx.body = { empty: true };
      ctx.status = 200;
      return;
    }
    ctx.body = "ok";
  });
  r.del("/items/:id", (ctx) => {
    ctx.status = 204;
  });
  return r;
}
`;

test("fishc port --skeleton writes Koa and @koa/router routes and ctx handlers as Router handlers", () => {
  const dir = scratch("port-koa-");
  try {
    writeFileSync(join(dir, "koa.ts"), KOA);
    writeFileSync(join(dir, "koa_router.ts"), KOA_ROUTER);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons)
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );
    const koa = readFileSync(join(dir, "koa.fsh"), "utf8");
    assert(!koa.includes(`from "koa"`) && !koa.includes(`from "@koa/router"`), koa);
    assert(
      koa.includes("function app(): Router {\n  let app = new Router();\n") &&
        koa.includes(
          "function router(): Router {\n  let router = new Router();\n",
        ),
      koa,
    );
    assert(koa.includes(`router.get("/api/users/:id", async (req) =>`), koa);
    assert(
      koa.includes(`req.param("id")`) &&
        koa.includes(`new URL(req.url).searchParams.get("q")`) &&
        koa.includes(`req.headers.get("x-token")`) &&
        koa.includes(`req.headers.get("x-trace")`),
      koa,
    );
    assert(
      koa.includes(`const body = await req.text();`) &&
        koa.includes(`return Response.json({ body }, { status: 201 });`),
      koa,
    );
    assert(
      koa.includes(`return new Response("missing", { status: 404 });`) &&
        koa.includes(`return new Response("", { status: 204 });`),
      koa,
    );
    assert(koa.includes(`return Response.redirect("/new");`), koa);
    assert(
      koa.includes(`app.use(async (req, next) =>`) &&
        koa.includes(`const __res = await next(req);`) &&
        koa.includes(`return __res;`),
      koa,
    );
    assert(
      koa.includes(`app.route("/", router());`) &&
        !koa.includes("allowedMethods"),
      koa,
    );
    assert(
      koa.includes(`app.all("/*", async (_req) =>`) &&
        koa.includes(`return new Response("nope", { status: 404 });`),
      koa,
    );
    assert(
      koa.includes(`parseInt(process.env.PORT ?? "", 10) ?? 3000`) &&
        koa.includes(`await serve({ port }, app().handler())`) &&
        koa.includes(`await server.finished;`),
      koa,
    );
    const checkedKoa = fishc(root(), ["check", join(dir, "koa.fsh")]);
    assert(checkedKoa.code === 0, checkedKoa.err);

    const kr = readFileSync(join(dir, "koa_router.fsh"), "utf8");
    assert(!kr.includes(`from "koa-router"`), kr);
    assert(
      kr.includes(`r.get("/v1", async (req) =>`) &&
        kr.includes(`return Response.json({ empty: true }, { status: 200 });`) &&
        kr.includes(`return new Response("ok");`) &&
        kr.includes(`r.delete("/v1/items/:id", async (_req) =>`),
      kr,
    );
    const checkedKr = checkedAsProgram(dir, "koa_router.fsh");
    assert(checkedKr.code === 0, checkedKr.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

const MATH = `export function add(a: number, b: number): number {
  return a + b;
}
`;

const SUITE = `import { describe, it, test, expect, vi, beforeEach } from "vitest";
import { add } from "./math";

describe("math", () => {
  let total = 0;
  beforeEach(() => {
    total = 0;
  }, 1000);
  it("adds", () => {
    expect(add(1, 2)).toBe(3);
    expect(add(1, 1) === 2).toBeTruthy();
  });
  it.skip("later", () => {
    expect(add(0, 0)).toBe(0);
  });
  it.todo("subtracts");
  it("calls back", () => {
    const fn = vi.fn();
    fn(1);
    expect(fn).toHaveBeenCalledWith(1);
  });
  test("waits", async () => {
    await expect(Promise.resolve(add(2, 2))).resolves.toBe(4);
  }, 5000);
});
`;

test("a Vitest file is rewritten as Fish tests, with guides where it mocks", () => {
  try {
    const s = portSuite(SUITE);
    const t = s.text;
    assert(
      !t.includes("vitest") &&
        t.startsWith(`import { expect } from "std:test";\n`),
      t,
    );
    assert(
      t.indexOf("let total = 0;") < t.indexOf(`describe("math"`) &&
        t.includes("// port: moved out of describe()"),
      t,
    );
    assert(t.includes("beforeEach(() => {\n    total = 0;\n  });"), t);
    assert(t.includes("expect(add(1, 1) === 2).toBe(true);"), t);
    assert(
      t.includes(
        `it("later", () => {\n    skip("skipped in the suite this was ported from");\n    expect(add(0, 0)).toBe(0);`,
      ),
      t,
    );
    assert(t.includes(`test("subtracts", () => skip(`), t);
    assert(
      t.includes("// port: a mock function:") &&
        t.includes("// port: a mock's calls:"),
      t,
    );
    assert(
      t.includes("    expect(await Promise.resolve(add(2, 2))).toBe(4);"),
      t,
    );
    assert(t.includes("}, { timeout: 5000 });"), t);
    assert(
      s.guided >= 3 && s.rewritten >= 8,
      `${s.guided} guides, ${s.rewritten} rewrites`,
    );
  } catch (e) {
    assert(false, `portSuite throws ${e.message}`);
  }
});

test("Jest's skipped, focused and renamed forms and matchers become std:test's", () => {
  const jest = `xit("a", () => expect(1).toBe(1));
fit("b", () => {
  expect(Number("x")).toBeNaN();
  expect(() => { throw new Error("no"); }).toThrowError("no");
});
describe.only("g", () => {
  test.concurrent("c", () => {
    jest.useFakeTimers();
    expect([1]).toMatchObject([1]);
  });
});
`;
  try {
    const t = portSuite(jest).text;
    assert(
      t.includes(
        `it("a", () => { skip("skipped in the suite this was ported from"); expect(1).toBe(1); });`,
      ),
      t,
    );
    assert(
      t.includes(`it("b", () => {`) &&
        t.includes(`expect(Number.isNaN(Number("x"))).toBe(true);`) &&
        t.includes(`.toThrow("no");`),
      t,
    );
    assert(
      t.includes(`describe("g", () => {`) && t.includes(`test("c", () => {`),
      t,
    );
    assert(
      t.includes("// port: fake timers:") &&
        t.includes("// port: toMatchObject:"),
      t,
    );
    assert(
      isTestFile("src/a.test.ts") &&
        isTestFile("src/__tests__/a.ts") &&
        isTestFile("b.spec.tsx") &&
        !isTestFile("src/a.ts"),
      "isTestFile",
    );
  } catch (e) {
    assert(false, `portSuite throws ${e.message}`);
  }
});

test("fishc port --tests writes a project's suites as Fish tests that check, beside its skeleton", () => {
  const dir = scratch("port-tests-");
  try {
    writeFileSync(join(dir, "math.ts"), MATH);
    writeFileSync(join(dir, "math.test.ts"), SUITE);
    const s = skeleton(dir, undefined);
    assert(
      s.skeletons.length === 1 && s.skeletons[0]!.file === "math.ts",
      formatPort(s),
    );
    const p = portTests(dir, undefined);
    const report = formatPort(p);
    assert(
      p.unparsed.length === 0 &&
        p.skeletons.length === 1 &&
        p.skeletons[0]!.unchecked === undefined,
      report,
    );
    assert(
      report.startsWith("fishc port --tests: wrote 1 file with ") &&
        report.includes("guides;"),
      report,
    );
    const t = readFileSync(join(dir, "math.test.fsh"), "utf8");
    assert(t.includes(`from "std:test"`) && t.includes(`from "./math"`), t);
    // The mocking test can't check, so its body is todo() with the original kept under it.
    assert(t.includes("todo(") && t.includes("// const fn = vi.fn();"), t);
    const checked = checkedAsProgram(dir, "math.test.fsh");
    assert(checked.code === 0, checked.err);
    const again = fishc(root(), ["port", "--tests", dir]);
    assert(
      again.code !== 0 && again.err.includes("is already there"),
      again.err,
    );
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});
