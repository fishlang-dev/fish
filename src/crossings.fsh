import {
  bodyOf,
  statementsOf,
  type Body,
  type ClassId,
  type Instance,
  type InstanceId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { bodyWritten, ONABORT } from "./context.fsh";
import { catalogued, noted, type CompileError } from "./diag.fsh";
import type { Expr, Span } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { unsentPart } from "./resolve.fsh";
import { STD_BASE } from "./std.fsh";
import {
  TypeMap,
  TypeSet,
  type ClassType,
  type ClosureType,
  type DynType,
  type FutureType,
  type GeneratorType,
  type InterfaceType,
  type Type,
  type Typing,
} from "./typing.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// A top-level const is one value for the whole program, so one holding a Cell or an Rc, which only
// one thread may use, is refused where code that can run beside another task reads it. That code
// is what everything starting a task is given, and all it runs: the calls it makes, and what the
// types of its values run, as a closure's body, a stored callable's functions, and a value's
// disposer. std's own code is walked as the program's is, so a server's handler is reached through
// the task std serves each connection on.
//
// A stored callable's type doesn't say which function it runs. The first walk takes any function
// stored as one of its type. Only when that refuses a const does a second follow where the
// callables go, and take those that can get to the function running one.

// One function reached, by the step that reached it, or none for one a task starts with; `at` is
// where that task is started, when the program writes it.
type Step = { id: InstanceId; by: usize | undefined; at: Span | undefined };
// `id` is the function using a value.
type From = { by: usize | undefined; at: Span | undefined; id: InstanceId };
// A type stored as a Dyn, "never" for a primitive, and the key of the table that has what it runs
// there.
type Held = { type: Type; table: string };
type Walk = {
  steps: Step[];
  seen: Set<InstanceId>;
  // The types whose values were looked at for what using one runs, and for what dropping one does,
  // and the Dyns, each with the group of functions using it.
  used: TypeSet<Type>;
  dropped: TypeSet<Type>;
  dyns: Set<string>;
  flows: Flows | undefined;
};
type Known = {
  // Every function compiled, and the consts'.
  all: InstanceId[];
  // The function each closure, future and generator type runs.
  bodies: TypeMap<Type, InstanceId>;
  stored: TypeMap<Type, Held[]>;
  lowered: TypeMap<Type, Type>;
  // The types a value of each type may be used as.
  values: TypeMap<Type, Exclude<Type, string>[]>;
};
// A call, or a value of `from`'s that runs `to`. `types` are the types of what goes both ways
// between them and `out` those of what only comes back; `whole` when that isn't known, so it may
// be anything `to` holds.
type Link = {
  from: InstanceId;
  to: InstanceId;
  types: Type[];
  out: Type[];
  whole: boolean;
};
type Flows = {
  // The types of the values each function holds, by its id.
  held: Type[][];
  links: Link[];
  // The functions holding a value of each type stored as a Dyn.
  makers: TypeMap<Type, InstanceId[]>;
  // The groups for each Dyn looked at.
  groupAt: TypeMap<Type, usize>;
  groups: Groups[];
};
// The group each function is in for the values of one Dyn, by its id: one of them gets around
// within a group, and out of it only to the groups it comes back to, `before` naming those each
// group is given one by.
type Groups = { of: usize[]; before: Map<usize, usize[]> };

function inStd(tables: Ref<Tables>, at: usize): boolean {
  return at >= STD_BASE || stdModuleAt(tables.files, at) !== undefined;
}

function constant(b: Ref<Body>): boolean {
  return b.comptime === "const" || b.name.startsWith("lazy ");
}

/** @throws {CompileError} */
export function refuseCrossings(
  tables: Mut<Tables>,
  closures: Ref<TypeMap<ClosureType, InstanceId>>,
  compiled: Ref<InstanceId[]>,
): void {
  let kept = new Map<InstanceId, Type>();
  let all = compiled.slice();
  for (let at: usize = 1; at <= tables.arenas.instanceCount(); at++) {
    const i = tables.arenas.instanceOf(at as InstanceId);
    if (!i.concrete || !constant(bodyOf(tables.arenas, i))) continue;
    all.push(i.id);
    const blocker = unsentPart(tables.typing, i.returns);
    if (blocker !== undefined) kept.set(i.id, blocker);
  }
  if (kept.size === 0) return;
  let known: Known = {
    all,
    bodies: new TypeMap<Type, InstanceId>(),
    stored: new TypeMap<Type, Held[]>(),
    lowered: tables.typing.loweredTypes(),
    values: new TypeMap<Type, Exclude<Type, string>[]>(),
  };
  for (const [t, id] of closures) known.bodies.set(t, id);
  const byKey = tables.typing.typesByKey();
  for (const table of tables.dynMembers.keys()) {
    const [heldKey, dynKey] = table.split(" ");
    const dyn = byKey.get(dynKey!);
    if (dyn === undefined) continue;
    const to = lowered(known, dyn);
    let held = known.stored.get(to) ?? [];
    held.push({
      type: lowered(known, byKey.get(heldKey!) ?? "never"),
      table,
    });
    known.stored.set(to, held);
  }
  for (const id of known.all) {
    const i = tables.arenas.instanceOf(id);
    if (i.future !== undefined) known.bodies.set(i.future, id);
    if (i.generator !== undefined) known.bodies.set(i.generator, id);
  }
  if (crossed(tables, known, kept, undefined) === undefined) return;
  const flows = flowsOf(tables, known);
  const e = crossed(tables, known, kept, flows);
  if (e !== undefined) throw e;
}

function lowered(known: Ref<Known>, t: Type): Type {
  return known.lowered.get(t) ?? t;
}

// The first read of a const only one thread may use that code beside another task makes.
function crossed(
  tables: Ref<Tables>,
  known: Mut<Known>,
  kept: Ref<Map<InstanceId, Type>>,
  flows: Flows | undefined,
): CompileError | undefined {
  let w: Walk = {
    steps: [],
    seen: new Set<InstanceId>(),
    used: new TypeSet<Type>(),
    dropped: new TypeSet<Type>(),
    dyns: new Set<string>(),
    flows,
  };
  const all = known.all.slice();
  let later: Later = { js: [], aborts: [], exits: [], timed: false };
  for (const id of all) {
    const i = tables.arenas.instanceOf(id);
    for (const s of statementsOf(tables.arenas, i))
      starts(tables, known, w, i, later, { of: "stmt", node: s });
  }
  detached(tables, known, w);
  // A callback given to JS or to C, as the panic hook is, runs on whichever thread calls it back,
  // and an abort's listener on the one that aborts: main's, unless there are tasks. The runtime
  // aborts a timeout's signal and a shutdown's itself.
  const beside = w.steps.length > 0;
  if (beside) {
    for (const g of later.js) startedAt(tables, known, w, g);
    for (const id of tables.cCallbacks.values())
      reach(w, { by: undefined, at: undefined, id }, id);
  }
  if (beside || later.timed)
    for (const g of later.aborts) startedAt(tables, known, w, g);
  let first: CompileError | undefined = undefined;
  let k: usize = 0;
  while (true) {
    for (; k < w.steps.length; k++) {
      const e = visit(tables, known, w, kept, k);
      if (e !== undefined && (first === undefined || e.start < first!.start))
        first = e;
    }
    // An exit's listeners run on the thread that exits: main's, unless a task can.
    if (later.exits.length === 0 || !exits(tables, w)) return first;
    for (const g of later.exits.splice(0)) startedAt(tables, known, w, g);
  }
}

// What is given to something that may run it on another thread, by what decides it.
type Given = { id: InstanceId; e: Expr };
type Later = {
  js: Given[];
  aborts: Given[];
  exits: Given[];
  timed: boolean;
};

function exits(tables: Ref<Tables>, w: Ref<Walk>): boolean {
  return w.steps.some(
    (s) =>
      bodyOf(tables.arenas, tables.arenas.instanceOf(s.id)).name ===
      "fsh_rt_exit",
  );
}

// Reaches what each task `i` starts under `n` runs.
function starts(
  tables: Ref<Tables>,
  known: Mut<Known>,
  w: Mut<Walk>,
  i: Ref<Instance>,
  later: Mut<Later>,
  n: AnyNode,
): void {
  forEachChild(n.clone(), (c) => starts(tables, known, w, i, later, c));
  if (n.of !== "expr") return;
  const e = n.node;
  if (tables.jsGiven.has(e)) later.js.push({ id: i.id, e: e.clone() });
  if (e.kind !== "call" || i.calls.has(e)) return;
  const c: Ref<Expr> = e.callee;
  if (
    (c.kind === "member" && c.name === "timeout") ||
    (c.kind === "ident" && c.name === "shutdownSignal")
  )
    later.timed = true;
  if (e.args.length === 0) return;
  if (tables.exitHooks.has(e))
    later.exits.push({ id: i.id, e: e.args[0]!.clone() });
  else if (
    tables.timerCalls.get(e) === "timerSet" ||
    (c.kind === "ident" &&
      (c.name === "spawn" ||
        c.name === "timer spawn" ||
        c.name === "blocking spawn")) ||
    (c.kind === "member" && c.name === "spawn")
  )
    started(tables, known, w, i, e.args[0]!);
  else if (
    c.kind === "member" &&
    (c.name === "addEventListener" || c.name === ONABORT)
  )
    later.aborts.push({ id: i.id, e: e.args[e.args.length - 1]!.clone() });
}

function startedAt(
  tables: Ref<Tables>,
  known: Mut<Known>,
  w: Mut<Walk>,
  g: Ref<Given>,
): void {
  started(tables, known, w, tables.arenas.instanceOf(g.id), g.e);
}

function started(
  tables: Ref<Tables>,
  known: Mut<Known>,
  w: Mut<Walk>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): void {
  // std gives back an async timer callback as a callable, and starts what it was given itself.
  if (
    e.kind === "call" &&
    e.callee.kind === "ident" &&
    e.callee.name === "timer detached"
  ) {
    started(tables, known, w, i, e.args[0]!);
    return;
  }
  const t = i.types.get(e);
  if (t === undefined) return;
  const at = inStd(tables, e.start)
    ? undefined
    : { start: e.start, end: e.end };
  use(tables, known, w, { by: undefined, at, id: i.id }, t);
}

// An async function stored as one giving nothing starts a task at each call.
function detached(tables: Ref<Tables>, known: Ref<Known>, w: Mut<Walk>): void {
  for (const [t, stored] of known.stored) {
    if (typeof t === "string") continue;
    const r = tables.typing.recRef(t);
    if (r.kind !== "dyn") continue;
    const methods = tables.typing.rec(r.of as InterfaceType).methods;
    for (const held of stored) {
      const table = tables.dynMembers.get(held.table)!;
      for (let k: usize = 0; k < table.methods.length; k++) {
        const id = table.methods[k];
        if (
          id !== undefined &&
          k < methods.length &&
          methods[k]!.returns === "void" &&
          tables.arenas.instanceOf(id).future !== undefined
        )
          reach(w, { by: undefined, at: undefined, id }, id);
      }
    }
  }
}

function reach(w: Mut<Walk>, from: Ref<From>, id: InstanceId): void {
  if (w.seen.has(id)) return;
  w.seen.add(id);
  w.steps.push({
    id,
    by: from.by,
    at:
      from.at === undefined
        ? undefined
        : { start: from.at.start, end: from.at.end },
  });
}

// The types a value of a type may be used as: what a reference is to, a union's members, and the
// futures one awaits.
function valuesOf(
  typing: Ref<Typing>,
  known: Mut<Known>,
  t: Type,
): Exclude<Type, string>[] {
  const before = known.values.get(t);
  if (before !== undefined) return before;
  let out: Exclude<Type, string>[] = [];
  let seen = new TypeSet<Type>();
  let left: Type[] = [t];
  while (left.length > 0) {
    const u = lowered(known, left.pop()!);
    if (typeof u === "string" || seen.has(u)) continue;
    seen.add(u);
    const r = typing.recRef(u);
    if (r.kind === "ref") left.push(r.to);
    else if (r.kind === "recursive") left.push(r.of);
    else if (r.kind === "param") {
      if (r.concrete !== undefined) left.push(r.concrete!);
    } else {
      out.push(u);
      if (r.kind === "union") for (const m of r.members) left.push(m);
    }
    if (r.kind !== "future") continue;
    const leaf = typing.leafOf.get(u as FutureType);
    if (leaf?.method === "next") left.push(leaf.of);
    const joined = typing.combinedOf.get(u as FutureType);
    if (joined !== undefined) {
      for (const f of joined.futures) left.push(f);
      if (joined.array !== undefined)
        left.push(typing.rec(joined.array).element);
    }
    const group = typing.groupOf.get(u as FutureType);
    if (group !== undefined) left.push(group.body);
  }
  known.values.set(t, out.clone());
  return out;
}

// Reaches what a value of a type runs where `from.id` uses it, and as it is dropped.
function use(
  tables: Ref<Tables>,
  known: Mut<Known>,
  w: Mut<Walk>,
  from: Ref<From>,
  t: Type,
): void {
  if (typeof t === "string") return;
  for (const u of valuesOf(tables.typing, known, t)) {
    if (tables.typing.recRef(u).kind === "dyn")
      useDyn(tables, known, w, from, u as DynType);
    if (w.used.has(u)) continue;
    w.used.add(u);
    const body = known.bodies.get(u);
    if (body !== undefined) reach(w, from, body);
    drop(tables, known, w, from, u);
  }
}

// Which function a Dyn runs isn't known where it is used, so it may be any stored as one of its
// type, or with `flows`, any that can get there.
function useDyn(
  tables: Ref<Tables>,
  known: Mut<Known>,
  w: Mut<Walk>,
  from: Ref<From>,
  t: DynType,
): void {
  let group: usize = 0;
  if (w.flows !== undefined) {
    if (!w.flows.groupAt.has(t)) {
      const made = grouped(tables.typing, known, w.flows, t);
      w.flows.groupAt.set(t, w.flows.groups.length);
      w.flows.groups.push(made);
    }
    group = w.flows.groups[w.flows.groupAt.get(t)!]!.of[from.id];
  }
  const key = `${tables.typing.keyId(t)} ${group}`;
  if (w.dyns.has(key)) return;
  w.dyns.add(key);
  const reaching =
    w.flows === undefined
      ? new Set<usize>()
      : givers(w.flows.groups[w.flows.groupAt.get(t)!]!, group);
  for (const held of known.stored.get(t) ?? []) {
    if (w.flows !== undefined) {
      const groups: Ref<usize[]> = w.flows.groups[w.flows.groupAt.get(t)!]!.of;
      const makers = w.flows.makers.get(held.type);
      if (makers !== undefined && !makers.some((m) => reaching.has(groups[m])))
        continue;
    }
    for (const id of runsAs(tables, held)) reach(w, from, id);
    use(tables, known, w, from, held.type);
  }
}

// The functions a type stored as a Dyn runs there.
function runsAs(tables: Ref<Tables>, held: Ref<Held>): InstanceId[] {
  const table = tables.dynMembers.get(held.table)!;
  let out: InstanceId[] = [];
  for (const id of table.methods) if (id !== undefined) out.push(id);
  for (const id of table.fields) if (id !== undefined) out.push(id);
  if (table.setters !== undefined)
    for (const id of table.setters) if (id !== undefined) out.push(id);
  if (table.clone !== undefined && table.clone !== "copy")
    out.push(table.clone);
  return out;
}

// Reaches the disposers dropping a value of a type runs, a `finally` a future or a generator in it
// stopped inside, and the `equals` comparing one runs.
function drop(
  tables: Ref<Tables>,
  known: Ref<Known>,
  w: Mut<Walk>,
  from: Ref<From>,
  t: Type,
): void {
  let left: Type[] = [t];
  while (left.length > 0) {
    const next = left.pop()!;
    for (const part of tables.typing.partsOf(next)) {
      const u = lowered(known, part);
      if (typeof u === "string" || w.dropped.has(u)) continue;
      w.dropped.add(u);
      const r = tables.typing.recRef(u);
      if (r.kind === "class") {
        const disposer = tables.disposers.get(u as ClassType);
        if (disposer !== undefined) reach(w, from, disposer);
        const equals = tables.equalities.get(u as ClassType);
        if (equals !== undefined) reach(w, from, equals);
        const defaults = tables.jsonDefaults.get(u as ClassType);
        if (defaults !== undefined)
          for (const id of defaults.values()) reach(w, from, id);
        const toJson = tables.toJsons.get(u as ClassType);
        if (toJson !== undefined) reach(w, from, toJson.id);
      } else if (r.kind === "generator" || r.kind === "future") {
        const body = known.bodies.get(u);
        if (r.finalizes === true && body !== undefined) reach(w, from, body);
      } else if (r.kind === "shared" || r.kind === "block") left.push(r.of);
      else if (r.kind === "handle") left.push(r.gives);
      else if (r.kind === "dyn")
        for (const held of known.stored.get(u) ?? []) left.push(held.type);
    }
  }
}

// The types of a function's values, as written and as converted, and of its bindings.
function typesIn(tables: Ref<Tables>, i: Ref<Instance>): TypeSet<Type> {
  let types = new TypeSet<Type>();
  for (const t of i.types.values()) types.add(t);
  for (const t of i.coercions.values()) types.add(t);
  for (const id of i.locals.values()) types.add(tables.arenas.localOf(id).type);
  return types;
}

// The types a function's values and what it gives may be used as.
function heldBy(
  tables: Ref<Tables>,
  known: Mut<Known>,
  i: Ref<Instance>,
): TypeSet<Type> {
  let types = typesIn(tables, i);
  types.add(i.returns);
  if (i.future !== undefined) types.add(i.future);
  if (i.generator !== undefined) types.add(i.generator);
  let held = new TypeSet<Type>();
  for (const t of types)
    for (const u of valuesOf(tables.typing, known, t)) held.add(u);
  return held;
}

// Reads off every function what it holds and what goes between it and each function it runs.
function flowsOf(tables: Ref<Tables>, known: Mut<Known>): Flows {
  let flows: Flows = {
    held: [],
    links: [],
    makers: new TypeMap<Type, InstanceId[]>(),
    groupAt: new TypeMap<Type, usize>(),
    groups: [],
  };
  for (let k: usize = 0; k <= tables.arenas.instanceCount(); k++)
    flows.held.push([]);
  // What each type stored as a Dyn runs there.
  let stored = new TypeMap<Type, InstanceId[]>();
  for (const [_t, all] of known.stored)
    for (const held of all) {
      let runs = stored.get(held.type) ?? [];
      runs.push(...runsAs(tables, held));
      stored.set(held.type, runs);
    }
  for (const id of known.all.slice()) {
    const i = tables.arenas.instanceOf(id);
    const held = heldBy(tables, known, i);
    for (const t of held) {
      flows.held[id]!.push(t);
      const runs = stored.get(t);
      if (runs !== undefined) {
        let makers = flows.makers.get(t) ?? [];
        makers.push(id);
        flows.makers.set(t, makers);
        for (const to of runs)
          flows.links.push({ from: id, to, types: [], out: [], whole: true });
      }
      const body = known.bodies.get(t);
      if (body !== undefined)
        flows.links.push(ranLink(tables.typing, id, body, t));
      const kind = tables.typing.kindOf(t);
      if (kind === "class")
        for (const run of [
          tables.disposers.get(t as ClassType),
          tables.equalities.get(t as ClassType),
          tables.toJsons.get(t as ClassType)?.id,
        ])
          if (run !== undefined)
            flows.links.push({
              from: id,
              to: run,
              types: [],
              out: [],
              whole: true,
            });
    }
    let read = new Set<usize>();
    for (const s of statementsOf(tables.arenas, i))
      callLinks(tables, i, flows, read, { of: "stmt", node: s });
    let whole: InstanceId[] = [];
    for (const at of i.calls.ids())
      if (!read.has(at)) whole.push(i.calls.getById(at)!);
    for (const to of i.setters.values()) whole.push(to);
    if (i.envs !== undefined)
      for (const made of i.envs.values()) whole.push(made.of);
    if (i.made !== undefined)
      for (const uses of i.made.values())
        for (const made of uses) whole.push(made.of);
    if (i.inner !== undefined) for (const to of i.inner) whole.push(to);
    for (const to of whole)
      flows.links.push({ from: id, to, types: [], out: [], whole: true });
  }
  return flows;
}

// The link between a function holding a closure, a future or a generator and what it runs. What a
// call gave a future or a generator is on the call.
function ranLink(
  typing: Ref<Typing>,
  from: InstanceId,
  to: InstanceId,
  t: Type,
): Link {
  let link: Link = { from, to, types: [], out: [], whole: false };
  if (typeof t === "string") return link;
  const r = typing.recRef(t);
  if (r.kind === "closure") {
    for (const f of r.fields) link.types.push(f.type);
    for (const p of r.params) link.types.push(p);
    link.out.push(r.returns);
    if (r.throws !== undefined) link.out.push(r.throws!);
  } else link.out.push(t);
  return link;
}

// The calls under `n` whose arguments, receiver and result all have a type, which are all that
// goes between the two functions, with what the call throws.
function callLinks(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  flows: Mut<Flows>,
  read: Mut<Set<usize>>,
  n: AnyNode,
): void {
  forEachChild(n.clone(), (c) => callLinks(tables, i, flows, read, c));
  if (n.of !== "expr") return;
  const e = n.node;
  if (e.kind !== "call" && e.kind !== "new") return;
  const to = i.calls.get(e);
  if (to === undefined) return;
  const target = tables.arenas.instanceOf(to);
  let types: Type[] = [];
  let out: Type[] = [i.types.get(e) ?? target.returns];
  if (target.throws !== undefined) out.push(target.throws);
  if (e.args !== undefined)
    for (const a of e.args!) {
      const t = i.types.get(a);
      if (t === undefined) return;
      types.push(t);
    }
  if (e.kind === "call") {
    const c: Ref<Expr> = e.callee;
    if (c.kind === "member") {
      const t = i.types.get(c.object);
      if (t === undefined) return;
      types.push(t);
    } else if (c.kind !== "ident") return;
  }
  read.add(e.id);
  flows.links.push({ from: i.id, to, types, out, whole: false });
}

// The groups for the values of one Dyn, joined by every link one can go through both ways.
function grouped(
  typing: Ref<Typing>,
  known: Ref<Known>,
  flows: Ref<Flows>,
  dyn: DynType,
): Groups {
  let ends = new TypeSet<Type>();
  ends.add(dyn);
  for (const held of known.stored.get(dyn) ?? [])
    if (held.type !== "never") ends.add(held.type);
  let without = new TypeSet<Type>();
  let holds: (boolean | undefined)[] = [];
  let group: usize[] = [];
  for (let k: usize = 0; k < flows.held.length; k++) {
    holds.push(undefined);
    group.push(k);
  }
  let back: Link[] = [];
  for (const l of flows.links) {
    const a = rootOf(group, l.from);
    const b = rootOf(group, l.to);
    if (a === b) continue;
    let through = false;
    for (const t of l.types)
      if (!through) through = carries(typing, known, ends, without, t);
    let out = false;
    for (const t of l.out)
      if (!through && carries(typing, known, ends, without, t)) {
        out = true;
        through = takes(typing, known, t);
      }
    if (!through && l.whole) {
      if (holds[l.to] === undefined) {
        let any = false;
        for (const t of flows.held[l.to]!)
          if (!any) any = carries(typing, known, ends, without, t);
        holds[l.to] = any;
      }
      through = holds[l.to] === true;
    }
    if (through) group[a] = b;
    else if (out) back.push(l.clone());
  }
  for (let k: usize = 0; k < group.length; k++) group[k] = rootOf(group, k);
  let before = new Map<usize, usize[]>();
  for (const l of back) {
    let from = before.get(group[l.from]) ?? [];
    from.push(group[l.to]);
    before.set(group[l.from], from);
  }
  return { of: group, before };
}

// The groups whose values can get to `group`, itself among them.
function givers(groups: Ref<Groups>, group: usize): Set<usize> {
  let seen = new Set<usize>();
  let left: usize[] = [group];
  while (left.length > 0) {
    const g = left.pop()!;
    if (seen.has(g)) continue;
    seen.add(g);
    for (const b of groups.before.get(g) ?? []) left.push(b);
  }
  return seen;
}

// Whether something can be put into a value of a type and be found where the value came from: in
// what it shares or changes in place, or as an argument of something in it that is called.
function takes(typing: Ref<Typing>, known: Ref<Known>, t: Type): boolean {
  let seen = new TypeSet<Type>();
  let left: Type[] = [t];
  while (left.length > 0) {
    const u = lowered(known, left.pop()!);
    if (typeof u === "string" || seen.has(u)) continue;
    seen.add(u);
    const r = typing.recRef(u);
    if (r.kind === "closure" || r.kind === "function") {
      if (r.params.length > 0) return true;
    } else if (r.kind === "interface") {
      for (const m of r.methods) if (m.params.length > 0) return true;
    } else if (r.kind === "ref") {
      if (r.mutable) return true;
    } else if (r.kind === "generator") {
      if (r.sends !== undefined) return true;
    } else if (
      r.kind !== "dyn" &&
      r.kind !== "future" &&
      r.kind !== "object" &&
      r.kind !== "union" &&
      r.kind !== "array" &&
      r.kind !== "map" &&
      r.kind !== "literal" &&
      r.kind !== "recursive"
    )
      return true;
    left.push(...within(typing, known, u));
  }
  return false;
}

function rootOf(group: Mut<usize[]>, k: usize): usize {
  let at = k;
  while (group[at] !== at) {
    group[at] = group[group[at]!]!;
    at = group[at]!;
  }
  return at;
}

// Whether a value of a type can hold, give or be given one of the types in `ends`; `without` keeps
// the types that can't.
function carries(
  typing: Ref<Typing>,
  known: Ref<Known>,
  ends: Ref<TypeSet<Type>>,
  without: Mut<TypeSet<Type>>,
  t: Type,
): boolean {
  let seen = new TypeSet<Type>();
  let left: Type[] = [t];
  while (left.length > 0) {
    const u = lowered(known, left.pop()!);
    if (ends.has(u)) return true;
    if (typeof u === "string" || seen.has(u) || without.has(u)) continue;
    seen.add(u);
    left.push(...within(typing, known, u));
  }
  for (const u of seen) without.add(u);
  return false;
}

function within(typing: Ref<Typing>, known: Ref<Known>, t: Type): Type[] {
  if (typeof t === "string") return [];
  const r = typing.recRef(t);
  let out: Type[] = [];
  if (r.kind === "ref" || r.kind === "pointer") out.push(r.to);
  else if (r.kind === "param") {
    if (r.concrete !== undefined) out.push(r.concrete!);
  } else if (r.kind === "union") for (const m of r.members) out.push(m);
  else if (r.kind === "array" || r.kind === "fixed") out.push(r.element);
  else if (r.kind === "map") {
    out.push(r.key);
    out.push(r.value);
  } else if (
    r.kind === "interior" ||
    r.kind === "recursive" ||
    r.kind === "shared" ||
    r.kind === "block"
  )
    out.push(r.of);
  else if (r.kind === "class") {
    if (r.base !== undefined) out.push(r.base);
    // A type argument no field has may still be one its methods take or give.
    if (r.generic !== undefined) for (const a of r.generic.args) out.push(a);
  } else if (r.kind === "brand") out.push(r.base);
  else if (r.kind === "closure" || r.kind === "function") {
    for (const p of r.params) out.push(p);
    out.push(r.returns);
  } else if (r.kind === "future" || r.kind === "handle") out.push(r.gives);
  else if (r.kind === "generator") {
    out.push(r.yields);
    if (r.sends !== undefined) out.push(r.sends);
    if (r.returns !== undefined) out.push(r.returns);
  } else if (r.kind === "interface") {
    for (const m of r.methods) {
      for (const p of m.params) out.push(p);
      out.push(m.returns);
      if (m.throws !== undefined) out.push(m.throws);
    }
    const promised = typing.promiseElement(t);
    if (promised !== undefined) out.push(promised);
  } else if (r.kind === "dyn") {
    out.push(r.of);
    // An instance may be read back out of one by its class; what a closure or a future holds can't.
    for (const held of known.stored.get(t) ?? []) {
      const kind =
        typeof held.type === "string" ? "" : typing.kindOf(held.type);
      if (kind !== "closure" && kind !== "future" && kind !== "generator")
        out.push(held.type);
    }
  }
  if (
    (r.kind === "closure" ||
      r.kind === "function" ||
      r.kind === "future" ||
      r.kind === "handle" ||
      r.kind === "generator") &&
    r.throws !== undefined
  )
    out.push(r.throws!);
  for (const f of r.fields) out.push(f.type);
  return out;
}

// Reaches what a function reached runs, and gives the refusal of the first const it reads that
// only one thread may use.
function visit(
  tables: Ref<Tables>,
  known: Mut<Known>,
  w: Mut<Walk>,
  kept: Ref<Map<InstanceId, Type>>,
  k: usize,
): CompileError | undefined {
  const i = tables.arenas.instanceOf(w.steps[k]!.id);
  const from: From = { by: k, at: undefined, id: i.id };
  let first: { at: Span; target: InstanceId } | undefined = undefined;
  for (const at of i.calls.ids()) {
    const target = i.calls.getById(at)!;
    const span = i.calls.spanById(at);
    if (!kept.has(target)) reach(w, from, target);
    else if (
      span !== undefined &&
      (first === undefined || span.start < first!.at.start)
    )
      first = { at: { start: span.start, end: span.end }, target };
  }
  for (const target of i.setters.values()) reach(w, from, target);
  if (i.envs !== undefined)
    for (const made of i.envs.values()) reach(w, from, made.of);
  const types = typesIn(tables, i);
  for (const t of types) use(tables, known, w, from, t);
  return first === undefined
    ? undefined
    : refusal(tables, w, k, first!.at, first!.target, kept.get(first!.target)!);
}

function refusal(
  tables: Ref<Tables>,
  w: Ref<Walk>,
  k: usize,
  at: Ref<Span>,
  target: InstanceId,
  blocker: Type,
): CompileError {
  const i = tables.arenas.instanceOf(target);
  const kind = tables.typing.kindOf(blocker);
  // What a std class is made of isn't the program's to change, so the class itself is named.
  const own = stdHolder(tables, i.returns, blocker);
  let e = catalogued(
    "E0303",
    own !== undefined
      ? own === i.returns
        ? "check.constCrossesOwn"
        : "check.constCrosses"
      : kind === "interior"
        ? "check.constCrossesUnlocked"
        : kind === "shared"
          ? "check.constCrossesCounted"
          : "check.constCrosses",
    [
      bodyWritten(bodyOf(tables.arenas, i)).replace(/^(const|lazy) /, ""),
      tables.typing.show(own ?? blocker),
    ],
    at.start,
    at.end,
  );
  // The program's own functions on the way, from the one the task starts with.
  let names: string[] = [];
  let start: Span | undefined = undefined;
  let step: usize | undefined = k;
  while (step !== undefined) {
    const s: Ref<Step> = w.steps[step!]!;
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(s.id));
    if (!inStd(tables, b.start)) {
      if (b.closure === undefined)
        names.unshift(bodyWritten(b).replace(/^(const|lazy) /, ""));
      start = { start: b.start, end: b.end };
    }
    if (s.at !== undefined) start = { start: s.at.start, end: s.at.end };
    step = s.by;
  }
  if (start !== undefined)
    e.notes.push(
      noted(
        names.length === 0
          ? "check.constCrossesHere"
          : "check.constCrossesThrough",
        names.length === 0 ? [] : [names.join(" -> ")],
        start!.start,
        start!.end,
      ),
    );
  return e;
}

// The std class in a const's type that holds `blocker`, if one does.
function stdHolder(
  tables: Ref<Tables>,
  t: Type,
  blocker: Type,
): Type | undefined {
  let std = new TypeSet<Type>();
  for (let k: usize = 1; k <= tables.arenas.classCount(); k++) {
    const info = tables.arenas.classOf(k as ClassId);
    if (inStd(tables, tables.arenas.bodyOf(info.constructor).start))
      std.add(info.type);
  }
  for (const u of tables.typing.partsOf(t))
    if (std.has(u) && unsentPart(tables.typing, u) === blocker) return u;
  return undefined;
}
