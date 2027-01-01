// `client<typeof router>(baseUrl)`, lowered before checking into a class of the program's own:
// one async method per route added to the router before the call, named and shaped as `fishc
// client` writes them, and the call made a `new` of it. The class starts the body declaring the
// router, so hoisting makes it program-wide and the types its handlers name are in sight. A
// route's types are those its handler writes, as the router reads them. `client<typeof service>()`
// does the same for a service, a top-level function returning the router it declares, from any
// file, its calls going to that router linked in or over HTTP as the topology file says.
import type { RouteRow, SqlSchemaFile } from "./compilation.fsh";
import { catalogued, noted, type CompileError } from "./diag.fsh";
import { bodyOwner, ObjectClasses } from "./locals.fsh";
import {
  nextId,
  renumberTypeNode,
  respanClassMember,
  Rewrites,
  someNode,
  walk,
  type AnyNode,
  type Ids,
} from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type Declarator,
  type Expr,
  type Param,
  type Pattern,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { writtenAt, type SourceFile } from "./program.fsh";
import {
  cloneClassMember,
  cloneExpr,
  cloneParam,
  cloneStmt,
  cloneStmts,
  cloneTypeNode,
  rebuiltStmts,
} from "./rebuild.fsh";
import { servicePlaces } from "./topology.fsh";

const VERBS = ["get", "post", "put", "patch", "delete"];

// A route's path as OpenAPI writes it, `:id` and `:id{pattern}` as `{id}`, and the parameters it names.
export function templated(path: string): { path: string; params: string[] } {
  let params: string[] = [];
  let segments: string[] = [];
  for (const s of path.split("/")) {
    if (s === "") continue;
    if (s.startsWith(":")) {
      const name = s.includes("{") ? s.slice(1, s.indexOf("{")) : s.slice(1);
      params.push(name);
      segments.push(`{${name}}`);
    } else segments.push(s);
  }
  return { path: `/${segments.join("/")}`, params };
}

// A method's name from its operation: the method, then each word of the path, as `getUsersId`.
export function methodName(method: string, path: string): string {
  let name = method;
  for (const word of path.split(/[^A-Za-z0-9]+/))
    if (word !== "") name += word[0].toUpperCase() + word.slice(1);
  return name === method ? `${name}Root` : name;
}

export function ident(name: string): string {
  const cleaned = name.replace(/[^A-Za-z0-9_$]/g, "_");
  return /^[0-9]/.test(cleaned) ? `_${cleaned}` : cleaned;
}

// A router declared in a body: its name, where its declaration starts, and how many parameters
// its handlers take before the body's, the request and, for a StateRouter, the state.
type Declared = { name: string; start: usize; skip: usize };
// What a handler writes: its parameters, its return type and whether it is async.
type Handler = {
  params: Param[];
  returns: TypeNode | undefined;
  async: boolean;
};
// A client method's route: its method, its path with `{params}` and the params in order, the
// body type its handler reads, and what it answers with: JSON of `answer`, nothing, or its own
// response.
type ClientRoute = {
  method: string;
  path: string;
  params: string[];
  body: TypeNode | undefined;
  answer: TypeNode | undefined;
  gives: "json" | "void" | "response";
};
// A service: a top-level function taking nothing that declares a router and returns it. `router`
// is the one it returns, `body` its statements, `end` where its return is, and `written` the name
// its file declares it by, which the topology file names it by.
type Service = {
  router: Declared;
  body: Stmt[];
  end: usize;
  written: string;
};
// How a service client reaches its service: the function making its router and the URL the
// topology gives it, "" when it is linked into this binary.
type Reach = { fn: string; url: string };

// The router a call `client<typeof X>(...)` names, if it is one.
function clientTarget(e: Ref<Expr>): string | undefined {
  if (
    e.kind !== "call" ||
    e.callee.kind !== "ident" ||
    e.callee.name !== "client" ||
    e.typeArgs.length !== 1
  )
    return undefined;
  const t: Ref<TypeNode> = e.typeArgs[0]!;
  if (t.kind !== "query" || t.target.kind !== "ref" || t.target.args.length > 0)
    return undefined;
  return t.target.name;
}

// Whether a type a handler gives is a response it makes itself: a Response, or a class with an
// `intoResponse` method.
function ownResponse(t: Ref<TypeNode>, responding: Ref<Set<string>>): boolean {
  return (
    t.kind === "ref" &&
    t.args.length === 0 &&
    (t.name === "Response" || responding.has(t.name))
  );
}

// A route's path as a client sends it, each `{param}` encoded as one segment.
function pathText(path: string): string {
  let parts: string[] = [];
  let literal = "";
  for (const s of path.split("/")) {
    if (s === "") continue;
    literal += "/";
    if (s.startsWith("{") && s.endsWith("}")) {
      parts.push(JSON.stringify(literal));
      literal = "";
      parts.push(`fsh_segment(${ident(s.slice(1, -1))})`);
    } else literal += s;
  }
  if (literal !== "" || parts.length === 0)
    parts.push(JSON.stringify(literal === "" ? "/" : literal));
  return parts.join(" + ");
}

function methodText(
  r: Ref<ClientRoute>,
  name: string,
  i: usize,
  service: boolean,
): string {
  let params: string[] = [];
  for (const p of r.params) params.push(`${ident(p)}: string`);
  if (r.body !== undefined) params.push(`body: fsh_body${i}`);
  const sender = service
    ? "fsh_call(this.link, this.base, this.timeout, "
    : "fsh_send(this.base, ";
  const sent = `await ${sender}${JSON.stringify(r.method.toUpperCase())}, ${pathText(r.path)}, ${r.body !== undefined ? "JSON.stringify(body)" : "null"})`;
  const head = `  async ${name}(${params.join(", ")}): Promise<${r.gives === "json" ? `fsh_answer${i}` : r.gives === "void" ? "void" : "Response"}> throws fsh_error {\n`;
  if (r.gives === "void") return `${head}    ${sent};\n  }\n`;
  if (r.gives === "response") return `${head}    return ${sent};\n  }\n`;
  return `${head}    const fsh_res = ${sent};\n    try {\n      return await fsh_res.json<fsh_answer${i}>();\n    } catch (fsh_e) {\n      throw new fsh_error(0, "the response isn't the JSON its type reads: " + fsh_e.message);\n    }\n  }\n`;
}

class RouterClients {
  c: ObjectClasses;
  // The program's top-level functions, by name, and its classes making their own response.
  handlers = new Map<string, Handler>();
  responding = new Set<string>();
  walker: RouteWalker = new RouteWalker(
    new Map<string, Helper>(),
    new Map<string, ConstVal>(),
  );
  // What std's ClientError is named in this program.
  error: string = "ClientError";
  // The client calls lowered, by id, and the errors found.
  lowered = new Set<usize>();
  errors: CompileError[] = [];
  // The program's services by name, the topology file, what it says once read, and each top-level
  // function's name as its file writes it.
  services = new Map<string, Service>();
  topology: SqlSchemaFile | undefined;
  places: Map<string, string> | undefined = undefined;
  shown: Map<string, string>;

  constructor(
    lastId: usize,
    topology: SqlSchemaFile | undefined,
    shown: Map<string, string>,
  ) {
    this.c = new ObjectClasses(lastId);
    this.topology = topology;
    this.shown = shown;
  }

  // The program's top-level declarations a client reads.
  declarations(this: Mut<this>, program: Ref<Stmt[]>): void {
    const decls = collectProgramDecls(program);
    this.walker = new RouteWalker(decls.helpers, decls.arrays);
    for (const top of program) {
      const s: Ref<Stmt> = top.kind === "export" ? top.body : top;
      if (
        s.kind === "function" &&
        s.body !== undefined &&
        s.typeParams.length === 0 &&
        s.params.length === 0
      ) {
        const made = serviceIn(s.body!, this.shown.get(s.name) ?? s.name);
        if (made !== undefined) this.services.set(s.name, made!);
      }
      if (
        s.kind === "function" &&
        s.body !== undefined &&
        s.typeParams.length === 0
      )
        this.handlers.set(s.name, {
          params: s.params.map((p) => cloneParam(p)),
          returns:
            s.returnType === undefined
              ? undefined
              : cloneTypeNode(s.returnType!),
          async: s.async,
        });
      if (s.kind === "let")
        for (const d of s.declarations) {
          if (d.target.kind !== "ident" || d.init === undefined) continue;
          const init: Ref<Expr> = d.init!;
          if (init.kind === "arrow" && init.typeParams.length === 0)
            this.handlers.set(d.target.name, {
              params: init.params.map((p) => cloneParam(p)),
              returns:
                init.returnType === undefined
                  ? undefined
                  : cloneTypeNode(init.returnType!),
              async: init.async,
            });
        }
      if (s.kind === "class" && s.name !== undefined) {
        if (s.name === "ClientError") this.error = "std ClientError";
        if (
          s.members.some(
            (m) => m.kind === "method" && m.name === "intoResponse",
          )
        )
          this.responding.add(s.name!);
      }
      if (
        (s.kind === "typeAlias" || s.kind === "interface") &&
        s.name === "ClientError"
      )
        this.error = "std ClientError";
    }
  }

