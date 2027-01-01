import {
  bodyOf,
  statementsOf,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import {
  catalogued,
  compileErrors,
  noted,
  type CompileError,
} from "./diag.fsh";
import type { Expr, ObjectProp, Pattern, Span, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { cloneExpr } from "./rebuild.fsh";
import { STD_BASE } from "./std.fsh";
import { undigested, type Type } from "./typing.fsh";

// Request data reaching the text of an SQL query, a shell command or 'Html.raw' is refused while
// compiling. A value's taint is a mask of where it may come from, two bits for each origin: the
// request, then each parameter of the function it is in. Of the two, the first is the data as it
// came and the second the same data HTML-escaped, which only the HTML sink takes. The pass is
// flow-insensitive: a local holds everything ever assigned to it. Each function the program writes
// keeps a summary of its locals, what it returns and which of its parameters reach a sink, and every
// function is looked at again until no summary changes.

type Taint = { mask: i64; from: Span | undefined };
type SinkKind = "sql" | "shell" | "html" | "date";
type Sink = { kind: SinkKind; at: Span };
type Summary = {
  locals: Map<LocalId, Taint>;
  returns: Taint;
  sinks: Map<i64, Sink>;
};
type State = {
  mode: "taint" | "date";
  summaries: Map<InstanceId, Summary>;
  changed: boolean;
  errors: Map<usize, CompileError>;
  id: InstanceId;
  sum: Summary;
  consts: Map<LocalId, string>;
  argLists: Map<LocalId, Expr[]>;
};

// The raw bit of every origin, and the escaped bit of every origin. 30 origins fit in an i64:
// 0 is the request, 1..28 are parameters, and 29 is `this`.
const RAW: i64 = 0x1555555555555555;
const ESCAPED: i64 = 0x2aaaaaaaaaaaaaaa;
const REQUEST: i64 = 3;
const ORIGINS: i64 = 30;
const THIS_ORIGIN: i64 = ORIGINS - 1;

// Every std function is a sink where a parameter of one of these names is: std names a parameter so
// when it runs the text given for it as code, its values being bound through others.
export const SINK_PARAMS = new Map<string, SinkKind>([
  ["sql", "sql"],
  ["migrations", "sql"],
  ["shellCommand", "shell"],
]);

// std's calls that query a database, by module and name.
const QUERIES = new Set([
  "std:sqlite|Database.exec",
  "std:sqlite|Database.run",
  "std:sqlite|Database.query",
  "std:sqlite|Database.queryOne",
  "std:sqlite|Database.prepare",
  "std:sqlite|Database.executeQuery",
  "std:sqlite|Statement.all",
  "std:sqlite|Statement.get",
  "std:sqlite|Statement.run",
  "std:sqlite|Statement.iterate",
  "std:postgres|Pool.exec",
  "std:postgres|Pool.execute",
  "std:postgres|Pool.query",
  "std:postgres|Pool.queryOne",
  "std:postgres|Pool.executeQuery",
  "std:postgres|Conn.run",
  "std:postgres|Conn.simple",
  "std:mysql|Pool.executeQuery",
  "std:mysql|Pool.runQuery",
  "std:mysql|Transaction.executeQuery",
  "std:mysql|Transaction.runQuery",
]);

// Whether a call of `callee` is a round trip to a database: std:sqlite's or std:postgres's.
export function isQueryCall(tables: Ref<Tables>, callee: InstanceId): boolean {
  if (!stdBody(tables, callee)) return false;
  return QUERIES.has(
    `${stdModuleAt(tables.files, bodyOf(tables.arenas, tables.arenas.instanceOf(callee)).start) ?? ""}|${stdName(tables, callee)}`,
  );
}

// A std function's name as its symbol gives it, without an instance's number or a module's suffix.
function stdName(tables: Ref<Tables>, callee: InstanceId): string {
  return unsuffixed(undigested(tables.arenas.instanceOf(callee).symbol));
}

// Linking gives a module's top-level names a suffix wherever they are bound, a parameter's too.
function unsuffixed(name: string): string {
  return name.replace(/-fsh\d+/g, "");
}

// What escapes text for HTML, which clears it for 'Html.raw' alone.
const ESCAPES = new Set(["escapeXml", "escapeHtml", "Html.static escape"]);

// std methods that store their arguments in the receiver.
const STORES = new Set([
  "push",
  "unshift",
  "set",
  "add",
  "append",
  "splice",
  "fill",
  "insert",
]);

function none(): Taint {
  return { mask: 0, from: undefined };
}

function joined(a: Ref<Taint>, b: Ref<Taint>): Taint {
  return {
    mask: a.mask | b.mask,
    from: a.from !== undefined ? fromOf(a) : fromOf(b),
  };
}

// Where a taint's request data was read, copied.
function fromOf(t: Ref<Taint>): Span | undefined {
  return t.from !== undefined
    ? { start: t.from.start, end: t.from.end }
    : undefined;
}

// The same data after HTML escaping: each raw bit becomes its escaped bit.
function escapedOf(t: Ref<Taint>): Taint {
  return { mask: ((t.mask & RAW) << 1) | (t.mask & ESCAPED), from: fromOf(t) };
}

// Refuses request data reaching a sink of a program's function; a parameter's data reaching it
// becomes the function's summary, for its callers to check what they pass.
/** @throws {CompileError} */
export function taint(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): void {
  let found = runTaint(tables, compiled, "taint");
  if (found.length === 0) return;
  if (found.length === 1) throw found.pop()!;
  throw compileErrors(found);
}

// Warns on `new Date(text)` when `text` came from a request, a file, or the environment, since
// Fish panics on invalid dates where JavaScript returns an Invalid Date.
export function externalDateWarnings(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  return runTaint(tables, compiled, "date");
}

function runTaint(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
  mode: "taint" | "date",
): CompileError[] {
  let own: InstanceId[] = [];
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      i.retired !== true &&
      !inStd(tables, b.start) &&
      !tables.generated.has(b)
    )
      own.push(id);
  }
  let st: State = {
    mode,
    summaries: new Map<InstanceId, Summary>(),
    changed: true,
    errors: new Map<usize, CompileError>(),
    id: 0 as InstanceId,
    sum: fresh(),
    consts: new Map<LocalId, string>(),
    argLists: new Map<LocalId, Expr[]>(),
  };
  // ponytail: rounds bounded by a constant; each adds bits to a finite mask, so few are ever needed.
  for (let round = 0; st.changed && round < 64; round++) {
    st.changed = false;
    for (const id of own) summarize(tables, st, id);
  }
  if (st.errors.size === 0) return [];
  let found = [...st.errors.values()];
  found.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return found;
}

