import type { Edit } from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type {
  Declarator,
  Expr,
  ObjectProp,
  Param,
  Pattern,
  Stmt,
  TypeNode,
} from "./parser.fsh";

// Hono, Express, Fastify and Koa apps, known by the framework's import, and their route
// registrations written for std's Router: the app made with `new Router()`, each handler an async
// function taking the Request and giving a Response, and the context's, `res`'s or `reply`'s calls
// the Response they stand for. A top-level app with routes becomes a function building it, since
// Fish allows only declarations at the top level. What isn't recognised is left as written, for
// the checker to refuse.

type Framework = "hono" | "express" | "fastify" | "koa";

// The methods a registration names, which Router has under the same names.
export const ROUTE_METHODS = new Set([
  "get",
  "post",
  "put",
  "patch",
  "delete",
  "all",
]);

// `factories` are the imported names that make an app, `types` the imported names of an app's type,
// and `apps` the names an app is bound to, with those at the top level that become functions in `top`.
type Apps = {
  src: string;
  factories: Map<string, Framework>;
  types: Set<string>;
  imports: [usize, usize][];
  apps: Map<string, Framework>;
  prefixes: Map<string, string>;
  top: Set<string>;
  serveNames: Set<string>;
};

// A top-level server entrypoint to turn into `async function main()`.
type ServiceEntry = {
  handler: string;
  portText: string;
  portLiteral: boolean;
  hostname?: string;
  onListen?: string;
  explicit: boolean;
};
// A handler being rewritten: `ctx` is Hono's or Koa's context, `req` the request's name, `res`
// Express's `res` or Fastify's `reply`, and `next` Koa middleware's continuation.
type Handler = {
  framework: Framework;
  ctx: string;
  req: string;
  res: string;
  next: string;
};

const HTML = `"content-type": "text/html; charset=utf-8"`;

// The start of each route registration on an app of the three frameworks, as the survey counts them.
export function routeSites(src: string, program: Ref<Stmt[]>): usize[] {
  const a = appsOf(src, program);
  let out: usize[] = [];
  if (a.apps.size > 0)
    for (const st of program) sites(a, { of: "stmt", node: st }, out);
  return out;
}

function sites(a: Ref<Apps>, n: AnyNode, out: Mut<usize[]>): void {
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "call") {
      const callee: Ref<Expr> = e.callee;
      if (callee.kind === "member") {
        const target: Ref<Expr> = callee.object;
        if (target.kind === "ident") {
          const fw = a.apps.get(target.name);
          if (
            fw !== undefined &&
            (ROUTE_METHODS.has(callee.name) ||
              (fw === "koa" && callee.name === "del"))
          )
            out.push(e.start);
        }
      }
    }
  }
  forEachChild(n, (c) => sites(a, c, out));
}

// `src` with its apps and their registrations written for Router, and how many registrations were.
export function migrateRoutes(
  src: string,
  program: Ref<Stmt[]>,
): { text: string; count: usize } {
  let a = appsOf(src, program);
  if (a.factories.size === 0 && a.imports.length === 0) {
    let anyEntry = false;
    for (let i: usize = 0; i < program.length; i++) {
      if (serviceEntry(a, program[i]!, program, i) !== undefined) {
        anyEntry = true;
        break;
      }
    }
    if (!anyEntry) return { text: src, count: 0 };
  }
  let edits: Edit[] = [];
  for (const [start, end] of a.imports)
    edits.push({ start, end: lineEnd(src, end), text: "" });
  // Which top-level apps have registrations to move, before any is written, since a mount writes a
  // moved app as a call.
  let declared = new Set<string>();
  for (const st of program) {
    const name = topApp(a, st.kind === "export" ? st.body : st);
    if (name !== undefined) declared.add(name!);
  }
  for (const st of program) {
    const call = topCall(st);
    if (
      call !== undefined &&
      declared.has(targetOf(call!)) &&
      registration(a, call!) !== undefined
    )
      a.top.add(targetOf(call!));
  }
  let count: usize = 0;
  // Each moved registration, after the name of its app.
  let moved: [string, string][] = [];
  for (const st of program) {
    const call = topCall(st);
    if (call === undefined) continue;
    if (isDroppedKoaCall(a, call!)) {
      edits.push({ start: st.start, end: lineEnd(src, st.end), text: "" });
      count++;
      continue;
    }
    if (!a.top.has(targetOf(call!))) continue;
    const text = registration(a, call!);
    if (text === undefined) continue;
    moved.push([targetOf(call!), text!]);
    edits.push({ start: st.start, end: lineEnd(src, st.end), text: "" });
    count++;
  }
  let hasMain = false;
  for (const st of program) {
    const decl: Ref<Stmt> = st.kind === "export" ? st.body : st;
    if (decl.kind === "function" && decl.name === "main") hasMain = true;
    if (
      decl.kind === "let" &&
      decl.declarations.some(
        (d) => d.target.kind === "ident" && d.target.name === "main",
      )
    )
      hasMain = true;
  }
  // Pick the one top-level service entrypoint that becomes `main()` when none exists, preferring
  // an explicit server start (`listen`, `serve`, `Bun.serve`) over `export default`.
  let mainStmtIndex: i64 = -1;
  let mainExplicit = false;
  if (!hasMain) {
    for (let i: usize = 0; i < program.length; i++) {
      const st: Ref<Stmt> = program[i]!;
      if (st.kind === "import") continue;
      if (st.kind === "expr" && edits.some((e) => e.start === st.start))
        continue;
      const entry = serviceEntry(a, st, program, i);
      if (entry === undefined) continue;
      if (mainStmtIndex < 0 || (entry!.explicit && !mainExplicit)) {
        mainStmtIndex = i as i64;
        mainExplicit = entry!.explicit;
      }
    }
  }
  for (let i: usize = 0; i < program.length; i++) {
    const st: Ref<Stmt> = program[i]!;
    if (st.kind === "empty") {
      edits.push({ start: st.start, end: lineEnd(src, st.end), text: "" });
      continue;
    }
    const decl: Ref<Stmt> = st.kind === "export" ? st.body : st;
    const name = topApp(a, decl);
    if (name !== undefined && a.top.has(name!)) {
      let body = [`  let ${name!} = new Router();`];
      for (const [app, r] of moved) if (app === name!) body.push(`  ${r};`);
      body.push(`  return ${name!};`);
      edits.push({
        start: decl.start,
        end: stmtEnd(src, decl.end),
        text: `function ${name!}(): Router {\n${body.join("\n")}\n}`,
      });
    } else if (mainStmtIndex >= 0 && i === (mainStmtIndex as usize)) {
      const entry = serviceEntry(a, st, program, i);
      if (entry !== undefined) {
        edits.push({
          start: st.start,
          end: stmtEnd(src, st.end),
          text: formatMain(entry!),
        });
        count++;
      }
    } else if (
      st.kind !== "import" &&
      !(st.kind === "expr" && edits.some((e) => e.start === st.start))
    ) {
      count += rewrite(a, { of: "stmt", node: st }, edits, false);
    }
  }
  return { text: applied(src, 0, src.length, edits), count };
}