  // The clients of the routers `body` declares, made at its start.
  owner(this: Mut<this>, n: Ref<AnyNode>, body: Ref<Stmt[]>): void {
    const routers = routersOf(body);
    if (routers.length === 0 && this.services.size === 0) return;
    let calls: Expr[] = [];
    walk({ of: "stmts", node: body }, (m) => {
      if (m.of !== "expr") return;
      const e: Ref<Expr> = m.node;
      if (clientTarget(e) !== undefined) calls.push(cloneExpr(e));
    });
    let classes: Stmt[] = [];
    for (const call of calls) {
      const target = clientTarget(call);
      if (target === undefined || this.lowered.has(call.id)) continue;
      const router = declaredBefore(routers, target, call.start);
      if (router === undefined) {
        const made = this.serviceClient(call, target!);
        if (made !== undefined) classes.push(made!);
        continue;
      }
      this.lowered.add(call.id);
      if (
        call.kind !== "call" ||
        call.args.length !== 1 ||
        call.args[0]!.kind === "spread"
      ) {
        this.errors.push(
          catalogued(
            "E0512",
            "routeclient.baseUrl",
            [target],
            call.start,
            call.end,
          ),
        );
        continue;
      }
      let routes: ClientRoute[] = [];
      this.routesOf(router!, call.start, body, routes);
      try {
        const made = this.clientClass(call, routes);
        if (made !== undefined) classes.push(made);
      } catch (e) {
        this.errors.push(e);
      }
    }
    if (classes.length > 0) this.c.startWith(n, classes);
  }

  // The client of the service `target` names, when it names one, with the call made a `new` of it.
  serviceClient(
    this: Mut<this>,
    call: Ref<Expr>,
    target: string,
  ): Stmt | undefined {
    const found = this.services.get(target);
    if (found === undefined) return undefined;
    const s = copiedService(found!);
    this.lowered.add(call.id);
    if (call.kind !== "call" || call.args.length > 0) {
      this.errors.push(
        catalogued(
          "E0512",
          "routeclient.serviceArgs",
          [s.written],
          call.start,
          call.end,
        ),
      );
      return undefined;
    }
    let routes: ClientRoute[] = [];
    this.routesOf(s.router, s.end, s.body, routes);
    try {
      const url = this.placeOf(s.written, call);
      return this.clientClass(call, routes, { fn: target, url });
    } catch (e) {
      this.errors.push(e);
      return undefined;
    }
  }

  // The URL the topology file gives the service it names `name`, "" when it is linked.
  /** @throws {CompileError} */
  placeOf(this: Mut<this>, name: string, call: Ref<Expr>): string {
    if (this.topology === undefined) return "";
    if (this.places === undefined)
      this.places = servicePlaces(this.topology!, call.start, call.end);
    return this.places!.get(name) ?? "";
  }

  // The routes added to `router` before `before`, each method and path once, the first standing
  // for it as the first is the one that runs.
  routesOf(
    this: Mut<this>,
    router: Ref<Declared>,
    before: usize,
    body: Ref<Stmt[]>,
    out: Mut<ClientRoute[]>,
  ): void {
    this.walker.run(body, before);
    let table: Added[] = [];
    for (const r of this.walker.routers) {
      if (r.owned && r.name === router.name && r.start === router.start) {
        for (const a of r.routes) table.push(cloneAdded(a));
      }
    }
    for (const a of table) {
      if (a.unknown) continue;
      const call: Ref<Expr> = a.call;
      if (
        call.kind !== "call" ||
        (a.method !== "all" && !VERBS.includes(a.method))
      )
        continue;
      const route = this.typesOf(call.args[call.args.length - 1]!, router.skip);
      if (route === undefined) continue;
      const at = templated(a.segments.join("/"));
      for (const m of a.method === "all" ? VERBS : [a.method]) {
        if (out.some((r) => r.method === m && r.path === at.path)) continue;
        out.push({
          method: m,
          path: at.path,
          params: at.params.clone(),
          body:
            route.body === undefined ? undefined : cloneTypeNode(route.body!),
          answer:
            route.answer === undefined
              ? undefined
              : cloneTypeNode(route.answer!),
          gives: route.gives,
        });
      }
    }
  }

  // The body and answer a handler writes, read as the router reads them; undefined for a handler
  // the router can't take, such as a generic one.
  typesOf(
    this: Ref<this>,
    handler: Ref<Expr>,
    skip: usize,
  ):
    | {
        body: TypeNode | undefined;
        answer: TypeNode | undefined;
        gives: "json" | "void" | "response";
      }
    | undefined {
    let h: Handler | undefined = undefined;
    if (handler.kind === "arrow" && handler.typeParams.length === 0)
      h = {
        params: handler.params.map((p) => cloneParam(p)),
        returns:
          handler.returnType === undefined
            ? undefined
            : cloneTypeNode(handler.returnType!),
        async: handler.async,
      };
    else if (handler.kind === "ident") {
      const named = this.handlers.get(handler.name);
      if (named !== undefined)
        h = {
          params: named.params.map((p) => cloneParam(p)),
          returns:
            named.returns === undefined
              ? undefined
              : cloneTypeNode(named.returns!),
          async: named.async,
        };
    }
    // A handler held in a variable says nothing the router reads: it answers with its own response.
    if (h === undefined)
      return handler.kind === "ident"
        ? { body: undefined, answer: undefined, gives: "response" }
        : undefined;
    const body =
      h.params.length > skip && h.params[skip]!.type !== undefined
        ? cloneTypeNode(h.params[skip]!.type!)
        : undefined;
    let given: TypeNode | undefined = undefined;
    const returns = h.returns;
    if (
      returns !== undefined &&
      returns.kind === "ref" &&
      returns.name === "Promise" &&
      returns.args.length === 1
    )
      given = cloneTypeNode(returns.args[0]!);
    else if (returns !== undefined && !h.async) given = cloneTypeNode(returns!);
    if (given === undefined || ownResponse(given!, this.responding))
      return { body, answer: undefined, gives: "response" };
    if (
      given.kind === "ref" &&
      given.name === "void" &&
      given.args.length === 0
    )
      return { body, answer: undefined, gives: "void" };
    return { body, answer: given, gives: "json" };
  }

  // The class a client call makes, with the call made a `new` of it.
  /** @throws {CompileError} */
  clientClass(
    this: Mut<this>,
    call: Ref<Expr>,
    routes: Ref<ClientRoute[]>,
    reach?: Reach,
  ): Stmt | undefined {
    const name = `@client${call.id}`;
    let text = `class fsh_client {\n  base: string;\n  constructor(base: string) {\n    this.base = base;\n  }\n`;
    // A service client is made with nothing: the topology decided where its calls go, to the
    // service's router built for it or to the URL, and `timeout` gives up on a call, 0 never.
    if (reach !== undefined)
      text = `class fsh_client {\n  base: string;\n  timeout: i64 = 0;\n  link: ServeHandler | undefined;\n  constructor() {\n    this.base = ${JSON.stringify(reach.url)};\n    this.link = ${reach.url === "" ? "fsh_service().handler()" : "undefined"};\n  }\n`;
    let used = new Set<string>();
    for (let i: usize = 0; i < routes.length; i++) {
      const r: Ref<ClientRoute> = routes[i]!;
      const base = methodName(r.method, r.path);
      let method = base;
      let k = 2;
      while (used.has(method)) {
        method = `${base}${k}`;
        k++;
      }
      used.add(method);
      text += methodText(r, method, i, reach !== undefined);
    }
    text += "}\n";
    const at = { start: call.start, end: call.end };
    let parsed = parse(text, this.c.ids);
    const made = parsed.shift();
    if (made === undefined || made.kind !== "class") return undefined;
    let members: ClassMember[] = [];
    for (const m of made.members)
      members.push(respanClassMember(cloneClassMember(m), at));
    let out: Stmt[] = [
      { ...made, name, members, start: at.start, end: at.end },
    ];
    let rewrites = new Rewrites();
    walk({ of: "stmts", node: out }, (n) => {
      if (n.of === "typeNode" && n.node.kind === "ref") {
        const t: Ref<TypeNode> = n.node;
        if (t.kind !== "ref") return;
        const placed = this.placeholder(t.name, routes);
        if (placed !== undefined) rewrites.replaceTypeNode(t, placed!);
        else if (t.name === "fsh_error")
          rewrites.replaceTypeNode(t, { ...t, name: this.error });
      } else if (n.of === "expr" && n.node.kind === "ident") {
        const e: Ref<Expr> = n.node;
        if (e.kind !== "ident") return;
        if (e.name === "fsh_error")
          rewrites.replace(e, { ...e, name: this.error });
        else if (e.name === "fsh_send")
          rewrites.replace(e, { ...e, name: "router client send" });
        else if (e.name === "fsh_segment")
          rewrites.replace(e, { ...e, name: "router client segment" });
        else if (e.name === "fsh_call")
          rewrites.replace(e, { ...e, name: "router service send" });
        else if (e.name === "fsh_service" && reach !== undefined)
          rewrites.replace(e, { ...e, name: reach.fn });
      }
    });
    rebuiltStmts(out, rewrites);
    let args: Expr[] = [];
    if (reach === undefined && call.kind === "call")
      args.push(cloneExpr(call.args[0]!));
    if (call.kind === "call")
      this.c.rewrites.replaceAt(call.id, {
        id: call.id,
        kind: "new",
        callee: {
          id: nextId(this.c.ids),
          kind: "ident",
          name,
          start: at.start,
          end: at.end,
        },
        typeArgs: [],
        args,
        start: at.start,
        end: at.end,
      });
    return out.shift()!;
  }