function fresh(): Summary {
  return {
    locals: new Map<LocalId, Taint>(),
    returns: none(),
    sinks: new Map<i64, Sink>(),
  };
}

// Looks at one function again from its summary so far, its parameters each their own origin and a
// closure's captures what they hold where it is written.
function summarize(tables: Ref<Tables>, st: Mut<State>, id: InstanceId): void {
  const i = tables.arenas.instanceOf(id);
  const b = bodyOf(tables.arenas, i);
  const known = st.summaries.get(id);
  st.id = id;
  st.consts = new Map<LocalId, string>();
  st.argLists = new Map<LocalId, Expr[]>();
  if (known === undefined) st.changed = true;
  st.sum = known !== undefined ? known : fresh();
  for (
    let k: i64 = 0;
    k < (b.params.length as i64) && k + 1 < THIS_ORIGIN;
    k++
  ) {
    const local = i.locals.get(b.params[k as usize]!);
    if (local !== undefined)
      bind(st, local, { mask: 1 << (2 * (k + 1)), from: undefined });
  }
  if (i.captures !== undefined && b.closure !== undefined) {
    const outer = st.summaries.get(b.closure.parent);
    if (outer !== undefined) {
      for (const [inner, from] of i.captures) {
        if (from === "this") continue;
        const t = outer.locals.get(from);
        if (t !== undefined)
          bind(st, inner, { mask: t.mask & REQUEST, from: t.from });
      }
    }
  }
  statements(tables, st, statementsOf(tables.arenas, i));
  st.summaries.set(id, st.sum.clone());
}

function bind(st: Mut<State>, local: LocalId, t: Ref<Taint>): void {
  if (t.mask === 0) return;
  const was = st.sum.locals.get(local);
  const now = was !== undefined ? joined(was, t) : joined(t, none());
  if (was === undefined || now.mask !== was.mask) {
    st.sum.locals.set(local, now);
    st.changed = true;
  }
}

function statements(
  tables: Ref<Tables>,
  st: Mut<State>,
  list: Ref<Stmt[]>,
): void {
  for (const s of list) statement(tables, st, s);
}

