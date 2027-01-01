import {
  bodyOf,
  statementsOf,
  type Arenas,
  type Body,
  type BodyId,
  type ClassId,
  type ClassInfo,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { catalogued, noted, type CompileError } from "./diag.fsh";
import { walk, walkWhile } from "./nodes.fsh";
import type { Expr, Span } from "./parser.fsh";
import { STD_BASE } from "./std.fsh";
import { TypeSet, type ClassType, type Type, type Typing } from "./typing.fsh";

// With `extends` as embedding, a base's `this` is the base's own part of the object, and whatever
// it is handed to runs the base's members where TypeScript would run a subclass's. A member a base
// names as `this.m` is refused an override as the class is linked; one reached any other way, as
// by `show(this)`, is looked for here, once every body is checked and says what it calls.
//
// Where `this` goes isn't followed. Any function the base's member runs, however far down, counts
// as running the base's `m` on it when it runs that on a value of the base's type it didn't just
// make, and so does any function of the program when `this` may outlive the member's run.

// A member a class declares over a base's: `over` is the base's, and `through` the type of each
// class from the nearest base up to the one declaring it.
type Override = {
  at: Span;
  name: string;
  over: BodyId;
  by: ClassId;
  through: ClassType[];
};
type Found = { override: usize; within: Type; at: Span };

// The built-in methods that compare what they are given with what they hold.
const COMPARES = new Set([
  "add",
  "delete",
  "get",
  "has",
  "includes",
  "indexOf",
  "lastIndexOf",
  "set",
]);

/** @throws {CompileError} */
export function refuseHandedOn(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  const overrides = overridesOf(tables.arenas);
  if (overrides.length === 0) return;
  let bases = new TypeSet<Type>();
  for (const o of overrides) for (const t of o.through) bases.add(t);
  let first: Found | undefined = undefined;
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, i);
    const type = body.self?.type;
    if (type === undefined || !bases.has(type!)) continue;
    const own = withClosures(tables.arenas, id);
    const handed = firstIn(own, (k) =>
      handedOn(tables.arenas, tables.arenas.instanceOf(k)),
    );
    let runs = own.slice();
    if (handed !== undefined) {
      runs = reached(tables.arenas, id);
      if (outlives(tables, i, runs, type!)) runs = [...compiled];
    }
    for (let k: usize = 0; k < overrides.length; k++) {
      const o: Ref<Override> = overrides[k]!;
      if (first !== undefined) {
        const before: usize = overrides[first!.override]!.at.start;
        if (before <= o.at.start) continue;
      }
      if (!o.through.includes(type!) || replaced(tables.arenas, o.by, body))
        continue;
      if (
        hidden(tables.arenas, overrides, o.by, body) &&
        !throughSuper(tables.arenas, id, compiled)
      )
        continue;
      const made = firstIn(own, (k) =>
        unwritten(tables.arenas, tables.arenas.instanceOf(k), o.name),
      );
      if (handed === undefined && made === undefined) continue;
      if (!runs.some((r) => runsOver(tables, r, o, type!))) continue;
      const at: Ref<Span> = handed !== undefined ? handed! : made!;
      first = {
        override: k,
        within: type!,
        at: { start: at.start, end: at.end },
      };
    }
  }
  if (first === undefined) return;
  const o: Ref<Override> = overrides[first!.override]!;
  const over = tables.arenas.bodyOf(o.over);
  let e = catalogued(
    "E0704",
    "classes.overrideHandedOn",
    [
      o.name,
      tables.typing.show(first!.within),
      tables.typing.show(over.self!.type),
    ],
    o.at.start,
    o.at.end,
  );
  e.notes.push(
    noted("classes.handedOnHere", [], first!.at.start, first!.at.end),
  );
  throw e;
}

function overridesOf(arenas: Ref<Arenas>): Override[] {
  let out: Override[] = [];
  for (let k: usize = 1; k <= arenas.classCount(); k++) {
    const by = k as ClassId;
    const c = arenas.classOf(by);
    if (c.base === undefined || arenas.classNodeOf(by).start >= STD_BASE)
      continue;
    overriding(arenas, by, c, "methods", ["methods"], out);
    // A getter or a setter alone hides both of a base's.
    overriding(arenas, by, c, "getters", ["getters", "setters"], out);
    overriding(arenas, by, c, "setters", ["getters", "setters"], out);
  }
  return out;
}

const TABLES = ["methods", "getters", "setters"] as const;
type Table = "methods" | "getters" | "setters";

function tableOf(c: Ref<ClassInfo>, table: Table): Ref<Map<string, BodyId>> {
  return table === "methods"
    ? c.methods
    : table === "getters"
      ? c.getters
      : c.setters;
}

