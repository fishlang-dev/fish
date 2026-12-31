import {
  bodyOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import {
  catalogued,
  withFixes,
  type CompileError,
  type Fix,
} from "./diag.fsh";
import type { Declarator, Expr, Stmt } from "./parser.fsh";
import { stdModuleAt, textAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import type { Type } from "./typing.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// A promise-producing call stored in a local and awaited only after another promise-producing
// call is made or other work is awaited. In JavaScript both calls run at once, whereas Fish
// futures are lazy and run one after the other unless wrapped in `Promise.all` or started with
// `spawn`.

type Pending = {
  name: string;
  start: usize;
  end: usize;
  intervened: boolean;
};

type Found = {
  name: string;
  end: usize;
  fix: Fix | undefined;
};

export function sequentialPromises(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let found = new Map<usize, Found>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      i.retired === true ||
      b.async !== true ||
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined ||
      tables.generated.has(b)
    )
      continue;
    let pending = new Map<LocalId, Pending>();
    visit(
      tables,
      i,
      pending,
      found,
      { of: "stmts", node: statementsOf(tables.arenas, i) },
    );
  }
  let out: CompileError[] = [];
  for (const [start, entry] of found) {
    let w = catalogued(
      "W0028",
      "warnings.sequentialPromise",
      [entry.name],
      start,
      entry.end,
    );
    if (entry.fix !== undefined) w = withFixes(w, [entry.fix!.clone()]);
    out.push(w);
  }
  return out;
}

function isLazyPromise(tables: Ref<Tables>, t: Type | undefined): boolean {
  if (t === undefined || typeof t === "string") return false;
  const r = tables.typing.recRef(t);
  if (r.kind === "future") return true;
  if (r.kind === "dyn") return tables.typing.promiseElement(r.of) !== undefined;
  if (r.kind === "interface")
    return tables.typing.promiseElement(t) !== undefined;
  return false;
}

function isPromiseCall(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
  lid: LocalId | undefined,
): boolean {
  if (e.kind !== "call") return false;
  const t =
    i.types.get(e) ??
    (lid !== undefined ? tables.arenas.localOf(lid).type : undefined);
  return isLazyPromise(tables, t);
}

function unwrapExpr(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "nonNull" || e.kind === "unsafe" || e.kind === "comptime")
    return unwrapExpr(e.expr);
  return e;
}

function markIntervened(pending: Mut<Map<LocalId, Pending>>): void {
  let keys: LocalId[] = [];
  for (const k of pending.keys()) keys.push(k);
  for (const k of keys) {
    const p = pending.get(k)!;
    if (!p.intervened)
      pending.set(k, {
        name: p.name,
        start: p.start,
        end: p.end,
        intervened: true,
      });
  }
}

function clonePending(
  pending: Ref<Map<LocalId, Pending>>,
): Map<LocalId, Pending> {
  let copy = new Map<LocalId, Pending>();
  for (const [k, v] of pending)
    copy.set(k, {
      name: v.name,
      start: v.start,
      end: v.end,
      intervened: v.intervened,
    });
  return copy;
}

function recordFound(
  tables: Ref<Tables>,
  found: Mut<Map<usize, Found>>,
  p: Ref<Pending>,
): void {
  if (found.has(p.start)) return;
  const callText = textAt(tables.files, { start: p.start, end: p.end });
  const fix: Fix | undefined =
    callText !== ""
      ? {
          message: "start the call with 'spawn(...)'",
          kind: "spawn",
          edits: [{ start: p.start, end: p.end, text: `spawn(${callText})` }],
        }
      : undefined;
  found.set(p.start, { name: p.name, end: p.end, fix });
}

function visitCallChildren(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  pending: Mut<Map<LocalId, Pending>>,
  found: Mut<Map<usize, Found>>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
): void {
  visit(tables, i, pending, found, { of: "expr", node: e.callee });
  for (const a of e.args)
    visit(tables, i, pending, found, { of: "expr", node: a });
}

