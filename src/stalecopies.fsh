import {
  bodyOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { catalogued, noted, type CompileError } from "./diag.fsh";
import type { Expr, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { isInteger, type Type } from "./typing.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// An async arrow, a timer's callback and a stored closure own what they capture, so each takes its
// copy of a number or a string when it is made, where TypeScript's reads the variable itself. A
// change made to the variable afterwards never reaches the copy. A forward pass over each body
// follows the copies its closures took, by the variables and timers that may still run them, and
// warns about a change once something reads a copy taken before it. A closure run where it is
// written, and a nested function where it is called, is followed as part of the body around it.
// What the pass can't see, such as a closure a function keeps without being lent a place for it,
// doesn't warn.

type Place = { start: usize; end: usize };

// One closure's copy of `of`, or of a variable an earlier pass of a loop had. The closure is written
// at `made`, and `within` is the use of the function making it when that is written elsewhere.
// `holders` are the variables that may run it.
// `timer` says something else runs it later. `late` says the closure reads the copy after it first
// waits: until then a call of it reads what the variable holds, as TypeScript's does. `settles` says
// it is a timer's callback settling the 'new Promise' it is written in, which holds the copy too.
type Copied = {
  name: string;
  // What a 'shared' value would hold it in.
  kind: string;
  of: LocalId | undefined;
  at: Place;
  made: Place;
  within: Place;
  holders: LocalId[];
  timer: boolean;
  late: boolean;
  settles: boolean;
  changed: Place | undefined;
};

// The copies on the way here, by where each is made, unless control can't reach.
type State = { reached: boolean; copies: Map<string, Copied> };

// A stale copy: the change, and where the copy was taken.
type Stale = { name: string; kind: string; changed: Place; at: Place };

type Walk = {
  // The variable each closure's name for a capture stands for.
  aliases: Map<LocalId, LocalId>;
  // Closures given a name, which run where they are called: those that borrow what they capture, and
  // async ones, for the timers they set.
  named: Map<LocalId, InstanceId>;
  state: State;
  breaks: Map<usize, State>;
  continues: Map<usize, State>;
  // What each `try` around here may throw from, what returns through each `finally` around here,
  // and what the closure being followed returns.
  thrown: State[];
  finals: State[];
  returned: State;
  // How many more closures to follow. Functions calling one another at several places each would
  // otherwise be followed along every path; past this many, a stale copy is missed.
  follows: usize;
  // The closures being followed, and the use the outermost one is followed for.
  entered: InstanceId[];
  site: Place | undefined;
  // What the executors of the promises made so far settle them with.
  settlers: LocalId[];
  found: Map<usize, Stale>;
};

export function staleCopies(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let aliases = new Map<LocalId, LocalId>();
  let copied: LocalId[] = [];
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    if (i.captures === undefined || bodyOf(tables.arenas, i).start >= STD_BASE)
      continue;
    for (const [alias, from] of i.captures)
      if (from !== "this") aliases.set(alias, from);
    for (const alias of ownCopies(tables, i)) copied.push(alias);
  }
  if (copied.length === 0) return [];
  // What never changes has no stale copy.
  let vars = new Set<LocalId>();
  for (const alias of copied) {
    const of = standsFor(aliases, alias);
    if (tables.arenas.localOf(of).mutable) vars.add(of);
  }
  if (vars.size === 0) return [];
  let found = new Map<usize, Stale>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    // A closure run where it is made is followed there.
    if (i.closure !== undefined && b.async !== true && !owns(tables, i))
      continue;
    if (
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined ||
      tables.generated.has(b) ||
      !declares(tables, i, vars)
    )
      continue;
    let w: Walk = {
      aliases: aliases.clone(),
      named: new Map(),
      state: { reached: true, copies: new Map() },
      breaks: new Map(),
      continues: new Map(),
      thrown: [],
      finals: [],
      returned: nowhere(),
      follows: 2000,
      entered: [],
      site: undefined,
      settlers: [],
      found: new Map(),
    };
    stmts(tables, i, w, statementsOf(tables.arenas, i));
    timersRun(w);
    for (const [at, s] of w.found) found.set(at, s.clone());
  }
  let out: CompileError[] = [];
  for (const s of found.values()) {
    let warned = catalogued(
      "W0022",
      "warnings.staleCopy",
      [s.name, s.kind],
      s.changed.start,
      s.changed.end,
    );
    warned.notes.push(
      noted("warnings.staleCopyTaken", [s.name], s.at.start, s.at.end),
    );
    out.push(warned);
  }
  return out;
}

// The closure's names for what it holds a copy of, rather than borrows or takes over.
function ownCopies(tables: Ref<Tables>, i: Ref<Instance>): LocalId[] {
  let out: LocalId[] = [];
  if (i.captures === undefined || i.closure === undefined) return out;
  const fields = tables.typing.rec(i.closure).fields;
  let k: usize = 0;
  for (const [alias, from] of i.captures) {
    const type = fields[k]!.type;
    k++;
    if (
      from !== "this" &&
      tables.typing.isCopy(type) &&
      !tables.typing.holdsRef(type) &&
      !holds(tables, type, true)
    )
      out.push(alias);
  }
  return out;
}

function owns(tables: Ref<Tables>, i: Ref<Instance>): boolean {
  if (i.closure === undefined) return false;
  const fields = tables.typing.rec(i.closure).fields;
  return fields.some((f) => tables.typing.recOf(f.type)?.kind !== "ref");
}