function overriding(
  arenas: Ref<Arenas>,
  by: ClassId,
  c: Ref<ClassInfo>,
  table: Table,
  hides: Ref<Table[]>,
  out: Mut<Override[]>,
): void {
  for (const [name, id] of tableOf(c, table)) {
    const m = arenas.bodyOf(id);
    if (m.copyOf !== undefined) continue;
    let through: ClassType[] = [];
    let at = c.base;
    while (at !== undefined) {
      const b: Ref<ClassInfo> = arenas.classOf(at!);
      through.push(b.type);
      for (const other of hides) {
        const over = tableOf(b, other).get(name);
        if (over !== undefined)
          out.push({
            at: { start: m.start, end: m.end },
            name: `${name}`,
            over: over!,
            by,
            through: [...through],
          });
      }
      at = b.base;
    }
  }
}

// Whether a class runs its own copy of a base's member, whose `this` is the class.
function replaced(arenas: Ref<Arenas>, by: ClassId, body: Ref<Body>): boolean {
  const c = arenas.classOf(by);
  for (const table of TABLES)
    for (const id of tableOf(c, table).values()) {
      const m = arenas.bodyOf(id);
      if (m.copyOf !== undefined && m.id === body.id) return true;
    }
  return false;
}

// Whether a class, or one between, overrides the member itself, so only `super` runs it there.
function hidden(
  arenas: Ref<Arenas>,
  overrides: Ref<Override[]>,
  by: ClassId,
  body: Ref<Body>,
): boolean {
  let at: ClassId | undefined = by;
  while (at !== undefined) {
    for (const o of overrides) {
      const over = arenas.bodyOf(o.over);
      if (
        o.by === at &&
        over.id === body.id &&
        over.self?.type === body.self?.type
      )
        return true;
    }
    at = arenas.classOf(at!).base;
  }
  return false;
}

// Whether some subclass runs a base's member through `super`.
function throughSuper(
  arenas: Ref<Arenas>,
  to: InstanceId,
  compiled: Ref<InstanceId[]>,
): boolean {
  let found = false;
  for (const id of compiled) {
    const i = arenas.instanceOf(id);
    let calls = false;
    for (const other of i.calls.values()) if (other === to) calls = true;
    for (const other of i.setters.values()) if (other === to) calls = true;
    if (found || !calls) continue;
    walk({ of: "stmts", node: statementsOf(arenas, i) }, (n) => {
      if (n.of !== "expr") return;
      const e = n.node;
      const on: Ref<Expr> = e.kind === "call" ? e.callee : e;
      if (on.kind !== "member" || on.object.kind !== "super") return;
      if (i.calls.getById(e.id) === to || i.setters.getById(e.id) === to)
        found = true;
    });
  }
  return found;
}

// A member and the closures written in it, whose own trees hold what a pattern or a loop over
// `this` was lowered to.
function withClosures(arenas: Ref<Arenas>, of: InstanceId): InstanceId[] {
  let out: InstanceId[] = [of];
  for (let k: usize = 0; k < out.length; k++) {
    const inner = arenas.instanceOf(out[k]!).inner === undefined ? undefined : arenas.instanceOf(out[k]!).inner.clone();
    if (inner !== undefined) out.push(...inner!);
  }
  return out;
}

function firstIn(
  ids: Ref<InstanceId[]>,
  at: (id: InstanceId) => Span | undefined,
): Span | undefined {
  for (const id of ids) {
    const found = at(id);
    if (found !== undefined) return found;
  }
  return undefined;
}

// Where a member first hands on its `this`, or a copy of it, rather than naming a member of it.
function handedOn(arenas: Ref<Arenas>, i: Ref<Instance>): Span | undefined {
  let at: Span | undefined = undefined;
  walkWhile({ of: "stmts", node: statementsOf(arenas, i) }, (n) => {
    if (at !== undefined) return false;
    if (n.of !== "expr") return true;
    const e = n.node;
    if (
      e.kind === "this" ||
      (e.kind === "call" &&
        e.callee.kind === "member" &&
        e.callee.object.kind === "this" &&
        e.callee.name === "clone")
    )
      at = { start: e.start, end: e.end };
    return !(e.kind === "member" && e.object.kind === "this");
  });
  return at;
}

// Where a member runs `this.name` though none is written, as one that is was refused already: for a
// loop over `this`, a pattern or a template. A signature's call of its implementation isn't one.
function unwritten(
  arenas: Ref<Arenas>,
  i: Ref<Instance>,
  name: string,
): Span | undefined {
  let at: Span | undefined = undefined;
  walkWhile({ of: "stmts", node: statementsOf(arenas, i) }, (n) => {
    if (at !== undefined) return false;
    if (n.of !== "expr") return true;
    const e = n.node;
    if (e.kind === "call" && e.implementation === true) return false;
    if (e.kind === "member" && e.object.kind === "this" && e.name === name)
      at = { start: e.start, end: e.end };
    return true;
  });
  return at;
}