function visit(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  pending: Mut<Map<LocalId, Pending>>,
  found: Mut<Map<usize, Found>>,
  n: AnyNode,
): void {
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

  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "if") {
      visit(tables, i, pending, found, { of: "expr", node: s.cond });
      let thenPending = clonePending(pending);
      let elsePending = clonePending(pending);
      visit(tables, i, thenPending, found, { of: "stmts", node: s.then });
      if (s.else !== undefined)
        visit(tables, i, elsePending, found, { of: "stmts", node: s.else! });
      let keys: LocalId[] = [];
      for (const k of pending.keys()) keys.push(k);
      for (const k of keys) {
        const t = thenPending.get(k);
        const e = elsePending.get(k);
        if (t === undefined && e === undefined) pending.delete(k);
        else if (
          (t !== undefined && t.intervened) ||
          (e !== undefined && e.intervened)
        ) {
          const orig = pending.get(k)!;
          pending.set(k, {
            name: orig.name,
            start: orig.start,
            end: orig.end,
            intervened: true,
          });
        }
      }
      return;
    }
    if (s.kind === "let") {
      if (s.declarations.length === 1) {
        const d: Ref<Declarator> = s.declarations[0]!;
        if (d.init !== undefined) {
          const init: Ref<Expr> = d.init!;
          const lid = i.locals.get(s);
          if (
            d.target.kind === "ident" &&
            init.kind === "call" &&
            isPromiseCall(tables, i, init, lid)
          ) {
            visitCallChildren(tables, i, pending, found, init);
            markIntervened(pending);
            if (
              lid !== undefined &&
              !tables.generated.has(s) &&
              !tables.generated.has(init) &&
              init.start < STD_BASE
            ) {
              pending.set(lid, {
                name: d.target.name,
                start: init.start,
                end: init.end,
                intervened: false,
              });
            }
            return;
          }
          visit(tables, i, pending, found, { of: "expr", node: init });
        }
        return;
      }
      for (const d of s.declarations)
        if (d.init !== undefined)
          visit(tables, i, pending, found, { of: "expr", node: d.init! });
      return;
    }
    if (s.kind === "forOf") {
      visit(tables, i, pending, found, { of: "expr", node: s.right });
      if (s.await) markIntervened(pending);
      visit(tables, i, pending, found, { of: "stmts", node: s.body });
      return;
    }
  }

  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "unary" && e.op === "await") {
      const inner = unwrapExpr(e.operand);
      if (inner.kind === "ident") {
        const lid = i.locals.get(inner);
        if (lid !== undefined && pending.has(lid)) {
          const p = pending.get(lid)!;
          if (p.intervened) recordFound(tables, found, p);
          pending.delete(lid);
          markIntervened(pending);
          return;
        }
      }
      visit(tables, i, pending, found, { of: "expr", node: e.operand });
      markIntervened(pending);
      return;
    }
    if (e.kind === "call") {
      visitCallChildren(tables, i, pending, found, e);
      if (isLazyPromise(tables, i.types.get(e))) markIntervened(pending);
      return;
    }
    if (e.kind === "assign") {
      if (e.target.kind === "ident") {
        const lid = i.locals.get(e.target);
        if (lid !== undefined) pending.delete(lid);
        if (e.value.kind === "call" && isPromiseCall(tables, i, e.value, lid)) {
          visitCallChildren(tables, i, pending, found, e.value);
          markIntervened(pending);
          if (
            lid !== undefined &&
            !tables.generated.has(e.value) &&
            e.value.start < STD_BASE
          ) {
            pending.set(lid, {
              name: e.target.name,
              start: e.value.start,
              end: e.value.end,
              intervened: false,
            });
          }
          return;
        }
        visit(tables, i, pending, found, { of: "expr", node: e.value });
        return;
      }
    }
    if (e.kind === "ident") {
      const lid = i.locals.get(e);
      if (lid !== undefined) pending.delete(lid);
      return;
    }
  }

  forEachChild(n, (c) => visit(tables, i, pending, found, c));
}
