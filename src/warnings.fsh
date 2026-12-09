import { bodyOf, type Arenas, type InstanceId, type LocalId, type Instance, type Body } from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { CompileError } from "./diag.fsh";
import { isTrue } from "./flow.fsh";
import { walk, type AnyNode, type NodeSet } from "./nodes.fsh";
import { forEachChild, nodeIdOf } from "./walk.fsh";
import type { Declarator, Expr, ObjectProp, Param, Pattern, Span, Stmt } from "./parser.fsh";
import { stdModuleAt, textAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { isQueryCall } from "./taint.fsh";

// What the compiler reports without failing the build: variables and parameters nothing reads,
// statements control can never reach, calls that block an async function's thread, and database
// queries run once per row of another query.

// Marks every node of a tree a macro made as `generated`, which no warning points into: their
// author can't change them.
export function markGenerated(generated: Mut<Tables["generated"]>, root: AnyNode) {
  walk(root, (n) => {
    const id = nodeIdOf(n);
    if (id >= 0) generated.add({ id: id as usize });
  });
}

// The warnings for a checked program, in source order. `required` says whether a body's parameters
// are a signature's to decide, as an export's, an override's or an interface method's are.
// `declarations` are the `let` statements and parameters that declare a name, as the checker met
// them; every other node an instance's `locals` holds is a use of one. `broken`, `continued` and
// `exhaustive` are the checker's: the targets a `break` leaves, the loops a `continue` repeats and
// the switches whose cases cover what they test.
export function warnings(tables: Ref<Tables>, compiled: Ref<InstanceId[]>, required: (b: Ref<Body>) => boolean, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>): CompileError[] {
  let used = new Set<LocalId>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.locals.ids()) if (!tables.declarations.has(at)) used.add(i.locals.getById(at)!);
    if (i.captures !== undefined) for (const from of i.captures.values()) if (from !== "this") used.add(from);
    if (i.envs !== undefined) for (const e of i.envs.values()) for (const l of e.env) used.add(l);
    if (i.made !== undefined) {
      const lists = [...i.made.values()];
      for (const list of lists) for (const e of list) for (const l of e.env) used.add(l);
    }
  }
  // By where the name is written, since a generic body's instances, and a body checked again,
  // each declare it anew: it is unused only when no declaration of it is used.
  let found = new Map<usize, { name: string; what: string; used: boolean }>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (inStd(tables, b.start) || tables.generated.has(b)) continue;
    for (const [node, lid] of i.locals) {
      if (!tables.declarations.has(node.id)) continue;
      const l = tables.arenas.localOf(lid);
      // A `using` binding holds its value to the end of its scope, which is its use.
      if (l.using === true) continue;
      // A parameter with a default is bound by the body's first statements, under its name.
      const param = l.param || tables.prologues.hasId(node.id);
      if (param && required(b)) continue;
      const at = l.param ? paramPattern(node) : variable(node);
      if (at === undefined || at.kind !== "ident" || tables.generated.has(at) || tables.generated.hasId(node.id) || !warnable(at.name)) continue;
      const what = param ? "parameter" : "variable";
      const seen = found.get(at.start);
      let entry = seen !== undefined ? seen : { name: at.name, what, used: false };
      entry.used = entry.used || used.has(lid);
      found.set(at.start, entry);
    }
  }
  let unreachable = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (!inStd(tables, b.start) && !tables.generated.has(b)) unreachableIn(tables, b.body, i, broken, continued, exhaustive, unreachable);
  }
  let all: CompileError[] = [];
  for (const [start, e] of found) if (!e.used) all.push(new CompileError("W0001", `unused ${e.what} '${e.name}'; if it's intentional, name it '_${e.name}'`, start, start + e.name.length));
  all = all.concat([...unreachable.values()]);
  all = all.concat(blockingCalls(tables, compiled));
  all = all.concat(deprecatedCalls(tables, compiled));
  all = all.concat(queriesInLoops(tables, compiled));
  all.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return all;
}

// A name `_` starts is meant to go unused, as in Rust and TypeScript; one that isn't an
// identifier is a variable the compiler made.
function warnable(name: string): boolean {
  return /^[A-Za-z$][\w$]*$/.test(name) && name !== "this";
}

// The pattern a parameter declares: of the nodes a name is declared by, only a parameter has no kind.
function paramPattern(node: Ref<Expr | Stmt | Param | ObjectProp>): Ref<Pattern> | undefined {
  return "kind" in node ? undefined : node.pattern;
}

