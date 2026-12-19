import {
  bodyOf,
  statementsOf,
  type Body,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Expr, Pattern, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// Cancel safety: a future is cancelled by being dropped at the await it waits on, so state that
// outlives it, written before an await and again after, can be left with only the first write.
// The rule found nothing but real hazards over the repository's own async code: a write after the
// await that uses a value the await gave consumes it rather than completing the earlier write, and
// a branch that leaves its block takes its writes with it.

// The methods of std's collections and atomics that change their receiver.
const CHANGES = [
  "push",
  "pop",
  "shift",
  "unshift",
  "splice",
  "sort",
  "reverse",
  "fill",
  "copyWithin",
  "set",
  "delete",
  "clear",
  "add",
  "sub",
  "store",
  "exchange",
  "compareExchange",
  "and",
  "or",
  "xor",
  "max",
  "min",
  "insert",
  "remove",
  "update",
];

// What one async body does in order: an await, or a write through a root, `uses` when it reads a
// value an await gave.
type Event =
  { kind: "await"; at: Expr } | { kind: "write"; root: string; uses: boolean };

export function cancelHazards(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      b.async !== true ||
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined ||
      tables.generated.has(b)
    )
      continue;
    const roots = rootsOf(tables, i, b);
    if (roots.size === 0 && !thisOutlives(b)) continue;
    let w: Walk = { roots, self: thisOutlives(b), awaited: [], found: [] };
    for (const s of statementsOf(tables.arenas, i))
      events(i, w, { of: "stmt", node: s });
    for (const e of hazards(w.found))
      if (!tables.generated.has(e.at))
        out.set(e.at.start, warning(e.at, e.root));
  }
  return [...out.values()];
}

// A method's `this` outlives the future unless the method takes it over.
function thisOutlives(b: Ref<Body>): boolean {
  return b.self !== undefined && !b.self.constructor && b.self.owned !== true;
}

// The parameters whose values outlive the future: borrowed ones and shared ones. An owned one
// dies with it.
function rootsOf(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  b: Ref<Body>,
): Map<LocalId, string> {
  let out = new Map<LocalId, string>();
  for (const p of b.params) {
    if (p.pattern.kind !== "ident") continue;
    const lid = i.locals.get(p);
    if (lid === undefined) continue;
    const t = tables.arenas.localOf(lid).type;
    if (typeof t === "string") continue;
    const kind = tables.typing.rec(t).kind;
    if (kind === "ref" || kind === "shared") out.set(lid, p.pattern.name);
  }
  return out;
}

// Each await after which a root is written again, having been written before it on the way there,
// with no write since that consumed what an await gave.
function hazards(events: Ref<Event[]>): { at: Expr; root: string }[] {
  let out: { at: Expr; root: string }[] = [];
  let roots: string[] = [];
  for (const e of events)
    if (e.kind === "write" && !roots.includes(e.root)) roots.push(e.root);
  for (const root of roots) {
    let written = false;
    let pending: Expr | undefined = undefined;
    for (const e of events) {
      if (e.kind === "await") {
        if (written && pending === undefined) pending = e.at.clone();
        continue;
      }
      if (e.root !== root) continue;
      if (pending !== undefined) {
        if (!e.uses) out.push({ at: pending!, root });
        break;
      }
      written = true;
    }
  }
  return out;
}

function warning(at: Ref<Expr>, root: string): CompileError {
  return catalogued("W0012", "warnings.cancelHazard", [root], at.start, at.end);
}

// What a walk of one body has seen: the roots, names bound from an await, and the events so far.
type Walk = {
  roots: Map<LocalId, string>;
  self: boolean;
  awaited: string[];
  found: Event[];
};