// Whether a body, or a closure in it, declares one of `vars`.
function declares(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  vars: Ref<Set<LocalId>>,
): boolean {
  for (const l of i.locals.values()) if (vars.has(l)) return true;
  if (i.inner !== undefined)
    for (const c of i.inner)
      if (declares(tables, tables.arenas.instanceOf(c), vars)) return true;
  return false;
}

function standsFor(
  aliases: Ref<Map<LocalId, LocalId>>,
  given: LocalId,
): LocalId {
  let l = given;
  while (true) {
    const from = aliases.get(l);
    if (from === undefined || from === l) return l;
    l = from;
  }
}

// Whether a value of the type may still run a closure: one it holds, or with `tasks` a promise of
// one already running.
function holds(tables: Ref<Tables>, t: Type, tasks: boolean): boolean {
  if (typeof t === "string") return false;
  return tables.typing.holdsPart(t, (u) => {
    if (typeof u === "string") return false;
    const r = tables.typing.rec(u);
    if (r.kind === "closure" || r.kind === "function") return true;
    if (r.kind === "future" || r.kind === "handle") return tasks;
    return r.kind === "dyn" && (tasks || !tables.typing.isPromised(r.of));
  });
}

// Whether a value is a promise or a list of them, whatever its task holds.
function isTask(tables: Ref<Tables>, t: Type): boolean {
  let of = t;
  while (true) {
    const r = tables.typing.recOf(of);
    if (r === undefined) return false;
    if (r.kind === "array" || r.kind === "fixed") {
      of = r.element;
      continue;
    }
    if (r.kind === "dyn") return tables.typing.isPromised(r.of);
    return r.kind === "future" || r.kind === "handle";
  }
}

function nowhere(): State {
  return { reached: false, copies: new Map() };
}

function joinCopied(a: Ref<Copied>, b: Ref<Copied>): Copied {
  let out = a.clone();
  for (const h of b.holders) if (!out.holders.includes(h)) out.holders.push(h);
  if (b.of === undefined) out.of = undefined;
  if (b.timer) out.timer = true;
  if (b.late) out.late = true;
  if (!b.settles) out.settles = false;
  // The first change written, so a loop's passes settle on one.
  if (
    b.changed !== undefined &&
    (a.changed === undefined || b.changed.start < a.changed.start)
  )
    out.changed = b.changed.clone();
  return out;
}

function join(a: Ref<State>, b: Ref<State>): State {
  if (!a.reached) return b.clone();
  let out = a.clone();
  if (!b.reached) return out;
  for (const [k, c] of b.copies) {
    const mine = a.copies.get(k);
    out.copies.set(k, mine === undefined ? c.clone() : joinCopied(mine, c));
  }
  return out;
}

function same(a: Ref<State>, b: Ref<State>): boolean {
  if (a.reached !== b.reached || a.copies.size !== b.copies.size) return false;
  for (const [k, c] of a.copies) {
    const d = b.copies.get(k);
    if (
      d === undefined ||
      c.of !== d.of ||
      c.timer !== d.timer ||
      c.late !== d.late ||
      c.settles !== d.settles ||
      c.changed?.start !== d.changed?.start ||
      c.holders.length !== d.holders.length ||
      !c.holders.every((h) => d.holders.includes(h))
    )
      return false;
  }
  return true;
}

// Changes each copy `which` picks.
function update(
  w: Mut<Walk>,
  which: (c: Ref<Copied>) => boolean,
  how: (c: Mut<Copied>) => void,
): void {
  let picked: [string, Copied][] = [];
  for (const [k, c] of w.state.copies)
    if (which(c)) picked.push([k.clone(), c.clone()]);
  for (const [k, c] of picked) {
    let next = c.clone();
    how(next);
    w.state.copies.set(k, next);
  }
}

function change(w: Mut<Walk>, l: LocalId, at: Ref<Expr>): void {
  const place = { start: at.start, end: at.end };
  update(
    w,
    (c) => c.of === l && c.changed === undefined,
    (c) => {
      c.changed = place.clone();
    },
  );
}

function stale(w: Mut<Walk>, runs: (c: Ref<Copied>) => boolean): void {
  let read: Stale[] = [];
  for (const c of w.state.copies.values())
    if (c.changed !== undefined && runs(c))
      read.push({
        name: c.name.clone(),
        kind: c.kind.clone(),
        changed: c.changed.clone(),
        at: c.at.clone(),
      });
  for (const s of read) w.found.set(s.changed.start, s.clone());
}

function timersRun(w: Mut<Walk>): void {
  stale(w, (c) => c.timer);
}

// Lets go of what `l` held, except the copies `kept` names. One nothing holds any more is gone.
function release(w: Mut<Walk>, l: LocalId, kept: Ref<string[]>): void {
  let held: string[] = [];
  for (const [k, c] of w.state.copies)
    if (c.holders.includes(l) && !kept.includes(k)) held.push(k.clone());
  for (const k of held) {
    let c = w.state.copies.get(k)!.clone();
    c.holders = c.holders.filter((h) => h !== l);
    if (c.timer || c.holders.length > 0) w.state.copies.set(k, c);
    else w.state.copies.delete(k);
  }
}

// A variable declared again, as each pass of a loop declares its own, is another one from here on.
function declared(w: Mut<Walk>, l: LocalId): void {
  release(w, l, []);
  update(
    w,
    (c) => c.of === l,
    (c) => {
      c.of = undefined;
    },
  );
}

