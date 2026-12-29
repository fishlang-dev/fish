import {
  bodyOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Declarator, Expr, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// `let p = m.get(k)` copies the value out of its Map, where TypeScript gives the one the Map holds.
// Changing the copy is fine when it is then read or put back; when a body does nothing with it but
// change it, every change is lost.

// The copies a body made, each with where its name is written, and those something reads.
type Pass = {
  copies: Map<LocalId, { name: string; start: usize; end: usize }>;
  changed: Set<LocalId>;
  read: Set<LocalId>;
};

export function lostCopies(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let captured = new Set<LocalId>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    if (i.captures !== undefined)
      for (const from of i.captures.values())
        if (from !== "this") captured.add(from);
    if (i.envs !== undefined)
      for (const e of i.envs.values()) for (const l of e.env) captured.add(l);
    if (i.made !== undefined) {
      const lists = [...i.made.values()];
      for (const list of lists)
        for (const e of list) for (const l of e.env) captured.add(l);
    }
  }
  let found = new Map<usize, { name: string; end: usize; lost: boolean }>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined ||
      tables.generated.has(b)
    )
      continue;
    let p: Pass = { copies: new Map(), changed: new Set(), read: new Set() };
    visit(tables, i, p, { of: "stmts", node: statementsOf(tables.arenas, i) });
    for (const [local, at] of p.copies) {
      const lost =
        p.changed.has(local) && !p.read.has(local) && !captured.has(local);
      const before = found.get(at.start);
      found.set(at.start, {
        name: at.name,
        end: at.end,
        lost: lost && (before === undefined || before.lost),
      });
    }
  }
  let out: CompileError[] = [];
  for (const [start, c] of found)
    if (c.lost)
      out.push(
        catalogued("W0018", "warnings.lostCopy", [c.name], start, c.end),
      );
  return out;
}

function visit(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Mut<Pass>,
  n: AnyNode,
): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "let" && s.declarations.length === 1)
      declared(tables, i, p, s, s.declarations[0]!);
    if (s.kind === "expr") {
      const root = changes(i, s.expr);
      if (root !== undefined) {
        p.changed.add(root);
        // What it is changed to may read other copies, and an index or an argument may too.
        others(tables, i, p, { of: "expr", node: s.expr }, root);
        return;
      }
    }
  }
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") {
      const local = i.locals.get(e);
      if (local !== undefined) p.read.add(local);
      return;
    }
    // A test for whether the Map held anything doesn't read what it held.
    if (e.kind === "binary" && (nothing(e.left) || nothing(e.right))) {
      if (e.left.kind === "ident" && e.right.kind === "ident") return;
      if (e.left.kind === "ident" && nothing(e.right)) return;
      if (e.right.kind === "ident" && nothing(e.left)) return;
    }
  }
  forEachChild(n, (c) => visit(tables, i, p, c));
}

// Visits what a change to `root` reads besides `root` itself.
function others(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Mut<Pass>,
  n: AnyNode,
  root: LocalId,
): void {
  if (
    n.of === "expr" &&
    n.node.kind === "ident" &&
    i.locals.get(n.node) === root
  )
    return;
  if (n.of === "expr" && n.node.kind !== "ident") {
    forEachChild(n, (c) => others(tables, i, p, c, root));
    return;
  }
  visit(tables, i, p, n);
}

// Notes a `let` of one name given a Map's `get`, whose value isn't simply copied.
function declared(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Mut<Pass>,
  s: Ref<Stmt>,
  d: Ref<Declarator>,
): void {
  if (d.target.kind !== "ident" || d.init === undefined) return;
  const from: Ref<Expr> = given(d.init);
  if (
    from.kind !== "call" ||
    from.callee.kind !== "member" ||
    from.callee.name !== "get"
  )
    return;
  const object = i.types.get(from.callee.object);
  if (object === undefined || typeof object === "string") return;
  const r = tables.typing.rec(object);
  const map = r.kind === "ref" ? tables.typing.recOf(r.to) : r;
  if (map?.kind !== "map" || tables.typing.isCopy(map.value)) return;
  const local = i.locals.get(s);
  if (local !== undefined)
    p.copies.set(local, {
      name: d.target.name,
      start: d.target.start,
      end: d.target.end,
    });
}

// The variable a statement does nothing but change part of: an assignment to a field or element
// of it, `++` on one, or a built-in collection's method that changes one.
function changes(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  if (e.kind === "assign") return partOf(i, e.target);
  if (e.kind === "update") return partOf(i, e.operand);
  if (
    e.kind === "call" &&
    e.callee.kind === "member" &&
    i.calls.get(e) === undefined &&
    CHANGING.has(e.callee.name)
  )
    return rootOf(i, e.callee.object);
  return undefined;
}

const CHANGING = new Set([
  "push",
  "pop",
  "shift",
  "unshift",
  "splice",
  "sort",
  "reverse",
  "fill",
  "set",
  "add",
  "delete",
  "clear",
]);

function partOf(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  return e.kind === "member" || e.kind === "index"
    ? rootOf(i, e.object)
    : undefined;
}

function rootOf(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  if (e.kind === "ident") return i.locals.get(e);
  if (e.kind === "member" || e.kind === "index") return rootOf(i, e.object);
  if (e.kind === "nonNull") return rootOf(i, e.expr);
  return undefined;
}

function given(e: Ref<Expr>): Ref<Expr> {
  return e.kind === "nonNull" ? given(e.expr) : e;
}

function nothing(e: Ref<Expr>): boolean {
  return e.kind === "null" || (e.kind === "ident" && e.name === "undefined");
}