  // The type a placeholder in a client's class stands for, a copy of its own.
  placeholder(
    this: Mut<this>,
    name: string,
    routes: Ref<ClientRoute[]>,
  ): TypeNode | undefined {
    const body = name.startsWith("fsh_body");
    if (!body && !name.startsWith("fsh_answer")) return undefined;
    const i = parseInt(name.slice(body ? 8 : 10)) ?? 0;
    const r: Ref<ClientRoute> = routes[i as usize]!;
    if (body && r.body !== undefined)
      return renumberTypeNode(cloneTypeNode(r.body!), () => nextId(this.c.ids));
    if (!body && r.answer !== undefined)
      return renumberTypeNode(cloneTypeNode(r.answer!), () =>
        nextId(this.c.ids),
      );
    return undefined;
  }
}

// How many parameters come before the body's in the handlers of the router `init` makes: one for
// `new Router()`, two for a StateRouter, made as `new StateRouter(...)` or `new Router().state(...)`.
function routerMade(init: Ref<Expr>): usize | undefined {
  if (init.kind === "new" && init.callee.kind === "ident")
    return init.callee.name === "Router"
      ? 1
      : init.callee.name === "StateRouter"
        ? 2
        : undefined;
  if (
    init.kind === "call" &&
    init.callee.kind === "member" &&
    init.callee.name === "state" &&
    routerMade(init.callee.object) === 1
  )
    return 2;
  return undefined;
}

// The router named `name` declared last before `at`.
function declaredBefore(
  routers: Ref<Declared[]>,
  name: string,
  at: usize,
): Declared | undefined {
  let found: Declared | undefined = undefined;
  for (const r of routers)
    if (r.name === name && r.start < at) found = { ...r };
  return found;
}

// The routers `body` declares, as `new Router()` or a StateRouter.
function routersOf(body: Ref<Stmt[]>): Declared[] {
  let routers: Declared[] = [];
  for (const s of body) {
    if (s.kind !== "let") continue;
    for (const d of s.declarations) {
      if (d.target.kind !== "ident" || d.init === undefined) continue;
      const skip = routerMade(d.init!);
      if (skip !== undefined)
        routers.push({ name: d.target.name, start: s.start, skip });
    }
  }
  return routers;
}

// The service a top-level function's body makes, when it declares a router and ends returning it.
function serviceIn(body: Ref<Stmt[]>, written: string): Service | undefined {
  if (body.length === 0) return undefined;
  const last: Ref<Stmt> = body[body.length - 1]!;
  if (last.kind !== "return" || last.value === undefined) return undefined;
  const returned: Ref<Expr> = last.value!;
  if (returned.kind !== "ident") return undefined;
  const routers = routersOf(body);
  const router = declaredBefore(routers, returned.name, last.start);
  if (router === undefined) return undefined;
  return { router: router!, body: cloneStmts(body), end: last.start, written };
}

function copiedService(s: Ref<Service>): Service {
  return {
    router: { ...s.router },
    body: cloneStmts(s.body),
    end: s.end,
    written: s.written,
  };
}

// Each top-level function's name as its file declares it, by the name linking gave it.
export function writtenNames(
  program: Ref<Stmt[]>,
  files: Ref<SourceFile[]>,
  names: Ref<Map<usize, Map<string, string>> | undefined>,
): Map<string, string> {
  let out = new Map<string, string>();
  if (names === undefined) return out;
  for (const top of program) {
    const s: Ref<Stmt> = top.kind === "export" ? top.body : top;
    if (s.kind !== "function") continue;
    const at = writtenAt(files, s.start);
    const file = files.findLast((f) => at >= f.base);
    if (file === undefined) continue;
    const by = names.get(file.base);
    if (by === undefined) continue;
    const written = by.get(s.name);
    if (written !== undefined) out.set(s.name, written!);
  }
  return out;
}

// Each function body of the program, with the node it belongs to.
function eachBody(
  program: Ref<Stmt[]>,
  each: (n: Ref<AnyNode>, body: Ref<Stmt[]>) => void,
): void {
  walk({ of: "stmts", node: program }, (n) => {
    if (!bodyOwner(n)) return;
    if (
      n.of === "stmt" &&
      n.node.kind === "function" &&
      n.node.body !== undefined
    )
      each(n, n.node.body!);
    else if (n.of === "func" && n.node.body !== undefined)
      each(n, n.node.body!);
    else if (
      n.of === "expr" &&
      n.node.kind === "arrow" &&
      Array.isArray(n.node.body)
    )
      each(n, n.node.body);
    else if (n.of === "expr" && n.node.kind === "function")
      each(n, n.node.body);
    else if (
      n.of === "classMember" &&
      (n.node.kind === "method" ||
        n.node.kind === "constructor" ||
        n.node.kind === "get" ||
        n.node.kind === "set") &&
      n.node.body !== undefined
    )
      each(n, n.node.body!);
  });
}

const MAX_HELPER_DEPTH: usize = 16;
const MAX_LOOP_ITERS: usize = 256;

type ConstProp = { key: string; value: ConstVal };
type ConstVal =
  | { kind: "string"; value: string }
  | { kind: "int"; value: bigint }
  | { kind: "float"; value: f64 }
  | { kind: "bool"; value: boolean }
  | { kind: "array"; items: ConstVal[] }
  | { kind: "object"; props: ConstProp[] };

type Helper = { params: Param[]; body: Stmt[] };
type BranchChoice = { id: usize; arm: usize };

// A route a router's table holds: its method as written, in lower case and `all` for every method,
// its path's segments as std's Router splits them, the call adding it, whether its path or method
// isn't known until run time, and the conditional branch choices leading to it.
type Added = {
  method: string;
  segments: string[];
  call: Expr;
  unknown: boolean;
  branches: BranchChoice[];
};

type RouterInfo = {
  name: string;
  start: usize;
  skip: usize;
  mounted: boolean;
  owned: boolean;
  routes: Added[];
};

function cloneConstVal(v: Ref<ConstVal>): ConstVal {
  if (v.kind === "string") return { kind: "string", value: v.value };
  if (v.kind === "int") return { kind: "int", value: v.value };
  if (v.kind === "float") return { kind: "float", value: v.value };
  if (v.kind === "bool") return { kind: "bool", value: v.value };
  if (v.kind === "array")
    return { kind: "array", items: v.items.map((x) => cloneConstVal(x)) };
  let props: ConstProp[] = [];
  for (const p of v.props)
    props.push({ key: p.key, value: cloneConstVal(p.value) });
  return { kind: "object", props };
}

function cloneEnv(env: Ref<Map<string, ConstVal>>): Map<string, ConstVal> {
  let out = new Map<string, ConstVal>();
  for (const [k, v] of env) out.set(k, cloneConstVal(v));
  return out;
}

function cloneHelper(h: Ref<Helper>): Helper {
  return {
    params: h.params.map((p) => cloneParam(p)),
    body: cloneStmts(h.body),
  };
}

function cloneHelpers(helpers: Ref<Map<string, Helper>>): Map<string, Helper> {
  let out = new Map<string, Helper>();
  for (const [k, v] of helpers) out.set(k, cloneHelper(v));
  return out;
}

function cloneRouterMap(m: Ref<Map<string, usize>>): Map<string, usize> {
  let out = new Map<string, usize>();
  for (const [k, v] of m) out.set(k, v);
  return out;
}

function cloneBranches(bs: Ref<BranchChoice[]>): BranchChoice[] {
  return bs.map((b) => ({ id: b.id, arm: b.arm }));
}

function cloneAdded(a: Ref<Added>): Added {
  return {
    method: a.method,
    segments: a.segments.clone(),
    call: cloneExpr(a.call),
    unknown: a.unknown,
    branches: cloneBranches(a.branches),
  };
}

function branchesExclusive(
  a: Ref<BranchChoice[]>,
  b: Ref<BranchChoice[]>,
): boolean {
  for (const ca of a) {
    for (const cb of b) {
      if (ca.id === cb.id && ca.arm !== cb.arm) return true;
    }
  }
  return false;
}

function constToString(v: Ref<ConstVal>): string | undefined {
  if (v.kind === "string") return v.value;
  if (v.kind === "int") return v.value.toString();
  if (v.kind === "float") return `${v.value}`;
  if (v.kind === "bool") return v.value ? "true" : "false";
  return undefined;
}

function serializeConst(v: Ref<ConstVal>): string {
  if (v.kind === "string") return JSON.stringify(v.value);
  if (v.kind === "int") return `${v.value.toString()}n`;
  if (v.kind === "float") return `${v.value}`;
  if (v.kind === "bool") return v.value ? "true" : "false";
  if (v.kind === "array")
    return `[${v.items.map((x) => serializeConst(x)).join(",")}]`;
  return `{${v.props.map((p) => `${JSON.stringify(p.key)}:${serializeConst(p.value)}`).join(",")}}`;
}

function usesEnv(e: Ref<Expr>, env: Ref<Map<string, ConstVal>>): boolean {
  if (env.size === 0) return false;
  return someNode(
    { of: "expr", node: e },
    (n) => n.of === "expr" && n.node.kind === "ident" && env.has(n.node.name),
  );
}