// The imports, factories and app bindings of a file.
function appsOf(src: string, program: Ref<Stmt[]>): Apps {
  let a: Apps = {
    src,
    factories: new Map<string, Framework>(),
    types: new Set<string>(),
    imports: [],
    apps: new Map<string, Framework>(),
    prefixes: new Map<string, string>(),
    top: new Set<string>(),
    serveNames: new Set<string>(),
  };
  for (const st of program) {
    if (st.kind !== "import") continue;
    if (
      st.module === "@hono/node-server" ||
      st.module.startsWith("@hono/node-server/")
    ) {
      a.imports.push([st.start, st.end]);
      if (st.named !== undefined) {
        for (const s of st.named!) {
          if (s.name === "serve") a.serveNames.add(s.alias ?? s.name);
        }
      }
      continue;
    }
    const framework = frameworkOf(st.module);
    if (framework === undefined) continue;
    a.imports.push([st.start, st.end]);
    if (st.default !== undefined && framework !== "hono") {
      a.factories.set(st.default!, framework!);
      if (framework === "koa") a.types.add(st.default!);
    }
    if (st.named === undefined) continue;
    for (const s of st.named!) {
      const local = s.alias ?? s.name;
      if (
        s.name === "Hono" ||
        (framework === "fastify" &&
          (s.name === "fastify" || s.name === "Fastify")) ||
        (framework === "express" && s.name === "Router") ||
        (framework === "koa" && (s.name === "Koa" || s.name === "Router"))
      )
        a.factories.set(local, framework!);
      if (
        s.name === "Hono" ||
        s.name === "Express" ||
        s.name === "Application" ||
        s.name === "Router" ||
        s.name === "FastifyInstance" ||
        s.name === "Koa"
      )
        a.types.add(local);
    }
  }
  if (a.factories.size > 0)
    for (const st of program) bindings(a, { of: "stmt", node: st });
  return a;
}

function frameworkOf(module: string): Framework | undefined {
  if (module === "hono" || module.startsWith("hono/")) return "hono";
  if (module === "express") return "express";
  if (module === "fastify") return "fastify";
  if (module === "koa" || module === "@koa/router" || module === "koa-router")
    return "koa";
  return undefined;
}

function bindings(a: Mut<Apps>, n: AnyNode): void {
  if (n.of === "declarator") {
    const d = n.node;
    const init: Ref<Expr | undefined> = d.init;
    if (d.target.kind === "ident" && init !== undefined) {
      const framework = factory(a, init);
      if (framework !== undefined) {
        a.apps.set(d.target.name, framework!);
        if (framework === "koa") {
          const prefix = routerPrefix(init);
          if (prefix !== undefined) a.prefixes.set(d.target.name, prefix!);
        }
      }
    }
  }
  forEachChild(n, (c) => bindings(a, c));
}

// Extracts `{ prefix: "/api" }` from `new Router({ prefix: "/api" })` or `Router({ prefix: ... })`.
function routerPrefix(e: Ref<Expr>): string | undefined {
  if (e.kind === "new")
    return e.args === undefined ? undefined : prefixFromArgs(e.args!);
  if (e.kind === "call") return prefixFromArgs(e.args);
  return undefined;
}

function prefixFromArgs(args: Ref<Expr[]>): string | undefined {
  if (args.length < 1) return undefined;
  const first: Ref<Expr> = args[0]!;
  if (first.kind !== "object") return undefined;
  for (const p of first.props) {
    if (
      p.kind === "property" &&
      typeof p.key === "string" &&
      p.key === "prefix" &&
      p.value.kind === "string"
    )
      return p.value.value;
  }
  return undefined;
}

// The framework whose app `e` makes: `new Hono()`, `express()`, `express.Router()`, `Router()`,
// `Fastify()`, `new Koa()`, or `new Router(...)`.
function factory(a: Ref<Apps>, e: Ref<Expr>): Framework | undefined {
  if (e.kind === "new") {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "ident") {
      const f = a.factories.get(callee.name);
      if (f === "hono" || f === "koa") return f;
    }
    return undefined;
  }
  if (e.kind !== "call") return undefined;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind === "ident") {
    const f = a.factories.get(callee.name);
    return f === "hono" ? undefined : f;
  }
  if (callee.kind === "member" && callee.name === "Router") {
    const o: Ref<Expr> = callee.object;
    if (o.kind === "ident" && a.factories.get(o.name) === "express")
      return "express";
  }
  return undefined;
}

// The app a `let` binds when it binds only that.
function topApp(a: Ref<Apps>, st: Ref<Stmt>): string | undefined {
  if (st.kind !== "let" || st.declarations.length !== 1) return undefined;
  const target: Ref<Pattern> = st.declarations[0]!.target;
  return target.kind === "ident" && a.apps.has(target.name)
    ? target.name
    : undefined;
}

// The call a top-level expression statement makes on a name, as in `app.get(...)`.
function topCall(st: Ref<Stmt>): Expr | undefined {
  if (st.kind !== "expr") return undefined;
  const e: Ref<Expr> = st.expr;
  if (e.kind !== "call") return undefined;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "member") return undefined;
  const target: Ref<Expr> = callee.object;
  return target.kind === "ident" ? e.clone() : undefined;
}

function targetOf(call: Ref<Expr>): string {
  if (call.kind !== "call") return "";
  const callee: Ref<Expr> = call.callee;
  if (callee.kind !== "member") return "";
  const target: Ref<Expr> = callee.object;
  return target.kind === "ident" ? target.name : "";
}

// Edits `n` where it makes an app, names an app's type, or registers a route, giving how many
// registrations it wrote. An app's `const` is made `let` only when `nested`, since a top-level
// const may hold one and a top-level let would be made an Atomic.
function rewrite(
  a: Ref<Apps>,
  n: AnyNode,
  out: Mut<Edit[]>,
  nested: boolean,
): usize {
  const below = nested || !(n.of === "stmt" && n.node.kind === "export");
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    if (st.kind === "expr" && isDroppedKoaCall(a, st.expr)) {
      out.push({
        start: stmtRemovalStart(a.src, st.start),
        end: stmtRemovalEnd(a.src, st.end),
        text: "",
      });
      return 1;
    }
    if (
      nested &&
      st.kind === "let" &&
      st.keyword === "const" &&
      st.declarations.some(
        (d) => d.init !== undefined && factory(a, d.init!) !== undefined,
      )
    )
      out.push({ start: st.start, end: st.start + 5, text: "let" });
  } else if (n.of === "declarator") {
    const d = n.node;
    const init: Ref<Expr | undefined> = d.init;
    if (init !== undefined && factory(a, init) !== undefined) {
      if (d.type !== undefined)
        out.push({ start: d.target.end, end: d.type!.end, text: "" });
      out.push({ start: init.start, end: init.end, text: "new Router()" });
      return 0;
    }
  } else if (n.of === "typeNode") {
    const t: Ref<TypeNode> = n.node;
    if (t.kind === "ref" && a.types.has(t.name)) {
      out.push({ start: t.start, end: t.end, text: "Router" });
      return 0;
    }
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    const text = registration(a, e);
    if (text !== undefined) {
      out.push({ start: e.start, end: e.end, text: text! });
      return 1;
    }
    const served = listenCall(a, e);
    if (served !== undefined) {
      out.push({ start: e.start, end: e.end, text: `await ${served!}` });
      return 1;
    }
  }
  let count: usize = 0;
  forEachChild(n, (c) => {
    count += rewrite(a, c, out, below);
  });
  return count;
}

