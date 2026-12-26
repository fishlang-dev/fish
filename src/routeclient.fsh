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
  nodeIdOf,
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
  type Expr,
  type Param,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { writtenAt, type SourceFile } from "./program.fsh";
import {
  cloneClassMember,
  cloneExpr,
  cloneParam,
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
// is the one it returns, `calls` and `routers` those of its body, `end` where its return is, and
// `written` the name its file declares it by, which the topology file names it by.
type Service = {
  router: Declared;
  calls: Expr[];
  routers: Declared[];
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

// The variable a method call is made on, as `app` in `app.get(...)`.
function receiverOf(e: Ref<Expr>): string | undefined {
  if (
    e.kind !== "call" ||
    e.callee.kind !== "member" ||
    e.callee.object.kind !== "ident"
  )
    return undefined;
  return e.callee.object.name;
}

function stringArg(e: Ref<Expr>, i: usize): string | undefined {
  if (e.kind !== "call" || i >= e.args.length) return undefined;
  const a: Ref<Expr> = e.args[i]!;
  return a.kind === "string" ? a.value : undefined;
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
      const on = receiverOf(e);
      if (
        (on !== undefined && routers.some((r) => r.name === on)) ||
        clientTarget(e) !== undefined
      )
        calls.push(cloneExpr(e));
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
      this.routesOf(router!, call.start, calls, routers, routes);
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
    this.routesOf(s.router, s.end, s.calls, s.routers, routes);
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
    calls: Ref<Expr[]>,
    routers: Ref<Declared[]>,
    out: Mut<ClientRoute[]>,
  ): void {
    let table: Added[] = [];
    tableOf(router, before, calls, routers, 0, table);
    for (const a of table) {
      const call: Ref<Expr> = calls[a.call]!;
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
  let calls: Expr[] = [];
  walk({ of: "stmts", node: body }, (m) => {
    if (m.of !== "expr") return;
    const on = receiverOf(m.node);
    if (on !== undefined && routers.some((r) => r.name === on))
      calls.push(cloneExpr(m.node));
  });
  return { router: router!, calls, routers, end: last.start, written };
}

function copiedService(s: Ref<Service>): Service {
  return {
    router: { ...s.router },
    calls: s.calls.map((c) => cloneExpr(c)),
    routers: s.routers.map((r) => ({ ...r })),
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

// A route a router's table holds: its method as written, in lower case and `all` for every method,
// its path's segments as std's Router splits them, and the index of the call adding it.
type Added = { method: string; segments: string[]; call: usize };

function segmentsOf(path: string): string[] {
  return (path.startsWith("/") ? path : `/${path}`).split("/");
}

// The routes `router`'s table holds once the calls before `before` have run, in the order they
// are tried, added and mounted as std's Router does: a mounted router's routes are those it held
// when it was mounted, under the prefix. Only a route whose method and path are strings is held.
function tableOf(
  router: Ref<Declared>,
  before: usize,
  calls: Ref<Expr[]>,
  routers: Ref<Declared[]>,
  depth: usize,
  out: Mut<Added[]>,
): void {
  for (let i: usize = 0; i < calls.length; i++) {
    const call: Ref<Expr> = calls[i]!;
    if (
      call.start < router.start ||
      call.start >= before ||
      receiverOf(call) !== router.name
    )
      continue;
    if (call.kind !== "call" || call.callee.kind !== "member") continue;
    const verb = call.callee.name;
    const n = call.args.length;
    if (verb === "route" && n === 2) {
      const child: Ref<Expr> = call.args[1]!;
      const at = stringArg(call, 0);
      if (at === undefined || child.kind !== "ident" || depth > 16) continue;
      const mounted = declaredBefore(routers, child.name, call.start);
      if (mounted === undefined) continue;
      let inner: Added[] = [];
      tableOf(mounted!, call.start, calls, routers, depth + 1, inner);
      let base = segmentsOf(at!);
      if (base.length > 1 && base[base.length - 1]! === "") base.pop();
      for (const r of inner)
        out.push({
          method: r.method,
          segments:
            r.segments.length === 2 && r.segments[1]! === "" && base.length > 1
              ? base.clone()
              : base.concat(r.segments.slice(1)),
          call: r.call,
        });
      continue;
    }
    const added = (VERBS.includes(verb) || verb === "all") && n === 2;
    if (!added && !(verb === "route" && n === 3)) continue;
    const method = added ? verb : stringArg(call, 0)?.toLowerCase();
    const path = stringArg(call, n - 2);
    if (method !== undefined && path !== undefined)
      out.push({ method: method!, segments: segmentsOf(path!), call: i });
  }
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
function conflictIn(
  table: Ref<Added[]>,
  calls: Ref<Expr[]>,
): CompileError | undefined {
  for (let j: usize = 1; j < table.length; j++) {
    const b: Ref<Added> = table[j]!;
    for (let i: usize = 0; i < j; i++) {
      const a: Ref<Added> = table[i]!;
      if (
        !methodCovers(a.method, b.method) &&
        !methodCovers(b.method, a.method)
      )
        continue;
      if (!pathsMeet(a.segments, b.segments)) continue;
      const earlier: Ref<Expr> = calls[a.call]!;
      const later: Ref<Expr> = calls[b.call]!;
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

// Whether a call mounts `router` in another router.
function mountedIn(calls: Ref<Expr[]>, router: Ref<Declared>): boolean {
  for (const c of calls) {
    if (
      c.kind !== "call" ||
      c.callee.kind !== "member" ||
      c.callee.name !== "route" ||
      c.args.length !== 2 ||
      c.start < router.start
    )
      continue;
    const child: Ref<Expr> = c.args[1]!;
    if (child.kind === "ident" && child.name === router.name) return true;
  }
  return false;
}

// The routes of each router a body declares and mounts in no other, in the order they are tried.
// A route that never runs, or that meets another with neither the more specific, is refused.
// ponytail: only calls written as statements straight in the declaring body are read, so a route
// added in a branch, a loop or a helper is neither listed nor compared; follow control flow if
// programs build their tables that way.
/** @throws {CompileError} */
export function routeTables(program: Ref<Stmt[]>): RouteRow[] {
  let rows: RouteRow[] = [];
  let found: CompileError[] = [];
  eachBody(program, (_n, body) => {
    if (found.length > 0) return;
    const routers = routersOf(body);
    if (routers.length === 0) return;
    let calls: Expr[] = [];
    for (const s of body)
      if (s.kind === "expr" && receiverOf(s.expr) !== undefined)
        calls.push(cloneExpr(s.expr));
    const end = body[body.length - 1]!.end;
    for (const r of routers) {
      let table: Added[] = [];
      tableOf(r, end, calls, routers, 0, table);
      const clash = conflictIn(table, calls);
      if (clash !== undefined) {
        found.push(clash!);
        return;
      }
      if (mountedIn(calls, r)) continue;
      for (const a of table) {
        const call: Ref<Expr> = calls[a.call]!;
        const path = a.segments.join("/");
        rows.push({
          router: r.name,
          method: a.method === "all" ? "ALL" : a.method.toUpperCase(),
          path: path === "" ? "/" : path,
          start: call.start,
          end: call.end,
        });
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