// The name a `let` declares. A nested function is a `const` of the arrow it became, spanning the
// whole function, and is no variable.
function variable(s: Ref<Expr | Stmt | Param | ObjectProp>): Ref<Pattern> | undefined {
  if (!("kind" in s) || s.kind !== "let") return undefined;
  const d: Ref<Declarator> = s.declarations[0]!;
  if (d.init !== undefined && d.init.kind === "arrow" && d.init.start === d.target.start) return undefined;
  return d.target;
}

// Reports the first statement after one control never passes, once per such run, in these
// statements and the blocks inside them.
function unreachableIn(tables: Ref<Tables>, stmts: Ref<Stmt[]>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>, out: Mut<Map<usize, CompileError>>) {
  for (let k: usize = 0; k < stmts.length; k++) {
    const s: Ref<Stmt> = stmts[k]!;
    unreachableInBlocks(tables, s, i, broken, continued, exhaustive, out);
    const why = leaves(tables.arenas, s, i, broken, continued, exhaustive);
    if (why === undefined) continue;
    for (let j = k + 1; j < stmts.length; j++) {
      const x: Ref<Stmt> = stmts[j]!;
      if (HOISTED.has(x.kind) || (x.kind === "let" && variable(x) === undefined) || tables.generated.has(x)) continue;
      if (x.start < STD_BASE) out.set(x.start, new CompileError("W0002", `unreachable code after ${why}`, x.start, x.end));
      break;
    }
    return;
  }
}

// Declarations that stand anywhere in their block, as TypeScript's hoisting allows.
const HOISTED = new Set(["empty", "function", "typeAlias", "interface", "class", "enum", "declare"]);

// What leaves a statement for good: a jump, a call typed `never`, or a compound statement every
// path of which leaves, as `alwaysReturns` in flow.fsh decides but with `break` and `continue`
// leaving too, since neither falls through to the next statement. A `break` of the statement
// itself, as of a loop or a labeled block, lets control reach what follows.
function leaves(arenas: Ref<Arenas>, s: Ref<Stmt>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>): string | undefined {
  switch (s.kind) {
    case "return":
    case "throw":
    case "break":
    case "continue":
      return `'${s.kind}'`;
    case "expr": {
      if (s.expr.kind !== "call") return undefined;
      const t = i.types.get(s.expr);
      const callee = arenas.instanceOf(i.calls.get(s.expr));
      const returns = t !== undefined ? t : callee !== undefined ? callee.returns : undefined;
      return returns === "never" ? "a call that never returns" : undefined;
    }
    case "if":
      if (s.else === undefined) return undefined;
      return listLeaves(arenas, s.then, i, broken, continued, exhaustive) !== undefined && listLeaves(arenas, s.else, i, broken, continued, exhaustive) !== undefined ? "an 'if' whose branches all leave" : undefined;
    case "block":
    case "unsafe":
      return listLeaves(arenas, s.body, i, broken, continued, exhaustive);
    case "labeled":
      return broken.has(s) ? undefined : leaves(arenas, s.body, i, broken, continued, exhaustive);
    case "try": {
      const block = listLeaves(arenas, s.block, i, broken, continued, exhaustive) !== undefined && (s.handler === undefined || listLeaves(arenas, s.handler, i, broken, continued, exhaustive) !== undefined);
      return block || (s.finalizer !== undefined && listLeaves(arenas, s.finalizer, i, broken, continued, exhaustive) !== undefined) ? "a 'try' every path of which leaves" : undefined;
    }
    case "while":
      return isTrue(s.cond) && !broken.has(s) ? LOOP : undefined;
    case "for":
      return (s.test === undefined || isTrue(s.test)) && !broken.has(s) ? LOOP : undefined;
    case "doWhile":
      // A `continue` skips the rest of the body to test the condition.
      return !broken.has(s) && (isTrue(s.cond) || (listLeaves(arenas, s.body, i, broken, continued, exhaustive) !== undefined && !continued.has(s))) ? LOOP : undefined;
    case "switch":
      // Every case falls through to the last body, so it decides, provided some case runs.
      if (s.cases.length === 0 || broken.has(s) || !(s.cases.some((c) => c.test === undefined) || exhaustive.has(s))) return undefined;
      return listLeaves(arenas, s.cases[s.cases.length - 1]!.body, i, broken, continued, exhaustive) !== undefined ? "a 'switch' whose cases all leave" : undefined;
    default:
      return undefined;
  }
}

const LOOP = "a loop nothing breaks out of";