// A registration on a known app written for a Router: `app.get(path, handler)` and the other
// methods, a sub-app mounted with Hono's `route`, Express's `use`, or Koa's `use(router.routes())`,
// and Koa's `app.use(async (ctx, next) => ...)` middleware or fallback handler.
function registration(a: Ref<Apps>, e: Ref<Expr>): string | undefined {
  if (e.kind !== "call") return undefined;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "member") return undefined;
  const target: Ref<Expr> = callee.object;
  if (target.kind !== "ident") return undefined;
  const framework = a.apps.get(target.name);
  if (framework === undefined) return undefined;
  if (framework === "koa" && callee.name === "use" && e.args.length === 1)
    return koaUse(a, target.name, e.args[0]!);
  let pathIdx: usize = 0;
  let handlerIdx: usize = 1;
  if (
    framework === "koa" &&
    e.args.length === 3 &&
    e.args[0]!.kind === "string" &&
    e.args[1]!.kind === "string"
  ) {
    pathIdx = 1;
    handlerIdx = 2;
  } else if (e.args.length !== 2) {
    return undefined;
  }
  const path: Ref<Expr> = e.args[pathIdx]!;
  if (path.kind === "spread") return undefined;
  const pathText = prefixedPath(a, target.name, path);
  const second: Ref<Expr> = e.args[handlerIdx]!;
  if (
    callee.name === "route" ||
    (framework === "express" && callee.name === "use")
  ) {
    if (second.kind !== "ident" || !a.apps.has(second.name)) return undefined;
    return `${target.name}.route(${pathText}, ${second.name}${a.top.has(second.name) ? "()" : ""})`;
  }
  const method =
    framework === "koa" && callee.name === "del" ? "delete" : callee.name;
  if (!ROUTE_METHODS.has(method)) return undefined;
  const h = handler(a, framework!, second, false);
  return h === undefined
    ? undefined
    : `${target.name}.${method}(${pathText}, ${h!})`;
}

// Prepends a Koa router's `{ prefix }` option to a route path when present.
function prefixedPath(a: Ref<Apps>, appName: string, path: Ref<Expr>): string {
  const raw = a.src.slice(path.start as i64, path.end as i64);
  const prefix = a.prefixes.get(appName);
  if (prefix === undefined || prefix! === "") return raw;
  if (path.kind === "string") {
    const base = prefix!.replace(/\/+$/, "");
    const tail = path.value;
    const joined =
      tail === "/" || tail === ""
        ? base === ""
          ? "/"
          : base
        : `${base}${tail.startsWith("/") ? tail : `/${tail}`}`;
    return JSON.stringify(joined);
  }
  return `${JSON.stringify(prefix!.replace(/\/+$/, ""))} + ${raw}`;
}

// Koa's `app.use(...)`: mounting a Koa router via `router.routes()`, middleware `(ctx, next) => ...`,
// or a single-argument fallback handler `(ctx) => ...`.
function koaUse(
  a: Ref<Apps>,
  appName: string,
  arg: Ref<Expr>,
): string | undefined {
  if (arg.kind === "call" && arg.args.length === 0) {
    const c: Ref<Expr> = arg.callee;
    if (
      c.kind === "member" &&
      c.name === "routes" &&
      c.object.kind === "ident" &&
      a.apps.has(c.object.name)
    )
      return `${appName}.route("/", ${c.object.name}${a.top.has(c.object.name) ? "()" : ""})`;
    return undefined;
  }
  if (arg.kind !== "arrow" && arg.kind !== "function") return undefined;
  let names: string[] = [];
  if (arg.kind === "arrow") {
    if (!paramNames(arg.params, names)) return undefined;
  } else if (arg.kind === "function") {
    if (arg.generator || !paramNames(arg.params, names)) return undefined;
  }
  if (names.length === 2) {
    const mw = handler(a, "koa", arg, true);
    return mw === undefined ? undefined : `${appName}.use(${mw!})`;
  }
  if (names.length <= 1) {
    const h = handler(a, "koa", arg, false);
    return h === undefined ? undefined : `${appName}.all("/*", ${h!})`;
  }
  return undefined;
}

// `app.use(router.allowedMethods())`: Router handles method mismatches directly, so drop it.
function isDroppedKoaCall(a: Ref<Apps>, e: Ref<Expr>): boolean {
  if (e.kind !== "call" || e.args.length !== 1) return false;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "member" || callee.name !== "use") return false;
  const target: Ref<Expr> = callee.object;
  if (target.kind !== "ident" || a.apps.get(target.name) !== "koa")
    return false;
  const arg: Ref<Expr> = e.args[0]!;
  if (arg.kind !== "call") return false;
  const c: Ref<Expr> = arg.callee;
  return (
    c.kind === "member" &&
    c.name === "allowedMethods" &&
    c.object.kind === "ident" &&
    a.apps.has(c.object.name)
  );
}

// `app.listen(port, ...)` on a known app rewritten as `serve({ port, ... }, app.handler())`.
function listenCall(a: Ref<Apps>, e: Ref<Expr>): string | undefined {
  const entry = listenEntry(a, e);
  if (entry === undefined) return undefined;
  return serveCallExpr(entry!);
}

function appRefOf(a: Ref<Apps>, name: string): string {
  return `${name}${a.top.has(name) ? "()" : ""}`;
}

function unwrapAwait(e: Ref<Expr>): Ref<Expr> {
  return e.kind === "unary" && e.op === "await" ? e.operand : e;
}

function defaultPortOf(
  src: string,
  e: Ref<Expr>,
): { text: string; literal: boolean } {
  if (e.kind === "int" || e.kind === "float")
    return { text: src.slice(e.start as i64, e.end as i64), literal: true };
  if (e.kind === "string" && /^\d+$/.test(e.value))
    return { text: e.value, literal: true };
  if (e.kind === "binary" && (e.op === "||" || e.op === "??")) {
    const right = defaultPortOf(src, e.right);
    if (right.literal) return right;
  }
  if (e.kind === "call" && e.args.length >= 1) {
    const c: Ref<Expr> = e.callee;
    if (c.kind === "ident" && (c.name === "Number" || c.name === "parseInt")) {
      const inner = defaultPortOf(src, e.args[0]!);
      if (inner.literal) return inner;
    }
  }
  return { text: src.slice(e.start as i64, e.end as i64), literal: false };
}

function onListenCallback(src: string, arg: Ref<Expr>): string | undefined {
  if (arg.kind === "arrow") {
    const arrow = src.indexOf("=>", arg.start as i64);
    if (arrow < 0) return undefined;
    const rest = src.slice(arrow, arg.end as i64);
    if (arg.params.length === 0) return `(_info: ServeInfo) ${rest}`;
    if (arg.params.length === 1) {
      const p0: Ref<Pattern> = arg.params[0]!.pattern;
      if (p0.kind === "ident") return `(${p0.name}: ServeInfo) ${rest}`;
    }
    return undefined;
  }
  if (arg.kind === "function" && !arg.generator) {
    const open = src.indexOf("{", arg.start as i64);
    if (open < 0) return undefined;
    const body = src.slice(open, arg.end as i64);
    if (arg.params.length === 0) return `(_info: ServeInfo) => ${body}`;
    if (arg.params.length === 1) {
      const p0: Ref<Pattern> = arg.params[0]!.pattern;
      if (p0.kind === "ident") return `(${p0.name}: ServeInfo) => ${body}`;
    }
  }
  return undefined;
}

