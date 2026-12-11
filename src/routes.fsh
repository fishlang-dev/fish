import type { Edit } from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type { Expr, Param, Pattern, Stmt, TypeNode } from "./parser.fsh";

// Hono, Express and Fastify apps, known by the framework's import, and their route registrations
// written for std's Router: the app made with `new Router()`, each handler an async function taking
// the Request and giving a Response, and the context's, `res`'s or `reply`'s calls the Response they
// stand for. A top-level app with routes becomes a function building it, since Fish allows only
// declarations at the top level. What isn't recognised is left as written, for the checker to refuse.

type Framework = "hono" | "express" | "fastify";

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
  top: Set<string>;
};
// A handler being rewritten: `ctx` is Hono's context, `req` the request's name, `res` Express's
// `res` or Fastify's `reply`.
type Handler = { framework: Framework; ctx: string; req: string; res: string };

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
      if (callee.kind === "member" && ROUTE_METHODS.has(callee.name)) {
        const target: Ref<Expr> = callee.object;
        if (target.kind === "ident" && a.apps.has(target.name))
          out.push(e.start);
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
  if (a.factories.size === 0) return { text: src, count: 0 };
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
    if (call === undefined || !a.top.has(targetOf(call!))) continue;
    const text = registration(a, call!);
    if (text === undefined) continue;
    moved.push([targetOf(call!), text!]);
    edits.push({ start: st.start, end: lineEnd(src, st.end), text: "" });
    count++;
  }
  for (const st of program) {
    const decl: Ref<Stmt> = st.kind === "export" ? st.body : st;
    const name = topApp(a, decl);
    if (name !== undefined && a.top.has(name!)) {
      let body = [`  let ${name!} = new Router();`];
      for (const [app, r] of moved) if (app === name!) body.push(`  ${r};`);
      body.push(`  return ${name!};`);
      edits.push({
        start: decl.start,
        end: decl.end,
        text: `function ${name!}(): Router {\n${body.join("\n")}\n}`,
      });
    } else if (
      st.kind !== "import" &&
      !(st.kind === "expr" && edits.some((e) => e.start === st.start))
    )
      count += rewrite(a, { of: "stmt", node: st }, edits, false);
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
    top: new Set<string>(),
  };
  for (const st of program) {
    if (st.kind !== "import") continue;
    const framework = frameworkOf(st.module);
    if (framework === undefined) continue;
    a.imports.push([st.start, st.end]);
    if (st.default !== undefined && framework !== "hono")
      a.factories.set(st.default!, framework!);
    if (st.named === undefined) continue;
    for (const s of st.named!) {
      const local = s.alias ?? s.name;
      if (
        s.name === "Hono" ||
        (framework === "fastify" &&
          (s.name === "fastify" || s.name === "Fastify")) ||
        (framework === "express" && s.name === "Router")
      )
        a.factories.set(local, framework!);
      if (
        s.name === "Hono" ||
        s.name === "Express" ||
        s.name === "Application" ||
        s.name === "Router" ||
        s.name === "FastifyInstance"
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
  return undefined;
}

function bindings(a: Mut<Apps>, n: AnyNode): void {
  if (n.of === "declarator") {
    const d = n.node;
    const init: Ref<Expr | undefined> = d.init;
    if (d.target.kind === "ident" && init !== undefined) {
      const framework = factory(a, init);
      if (framework !== undefined) a.apps.set(d.target.name, framework!);
    }
  }
  forEachChild(n, (c) => bindings(a, c));
}

// The framework whose app `e` makes: `new Hono()`, `express()`, `express.Router()`, `Router()` or
// `Fastify()`.
function factory(a: Ref<Apps>, e: Ref<Expr>): Framework | undefined {
  if (e.kind === "new") {
    const callee: Ref<Expr> = e.callee;
    return callee.kind === "ident" && a.factories.get(callee.name) === "hono"
      ? "hono"
      : undefined;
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
  }
  let count: usize = 0;
  forEachChild(n, (c) => {
    count += rewrite(a, c, out, below);
  });
  return count;
}

// A registration on a known app written for a Router: `app.get(path, handler)` and the other
// methods, and a sub-app mounted with Hono's `route` or Express's `use`.
function registration(a: Ref<Apps>, e: Ref<Expr>): string | undefined {
  if (e.kind !== "call" || e.args.length !== 2) return undefined;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "member") return undefined;
  const target: Ref<Expr> = callee.object;
  if (target.kind !== "ident") return undefined;
  const framework = a.apps.get(target.name);
  const path: Ref<Expr> = e.args[0]!;
  if (framework === undefined || path.kind === "spread") return undefined;
  const pathText = a.src.slice(path.start as i64, path.end as i64);
  const second: Ref<Expr> = e.args[1]!;
  if (
    callee.name === "route" ||
    (framework === "express" && callee.name === "use")
  ) {
    if (second.kind !== "ident" || !a.apps.has(second.name)) return undefined;
    return `${target.name}.route(${pathText}, ${second.name}${a.top.has(second.name) ? "()" : ""})`;
  }
  if (!ROUTE_METHODS.has(callee.name)) return undefined;
  const h = handler(a, framework!, second);
  return h === undefined
    ? undefined
    : `${target.name}.${callee.name}(${pathText}, ${h!})`;
}

// The handler `fn` as a Router's: async, taking the request, its body's context calls rewritten.
function handler(
  a: Ref<Apps>,
  framework: Framework,
  fn: Ref<Expr>,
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
  let h: Handler = { framework, ctx: "", req: "", res: "" };
  if (framework === "hono") {
    if (names.length > 1) return undefined;
    h.ctx = names.length > 0 ? names[0]! : "";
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
    else {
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
    if (fn.kind === "arrow" && Array.isArray(fn.body))
      for (const st of fn.body) walk(a, h, { of: "stmt", node: st }, edits);
    else if (fn.kind === "function")
      for (const st of fn.body) walk(a, h, { of: "stmt", node: st }, edits);
    body = applied(a.src, open as usize, fn.end, edits);
  }
  return `async (${mentions(body, h.req) ? h.req : `_${h.req}`}) => ${body}`;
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

// A read of the request written for Fish's Request: Hono's `c.req`, `c.req.raw`, `c.req.header(n)`
// and `c.req.query(n)`, or Express's and Fastify's `req.params.x`, `req.query.x`, `req.headers.x`
// and Express's `req.get(n)`.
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
    if (e.kind !== "call" || e.args.length !== 1) return undefined;
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || !isContextReq(callee.object, h))
      return undefined;
    const arg = sub(a, h, e.args[0]!);
    if (callee.name === "header") return `${h.req}.headers.get(${arg})`;
    if (callee.name === "query")
      return `new URL(${h.req}.url).searchParams.get(${arg})`;
    return undefined;
  }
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

// Past the line break after `end`, so a removed statement leaves no blank line.
export function lineEnd(src: string, end: usize): usize {
  return src.slice(end as i64, (end + 1) as i64) === "\n" ? end + 1 : end;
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