// What leaves the first statement of these that leaves, after which the rest can't run.
function listLeaves(arenas: Ref<Arenas>, stmts: Ref<Stmt[]>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>): string | undefined {
  for (const s of stmts) {
    const why = leaves(arenas, s, i, broken, continued, exhaustive);
    if (why !== undefined) return why;
  }
  return undefined;
}

// Reports unreachable code in the statement lists directly inside a statement.
function unreachableInBlocks(tables: Ref<Tables>, s: Ref<Stmt>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>, out: Mut<Map<usize, CompileError>>): void {
  switch (s.kind) {
    case "if":
      unreachableIn(tables, s.then, i, broken, continued, exhaustive, out);
      if (s.else !== undefined) unreachableIn(tables, s.else, i, broken, continued, exhaustive, out);
      return;
    case "block":
    case "unsafe":
    case "comptime":
    case "while":
    case "doWhile":
    case "for":
    case "forOf":
    case "forIn":
      unreachableIn(tables, s.body, i, broken, continued, exhaustive, out);
      return;
    case "labeled":
      unreachableInBlocks(tables, s.body, i, broken, continued, exhaustive, out);
      return;
    case "try":
      unreachableIn(tables, s.block, i, broken, continued, exhaustive, out);
      if (s.handler !== undefined) unreachableIn(tables, s.handler, i, broken, continued, exhaustive, out);
      if (s.finalizer !== undefined) unreachableIn(tables, s.finalizer, i, broken, continued, exhaustive, out);
      return;
    case "switch":
      for (const c of s.cases) unreachableIn(tables, c.body, i, broken, continued, exhaustive, out);
      return;
    default:
      return;
  }
}

// Each call a user's async function or async arrow makes that blocks the thread it runs on, by
// where the call is written: of a function `@blocking` marks, or of sync functions that reach one.
// An async `main`'s own calls of a marked function are left out.
function blockingCalls(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): CompileError[] {
  // Each instance's chain of calls to a blocking function; empty for none, and while being found.
  let chains = new Map<InstanceId, string[]>();
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
    if (b.async !== true || inStd(tables, b.start) || tables.generated.has(b) || tables.blockingTasks.has(b.start)) continue;
    // A program's async `main` blocks nothing else by calling a blocking function itself, as it
    // starts before any other task; what it calls that blocks still warns.
    const entry = b.name === "main" && b.closure === undefined && b.owner === undefined;
    blockingIn(tables, id, entry, chains, out);
  }
  return [...out.values()];
}

// The blocking calls an async body makes, and those of the sync closures written in it.
function blockingIn(tables: Ref<Tables>, id: InstanceId, entry: boolean, chains: Mut<Map<InstanceId, string[]>>, out: Mut<Map<usize, CompileError>>): void {
  const i = tables.arenas.instanceOf(id);
  for (const at of i.calls.ids()) {
    const callee = i.calls.getById(at)!;
    // A closure written here is looked into on its own, at its calls.
    const c = bodyOf(tables.arenas, tables.arenas.instanceOf(callee)).closure;
    if (c !== undefined && c.parent === id) continue;
    let chain = chainOf(tables, callee, chains);
    const span = i.calls.spanById(at);
    if (chain.length === 0 || (entry && chain.length === 1) || span === undefined || inStd(tables, span.start) || tables.generated.hasId(at)) continue;
    // Named as written: std may run a call by another name, as `readFileSync(p, "utf8")` runs
    // `readFileSyncText`.
    const written = /^[\w$.]+(?=\s*(<.*>)?\s*\()/.exec(textAt(tables.files, span));
    if (written !== null) chain[0] = written[0];
    out.set(span.start, new CompileError("W0004", blockingMessage(chain), span.start, span.end));
  }
  for (const c of inlineClosures(tables, id)) blockingIn(tables, c, entry, chains, out);
}

// The calls by which running an instance reaches a blocking function, from its own name to that
// function's. Empty when it reaches none, and for an async function or a generator, whose call
// only makes a future or a generator.
function chainOf(tables: Ref<Tables>, id: InstanceId, chains: Mut<Map<InstanceId, string[]>>): string[] {
  const known = chains.get(id);
  if (known !== undefined) return [...known];
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
  if (b.blocking === true) {
    chains.set(id, [b.name]);
    return [b.name];
  }
  chains.set(id, []);
  if (b.async === true || b.generator === true || tables.blockingTasks.has(b.start)) return [];
  // std marks what of its own blocks: a sync std function that isn't marked, like 'Bun.spawn'
  // looking a command up on PATH, blocks only as briefly as any call does. Its overload
  // signatures, lowered to functions named with a space, are looked through to the implementation.
  if (inStd(tables, b.start) && !b.name.includes(" ")) return [];
  const i = tables.arenas.instanceOf(id);
  let found: string[] = [];
  for (const at of i.calls.ids()) {
    if (found.length === 0) found = chainOf(tables, i.calls.getById(at)!, chains);
  }
  for (const c of inlineClosures(tables, id)) {
    if (found.length === 0) found = chainOf(tables, c, chains);
  }
  // A closure is named for the function it is written in, which the chain already names, and an
  // overload signature lowered to a function of its own, by a name with a space, for its
  // implementation.
  if (found.length > 0 && b.closure === undefined && !b.name.includes(" ")) found.unshift(b.name);
  chains.set(id, [...found]);
  return found;
}

// The sync closures written directly in a body, which run on its thread unless `spawnBlocking`
// runs them.
function inlineClosures(tables: Ref<Tables>, id: InstanceId): InstanceId[] {
  let out: InstanceId[] = [];
  const i = tables.arenas.instanceOf(id);
  if (i.inner === undefined) return out;
  for (const c of i.inner) {
    const x = tables.arenas.instanceOf(c);
    const b = bodyOf(tables.arenas, x);
    if (x.retired === true || b.closure === undefined || b.closure.parent !== id) continue;
    if (b.async !== true && b.generator !== true && !tables.blockingTasks.has(b.start)) out.push(c);
  }
  return out;
}

// Each call, `new`, accessor read and setter write of a function, method, constructor or accessor
// a JSDoc `@deprecated` tag marks, by where it is written, outside std and what macros made.
function deprecatedCalls(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.calls.ids()) {
      const span = i.calls.spanById(at);
      if (span !== undefined && !tables.generated.hasId(at)) deprecatedUse(tables, i.calls.getById(at)!, span, out);
    }
    for (const [e, callee] of i.setters) {
      const written: Ref<Expr> = e;
      if (!tables.generated.has(written)) deprecatedUse(tables, callee, { start: written.start, end: written.end }, out);
    }
  }
  return [...out.values()];
}