function fetchHandlerExpr(a: Ref<Apps>, e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") {
    if (a.apps.has(e.name)) return `${appRefOf(a, e.name)}.handler()`;
    return e.name;
  }
  if (
    e.kind === "member" &&
    e.name === "fetch" &&
    e.object.kind === "ident" &&
    a.apps.has(e.object.name)
  )
    return `${appRefOf(a, e.object.name)}.handler()`;
  if (e.kind === "arrow") {
    if (e.async) return a.src.slice(e.start as i64, e.end as i64);
    const arrow = a.src.indexOf("=>", e.start as i64);
    if (arrow >= 0 && e.returnType !== undefined) {
      const rt: Ref<TypeNode> = e.returnType!;
      if (!(rt.kind === "ref" && rt.name === "Promise")) {
        const beforeRt = a.src
          .slice(e.start as i64, rt.start as i64)
          .replace(/:\s*$/, "");
        const afterArrow = a.src.slice(arrow, e.end as i64);
        return `async ${beforeRt} ${afterArrow}`;
      }
    }
    return `async ${a.src.slice(e.start as i64, e.end as i64)}`;
  }
  if (e.kind === "function" && !e.generator) {
    if (e.async) return a.src.slice(e.start as i64, e.end as i64);
    return `async ${a.src.slice(e.start as i64, e.end as i64)}`;
  }
  return undefined;
}

function fetchHandlerMethod(
  a: Ref<Apps>,
  p: Ref<ObjectProp>,
): string | undefined {
  if (p.kind !== "method" || p.generator) return undefined;
  const openParen = a.src.indexOf("(", p.start as i64);
  if (openParen < 0) return undefined;
  const afterParams =
    p.params.length > 0
      ? p.params[p.params.length - 1]!.end
      : ((openParen as usize) + 1);
  const closeParen = a.src.indexOf(")", afterParams as i64);
  if (closeParen < 0) return undefined;
  const openBrace = a.src.indexOf("{", closeParen + 1);
  if (openBrace < 0) return undefined;
  const paramText = a.src.slice(openParen, closeParen + 1);
  const bodyText = a.src.slice(openBrace, p.end as i64);
  return `async ${paramText} => ${bodyText}`;
}

// Extracts `{ fetch, port, hostname }` from a Bun.serve / @hono/node-server / export default object.
function serveObject(
  a: Ref<Apps>,
  obj: Ref<Expr>,
  explicit: boolean,
): ServiceEntry | undefined {
  if (obj.kind !== "object") return undefined;
  let handlerText: string | undefined = undefined;
  let portText = "3000";
  let portLiteral = true;
  let hostname: string | undefined = undefined;
  for (const p of obj.props) {
    if (p.kind === "property" && typeof p.key === "string") {
      if (p.key === "fetch") {
        handlerText = fetchHandlerExpr(a, p.value);
      } else if (p.key === "port") {
        const parsed = defaultPortOf(a.src, p.value);
        portText = parsed.text;
        portLiteral = parsed.literal;
      } else if (p.key === "hostname" || p.key === "host") {
        hostname = a.src.slice(p.value.start as i64, p.value.end as i64);
      }
    } else if (p.kind === "shorthand") {
      if (p.name === "fetch") {
        handlerText = "fetch";
      } else if (p.name === "port") {
        portText = "port";
        portLiteral = false;
      } else if (p.name === "hostname") {
        hostname = "hostname";
      }
    } else if (
      p.kind === "method" &&
      typeof p.key === "string" &&
      p.key === "fetch"
    ) {
      handlerText = fetchHandlerMethod(a, p);
    }
  }
  if (handlerText === undefined) return undefined;
  let entry: ServiceEntry = {
    handler: handlerText!,
    portText,
    portLiteral,
    explicit,
  };
  if (hostname !== undefined) entry.hostname = hostname!;
  return entry;
}

// `app.listen(...)` on any known framework app (Express, Koa, Fastify, Hono).
function listenEntry(a: Ref<Apps>, e: Ref<Expr>): ServiceEntry | undefined {
  if (e.kind !== "call" || e.args.length > 3) return undefined;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "member" || callee.name !== "listen") return undefined;
  const target: Ref<Expr> = callee.object;
  if (target.kind !== "ident" || !a.apps.has(target.name)) return undefined;
  let portText = "3000";
  let portLiteral = true;
  let hostname: string | undefined = undefined;
  let onListen: string | undefined = undefined;
  if (e.args.length >= 1) {
    const first: Ref<Expr> = e.args[0]!;
    if (first.kind === "spread") return undefined;
    if (first.kind === "object") {
      for (const p of first.props) {
        if (p.kind === "property" && typeof p.key === "string") {
          if (p.key === "port") {
            const parsed = defaultPortOf(a.src, p.value);
            portText = parsed.text;
            portLiteral = parsed.literal;
          } else if (p.key === "host" || p.key === "hostname") {
            hostname = a.src.slice(p.value.start as i64, p.value.end as i64);
          }
        }
      }
    } else {
      const parsed = defaultPortOf(a.src, first);
      portText = parsed.text;
      portLiteral = parsed.literal;
    }
  }
  for (let i: usize = 1; i < e.args.length; i++) {
    const arg: Ref<Expr> = e.args[i]!;
    if (arg.kind === "string" || arg.kind === "template") {
      hostname = a.src.slice(arg.start as i64, arg.end as i64);
    } else {
      const cb = onListenCallback(a.src, arg);
      if (cb !== undefined) onListen = cb!;
    }
  }
  let entry: ServiceEntry = {
    handler: `${appRefOf(a, target.name)}.handler()`,
    portText,
    portLiteral,
    explicit: true,
  };
  if (hostname !== undefined) entry.hostname = hostname!;
  if (onListen !== undefined) entry.onListen = onListen!;
  return entry;
}

// `Bun.serve({ fetch, port, ... })`, `@hono/node-server`'s `serve(app)` / `serve({ fetch, port })`,
// or `app.listen(...)`.
function serverCallEntry(
  a: Ref<Apps>,
  raw: Ref<Expr>,
): ServiceEntry | undefined {
  const e = unwrapAwait(raw);
  if (e.kind !== "call") return undefined;
  const listen = listenEntry(a, e);
  if (listen !== undefined) return listen;
  const callee: Ref<Expr> = e.callee;
  if (
    callee.kind === "member" &&
    callee.name === "serve" &&
    callee.object.kind === "ident" &&
    callee.object.name === "Bun" &&
    e.args.length === 1
  )
    return serveObject(a, e.args[0]!, true);
  if (
    callee.kind === "ident" &&
    (a.serveNames.has(callee.name) || callee.name === "serve") &&
    e.args.length >= 1 &&
    e.args.length <= 2
  ) {
    const first: Ref<Expr> = e.args[0]!;
    let entry: ServiceEntry | undefined = undefined;
    if (first.kind === "object") {
      entry = serveObject(a, first, true);
    } else if (
      first.kind === "ident" &&
      (a.apps.has(first.name) || a.serveNames.has(callee.name))
    ) {
      entry = {
        handler: `${appRefOf(a, first.name)}.handler()`,
        portText: "3000",
        portLiteral: true,
        explicit: true,
      };
    }
    if (entry === undefined) return undefined;
    if (e.args.length === 2) {
      const cb = onListenCallback(a.src, e.args[1]!);
      if (cb !== undefined) entry!.onListen = cb!;
    }
    return entry;
  }
  return undefined;
}