// The events under `n`, in the order they happen; a nested function's are its own.
function events(i: Ref<Instance>, w: Mut<Walk>, n: AnyNode): void {
  if (
    n.of === "expr" &&
    (n.node.kind === "function" || n.node.kind === "arrow")
  )
    return;
  if (
    n.of === "stmt" &&
    (n.node.kind === "function" || n.node.kind === "class")
  )
    return;
  if (n.of === "classNode") return;
  if (n.of === "stmt" && n.node.kind === "if") {
    const s = n.node;
    events(i, w, { of: "expr", node: s.cond });
    branch(i, w, s.then);
    if (s.else !== undefined) branch(i, w, s.else!);
    return;
  }
  if (n.of === "stmt" && n.node.kind === "let") {
    for (const d of n.node.declarations)
      if (d.init !== undefined && uses(w, { of: "expr", node: d.init! }))
        bind(w, d.target);
  }
  if (
    n.of === "stmt" &&
    n.node.kind === "forOf" &&
    uses(w, { of: "expr", node: n.node.right }) &&
    n.node.left.kind === "let"
  ) {
    for (const d of n.node.left.declarations) bind(w, d.target);
  }
  forEachChild(n.clone(), (c) => events(i, w, c));
  if (n.of === "stmt" && n.node.kind === "forOf" && n.node.await)
    w.found.push({ kind: "await", at: n.node.right.clone() });
  if (n.of !== "expr") return;
  const e = n.node;
  if (e.kind === "unary" && e.op === "await") {
    w.found.push({ kind: "await", at: e.clone() });
    return;
  }
  if (
    e.kind === "assign" &&
    e.target.kind === "ident" &&
    uses(w, { of: "expr", node: e.value })
  )
    w.awaited.push(e.target.name);
  let root: string | undefined = undefined;
  if (
    e.kind === "assign" &&
    (e.target.kind === "member" || e.target.kind === "index")
  )
    root = rootOf(i, w, e.target);
  else if (
    e.kind === "update" &&
    (e.operand.kind === "member" || e.operand.kind === "index")
  )
    root = rootOf(i, w, e.operand);
  else if (
    e.kind === "call" &&
    e.callee.kind === "member" &&
    CHANGES.includes(e.callee.name)
  )
    root = rootOf(i, w, e.callee.object);
  if (root !== undefined)
    w.found.push({ kind: "write", root: root!, uses: uses(w, n.clone()) });
}

// A branch's events, unless it leaves its block: then nothing after the `if` follows them.
function branch(i: Ref<Instance>, w: Mut<Walk>, list: Ref<Stmt[]>): void {
  let inner: Walk = {
    roots: w.roots.clone(),
    self: w.self,
    awaited: [...w.awaited],
    found: [],
  };
  for (const s of list) events(i, inner, { of: "stmt", node: s });
  for (const name of inner.awaited)
    if (!w.awaited.includes(name)) w.awaited.push(name);
  if (leaves(list)) return;
  for (const e of inner.found) w.found.push(e.clone());
}

function bind(w: Mut<Walk>, p: Ref<Pattern>): void {
  if (p.kind === "ident") w.awaited.push(p.name);
}

// Whether `n` reads a name bound from an await, or awaits itself.
function uses(w: Ref<Walk>, n: AnyNode): boolean {
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident" && w.awaited.includes(e.name)) return true;
    if (e.kind === "unary" && e.op === "await") return true;
    if (e.kind === "function" || e.kind === "arrow") return false;
  }
  let hit = false;
  forEachChild(n.clone(), (c) => {
    if (!hit && uses(w, c)) hit = true;
  });
  return hit;
}

// The root a place is reached through, if it outlives the future.
function rootOf(
  i: Ref<Instance>,
  w: Ref<Walk>,
  e: Ref<Expr>,
): string | undefined {
  switch (e.kind) {
    case "this":
      return w.self ? "this" : undefined;
    case "ident": {
      const lid = i.locals.get(e);
      return lid !== undefined ? w.roots.get(lid) : undefined;
    }
    case "member":
      return rootOf(i, w, e.object);
    case "index":
      return rootOf(i, w, e.object);
    case "nonNull":
      return rootOf(i, w, e.expr);
    default:
      return undefined;
  }
}

function leaves(list: Ref<Stmt[]>): boolean {
  if (list.length === 0) return false;
  const k = list[list.length - 1]!.kind;
  return k === "return" || k === "throw" || k === "continue" || k === "break";
}
