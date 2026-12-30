import {
  bodyOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Declarator, Expr, ObjectProp, Param, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { forEachChild, nodeIdOf, type AnyNode } from "./walk.fsh";

// Dead stores: a value a `let` or an `=` gives a variable that every path overwrites before anything
// reads it, as Rust's `unused_assignments` finds them. A backward pass over each body works out,
// after each store, which variables some path may read before storing to them again (`live`) and
// which some path may store to again before reading (`over`); a store whose variable is in the
// second set and not the first is dead. Leaving the body reads and stores nothing, so a value still
// unread when the body returns, throws or ends is dropped rather than overwritten, and doesn't warn.
// Only a `let` or `var` the body declares and no closure captures is judged; anything the pass
// can't follow, such as a statement inside an expression, counts as reading every variable.

type Facts = { live: Set<LocalId>; over: Set<LocalId> };

// A store's verdict: dead on every pass over it so far, for its message and span.
type Store = { name: string; start: usize; end: usize; dead: boolean };

// The variables a body's pass judges; what flows from each `break` target and `continue` target, by
// the statement's id; what a `catch` or `finally` around the statement being read takes in, which
// any statement of its `try` block may reach; and each store's verdict on the latest pass over it.
type Pass = {
  candidates: Set<LocalId>;
  breaks: Map<usize, Facts>;
  continues: Map<usize, Facts>;
  caught: Facts;
  stores: Map<usize, Store>;
};

export function deadStores(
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
  // By where the store is written: a generic body's instances each store anew, and the store is
  // dead only when it is dead in every one.
  let found = new Map<usize, Store>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined ||
      tables.generated.has(b)
    )
      continue;
    let candidates = new Set<LocalId>();
    for (const [node, lid] of i.locals) {
      if (
        judged(node) &&
        !tables.generated.hasId(node.id) &&
        !captured.has(lid) &&
        tables.arenas.localOf(lid).using !== true
      )
        candidates.add(lid);
    }
    if (candidates.size === 0) continue;
    let p: Pass = {
      candidates,
      breaks: new Map(),
      continues: new Map(),
      caught: none(),
      stores: new Map(),
    };
    stmts(tables, i, p, statementsOf(tables.arenas, i), none());
    for (const s of p.stores.values()) {
      const seen = found.get(s.start);
      found.set(s.start, {
        name: s.name,
        start: s.start,
        end: s.end,
        dead: s.dead && (seen === undefined || seen.dead),
      });
    }
  }
  let out: CompileError[] = [];
  for (const s of found.values())
    if (s.dead)
      out.push(
        catalogued("W0016", "warnings.deadStore", [s.name], s.start, s.end),
      );
  return out;
}

// A `let` or `var` declaring one variable by a name written in the source, which compiler-made ones
// aren't.
function judged(node: Ref<Expr | Stmt | Param | ObjectProp>): boolean {
  if (
    !("kind" in node) ||
    node.kind !== "let" ||
    (node.keyword !== "let" && node.keyword !== "var") ||
    node.declarations.length !== 1
  )
    return false;
  const d: Ref<Declarator> = node.declarations[0]!;
  return d.target.kind === "ident" && /^[A-Za-z$][\w$]*$/.test(d.target.name);
}

function none(): Facts {
  return { live: new Set<LocalId>(), over: new Set<LocalId>() };
}

function copy(f: Ref<Facts>): Facts {
  return {
    live: new Set<LocalId>([...f.live]),
    over: new Set<LocalId>([...f.over]),
  };
}

function union(a: Ref<Facts>, b: Ref<Facts>): Facts {
  let f = copy(a);
  for (const l of b.live) f.live.add(l);
  for (const l of b.over) f.over.add(l);
  return f;
}

function same(a: Ref<Facts>, b: Ref<Facts>): boolean {
  if (a.live.size !== b.live.size || a.over.size !== b.over.size) return false;
  for (const l of a.live) if (!b.live.has(l)) return false;
  for (const l of a.over) if (!b.over.has(l)) return false;
  return true;
}

// What flows into a point the pass can't follow: every variable may be read.
function opaque(p: Ref<Pass>): Facts {
  return {
    live: new Set<LocalId>([...p.candidates]),
    over: new Set<LocalId>(),
  };
}