function containsIdent(n: AnyNode, name: string): boolean {
  if (n.of === "expr" && n.node.kind === "ident" && n.node.name === name)
    return true;
  let found = false;
  forEachChild(n, (c) => {
    if (!found && containsIdent(c, name)) found = true;
  });
  return found;
}

function identUsedOutside(
  program: Ref<Stmt[]>,
  skipIndex: usize,
  name: string,
): boolean {
  for (let i: usize = 0; i < program.length; i++) {
    if (i === skipIndex) continue;
    if (containsIdent({ of: "stmt", node: program[i]! }, name)) return true;
  }
  return false;
}

// Recognises a top-level service entrypoint statement: `export default app`,
// `export default { fetch, port }`, `serve(app)`, `serve({ fetch, port })`, `app.listen(...)`,
// `Bun.serve(...)`, or an unused `const server = Bun.serve(...)` / `app.listen(...)`.
function serviceEntry(
  a: Ref<Apps>,
  st: Ref<Stmt>,
  program: Ref<Stmt[]>,
  index: usize,
): ServiceEntry | undefined {
  if (st.kind === "expr") return serverCallEntry(a, st.expr);
  if (st.kind === "exportDefault" && st.value !== undefined) {
    const val: Ref<Expr> = st.value!;
    if (val.kind === "ident" && a.apps.has(val.name)) {
      return {
        handler: `${appRefOf(a, val.name)}.handler()`,
        portText: "3000",
        portLiteral: true,
        explicit: false,
      };
    }
    if (val.kind === "object") return serveObject(a, val, false);
    return undefined;
  }
  if (st.kind === "let" && st.declarations.length === 1) {
    const d: Ref<Declarator> = st.declarations[0]!;
    if (d.target.kind === "ident" && d.init !== undefined) {
      const entry = serverCallEntry(a, d.init!);
      if (entry !== undefined && !identUsedOutside(program, index, d.target.name))
        return entry;
    }
  }
  return undefined;
}

function serveCallExpr(entry: Ref<ServiceEntry>): string {
  const portExpr = entry.portLiteral
    ? `parseInt(process.env.PORT ?? "", 10) ?? ${entry.portText}`
    : `parseInt(process.env.PORT ?? "", 10) ?? (${entry.portText} as i64)`;
  let opts: string[] = [`port: ${portExpr}`];
  if (entry.hostname !== undefined) opts.push(`hostname: ${entry.hostname!}`);
  if (entry.onListen !== undefined) opts.push(`onListen: ${entry.onListen!}`);
  return `serve({ ${opts.join(", ")} }, ${entry.handler})`;
}

function formatMain(entry: Ref<ServiceEntry>): string {
  const portExpr = entry.portLiteral
    ? `parseInt(process.env.PORT ?? "", 10) ?? ${entry.portText}`
    : `parseInt(process.env.PORT ?? "", 10) ?? (${entry.portText} as i64)`;
  const inlinePort = !entry.portLiteral && mentions(entry.portText, "port");
  let opts: string[] = [];
  if (inlinePort) opts.push(`port: ${portExpr}`);
  else opts.push("port");
  if (entry.hostname !== undefined) opts.push(`hostname: ${entry.hostname!}`);
  if (entry.onListen !== undefined) opts.push(`onListen: ${entry.onListen!}`);
  let lines: string[] = [
    "async function main(): Promise<void> throws IoError {",
  ];
  if (!inlinePort) lines.push(`  const port = ${portExpr};`);
  lines.push(
    `  const server = await serve({ ${opts.join(", ")} }, ${entry.handler});`,
  );
  lines.push("  await server.finished;");
  lines.push("}");
  return lines.join("\n");
}

// The handler `fn` as a Router's: async, taking the request, its body's context calls rewritten.
function handler(
  a: Ref<Apps>,
  framework: Framework,
  fn: Ref<Expr>,
  middleware: boolean,
): string | undefined {
  let names: string[] = [];
  let after = fn.start;
  if (fn.kind === "arrow") {
    if (!paramNames(fn.params, names)) return undefined;
    after = signatureEnd(fn.start, fn.params, fn.returnType);
  } else if (fn.kind === "function") {
    if (fn.generator || !paramNames(fn.params, names)) return undefined;
    after = signatureEnd(fn.start, fn.params, fn.returnType);
  } else return undefined;
  const written = a.src.slice(fn.start as i64, fn.end as i64);
  let h: Handler = { framework, ctx: "", req: "", res: "", next: "" };
  if (framework === "hono" || framework === "koa") {
    const maxParams: usize = framework === "koa" ? 2 : 1;
    if (names.length > maxParams) return undefined;
    h.ctx = names.length > 0 ? names[0]! : "";
    if (framework === "koa" && middleware && names.length > 1)
      h.next = names[1]!;
    h.req = !mentions(written, "req")
      ? "req"
      : !mentions(written, "request")
        ? "request"
        : "";
    if (h.req === "") return undefined;
  } else {
    if (names.length > (framework === "express" ? 3 : 2)) return undefined;
    h.req =
      names.length > 0
        ? names[0]!
        : framework === "express"
          ? "req"
          : "request";
    h.res = names.length > 1 ? names[1]! : "";
  }
  let body = "";
  if (fn.kind === "arrow" && !Array.isArray(fn.body)) {
    const e: Ref<Expr> = fn.body;
    // Fastify sends an object or array a handler gives as JSON.
    if (framework === "fastify" && (e.kind === "object" || e.kind === "array"))
      body = `Response.json(${sub(a, h, e)})`;
    else if (framework === "koa") {
      const assigned = koaAssign(e, h.ctx, "body");
      if (assigned !== undefined) {
        body = koaBodyResponse(a, h, assigned!, undefined);
      } else {
        let edits: Edit[] = [];
        walk(a, h, { of: "expr", node: e }, edits);
        const arrow = a.src.indexOf("=>", after as i64);
        if (arrow < 0) return undefined;
        body = applied(a.src, (arrow as usize) + 2, fn.end, edits).trim();
      }
    } else {
      let edits: Edit[] = [];
      walk(a, h, { of: "expr", node: e }, edits);
      const arrow = a.src.indexOf("=>", after as i64);
      if (arrow < 0) return undefined;
      body = applied(a.src, (arrow as usize) + 2, fn.end, edits).trim();
    }
  } else {
    const open = a.src.indexOf("{", after as i64);
    if (open < 0) return undefined;
    let edits: Edit[] = [];
    if (framework === "koa") {
      const close = fn.end > 0 ? fn.end - 1 : fn.end;
      if (fn.kind === "arrow" && Array.isArray(fn.body))
        walkKoaBlock(a, h, fn.body, edits, close);
      else if (fn.kind === "function")
        walkKoaBlock(a, h, fn.body, edits, close);
    } else {
      if (fn.kind === "arrow" && Array.isArray(fn.body))
        for (const st of fn.body) walk(a, h, { of: "stmt", node: st }, edits);
      else if (fn.kind === "function")
        for (const st of fn.body) walk(a, h, { of: "stmt", node: st }, edits);
    }
    body = applied(a.src, open as usize, fn.end, edits);
  }
  const reqParam = mentions(body, h.req) ? h.req : `_${h.req}`;
  if (middleware && h.next !== "") {
    const nextParam = mentions(body, h.next) ? h.next : `_${h.next}`;
    return `async (${reqParam}, ${nextParam}) => ${body}`;
  }
  return `async (${reqParam}) => ${body}`;
}