function evalConst(
  e: Ref<Expr>,
  env: Ref<Map<string, ConstVal>>,
  constArrays: Ref<Map<string, ConstVal>>,
): ConstVal | undefined {
  if (e.kind === "string") return { kind: "string", value: e.value };
  if (e.kind === "int") return { kind: "int", value: e.value };
  if (e.kind === "float") return { kind: "float", value: e.value };
  if (e.kind === "bool") return { kind: "bool", value: e.value };
  if (e.kind === "ident") {
    const found = env.get(e.name);
    return found === undefined ? undefined : cloneConstVal(found!);
  }
  if (
    e.kind === "as" ||
    e.kind === "satisfies" ||
    e.kind === "nonNull" ||
    e.kind === "assertion"
  )
    return evalConst(e.expr, env, constArrays);
  if (e.kind === "template") {
    let out = e.quasis.length > 0 ? e.quasis[0]! : "";
    for (let i: usize = 0; i < e.exprs.length; i++) {
      const part = evalConst(e.exprs[i]!, env, constArrays);
      if (part === undefined) return undefined;
      const text = constToString(part!);
      if (text === undefined) return undefined;
      out += text! + (i + 1 < e.quasis.length ? e.quasis[i + 1]! : "");
    }
    return { kind: "string", value: out };
  }
  if (e.kind === "unary") {
    const v = evalConst(e.operand, env, constArrays);
    if (v === undefined) return undefined;
    if (e.op === "-" && v.kind === "int")
      return { kind: "int", value: -v.value };
    if (e.op === "-" && v.kind === "float")
      return { kind: "float", value: -v.value };
    if (e.op === "+" && (v.kind === "int" || v.kind === "float")) return v;
    if (e.op === "!" && v.kind === "bool")
      return { kind: "bool", value: !v.value };
    return undefined;
  }
  if (e.kind === "binary") {
    const l = evalConst(e.left, env, constArrays);
    const r = evalConst(e.right, env, constArrays);
    if (l === undefined || r === undefined) return undefined;
    if (e.op === "+") {
      if (l.kind === "string" || r.kind === "string") {
        const ls = constToString(l!);
        const rs = constToString(r!);
        if (ls === undefined || rs === undefined) return undefined;
        return { kind: "string", value: ls! + rs! };
      }
      if (l.kind === "int" && r.kind === "int")
        return { kind: "int", value: l.value + r.value };
      return undefined;
    }
    if (l.kind === "int" && r.kind === "int") {
      if (e.op === "-") return { kind: "int", value: l.value - r.value };
      if (e.op === "*") return { kind: "int", value: l.value * r.value };
      if (e.op === "<") return { kind: "bool", value: l.value < r.value };
      if (e.op === "<=") return { kind: "bool", value: l.value <= r.value };
      if (e.op === ">") return { kind: "bool", value: l.value > r.value };
      if (e.op === ">=") return { kind: "bool", value: l.value >= r.value };
      if (e.op === "===") return { kind: "bool", value: l.value === r.value };
      if (e.op === "!==") return { kind: "bool", value: l.value !== r.value };
    }
    if (l.kind === "string" && r.kind === "string") {
      if (e.op === "===") return { kind: "bool", value: l.value === r.value };
      if (e.op === "!==") return { kind: "bool", value: l.value !== r.value };
    }
    if (l.kind === "bool" && r.kind === "bool") {
      if (e.op === "&&") return { kind: "bool", value: l.value && r.value };
      if (e.op === "||") return { kind: "bool", value: l.value || r.value };
      if (e.op === "===") return { kind: "bool", value: l.value === r.value };
      if (e.op === "!==") return { kind: "bool", value: l.value !== r.value };
    }
    return undefined;
  }
  if (e.kind === "conditional") {
    const c = evalConst(e.cond, env, constArrays);
    if (c === undefined || c.kind !== "bool") return undefined;
    return evalConst(c.value ? e.then : e.else, env, constArrays);
  }
  if (e.kind === "array") {
    let items: ConstVal[] = [];
    for (const el of e.elements) {
      if (el === undefined) return undefined;
      const elem: Ref<Expr> = el!;
      if (elem.kind === "spread") {
        const inner = constArrayOf(elem.value, env, constArrays);
        if (inner === undefined || inner.kind !== "array") return undefined;
        for (const x of inner.items) items.push(cloneConstVal(x));
      } else {
        const v = evalConst(elem, env, constArrays);
        if (v === undefined) return undefined;
        items.push(v!);
      }
    }
    return { kind: "array", items };
  }
  if (e.kind === "object") {
    let props: ConstProp[] = [];
    for (const p of e.props) {
      if (p.kind === "property") {
        let key: string | undefined = undefined;
        if (typeof p.key === "string") key = p.key;
        else {
          const kv = evalConst(p.key, env, constArrays);
          if (kv !== undefined) key = constToString(kv!);
        }
        const v = evalConst(p.value, env, constArrays);
        if (key === undefined || v === undefined) return undefined;
        props.push({ key: key!, value: v! });
      } else if (p.kind === "shorthand") {
        const v = env.get(p.name);
        if (v === undefined) return undefined;
        props.push({ key: p.name, value: cloneConstVal(v!) });
      } else if (p.kind === "spread") {
        const v = evalConst(p.value, env, constArrays);
        if (v === undefined || v.kind !== "object") return undefined;
        for (const inner of v.props)
          props.push({ key: inner.key, value: cloneConstVal(inner.value) });
      } else {
        return undefined;
      }
    }
    return { kind: "object", props };
  }
  if (e.kind === "member") {
    const obj = evalConst(e.object, env, constArrays);
    if (obj === undefined) {
      if (e.object.kind === "ident" && e.name === "length") {
        const arr = constArrays.get(e.object.name);
        if (arr !== undefined && arr.kind === "array")
          return { kind: "int", value: BigInt(arr.items.length) };
      }
      return undefined;
    }
    if (obj.kind === "object") {
      let found: ConstVal | undefined = undefined;
      for (const p of obj.props)
        if (p.key === e.name) found = cloneConstVal(p.value);
      return found;
    }
    if (obj.kind === "array" && e.name === "length")
      return { kind: "int", value: BigInt(obj.items.length) };
    if (obj.kind === "string" && e.name === "length")
      return { kind: "int", value: BigInt(obj.value.length) };
    return undefined;
  }
  if (e.kind === "index") {
    const obj =
      constArrayOf(e.object, env, constArrays) ??
      evalConst(e.object, env, constArrays);
    const idx = evalConst(e.index, env, constArrays);
    if (obj === undefined || idx === undefined) return undefined;
    if (obj.kind === "array" && idx.kind === "int") {
      if (idx.value < 0n || idx.value >= BigInt(obj.items.length))
        return undefined;
      const n = (parseInt(idx.value.toString()) ?? 0) as usize;
      return cloneConstVal(obj.items[n]!);
    }
    if (obj.kind === "object" && idx.kind === "string") {
      let found: ConstVal | undefined = undefined;
      for (const p of obj.props)
        if (p.key === idx.value) found = cloneConstVal(p.value);
      return found;
    }
    return undefined;
  }
  return undefined;
}

function constArrayOf(
  e: Ref<Expr>,
  env: Ref<Map<string, ConstVal>>,
  constArrays: Ref<Map<string, ConstVal>>,
): ConstVal | undefined {
  const direct = evalConst(e, env, constArrays);
  if (direct !== undefined && direct.kind === "array") return direct;
  if (e.kind === "ident") {
    const found = constArrays.get(e.name);
    if (found !== undefined && found.kind === "array")
      return cloneConstVal(found!);
  }
  if (
    e.kind === "as" ||
    e.kind === "satisfies" ||
    e.kind === "nonNull" ||
    e.kind === "assertion"
  )
    return constArrayOf(e.expr, env, constArrays);
  return undefined;
}

function evalString(
  e: Ref<Expr>,
  env: Ref<Map<string, ConstVal>>,
  constArrays: Ref<Map<string, ConstVal>>,
): string | undefined {
  const v = evalConst(e, env, constArrays);
  if (v === undefined || v.kind !== "string") return undefined;
  return v.value;
}

function bindPattern(
  pat: Ref<Pattern>,
  val: Ref<ConstVal>,
  env: Mut<Map<string, ConstVal>>,
): void {
  if (pat.kind === "ident") {
    env.set(pat.name, cloneConstVal(val));
    return;
  }
  if (pat.kind === "object" && val.kind === "object") {
    for (const p of pat.props) {
      if (typeof p.key !== "string") continue;
      let found: ConstVal | undefined = undefined;
      for (const vp of val.props)
        if (vp.key === p.key) found = cloneConstVal(vp.value);
      if (found !== undefined) bindPattern(p.value, found!, env);
    }
    return;
  }
  if (pat.kind === "array" && val.kind === "array") {
    for (let i: usize = 0; i < pat.elements.length; i++) {
      if (pat.elements[i] !== undefined && i < val.items.length)
        bindPattern(pat.elements[i]!, val.items[i]!, env);
    }
  }
}

function unbindPattern(
  pat: Ref<Pattern>,
  env: Mut<Map<string, ConstVal>>,
): void {
  if (pat.kind === "ident") {
    env.delete(pat.name);
    return;
  }
  if (pat.kind === "object") {
    for (const p of pat.props) unbindPattern(p.value, env);
    return;
  }
  if (pat.kind === "array") {
    for (const el of pat.elements)
      if (el !== undefined) unbindPattern(el!, env);
  }
}

function bindForOfLeft(
  left: Ref<Stmt | Pattern>,
  val: Ref<ConstVal>,
  env: Mut<Map<string, ConstVal>>,
): void {
  if (left.kind === "let") {
    if (left.declarations.length > 0)
      bindPattern(left.declarations[0]!.target, val, env);
    return;
  }
  if (left.kind === "ident" || left.kind === "object" || left.kind === "array")
    bindPattern(left, val, env);
}