function statement(tables: Ref<Tables>, st: Mut<State>, s: Ref<Stmt>): void {
  const i = tables.arenas.instanceOf(st.id);
  switch (s.kind) {
    case "expr":
      value(tables, st, s.expr);
      return;
    case "let": {
      let t = none();
      for (const d of s.declarations)
        if (d.init !== undefined) t = joined(t, value(tables, st, d.init));
      const local = i.locals.get(s);
      if (local !== undefined) {
        bind(st, local, t);
        if (s.keyword === "const" && s.declarations.length === 1) {
          const init: Ref<Expr | undefined> = s.declarations[0]!.init;
          if (init !== undefined && init.kind === "string")
            st.consts.set(local, init.value.clone());
          else if (init !== undefined && init.kind === "array") {
            let items: Expr[] = [];
            for (const el of init.elements)
              if (el !== undefined) items.push(cloneExpr(el));
            st.argLists.set(local, items);
          }
        }
      }
      return;
    }
    case "return": {
      if (s.value === undefined) return;
      const t = value(tables, st, s.value);
      const now = joined(st.sum.returns, t);
      if (now.mask !== st.sum.returns.mask) {
        st.sum.returns = now;
        st.changed = true;
      }
      return;
    }
    case "throw":
      value(tables, st, s.value);
      return;
    case "if":
      value(tables, st, s.cond);
      statements(tables, st, s.then);
      if (s.else !== undefined) statements(tables, st, s.else);
      return;
    case "while":
    case "doWhile":
      value(tables, st, s.cond);
      statements(tables, st, s.body);
      return;
    case "for":
      if (s.init !== undefined) statement(tables, st, s.init);
      if (s.test !== undefined) value(tables, st, s.test);
      if (s.update !== undefined) value(tables, st, s.update);
      statements(tables, st, s.body);
      return;
    case "forOf":
    case "forIn": {
      const t = value(tables, st, s.right);
      const local = i.locals.getById(s.left.id);
      if (local !== undefined) bind(st, local, t);
      statements(tables, st, s.body);
      return;
    }
    case "switch":
      value(tables, st, s.discriminant);
      for (const c of s.cases) {
        if (c.test !== undefined) value(tables, st, c.test);
        statements(tables, st, c.body);
      }
      return;
    case "labeled":
      statement(tables, st, s.body);
      return;
    case "try":
      statements(tables, st, s.block);
      if (s.handler !== undefined) statements(tables, st, s.handler);
      if (s.finalizer !== undefined) statements(tables, st, s.finalizer);
      return;
    case "block":
    case "unsafe":
    case "comptime":
      statements(tables, st, s.body);
      return;
    default:
      return;
  }
}

// What an expression's value may hold. Its parts are always looked at, for what they assign and
// pass to sinks; a value whose type can hold no text, as a number or a literal, holds nothing.
function value(tables: Ref<Tables>, st: Mut<State>, e: Ref<Expr>): Taint {
  const t = parts(tables, st, e);
  const type = tables.arenas.instanceOf(st.id).types.get(e);
  if (type === undefined) return t;
  if (isRequest(tables, type))
    return joined(t, { mask: 1, from: { start: e.start, end: e.end } });
  return textless(tables, type) ? none() : t;
}