type PendingStatus = {
  stmtStart: usize;
  stmtEnd: usize;
  exprStart: usize;
  exprEnd: usize;
  expr: string;
};

// Rewrites a Koa statement block: pairs `ctx.status = code` with `ctx.body = value` into
// `return Response.json(...)` / `return new Response(...)`, rewrites `ctx.throw` and `ctx.redirect`
// into returns, drops redundant bare `return;` after them, and threads `req` through `next()`.
function walkKoaBlock(
  a: Ref<Apps>,
  h: Ref<Handler>,
  stmts: Ref<Stmt[]>,
  out: Mut<Edit[]>,
  closeBrace: usize | undefined,
): void {
  let pending: PendingStatus | undefined = undefined;
  let justReturned = false;
  let savedNext = false;
  let returnedAtEnd = false;
  for (let i: usize = 0; i < stmts.length; i++) {
    const st: Ref<Stmt> = stmts[i]!;
    if (st.kind === "return" && st.value === undefined) {
      if (pending !== undefined) {
        const p = pending!;
        out.push({
          start: p.exprStart,
          end: p.exprEnd,
          text: `return new Response("", { status: ${p.expr} })`,
        });
        out.push({
          start: stmtRemovalStart(a.src, st.start),
          end: stmtRemovalEnd(a.src, st.end),
          text: "",
        });
        pending = undefined;
        justReturned = false;
        returnedAtEnd = true;
        continue;
      }
      if (justReturned) {
        out.push({
          start: stmtRemovalStart(a.src, st.start),
          end: stmtRemovalEnd(a.src, st.end),
          text: "",
        });
        justReturned = false;
        continue;
      }
    }
    justReturned = false;
    if (st.kind === "expr") {
      const e: Ref<Expr> = st.expr;
      const statusVal = koaAssign(e, h.ctx, "status");
      if (statusVal !== undefined) {
        pending = {
          stmtStart: st.start,
          stmtEnd: st.end,
          exprStart: e.start,
          exprEnd: e.end,
          expr: sub(a, h, statusVal!),
        };
        continue;
      }
      const bodyVal = koaAssign(e, h.ctx, "body");
      if (bodyVal !== undefined) {
        let status: string | undefined = undefined;
        if (pending !== undefined) {
          const p = pending!;
          status = p.expr;
          out.push({
            start: stmtRemovalStart(a.src, p.stmtStart),
            end: stmtRemovalEnd(a.src, p.stmtEnd),
            text: "",
          });
          pending = undefined;
        } else if (i + 1 < stmts.length && stmts[i + 1]!.kind === "expr") {
          const nextSt: Ref<Stmt> = stmts[i + 1]!;
          const afterStatus =
            nextSt.kind === "expr"
              ? koaAssign(nextSt.expr, h.ctx, "status")
              : undefined;
          if (afterStatus !== undefined) {
            status = sub(a, h, afterStatus!);
            out.push({
              start: stmtRemovalStart(a.src, nextSt.start),
              end: stmtRemovalEnd(a.src, nextSt.end),
              text: "",
            });
            i++;
          }
        }
        out.push({
          start: e.start,
          end: e.end,
          text: `return ${koaBodyResponse(a, h, bodyVal!, status)}`,
        });
        justReturned = true;
        returnedAtEnd = true;
        continue;
      }
      const r = response(a, h, e);
      if (r !== undefined) {
        let text = r!;
        if (pending !== undefined) {
          const p = pending!;
          if (text.startsWith("Response.redirect(") && !text.includes(",")) {
            text = `${text.slice(0, -1)}, ${p.expr})`;
          }
          out.push({
            start: stmtRemovalStart(a.src, p.stmtStart),
            end: stmtRemovalEnd(a.src, p.stmtEnd),
            text: "",
          });
          pending = undefined;
        }
        out.push({ start: e.start, end: e.end, text: `return ${text}` });
        justReturned = true;
        returnedAtEnd = true;
        continue;
      }
      if (h.next !== "" && isNextCall(e, h.next)) {
        let trailingBareReturn = false;
        if (i + 1 === stmts.length - 1) {
          const nextSt: Ref<Stmt> = stmts[i + 1]!;
          if (nextSt.kind === "return" && nextSt.value === undefined)
            trailingBareReturn = true;
        }
        if (i === stmts.length - 1 || trailingBareReturn) {
          out.push({
            start: e.start,
            end: e.end,
            text: `return await ${h.next}(${h.req})`,
          });
          justReturned = true;
          returnedAtEnd = true;
        } else {
          out.push({
            start: e.start,
            end: e.end,
            text: `const __res = await ${h.next}(${h.req})`,
          });
          savedNext = true;
        }
        continue;
      }
      walk(a, h, { of: "stmt", node: st }, out);
      continue;
    }
    if (st.kind === "if") {
      walk(a, h, { of: "expr", node: st.cond }, out);
      walkKoaBlock(a, h, st.then, out, undefined);
      if (st.else !== undefined) walkKoaBlock(a, h, st.else!, out, undefined);
    } else if (st.kind === "block") {
      walkKoaBlock(a, h, st.body, out, undefined);
    } else if (st.kind === "try") {
      walkKoaBlock(a, h, st.block, out, undefined);
      if (st.handler !== undefined)
        walkKoaBlock(a, h, st.handler!, out, undefined);
      if (st.finalizer !== undefined)
        walkKoaBlock(a, h, st.finalizer!, out, undefined);
    } else if (st.kind === "while" || st.kind === "doWhile") {
      walk(a, h, { of: "expr", node: st.cond }, out);
      walkKoaBlock(a, h, st.body, out, undefined);
    } else if (st.kind === "for") {
      if (st.init !== undefined) walk(a, h, { of: "stmt", node: st.init! }, out);
      if (st.test !== undefined) walk(a, h, { of: "expr", node: st.test! }, out);
      if (st.update !== undefined)
        walk(a, h, { of: "expr", node: st.update! }, out);
      walkKoaBlock(a, h, st.body, out, undefined);
    } else if (st.kind === "forIn" || st.kind === "forOf") {
      walk(a, h, { of: "expr", node: st.right }, out);
      walkKoaBlock(a, h, st.body, out, undefined);
    } else {
      if (st.kind === "return") returnedAtEnd = true;
      walk(a, h, { of: "stmt", node: st }, out);
    }
  }
  if (pending !== undefined) {
    const p = pending!;
    out.push({
      start: p.exprStart,
      end: p.exprEnd,
      text: `return new Response("", { status: ${p.expr} })`,
    });
    returnedAtEnd = true;
  }
  if (savedNext && !returnedAtEnd && closeBrace !== undefined) {
    const lineStart = a.src.lastIndexOf("\n", closeBrace! as i64);
    const indent =
      lineStart >= 0
        ? a.src.slice(lineStart + 1, closeBrace! as i64).replace(/\S.*$/, "")
        : "";
    out.push({
      start: closeBrace!,
      end: closeBrace!,
      text: `  return __res;\n${indent}`,
    });
  }
}

// The RHS of `ctx.<field> = value` or `ctx.response.<field> = value`.
function koaAssign(
  e: Ref<Expr>,
  ctx: string,
  field: string,
): Ref<Expr> | undefined {
  if (ctx === "" || e.kind !== "assign" || e.op !== "=") return undefined;
  const t: Ref<Expr> = e.target;
  if (t.kind !== "member" || t.name !== field) return undefined;
  if (isIdent(t.object, ctx)) return e.value;
  if (
    t.object.kind === "member" &&
    t.object.name === "response" &&
    isIdent(t.object.object, ctx)
  )
    return e.value;
  return undefined;
}

