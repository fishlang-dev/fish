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
  shown,
  withFixes,
  written,
  type CompileError,
  type Fix,
} from "./diag.fsh";
import { isConcrete } from "./generics.fsh";
import type { Declarator, Expr, Stmt } from "./parser.fsh";
import { partsOf } from "./places.fsh";
import { stdModuleAt } from "./program.fsh";
import { rustClassOf } from "./rust.fsh";
import { byteSize } from "./sizes.fsh";
import { STD_BASE } from "./std.fsh";
import { isLock, TypeSet, type Type, type Typing } from "./typing.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// A `const` or `let` binding initialized from a non-Copy value read through a reference
// (`Ref<T>` or `Mut<T>`) implicitly deep-copies the value unless the binding is annotated
// with `Ref<T>` or `.clone()` is called explicitly. Small plain-data structs without heap
// ownership (at or under one cache line) stay quiet.

const DEEP_COPY_BYTES: usize = 64;

type Candidate = {
  local: LocalId;
  name: string;
  start: usize;
  end: usize;
  shownType: string;
  editStart: usize;
  editEnd: usize;
  hasType: boolean;
  canBorrow: boolean;
};

type Found = {
  name: string;
  end: usize;
  shownType: string;
  fix: Fix | undefined;
};

type Pass = {
  candidates: Candidate[];
  disqualified: Set<LocalId>;
};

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

export function deepCopies(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let captured = new Set<LocalId>();
  let visitedClosures = new Set<InstanceId>();
  for (const id of compiled)
    collectCaptured(tables, id, visitedClosures, captured);
  let found = new Map<usize, Found>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      i.retired === true ||
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined ||
      tables.generated.has(b)
    )
      continue;
    let p: Pass = { candidates: [], disqualified: new Set() };
    visit(tables, i, p, { of: "stmts", node: statementsOf(tables.arenas, i) });
    for (const c of p.candidates) {
      const fix: Fix | undefined =
        c.canBorrow &&
        !captured.has(c.local) &&
        !p.disqualified.has(c.local) &&
        !tables.changed.has(c.local) &&
        spellable(c.shownType)
          ? {
              message: `bind '${c.name}' as 'Ref<${c.shownType}>' instead of copying`,
              kind: "borrow",
              edits: [
                {
                  start: c.editStart,
                  end: c.editEnd,
                  text: c.hasType
                    ? `Ref<${c.shownType}>`
                    : `: Ref<${c.shownType}>`,
                },
              ],
            }
          : undefined;
      const before = found.get(c.start);
      if (before === undefined) {
        found.set(c.start, {
          name: c.name,
          end: c.end,
          shownType: c.shownType,
          fix,
        });
      } else if (before.shownType !== c.shownType || fix === undefined) {
        // Generic instances disagreed on the concrete type or one instance can't borrow:
        // keep the warning, drop the autofix so we don't insert an incompatible annotation.
        found.set(c.start, {
          name: before.name,
          end: before.end,
          shownType: before.shownType,
          fix: undefined,
        });
      }
    }
  }
  let out: CompileError[] = [];
  for (const [start, entry] of found) {
    let w = catalogued(
      "W0025",
      "warnings.deepCopy",
      [entry.name, entry.shownType],
      start,
      entry.end,
    );
    if (entry.fix !== undefined) w = withFixes(w, [entry.fix!.clone()]);
    out.push(w);
  }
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
    if (
      s.kind === "let" &&
      s.declarations.length === 1 &&
      s.keyword !== "using" &&
      s.keyword !== "await using"
    )
      declared(tables, i, p, s, s.declarations[0]!);
    if (s.kind === "return" && s.value !== undefined) {
      const r = returnedLocal(i, s.value!);
      if (r !== undefined) p.disqualified.add(r);
    }
  }
  if (n.of === "objectProp" && n.node.kind === "shorthand") {
    if (
      i.consumes.has(n.node.id) ||
      (i.moves !== undefined && i.moves!.has(n.node.start))
    ) {
      const local = i.locals.getById(n.node.id);
      if (local !== undefined) p.disqualified.add(local);
    }
  }
  if (n.of === "expr") {
    const e = n.node;
    if (
      i.consumes.has(e.id) ||
      (i.moves !== undefined && i.moves!.has(e.start))
    ) {
      const consumed = rootOf(i, e);
      if (consumed !== undefined) p.disqualified.add(consumed);
    }
    const mutated = mutatedLocal(i, e);
    if (mutated !== undefined) p.disqualified.add(mutated);
  }
  forEachChild(n, (c) => visit(tables, i, p, c));
}

function collectCaptured(
  tables: Ref<Tables>,
  id: InstanceId,
  visited: Mut<Set<InstanceId>>,
  captured: Mut<Set<LocalId>>,
): void {
  if (visited.has(id)) return;
  visited.add(id);
  const i = tables.arenas.instanceOf(id);
  if (i.retired === true) return;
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
  if (i.inner !== undefined)
    for (const c of i.inner) collectCaptured(tables, c, visited, captured);
}