function parts(tables: Ref<Tables>, st: Mut<State>, e: Ref<Expr>): Taint {
  const i = tables.arenas.instanceOf(st.id);
  switch (e.kind) {
    case "this":
      return { mask: 1 << (2 * THIS_ORIGIN), from: undefined };
    case "ident": {
      const local = i.locals.get(e);
      const t = local !== undefined ? st.sum.locals.get(local) : undefined;
      return t !== undefined ? joined(t, none()) : none();
    }
    case "template":
      return all(tables, st, e.exprs);
    case "tagged": {
      const t = joined(value(tables, st, e.tag), value(tables, st, e.template));
      // std:query's templates bind each value as a parameter; Bun's `$` runs a shell command.
      const callee = i.calls.get(e);
      if (callee !== undefined) {
        const mod =
          stdModuleAt(
            tables.files,
            bodyOf(tables.arenas, tables.arenas.instanceOf(callee)).start,
          ) ?? "";
        if (mod === "std:query") return none();
        if (
          st.mode === "taint" &&
          mod === "bun" &&
          stdName(tables, callee) === "$" &&
          e.template.kind === "template"
        )
          shellTemplate(tables, st, e.template);
      }
      return t;
    }
    case "spread":
      return value(tables, st, e.value);
    case "array": {
      let t = none();
      for (const x of e.elements)
        if (x !== undefined) t = joined(t, value(tables, st, x));
      return t;
    }
    case "object": {
      let t = none();
      for (const p of e.props) t = joined(t, prop(tables, st, p));
      return t;
    }
    case "member": {
      const t = value(tables, st, e.object);
      const getter = i.calls.get(e);
      return getter !== undefined
        ? joined(t, called(tables, st, getter, [], t))
        : t;
    }
    case "index": {
      // A lookup by key gives what the collection holds, whatever the key, as a table of allowed
      // values is read.
      value(tables, st, e.index);
      return value(tables, st, e.object);
    }
    case "call":
      return call(tables, st, e);
    case "new": {
      let args: Taint[] = [];
      if (e.args !== undefined) args = each(tables, st, e.args);
      const ctor = i.calls.get(e);
      if (ctor !== undefined && !stdBody(tables, ctor))
        called(tables, st, ctor, args, none());
      else if (ctor !== undefined && e.args !== undefined) {
        const b = bodyOf(tables.arenas, tables.arenas.instanceOf(ctor));
        if (st.mode === "taint") {
          stdSinks(tables, st, ctor, e.args, args);
          if (stdModuleAt(tables.files, b.start) === "std:query") return none();
        } else if (
          e.args.length === 1 &&
          stdModuleAt(tables.files, b.start) === undefined &&
          b.name === "Date.constructor" &&
          !tables.generated.has(e)
        ) {
          reach(st, "date", at(e), args[0]!);
        }
      }
      let t = none();
      for (const a of args) t = joined(t, a);
      return t;
    }
    case "instantiation":
    case "nonNull":
    case "unsafe":
    case "as":
    case "satisfies":
    case "assertion":
    case "matches":
      return value(tables, st, e.expr);
    case "matchesPattern": {
      const t = value(tables, st, e.expr);
      pattern(tables, st, e.pattern, t);
      return t;
    }
    case "throw":
      value(tables, st, e.value);
      return none();
    case "unary":
    case "update":
      return value(tables, st, e.operand);
    case "binary":
      return joined(value(tables, st, e.left), value(tables, st, e.right));
    case "conditional":
      // Only what it chooses between, so a choice of literals holds nothing.
      value(tables, st, e.cond);
      return joined(value(tables, st, e.then), value(tables, st, e.else));
    case "assign": {
      const t = value(tables, st, e.value);
      const into = e.op === "=" ? none() : value(tables, st, e.target);
      store(tables, st, e.target, t);
      return joined(t, into);
    }
    case "destructure": {
      const t = value(tables, st, e.value);
      pattern(tables, st, e.pattern, t);
      return t;
    }
    case "pipe":
      return joined(value(tables, st, e.value), value(tables, st, e.body));
    case "match": {
      const subject = value(tables, st, e.subject);
      let t = none();
      for (const arm of e.arms) {
        pattern(tables, st, arm.pattern, subject);
        if (arm.guard !== undefined) value(tables, st, arm.guard);
        if (arm.body.kind === "block") statement(tables, st, arm.body);
        else t = joined(t, value(tables, st, arm.body));
      }
      return t;
    }
    case "sequence": {
      let t = none();
      for (const x of e.exprs) t = value(tables, st, x);
      return t;
    }
    case "yield": {
      if (e.value !== undefined) {
        const t = value(tables, st, e.value);
        const now = joined(st.sum.returns, t);
        if (now.mask !== st.sum.returns.mask) {
          st.sum.returns = now;
          st.changed = true;
        }
      }
      return none();
    }
    default:
      return none();
  }
}

function prop(tables: Ref<Tables>, st: Mut<State>, p: Ref<ObjectProp>): Taint {
  switch (p.kind) {
    case "property":
      if (typeof p.key !== "string") value(tables, st, p.key);
      return value(tables, st, p.value);
    case "spread":
      return value(tables, st, p.value);
    case "shorthand": {
      const local = tables.arenas.instanceOf(st.id).locals.get(p);
      const t = local !== undefined ? st.sum.locals.get(local) : undefined;
      return t !== undefined ? joined(t, none()) : none();
    }
    default:
      return none();
  }
}

function each(
  tables: Ref<Tables>,
  st: Mut<State>,
  exprs: Ref<Expr[]>,
): Taint[] {
  let out: Taint[] = [];
  for (const x of exprs) out.push(value(tables, st, x));
  return out;
}

function all(tables: Ref<Tables>, st: Mut<State>, exprs: Ref<Expr[]>): Taint {
  let t = none();
  for (const x of exprs) t = joined(t, value(tables, st, x));
  return t;
}

// Gives a place what is written to it: a local, or the local a field or element is reached from.
// A field of `this` isn't followed.
function store(
  tables: Ref<Tables>,
  st: Mut<State>,
  target: Ref<Expr>,
  t: Ref<Taint>,
): void {
  if (target.kind === "member" || target.kind === "index")
    store(tables, st, target.object, t);
  else if (target.kind === "nonNull") store(tables, st, target.expr, t);
  if (target.kind !== "ident") return;
  const local = tables.arenas.instanceOf(st.id).locals.get(target);
  if (local !== undefined) bind(st, local, t);
}