function koaBodyResponse(
  a: Ref<Apps>,
  h: Ref<Handler>,
  val: Ref<Expr>,
  status: string | undefined,
): string {
  const init = status === undefined ? "" : `, { status: ${status!} }`;
  if (val.kind === "object" || val.kind === "array")
    return `Response.json(${sub(a, h, val)}${init})`;
  if (val.kind === "null") return `new Response(""${init})`;
  return `new Response(${sub(a, h, val)}${init})`;
}

// Whether `e` is `await next()` or `next()`.
function isNextCall(e: Ref<Expr>, nextName: string): boolean {
  const inner: Ref<Expr> =
    e.kind === "unary" && e.op === "await" ? e.operand : e;
  return (
    inner.kind === "call" &&
    inner.args.length === 0 &&
    isIdent(inner.callee, nextName)
  );
}

function stmtRemovalStart(src: string, start: usize): usize {
  let at = start;
  while (at > 0) {
    const ch = src.slice((at - 1) as i64, at as i64);
    if (ch === " " || ch === "\t") at--;
    else if (ch === "\n") return at;
    else return start;
  }
  return at;
}

function stmtRemovalEnd(src: string, end: usize): usize {
  const after = stmtEnd(src, end);
  const next = src.slice(after as i64, (after + 1) as i64);
  if (next === "\n" || next === " ") return after + 1;
  return after;
}

function paramNames(params: Ref<Param[]>, out: Mut<string[]>): boolean {
  for (const p of params) {
    if (p.pattern.kind !== "ident" || p.rest) return false;
    out.push(p.pattern.name);
  }
  return true;
}

function signatureEnd(
  start: usize,
  params: Ref<Param[]>,
  returnType: Ref<TypeNode | undefined>,
): usize {
  let at = start;
  for (const p of params) if (p.end > at) at = p.end;
  if (returnType !== undefined && returnType.end > at) at = returnType.end;
  return at;
}

// Rewrites a handler's body: the context's responses and request reads, and for Express and
// Fastify a response sent as a statement made the handler's return.
function walk(
  a: Ref<Apps>,
  h: Ref<Handler>,
  n: AnyNode,
  out: Mut<Edit[]>,
): void {
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    if (st.kind === "expr" && h.framework !== "hono") {
      const e: Ref<Expr> = st.expr;
      const r = response(a, h, e);
      if (r !== undefined) {
        out.push({ start: e.start, end: e.end, text: `return ${r!}` });
        return;
      }
    }
    if (
      st.kind === "return" &&
      st.value !== undefined &&
      h.framework === "fastify"
    ) {
      const v: Ref<Expr> = st.value!;
      if (v.kind === "object" || v.kind === "array") {
        out.push({
          start: v.start,
          end: v.end,
          text: `Response.json(${sub(a, h, v)})`,
        });
        return;
      }
    }
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    const r = response(a, h, e) ?? request(a, h, e);
    if (r !== undefined) {
      out.push({ start: e.start, end: e.end, text: r! });
      return;
    }
  }
  forEachChild(n, (c) => walk(a, h, c, out));
}

// `e`'s text with the handler's rewrites made inside it.
function sub(a: Ref<Apps>, h: Ref<Handler>, e: Ref<Expr>): string {
  let edits: Edit[] = [];
  walk(a, h, { of: "expr", node: e }, edits);
  return applied(a.src, e.start, e.end, edits);
}

// The Response a context call stands for: Hono's `c.json(v, status)`, `c.text`, `c.html`, `c.body`,
// `c.redirect` and `c.notFound()`, or Express's and Fastify's `res.json(v)`, `send`, `end`,
// `sendStatus` and `redirect`, after an optional `status(n)` or `code(n)`.
function response(
  a: Ref<Apps>,
  h: Ref<Handler>,
  e: Ref<Expr>,
): string | undefined {
  if (e.kind !== "call") return undefined;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "member") return undefined;
  let args: string[] = [];
  for (const x of e.args) {
    if (x.kind === "spread") return undefined;
    args.push(sub(a, h, x));
  }
  const inner: Ref<Expr> = callee.object;
  if (h.framework === "hono")
    return isIdent(inner, h.ctx) ? hono(callee.name, args) : undefined;
  if (h.framework === "koa")
    return isIdent(inner, h.ctx) ? koaResponse(callee.name, args) : undefined;
  let status: string | undefined = undefined;
  if (!isIdent(inner, h.res)) {
    if (inner.kind !== "call" || inner.args.length !== 1) return undefined;
    const link: Ref<Expr> = inner.callee;
    if (
      link.kind !== "member" ||
      (link.name !== "status" && link.name !== "code") ||
      !isIdent(link.object, h.res)
    )
      return undefined;
    status = sub(a, h, inner.args[0]!);
  }
  const init = status === undefined ? "" : `, { status: ${status!} }`;
  switch (callee.name) {
    case "json":
      return args.length === 1
        ? `Response.json(${args[0]!}${init})`
        : undefined;
    case "send": {
      if (args.length === 0) return `new Response(""${init})`;
      if (args.length !== 1) return undefined;
      const v: Ref<Expr> = e.args[0]!;
      return v.kind === "object" || v.kind === "array"
        ? `Response.json(${args[0]!}${init})`
        : `new Response(${args[0]!}${init})`;
    }
    case "end":
      return args.length === 0 ? `new Response(""${init})` : undefined;
    case "sendStatus":
      return args.length === 1 && status === undefined
        ? `new Response("", { status: ${args[0]!} })`
        : undefined;
    case "redirect": {
      if (args.length === 1)
        return status === undefined
          ? `Response.redirect(${args[0]!})`
          : `Response.redirect(${args[0]!}, ${status!})`;
      if (args.length !== 2) return undefined;
      // Express takes (status, url), Fastify 4 (code, url) and Fastify 5 (url, code).
      const first: Ref<Expr> = e.args[0]!;
      return first.kind === "string" || first.kind === "template"
        ? `Response.redirect(${args[0]!}, ${args[1]!})`
        : `Response.redirect(${args[1]!}, ${args[0]!})`;
    }
    default:
      return undefined;
  }
}

function hono(name: string, args: Ref<string[]>): string | undefined {
  const init = args.length > 1 ? `, { status: ${args[1]!} }` : "";
  if (name === "notFound")
    return args.length === 0
      ? `new Response("404 Not Found", { status: 404 })`
      : undefined;
  if (args.length < 1 || args.length > 2) return undefined;
  switch (name) {
    case "json":
      return `Response.json(${args[0]!}${init})`;
    case "text":
    case "body":
      return `new Response(${args[0]!}${init})`;
    case "html":
      return `new Response(${args[0]!}, { ${args.length > 1 ? `status: ${args[1]!}, ` : ""}headers: { ${HTML} } })`;
    case "redirect":
      return `Response.redirect(${args.join(", ")})`;
    default:
      return undefined;
  }
}