function deprecatedUse(tables: Ref<Tables>, callee: InstanceId, at: Span, out: Mut<Map<usize, CompileError>>): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
  if (b.deprecated === undefined || inStd(tables, at.start)) return;
  const { name, note } = b.deprecated;
  const message = `'${name}' is deprecated${note !== "" ? `: ${note}` : ""}`;
  out.set(at.start, new CompileError("W0006", message, at.start, at.end, { message: `'${name}' is marked deprecated here`, start: b.start, end: b.end }));
}

// Whether an offset is in std: its prelude, or one of its modules.
function inStd(tables: Ref<Tables>, offset: usize): boolean {
  return offset >= STD_BASE || stdModuleAt(tables.files, offset) !== undefined;
}

function blockingMessage(chain: Ref<string[]>): string {
  const called = chain[0]!;
  const fix = "call it inside 'spawnBlocking(() => ...)' to run it on the blocking pool";
  if (chain.length === 1) return `'${called}' blocks the thread this async function runs on; ${fix}`;
  return `'${called}' blocks the thread this async function runs on, by calling '${chain[chain.length - 1]!}' (${chain.join(" -> ")}); ${fix}`;
}

// Each database query a function makes inside a loop over the rows of another query, by where it
// is written: an N+1 pattern, one round trip per row where one query could fetch them all. A loop
// is a `for...of` over query results, a counting `for` whose test reads them, or a callback given
// to one of their array methods. A query a function called from the loop makes isn't followed.
function queriesInLoops(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): CompileError[] {
  let queries = new Set<InstanceId>();
  for (const id of compiled) if (isQueryCall(tables, id)) queries.add(id);
  if (queries.size === 0) return [];
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (i.retired === true || inStd(tables, b.start) || tables.generated.has(b)) continue;
    let made: Span[] = [];
    queriesIn(tables, queries, id, b.start, b.end, made);
    if (made.length === 0) continue;
    const rows = rowLocals(tables, id, made);
    loopsIn(tables, id, made, rows, { of: "stmts", node: b.body }, out);
  }
  return [...out.values()];
}

// Array methods that call their callback once per element.
const EACH = new Set(["forEach", "map", "flatMap", "filter", "reduce", "some", "every", "find", "findIndex"]);