function unbindForOfLeft(
  left: Ref<Stmt | Pattern>,
  env: Mut<Map<string, ConstVal>>,
): void {
  if (left.kind === "let") {
    if (left.declarations.length > 0)
      unbindPattern(left.declarations[0]!.target, env);
    return;
  }
  if (left.kind === "ident" || left.kind === "object" || left.kind === "array")
    unbindPattern(left, env);
}

function helperFromInit(init: Ref<Expr>): Helper | undefined {
  if (init.kind === "arrow" && init.typeParams.length === 0) {
    const body: Stmt[] = Array.isArray(init.body)
      ? cloneStmts(init.body)
      : [
          {
            id: init.body.id,
            start: init.body.start,
            end: init.body.end,
            kind: "expr",
            expr: cloneExpr(init.body),
          },
        ];
    return { params: init.params.map((p) => cloneParam(p)), body };
  }
  if (init.kind === "function" && init.typeParams.length === 0)
    return {
      params: init.params.map((p) => cloneParam(p)),
      body: cloneStmts(init.body),
    };
  return undefined;
}

function collectProgramDecls(program: Ref<Stmt[]>): {
  helpers: Map<string, Helper>;
  arrays: Map<string, ConstVal>;
} {
  let helpers = new Map<string, Helper>();
  let arrays = new Map<string, ConstVal>();
  const empty = new Map<string, ConstVal>();
  for (const top of program) {
    const s: Ref<Stmt> = top.kind === "export" ? top.body : top;
    if (
      s.kind === "function" &&
      s.body !== undefined &&
      s.typeParams.length === 0
    ) {
      helpers.set(s.name, {
        params: s.params.map((p) => cloneParam(p)),
        body: cloneStmts(s.body!),
      });
    } else if (s.kind === "let") {
      for (const d of s.declarations) {
        if (d.target.kind !== "ident" || d.init === undefined) continue;
        const h = helperFromInit(d.init!);
        if (h !== undefined) {
          helpers.set(d.target.name, h!);
          continue;
        }
        if (s.keyword === "const") {
          const v = evalConst(d.init!, empty, arrays);
          if (v !== undefined && v.kind === "array")
            arrays.set(d.target.name, v!);
        }
      }
    }
  }
  return { helpers, arrays };
}

function segmentsOf(path: string): string[] {
  return (path.startsWith("/") ? path : `/${path}`).split("/");
}

class RouteWalker {
  helpers: Map<string, Helper>;
  topArrays: Map<string, ConstVal>;
  routerProducers: Set<string>;
  routers: RouterInfo[] = [];
  nextBranchId: usize = 1;
  activeCalls = new Set<string>();

  constructor(helpers: Map<string, Helper>, topArrays: Map<string, ConstVal>) {
    const producers = computeRouterProducers(helpers);
    this.helpers = helpers;
    this.topArrays = topArrays;
    this.routerProducers = producers;
  }

  run(this: Mut<this>, body: Ref<Stmt[]>, stopAt: usize | undefined): void {
    this.routers = [];
    this.nextBranchId = 1;
    this.activeCalls.clear();
    let localRouters = new Map<string, usize>();
    let env = new Map<string, ConstVal>();
    let constArrays = cloneEnv(this.topArrays);
    let localHelpers = new Map<string, Helper>();
    this.walkBody(
      body,
      stopAt,
      localRouters,
      env,
      constArrays,
      localHelpers,
      [],
      0,
    );
  }

  walkBody(
    this: Mut<this>,
    body: Ref<Stmt[]>,
    stopAt: usize | undefined,
    localRouters: Mut<Map<string, usize>>,
    env: Mut<Map<string, ConstVal>>,
    constArrays: Mut<Map<string, ConstVal>>,
    localHelpers: Mut<Map<string, Helper>>,
    branches: Ref<BranchChoice[]>,
    depth: usize,
  ): { returnedRouter: usize | undefined; exited: boolean } {
    for (const s of body) {
      if (depth === 0 && stopAt !== undefined && s.start >= stopAt!) break;
      if (
        s.kind === "function" &&
        s.body !== undefined &&
        s.typeParams.length === 0
      ) {
        localHelpers.set(s.name, {
          params: s.params.map((p) => cloneParam(p)),
          body: cloneStmts(s.body!),
        });
        continue;
      }
      if (s.kind === "let") {
        for (const d of s.declarations) {
          if (d.target.kind === "ident" && d.init !== undefined) {
            const skip = routerMade(d.init!);
            if (skip !== undefined) {
              const id = this.routers.length;
              this.routers.push({
                name: d.target.name,
                start: s.start,
                skip: skip!,
                mounted: false,
                owned: depth === 0,
                routes: [],
              });
              localRouters.set(d.target.name, id);
              continue;
            }
            const h = helperFromInit(d.init!);
            if (h !== undefined) {
              localHelpers.set(d.target.name, h!);
              continue;
            }
            if (d.init!.kind === "call") {
              const rid = this.callHelper(
                d.init!,
                true,
                localRouters,
                env,
                constArrays,
                localHelpers,
                branches,
                depth,
              );
              if (rid !== undefined) {
                localRouters.set(d.target.name, rid!);
                if (depth === 0) {
                  this.routers[rid!]!.owned = true;
                  this.routers[rid!]!.name = d.target.name;
                  this.routers[rid!]!.start = s.start;
                }
                continue;
              }
            }
            if (s.keyword === "const") {
              const arrVal = evalConst(d.init!, env, constArrays);
              if (arrVal !== undefined && arrVal.kind === "array")
                constArrays.set(d.target.name, arrVal!);
              else constArrays.delete(d.target.name);
            } else {
              constArrays.delete(d.target.name);
            }
            if (usesEnv(d.init!, env)) {
              const v = evalConst(d.init!, env, constArrays);
              if (v !== undefined) env.set(d.target.name, v!);
              else env.delete(d.target.name);
            } else {
              env.delete(d.target.name);
            }
          } else if (d.init !== undefined) {
            if (usesEnv(d.init!, env)) {
              const v = evalConst(d.init!, env, constArrays);
              if (v !== undefined) bindPattern(d.target, v!, env);
              else unbindPattern(d.target, env);
            } else {
              unbindPattern(d.target, env);
            }
          }
        }
        continue;
      }
      if (s.kind === "return") {
        if (s.value !== undefined) {
          const val: Ref<Expr> = s.value!;
          if (val.kind === "ident") {
            const rid = localRouters.get(val.name);
            return { returnedRouter: rid, exited: true };
          }
          this.walkExpr(
            val,
            localRouters,
            env,
            constArrays,
            localHelpers,
            branches,
            depth,
          );
        }
        return { returnedRouter: undefined, exited: true };
      }
      if (s.kind === "expr") {
        this.walkExpr(
          s.expr,
          localRouters,
          env,
          constArrays,
          localHelpers,
          branches,
          depth,
        );
        continue;
      }
      if (s.kind === "block" || s.kind === "unsafe" || s.kind === "comptime") {
        let subRouters = cloneRouterMap(localRouters);
        let subEnv = cloneEnv(env);
        let subArrays = cloneEnv(constArrays);
        let subHelpers = cloneHelpers(localHelpers);
        const res = this.walkBody(
          s.body,
          stopAt,
          subRouters,
          subEnv,
          subArrays,
          subHelpers,
          branches,
          depth,
        );
        if (res.exited) return res;
        continue;
      }
      if (s.kind === "labeled") {
        const res = this.walkBody(
          [cloneStmt(s.body)],
          stopAt,
          localRouters,
          env,
          constArrays,
          localHelpers,
          branches,
          depth,
        );
        if (res.exited) return res;
        continue;
      }
      if (s.kind === "if") {
        const condVal = evalConst(s.cond, env, constArrays);
        if (condVal !== undefined && condVal.kind === "bool") {
          let subRouters = cloneRouterMap(localRouters);
          let subEnv = cloneEnv(env);
          let subArrays = cloneEnv(constArrays);
          let subHelpers = cloneHelpers(localHelpers);
          if (condVal.value) {
            const res = this.walkBody(
              s.then,
              stopAt,
              subRouters,
              subEnv,
              subArrays,
              subHelpers,
              branches,
              depth,
            );
            if (res.exited) return res;
          } else if (s.else !== undefined) {
            const res = this.walkBody(
              s.else!,
              stopAt,
              subRouters,
              subEnv,
              subArrays,
              subHelpers,
              branches,
              depth,
            );
            if (res.exited) return res;
          }
          continue;
        }
        const bid = this.nextBranchId++;
        let thenBranches = cloneBranches(branches);
        thenBranches.push({ id: bid, arm: 0 });
        let thenRouters = cloneRouterMap(localRouters);
        let thenEnv = cloneEnv(env);
        let thenArrays = cloneEnv(constArrays);
        let thenHelpers = cloneHelpers(localHelpers);
        this.walkBody(
          s.then,
          stopAt,
          thenRouters,
          thenEnv,
          thenArrays,
          thenHelpers,
          thenBranches,
          depth,
        );
        if (s.else !== undefined) {
          let elseBranches = cloneBranches(branches);
          elseBranches.push({ id: bid, arm: 1 });
          let elseRouters = cloneRouterMap(localRouters);
          let elseEnv = cloneEnv(env);
          let elseArrays = cloneEnv(constArrays);
          let elseHelpers = cloneHelpers(localHelpers);
          this.walkBody(
            s.else!,
            stopAt,
            elseRouters,
            elseEnv,
            elseArrays,
            elseHelpers,
            elseBranches,
            depth,
          );
        }
        continue;
      }
      if (s.kind === "switch") {
        const bid = this.nextBranchId++;
        for (let arm: usize = 0; arm < s.cases.length; arm++) {
          let armBranches = cloneBranches(branches);
          armBranches.push({ id: bid, arm });
          let subRouters = cloneRouterMap(localRouters);
          let subEnv = cloneEnv(env);
          let subArrays = cloneEnv(constArrays);
          let subHelpers = cloneHelpers(localHelpers);
          this.walkBody(
            s.cases[arm]!.body,
            stopAt,
            subRouters,
            subEnv,
            subArrays,
            subHelpers,
            armBranches,
            depth,
          );
        }
        continue;
      }
      if (s.kind === "try") {
        let bRouters = cloneRouterMap(localRouters);
        let bEnv = cloneEnv(env);
        let bArrays = cloneEnv(constArrays);
        let bHelpers = cloneHelpers(localHelpers);
        this.walkBody(
          s.block,
          stopAt,
          bRouters,
          bEnv,
          bArrays,
          bHelpers,
          branches,
          depth,
        );
        if (s.handler !== undefined) {
          let hRouters = cloneRouterMap(localRouters);
          let hEnv = cloneEnv(env);
          let hArrays = cloneEnv(constArrays);
          let hHelpers = cloneHelpers(localHelpers);
          this.walkBody(
            s.handler!,
            stopAt,
            hRouters,
            hEnv,
            hArrays,
            hHelpers,
            branches,
            depth,
          );
        }
        if (s.finalizer !== undefined) {
          let fRouters = cloneRouterMap(localRouters);
          let fEnv = cloneEnv(env);
          let fArrays = cloneEnv(constArrays);
          let fHelpers = cloneHelpers(localHelpers);
          this.walkBody(
            s.finalizer!,
            stopAt,
            fRouters,
            fEnv,
            fArrays,
            fHelpers,
            branches,
            depth,
          );
        }
        continue;
      }
      if (s.kind === "forOf") {
        const arr = constArrayOf(s.right, env, constArrays);
        if (arr !== undefined && arr.kind === "array") {
          const limit =
            arr.items.length < MAX_LOOP_ITERS
              ? arr.items.length
              : MAX_LOOP_ITERS;
          for (let i: usize = 0; i < limit; i++) {
            let iterRouters = cloneRouterMap(localRouters);
            let iterEnv = cloneEnv(env);
            let iterArrays = cloneEnv(constArrays);
            let iterHelpers = cloneHelpers(localHelpers);
            bindForOfLeft(s.left, arr.items[i]!, iterEnv);
            this.walkBody(
              s.body,
              stopAt,
              iterRouters,
              iterEnv,
              iterArrays,
              iterHelpers,
              branches,
              depth,
            );
          }
          continue;
        }
        if (s.right.kind === "array") {
          const limit =
            s.right.elements.length < MAX_LOOP_ITERS
              ? s.right.elements.length
              : MAX_LOOP_ITERS;
          for (let i: usize = 0; i < limit; i++) {
            let iterRouters = cloneRouterMap(localRouters);
            let iterEnv = cloneEnv(env);
            let iterArrays = cloneEnv(constArrays);
            let iterHelpers = cloneHelpers(localHelpers);
            let val: ConstVal | undefined = undefined;
            if (s.right.elements[i] !== undefined) {
              const elem: Ref<Expr> = s.right.elements[i]!;
              if (elem.kind !== "spread")
                val = evalConst(elem, env, constArrays);
            }
            if (val !== undefined) bindForOfLeft(s.left, val!, iterEnv);
            else unbindForOfLeft(s.left, iterEnv);
            this.walkBody(
              s.body,
              stopAt,
              iterRouters,
              iterEnv,
              iterArrays,
              iterHelpers,
              branches,
              depth,
            );
          }
          continue;
        }
        let iterRouters = cloneRouterMap(localRouters);
        let iterEnv = cloneEnv(env);
        let iterArrays = cloneEnv(constArrays);
        let iterHelpers = cloneHelpers(localHelpers);
        unbindForOfLeft(s.left, iterEnv);
        this.walkBody(
          s.body,
          stopAt,
          iterRouters,
          iterEnv,
          iterArrays,
          iterHelpers,
          branches,
          depth,
        );
        continue;
      }
      if (s.kind === "for") {
        if (
          this.unrollFor(
            s.init,
            s.test,
            s.update,
            s.body,
            stopAt,
            localRouters,
            env,
            constArrays,
            localHelpers,
            branches,
            depth,
          )
        )
          continue;
        let iterRouters = cloneRouterMap(localRouters);
        let iterEnv = cloneEnv(env);
        let iterArrays = cloneEnv(constArrays);
        let iterHelpers = cloneHelpers(localHelpers);
        if (s.init !== undefined) {
          const initStmt: Ref<Stmt> = s.init!;
          if (initStmt.kind === "let") {
            for (const d of initStmt.declarations)
              unbindPattern(d.target, iterEnv);
          }
        }
        this.walkBody(
          s.body,
          stopAt,
          iterRouters,
          iterEnv,
          iterArrays,
          iterHelpers,
          branches,
          depth,
        );
        continue;
      }
      if (s.kind === "while" || s.kind === "doWhile") {
        let iterRouters = cloneRouterMap(localRouters);
        let iterEnv = cloneEnv(env);
        let iterArrays = cloneEnv(constArrays);
        let iterHelpers = cloneHelpers(localHelpers);
        this.walkBody(
          s.body,
          stopAt,
          iterRouters,
          iterEnv,
          iterArrays,
          iterHelpers,
          branches,
          depth,
        );
        continue;
      }
    }
    return { returnedRouter: undefined, exited: false };
  }