// Has `l` hold the copies `keys` name, or a timer without one.
function give(w: Mut<Walk>, keys: Ref<string[]>, l: LocalId | undefined): void {
  for (const k of keys) {
    const had = w.state.copies.get(k);
    if (had === undefined) continue;
    let c = had.clone();
    if (l === undefined) c.timer = true;
    else if (!c.holders.includes(l)) c.holders.push(l);
    w.state.copies.set(k, c);
  }
}

function localOf(
  i: Ref<Instance>,
  w: Ref<Walk>,
  id: usize,
): LocalId | undefined {
  const l = i.locals.getById(id);
  return l === undefined ? undefined : standsFor(w.aliases, l);
}

// The variable a place is reached through.
function rootOf(
  i: Ref<Instance>,
  w: Ref<Walk>,
  e: Ref<Expr>,
): LocalId | undefined {
  if (e.kind === "ident") return localOf(i, w, e.id);
  if (e.kind === "member") return rootOf(i, w, e.object);
  if (e.kind === "index") return rootOf(i, w, e.object);
  if (e.kind === "nonNull") return rootOf(i, w, e.expr);
  if (e.kind === "as") return rootOf(i, w, e.expr);
  if (e.kind === "satisfies") return rootOf(i, w, e.expr);
  return undefined;
}

// The copies a value holds: those of closures written in it, and those its variables hold. A
// promise holds only what its closure has yet to read, and what the call giving it was given.
function carried(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Ref<Walk>,
  e: Ref<Expr>,
): string[] {
  if (w.state.copies.size === 0) return [];
  const type = i.types.get(e);
  const runs =
    type === undefined || (!isTask(tables, type) && holds(tables, type, false));
  if (!runs && !holds(tables, type!, true)) return [];
  let names = new Set<LocalId>();
  namesIn(tables, i, w, { of: "expr", node: e }, names);
  let out: string[] = [];
  for (const [k, c] of w.state.copies)
    if (
      (runs || c.late) &&
      (madeIn(c, e) || c.holders.some((h) => names.has(h)))
    )
      out.push(k.clone());
  if (!runs && e.kind === "call")
    for (const a of e.args)
      for (const k of carried(tables, i, w, a))
        if (!out.includes(k)) out.push(k);
  return out;
}

function madeIn(c: Ref<Copied>, e: Ref<Expr>): boolean {
  return (
    (c.made.start >= e.start && c.made.end <= e.end) ||
    (c.within.start >= e.start && c.within.end <= e.end)
  );
}

function namesIn(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Ref<Walk>,
  n: AnyNode,
  names: Mut<Set<LocalId>>,
): void {
  if (n.of === "typeNode") return;
  if (n.of === "expr" && n.node.kind === "ident") {
    const l = localOf(i, w, n.node.id);
    if (l !== undefined) names.add(l);
    return;
  }
  if (n.of === "expr" && n.node.kind === "arrow") {
    const c = i.calls.get(n.node);
    if (c === undefined) return;
    const captures = tables.arenas.instanceOf(c).captures === undefined ? undefined : tables.arenas.instanceOf(c).captures.clone();
    if (captures !== undefined)
      for (const from of captures.values())
        if (from !== "this") names.add(standsFor(w.aliases, from));
    return;
  }
  if (n.of === "objectProp") {
    const l = localOf(i, w, n.node.id);
    if (l !== undefined) names.add(l);
  }
  forEachChild(n, (c) => namesIn(tables, i, w, c, names));
}

// Has the variable the place `e` is reached through hold copies. `this` and what a function is lent
// outlive it, so they may run them whenever it waits and once it returns.
function store(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  given: Ref<string[]>,
  e: Ref<Expr>,
): void {
  const l = rootOf(i, w, e);
  if (l !== undefined) give(w, given, l);
  if (l === undefined ? throughThis(e) : lentIn(tables, l))
    give(w, given, undefined);
}

function throughThis(e: Ref<Expr>): boolean {
  if (e.kind === "member") return throughThis(e.object);
  if (e.kind === "index") return throughThis(e.object);
  if (e.kind === "nonNull") return throughThis(e.expr);
  return e.kind === "this";
}

function lentIn(tables: Ref<Tables>, l: LocalId): boolean {
  const local = tables.arenas.localOf(l);
  return local.param && tables.typing.recOf(local.type)?.kind === "ref";
}

// Follows a closure that runs here, for the use at `at` when it is written elsewhere.
function enter(
  tables: Ref<Tables>,
  w: Mut<Walk>,
  id: InstanceId,
  at?: Place,
): void {
  if (w.follows === 0 || w.entered.includes(id)) return;
  w.follows--;
  const i = tables.arenas.instanceOf(id);
  if (bodyOf(tables.arenas, i).start >= STD_BASE) return;
  let site: Place | undefined = undefined;
  if (w.site !== undefined) site = w.site.clone();
  if (site === undefined && at !== undefined) w.site = at.clone();
  w.entered.push(id);
  const outer = w.returned.clone();
  const before = w.state.clone();
  const finals = w.finals.map((f) => f.clone());
  w.finals = [];
  w.returned = nowhere();
  stmts(tables, i, w, statementsOf(tables.arenas, i));
  w.state = join(w.state, w.returned);
  // An async closure that never finishes still gives its caller a promise.
  if (!w.state.reached && bodyOf(tables.arenas, i).async === true)
    w.state = before;
  w.returned = outer;
  w.finals = finals;
  w.entered.pop();
  w.site = site;
}

// Follows the nested function a call runs, or a use names.
function nested(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  e: Ref<Expr>,
): void {
  if (i.envs === undefined) return;
  const of = i.envs.get(e)?.of;
  if (of !== undefined) enter(tables, w, of, { start: e.start, end: e.end });
}