// Binds the names a pattern declares to what it takes apart.
function pattern(
  tables: Ref<Tables>,
  st: Mut<State>,
  p: Ref<Pattern>,
  t: Ref<Taint>,
): void {
  switch (p.kind) {
    case "ident": {
      const local = tables.arenas.instanceOf(st.id).locals.getById(p.id);
      if (local !== undefined) bind(st, local, t);
      return;
    }
    case "object":
      for (const x of p.props) pattern(tables, st, x.value, t);
      if (p.rest !== undefined) pattern(tables, st, p.rest, t);
      return;
    case "array":
      for (const x of p.elements)
        if (x !== undefined) pattern(tables, st, x, t);
      if (p.rest !== undefined) pattern(tables, st, p.rest, t);
      return;
    case "default":
      const given = value(tables, st, p.value);
      pattern(tables, st, p.target, joined(t, given));
      return;
    case "expr":
      store(tables, st, p.expr, t);
      return;
    case "typed":
      pattern(tables, st, p.target, t);
      return;
    case "at":
      pattern(tables, st, p.target, t);
      pattern(tables, st, p.pattern, t);
      return;
    case "template":
    case "regex":
      for (const h of p.holes) pattern(tables, st, h, t);
      return;
    case "variant":
      if (p.args !== undefined)
        for (const a of p.args) pattern(tables, st, a, t);
      return;
    case "or":
      for (const x of p.patterns) pattern(tables, st, x, t);
      return;
    default:
      return;
  }
}

function call(
  tables: Ref<Tables>,
  st: Mut<State>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
): Taint {
  const i = tables.arenas.instanceOf(st.id);
  const receiver =
    e.callee.kind === "member"
      ? value(tables, st, e.callee.object)
      : value(tables, st, e.callee);
  const args = each(tables, st, e.args);
  let given = joined(receiver, none());
  for (const a of args) given = joined(given, a);
  // A Map's or a Set's lookup gives what it holds, whatever the key.
  if (
    e.callee.kind === "member" &&
    (e.callee.name === "get" || e.callee.name === "has") &&
    keyed(tables, i.types.get(e.callee.object))
  )
    return receiver;
  const callee = i.calls.get(e);
  if (callee !== undefined && !stdBody(tables, callee))
    return called(tables, st, callee, args, receiver);
  // A built-in method, as an array's, has no callee; it still stores and calls back as std's do.
  let name = "";
  if (callee !== undefined) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
    const module = stdModuleAt(tables.files, b.start) ?? "";
    name = stdName(tables, callee);
    if (module === "" && b.name === "trusted") return none();
    if (st.mode === "date" && isExternalSource(module, name))
      return { mask: 1, from: at(e) };
    if (st.mode === "taint") {
      stdSinks(tables, st, callee, e.args, args);
      if (module === "" && name === "Html.static raw" && args.length > 0)
        reach(st, "html", at(e.args[0]!), args[0]!);
      if (
        (module === "std:sqlite" ||
          module === "std:postgres" ||
          module === "std:mysql") &&
        (name.endsWith(".executeQuery") || name.endsWith(".runQuery")) &&
        args.length > 0
      ) {
        const first: Ref<Expr> = e.args[0]!;
        if (first.kind === "object") {
          for (const p of first.props)
            if (p.kind === "property" && p.key === "sql") {
              const pt = value(tables, st, p.value);
              reach(st, "sql", at(p.value), pt);
            } else if (p.kind === "shorthand" && p.name === "sql") {
              const pt = prop(tables, st, p);
              reach(st, "sql", at(first), pt);
            }
        } else reach(st, "sql", at(first), args[0]!);
      }
      if (module === "std:query") return none();
      if (module === "std:child_process" || module === "bun")
        shellText(tables, st, e.args);
    }
  }
  if (e.callee.kind === "member" && STORES.has(e.callee.name)) {
    let stored = none();
    for (const a of args) stored = joined(stored, a);
    store(tables, st, e.callee.object, stored);
  }
  // A closure given to std is called with what std holds: its receiver and the other arguments.
  for (const a of e.args) {
    const closure = closureAt(tables, st.id, a);
    if (closure !== undefined) {
      let params: Taint[] = [];
      for (
        let k: usize = 0;
        k <
        bodyOf(tables.arenas, tables.arenas.instanceOf(closure)).params.length;
        k++
      )
        params.push(joined(given, none()));
      given = joined(given, called(tables, st, closure, params, none()));
    }
  }
  return ESCAPES.has(name) ? escapedOf(given) : given;
}

function at(e: Ref<Expr>): Span {
  return { start: e.start, end: e.end };
}

