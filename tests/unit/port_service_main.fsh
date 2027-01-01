// `fishc port --skeleton` generating a `main()` that serves ported services on `PORT` from
// `export default app`, `serve(app)` / `serve({ fetch, port })`, `app.listen(port, ...)`, and
// `Bun.serve(...)`, without leaving empty statements behind.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { parse } from "../../src/parser.fsh";
import { formatPort, skeleton } from "../../src/port.fsh";
import { checkFileInProcess } from "./inprocess.fsh";
import { removed, scratch } from "./support.fsh";

function hasNoEmptyStmt(src: string): boolean {
  let ids: { last: usize } = { last: 0 };
  try {
    const program = parse(src, ids);
    for (const st of program) {
      if (st.kind === "empty") return false;
    }
    return true;
  } catch (_e) {
    return false;
  }
}

const HONO_EXPORT_DEFAULT = `import { Hono } from "hono";

const app = new Hono();

app.get("/users/:id", (c) => c.json({ id: c.req.param("id") }));
app.get("/health", (c) => c.text("ok"));

export default app;
`;

const HONO_SERVE_APP = `import { serve } from "@hono/node-server";
import { Hono } from "hono";

const app = new Hono();

app.get("/ping", (c) => c.text("pong"));

serve(app);
`;

const HONO_SERVE_OPTS = `import { serve } from "@hono/node-server";
import { Hono } from "hono";

const app = new Hono();

app.get("/status", (c) => c.json({ ok: true }));

serve({ fetch: app.fetch, port: 4000 });
`;

const EXPRESS_LISTEN = `import express from "express";

const app = express();

app.get("/items/:id", (req, res) => {
  res.status(200).json({ id: req.params.id });
});

app.listen(8080, () => console.log("listening on 8080"));
`;

const BUN_SERVE_APP = `import { Hono } from "hono";

const app = new Hono();

app.get("/hello", (c) => c.text("hello"));

Bun.serve({ port: 3001, fetch: app.fetch });
`;

const BUN_SERVE_STANDALONE = `Bun.serve({
  port: 3002,
  fetch(req: Request) {
    return new Response(req.url);
  },
});
`;

const LIBRARY_MODULE = `export function add(a: number, b: number): number {
  return a + b;
}

export default add;
`;

const EXISTING_MAIN = `import { Hono } from "hono";

const app = new Hono();

app.get("/", (c) => c.text("hi"));

export function main(): void {
  console.log("custom main");
}

export default app;
`;