// A use of a variable: what it holds may run.
function use(tables: Ref<Tables>, w: Mut<Walk>, l: LocalId, at: Place): void {
  stale(w, (c) => c.holders.includes(l));
  const named = w.named.get(l);
  if (named !== undefined) enter(tables, w, named, at);
}

function closure(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  e: Ref<Extract<Expr, { kind: "arrow" }>>,
): void {
  const id = i.calls.get(e);
  if (id === undefined) return;
  const inner = tables.arenas.instanceOf(id);
  if (!e.move) copies(tables, w, e, inner);
  if (e.move || e.async || owns(tables, inner)) return;
  // A callback may run many times or not at all.
  let earlier: string[] = [];
  for (const [k, c] of w.state.copies)
    if (c.made.start >= e.start && c.made.end <= e.end) earlier.push(k.clone());
  for (const k of earlier) keepEarlier(w, k);
  let head = w.state.clone();
  while (true) {
    enter(tables, w, id);
    const next = join(head, w.state);
    if (same(head, next)) break;
    head = next.clone();
    w.state = next;
  }
  w.state = head;
}

// Sets aside what an earlier pass of a loop made at `k`, while something may still run it.
function keepEarlier(w: Mut<Walk>, k: string): void {
  const had = w.state.copies.get(k);
  if (had === undefined) return;
  let kept = had.clone();
  w.state.copies.delete(k);
  if (!kept.timer && kept.holders.length === 0) return;
  kept.made = { start: 0, end: 0 };
  kept.within = { start: 0, end: 0 };
  const older = w.state.copies.get(`${k} before`);
  if (older !== undefined) kept = joinCopied(older, kept);
  w.state.copies.set(`${k} before`, kept);
}

// Notes the copies a closure takes as it is made.
function copies(
  tables: Ref<Tables>,
  w: Mut<Walk>,
  e: Ref<Extract<Expr, { kind: "arrow" }>>,
  inner: Ref<Instance>,
): void {
  const own = ownCopies(tables, inner);
  if (own.length === 0) return;
  let after: LocalId[] = [];
  if (e.async) after = readsAfterWaiting(tables, inner);
  let within: Place = { start: e.start, end: e.end };
  if (w.site !== undefined) within = w.site.clone();
  for (const alias of own) {
    if (inner.captureUses === undefined) continue;
    const at = inner.captureUses.get(alias);
    if (at === undefined) continue;
    const of = standsFor(w.aliases, alias);
    if (!tables.arenas.localOf(of).mutable) continue;
    const k = `${e.start}:${tables.arenas.localOf(alias).id}`;
    keepEarlier(w, k);
    w.state.copies.set(k, {
      name: tables.arenas.localOf(of).name.clone(),
      kind: atomic(tables.arenas.localOf(of).type) ? "Atomic" : "Lock",
      of,
      at: { start: at.start, end: at.end },
      made: { start: e.start, end: e.end },
      within: within.clone(),
      holders: [],
      timer: false,
      late: after.includes(alias),
      settles: false,
      changed: undefined,
    });
  }
}

// Whether an 'Atomic' can hold the type, as 'new Atomic' asks.
function atomic(t: Type): boolean {
  return t === "boolean" || (isInteger(t) && t !== "i128" && t !== "u128");
}

// The captures an async closure reads after an `await`, or in a loop holding one.
function readsAfterWaiting(tables: Ref<Tables>, i: Ref<Instance>): LocalId[] {
  let seen: { waited: boolean; read: LocalId[] } = { waited: false, read: [] };
  waiting(
    tables,
    i,
    { of: "stmts", node: statementsOf(tables.arenas, i) },
    seen,
  );
  return seen.read;
}

function waiting(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  n: AnyNode,
  seen: Mut<{ waited: boolean; read: LocalId[] }>,
): void {
  if (n.of === "typeNode") return;
  if (n.of === "expr" && n.node.kind === "arrow") {
    const c = i.calls.get(n.node);
    if (c === undefined || !seen.waited) return;
    const captures = tables.arenas.instanceOf(c).captures === undefined ? undefined : tables.arenas.instanceOf(c).captures.clone();
    if (captures !== undefined)
      for (const from of captures.values())
        if (from !== "this") seen.read.push(from);
    return;
  }
  if (n.of === "stmt" && loops(n.node) && waits({ of: "stmt", node: n.node }))
    seen.waited = true;
  if (seen.waited && n.of === "expr") readLater(i, n.node.id, seen);
  if (seen.waited && n.of === "objectProp") readLater(i, n.node.id, seen);
  const waitsHere =
    n.of === "expr" && n.node.kind === "unary" && n.node.op === "await";
  forEachChild(n, (c) => waiting(tables, i, c, seen));
  if (waitsHere) seen.waited = true;
}

function readLater(
  i: Ref<Instance>,
  id: usize,
  seen: Mut<{ waited: boolean; read: LocalId[] }>,
): void {
  const l = i.locals.getById(id);
  if (l !== undefined) seen.read.push(l);
}

function loops(s: Ref<Stmt>): boolean {
  return (
    s.kind === "for" ||
    s.kind === "forOf" ||
    s.kind === "forIn" ||
    s.kind === "while" ||
    s.kind === "doWhile"
  );
}

function waits(n: AnyNode): boolean {
  if (n.of === "typeNode") return false;
  if (n.of === "expr") {
    if (n.node.kind === "arrow" || n.node.kind === "function") return false;
    if (n.node.kind === "unary" && n.node.op === "await") return true;
  }
  if (n.of === "stmt" && n.node.kind === "forOf" && n.node.await) return true;
  let found = false;
  forEachChild(n, (c) => {
    if (!found && waits(c)) found = true;
  });
  return found;
}