// Checks what a call gives each of a std function's parameters that is run as code. A spread
// argument may hold what any parameter from its own on takes.
function stdSinks(
  tables: Ref<Tables>,
  st: Mut<State>,
  callee: InstanceId,
  exprs: Ref<Expr[]>,
  args: Ref<Taint[]>,
): void {
  const params = bodyOf(tables.arenas, tables.arenas.instanceOf(callee)).params.clone();
  for (let k: usize = 0; k < params.length; k++) {
    const p: Ref<Pattern> = params[k]!.pattern;
    const kind =
      p.kind === "ident" ? SINK_PARAMS.get(unsuffixed(p.name)) : undefined;
    if (kind === undefined) continue;
    for (let j: usize = 0; j <= k && j < args.length; j++)
      if (j === k || exprs[j]!.kind === "spread")
        reach(st, kind, at(exprs[j]!), args[j]!);
  }
}

// `spawnSync("sh", ["-c", text])` and Bun's `spawn(["sh", "-c", text])` run `text` as execSync
// does. The words after it are the script's own arguments, which no shell reads.
function shellText(
  tables: Ref<Tables>,
  st: Mut<State>,
  args: Ref<Expr[]>,
): void {
  let line: ShellLine = { next: "program", runs: false, isShell: false };
  const i = tables.arenas.instanceOf(st.id);
  for (let k: usize = 0; k < args.length && k < 2; k++) {
    const a: Ref<Expr> = args[k]!;
    if (a.kind === "array") {
      for (const x of a.elements)
        if (x !== undefined) shellWord(tables, st, x, line);
      break;
    }
    if (a.kind === "ident") {
      const local = i.locals.get(a);
      const list = local !== undefined ? st.argLists.get(local) : undefined;
      if (list !== undefined) {
        for (const x of list) shellWord(tables, st, x, line);
        break;
      }
    }
    if (a.kind === "object") break;
    shellWord(tables, st, a, line);
  }
  if (!line.isShell) return;
  for (let k: usize = 1; k < args.length; k++) {
    const opt: Ref<Expr> = args[k]!;
    if (opt.kind !== "object") continue;
    for (const p of opt.props)
      if (p.kind === "property" && (p.key === "input" || p.key === "stdin")) {
        const pt = value(tables, st, p.value);
        reach(st, "shell", at(p.value), pt);
      } else if (
        p.kind === "shorthand" &&
        (p.name === "input" || p.name === "stdin")
      ) {
        const pt = prop(tables, st, p);
        reach(st, "shell", at(opt), pt);
      }
  }
}

// Bun's `$` tagged template running a shell with `-c`, as `` $`sh -c ${text}` `` or
// `` $`sh -c "echo ${text}"` ``.
function shellTemplate(
  tables: Ref<Tables>,
  st: Mut<State>,
  tpl: Ref<Extract<Expr, { kind: "template" }>>,
): void {
  let line: ShellLine = { next: "program", runs: false, isShell: false };
  let quote = "";
  let inScript = false;
  for (let k: usize = 0; k < tpl.quasis.length; k++) {
    const q = tpl.quasis[k]!;
    let word = "";
    for (let j: usize = 0; j < q.length; j++) {
      const ch = q.charAt(j as i64);
      if (quote !== "") {
        if (ch === quote) quote = "";
        else word += ch;
      } else if (ch === "'" || ch === '"') {
        quote = ch;
      } else if (/\s/.test(ch)) {
        if (inScript) inScript = false;
        else if (word !== "") advanceShell(word, line);
        word = "";
      } else {
        word += ch;
      }
    }
    if (k < tpl.exprs.length) {
      const expr: Ref<Expr> = tpl.exprs[k]!;
      if (line.runs && (inScript || line.next === "option")) {
        const et = value(tables, st, expr);
        reach(st, "shell", at(expr), et);
        inScript = true;
        line.next = "nothing";
        word = "";
      } else {
        if (word !== "") {
          advanceShell(word, line);
          word = "";
        }
        shellWord(tables, st, expr, line);
      }
    } else if (word !== "" && !inScript) {
      advanceShell(word, line);
    }
  }
}

// A shell's command line read a word at a time: what the next word is, whether `-c` was given, and
// whether the command invoked a shell at all.
type ShellLine = {
  next: "program" | "wrapped" | "option" | "value" | "nothing";
  runs: boolean;
  isShell: boolean;
};

function constString(
  tables: Ref<Tables>,
  st: Ref<State>,
  w: Ref<Expr>,
): string {
  if (w.kind === "string") return w.value;
  if (w.kind !== "ident") return "";
  const i = tables.arenas.instanceOf(st.id);
  const local = i.locals.get(w);
  if (local !== undefined) {
    const known = st.consts.get(local);
    if (known !== undefined) return known;
  }
  const callee = i.calls.get(w);
  if (callee !== undefined) {
    const inst = tables.arenas.instanceOf(callee);
    if (bodyOf(tables.arenas, inst).comptime === "const") {
      const stmts = statementsOf(tables.arenas, inst);
      if (stmts.length === 1) {
        const first: Ref<Stmt> = stmts[0]!;
        if (
          first.kind === "return" &&
          first.value !== undefined &&
          first.value.kind === "string"
        )
          return first.value.value;
      }
    }
  }
  return "";
}

