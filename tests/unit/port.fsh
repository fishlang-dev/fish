// `fishc port --skeleton` over a small project in a fresh directory, removed at the test's end.
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { formatPort, skeleton } from "../../src/port.fsh";
import { fishc, removed, root, scratch, type Ran } from "./support.fsh";

// A skeleton checked as a program, since fishc check wants a main and a skeleton is a module.
function checkedAsProgram(dir: string, name: string): Ran {
  const program = join(dir, `${name.slice(0, -4)}_main.fsh`);
  try {
    writeFileSync(program, `${readFileSync(join(dir, name), "utf8")}\nfunction main() {\n}\n`);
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
    for (const s of p.skeletons) assert(s.unchecked === undefined, `${s.file}: ${s.unchecked ?? ""}`);
    const checked = checkedAsProgram(dir, "b.fsh");
    assert(checked.code === 0, checked.err);
    // A second run would overwrite the skeleton, so it writes nothing.
    const again = fishc(root(), ["port", "--skeleton", dir]);
    assert(again.code !== 0 && again.err.includes("is already there"), again.err);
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
    for (const s of p.skeletons) assert(s.unchecked === undefined && s.stubbed.length === 0, `${s.file}: ${report}`);
    const hono = readFileSync(join(dir, "hono.fsh"), "utf8");
    assert(!hono.includes(`from "hono"`), hono);
    assert(hono.includes("function app(): Router {\n  let app = new Router();\n"), hono);
    assert(hono.includes(`app.get("/users/:id", async (req) => Response.json({ id: req.param("id") }));`), hono);
    assert(hono.includes("const body = await req.text();") && hono.includes("return new Response(body, { status: 201 });"), hono);
    const express = readFileSync(join(dir, "express.fsh"), "utf8");
    assert(express.includes("let app = new Router();"), express);
    assert(express.includes(`return Response.json({ missing: req.param("id") }, { status: 404 });`), express);
    const fastify = readFileSync(join(dir, "fastify.fsh"), "utf8");
    assert(fastify.includes(`f.get("/", async (request) => Response.json({ hello: new URL(request.url).searchParams.get("name") }));`), fastify);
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