function stmts(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  list: Ref<Stmt[]>,
): void {
  for (const s of list) {
    if (!w.state.reached) return;
    const throws = w.thrown.length > 0 && raises(i, { of: "stmt", node: s });
    if (throws) mayThrow(w);
    stmt(tables, i, w, s);
    if (throws) mayThrow(w);
    // A copy nothing holds is gone with the statement that made it.
    if (w.entered.length > 0) continue;
    let gone: string[] = [];
    for (const [k, c] of w.state.copies)
      if (!c.timer && c.holders.length === 0) gone.push(k.clone());
    for (const k of gone) w.state.copies.delete(k);
  }
}

// Whether `n` can throw, leaving out the statements in it, which are each asked as they are
// followed: a timer set before a `try` that clears it isn't left by what throws inside.
function raises(i: Ref<Instance>, n: AnyNode): boolean {
  if (n.of === "typeNode") return false;
  if (n.of === "expr" && i.raises.getById(n.node.id) !== undefined) return true;
  if (n.of === "stmt" && i.raises.getById(n.node.id) !== undefined) return true;
  const nests = n.of === "stmt" || n.of === "switchCase";
  let found = false;
  forEachChild(n, (c) => {
    if (!found && !(nests && c.of === "stmts") && raises(i, c)) found = true;
  });
  return found;
}

// What is here may be thrown out of to the nearest `try`, or to its `finally`.
function mayThrow(w: Mut<Walk>): void {
  if (w.thrown.length === 0) return;
  const last = w.thrown.length - 1;
  w.thrown[last] = join(w.thrown[last]!, w.state);
}

function expr(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  e: Ref<Expr>,
): void {
  visit(tables, i, w, { of: "expr", node: e });
}

function stmt(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  s: Ref<Stmt>,
): void {
  switch (s.kind) {
    case "expr":
      expr(tables, i, w, s.expr);
      return;
    case "let": {
      const l = localOf(i, w, s.id);
      if (l !== undefined) declared(w, l);
      for (const d of s.declarations)
        if (d.init !== undefined) bound(tables, i, w, d.init, l);
      return;
    }
    case "if": {
      expr(tables, i, w, s.cond);
      const before = w.state.clone();
      stmts(tables, i, w, s.then);
      const then = w.state.clone();
      w.state = before;
      if (s.else !== undefined) stmts(tables, i, w, s.else);
      w.state = join(then, w.state);
      return;
    }
    case "block":
    case "unsafe":
      stmts(tables, i, w, s.body);
      return;
    case "labeled":
      stmt(tables, i, w, s.body);
      broken(w, s.id);
      return;
    case "while":
    case "doWhile":
    case "for":
    case "forOf":
    case "forIn":
      loop(tables, i, w, s);
      return;
    case "switch": {
      expr(tables, i, w, s.discriminant);
      for (const c of s.cases)
        if (c.test !== undefined) expr(tables, i, w, c.test);
      const entry = w.state.clone();
      w.state = nowhere();
      for (const c of s.cases) {
        w.state = join(w.state, entry);
        stmts(tables, i, w, c.body);
      }
      if (!s.cases.some((c) => c.test === undefined))
        w.state = join(w.state, entry);
      broken(w, s.id);
      return;
    }
    case "return": {
      if (s.value !== undefined) expr(tables, i, w, s.value);
      if (w.finals.length > 0) {
        const last = w.finals.length - 1;
        w.finals[last] = join(w.finals[last]!, w.state);
      } else {
        if (w.entered.length === 0) timersRun(w);
        w.returned = join(w.returned, w.state);
      }
      w.state = nowhere();
      return;
    }
    case "throw":
      expr(tables, i, w, s.value);
      mayThrow(w);
      w.state = nowhere();
      return;
    case "break": {
      const to = i.jumps.get(s)?.id;
      if (to !== undefined)
        w.breaks.set(to, join(w.breaks.get(to) ?? nowhere(), w.state));
      w.state = nowhere();
      return;
    }
    case "continue": {
      const to = i.jumps.get(s)?.id;
      if (to !== undefined)
        w.continues.set(to, join(w.continues.get(to) ?? nowhere(), w.state));
      w.state = nowhere();
      return;
    }
    case "try": {
      const before = w.state.clone();
      w.thrown.push(nowhere());
      const breaks = w.breaks.clone();
      const continues = w.continues.clone();
      if (s.finalizer !== undefined) {
        w.finals.push(nowhere());
        w.breaks = new Map();
        w.continues = new Map();
      }
      stmts(tables, i, w, s.block);
      let thrown = w.thrown.pop()!;
      let after = w.state.clone();
      if (s.handler !== undefined && i.caught.get(s) !== undefined) {
        // Something in the block throws, or the 'catch' would have been refused.
        if (!thrown.reached) thrown = join(before, after);
        w.state = thrown.clone();
        if (s.finalizer !== undefined) w.thrown.push(nowhere());
        stmts(tables, i, w, s.handler);
        if (s.finalizer !== undefined) thrown = w.thrown.pop()!;
        after = join(after, w.state);
      }
      w.state = after.clone();
      if (s.finalizer !== undefined) {
        const returned = w.finals.pop()!;
        const broke = w.breaks.clone();
        const continued = w.continues.clone();
        w.breaks = breaks;
        w.continues = continues;
        w.state = join(join(after, returned), thrown);
        for (const left of broke.values()) w.state = join(w.state, left);
        for (const left of continued.values()) w.state = join(w.state, left);
        stmts(tables, i, w, s.finalizer);
        // Every way out of the 'try' leaves with what the finalizer left.
        if (thrown.reached) mayThrow(w);
        for (const to of broke.keys())
          w.breaks.set(to, join(w.breaks.get(to) ?? nowhere(), w.state));
        for (const to of continued.keys())
          w.continues.set(to, join(w.continues.get(to) ?? nowhere(), w.state));
        if (returned.reached) {
          const outer = w.finals.length;
          if (outer > 0)
            w.finals[outer - 1] = join(w.finals[outer - 1]!, w.state);
          else if (w.entered.length > 0) w.returned = join(w.returned, w.state);
          else if (!after.reached) timersRun(w);
        }
        if (!after.reached) w.state = nowhere();
      }
      return;
    }
    default:
      return;
  }
}