function stmts(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Mut<Pass>,
  list: Ref<Stmt[]>,
  out: Ref<Facts>,
): Facts {
  let f = copy(out);
  for (let k = list.length; k > 0; k--) f = stmt(tables, i, p, list[k - 1]!, f);
  return f;
}

// What flows into `s` from what flows out of it, and into the `catch` and `finally` around it.
function stmt(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Mut<Pass>,
  s: Ref<Stmt>,
  out: Ref<Facts>,
): Facts {
  const f = stmtIn(tables, i, p, s, out);
  return union(f, p.caught);
}

function stmtIn(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Mut<Pass>,
  s: Ref<Stmt>,
  out: Ref<Facts>,
): Facts {
  switch (s.kind) {
    case "expr": {
      const e: Ref<Expr> = s.expr;
      if (e.kind === "assign" && e.op === "=" && e.target.kind === "ident") {
        const lid = i.locals.get(e.target);
        if (lid !== undefined && p.candidates.has(lid)) {
          let f = copy(out);
          judge(tables, p, lid, e.start, e.end, f, e.id);
          f.live.delete(lid);
          f.over.add(lid);
          return reads(tables, i, p, { of: "expr", node: e.value }, f);
        }
      }
      return reads(tables, i, p, { of: "expr", node: e }, out);
    }
    case "let": {
      const lid = i.locals.get(s);
      let f = copy(out);
      if (lid !== undefined && p.candidates.has(lid)) {
        const d: Ref<Declarator> = s.declarations[0]!;
        if (d.init !== undefined && !tables.generated.has(d.init))
          judge(tables, p, lid, d.target.start, d.init.end, f, s.id);
        // Before its declaration the variable isn't there to read or overwrite.
        f.live.delete(lid);
        f.over.delete(lid);
      }
      for (const d of s.declarations)
        if (d.init !== undefined)
          f = reads(tables, i, p, { of: "expr", node: d.init }, f);
      return f;
    }
    case "if": {
      const then = stmts(tables, i, p, s.then, out);
      const otherwise =
        s.else !== undefined ? stmts(tables, i, p, s.else, out) : copy(out);
      return reads(
        tables,
        i,
        p,
        { of: "expr", node: s.cond },
        union(then, otherwise),
      );
    }
    case "block":
    case "unsafe":
      return stmts(tables, i, p, s.body, out);
    case "labeled":
      p.breaks.set(s.id, copy(out));
      return stmt(tables, i, p, s.body, out);
    case "while": {
      p.breaks.set(s.id, copy(out));
      let head = reads(tables, i, p, { of: "expr", node: s.cond }, out);
      while (true) {
        p.continues.set(s.id, copy(head));
        const body = stmts(tables, i, p, s.body, head);
        const next = reads(
          tables,
          i,
          p,
          { of: "expr", node: s.cond },
          union(body, out),
        );
        if (same(next, head)) return next;
        head = next;
      }
    }
    case "doWhile": {
      p.breaks.set(s.id, copy(out));
      const first = reads(tables, i, p, { of: "expr", node: s.cond }, out);
      p.continues.set(s.id, copy(first));
      let head = stmts(tables, i, p, s.body, first);
      while (true) {
        const cond = reads(
          tables,
          i,
          p,
          { of: "expr", node: s.cond },
          union(head, out),
        );
        p.continues.set(s.id, copy(cond));
        const next = stmts(tables, i, p, s.body, cond);
        if (same(next, head)) return next;
        head = next;
      }
    }
    case "for": {
      p.breaks.set(s.id, copy(out));
      let head =
        s.test !== undefined
          ? reads(tables, i, p, { of: "expr", node: s.test }, out)
          : none();
      while (true) {
        const update =
          s.update !== undefined
            ? reads(tables, i, p, { of: "expr", node: s.update }, head)
            : copy(head);
        p.continues.set(s.id, copy(update));
        const body = stmts(tables, i, p, s.body, update);
        const next =
          s.test !== undefined
            ? reads(
                tables,
                i,
                p,
                { of: "expr", node: s.test },
                union(body, out),
              )
            : body;
        if (same(next, head)) break;
        head = next;
      }
      return s.init !== undefined ? stmt(tables, i, p, s.init, head) : head;
    }
    case "forOf":
    case "forIn": {
      p.breaks.set(s.id, copy(out));
      let head = copy(out);
      while (true) {
        p.continues.set(s.id, copy(head));
        const next = union(stmts(tables, i, p, s.body, head), out);
        if (same(next, head)) break;
        head = next;
      }
      return reads(tables, i, p, { of: "expr", node: s.right }, head);
    }
    case "switch": {
      p.breaks.set(s.id, copy(out));
      // A case falls through into the next one; control reaches any case, or past them all
      // without a `default`.
      let next = copy(out);
      let entry = s.cases.some((c) => c.test === undefined)
        ? none()
        : copy(out);
      for (let k = s.cases.length; k > 0; k--) {
        next = stmts(tables, i, p, s.cases[k - 1]!.body, next);
        entry = union(entry, next);
      }
      for (const c of s.cases)
        if (c.test !== undefined)
          entry = reads(tables, i, p, { of: "expr", node: c.test }, entry);
      return reads(tables, i, p, { of: "expr", node: s.discriminant }, entry);
    }
    case "return":
      return s.value !== undefined
        ? reads(tables, i, p, { of: "expr", node: s.value }, p.caught)
        : copy(p.caught);
    case "throw":
      return reads(tables, i, p, { of: "expr", node: s.value }, p.caught);
    case "break":
    case "continue": {
      const to = i.jumps.get(s);
      const f =
        to === undefined
          ? undefined
          : s.kind === "break"
            ? p.breaks.get(to.id)
            : p.continues.get(to.id);
      return f !== undefined ? copy(f) : opaque(p);
    }
    case "try": {
      const finalizer =
        s.finalizer !== undefined
          ? stmts(tables, i, p, s.finalizer, out)
          : undefined;
      const after = finalizer !== undefined ? copy(finalizer) : copy(out);
      const handler =
        s.handler !== undefined && i.caught.get(s) !== undefined
          ? stmts(tables, i, p, s.handler, after)
          : undefined;
      const saved = copy(p.caught);
      let caught = copy(saved);
      if (handler !== undefined) caught = union(caught, handler);
      if (finalizer !== undefined) caught = union(caught, finalizer);
      p.caught = caught;
      const block = stmts(tables, i, p, s.block, after);
      p.caught = saved;
      return block;
    }
    case "empty":
    case "debugger":
    case "function":
    case "class":
    case "typeAlias":
    case "interface":
    case "enum":
    case "declare":
      return copy(out);
    default:
      return opaque(p);
  }
}