function advanceShell(text: string, line: Mut<ShellLine>): boolean {
  if (line.next === "program") {
    if (WRAPPER.test(text)) {
      line.next = "wrapped";
      return false;
    }
    if (SHELL.test(text)) {
      line.next = "option";
      line.isShell = true;
    } else line.next = "nothing";
    return false;
  }
  if (line.next === "wrapped") {
    if (text === "--" || text.startsWith("-") || text.includes("="))
      return false;
    if (SHELL.test(text)) {
      line.next = "option";
      line.isShell = true;
    } else line.next = "nothing";
    return false;
  }
  if (line.next === "value") {
    line.next = "option";
    return false;
  }
  if (line.next === "option") {
    if (text === "--rcfile" || text === "--init-file") {
      line.next = "value";
      return false;
    }
    if (/^[-+]./.test(text)) {
      if (/^-[A-Za-z]*c/.test(text)) line.runs = true;
      // `-o` / `-O` takes the next word, as in `-o pipefail` or `-oc pipefail`.
      if (/^[-+][A-Za-z]*[oO][A-Za-z]*$/.test(text)) line.next = "value";
      return false;
    }
    line.next = "nothing";
    return line.runs;
  }
  return false;
}

function shellWord(
  tables: Ref<Tables>,
  st: Mut<State>,
  w: Ref<Expr>,
  line: Mut<ShellLine>,
): void {
  const text = constString(tables, st, w);
  if (advanceShell(text, line)) {
    const t = value(tables, st, w);
    reach(st, "shell", at(w), t);
  }
}

const SHELL = /(^|\/)(ba|da|z|k|a|c|tc|fi)?sh$/;
const WRAPPER = /(^|\/)(env|busybox)$/;

// The closure written at `e` in the instance `id`, when it is one.
function closureAt(
  tables: Ref<Tables>,
  id: InstanceId,
  e: Ref<Expr>,
): InstanceId | undefined {
  if (e.kind !== "arrow" && e.kind !== "function") return undefined;
  const inner = tables.arenas.instanceOf(id).inner === undefined ? undefined : tables.arenas.instanceOf(id).inner.clone();
  if (inner === undefined) return undefined;
  for (const c of inner) {
    const x = tables.arenas.instanceOf(c);
    const b = bodyOf(tables.arenas, x);
    if (
      x.retired !== true &&
      b.closure !== undefined &&
      b.closure.parent === id &&
      b.start === e.start
    )
      return c;
  }
  return undefined;
}

// A call of a program's function with these arguments: its parameters' data reaching its sinks
// checked against what is passed, and what it returns in terms of what is passed.
function called(
  tables: Ref<Tables>,
  st: Mut<State>,
  callee: InstanceId,
  args: Ref<Taint[]>,
  receiver: Ref<Taint>,
): Taint {
  const sum = st.summaries.get(callee);
  if (sum === undefined) return none();
  const params = bodyOf(tables.arenas, tables.arenas.instanceOf(callee)).params.clone();
  for (const [bit, sink] of sum.sinks) {
    const origin = bit >> 1;
    const t =
      origin === THIS_ORIGIN
        ? joined(receiver, none())
        : passed(
            params.length,
            params.length > 0 && params[params.length - 1]!.rest,
            args,
            origin - 1,
          );
    reach(st, sink.kind, sink.at, (bit & 1) === 1 ? escapedOf(t) : t);
  }
  let out: Taint = { mask: sum.returns.mask & REQUEST, from: sum.returns.from };
  for (let o: i64 = 1; o < ORIGINS; o++) {
    const raw = (sum.returns.mask >> (2 * o)) & 1;
    const escaped = (sum.returns.mask >> (2 * o + 1)) & 1;
    if (raw === 0 && escaped === 0) continue;
    const t =
      o === THIS_ORIGIN
        ? joined(receiver, none())
        : passed(
            params.length,
            params.length > 0 && params[params.length - 1]!.rest,
            args,
            o - 1,
          );
    if (raw === 1) out = joined(out, t);
    if (escaped === 1) out = joined(out, escapedOf(t));
  }
  return out;
}