// Gives a variable its first value.
function bound(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  init: Ref<Expr>,
  l: LocalId | undefined,
): void {
  if (init.kind === "arrow" && l !== undefined) {
    const id = i.calls.get(init);
    if (id === undefined) return;
    if (init.async) {
      if (!init.move) w.named.set(l, id);
    } else if (!owns(tables, tables.arenas.instanceOf(id))) {
      if (!init.move) w.named.set(l, id);
      return;
    }
  }
  expr(tables, i, w, init);
  if (l !== undefined) keep(tables, i, w, init, l);
}

function broken(w: Mut<Walk>, id: usize): void {
  const left = w.breaks.get(id);
  if (left === undefined) return;
  const after = join(w.state, left);
  w.breaks.delete(id);
  w.state = after;
}

function loop(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  s: Ref<
    Extract<Stmt, { kind: "while" | "doWhile" | "for" | "forOf" | "forIn" }>
  >,
): void {
  if (s.kind === "for" && s.init !== undefined) stmt(tables, i, w, s.init);
  let given: string[] = [];
  if (s.kind === "forOf" || s.kind === "forIn") {
    expr(tables, i, w, s.right);
    given = carried(tables, i, w, s.right);
  }
  let head = w.state.clone();
  let leaving = nowhere();
  while (true) {
    leaving = nowhere();
    if (s.kind === "while") leaving = tested(tables, i, w, s.cond);
    else if (s.kind === "for" && s.test !== undefined)
      leaving = tested(tables, i, w, s.test);
    else if (s.kind === "forOf" || s.kind === "forIn") {
      if (s.await) timersRun(w);
      leaving = w.state.clone();
      const each = localOf(i, w, s.left.id);
      if (each !== undefined) {
        declared(w, each);
        give(w, given, each);
      }
    }
    stmts(tables, i, w, s.body);
    const next = w.continues.get(s.id) ?? nowhere();
    w.state = join(w.state, next);
    w.continues.delete(s.id);
    if (s.kind === "doWhile") leaving = tested(tables, i, w, s.cond);
    if (s.kind === "for") {
      // Each pass has its own copy of the loop's variables, as in JavaScript.
      if (s.init !== undefined) {
        const l = localOf(i, w, s.init.id);
        if (l !== undefined) declared(w, l);
      }
      if (s.update !== undefined && w.state.reached) {
        expr(tables, i, w, s.update);
        // A loop with no test has no end for this to be counted at.
        if (raises(i, { of: "expr", node: s.update })) mayThrow(w);
      }
    }
    const back = join(head, w.state);
    if (same(back, head)) break;
    head = back.clone();
    w.state = back;
  }
  w.state = leaving;
  broken(w, s.id);
}

// Runs a loop's test, giving the state that leaves by it, which `true` never does.
function tested(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  test: Ref<Expr>,
): State {
  if (test.kind === "bool" && test.value) return nowhere();
  if (w.state.reached) expr(tables, i, w, test);
  return w.state.clone();
}

// A variable given a value holds the copies it carries, and a timer's id, or an object made with
// one, its timer's.
function keep(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  value: Ref<Expr>,
  l: LocalId,
): void {
  const timer =
    value.kind === "call" &&
    value.callee.kind === "ident" &&
    value.callee.name === "timerSet";
  if (timer || value.kind === "object") {
    update(
      w,
      (c) => c.timer && madeIn(c, value),
      (c) => {
        if (!c.holders.includes(l)) c.holders.push(l);
      },
    );
    if (timer) return;
  }
  const given = carried(tables, i, w, value);
  give(w, given, l);
}