// A function and all it calls, makes or stores as a Dyn.
function reached(arenas: Ref<Arenas>, from: InstanceId): InstanceId[] {
  let out: InstanceId[] = [from];
  let seen = new Set<InstanceId>([from]);
  for (let k: usize = 0; k < out.length; k++) {
    const i = arenas.instanceOf(out[k]!);
    let next = [...i.calls.values(), ...i.setters.values(), ...stored(i)];
    if (i.inner !== undefined) next.push(...i.inner!);
    for (const id of next)
      if (!seen.has(id)) {
        seen.add(id);
        out.push(id);
      }
  }
  return out;
}

// What the values a function stores as a Dyn run there.
function stored(i: Ref<Instance>): InstanceId[] {
  let out: InstanceId[] = [];
  if (i.dyns === undefined) return out;
  for (const table of i.dyns.values()) {
    for (const id of table.methods) if (id !== undefined) out.push(id);
    for (const id of table.fields) if (id !== undefined) out.push(id);
    if (table.setters !== undefined)
      for (const id of table.setters) if (id !== undefined) out.push(id);
  }
  return out;
}

// Whether a value of `type` may still be held once `i`, which runs `runs`, is done: it is given
// back, put in something of the caller's, or handed to a function only known as the program runs.
function outlives(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  runs: Ref<InstanceId[]>,
  type: ClassType,
): boolean {
  const typing: Ref<Typing> = tables.typing;
  // A Dyn holds one only when something here stores one as a Dyn.
  const boxed = runs.some((id) => {
    const r = tables.arenas.instanceOf(id);
    return r.coercions.ids().some((at) => {
      const from = r.types.getById(at);
      return (
        from !== undefined &&
        holds(typing, from!, type, false) &&
        holds(typing, r.coercions.getById(at)!, type, true) &&
        !holds(typing, r.coercions.getById(at)!, type, false)
      );
    });
  });
  if (holds(typing, i.returns, type, boxed)) return true;
  for (const id of runs) {
    const r = tables.arenas.instanceOf(id);
    const self = bodyOf(tables.arenas, r).self === undefined ? undefined : bodyOf(tables.arenas, r).self.clone();
    if (
      self !== undefined &&
      self.mutable &&
      !self.constructor &&
      within(typing, self.type, type, boxed)
    )
      return true;
    if (r.types.values().some((t) => keeps(typing, t, type, boxed)))
      return true;
    for (const l of r.locals.values())
      if (keeps(typing, tables.arenas.localOf(l).type, type, boxed))
        return true;
    let unknown = false;
    walk({ of: "stmts", node: statementsOf(tables.arenas, r) }, (n) => {
      if (unknown || n.of !== "expr" || n.node.kind !== "call") return;
      const e = n.node;
      if (r.calls.has(e)) return;
      const on: Ref<Expr> =
        e.callee.kind === "member" ? e.callee.object : e.callee;
      if (!dynamic(typing, r.types.get(e.callee), r.types.get(on))) return;
      for (const a of e.args) {
        const t = r.types.get(a);
        if (t === undefined || holds(typing, t!, type, boxed)) unknown = true;
      }
    });
    if (unknown) return true;
  }
  return false;
}

function dynamic(
  typing: Ref<Typing>,
  callee: Type | undefined,
  on: Type | undefined,
): boolean {
  for (const t of [callee, on])
    if (t !== undefined && typing.kindOf(plain(typing, t!)) === "dyn")
      return true;
  return false;
}

// Whether a type is a place outside the function that a value of `type` can be put in.
function keeps(
  typing: Ref<Typing>,
  t: Type,
  type: ClassType,
  boxed: boolean,
): boolean {
  if (typeof t === "string") return false;
  const r = typing.recRef(t);
  if (r.kind === "ref") return r.mutable && within(typing, r.to, type, boxed);
  if (r.kind === "interior" || r.kind === "shared" || r.kind === "block")
    return holds(typing, r.of, type, boxed);
  return false;
}

// A type without the references and type parameters it is reached through.
function plain(typing: Ref<Typing>, t: Type): Type {
  let at = t;
  while (typeof at !== "string") {
    const r = typing.recRef(at);
    if (r.kind === "ref") at = r.to;
    else if (r.kind === "recursive") at = r.of;
    else if (r.kind === "param" && r.concrete !== undefined) at = r.concrete!;
    else break;
  }
  return at;
}

// Whether a value holds one of `type`, itself included. The base a class embeds isn't one it holds.
function holds(
  typing: Ref<Typing>,
  t: Type,
  type: ClassType,
  boxed: boolean,
): boolean {
  return plain(typing, t) === type || within(typing, t, type, boxed);
}