// What a call passes for parameter `k`: its argument, or every argument from there on for a rest
// parameter.
function passed(
  count: usize,
  rest: boolean,
  args: Ref<Taint[]>,
  k: i64,
): Taint {
  if (rest && k === (count as i64) - 1) {
    let t = none();
    for (let j = k; j < (args.length as i64); j++)
      t = joined(t, args[j as usize]!);
    return t;
  }
  return k < (args.length as i64) ? joined(args[k as usize]!, none()) : none();
}

// Data reaching a sink of kind `kind` written at `at`: refused when it is the request's, and
// otherwise recorded as the parameter's that brought it. Escaped data reaches only an HTML sink.
function reach(
  st: Mut<State>,
  kind: SinkKind,
  at: Ref<Span>,
  t: Ref<Taint>,
): void {
  for (let bit: i64 = 0; bit < 2 * ORIGINS; bit++) {
    if (((t.mask >> bit) & 1) === 0 || ((bit & 1) === 1 && kind === "html"))
      continue;
    if (bit < 2) {
      if (!st.errors.has(at.start))
        st.errors.set(at.start, refusal(kind, at, fromOf(t)));
    } else if (!st.sum.sinks.has(bit)) {
      st.sum.sinks.set(bit, { kind, at: { start: at.start, end: at.end } });
      st.changed = true;
    }
  }
}

function refusal(
  kind: SinkKind,
  at: Ref<Span>,
  from: Span | undefined,
): CompileError {
  if (kind === "date") {
    let w = catalogued("W0026", "warnings.externalDate", [], at.start, at.end);
    if (from !== undefined)
      w.notes.push(
        noted("warnings.externalDateFrom", [], from.start, from.end),
      );
    return w;
  }
  let e = catalogued(
    "E0514",
    kind === "sql"
      ? "taint.sql"
      : kind === "shell"
        ? "taint.shell"
        : "taint.html",
    [],
    at.start,
    at.end,
  );
  if (from !== undefined)
    e.notes.push(noted("taint.source", [], from.start, from.end));
  return e;
}

// Whether a std call reads text from a file or the environment.
function isExternalSource(module: string, name: string): boolean {
  if (
    (module === "std:process" || module === "std:Bun" || module === "bun") &&
    (name === "env" || name === "__envEntries" || name === "__envObject")
  )
    return true;
  if (
    module === "std:env" &&
    (name === "loadEnv" ||
      name === "parseDotenv" ||
      name === "dotenvText" ||
      name === "EnvValues.get")
  )
    return true;
  if (
    module === "std:fs" &&
    (name === "readFileSync" ||
      name === "readFileSyncText" ||
      name === "readSync" ||
      name === "FileHandle.readFile" ||
      name === "FileHandle.read")
  )
    return true;
  if (
    module === "std:fs/promises" &&
    (name === "readFile" ||
      name === "readFileText" ||
      name === "FileHandle.readFile" ||
      name === "FileHandle.read")
  )
    return true;
  if (
    (module === "std:Bun" || module === "bun") &&
    (name === "file" ||
      name === "BunFile.text" ||
      name === "BunFile.json" ||
      name === "BunFile.bytes" ||
      name === "BunFile.arrayBuffer")
  )
    return true;
  if (
    (module === "std:readline" || module === "std:stdin") &&
    (name === "readLine" || name === "readline" || name === "readStdin")
  )
    return true;
  return false;
}

// Whether a type is std's Request, or a reference to one.
function isRequest(tables: Ref<Tables>, t: Type): boolean {
  if (typeof t === "string") return false;
  const r = tables.typing.recRef(t);
  if (r.kind === "ref") return isRequest(tables, r.to);
  return r.kind === "class" && r.name === "Request";
}

// Whether a type's values can hold no text: numbers, booleans, literals and unions of them.
function textless(tables: Ref<Tables>, t: Type): boolean {
  if (typeof t === "string") return t !== "string";
  const r = tables.typing.recRef(t);
  if (r.kind === "literal") return true;
  if (r.kind === "ref") return textless(tables, r.to);
  if (r.kind === "brand") return textless(tables, r.base);
  if (r.kind === "union") return r.members.every((m) => textless(tables, m));
  return false;
}

// Whether a type is a Map or a Set, or a reference to one.
function keyed(tables: Ref<Tables>, t: Type | undefined): boolean {
  if (t === undefined || typeof t === "string") return false;
  const r = tables.typing.recRef(t);
  if (r.kind === "ref") return keyed(tables, r.to);
  return r.kind === "map";
}

function stdBody(tables: Ref<Tables>, id: InstanceId): boolean {
  return inStd(
    tables,
    bodyOf(tables.arenas, tables.arenas.instanceOf(id)).start,
  );
}

function inStd(tables: Ref<Tables>, offset: usize): boolean {
  return offset >= STD_BASE || stdModuleAt(tables.files, offset) !== undefined;
}