function visit(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  n: AnyNode,
): void {
  if (n.of === "typeNode") return;
  if (n.of === "stmts") {
    stmts(tables, i, w, n.node);
    return;
  }
  if (n.of === "stmt") {
    stmt(tables, i, w, n.node);
    return;
  }
  if (n.of === "objectProp") {
    const l = localOf(i, w, n.node.id);
    if (l !== undefined)
      use(tables, w, l, { start: n.node.start, end: n.node.end });
  }
  if (n.of !== "expr") {
    forEachChild(n, (c) => visit(tables, i, w, c));
    return;
  }
  const e = n.node;
  // A variable lent as a `Mut` may be changed there.
  if (lentMutably(tables, i, e)) {
    const l = rootOf(i, w, e);
    if (l !== undefined) change(w, l, e);
  }
  switch (e.kind) {
    case "ident": {
      const l = localOf(i, w, e.id);
      if (l !== undefined) use(tables, w, l, { start: e.start, end: e.end });
      nested(tables, i, w, e);
      return;
    }
    case "arrow":
      closure(tables, i, w, e);
      return;
    case "member":
      if (!readsOnly(tables, i, w, e, e.object)) expr(tables, i, w, e.object);
      return;
    case "index":
      expr(tables, i, w, e.index);
      if (!readsOnly(tables, i, w, e, e.object)) expr(tables, i, w, e.object);
      return;
    case "update": {
      const l = rootOf(i, w, e.operand);
      if (l !== undefined) change(w, l, e);
      return;
    }
    case "assign": {
      const target: Ref<Expr> = e.target;
      if (target.kind === "index") expr(tables, i, w, target.index);
      const before = w.state.clone();
      expr(tables, i, w, e.value);
      const l = rootOf(i, w, target);
      const given = carried(tables, i, w, e.value);
      if (target.kind !== "ident") store(tables, i, w, given, target);
      if (l !== undefined) {
        if (e.op === "=" && target.kind === "ident") release(w, l, given);
        keep(tables, i, w, e.value, l);
        change(w, l, e);
      }
      if (e.op === "&&=" || e.op === "||=" || e.op === "??=")
        w.state = join(before, w.state);
      return;
    }
    case "binary": {
      expr(tables, i, w, e.left);
      const before = w.state.clone();
      expr(tables, i, w, e.right);
      if (e.op === "&&" || e.op === "||" || e.op === "??")
        w.state = join(before, w.state);
      return;
    }
    case "conditional": {
      expr(tables, i, w, e.cond);
      const before = w.state.clone();
      expr(tables, i, w, e.then);
      const then = w.state.clone();
      w.state = before;
      expr(tables, i, w, e.else);
      w.state = join(then, w.state);
      return;
    }
    case "match": {
      expr(tables, i, w, e.subject);
      const before = w.state.clone();
      let after = nowhere();
      for (const arm of e.arms) {
        w.state = before.clone();
        forEachChild({ of: "matchArm", node: arm }, (c) =>
          visit(tables, i, w, c),
        );
        after = join(after, w.state);
      }
      w.state = after;
      return;
    }
    case "unary": {
      const before = w.state.clone();
      expr(tables, i, w, e.operand);
      if (e.op !== "await") return;
      timersRun(w);
      settled(tables, i, w, e.operand);
      // What a 'new Promise' was given to settle it has run, unless it was only raced.
      const awaited: Ref<Expr> = e.operand;
      if (awaited.kind !== "call") return;
      const callee: Ref<Expr> = awaited.callee;
      const raced =
        callee.kind === "member" &&
        (callee.name === "race" || callee.name === "any");
      const inPlace =
        callee.kind === "ident" && callee.name.startsWith("promise await");
      for (const [k, c] of w.state.copies.clone())
        if ((inPlace || c.settles) && !before.copies.has(k)) {
          let run = c.clone();
          // A loser that shows something still does once the task that raced it is done.
          if (raced) run.settles = !c.timer;
          else run.timer = false;
          w.state.copies.set(k, run);
        }
      return;
    }
    case "yield":
      if (e.value !== undefined) expr(tables, i, w, e.value);
      timersRun(w);
      return;
    case "call":
      call(tables, i, w, e);
      return;
    default:
      forEachChild(n, (c) => visit(tables, i, w, c));
  }
}

// A task awaited by the variable holding it, or with others in `Promise.all`, runs no more.
function settled(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  e: Ref<Expr>,
): void {
  if (e.kind === "call") {
    const callee: Ref<Expr> = e.callee;
    if (
      callee.kind === "member" &&
      (callee.name === "all" || callee.name === "allSettled")
    )
      for (const a of e.args) settled(tables, i, w, a);
    return;
  }
  const l = rootOf(i, w, e);
  const type = i.types.get(e);
  if (l === undefined || type === undefined || !isTask(tables, type)) return;
  update(
    w,
    (c) => c.holders.includes(l),
    (c) => {
      c.holders = c.holders.filter((h) => h !== l);
      c.timer = false;
    },
  );
}

// Notes whether a timer's callback settles a 'new Promise' around it, by calling what its executor
// was given, and whether it may do anything else that shows.
function settlesIn(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Ref<Walk>,
  n: AnyNode,
  seen: Mut<{ settles: boolean; visible: boolean }>,
): void {
  if (n.of === "typeNode") return;
  if (n.of === "stmt" && n.node.kind === "function") seen.visible = true;
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "arrow") {
      const id = i.calls.get(e);
      if (id === undefined) return;
      const inner = tables.arenas.instanceOf(id);
      const body = statementsOf(tables.arenas, inner);
      settlesIn(tables, inner, w, { of: "stmts", node: body }, seen);
      return;
    }
    if (e.kind === "call") {
      const callee: Ref<Expr> = e.callee;
      const l = callee.kind === "ident" ? localOf(i, w, callee.id) : undefined;
      if (l !== undefined && w.settlers.includes(l)) seen.settles = true;
      else if (callee.kind === "member") {
        const on = i.types.get(callee.object);
        if (typeof on !== "string") seen.visible = true;
      } else if (callee.kind !== "arrow") seen.visible = true;
    }
    // Dividing by a copy that is zero panics.
    if (
      e.kind === "binary" &&
      (e.op === "/" || e.op === "%") &&
      e.right.kind !== "int" &&
      isInteger(i.types.get(e.right) ?? "void")
    )
      seen.visible = true;
    // A constructor of the program's own may print; std's, as an Error's, only makes its value.
    if (e.kind === "new") {
      const made = i.calls.get(e);
      if (
        made !== undefined &&
        bodyOf(tables.arenas, tables.arenas.instanceOf(made)).start < STD_BASE
      )
        seen.visible = true;
    }
    if (
      e.kind === "tagged" ||
      e.kind === "assign" ||
      e.kind === "update" ||
      (e.kind === "unary" && e.op === "await")
    )
      seen.visible = true;
  }
  forEachChild(n, (c) => settlesIn(tables, i, w, c, seen));
}