// Whether a value has one of `type` somewhere in it, as any Dyn may when `boxed`.
function within(
  typing: Ref<Typing>,
  from: Type,
  type: ClassType,
  boxed: boolean,
): boolean {
  let seen = new TypeSet<Type>();
  let left: Type[] = [plain(typing, from)];
  while (left.length > 0) {
    const t = left.pop()!;
    if (typeof t === "string" || seen.has(t)) continue;
    seen.add(t);
    const r = typing.recRef(t);
    let parts: Type[] = [];
    if (r.kind === "dyn" && boxed) return true;
    if (r.kind === "union") parts = [...r.members];
    else if (r.kind === "array" || r.kind === "fixed") parts = [r.element];
    else if (r.kind === "map") parts = [r.key, r.value];
    else if (r.kind === "interior" || r.kind === "shared" || r.kind === "block")
      parts = [r.of];
    else if (r.kind === "handle") parts = [r.gives];
    else if (r.kind === "class") {
      parts = r.fields.map((f) => f.type);
      if (r.base !== undefined) left.push(r.base!);
    } else if (r.kind === "future")
      parts = [r.gives, ...r.params.map((f) => f.type)];
    else if (r.kind === "generator")
      parts = [r.yields, ...r.params.map((f) => f.type)];
    else if (
      r.kind === "object" ||
      r.kind === "closure" ||
      r.kind === "variant"
    )
      parts = r.fields.map((f) => f.type);
    for (const p of parts) {
      const at = plain(typing, p);
      if (at === type) return true;
      left.push(at);
    }
  }
  return false;
}

// Where a function runs the member an override is over on a value of `type`, if it does.
function runsOver(
  tables: Ref<Tables>,
  id: InstanceId,
  o: Ref<Override>,
  type: ClassType,
): boolean {
  const arenas: Ref<Arenas> = tables.arenas;
  const i = arenas.instanceOf(id);
  const isOver = (to: InstanceId) => {
    const b = bodyOf(arenas, arenas.instanceOf(to));
    const over = arenas.bodyOf(o.over);
    return b.id === over.id && b.self?.type === over.self?.type;
  };
  let sites = new Set<usize>();
  for (const at of i.calls.ids())
    if (isOver(i.calls.getById(at)!)) sites.add(at);
  for (const at of i.setters.ids())
    if (isOver(i.setters.getById(at)!)) sites.add(at);
  const own = tables.equalities.get(type);
  const equals = own !== undefined && isOver(own!);
  const body = bodyOf(arenas, i);
  if (stored(i).some((to) => isOver(to))) return true;
  if (sites.size === 0 && !equals) return false;
  let made = new Set<LocalId>();
  let found = false;
  walk({ of: "stmts", node: statementsOf(arenas, i) }, (n) => {
    if (n.of === "stmt") {
      const s = n.node;
      if (
        s.kind === "let" &&
        s.keyword === "const" &&
        s.declarations.length === 1 &&
        s.declarations[0]!.init?.kind === "new"
      ) {
        const local = i.locals.getById(s.id);
        if (local !== undefined) made.add(local!);
      }
      return;
    }
    if (n.of !== "expr") return;
    const e = n.node;
    if (equals && compares(tables.typing, i, e, type)) found = true;
    if (
      e.kind === "member" ||
      (e.kind === "call" && e.callee.kind === "member")
    ) {
      const place: Ref<Expr> = e.kind === "member" ? e : e.callee;
      if (place.kind !== "member") return;
      const on: Ref<Expr> = place.object;
      if (!sites.has(e.id)) return;
      sites.delete(e.id);
      if (on.kind === "new" || on.kind === "super") return;
      if (on.kind === "this" && replaced(arenas, o.by, body)) return;
      if (on.kind === "ident") {
        const local = i.locals.getById(on.id);
        if (local !== undefined && made.has(local!)) return;
      }
      const t = i.types.get(on);
      if (t !== undefined) {
        const p = plain(tables.typing, t!);
        if (p !== type && tables.typing.kindOf(p) === "class") return;
      }
      found = true;
    }
  });
  // A template, a loop or a pattern runs a member with no call written.
  return found || sites.size > 0;
}

// Whether an expression compares values of `type` through their own `equals`.
function compares(
  typing: Ref<Typing>,
  i: Ref<Instance>,
  e: Ref<Expr>,
  type: ClassType,
): boolean {
  if (e.kind === "binary" && (e.op === "===" || e.op === "!==")) {
    const t = i.types.get(e.left);
    return t !== undefined && holds(typing, t!, type, false);
  }
  if (e.kind !== "call" || e.callee.kind !== "member") return false;
  if (!COMPARES.has(e.callee.name) || i.calls.has(e)) return false;
  const t = i.types.get(e.callee.object);
  return t !== undefined && within(typing, t!, type, false);
}