  unrollFor(
    this: Mut<this>,
    init: Ref<Stmt | undefined>,
    test: Ref<Expr | undefined>,
    update: Ref<Expr | undefined>,
    body: Ref<Stmt[]>,
    stopAt: usize | undefined,
    localRouters: Ref<Map<string, usize>>,
    env: Ref<Map<string, ConstVal>>,
    constArrays: Ref<Map<string, ConstVal>>,
    localHelpers: Ref<Map<string, Helper>>,
    branches: Ref<BranchChoice[]>,
    depth: usize,
  ): boolean {
    if (init === undefined || test === undefined || update === undefined)
      return false;
    const initStmt: Ref<Stmt> = init!;
    if (initStmt.kind !== "let" || initStmt.declarations.length !== 1)
      return false;
    const d: Ref<Declarator> = initStmt.declarations[0]!;
    if (d.target.kind !== "ident" || d.init === undefined) return false;
    const startVal = evalConst(d.init!, env, constArrays);
    if (startVal === undefined || startVal.kind !== "int") return false;
    const varName = d.target.name;
    let cur = startVal.value;
    let ran = false;
    for (let iter: usize = 0; iter < MAX_LOOP_ITERS; iter++) {
      let iterEnv = cloneEnv(env);
      iterEnv.set(varName, { kind: "int", value: cur });
      const condVal = evalConst(test!, iterEnv, constArrays);
      if (condVal === undefined || condVal.kind !== "bool") return ran;
      if (!condVal.value) return true;
      ran = true;
      let iterRouters = cloneRouterMap(localRouters);
      let iterArrays = cloneEnv(constArrays);
      let iterHelpers = cloneHelpers(localHelpers);
      this.walkBody(
        body,
        stopAt,
        iterRouters,
        iterEnv,
        iterArrays,
        iterHelpers,
        branches,
        depth,
      );
      const next = stepCounter(update!, varName, cur, iterEnv, constArrays);
      if (next === undefined) return true;
      cur = next!;
    }
    return true;
  }