test("export default app generates main() serving on PORT and checks as a program", () => {
  const dir = scratch("port-svc-hono-default-");
  try {
    writeFileSync(join(dir, "app.ts"), HONO_EXPORT_DEFAULT);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "app.fsh"), "utf8");
    assert(!out.includes(`from "hono"`), out);
    assert(!out.includes("export default"), out);
    assert(
      out.includes("async function main(): Promise<void> throws IoError") &&
        out.includes(`parseInt(process.env.PORT ?? "", 10) ?? 3000`) &&
        out.includes(`await serve({ port }, app().handler())`) &&
        out.includes(`await server.finished;`),
      out,
    );
    assert(hasNoEmptyStmt(out), `stray empty statement in:\n${out}`);
    const checked = checkFileInProcess(join(dir, "app.fsh"));
    assert(checked.ok, checked.errorText);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("serve(app) and serve({ fetch, port }) generate main() serving on PORT and check as programs", () => {
  const dir = scratch("port-svc-hono-serve-");
  try {
    writeFileSync(join(dir, "simple.ts"), HONO_SERVE_APP);
    writeFileSync(join(dir, "opts.ts"), HONO_SERVE_OPTS);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons)
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );
    const simple = readFileSync(join(dir, "simple.fsh"), "utf8");
    assert(!simple.includes(`@hono/node-server`), simple);
    assert(
      simple.includes("async function main(): Promise<void> throws IoError") &&
        simple.includes(`parseInt(process.env.PORT ?? "", 10) ?? 3000`) &&
        simple.includes(`await serve({ port }, app().handler())`),
      simple,
    );
    assert(hasNoEmptyStmt(simple), `stray empty statement in:\n${simple}`);
    const checkSimple = checkFileInProcess(join(dir, "simple.fsh"));
    assert(checkSimple.ok, checkSimple.errorText);

    const opts = readFileSync(join(dir, "opts.fsh"), "utf8");
    assert(!opts.includes(`@hono/node-server`), opts);
    assert(
      opts.includes("async function main(): Promise<void> throws IoError") &&
        opts.includes(`parseInt(process.env.PORT ?? "", 10) ?? 4000`) &&
        opts.includes(`await serve({ port }, app().handler())`),
      opts,
    );
    assert(hasNoEmptyStmt(opts), `stray empty statement in:\n${opts}`);
    const checkOpts = checkFileInProcess(join(dir, "opts.fsh"));
    assert(checkOpts.ok, checkOpts.errorText);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("Express app.listen(8080, callback) generates main() on PORT with no stray semicolons", () => {
  const dir = scratch("port-svc-express-");
  try {
    writeFileSync(join(dir, "server.ts"), EXPRESS_LISTEN);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "server.fsh"), "utf8");
    assert(!out.includes(`from "express"`), out);
    assert(
      out.includes("async function main(): Promise<void> throws IoError") &&
        out.includes(`parseInt(process.env.PORT ?? "", 10) ?? 8080`) &&
        out.includes(`onListen: (_info: ServeInfo) => console.log("listening on 8080")`) &&
        out.includes(`app().handler()`) &&
        out.includes(`await server.finished;`),
      out,
    );
    assert(!out.includes("};"), `stray semicolon after brace in:\n${out}`);
    assert(hasNoEmptyStmt(out), `stray empty statement in:\n${out}`);
    const checked = checkFileInProcess(join(dir, "server.fsh"));
    assert(checked.ok, checked.errorText);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("Bun.serve generates main() serving on PORT for both app.fetch and standalone fetch", () => {
  const dir = scratch("port-svc-bun-");
  try {
    writeFileSync(join(dir, "hono_bun.ts"), BUN_SERVE_APP);
    writeFileSync(join(dir, "standalone.ts"), BUN_SERVE_STANDALONE);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons)
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );
    const honoBun = readFileSync(join(dir, "hono_bun.fsh"), "utf8");
    assert(!honoBun.includes("Bun.serve"), honoBun);
    assert(
      honoBun.includes("async function main(): Promise<void> throws IoError") &&
        honoBun.includes(`parseInt(process.env.PORT ?? "", 10) ?? 3001`) &&
        honoBun.includes(`await serve({ port }, app().handler())`),
      honoBun,
    );
    assert(hasNoEmptyStmt(honoBun), `stray empty statement in:\n${honoBun}`);
    const checkHonoBun = checkFileInProcess(join(dir, "hono_bun.fsh"));
    assert(checkHonoBun.ok, checkHonoBun.errorText);

    const standalone = readFileSync(join(dir, "standalone.fsh"), "utf8");
    assert(!standalone.includes("Bun.serve"), standalone);
    assert(
      standalone.includes("async function main(): Promise<void> throws IoError") &&
        standalone.includes(`parseInt(process.env.PORT ?? "", 10) ?? 3002`) &&
        standalone.includes(`await serve({ port }, async (req: Request) =>`) &&
        standalone.includes(`await server.finished;`),
      standalone,
    );
    assert(
      hasNoEmptyStmt(standalone),
      `stray empty statement in:\n${standalone}`,
    );
    const checkStandalone = checkFileInProcess(join(dir, "standalone.fsh"));
    assert(checkStandalone.ok, checkStandalone.errorText);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
}, { timeout: 60_000 });

test("non-service modules and files already defining main() do not get a generated main()", () => {
  const dir = scratch("port-svc-skip-");
  try {
    writeFileSync(join(dir, "lib.ts"), LIBRARY_MODULE);
    writeFileSync(join(dir, "existing.ts"), EXISTING_MAIN);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);

    const lib = readFileSync(join(dir, "lib.fsh"), "utf8");
    assert(!lib.includes("function main"), lib);
    assert(lib.includes("export default add;"), lib);

    const existing = readFileSync(join(dir, "existing.fsh"), "utf8");
    assert(existing.includes(`console.log("custom main");`), existing);
    assert(!existing.includes("await serve("), existing);
    assert(
      existing.indexOf("function main") ===
        existing.lastIndexOf("function main"),
      `duplicate main in:\n${existing}`,
    );
    assert(hasNoEmptyStmt(existing), `stray empty statement in:\n${existing}`);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});