// Records whether a store to `lid` is dead, given what flows out of it.
function judge(
  tables: Ref<Tables>,
  p: Mut<Pass>,
  lid: LocalId,
  start: usize,
  end: usize,
  out: Ref<Facts>,
  id: usize,
): void {
  if (tables.generated.hasId(id)) return;
  const dead = !out.live.has(lid) && out.over.has(lid);
  p.stores.set(id, { name: tables.arenas.localOf(lid).name, start, end, dead });
}

// What flows into an expression that only reads: each judged variable it names may be read there.
function reads(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Ref<Pass>,
  n: AnyNode,
  out: Ref<Facts>,
): Facts {
  let named: { lids: LocalId[]; opaque: boolean } = { lids: [], opaque: false };
  namedIn(tables, i, p, n, named);
  if (named.opaque) return opaque(p);
  let f = copy(out);
  for (const l of named.lids) {
    f.live.add(l);
    f.over.delete(l);
  }
  return f;
}

// The judged variables named under `n`, outside the closures it makes; a statement under it, as in a
// `match` arm, makes it one the pass can't follow.
function namedIn(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  p: Ref<Pass>,
  n: AnyNode,
  named: Mut<{ lids: LocalId[]; opaque: boolean }>,
): void {
  if (named.opaque) return;
  if (n.of === "stmt") {
    named.opaque = true;
    return;
  }
  if (
    n.of === "expr" &&
    (n.node.kind === "arrow" ||
      n.node.kind === "function" ||
      n.node.kind === "class")
  )
    return;
  const id = nodeIdOf(n);
  if (id >= 0) {
    const lid = i.locals.getById(id as usize);
    if (
      lid !== undefined &&
      p.candidates.has(lid) &&
      !tables.declarations.has(id as usize)
    )
      named.lids.push(lid);
  }
  forEachChild(n, (c) => namedIn(tables, i, p, c, named));
}