function declared(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Mut<Pass>,
  s: Ref<Extract<Stmt, { kind: "let" }>>,
  d: Ref<Declarator>,
): void {
  if (d.target.kind !== "ident" || d.init === undefined) return;
  if (
    tables.generated.has(s) ||
    tables.generated.has(d.target) ||
    tables.generated.has(d.init!)
  )
    return;
  const local = i.locals.get(s);
  if (local === undefined) return;
  const localInfo = tables.arenas.localOf(local);
  const localType = localInfo.type;
  if (tables.typing.kindOf(localType) === "ref") return;
  if (!isDeepCopyType(tables.typing, localType)) return;
  if (!readsThroughRef(tables, i, d.init!)) return;
  const shownType = shown(
    written(tables.typing.show(localType), tables.names),
    tables.names,
  );
  const hasType = d.type !== undefined;
  p.candidates.push({
    local,
    name: d.target.name,
    start: d.target.start,
    end: d.target.end,
    shownType,
    editStart: hasType ? d.type!.start : d.target.end,
    editEnd: hasType ? d.type!.end : d.target.end,
    hasType,
    canBorrow: s.keyword === "const" || !tables.changed.has(local),
  });
}

// Whether `e` reads a value through a `Ref<...>` or `Mut<...>` without calling `.clone()` or
// an owned-returning function/method.
function readsThroughRef(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): boolean {
  const t = i.types.get(e);
  if (t !== undefined && tables.typing.kindOf(t) === "ref") return true;
  if (
    e.kind === "nonNull" ||
    e.kind === "as" ||
    e.kind === "satisfies" ||
    e.kind === "unsafe"
  )
    return readsThroughRef(tables, i, e.expr);
  if (e.kind === "member") {
    if (e.optional || i.calls.has(e)) return false;
    const obj = i.types.get(e.object);
    if (obj !== undefined && tables.typing.kindOf(obj) === "ref") return true;
    return readsThroughRef(tables, i, e.object);
  }
  if (e.kind === "index") {
    if (e.optional) return false;
    const obj = i.types.get(e.object);
    if (obj !== undefined && tables.typing.kindOf(obj) === "ref") return true;
    return readsThroughRef(tables, i, e.object);
  }
  return false;
}

// Whether copying a value of type `t` performs a deep heap copy or copies more than
// `DEEP_COPY_BYTES` bytes of plain data.
function isDeepCopyType(typing: Ref<Typing>, t: Type): boolean {
  if (typing.isCopy(t) || typeof t === "string") return false;
  const r = typing.recRef(t);
  if (
    r.kind === "ref" ||
    r.kind === "pointer" ||
    r.kind === "shared" ||
    r.kind === "param"
  )
    return false;
  if (
    r.kind === "array" ||
    r.kind === "map" ||
    r.kind === "dyn" ||
    r.kind === "recursive" ||
    r.kind === "block"
  )
    return true;
  let seen = new TypeSet<Type>();
  if (ownsDeepData(typing, t, seen)) return true;
  return isConcrete(typing, t) && byteSize(typing, t) > DEEP_COPY_BYTES;
}

// Whether `t` owns heap data that is deep-copied (as opposed to ref-counted `shared`/`Rc`/`Weak`
// handles or references).
function ownsDeepData(
  typing: Ref<Typing>,
  t: Type,
  seen: Mut<TypeSet<Type>>,
): boolean {
  if (t === "string" || t === "bigint" || rustClassOf(typing, t) !== undefined)
    return true;
  if (typeof t === "string" || seen.has(t)) return false;
  seen.add(t);
  const r = typing.recRef(t);
  if (
    r.kind === "ref" ||
    r.kind === "pointer" ||
    r.kind === "shared" ||
    r.kind === "param"
  )
    return false;
  if (r.kind === "handle" || r.kind === "pattern") return true;
  if (r.kind === "brand") return ownsDeepData(typing, r.base, seen);
  if (r.kind === "union")
    return r.members.some((m) => ownsDeepData(typing, m, seen));
  if (
    r.kind === "array" ||
    r.kind === "map" ||
    r.kind === "block" ||
    r.kind === "dyn" ||
    r.kind === "recursive"
  )
    return true;
  if (r.kind === "fixed") return r.size > 0 && ownsDeepData(typing, r.element, seen);
  if (r.kind === "interior" && !isLock(r))
    return ownsDeepData(typing, r.of, seen);
  if (r.kind === "class" && r.disposes === true) return true;
  return partsOf(typing, t).some(([part]) => ownsDeepData(typing, part, seen));
}

function spellable(shownType: string): boolean {
  return (
    shownType.length > 0 &&
    !shownType.includes("<#") &&
    !shownType.includes("@") &&
    !shownType.includes("\n")
  );
}

function returnedLocal(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  if (e.kind === "ident") return i.locals.get(e);
  if (e.kind === "nonNull" || e.kind === "as" || e.kind === "satisfies")
    return returnedLocal(i, e.expr);
  return undefined;
}

function mutatedLocal(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  if (e.kind === "assign") return rootOf(i, e.target);
  if (e.kind === "update") return rootOf(i, e.operand);
  if (
    e.kind === "call" &&
    e.callee.kind === "member" &&
    i.calls.get(e) === undefined &&
    CHANGING.has(e.callee.name)
  )
    return rootOf(i, e.callee.object);
  return undefined;
}

function rootOf(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  if (e.kind === "ident") return i.locals.get(e);
  if (e.kind === "member" || e.kind === "index") return rootOf(i, e.object);
  if (e.kind === "nonNull") return rootOf(i, e.expr);
  return undefined;
}