// Whether `e` reads a part of a variable that runs nothing, as a list's length is.
function readsOnly(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Ref<Walk>,
  e: Ref<Expr>,
  object: Ref<Expr>,
): boolean {
  const type = i.types.get(e);
  return (
    type !== undefined &&
    !holds(tables, type, true) &&
    !i.calls.has(e) &&
    rootOf(i, w, object) !== undefined
  );
}

function lentMutably(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): boolean {
  const to = i.coercions.getById(e.id);
  if (to === undefined) return false;
  const r = tables.typing.recOf(to);
  return r?.kind === "ref" && r.mutable;
}

// The methods of std's collections that run nothing they hold.
const STORING = new Set([
  "push",
  "unshift",
  "set",
  "add",
  "delete",
  "clear",
  "has",
]);

// Methods that keep a callback their receiver's type doesn't show.
const LISTENING = new Set(["addEventListener", "on", "once"]);

function call(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  w: Mut<Walk>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
): void {
  const callee: Ref<Expr> = e.callee;
  const name = callee.kind === "ident" ? callee.name.clone() : "";
  if (name === "timeout clear") {
    const l = e.args.length > 0 ? rootOf(i, w, e.args[0]!) : undefined;
    let cleared: string[] = [];
    for (const [k, c] of w.state.copies)
      if (l !== undefined && c.timer && c.holders.includes(l))
        cleared.push(k.clone());
    for (const k of cleared) w.state.copies.delete(k);
    return;
  }
  const target = i.calls.get(e);
  const method = callee.kind === "member" ? callee.name.clone() : "";
  const onto =
    callee.kind === "member" ? rootOf(i, w, callee.object) : undefined;
  if (callee.kind !== "member") expr(tables, i, w, callee);
  else if (target !== undefined || onto === undefined || !STORING.has(method))
    expr(tables, i, w, callee.object);
  const executor = name.startsWith("promise cell")
    ? i.calls.get(e.args[0]!)
    : undefined;
  if (executor !== undefined) {
    const made = tables.arenas.instanceOf(executor);
    for (const p of bodyOf(tables.arenas, made).params) {
      const l = made.locals.get(p);
      if (l !== undefined && !w.settlers.includes(l)) w.settlers.push(l);
    }
  }
  for (const a of e.args) expr(tables, i, w, a);
  // One given something is a task group's, which waits for what it starts.
  if (
    callee.kind === "arrow" &&
    callee.async &&
    !callee.move &&
    e.args.length === 0
  ) {
    const run = i.calls.get(callee);
    if (run !== undefined) enter(tables, w, run);
  }
  nested(tables, i, w, e);
  // A task group's `spawn` starts a task as the global one does.
  if (
    name === "timerSet" ||
    name === "spawn" ||
    name === "blocking spawn" ||
    (method === "spawn" && target === undefined)
  ) {
    let settling = { settles: false, visible: false };
    if (name === "timerSet" && w.settlers.length > 0)
      settlesIn(tables, i, w, { of: "expr", node: e.args[0]! }, settling);
    for (const a of e.args) {
      const given = carried(tables, i, w, a);
      if (settling.settles)
        update(
          w,
          (c) => madeIn(c, a),
          (c) => {
            c.late = true;
            c.settles = true;
          },
        );
      // One that only settles its promise shows nothing until that is awaited.
      if (!settling.settles || settling.visible) give(w, given, undefined);
    }
    return;
  }
  // An aborted signal calls no listener again, and an emptied list holds nothing.
  if (
    (method === "abort" || method === "clear") &&
    target === undefined &&
    onto !== undefined
  )
    release(w, onto, []);
  if (target !== undefined && onto !== undefined) {
    const self = bodyOf(tables.arenas, tables.arenas.instanceOf(target)).self === undefined ? undefined : bodyOf(tables.arenas, tables.arenas.instanceOf(target)).self.clone();
    if (self !== undefined && self.mutable) change(w, onto, e);
  }
  let given: string[] = [];
  for (const a of e.args)
    for (const k of carried(tables, i, w, a)) given.push(k);
  if (given.length === 0) return;
  // `process.on` calls its listener whenever something waits.
  if (
    target !== undefined &&
    stdModuleAt(
      tables.files,
      bodyOf(tables.arenas, tables.arenas.instanceOf(target)).start,
    ) === "std:process"
  )
    give(w, given, undefined);
  // What the call is lent to keep things in may keep the closures it is given.
  if (callee.kind === "member") {
    const type = i.types.get(callee.object);
    if (
      LISTENING.has(method) ||
      (type !== undefined && holds(tables, pointed(tables, type), true))
    )
      store(tables, i, w, given, callee.object);
  }
  for (const a of e.args) {
    const type = i.coercions.getById(a.id) ?? i.types.get(a);
    if (type === undefined) continue;
    const r = tables.typing.recOf(type);
    if (r?.kind === "ref" && r.mutable && holds(tables, r.to, true))
      store(tables, i, w, given, a);
  }
}

function pointed(tables: Ref<Tables>, t: Type): Type {
  const r = tables.typing.recOf(t);
  return r?.kind === "ref" ? r.to : t;
}