  walkExpr(
    this: Mut<this>,
    e: Ref<Expr>,
    localRouters: Mut<Map<string, usize>>,
    env: Mut<Map<string, ConstVal>>,
    constArrays: Mut<Map<string, ConstVal>>,
    localHelpers: Mut<Map<string, Helper>>,
    branches: Ref<BranchChoice[]>,
    depth: usize,
  ): usize | undefined {
    if (e.kind === "unary" && e.op === "await")
      return this.walkExpr(
        e.operand,
        localRouters,
        env,
        constArrays,
        localHelpers,
        branches,
        depth,
      );
    if (
      e.kind === "as" ||
      e.kind === "satisfies" ||
      e.kind === "nonNull" ||
      e.kind === "assertion"
    )
      return this.walkExpr(
        e.expr,
        localRouters,
        env,
        constArrays,
        localHelpers,
        branches,
        depth,
      );
    if (e.kind === "sequence") {
      let last: usize | undefined = undefined;
      for (const item of e.exprs)
        last = this.walkExpr(
          item,
          localRouters,
          env,
          constArrays,
          localHelpers,
          branches,
          depth,
        );
      return last;
    }
    if (e.kind === "conditional") {
      const c = evalConst(e.cond, env, constArrays);
      if (c !== undefined && c.kind === "bool")
        return this.walkExpr(
          c.value ? e.then : e.else,
          localRouters,
          env,
          constArrays,
          localHelpers,
          branches,
          depth,
        );
      const bid = this.nextBranchId++;
      let b0 = cloneBranches(branches);
      b0.push({ id: bid, arm: 0 });
      this.walkExpr(
        e.then,
        localRouters,
        env,
        constArrays,
        localHelpers,
        b0,
        depth,
      );
      let b1 = cloneBranches(branches);
      b1.push({ id: bid, arm: 1 });
      this.walkExpr(
        e.else,
        localRouters,
        env,
        constArrays,
        localHelpers,
        b1,
        depth,
      );
      return undefined;
    }
    if (e.kind === "match") {
      const bid = this.nextBranchId++;
      for (let arm: usize = 0; arm < e.arms.length; arm++) {
        let armBranches = cloneBranches(branches);
        armBranches.push({ id: bid, arm });
        const body: Ref<Expr | Extract<Stmt, { kind: "block" }>> =
          e.arms[arm]!.body;
        if (body.kind === "block") {
          let subRouters = cloneRouterMap(localRouters);
          let subEnv = cloneEnv(env);
          let subArrays = cloneEnv(constArrays);
          let subHelpers = cloneHelpers(localHelpers);
          this.walkBody(
            body.body,
            undefined,
            subRouters,
            subEnv,
            subArrays,
            subHelpers,
            armBranches,
            depth,
          );
        } else {
          this.walkExpr(
            body,
            localRouters,
            env,
            constArrays,
            localHelpers,
            armBranches,
            depth,
          );
        }
      }
      return undefined;
    }
    if (e.kind !== "call") return undefined;
    if (e.callee.kind === "member") {
      let rid: usize | undefined = undefined;
      if (e.callee.object.kind === "ident") {
        rid = localRouters.get(e.callee.object.name);
      } else if (e.callee.object.kind === "call") {
        rid = this.walkExpr(
          e.callee.object,
          localRouters,
          env,
          constArrays,
          localHelpers,
          branches,
          depth,
        );
      }
      if (rid !== undefined) {
        this.recordRouterCall(
          rid!,
          e,
          localRouters,
          env,
          constArrays,
          branches,
        );
        return rid;
      }
      if (e.callee.name === "route" && e.args.length === 2) {
        const childArg: Ref<Expr> = e.args[1]!;
        if (childArg.kind === "ident") {
          const childId = localRouters.get(childArg.name);
          if (childId !== undefined) this.routers[childId!]!.mounted = true;
        }
      }
      return undefined;
    }
    if (e.callee.kind === "ident") {
      return this.callHelper(
        e,
        false,
        localRouters,
        env,
        constArrays,
        localHelpers,
        branches,
        depth,
      );
    }
    return undefined;
  }

  recordRouterCall(
    this: Mut<this>,
    rid: usize,
    call: Ref<Expr>,
    localRouters: Ref<Map<string, usize>>,
    env: Ref<Map<string, ConstVal>>,
    constArrays: Ref<Map<string, ConstVal>>,
    branches: Ref<BranchChoice[]>,
  ): void {
    if (call.kind !== "call" || call.callee.kind !== "member") return;
    const verb = call.callee.name;
    const n = call.args.length;
    if (verb === "route" && n === 2) {
      const child: Ref<Expr> = call.args[1]!;
      if (child.kind !== "ident") return;
      const childId = localRouters.get(child.name);
      if (childId === undefined) return;
      this.routers[childId!]!.mounted = true;
      const at = evalString(call.args[0]!, env, constArrays);
      let inner: Added[] = [];
      for (const r of this.routers[childId!]!.routes) inner.push(cloneAdded(r));
      if (at === undefined) {
        for (const r of inner) {
          let merged = cloneBranches(branches);
          for (const b of r.branches) merged.push({ id: b.id, arm: b.arm });
          this.routers[rid]!.routes.push({
            method: r.method,
            segments: [],
            call: cloneExpr(r.call),
            unknown: true,
            branches: merged,
          });
        }
        return;
      }
      let base = segmentsOf(at!);
      if (base.length > 1 && base[base.length - 1]! === "") base.pop();
      for (const r of inner) {
        let merged = cloneBranches(branches);
        for (const b of r.branches) merged.push({ id: b.id, arm: b.arm });
        if (r.unknown) {
          this.routers[rid]!.routes.push({
            method: r.method,
            segments: [],
            call: cloneExpr(r.call),
            unknown: true,
            branches: merged,
          });
        } else {
          this.routers[rid]!.routes.push({
            method: r.method,
            segments:
              r.segments.length === 2 &&
              r.segments[1]! === "" &&
              base.length > 1
                ? base.clone()
                : base.concat(r.segments.slice(1)),
            call: cloneExpr(r.call),
            unknown: false,
            branches: merged,
          });
        }
      }
      return;
    }
    const added = (VERBS.includes(verb) || verb === "all") && n === 2;
    if (!added && !(verb === "route" && n === 3)) return;
    const method = added
      ? verb
      : evalString(call.args[0]!, env, constArrays)?.toLowerCase();
    const path = evalString(call.args[n - 2]!, env, constArrays);
    if (method !== undefined && path !== undefined) {
      this.routers[rid]!.routes.push({
        method: method!,
        segments: segmentsOf(path!),
        call: cloneExpr(call),
        unknown: false,
        branches: cloneBranches(branches),
      });
    } else {
      const segs: string[] = path !== undefined ? segmentsOf(path!) : [];
      this.routers[rid]!.routes.push({
        method: method ?? "?",
        segments: segs,
        call: cloneExpr(call),
        unknown: true,
        branches: cloneBranches(branches),
      });
    }
  }

  callHelper(
    this: Mut<this>,
    e: Ref<Expr>,
    wantReturn: boolean,
    localRouters: Ref<Map<string, usize>>,
    env: Ref<Map<string, ConstVal>>,
    constArrays: Ref<Map<string, ConstVal>>,
    localHelpers: Ref<Map<string, Helper>>,
    branches: Ref<BranchChoice[]>,
    depth: usize,
  ): usize | undefined {
    if (
      e.kind !== "call" ||
      e.callee.kind !== "ident" ||
      depth >= MAX_HELPER_DEPTH
    )
      return undefined;
    const name = e.callee.name;
    const found = localHelpers.get(name) ?? this.helpers.get(name);
    if (found === undefined) return undefined;
    let takesRouter = false;
    for (const arg of e.args) {
      if (arg.kind === "ident" && localRouters.has(arg.name)) {
        takesRouter = true;
        break;
      }
    }
    if (
      !takesRouter &&
      (!wantReturn ||
        (!localHelpers.has(name) && !this.routerProducers.has(name)))
    )
      return undefined;
    const helper = cloneHelper(found!);
    let calleeRouters = new Map<string, usize>();
    let calleeEnv = new Map<string, ConstVal>();
    let argKeys: string[] = [];
    for (let i: usize = 0; i < helper.params.length; i++) {
      const p: Ref<Param> = helper.params[i]!;
      if (i < e.args.length) {
        const arg: Ref<Expr> = e.args[i]!;
        if (
          p.pattern.kind === "ident" &&
          arg.kind === "ident" &&
          localRouters.has(arg.name)
        ) {
          const rid = localRouters.get(arg.name)!;
          calleeRouters.set(p.pattern.name, rid);
          argKeys.push(`R${rid}`);
        } else {
          const val = evalConst(arg, env, constArrays);
          if (val !== undefined) {
            bindPattern(p.pattern, val!, calleeEnv);
            argKeys.push(serializeConst(val!));
          } else {
            argKeys.push("?");
          }
        }
      } else if (p.default !== undefined) {
        const val = evalConst(p.default!, calleeEnv, this.topArrays);
        if (val !== undefined) {
          bindPattern(p.pattern, val!, calleeEnv);
          argKeys.push(serializeConst(val!));
        } else {
          argKeys.push("?");
        }
      }
    }
    const callKey = `${name}(${argKeys.join(",")})`;
    if (this.activeCalls.has(callKey)) return undefined;
    this.activeCalls.add(callKey);
    let calleeArrays = cloneEnv(this.topArrays);
    let calleeHelpers = new Map<string, Helper>();
    const res = this.walkBody(
      helper.body,
      undefined,
      calleeRouters,
      calleeEnv,
      calleeArrays,
      calleeHelpers,
      branches,
      depth + 1,
    );
    this.activeCalls.delete(callKey);
    return res.returnedRouter;
  }
}

function stepCounter(
  update: Ref<Expr>,
  varName: string,
  cur: bigint,
  env: Ref<Map<string, ConstVal>>,
  constArrays: Ref<Map<string, ConstVal>>,
): bigint | undefined {
  if (
    update.kind === "update" &&
    update.operand.kind === "ident" &&
    update.operand.name === varName
  )
    return update.op === "++" ? cur + 1n : cur - 1n;
  if (
    update.kind === "assign" &&
    update.target.kind === "ident" &&
    update.target.name === varName
  ) {
    const rhs = evalConst(update.value, env, constArrays);
    if (rhs === undefined || rhs.kind !== "int") return undefined;
    if (update.op === "+=") return cur + rhs.value;
    if (update.op === "-=") return cur - rhs.value;
    if (update.op === "=") return rhs.value;
  }
  return undefined;
}

// Whether every request a route for method `b` takes, one for `a` takes: GET's take HEAD's too.
function methodCovers(a: string, b: string): boolean {
  return a === "all" || a === b || (a === "get" && b === "head");
}

// Whether a path's last segment is a '*' taking the rest of the path.
function restOf(s: Ref<string[]>): boolean {
  return s.length > 1 && s[s.length - 1]! === "*";
}