function koaResponse(name: string, args: Ref<string[]>): string | undefined {
  if (name === "throw") {
    if (args.length === 1) return `new Response("", { status: ${args[0]!} })`;
    if (args.length >= 2)
      return `new Response(${args[1]!}, { status: ${args[0]!} })`;
    return undefined;
  }
  if (name === "redirect") {
    if (args.length >= 1 && args.length <= 2)
      return `Response.redirect(${args[0]!})`;
    return undefined;
  }
  return undefined;
}

// A read of the request written for Fish's Request: Hono's `c.req`, `c.req.raw`, `c.req.header(n)`
// and `c.req.query(n)`, Koa's `ctx.params`, `ctx.query`, `ctx.request.body`, `ctx.get`, `ctx.headers`,
// or Express's and Fastify's `req.params.x`, `req.query.x`, `req.headers.x` and Express's `req.get(n)`.
function request(
  a: Ref<Apps>,
  h: Ref<Handler>,
  e: Ref<Expr>,
): string | undefined {
  if (h.framework === "hono") {
    if (e.kind === "member") {
      if (e.name === "req" && isIdent(e.object, h.ctx)) return h.req;
      if (e.name === "raw" && isContextReq(e.object, h)) return h.req;
      return undefined;
    }
    if (e.kind !== "call") return undefined;
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || !isContextReq(callee.object, h))
      return undefined;
    if (callee.name === "json" && e.args.length === 0 && e.typeArgs.length === 0)
      return `${h.req}.json<Json>()`;
    if (e.args.length !== 1) return undefined;
    const arg = sub(a, h, e.args[0]!);
    if (callee.name === "header") return `${h.req}.headers.get(${arg})`;
    if (callee.name === "query")
      return `new URL(${h.req}.url).searchParams.get(${arg})`;
    return undefined;
  }
  if (h.framework === "koa") return koaRequest(a, h, e);
  if (e.kind === "member") {
    const o: Ref<Expr> = e.object;
    if (o.kind !== "member" || !isIdent(o.object, h.req)) return undefined;
    const key = JSON.stringify(e.name);
    if (o.name === "params") return `${h.req}.param(${key})`;
    if (o.name === "query")
      return `new URL(${h.req}.url).searchParams.get(${key})`;
    if (o.name === "headers") return `${h.req}.headers.get(${key})`;
    return undefined;
  }
  if (h.framework !== "express" || e.kind !== "call" || e.args.length !== 1)
    return undefined;
  const callee: Ref<Expr> = e.callee;
  if (
    callee.kind !== "member" ||
    (callee.name !== "get" && callee.name !== "header") ||
    !isIdent(callee.object, h.req)
  )
    return undefined;
  return `${h.req}.headers.get(${sub(a, h, e.args[0]!)})`;
}

function koaRequest(
  a: Ref<Apps>,
  h: Ref<Handler>,
  e: Ref<Expr>,
): string | undefined {
  if (e.kind === "member") {
    const o: Ref<Expr> = e.object;
    if (isKoaRequest(o, h) && e.name === "body") return `await ${h.req}.text()`;
    if (isIdent(o, h.ctx) || isKoaRequest(o, h)) {
      if (e.name === "path") return `${h.req}.path`;
      if (e.name === "method") return `${h.req}.method`;
      if (e.name === "url") return `${h.req}.url`;
    }
    if (o.kind === "member" && (isIdent(o.object, h.ctx) || isKoaRequest(o.object, h))) {
      const key = JSON.stringify(e.name);
      if (o.name === "params") return `${h.req}.param(${key})`;
      if (o.name === "query")
        return `new URL(${h.req}.url).searchParams.get(${key})`;
      if (o.name === "headers" || o.name === "header")
        return `${h.req}.headers.get(${key})`;
    }
    return undefined;
  }
  if (e.kind === "index") {
    const o: Ref<Expr> = e.object;
    if (o.kind === "member" && (isIdent(o.object, h.ctx) || isKoaRequest(o.object, h))) {
      const key = sub(a, h, e.index);
      if (o.name === "params") return `${h.req}.param(${key})`;
      if (o.name === "query")
        return `new URL(${h.req}.url).searchParams.get(${key})`;
      if (o.name === "headers" || o.name === "header")
        return `${h.req}.headers.get(${key})`;
    }
    return undefined;
  }
  if (e.kind === "call" && e.args.length === 1) {
    const callee: Ref<Expr> = e.callee;
    if (
      callee.kind === "member" &&
      callee.name === "get" &&
      (isIdent(callee.object, h.ctx) || isKoaRequest(callee.object, h))
    )
      return `${h.req}.headers.get(${sub(a, h, e.args[0]!)})`;
  }
  if (e.kind === "call" && e.args.length === 0 && h.next !== "" && isIdent(e.callee, h.next))
    return `${h.next}(${h.req})`;
  return undefined;
}

// Whether `e` is Koa's `ctx.request`.
function isKoaRequest(e: Ref<Expr>, h: Ref<Handler>): boolean {
  return (
    e.kind === "member" && e.name === "request" && isIdent(e.object, h.ctx)
  );
}

function isIdent(e: Ref<Expr>, name: string): boolean {
  return name !== "" && e.kind === "ident" && e.name === name;
}

// Whether `e` is Hono's `c.req`.
function isContextReq(e: Ref<Expr>, h: Ref<Handler>): boolean {
  return e.kind === "member" && e.name === "req" && isIdent(e.object, h.ctx);
}

// Whether `text` uses `name` as a whole word.
function mentions(text: string, name: string): boolean {
  let at = text.indexOf(name);
  while (at >= 0) {
    const before = text.slice(at === 0 ? 0 : at - 1, at);
    const after = text.slice(
      at + (name.length as i64),
      at + (name.length as i64) + 1,
    );
    if (!/[\w$.]/.test(before) && !/[\w$]/.test(after)) return true;
    at = text.indexOf(name, at + 1);
  }
  return false;
}

// Past a trailing semicolon after `end`, since declaration and expression statement spans stop
// before it.
export function stmtEnd(src: string, end: usize): usize {
  let at = end;
  while (
    at < src.length &&
    (src.slice(at as i64, (at + 1) as i64) === " " ||
      src.slice(at as i64, (at + 1) as i64) === "\t")
  )
    at++;
  if (at < src.length && src.slice(at as i64, (at + 1) as i64) === ";")
    return at + 1;
  return end;
}

// Past any trailing semicolon and line break after `end`, so a removed statement leaves neither an
// empty statement nor a blank line.
export function lineEnd(src: string, end: usize): usize {
  let at = stmtEnd(src, end);
  if (src.slice(at as i64, (at + 1) as i64) === "\r") at++;
  return src.slice(at as i64, (at + 1) as i64) === "\n" ? at + 1 : at;
}

// `src` from `start` to `end` with `edits` made; one overlapping an earlier one is left out. An
// insertion goes before a replacement starting where it does.
export function applied(
  src: string,
  start: usize,
  end: usize,
  edits: Ref<Edit[]>,
): string {
  let sorted = edits.map((e) => ({ start: e.start, end: e.end, text: e.text }));
  sorted.sort((x, y) =>
    x.start < y.start
      ? -1
      : x.start > y.start
        ? 1
        : x.end < y.end
          ? -1
          : x.end > y.end
            ? 1
            : 0,
  );
  let text = "";
  let at = start;
  for (const e of sorted) {
    if (e.start < at || e.end > end) continue;
    text += src.slice(at as i64, e.start as i64) + e.text;
    at = e.end;
  }
  return text + src.slice(at as i64, end as i64);
}