// Finds the loops over query results under `n`; `made` are the queries the instance makes.
function loopsIn(tables: Ref<Tables>, id: InstanceId, made: Ref<Span[]>, rows: Ref<Set<LocalId>>, n: AnyNode, out: Mut<Map<usize, CompileError>>): void {
  if (n.of === "expr") {
    const e = n.node;
    // A closure is looked into as an instance of its own.
    if (e.kind === "arrow" || e.kind === "function" || e.kind === "class") return;
    if (e.kind === "call" && e.callee.kind === "member" && EACH.has(e.callee.name) && e.args.length > 0 && fromRows(tables, id, made, rows, e.callee.object)) perRow(made, e.callee.object, e.args[0]!.start, e.end, out);
  } else if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function" || s.kind === "class") return;
    if (s.kind === "forOf" && fromRows(tables, id, made, rows, s.right)) perRow(made, s.right, s.right.end, s.end, out);
    if (s.kind === "for" && s.test !== undefined && fromRows(tables, id, made, rows, s.test)) perRow(made, s.test, s.test.end, s.end, out);
  }
  forEachChild(n, (c) => loopsIn(tables, id, made, rows, c, out));
}

// Warns at each query made between `start` and `end`, which runs once per row of `over`.
function perRow(made: Ref<Span[]>, over: Ref<Expr>, start: usize, end: usize, out: Mut<Map<usize, CompileError>>): void {
  for (const at of made) {
    if (at.start < start || at.end > end || out.has(at.start)) continue;
    const message = "a database query inside a loop over query results runs once per row, an N+1 query; fetch the rows together with a join or one query with 'IN (...)', or batch the lookups with a DataLoader";
    out.set(at.start, new CompileError("W0020", message, at.start, at.end, { message: "the loop goes over the results of this query", start: over.start, end: over.end }));
  }
}

// The query calls written between `start` and `end` in an instance, and in the closures written there.
function queriesIn(tables: Ref<Tables>, queries: Ref<Set<InstanceId>>, id: InstanceId, start: usize, end: usize, found: Mut<Span[]>): void {
  const i = tables.arenas.instanceOf(id);
  for (const at of i.calls.ids()) {
    if (!queries.has(i.calls.getById(at)!) || tables.generated.hasId(at)) continue;
    const span = i.calls.spanById(at);
    if (span !== undefined && span.start >= start && span.end <= end) found.push(span);
  }
  if (i.inner === undefined) return;
  for (const c of i.inner) {
    const x = tables.arenas.instanceOf(c);
    const b = bodyOf(tables.arenas, x);
    if (x.retired !== true && b.closure !== undefined && b.closure.parent === id && b.start >= start && b.end <= end) queriesIn(tables, queries, c, b.start, b.end, found);
  }
}

// The locals a `let` binds to query results, or to values read from them, as `rows.filter(...)`.
function rowLocals(tables: Ref<Tables>, id: InstanceId, made: Ref<Span[]>): Set<LocalId> {
  const i = tables.arenas.instanceOf(id);
  let rows = new Set<LocalId>();
  let grew = true;
  while (grew) {
    grew = false;
    for (const [node, lid] of i.locals) {
      if (!rows.has(lid) && letFromRows(tables, id, made, rows, node)) {
        rows.add(lid);
        grew = true;
      }
    }
  }
  return rows;
}

// Whether an expression gives query results: it makes a query, or reads a local holding them.
function fromRows(tables: Ref<Tables>, id: InstanceId, made: Ref<Span[]>, rows: Ref<Set<LocalId>>, e: Ref<Expr>): boolean {
  if (e.kind === "binary") return fromRows(tables, id, made, rows, e.left) || fromRows(tables, id, made, rows, e.right);
  if (made.some((q) => q.start >= e.start && q.end <= e.end)) return true;
  const local = rootLocal(tables.arenas.instanceOf(id), e);
  return local !== undefined && rows.has(local);
}

// Whether a node is a `let` initialized with query results.
function letFromRows(tables: Ref<Tables>, id: InstanceId, made: Ref<Span[]>, rows: Ref<Set<LocalId>>, s: Ref<Expr | Stmt | Param | ObjectProp>): boolean {
  if (!("kind" in s) || s.kind !== "let") return false;
  const d: Ref<Declarator> = s.declarations[0]!;
  return d.init !== undefined && fromRows(tables, id, made, rows, d.init);
}

// The local a chain of awaits, member reads, indexes and method calls starts from.
function rootLocal(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  if (e.kind === "unary" && e.op === "await") return rootLocal(i, e.operand);
  if (e.kind === "nonNull" || e.kind === "as" || e.kind === "satisfies") return rootLocal(i, e.expr);
  if (e.kind === "member" || e.kind === "index") return rootLocal(i, e.object);
  if (e.kind === "call" && e.callee.kind === "member") return rootLocal(i, e.callee.object);
  return e.kind === "ident" ? i.locals.get(e) : undefined;
}