// Whether a segment is a ':name{pattern}', which matches only what its pattern does.
function patterned(s: string): boolean {
  return s.startsWith(":") && s.includes("{");
}

// Whether every segment `b` matches, `a` matches: a ':param' matches any segment but an empty one,
// and a ':param{pattern}' those of the same pattern.
function segmentCovers(a: string, b: string): boolean {
  if (patterned(a))
    return patterned(b) && a.slice(a.indexOf("{")) === b.slice(b.indexOf("{"));
  if (a.startsWith(":")) return b.startsWith(":") || b !== "";
  return !b.startsWith(":") && a === b;
}

// ponytail: a pattern is taken to meet no literal segment and no other pattern, since telling
// would mean running the regex here; a route it does meet is then decided by order, as in Hono.
function segmentsMeet(a: string, b: string): boolean {
  if (patterned(a) || patterned(b))
    return (
      a.startsWith(":") &&
      b.startsWith(":") &&
      (!patterned(a) ||
        !patterned(b) ||
        a.slice(a.indexOf("{")) === b.slice(b.indexOf("{")))
    );
  if (a.startsWith(":")) return b.startsWith(":") || b !== "";
  if (b.startsWith(":")) return a !== "";
  return a === b;
}

// Whether every path `b` matches, `a` matches.
function pathCovers(a: Ref<string[]>, b: Ref<string[]>): boolean {
  const ar = restOf(a);
  const fa = ar ? a.length - 1 : a.length;
  const fb = restOf(b) ? b.length - 1 : b.length;
  if (ar ? fb < fa : restOf(b) || fa !== fb) return false;
  for (let i: usize = 0; i < fa; i++)
    if (!segmentCovers(a[i]!, b[i]!)) return false;
  return true;
}

// Whether some path matches both `a` and `b`.
function pathsMeet(a: Ref<string[]>, b: Ref<string[]>): boolean {
  const ar = restOf(a);
  const br = restOf(b);
  const fa = ar ? a.length - 1 : a.length;
  const fb = br ? b.length - 1 : b.length;
  if (ar ? !br && fb < fa : br ? fa < fb : fa !== fb) return false;
  const n = fa < fb ? fa : fb;
  for (let i: usize = 0; i < n; i++)
    if (!segmentsMeet(a[i]!, b[i]!)) return false;
  return true;
}

function routeText(a: Ref<Added>): string {
  const path = a.segments.join("/");
  return `${a.method === "all" ? "ALL" : a.method.toUpperCase()} ${path === "" ? "/" : path}`;
}

// The first route of `table` meeting one tried before it where only order decides which runs: one
// whose every request the earlier takes, so it never runs, or one where neither takes every
// request of the other. An earlier route taking only some of a later's requests is how a
// specific route comes before a general one.
function conflictIn(table: Ref<Added[]>): CompileError | undefined {
  for (let j: usize = 1; j < table.length; j++) {
    const b: Ref<Added> = table[j]!;
    if (b.unknown) continue;
    for (let i: usize = 0; i < j; i++) {
      const a: Ref<Added> = table[i]!;
      if (a.unknown) continue;
      if (branchesExclusive(a.branches, b.branches)) continue;
      if (
        !methodCovers(a.method, b.method) &&
        !methodCovers(b.method, a.method)
      )
        continue;
      if (!pathsMeet(a.segments, b.segments)) continue;
      const earlier: Ref<Expr> = a.call;
      const later: Ref<Expr> = b.call;
      if (
        methodCovers(a.method, b.method) &&
        pathCovers(a.segments, b.segments)
      ) {
        let never = catalogued(
          "E0513",
          "routeclient.neverRuns",
          [routeText(a)],
          later.start,
          later.end,
        );
        never.notes.push(
          noted(
            "routeclient.takingItsRequests",
            [],
            earlier.start,
            earlier.end,
          ),
        );
        return never;
      }
      if (
        methodCovers(b.method, a.method) &&
        pathCovers(b.segments, a.segments)
      )
        continue;
      let ordered = catalogued(
        "E0513",
        "routeclient.orderDecides",
        [routeText(a)],
        later.start,
        later.end,
      );
      ordered.notes.push(
        noted("routeclient.triedFirst", [], earlier.start, earlier.end),
      );
      return ordered;
    }
  }
  return undefined;
}

// The routes of each router a body declares and mounts in no other, in the order they are tried,
// following helper calls a router is passed to, branches, and loops over compile-time values. A
// route that never runs, or that meets another with neither the more specific, is refused. A route
// whose path or method isn't known until run time is recorded with `unknown: true` rather than
// left out.
/** @throws {CompileError} */
export function routeTables(program: Ref<Stmt[]>): RouteRow[] {
  if (
    !someNode(
      { of: "stmts", node: program },
      (n) => n.of === "expr" && routerMade(n.node) !== undefined,
    )
  )
    return [];
  let rows: RouteRow[] = [];
  let found: CompileError[] = [];
  const decls = collectProgramDecls(program);
  let walker = new RouteWalker(decls.helpers, decls.arrays);
  eachBody(program, (_n, body) => {
    if (found.length > 0) return;
    if (body.length === 0) return;
    if (!bodyMayMakeRouter(body, walker.routerProducers)) return;
    walker.run(body, undefined);
    for (const r of walker.routers) {
      if (!r.owned) continue;
      const clash = conflictIn(r.routes);
      if (clash !== undefined) {
        found.push(clash!);
        return;
      }
      if (r.mounted) continue;
      for (const a of r.routes) {
        if (a.unknown) {
          rows.push({
            router: r.name,
            method:
              a.method === "all"
                ? "ALL"
                : a.method === "?"
                  ? "?"
                  : a.method.toUpperCase(),
            path: "<unknown>",
            start: a.call.start,
            end: a.call.end,
            unknown: true,
          });
        } else {
          const path = a.segments.join("/");
          rows.push({
            router: r.name,
            method: a.method === "all" ? "ALL" : a.method.toUpperCase(),
            path: path === "" ? "/" : path,
            start: a.call.start,
            end: a.call.end,
          });
        }
      }
    }
  });
  if (found.length > 0) throw found.shift()!;
  return rows;
}

// Each `client<typeof router>(baseUrl)` made an instance of its router's client class, and each
// `client<typeof service>()` one of its service's, reaching it where `topology` says. A program
// declaring its own `client` keeps it.
/** @throws {CompileError} */
export function lowerRouterClients(
  ids: Mut<Ids>,
  program: Stmt[],
  topology: SqlSchemaFile | undefined,
  shown: Map<string, string>,
): Stmt[] {
  const any = someNode(
    { of: "stmts", node: program },
    (n) => n.of === "expr" && clientTarget(n.node) !== undefined,
  );
  if (!any || program.some((s) => declaresClient(s))) return program;
  let l = new RouterClients(ids.last, topology, shown);
  l.declarations(program);
  eachBody(program, (n, body) => l.owner(n, body));
  if (l.errors.length > 0) throw l.errors.shift()!;
  walk({ of: "stmts", node: program }, (n) => {
    if (n.of !== "expr" || l.errors.length > 0) return;
    const target = clientTarget(n.node);
    if (target === undefined || l.lowered.has(n.node.id)) return;
    const bare = n.node.kind === "call" && n.node.args.length === 0;
    l.errors.push(
      catalogued(
        "E0512",
        bare ? "routeclient.notService" : "routeclient.notRouter",
        [target!],
        n.node.start,
        n.node.end,
      ),
    );
  });
  if (l.errors.length > 0) throw l.errors.shift()!;
  ids.last = l.c.ids.last;
  rebuiltStmts(program, l.c.rewrites);
  return program;
}

function declaresClient(s: Ref<Stmt>): boolean {
  if (s.kind === "export") return declaresClient(s.body);
  if (s.kind === "function") return s.name === "client";
  if (s.kind === "let")
    return s.declarations.some(
      (d) => d.target.kind === "ident" && d.target.name === "client",
    );
  return false;
}

function bodyMayMakeRouter(
  body: Ref<Stmt[]>,
  producers: Ref<Set<string>>,
): boolean {
  return someNode({ of: "stmts", node: body }, (n) => {
    if (n.of !== "expr") return false;
    if (routerMade(n.node) !== undefined) return true;
    return (
      n.node.kind === "call" &&
      n.node.callee.kind === "ident" &&
      producers.has(n.node.callee.name)
    );
  });
}

function computeRouterProducers(
  helpers: Ref<Map<string, Helper>>,
): Set<string> {
  let producers = new Set<string>();
  let calls = new Map<string, string[]>();
  for (const [name, helper] of helpers.entries()) {
    let direct = false;
    let callees: string[] = [];
    walk({ of: "stmts", node: helper.body }, (n) => {
      if (n.of !== "expr") return;
      if (routerMade(n.node) !== undefined) {
        direct = true;
      } else if (
        n.node.kind === "call" &&
        n.node.callee.kind === "ident" &&
        helpers.has(n.node.callee.name)
      ) {
        callees.push(n.node.callee.name);
      }
    });
    if (direct) producers.add(name);
    else if (callees.length > 0) calls.set(name, callees);
  }
  let changed = true;
  while (changed) {
    changed = false;
    for (const [name, callees] of calls.entries()) {
      if (producers.has(name)) continue;
      for (const c of callees) {
        if (producers.has(c)) {
          producers.add(name);
          changed = true;
          break;
        }
      }
    }
  }
  return producers;
}
