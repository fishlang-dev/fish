import {
  bodyOf,
  lentOnOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
  type Narrowing,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { bodyWritten, integerMethod, membersOf } from "./context.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { category, literalValue, ofKind, typeofTest } from "./narrow.fsh";
import { walk } from "./nodes.fsh";
import type { AnyNode } from "./walk.fsh";
import type { Expr, ObjectProp, Pattern, Span, Stmt } from "./parser.fsh";
import {
  integerInfo,
  isInteger,
  isNumeric,
  range,
  type Integer,
  TypeSet,
  type ClassType,
  type Type,
} from "./typing.fsh";

// `@noPanic` functions, proven unable to panic by reasoning about the ranges of their integers.
// Each integer local carries the least and greatest values it can hold, values a check ruled out,
// and how far below an array's length it stays; each array its least length. Conditions narrow
// both branches, loops run to a fixpoint, and every operation codegen guards with a panic must be
// shown not to reach it. Proofs hold for debug builds, where overflow panics, so the mark means
// the same in release.

// The most elements an array, or code units a string, can hold.
const MAX_LENGTH = 1n << 62n;
// Past any bound a type has: a bigint's, and a bound a loop widened away.
const HUGE = 1n << 200n;
// The largest bound a bigint is given: one past it, as arithmetic on HUGE leaves, is no bound.
const SETTLED = 1n << 190n;

// That a value is at most the length of the array named `key`, plus `by`.
type Below = { key: string; by: bigint };
// What is known of an integer: its least and greatest values, values within those it can't be,
// and how it stands to arrays' lengths.
type Known = { lo: bigint; hi: bigint; not: bigint[]; below: Below[] };
type Fact = { local: LocalId; known: Known };
type Length = { key: string; least: bigint };
// `held` are the locals in scope whose drop may panic, and `gone` the places, named as arrays are,
// that hold nothing to drop: moved out of, or null.
type State = {
  facts: Fact[];
  lengths: Length[];
  held: LocalId[];
  gone: string[];
};
type Jump = { target: usize; state: State };
// A match arm's block being run, whose `return` gives the arm's value: the state after the
// `return`s so far, the locals held around the match, and whether its value is kept and lent.
type Arm = {
  after: State | undefined;
  held: LocalId[];
  kept: boolean;
  lends: boolean;
};

// One body's proof: what it is called, the first place it may panic, and the states `break` and
// `continue` carry to the statements they jump to. While `quiet`, nothing is refused: a
// condition's operands are read again only to narrow.
// `labels` are the labeled statements around the next loop, whose jumps it takes as its own.
// `implicit`: the body is one the language calls by itself, such as a disposer. It can't be marked,
// so what it calls needn't be either and is proven in turn.
// `changed` names every place given a new value or lent to be changed, in order, "*" for any.
// `kept` are the expressions whose value something owns once they are done, and `lends` those whose
// mutable reference something may keep. `pending` counts the values made for the expression being
// read that an error raised now would drop.
// `trying` are the locals held around the innermost `try` with a `catch`, and `thrown` the state
// its `catch` is reached in.
// `proofs` and `drops` are what is already known of implicit callees and of types' drops.
type Prover = {
  name: string;
  refusal: CompileError | undefined;
  quiet: boolean;
  breaks: Jump[];
  continues: Jump[];
  labels: usize[];
  implicit: boolean;
  changed: string[];
  kept: Set<usize>;
  lends: Set<usize>;
  pending: usize;
  arm: Arm | undefined;
  trying: LocalId[] | undefined;
  thrown: State | undefined;
  proofs: { id: InstanceId; holds: boolean }[];
  drops: { type: string; risky: boolean }[];
  signalSafe: boolean;
};

function prover(
  name: string,
  implicit: boolean,
  signalSafe: boolean = false,
): Prover {
  return {
    name,
    refusal: undefined,
    quiet: false,
    breaks: [],
    continues: [],
    labels: [],
    implicit,
    changed: [],
    kept: new Set<usize>(),
    lends: new Set<usize>(),
    pending: 0,
    arm: undefined,
    trying: undefined,
    thrown: undefined,
    proofs: [],
    drops: [],
    signalSafe,
  };
}

// Proves a `@signalSafe` instance unable to panic, allowing signal-safe callees, allowlisted
// foreign calls, pointer intrinsics, and `Atomic` operations (all validated by `checkSignalSafe`).
export function proveSignalSafePanicFree(
  tables: Ref<Tables>,
  id: InstanceId,
): CompileError | undefined {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
  let p = prover(bodyWritten(b), false, true);
  prove(p, tables, id);
  return p.refusal;
}

// Proves every compiled `@noPanic` instance unable to panic, throwing at the first place one may.
/** @throws {CompileError} */
export function checkNoPanic(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  let first: CompileError | undefined = undefined;
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (b.noPanic !== true) continue;
    let p = prover(bodyWritten(b), false);
    prove(p, tables, id);
    if (
      p.refusal !== undefined &&
      (first === undefined || p.refusal!.start < first!.start)
    )
      first = p.refusal;
  }
  if (first !== undefined) throw first!;
}

// Reads one instance's body, its parameters dropped when it ends.
function prove(p: Mut<Prover>, tables: Ref<Tables>, id: InstanceId): void {
  const i = tables.arenas.instanceOf(id);
  const b = bodyOf(tables.arenas, i);
  let start: State = { facts: [], lengths: [], held: [], gone: [] };
  for (const param of b.params) {
    const local = i.locals.getById(param.id);
    if (local !== undefined) hold(p, tables, start, local!);
  }
  // A closure owning what it captures drops it as its own.
  if (b.closure !== undefined && b.closure!.move && i.captures !== undefined)
    for (const alias of i.captures!.keys()) hold(p, tables, start, alias);
  if (b.self !== undefined && b.self!.owned === true) {
    const type = b.self!.type;
    if (risky(p, tables, type)) refuse(p, b, "nopanic.drop", ["this"]);
  }
  let end = run(p, tables, i, start, statementsOf(tables.arenas, i));
  if (end !== undefined) leave(p, tables, end!, [], b);
}

// Whether a function the language calls by itself can't panic: marked, or proven here.
function proven(p: Mut<Prover>, tables: Ref<Tables>, id: InstanceId): boolean {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
  if (b.noPanic === true) return true;
  const known = p.proofs.find((x) => x.id === id);
  if (known !== undefined) return known!.holds;
  if (
    b.foreign === true ||
    b.probe === true ||
    b.js !== undefined ||
    b.rust !== undefined ||
    b.closure !== undefined ||
    b.env !== undefined
  )
    return false;
  // One that runs itself again can't panic there if nothing else in it can.
  const [mark, dropped] = [p.proofs.length, p.drops.length];
  p.proofs.push({ id, holds: true });
  let inner = prover(bodyWritten(b), true);
  inner.proofs = p.proofs.splice(0);
  inner.drops = p.drops.splice(0);
  prove(inner, tables, id);
  p.proofs = inner.proofs.splice(0);
  p.drops = inner.drops.splice(0);
  if (inner.refusal === undefined) return true;
  // What was proven meanwhile may have rested on it.
  const proofs = p.proofs.splice(mark as i64).filter((x) => !x.holds);
  const drops = p.drops.splice(dropped as i64).filter((x) => x.risky);
  p.proofs.push(...proofs, { id, holds: false });
  p.drops.push(...drops);
  return false;
}

// Whether a const made on its first read can't panic there: its initializer, which calls nothing
// but std's reads of the process, and the consts it reads that are `made` on their first read too.
export function makingProven(
  tables: Ref<Tables>,
  id: InstanceId,
  made: Ref<Set<InstanceId>>,
  startUp: Ref<Set<InstanceId>>,
): boolean {
  let p = prover("", true);
  const i = tables.arenas.instanceOf(id);
  for (const at of i.calls.ids()) {
    const read = i.calls.getById(at)!;
    if (startUp.has(read)) return false;
    if (made.has(read) && !makingProven(tables, read, made, startUp))
      return false;
    p.proofs.push({ id: read, holds: true });
  }
  prove(p, tables, id);
  return p.refusal === undefined;
}

// Refuses with the message `key`, which names the function first and then `args`.
function refuse(
  p: Mut<Prover>,
  at: Ref<Span>,
  key: string,
  args: string[] = [],
): void {
  if (p.quiet || p.refusal !== undefined) return;
  p.refusal = catalogued("E0609", key, [p.name, ...args], at.start, at.end);
}

// Refuses with the message `key` saying `k`'s one value after `args`, or `key` with `Range` saying
// its least and greatest.
function refuseRanged(
  p: Mut<Prover>,
  at: Ref<Span>,
  key: string,
  args: string[],
  k: Ref<Known>,
): void {
  if (k.lo === k.hi) refuse(p, at, key, [...args, shown(k.lo)]);
  else refuse(p, at, `${key}Range`, [...args, shown(k.lo), shown(k.hi)]);
}

const plain = (lo: bigint, hi: bigint): Known => ({
  lo,
  hi,
  not: [],
  below: [],
});
const noBelow = (): Below[] => [];
const least = (a: bigint, b: bigint): bigint => (a < b ? a : b);
const most = (a: bigint, b: bigint): bigint => (a > b ? a : b);
const abs = (a: bigint): bigint => (a < 0n ? -a : a);
const lowest = (xs: Ref<bigint[]>): bigint =>
  xs.reduce((a, b) => least(a, b), xs[0]!);
const highest = (xs: Ref<bigint[]>): bigint =>
  xs.reduce((a, b) => most(a, b), xs[0]!);

function copyKnown(k: Ref<Known>): Known {
  return {
    lo: k.lo,
    hi: k.hi,
    not: [...k.not],
    below: k.below.map((b) => ({ key: b.key, by: b.by })),
  };
}

function copyState(s: Ref<State>): State {
  return {
    facts: s.facts.map((f) => ({ local: f.local, known: copyKnown(f.known) })),
    lengths: s.lengths.map((l) => ({ key: l.key, least: l.least })),
    held: [...s.held],
    gone: [...s.gone],
  };
}

// A bigint's bounds, one past what is kept taken as none.
function settled(k: Known): Known {
  let out = k;
  if (out.hi > SETTLED) out.hi = HUGE;
  else if (out.hi < -SETTLED) out.hi = -SETTLED;
  if (out.lo < -SETTLED) out.lo = -HUGE;
  else if (out.lo > SETTLED) out.lo = SETTLED;
  return out;
}

// A known value with the values outside `lo..hi` and at its ends that it can't be taken off; an
// undefined result is a value no state reaches.
function tidy(k: Known): Known | undefined {
  if (k.lo > k.hi) return undefined;
  let out = settled(k);
  while (out.lo <= out.hi && out.not.includes(out.lo)) out.lo = out.lo + 1n;
  while (out.lo <= out.hi && out.not.includes(out.hi)) out.hi = out.hi - 1n;
  if (out.lo > out.hi) return undefined;
  const [lo, hi] = [out.lo, out.hi];
  out.not = out.not.filter((v) => v > lo && v < hi);
  return out;
}

// What both of two known values allow.
function meet(a: Ref<Known>, b: Ref<Known>): Known | undefined {
  let below = a.below.map((x) => ({ key: x.key, by: x.by }));
  for (const x of b.below) {
    const at = below.findIndex((y) => y.key === x.key);
    if (at < 0) below.push({ key: x.key, by: x.by });
    else below[at as usize]!.by = least(below[at as usize]!.by, x.by);
  }
  return tidy({
    lo: most(a.lo, b.lo),
    hi: least(a.hi, b.hi),
    not: [...a.not, ...b.not],
    below,
  });
}

// What either of two known values allows.
function hull(a: Ref<Known>, b: Ref<Known>): Known {
  let below: Below[] = [];
  for (const x of a.below) {
    const other = b.below.find((y) => y.key === x.key);
    if (other !== undefined)
      below.push({ key: x.key, by: most(x.by, other!.by) });
  }
  return {
    lo: least(a.lo, b.lo),
    hi: most(a.hi, b.hi),
    not: a.not.filter((v) => b.not.includes(v)),
    below,
  };
}

function join(a: State | undefined, b: State | undefined): State | undefined {
  if (a === undefined) return b;
  if (b === undefined) return a;
  let facts: Fact[] = [];
  for (const f of a!.facts) {
    const other = b!.facts.find((g) => g.local === f.local);
    if (other !== undefined)
      facts.push({ local: f.local, known: hull(f.known, other!.known) });
  }
  let lengths: Length[] = [];
  for (const l of a!.lengths) {
    const other = b!.lengths.find((m) => m.key === l.key);
    if (other !== undefined)
      lengths.push({ key: l.key, least: least(l.least, other!.least) });
  }
  let held = [...a!.held];
  for (const l of b!.held) if (!held.includes(l)) held.push(l);
  const gone = a!.gone.filter((k) => b!.gone.includes(k));
  return { facts, lengths, held, gone };
}

// Whether `a` knows at least everything `b` does.
function within(a: Ref<State> | undefined, b: Ref<State> | undefined): boolean {
  if (a === undefined) return true;
  if (b === undefined) return false;
  for (const g of b!.facts) {
    const f = a!.facts.find((x) => x.local === g.local);
    if (f === undefined || f!.known.lo < g.known.lo || f!.known.hi > g.known.hi)
      return false;
    if (!g.known.not.every((v) => f!.known.not.includes(v))) return false;
    for (const x of g.known.below) {
      const y = f!.known.below.find((z) => z.key === x.key);
      if (y === undefined || y!.by > x.by) return false;
    }
  }
  for (const m of b!.lengths) {
    const l = a!.lengths.find((x) => x.key === m.key);
    if (l === undefined || l!.least < m.least) return false;
  }
  return (
    b!.gone.every((k) => a!.gone.includes(k)) &&
    a!.held.every((l) => b!.held.includes(l))
  );
}

// `next` with each bound that grew past `head`'s pushed past every type's range.
function widen(head: Ref<State>, next: Ref<State>): State {
  let out = copyState(next);
  for (let at: usize = 0; at < out.facts.length; at++) {
    const local = out.facts[at]!.local;
    const h = head.facts.find((x) => x.local === local);
    if (h === undefined) continue;
    let k = copyKnown(out.facts[at]!.known);
    if (k.hi > h!.known.hi) k.hi = HUGE;
    if (k.lo < h!.known.lo) k.lo = -HUGE;
    k.below = k.below.filter((x) =>
      h!.known.below.some((y) => y.key === x.key && y.by === x.by),
    );
    out.facts[at]!.known = k;
  }
  out.lengths = out.lengths.filter((l) =>
    head.lengths.some((m) => m.key === l.key && m.least === l.least),
  );
  return out;
}

function factOf(s: Ref<State>, local: LocalId): Known | undefined {
  const f = s.facts.find((x) => x.local === local);
  return f === undefined ? undefined : copyKnown(f!.known);
}

function setFact(s: Mut<State>, local: LocalId, k: Known | undefined): void {
  s.facts = s.facts.filter((f) => f.local !== local);
  if (k !== undefined) s.facts.push({ local, known: k! });
}

function leastLength(s: Ref<State>, key: string): bigint {
  const l = s.lengths.find((x) => x.key === key);
  return l === undefined ? 0n : l!.least;
}

function setLength(s: Mut<State>, key: string, n: bigint): void {
  if (n <= leastLength(s, key)) return;
  s.lengths = s.lengths.filter((l) => l.key !== key);
  s.lengths.push({ key, least: n });
}

// Whether the place named `k` is one of `keys` or inside one.
function touched(k: string, keys: Ref<string[]>): boolean {
  return keys.some((c) => c === "*" || k === c || k.startsWith(`${c}.`));
}

function drain(s: Mut<State>, keys: Ref<string[]>): void {
  s.facts = s.facts.filter((f) => !touched(String(f.local), keys));
  s.lengths = s.lengths.filter((l) => !touched(l.key, keys));
  s.gone = s.gone.filter((k) => !touched(k, keys));
  for (let at: usize = 0; at < s.facts.length; at++)
    s.facts[at]!.known.below = s.facts[at]!.known.below.filter(
      (b) => !touched(b.key, keys),
    );
}

// Forgets what is known of the place named `key` and those inside it, which changed or may from
// now on.
function forget(p: Mut<Prover>, s: Mut<State>, key: string): void {
  p.changed.push(key);
  drain(s, [key]);
}

// `k` without what it says of the lengths of arrays that changed since `mark`.
function since(p: Ref<Prover>, k: Ref<Known>, mark: usize): Known {
  const keys = p.changed.slice(mark as i64);
  let out = copyKnown(k);
  out.below = out.below.filter((b) => !touched(b.key, keys));
  return out;
}

// The values a type's integers hold, refinements and literals included, or undefined for a type
// that isn't an integer's.
function typeRange(tables: Ref<Tables>, t: Type): Known | undefined {
  if (t === "bigint") return plain(-HUGE, HUGE);
  if (isInteger(t)) {
    const [lo, hi] = range(t);
    return plain(lo, hi);
  }
  if (typeof t === "string") return undefined;
  const r = tables.typing.recRef(t as Exclude<Type, string>);
  if (r.kind === "literal")
    return typeof r.value === "bigint"
      ? plain(r.value as bigint, r.value as bigint)
      : undefined;
  if (r.kind === "ref") return typeRange(tables, r.to);
  if (r.kind === "brand") {
    const base = typeRange(tables, r.base);
    if (
      base === undefined ||
      r.refine === undefined ||
      r.refine!.range === undefined
    )
      return base;
    return plain(
      most(base!.lo, r.refine!.range!.min),
      least(base!.hi, r.refine!.range!.max),
    );
  }
  if (r.kind === "union") {
    let out: Known | undefined = undefined;
    for (const m of r.members) {
      const k = typeRange(tables, m);
      if (k === undefined) return undefined;
      out = out === undefined ? k : hull(out!, k!);
    }
    return out;
  }
  return undefined;
}

// The integer type an operation on values of type `t` works in, whose range it panics outside:
// a refinement's base, and i64 for a literal.
function integerOf(tables: Ref<Tables>, t: Type): Num | undefined {
  if (t === "bigint") return "bigint";
  if (isInteger(t)) return t;
  if (typeof t === "string") return undefined;
  const r = tables.typing.recRef(t as Exclude<Type, string>);
  if (r.kind === "literal")
    return typeof r.value === "bigint" ? "i64" : undefined;
  if (r.kind === "ref") return integerOf(tables, r.to);
  if (r.kind === "brand") return integerOf(tables, r.base);
  return undefined;
}

// An integer type, or a bigint's.
type Num = Integer | "bigint";

function limitsOf(name: Num): Known {
  if (name === "bigint") return plain(-HUGE, HUGE);
  const [lo, hi] = range(name);
  return plain(lo, hi);
}

function typeOf(i: Ref<Instance>, e: Ref<Expr>): Type | undefined {
  return i.types.get(e);
}

function shown(v: bigint): string {
  return v >= HUGE ? "unbounded" : v <= -HUGE ? "unbounded" : String(v);
}

// The result of an operation in `name`'s type, refused when it may fall outside that type.
// `what` names the operation, as the end of its message's key.
function fits(
  p: Mut<Prover>,
  at: Ref<Span>,
  name: Num,
  k: Known,
  what: string,
): Known {
  if (name === "bigint") return settled(k);
  const limits = limitsOf(name);
  if (k.lo < limits.lo || k.hi > limits.hi)
    refuseRanged(p, at, `nopanic.overflow${what}`, [name], k);
  return {
    lo: most(k.lo, limits.lo),
    hi: least(k.hi, limits.hi),
    not: [],
    below: k.below,
  };
}

function shifted(k: Ref<Known>, by: bigint): Below[] {
  return k.below.map((b) => ({ key: b.key, by: b.by + by }));
}

// The name an array, a string or one of their fields is known by across a body: a local's id,
// `this`, then each field. What a `shared` value or a Dyn holds has none: another owner may change
// it at any time.
function keyOf(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): string | undefined {
  if (e.kind === "this") return "this";
  if (e.kind === "ident") {
    const local = i.locals.get(e);
    return local === undefined ? undefined : String(local);
  }
  if (e.kind === "member" && !e.optional && !i.calls.has(e)) {
    const held = typeOf(i, e.object);
    if (held === undefined) return undefined;
    const kind = tables.typing.kindOf(bare(tables, held!));
    if (kind === "shared" || kind === "dyn" || kind === "interior")
      return undefined;
    const inner = keyOf(tables, i, e.object);
    return inner === undefined ? undefined : `${inner!}.${e.name}`;
  }
  if (e.kind === "nonNull" || e.kind === "satisfies" || e.kind === "unsafe")
    return keyOf(tables, i, e.expr);
  return undefined;
}

// The places a change to `e`, or through a reference to it, may reach: "*" for any, when which it
// is isn't known, and none for what has no name, as an array's element or a value just made.
function reached(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): string[] {
  const key = keyOf(tables, i, e);
  if (key !== undefined) return [key!];
  switch (e.kind) {
    case "member":
      return i.calls.has(e) ? ["*"] : reached(tables, i, e.object);
    case "as":
    case "nonNull":
    case "satisfies":
    case "unsafe":
      return reached(tables, i, e.expr);
    case "conditional":
      return [...reached(tables, i, e.then), ...reached(tables, i, e.else)];
    case "ident":
    case "index":
    case "call":
    case "new":
    case "array":
    case "object":
    case "arrow":
    case "function":
    case "string":
    case "template":
      return [];
    default:
      return ["*"];
  }
}

// A type without the references it is reached through, and what a recursive one stands for.
function bare(tables: Ref<Tables>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = tables.typing.recRef(t as Exclude<Type, string>);
  if (r.kind === "ref") return bare(tables, r.to);
  return r.kind === "recursive" ? bare(tables, r.of) : t;
}

function isNull(i: Ref<Instance>, e: Ref<Expr>): boolean {
  return typeOf(i, e) === "null";
}

// Whether a value holds a mutable reference, through which what it was made from can change.
function holdsMut(tables: Ref<Tables>, t: Type): boolean {
  return tables.typing.holdsPart(t, (u) => {
    if (typeof u === "string") return false;
    const r = tables.typing.recRef(u);
    return r.kind === "ref" && r.mutable;
  });
}

// Whether dropping a value of a type runs code that may panic: a disposer not proven, a `finally`
// a generator or a future stopped inside, or a Rust value's own drop.
function risky(p: Mut<Prover>, tables: Ref<Tables>, t: Type): boolean {
  if (typeof t === "string") return false;
  const key = tables.typing.keyId(t);
  const known = p.drops.find((x) => x.type === key);
  if (known !== undefined) return known!.risky;
  let disposers: InstanceId[] = [];
  let unknown = false;
  let hidden = false;
  let promised = false;
  let inner: Type[] = [t];
  let seen = new TypeSet<Type>();
  while (inner.length > 0) {
    const next = inner.pop()!;
    if (seen.has(next)) continue;
    seen.add(next);
    tables.typing.holdsPart(next, (u) => {
      if (typeof u === "string") return false;
      const r = tables.typing.recRef(u);
      if (r.kind === "class") {
        if (r.rust !== undefined) unknown = true;
        if (r.disposes === true) {
          const own = tables.disposers.get(u as ClassType);
          if (own === undefined) unknown = true;
          else disposers.push(own!);
        }
      } else if (r.kind === "generator" || r.kind === "future") {
        if (r.finalizes === true) unknown = true;
      } else if (r.kind === "shared" || r.kind === "block") inner.push(r.of);
      else if (r.kind === "handle") inner.push(r.gives);
      else if (r.kind === "dyn") {
        hidden = true;
        if (tables.typing.promiseElement(r.of) !== undefined) promised = true;
      }
      return false;
    });
  }
  // What a Dyn holds isn't known here. Only a boxed promise may hold what has a disposer, but any
  // may hold a generator stopped inside a `try`.
  if (hidden) unknown = unknown || finalizing(tables, promised);
  if (promised) for (const id of tables.disposing) disposers.push(id);
  const out = unknown || disposers.some((id) => !proven(p, tables, id));
  p.drops.push({ type: key, risky: out });
  return out;
}

// Whether the program has a generator, or with `futures` an async function, that can stop inside a
// `try` with a `finally`.
function finalizing(tables: Ref<Tables>, futures: boolean): boolean {
  for (let at: usize = 1; at <= tables.arenas.instanceCount(); at++) {
    const i = tables.arenas.instanceOf(at as InstanceId);
    let made: (Type | undefined)[] = [i.generator];
    if (futures) made.push(i.future);
    for (const t of made) {
      if (t === undefined) continue;
      const r = tables.typing.recRef(t! as Exclude<Type, string>);
      if (
        (r.kind === "generator" || r.kind === "future") &&
        r.finalizes === true
      )
        return true;
    }
  }
  return false;
}

// Whether the place named `key` may hold something whose drop may panic.
function alive(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  s: Ref<State>,
  key: string,
  t: Type,
): boolean {
  if (s.gone.includes(key) || !risky(p, tables, t)) return false;
  const held = bare(tables, t);
  if (typeof held === "string") return false;
  const r = tables.typing.recRef(held as Exclude<Type, string>);
  const parted =
    r.kind === "object" ||
    (r.kind === "class" &&
      !tables.typing.disposable(held) &&
      (r.base === undefined || !risky(p, tables, r.base!)));
  if (!parted) return true;
  return r.fields.some((f) => alive(p, tables, s, `${key}.${f.name}`, f.type));
}

// Whether a value of type `from` made into one of type `to` drops a part whose drop may panic.
function loses(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  from: Type,
  to: Type,
  depth: usize = 0,
): boolean {
  if (from === to || !risky(p, tables, from)) return false;
  if (depth > 8 || !risky(p, tables, to)) return true;
  const [a, b] = [bare(tables, from), bare(tables, to)];
  if (a === b || typeof a === "string" || typeof b === "string") return false;
  const f = tables.typing.recRef(a as Exclude<Type, string>);
  const g = tables.typing.recRef(b as Exclude<Type, string>);
  if (g.kind === "union") {
    if (g.members.includes(a)) return false;
    if (f.kind !== "union")
      return g.members.some(
        (m) => typeof m !== "string" && loses(p, tables, a, m, depth + 1),
      );
  }
  if (f.kind === "union")
    return f.members.some((m) => loses(p, tables, m, b, depth + 1));
  if (f.kind === "class" && g.kind === "class") return true;
  if (f.kind !== "object" && f.kind !== "class") return false;
  if (f.kind === "class" && f.base !== undefined && risky(p, tables, f.base!))
    return true;
  return f.fields.some((x) => {
    const y = g.fields.find((z) => z.name === x.name);
    return y === undefined
      ? risky(p, tables, x.type)
      : loses(p, tables, x.type, y!.type, depth + 1);
  });
}

// Records a local declared, when it owns what may panic as it is dropped.
function hold(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  s: Mut<State>,
  local: LocalId,
): void {
  if (!risky(p, tables, tables.arenas.localOf(local).type)) return;
  if (!s.held.includes(local)) s.held.push(local);
}

// Leaves the scopes of the locals held that `outer` hasn't, which drops what they still hold.
function leave(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  s: Mut<State>,
  outer: Ref<LocalId[]>,
  at: Ref<Span>,
): void {
  for (const local of s.held) {
    if (outer.includes(local)) continue;
    const l = tables.arenas.localOf(local);
    if (alive(p, tables, s, String(local), l.type))
      refuse(p, at, "nopanic.drop", [l.name]);
  }
  s.held = s.held.filter((l) => outer.includes(l));
}

// An error raised: what the expression being read made so far and the locals of the scopes it
// leaves are dropped on the way.
function raise(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  raising: Ref<Expr | Stmt>,
): void {
  if (p.quiet) return;
  const at = { start: raising.start, end: raising.end };
  const via = i.raises.get(raising)?.via;
  if (via !== undefined && !proven(p, tables, via!))
    refuse(p, at, "nopanic.from");
  if (p.pending > 0) refuse(p, at, "nopanic.dropValue");
  let out = copyState(s);
  const outer: LocalId[] = p.trying === undefined ? [] : [...p.trying!];
  leave(p, tables, out, outer, at);
  if (p.trying !== undefined) p.thrown = join(p.thrown.clone(), out);
}

// Marks what an expression gives as going to a place of type `to`, which owns it and may keep a
// mutable reference in it; with no type, any place.
function hand(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  e: Ref<Expr>,
  to: Type | undefined,
): void {
  const kept = to === undefined || risky(p, tables, to!);
  const lends = to === undefined || holdsMut(tables, to!);
  if (kept || lends) handed(p, e, kept, lends);
}

function handed(
  p: Mut<Prover>,
  e: Ref<Expr>,
  kept: boolean,
  lends: boolean,
): void {
  if (kept) p.kept.add(e.id);
  if (lends) p.lends.add(e.id);
  switch (e.kind) {
    case "conditional":
      handed(p, e.then, kept, lends);
      handed(p, e.else, kept, lends);
      return;
    case "as":
    case "satisfies":
    case "nonNull":
    case "unsafe":
      handed(p, e.expr, kept, lends);
      return;
    case "sequence":
      if (e.exprs.length > 0)
        handed(p, e.exprs[e.exprs.length - 1]!, kept, lends);
      return;
    case "pipe":
      handed(p, e.body, kept, lends);
      return;
    case "binary":
      if (e.op === "??") {
        handed(p, e.left, kept, lends);
        handed(p, e.right, kept, lends);
      }
      return;
    case "spread":
      handed(p, e.value, kept, lends);
      return;
    default:
      return;
  }
}

// Whether an expression gives on the value of one inside it, which answers for it.
function passes(e: Ref<Expr>): boolean {
  switch (e.kind) {
    case "conditional":
    case "as":
    case "satisfies":
    case "nonNull":
    case "unsafe":
    case "sequence":
    case "pipe":
    case "match":
    case "spread":
    case "assign":
    case "update":
    case "destructure":
      return true;
    case "binary":
      return e.op === "??";
    default:
      return false;
  }
}

// Each `equals` of a class's own that comparing values of a type may run must be proven.
function compares(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  t: Type | undefined,
  at: Ref<Span>,
): void {
  if (t === undefined || p.quiet) return;
  let run: InstanceId[] = [];
  tables.typing.holdsPart(
    t!,
    (u) => {
      if (tables.typing.kindOf(u) !== "class") return false;
      const own = tables.equalities.get(u as ClassType);
      if (own !== undefined) run.push(own!);
      return false;
    },
    true,
  );
  if (run.some((id) => !proven(p, tables, id))) refuse(p, at, "nopanic.equals");
}

// What is held below what a type of array or string is reached through.
function heldBy(
  tables: Ref<Tables>,
  t: Type | undefined,
): { kind: "array" | "string" | "fixed" | "static" | "other"; size: bigint } {
  if (t === undefined) return { kind: "other", size: 0n };
  if (t === "string") return { kind: "string", size: 0n };
  if (typeof t === "string") return { kind: "other", size: 0n };
  const r = tables.typing.recRef(t as Exclude<Type, string>);
  if (r.kind === "ref") return heldBy(tables, r.to);
  if (r.kind === "recursive") return heldBy(tables, r.of);
  if (r.kind === "array") return { kind: "array", size: 0n };
  if (r.kind === "fixed") return { kind: "fixed", size: BigInt(r.size) };
  if (r.kind === "object" || r.kind === "class")
    return { kind: "static", size: 0n };
  if (
    r.kind === "union" &&
    r.members.every((m) => heldBy(tables, m).kind === "static")
  )
    return { kind: "static", size: 0n };
  return { kind: "other", size: 0n };
}

// The value of an integer expression, refusing each place inside it that may panic, with the
// state changed by what it assigns. Undefined for a value that isn't an integer.
function value(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Expr>,
): Known | undefined {
  const mark = p.pending;
  const known = evaluate(p, tables, i, s, e);
  const given = typeOf(i, e) ?? discarded(tables, i, e);
  const out =
    known ?? (given === undefined ? undefined : typeRange(tables, given!));
  const passing = passes(e);
  if (!passing || p.quiet) p.pending = mark;
  for (const l of stirred(tables, i, e)) forget(p, s, String(l));
  if (i.raises.has(e)) raise(p, tables, i, s, e);
  const place = e.kind === "ident" || e.kind === "member" || e.kind === "index";
  const key = place || e.kind === "this" ? keyOf(tables, i, e) : undefined;
  const lent = i.coercions.get(e);
  if (
    lent !== undefined
      ? holdsMut(tables, lent!)
      : p.lends.has(e.id) && e.kind === "ident"
        ? mutable(tables, i, e)
        : p.lends.has(e.id) && given !== undefined && holdsMut(tables, given!)
  )
    for (const changing of reached(tables, i, e)) forget(p, s, changing);
  if (given === undefined || passing || p.quiet) return out;
  // Narrowed to members with nothing to dispose of, it holds one of those.
  if (e.kind === "ident" && key !== undefined && !risky(p, tables, given!)) {
    const local = i.locals.get(e);
    const whole =
      local === undefined ? given! : tables.arenas.localOf(local!).type;
    if (tables.typing.kindOf(whole) === "union") s.gone.push(key!);
  }
  if (place ? !i.consumes.has(e.id) : e.kind === "this") return out;
  if (!risky(p, tables, given!)) return out;
  if (place && key !== undefined) s.gone.push(key!);
  if (
    !p.kept.has(e.id) ||
    (lent !== undefined && loses(p, tables, given!, lent!))
  )
    refuse(p, { start: e.start, end: e.end }, "nopanic.dropValue");
  p.pending = p.pending + 1;
  return out;
}

// The locals of this body that a nested function called or given as a value by `e` may change.
function stirred(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): LocalId[] {
  let out: LocalId[] = [];
  let run: { of: InstanceId; env: (LocalId | "this")[] }[] = [];
  const built = i.envs?.get(e);
  if (built !== undefined) run.push({ of: built.of, env: [...built.env] });
  const made = e.kind === "arrow" ? i.made?.get(e) : undefined;
  if (made !== undefined)
    for (const m of made) run.push({ of: m.of, env: [...m.env] });
  const target = e.kind === "call" ? i.calls.get(e) : undefined;
  if (built === undefined && target !== undefined) {
    const f = tables.arenas.instanceOf(target!);
    const b = bodyOf(tables.arenas, f);
    if (f.captures !== undefined && target === i.id)
      run.push({ of: target!, env: [...f.captures!.keys()] });
    else if (f.captures !== undefined && b.closure?.parent === i.id)
      run.push({ of: target!, env: [...f.captures!.values()] });
  }
  for (const r of run) {
    const f = tables.arenas.instanceOf(r.of);
    let at: usize = 0;
    for (const alias of f.captures!.keys()) {
      const here = r.env[at]!;
      at++;
      if (
        here !== "this" &&
        (f.changed!.has(alias) ||
          lentOnOf(tables.arenas, r.of, alias).length > 0)
      )
        out.push(here);
    }
  }
  return out;
}

// What a call or an `await` gives when nothing uses it, which has no type of its own recorded.
function discarded(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): Type | undefined {
  if (e.kind === "call") {
    const target = i.calls.get(e);
    return target === undefined
      ? undefined
      : tables.arenas.instanceOf(target!).returns;
  }
  if (e.kind !== "unary" || e.op !== "await") return undefined;
  const held = typeOf(i, e.operand);
  if (held === undefined || typeof held === "string") return undefined;
  const r = tables.typing.recRef(held! as Exclude<Type, string>);
  return r.kind === "future" || r.kind === "handle" ? r.gives : undefined;
}

// A shorthand property's variable, moved or lent into the object as a property written out is.
function shorthand(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Expr>,
  prop: Ref<Extract<ObjectProp, { kind: "shorthand" }>>,
): void {
  const local = i.locals.getById(prop.id);
  const whole = typeOf(i, e);
  if (local === undefined || whole === undefined) return;
  const type = tables.arenas.localOf(local!).type;
  const to =
    typeof whole === "string"
      ? undefined
      : tables.typing.field(whole! as Exclude<Type, string>, prop.name)?.type;
  if (to === undefined || holdsMut(tables, to!)) forget(p, s, String(local!));
  if (p.quiet || !i.consumes.has(prop.id) || !risky(p, tables, type)) return;
  s.gone.push(String(local!));
  if (to !== undefined && loses(p, tables, type, to!))
    refuse(p, { start: prop.start, end: prop.end }, "nopanic.dropValue");
  p.pending = p.pending + 1;
}

// Whether a name is a local that holds a mutable reference.
function mutable(tables: Ref<Tables>, i: Ref<Instance>, e: Ref<Expr>): boolean {
  const local = i.locals.get(e);
  return (
    local !== undefined && holdsMut(tables, tables.arenas.localOf(local!).type)
  );
}

function evaluate(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Expr>,
): Known | undefined {
  switch (e.kind) {
    case "int":
    case "bigint":
      return settled(plain(e.value, e.value));
    case "ident": {
      const local = i.locals.get(e);
      const read = local === undefined ? i.calls.get(e) : undefined;
      if (read !== undefined) constant(p, tables, read!, e);
      // A parameter's refinement is kept apart, since the checker lowers it out of the types.
      const kept =
        local !== undefined && i.branded !== undefined
          ? i.branded!.params.get(local!)
          : undefined;
      const t = kept ?? typeOf(i, e);
      const typed = t === undefined ? undefined : typeRange(tables, t!);
      const known = local === undefined ? undefined : factOf(s, local!);
      if (typed === undefined) return undefined;
      return known === undefined ? typed : (meet(typed!, known!) ?? typed);
    }
    case "member":
      return member(p, tables, i, s, e);
    case "index":
      return index(p, tables, i, s, e);
    case "unary":
      return unary(p, tables, i, s, e);
    case "update":
      return update(p, tables, i, s, e);
    case "binary":
      return binary(p, tables, i, s, e);
    case "assign":
      return assign(p, tables, i, s, e);
    case "conditional": {
      value(p, tables, i, s, e.cond);
      let yes = assume(p, tables, i, copyState(s), e.cond, true);
      let no = assume(p, tables, i, copyState(s), e.cond, false);
      let a: Known | undefined = undefined;
      let b: Known | undefined = undefined;
      if (yes !== undefined) a = value(p, tables, i, yes, e.then);
      if (no !== undefined) b = value(p, tables, i, no, e.else);
      const [reachedYes, reachedNo] = [yes !== undefined, no !== undefined];
      replace(s, join(yes, no));
      if (!reachedYes) return b;
      if (!reachedNo) return a;
      return a === undefined || b === undefined ? undefined : hull(a!, b!);
    }
    case "call":
      return call(p, tables, i, s, e);
    case "new": {
      const target = i.calls.get(e);
      if (e.args !== undefined) given(p, tables, i, s, target, e.args!);
      if (target === undefined) {
        let isAtomic = false;
        const madeType = typeOf(i, e);
        if (p.signalSafe && madeType !== undefined) {
          const bType = bare(tables, madeType);
          if (typeof bType !== "string") {
            const rec = tables.typing.recRef(bType);
            if (rec.kind === "interior" && rec.which === "Atomic")
              isAtomic = true;
          }
        }
        // A class with nothing to run as it is made.
        if (
          !isAtomic &&
          (!p.implicit || e.args === undefined || e.args!.length > 0)
        )
          refuse(p, e, "nopanic.callUnknown");
      } else callee(p, tables, target!, e);
      return undefined;
    }
    case "as":
    case "satisfies":
      return cast(p, tables, i, s, e);
    case "nonNull": {
      value(p, tables, i, s, e.expr);
      const t = typeOf(i, e.expr);
      if (e.redundant !== true && (t === undefined || mayBeEmpty(tables, t!)))
        refuse(p, e, "nopanic.nonNull");
      const out = typeOf(i, e);
      return out === undefined ? undefined : typeRange(tables, out!);
    }
    case "array":
      for (const x of e.elements)
        if (x !== undefined) {
          hand(p, tables, x!, typeOf(i, e));
          value(p, tables, i, s, x!);
        }
      return undefined;
    case "object":
      for (const prop of e.props)
        if (prop.kind === "property" && typeof prop.key !== "string")
          value(p, tables, i, s, prop.key as Expr);
      for (let at: usize = 0; at < e.props.length; at++) {
        const prop: Ref<ObjectProp> = e.props[at]!;
        if (prop.kind === "shorthand") shorthand(p, tables, i, s, e, prop);
        if (prop.kind !== "property" && prop.kind !== "spread") continue;
        // A property after a spread may replace one the spread gave, which is dropped.
        if (prop.kind === "property" || at + 1 === e.props.length)
          hand(p, tables, prop.value, typeOf(i, e));
        value(p, tables, i, s, prop.value);
      }
      return undefined;
    case "spread":
      value(p, tables, i, s, e.value);
      return undefined;
    case "template":
      for (const x of e.exprs) value(p, tables, i, s, x);
      return undefined;
    case "tagged":
      refuse(p, e, "nopanic.tagged");
      return undefined;
    case "sequence": {
      let last: Known | undefined = undefined;
      for (const x of e.exprs) last = value(p, tables, i, s, x);
      return last;
    }
    case "throw":
      hand(p, tables, e.value, undefined);
      value(p, tables, i, s, e.value);
      return undefined;
    case "unsafe":
      return value(p, tables, i, s, e.expr);
    case "pipe":
      value(p, tables, i, s, e.value);
      return value(p, tables, i, s, e.body);
    case "match":
      return matched(p, tables, i, s, e);
    case "yield":
      if (e.value !== undefined) {
        hand(p, tables, e.value!, undefined);
        value(p, tables, i, s, e.value!);
      }
      return undefined;
    case "destructure": {
      value(p, tables, i, s, e.value);
      forgetNamed(p, tables, s, e.pattern);
      return undefined;
    }
    case "matches":
    case "matchesPattern":
      value(p, tables, i, s, e.expr);
      return undefined;
    case "assertion":
      value(p, tables, i, s, e.expr);
      return undefined;
    case "instantiation":
      return undefined;
    default:
      // Literals, closures (whose bodies run only when called, which they can't be here),
      // `this` and `comptime` values computed while compiling.
      return undefined;
  }
}

function replace(s: Mut<State>, by: State | undefined): void {
  // A state no path reaches keeps what it had: nothing reads it again.
  if (by === undefined) return;
  const st = by!;
  s.facts = st.facts;
  s.lengths = st.lengths;
  s.held = st.held;
  s.gone = st.gone;
}

function mayBeEmpty(tables: Ref<Tables>, t: Type): boolean {
  if (t === "null") return true;
  if (typeof t === "string") return false;
  const whole = bare(tables, t);
  if (typeof whole === "string") return whole === "null";
  const r = tables.typing.recRef(whole as Exclude<Type, string>);
  return r.kind === "union" && r.members.includes("null");
}

function member(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "member" }>>,
): Known | undefined {
  value(p, tables, i, s, e.object);
  if (i.calls.has(e)) {
    callee(p, tables, i.calls.get(e)!, e);
    return undefined;
  }
  throughDyn(p, tables, i, e, false);
  const t = typeOf(i, e);
  const typed = t === undefined ? undefined : typeRange(tables, t!);
  if (e.name !== "length" || typed === undefined) return typed;
  const held = heldBy(tables, typeOf(i, e.object));
  if (held.kind === "fixed") return plain(held.size, held.size);
  if (held.kind !== "array" && held.kind !== "string") return typed;
  const key = keyOf(tables, i, e.object);
  const lo = key === undefined ? 0n : leastLength(s, key!);
  return {
    lo,
    hi: least(typed!.hi, MAX_LENGTH),
    not: [],
    below: key === undefined ? noBelow() : [{ key: key!, by: 0n }],
  };
}

// A field read or written through a Dyn runs an accessor when the class held has one there.
function throughDyn(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Extract<Expr, { kind: "member" }>>,
  writes: boolean,
): void {
  const object = typeOf(i, e.object);
  if (object === undefined || p.quiet) return;
  const held = bare(tables, object!);
  if (typeof held === "string") return;
  const r = tables.typing.recRef(held as Exclude<Type, string>);
  if (r.kind !== "dyn") return;
  const at = tables.typing
    .recRef(r.of)
    .fields.findIndex((f) => f.name === e.name);
  const suffix = ` ${tables.typing.keyId(held)}`;
  let run: InstanceId[] = [];
  let found = false;
  for (const [key, table] of tables.dynMembers) {
    if (!key.endsWith(suffix)) continue;
    found = true;
    const getter = at < 0 ? undefined : table.fields[at as usize];
    const setter =
      at < 0 || table.setters === undefined
        ? undefined
        : table.setters![at as usize];
    if (!writes && getter !== undefined) run.push(getter!);
    if (writes && setter !== undefined) run.push(setter!);
  }
  if (!found || at < 0 || run.some((id) => !proven(p, tables, id)))
    refuse(p, e, "nopanic.dynField", [e.name]);
}

// An index proven inside what it reads: at least 0, and below the least length or a length it
// is known to stay under.
function inBounds(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  e: Ref<Extract<Expr, { kind: "index" }>>,
  at: Ref<Known | undefined>,
): void {
  const held = heldBy(tables, typeOf(i, e.object));
  if (held.kind === "static") return;
  if (held.kind === "other" || at === undefined) {
    refuse(p, e, "nopanic.indexUnknown");
    return;
  }
  const key = keyOf(tables, i, e.object);
  const name = key === undefined ? "" : key!;
  const length =
    held.kind === "fixed"
      ? held.size
      : key === undefined
        ? 0n
        : leastLength(s, name);
  const under =
    at!.hi < length ||
    (key !== undefined && at!.below.some((b) => b.key === name && b.by <= -1n));
  if (at!.lo < 0n || !under) {
    if (held.kind === "fixed")
      refuseRanged(p, e, "nopanic.indexFixed", [`${held.size}`], at!);
    else refuseRanged(p, e, "nopanic.indexAtLeast", [`${length}`], at!);
  }
}

function index(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "index" }>>,
): Known | undefined {
  value(p, tables, i, s, e.object);
  const at = value(p, tables, i, s, e.index);
  inBounds(p, tables, i, s, e, at);
  const t = typeOf(i, e);
  return t === undefined ? undefined : typeRange(tables, t!);
}

function unary(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "unary" }>>,
): Known | undefined {
  if (e.op === "await") {
    hand(p, tables, e.operand, undefined);
    const held = typeOf(i, e.operand);
    if (held === undefined || !awaited(tables, held!))
      refuse(p, e, "nopanic.await");
  }
  const a = value(p, tables, i, s, e.operand);
  const t = typeOf(i, e);
  const name = t === undefined ? undefined : integerOf(tables, t!);
  if (a === undefined || name === undefined) return undefined;
  if (e.op === "-") return fits(p, e, name!, plain(-a!.hi, -a!.lo), "Negating");
  if (e.op === "+") return a;
  if (e.op === "~") {
    const n = name!;
    const signed = n === "bigint" ? true : integerInfo(n).signed;
    if (signed) return settled(plain(-a!.hi - 1n, -a!.lo - 1n));
    const top = limitsOf(name!).hi;
    return plain(top - a!.hi, top - a!.lo);
  }
  return undefined;
}

// Whether a type is the future of a `@noPanic` async function, whose body awaiting it runs.
function awaited(tables: Ref<Tables>, t: Type): boolean {
  const future = bare(tables, t);
  for (let at: usize = 1; at <= tables.arenas.instanceCount(); at++) {
    const i = tables.arenas.instanceOf(at as InstanceId);
    if (i.future !== undefined && i.future! === future)
      return bodyOf(tables.arenas, i).noPanic === true;
  }
  return false;
}

// `x++` and `x--`, on a local, a field or an element.
function update(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "update" }>>,
): Known | undefined {
  const before = target(p, tables, i, s, e.operand);
  const t = typeOf(i, e.operand);
  const name = t === undefined ? undefined : integerOf(tables, t!);
  if (before === undefined || name === undefined) return undefined;
  const step = e.op === "++" ? 1n : -1n;
  let after = fits(
    p,
    e,
    name!,
    {
      lo: before!.lo + step,
      hi: before!.hi + step,
      not: [],
      below: shifted(before!, step),
    },
    e.op === "++" ? "Increment" : "Decrement",
  );
  store(p, tables, i, s, e.operand, copyKnown(after));
  return e.prefix ? after : before;
}

// What an assignment's target holds before it is written, its index proven in bounds.
function target(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Expr>,
): Known | undefined {
  if (e.kind === "index") return index(p, tables, i, s, e);
  if (e.kind === "member") written(p, tables, i, e);
  return value(p, tables, i, s, e);
}

// A field written through its setter, which must be proven.
function written(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Extract<Expr, { kind: "member" }>>,
): void {
  if (i.setters.has(e)) refuse(p, e, "nopanic.setter");
  throughDyn(p, tables, i, e, true);
}

// Records what a target now holds: a local's value, or that an array it named changed.
function store(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Expr>,
  k: Known | undefined,
): void {
  if (e.kind === "ident") {
    const local = i.locals.get(e);
    if (local === undefined) return;
    forget(p, s, String(local!));
    const t = tables.arenas.localOf(local!).type;
    const typed = typeRange(tables, t);
    if (k !== undefined && typed !== undefined)
      setFact(s, local!, meet(typed!, k!));
    return;
  }
  // An array's length is known by the array's name.
  const keys = reached(
    tables,
    i,
    e.kind === "member" && e.name === "length" ? e.object : e,
  );
  for (const key of keys) forget(p, s, key);
}

function assign(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "assign" }>>,
): Known | undefined {
  const to: Ref<Expr> = e.target;
  const whole = targetType(tables, i, to);
  if (to.kind === "index") {
    value(p, tables, i, s, to.object);
    const at = value(p, tables, i, s, to.index);
    inBounds(p, tables, i, s, to, at);
    // The value may change the array, or shorten it, before it is stored.
    const mark = p.changed.length;
    const before = whole === undefined ? undefined : typeRange(tables, whole!);
    const v = assigned(p, tables, i, s, e, before);
    if (p.changed.length > mark) {
      const now = at === undefined ? undefined : since(p, at!, mark);
      inBounds(p, tables, i, s, to, now);
    }
    return v;
  }
  if (e.op !== "=") {
    const before = target(p, tables, i, s, to);
    return assigned(p, tables, i, s, e, before);
  }
  if (to.kind === "member") {
    value(p, tables, i, s, to.object);
    written(p, tables, i, to);
  }
  return assigned(p, tables, i, s, e, undefined);
}

// The declared type of what is assigned: through a mutable reference, what it refers to, while a
// read-only one is itself pointed elsewhere.
function targetType(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  e: Ref<Expr>,
): Type | undefined {
  const local = e.kind === "ident" ? i.locals.get(e) : undefined;
  const t =
    local === undefined ? typeOf(i, e) : tables.arenas.localOf(local!).type;
  if (t === undefined || typeof t === "string") return t;
  const r = tables.typing.recRef(t as Exclude<Type, string>);
  return r.kind === "ref" && !r.mutable ? t : bare(tables, t!);
}

// An assignment's value read and stored, its target having held `before`.
function assigned(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "assign" }>>,
  before: Ref<Known | undefined>,
): Known | undefined {
  const mark = p.changed.length;
  const whole = targetType(tables, i, e.target);
  hand(p, tables, e.value, whole);
  if (e.op === "=") {
    const v = value(p, tables, i, s, e.value);
    // What it held is dropped.
    const key = keyOf(tables, i, e.target);
    if (
      whole !== undefined &&
      (key === undefined
        ? risky(p, tables, whole!)
        : alive(p, tables, s, key!, whole!))
    )
      refuse(p, e, "nopanic.dropOld");
    store(
      p,
      tables,
      i,
      s,
      e.target,
      v === undefined ? undefined : copyKnown(v!),
    );
    if (key !== undefined && isNull(i, e.value)) s.gone.push(key!);
    return v;
  }
  if (e.op === "&&=" || e.op === "||=" || e.op === "??=") {
    let other = copyState(s);
    value(p, tables, i, other, e.value);
    const both = join(copyState(s), other);
    replace(s, both);
    store(p, tables, i, s, e.target, undefined);
    return undefined;
  }
  const v = value(p, tables, i, s, e.value);
  const t = typeOf(i, e.target);
  const name = t === undefined ? undefined : integerOf(tables, t!);
  const op = e.op.slice(0, (e.op.length as i64) - 1);
  const held = before === undefined ? undefined : since(p, before!, mark);
  const result =
    held === undefined || v === undefined || name === undefined
      ? undefined
      : operate(p, e, op, name!, held!, v!);
  store(
    p,
    tables,
    i,
    s,
    e.target,
    result === undefined ? undefined : copyKnown(result!),
  );
  return result;
}

const EQUATES = ["===", "!==", "==", "!="];

function binary(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "binary" }>>,
): Known | undefined {
  if (e.op === "&&" || e.op === "||" || e.op === "??") {
    value(p, tables, i, s, e.left);
    if (i.unrun !== undefined && i.unrun!.has(e.right)) return undefined;
    let other =
      e.op === "??"
        ? copyState(s)
        : assume(p, tables, i, copyState(s), e.left, e.op === "&&");
    if (other !== undefined) value(p, tables, i, other, e.right);
    const skipped =
      e.op === "??"
        ? undefined
        : assume(p, tables, i, copyState(s), e.left, e.op !== "&&");
    const alternative = e.op === "??" ? copyState(s) : skipped;
    replace(s, join(other, alternative));
    return undefined;
  }
  const a = value(p, tables, i, s, e.left);
  const mark = p.changed.length;
  const b = value(p, tables, i, s, e.right);
  if (EQUATES.includes(e.op) && !isNull(i, e.left) && !isNull(i, e.right)) {
    compares(p, tables, typeOf(i, e.left), e);
    compares(p, tables, typeOf(i, e.right), e);
  }
  const t = typeOf(i, e);
  const name = t === undefined ? undefined : integerOf(tables, t!);
  if (a === undefined || b === undefined || name === undefined)
    return undefined;
  const left = since(p, a!, mark);
  return operate(p, e, e.op, name!, left, b!);
}

// An integer operator's result in `name`'s type, refusing what may panic.
function operate(
  p: Mut<Prover>,
  at: Ref<Span>,
  op: string,
  name: Num,
  a: Ref<Known>,
  b: Ref<Known>,
): Known | undefined {
  switch (op) {
    case "+":
      return fits(
        p,
        at,
        name,
        {
          lo: a.lo + b.lo,
          hi: a.hi + b.hi,
          not: [],
          below:
            b.lo === b.hi
              ? shifted(a, b.lo)
              : a.lo === a.hi
                ? shifted(b, a.lo)
                : noBelow(),
        },
        "Adding",
      );
    case "-":
      return fits(
        p,
        at,
        name,
        {
          lo: a.lo - b.hi,
          hi: a.hi - b.lo,
          not: [],
          below: b.lo === b.hi ? shifted(a, -b.lo) : noBelow(),
        },
        "Subtracting",
      );
    case "*": {
      const corners = [a.lo * b.lo, a.lo * b.hi, a.hi * b.lo, a.hi * b.hi];
      return fits(
        p,
        at,
        name,
        plain(lowest(corners), highest(corners)),
        "Multiplying",
      );
    }
    case "/":
    case "%":
      return divide(p, at, op, name, a, b);
    case "**":
      return power(p, at, name, a, b);
    case "<<":
    case ">>":
    case ">>>":
      return shift(p, at, op, name, a, b);
    case "&":
      return a.lo >= 0n || b.lo >= 0n
        ? plain(
            0n,
            a.lo >= 0n && b.lo >= 0n
              ? least(a.hi, b.hi)
              : a.lo >= 0n
                ? a.hi
                : b.hi,
          )
        : limitsOf(name);
    case "|":
    case "^": {
      if (a.lo < 0n || b.lo < 0n) return limitsOf(name);
      let top = 1n;
      while (top <= most(a.hi, b.hi)) top = top * 2n;
      return settled(plain(0n, top - 1n));
    }
    default:
      return undefined;
  }
}

function mayBe(k: Ref<Known>, v: bigint): boolean {
  return k.lo <= v && v <= k.hi && !k.not.includes(v);
}

function divide(
  p: Mut<Prover>,
  at: Ref<Span>,
  op: string,
  name: Num,
  a: Ref<Known>,
  b: Ref<Known>,
): Known {
  const verb = op === "/" ? "Dividing" : "Remainder";
  if (mayBe(b, 0n)) refuseRanged(p, at, `nopanic.byZero${verb}`, [], b);
  const signed = name === "bigint" ? true : integerInfo(name).signed;
  if (signed && name !== "bigint" && a.lo <= limitsOf(name).lo && mayBe(b, -1n))
    refuse(p, at, `nopanic.byMinusOne${verb}`, [name]);
  if (op === "%") {
    const m = most(abs(b.lo), abs(b.hi)) - 1n;
    return plain(
      a.lo >= 0n ? 0n : most(a.lo, -m),
      a.hi <= 0n ? 0n : least(a.hi, m),
    );
  }
  // No bound divided by anything is still no bound.
  if (name === "bigint" && (a.lo < -SETTLED || a.hi > SETTLED))
    return plain(-HUGE, HUGE);
  let corners: bigint[] = [];
  const parts: [bigint, bigint][] = [
    [b.lo, least(b.hi, -1n)],
    [most(b.lo, 1n), b.hi],
  ];
  for (const [lo, hi] of parts) {
    if (lo > hi) continue;
    for (const x of [a.lo, a.hi]) {
      corners.push(x / lo);
      corners.push(x / hi);
    }
  }
  if (corners.length === 0) return plain(0n, 0n);
  const limits = limitsOf(name);
  return plain(
    most(lowest(corners), limits.lo),
    least(highest(corners), limits.hi),
  );
}

function raised(base: bigint, exponent: bigint): bigint {
  let out = 1n;
  for (let n = 0n; n < exponent; n++) {
    out = out * base;
    if (abs(out) > HUGE) return out < 0n ? -HUGE : HUGE;
  }
  return out;
}

// Whether a bigint has bounds on both sides, so one power or shift of it stays a size one may have.
function bounded(k: Ref<Known>): boolean {
  return k.lo >= -SETTLED && k.hi <= SETTLED;
}

function power(
  p: Mut<Prover>,
  at: Ref<Span>,
  name: Num,
  a: Ref<Known>,
  b: Ref<Known>,
): Known {
  if (b.lo < 0n || b.hi > 256n) {
    refuseRanged(p, at, "nopanic.exponent", [], b);
    return limitsOf(name);
  }
  if (name === "bigint" && b.hi > 1n && !bounded(a)) {
    refuse(p, at, "nopanic.bigintPower");
    return limitsOf(name);
  }
  if (a.lo >= 0n) {
    const corners = [
      raised(a.lo, b.lo),
      raised(a.lo, b.hi),
      raised(a.hi, b.lo),
      raised(a.hi, b.hi),
    ];
    return fits(p, at, name, plain(lowest(corners), highest(corners)), "Power");
  }
  const m = raised(most(abs(a.lo), abs(a.hi)), b.hi);
  const even = b.lo === b.hi && b.lo % 2n === 0n;
  return fits(p, at, name, plain(even ? 0n : -m, m), "Power");
}

// A bigint's bound shifted right, or left by a negative amount; no bound stays none.
function shiftedRight(bound: bigint, by: bigint): bigint {
  if (abs(bound) > SETTLED) return bound;
  return by < 0n ? bound << -by : bound >> least(by, 256n);
}

function shift(
  p: Mut<Prover>,
  at: Ref<Span>,
  op: string,
  name: Num,
  a: Ref<Known>,
  b: Ref<Known>,
): Known {
  if (name === "bigint") {
    // Only a left shift, or a right one by a negative amount, can pass a bigint's largest size.
    const right = op === "<<" ? plain(-b.hi, -b.lo) : copyKnown(b);
    if (right.lo < -4096n || (right.lo < 0n && !bounded(a))) {
      refuse(p, at, "nopanic.bigintShift");
      return limitsOf(name);
    }
    const [lo, hi] = [right.lo, right.hi];
    return settled(
      plain(
        least(shiftedRight(a.lo, lo), shiftedRight(a.lo, hi)),
        most(shiftedRight(a.hi, lo), shiftedRight(a.hi, hi)),
      ),
    );
  }
  const bits = BigInt(integerInfo(name).bits);
  if (b.lo < 0n || b.hi > bits - 1n)
    refuseRanged(p, at, "nopanic.shift", [name, `${bits - 1n}`], b);
  const lo = most(b.lo, 0n);
  const hi = least(most(b.hi, 0n), bits - 1n);
  if (op === "<<") {
    const limits = limitsOf(name);
    return a.lo >= 0n && a.hi << hi <= limits.hi
      ? plain(a.lo << lo, a.hi << hi)
      : limits;
  }
  if (op === ">>>" && a.lo < 0n) return limitsOf(name);
  const corners = [a.lo >> lo, a.lo >> hi, a.hi >> lo, a.hi >> hi];
  return plain(lowest(corners), highest(corners));
}

// A call: of a `@noPanic` function, or of one of std's operations that can't panic.
function call(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
): Known | undefined {
  const c: Ref<Expr> = e.callee;
  if (c.kind === "member") value(p, tables, i, s, c.object);
  const target = i.calls.get(e);
  const args = given(p, tables, i, s, target, e.args);
  const said = i.predicates?.getById(e.id);
  if (said !== undefined && !saysTrue(tables, i, target, e, said!))
    refuse(p, e, "nopanic.predicate");
  if (target !== undefined) {
    callee(p, tables, target!, e);
    // A method that changes its object changes what is known inside it.
    const self = bodyOf(tables.arenas, tables.arenas.instanceOf(target!)).self === undefined ? undefined : bodyOf(tables.arenas, tables.arenas.instanceOf(target!)).self.clone();
    if (self !== undefined && (self!.mutable || self!.owned === true)) {
      const key = c.kind === "member" ? keyOf(tables, i, c.object) : undefined;
      forget(p, s, key ?? "*");
    }
    const t = typeOf(i, e);
    return t === undefined ? undefined : typeRange(tables, t!);
  }
  if (tables.asserts.has(e) && e.args.length > 0) {
    const failing = assume(p, tables, i, copyState(s), e.args[0]!, false);
    if (failing !== undefined) refuse(p, e, "nopanic.assertion");
    const held = assume(p, tables, i, copyState(s), e.args[0]!, true);
    replace(s, held);
    return undefined;
  }
  const t = typeOf(i, e);
  const typed = t === undefined ? undefined : typeRange(tables, t!);
  if (
    c.kind === "member" &&
    c.object.kind === "ident" &&
    c.object.name === "Math" &&
    (c.name === "min" || c.name === "max") &&
    i.locals.get(c.object) === undefined
  ) {
    if (
      typed === undefined ||
      args.length === 0 ||
      args.some((a) => a === undefined)
    )
      return typed;
    let out = copyKnown(args[0]!);
    for (const a of args)
      out =
        c.name === "min"
          ? plain(least(out.lo, a!.lo), least(out.hi, a!.hi))
          : plain(most(out.lo, a!.lo), most(out.hi, a!.hi));
    return meet(typed!, out) ?? typed;
  }
  const receiver = c.kind === "member" ? typeOf(i, c.object) : undefined;
  const method =
    c.kind === "member" &&
    receiver !== undefined &&
    integerOf(tables, receiver!) !== undefined
      ? integerMethod(c.name)
      : undefined;
  if (method !== undefined) {
    const [family, operation] = method!;
    if (
      family !== "checked" &&
      (operation === "Div" || operation === "Rem") &&
      args.length > 0 &&
      (args[0] === undefined || mayBe(args[0]!, 0n))
    )
      refuse(p, e, "nopanic.methodByZero", [
        c.kind === "member" ? c.name : "",
        operation,
      ]);
    return typed;
  }
  if (p.signalSafe) {
    if (tables.bitCalls.has(e) || tables.simdCalls.has(e)) return typed;
    if (
      c.kind === "ident" &&
      i.locals.get(c) === undefined &&
      (c.name === "ptrOf" ||
        c.name === "mutPtrOf" ||
        c.name === "nullPtr" ||
        c.name === "uninitialized")
    )
      return typed;
    if (c.kind === "member" && receiver !== undefined) {
      const recBare = bare(tables, receiver!);
      if (typeof recBare !== "string") {
        const rec = tables.typing.recRef(recBare);
        if (rec.kind === "pointer") return typed;
        if (rec.kind === "interior" && rec.which === "Atomic") return typed;
      }
    }
  }
  refuse(p, e, "nopanic.callStd");
  return typed;
}

// Whether a type predicate's answer, which its caller checks against the value, is always right: the
// predicate returns `typeof`, `instanceof`, null and literal tests, that hold for just the members
// it names.
// One whose answer about a refinement depends on the value itself has `proves` or `leaves`.
function saysTrue(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  target: InstanceId | undefined,
  e: Ref<Extract<Expr, { kind: "call" }>>,
  said: Ref<Narrowing>,
): boolean {
  if (said.receiver !== undefined)
    return said.receiver!.holds ? !said.no : !said.yes;
  if (
    target === undefined ||
    said.leaves !== undefined ||
    (said.proves ?? []).length > 0 ||
    said.index >= e.args.length
  )
    return false;
  const f = tables.arenas.instanceOf(target!);
  const b = bodyOf(tables.arenas, f);
  const body = statementsOf(tables.arenas, f);
  const param = f.locals.getById(b.params[said.index]!.id);
  const given = typeOf(i, e.args[said.index]!);
  if (body.length !== 1 || param === undefined || given === undefined)
    return false;
  const only: Ref<Stmt> = body[0]!;
  if (only.kind !== "return" || only.value === undefined) return false;
  const held = membersOf(
    tables.typing,
    bare(tables, tables.arenas.localOf(param!).type),
  );
  if (
    !membersOf(tables.typing, bare(tables, given!)).every((m) =>
      held.includes(m),
    )
  )
    return false;
  const named = membersOf(tables.typing, bare(tables, said.type));
  return held.every(
    (m) => answer(tables, f, param!, only.value!, m) === named.includes(m),
  );
}

// What a predicate's test answers where its parameter holds the member `m`, if that alone decides.
function answer(
  tables: Ref<Tables>,
  f: Ref<Instance>,
  param: LocalId,
  test: Ref<Expr>,
  m: Type,
): boolean | undefined {
  if (test.kind === "unary" && test.op === "!") {
    const said = answer(tables, f, param, test.operand, m);
    return said === undefined ? undefined : !said;
  }
  if (test.kind !== "binary") return undefined;
  if (test.op === "&&" || test.op === "||") {
    const left = answer(tables, f, param, test.left, m);
    const right = answer(tables, f, param, test.right, m);
    if (left === undefined || right === undefined) return undefined;
    return test.op === "&&" ? left && right : left || right;
  }
  const whole = bare(tables, m);
  if (!oneKind(tables, whole)) return undefined;
  const kind = typeofTest(tables.typeofChains, test);
  if (kind !== undefined) {
    const to: Ref<Expr> = kind!.name;
    if (to.kind !== "string" || f.locals.get(kind!.operand) !== param)
      return undefined;
    return (
      (category(tables.typing, whole) === to.value) === (test.op === "===")
    );
  }
  const left: Ref<Expr> = test.left;
  if (test.op === "instanceof") {
    if (f.locals.get(left) !== param) return undefined;
    const builtin = tables.kindTests.get(test);
    if (builtin !== undefined) return ofKind(tables.typing, m, builtin!);
    const c = typeOf(f, test.right);
    return c !== undefined && tables.typing.isSubclass(whole, c!);
  }
  if (test.op !== "===" && test.op !== "!==") return undefined;
  let read: Type | undefined = undefined;
  if (f.locals.get(left) === param) read = whole;
  else if (
    left.kind === "member" &&
    !left.optional &&
    f.locals.get(left.object) === param &&
    typeof whole !== "string"
  ) {
    const field = tables.typing.field(whole, left.name);
    if (field !== undefined) read = bare(tables, field.type);
  }
  if (read === undefined || !oneKind(tables, read!)) return undefined;
  const same = isNull(f, test.right)
    ? read === "null"
    : isLiteral(tables, read!, literalValue(test.right));
  return same === undefined ? undefined : same === (test.op === "===");
}

// Whether a value of type `t` is always of the one kind its type says.
function oneKind(tables: Ref<Tables>, t: Type): boolean {
  return (
    membersOf(tables.typing, t).length === 1 && !tables.typing.isUnknown(t)
  );
}

// Whether a value of type `t` is the text or boolean `v`, if the type alone decides.
function isLiteral(
  tables: Ref<Tables>,
  t: Type,
  v: string | bigint | boolean | undefined,
): boolean | undefined {
  if (v === undefined || typeof v === "bigint") return undefined;
  const wanted = typeof v === "string" ? "string" : "boolean";
  if (category(tables.typing, t) !== wanted) return false;
  if (typeof t === "string") return undefined;
  const r = tables.typing.recRef(t);
  return r.kind === "literal" ? r.value === v : undefined;
}

// A call's arguments read in order, each going where its parameter's type says.
function given(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  target: InstanceId | undefined,
  args: Ref<Expr[]>,
): (Known | undefined)[] {
  let out: (Known | undefined)[] = [];
  for (let at: usize = 0; at < args.length; at++) {
    if (target !== undefined) {
      const f = tables.arenas.instanceOf(target!);
      const params = bodyOf(tables.arenas, f).params.clone();
      const local =
        at < params.length && !params[at]!.rest
          ? f.locals.getById(params[at]!.id)
          : undefined;
      hand(
        p,
        tables,
        args[at]!,
        local === undefined ? undefined : tables.arenas.localOf(local!).type,
      );
    }
    out.push(value(p, tables, i, s, args[at]!));
  }
  return out;
}

// A top-level const read as a value. One computed while compiling can't panic, which only codegen
// can tell; a lazy one is made by its first read.
function constant(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  read: InstanceId,
  at: Ref<Span>,
): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(read));
  const lazy = b.comptime === undefined && b.name.startsWith("lazy ");
  if (!lazy && (b.comptime !== "const" || !p.implicit)) return;
  if (!p.quiet && !proven(p, tables, read))
    refuse(p, at, "nopanic.lazy", [lazy ? b.name.slice(5) : b.name]);
}

// A user function called, read through or written through: it must be proven too.
function callee(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  target: InstanceId,
  at: Ref<Span>,
): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(target));
  if (p.signalSafe && (b.signalSafe === true || b.foreign === true)) return;
  if (b.noPanic === true || (p.implicit && proven(p, tables, target))) return;
  if (b.closure !== undefined && b.closure!.self === undefined)
    refuse(p, at, "nopanic.calleeArrow");
  else refuse(p, at, "nopanic.callee", [bodyWritten(b)]);
}

function cast(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
): Known | undefined {
  const v = value(p, tables, i, s, e.expr);
  const to = i.types.get(e);
  if (e.kind === "satisfies" || to === undefined) return v;
  const whole = typeOf(i, e.expr);
  if (p.kept.has(e.id) && whole !== undefined && loses(p, tables, whole!, to!))
    refuse(p, e, "nopanic.dropValue");
  // Read as codegen reads it. A cast to a refinement takes out the member of its base, and converts
  // no other.
  const from = i.coercions.get(e.expr) ?? typeOf(i, e.expr);
  const refines = i.refinedAs?.has(e) === true;
  if (
    from !== undefined &&
    !tables.numericAs.has(e) &&
    narrowsUnion(tables, from!, to!, !refines)
  ) {
    // No check tells two integer types apart, but converting first takes either.
    const numbers = refines && !narrowsUnion(tables, from!, to!, true);
    if (numbers)
      refuse(p, e, "nopanic.refinementOfNumbers", [tables.typing.show(to!)]);
    else refuse(p, e, "nopanic.unionAs");
    if (refines) return typeRange(tables, to!);
  }
  if (refines) {
    const refined = i.spelled?.get(e);
    const wants =
      refined === undefined ? undefined : typeRange(tables, refined!);
    if (
      wants === undefined ||
      v === undefined ||
      v!.lo < wants!.lo ||
      v!.hi > wants!.hi
    ) {
      if (v === undefined) refuse(p, e, "nopanic.refinementAny");
      else refuseRanged(p, e, "nopanic.refinement", [], v!);
      return wants;
    }
    return meet(wants!, v!);
  }
  const typed = typeRange(tables, to!);
  if (typed === undefined) return undefined;
  // An integer 'as' truncates, keeping the value when it fits.
  return v !== undefined && v!.lo >= typed!.lo && v!.hi <= typed!.hi
    ? v
    : typed;
}

// Whether an `as` from a union picks out members, which panics when the value is another. One that
// `converts` gives a number for any number.
function narrowsUnion(
  tables: Ref<Tables>,
  whole: Type,
  part: Type,
  converts: boolean,
): boolean {
  const [from, to] = [bare(tables, whole), bare(tables, part)];
  if (typeof from === "string")
    // A brand beside literals of its base is held as that base, told from them by its value.
    return (
      (isNumeric(from) || from === "string") &&
      membersOf(tables.typing, to).some(
        (m) => tables.typing.kindOf(m) === "literal",
      ) &&
      !membersOf(tables.typing, to).includes(from)
    );
  const f = tables.typing.recRef(from as Exclude<Type, string>);
  if (f.kind !== "union") return false;
  if (from === to) return false;
  let kept: Type[] = [to];
  if (typeof to !== "string") {
    const r = tables.typing.recRef(to as Exclude<Type, string>);
    if (r.kind === "union") kept = [...r.members];
  }
  const number = tables.typing.numberIn(to);
  return f.members.some(
    (m) =>
      !kept.includes(m) &&
      !kept.includes(tables.typing.unfold(m)) &&
      !(converts && number !== undefined && tables.typing.castsTo(m, number!)),
  );
}

function matched(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "match" }>>,
): Known | undefined {
  value(p, tables, i, s, e.subject);
  const outer = [...s.held];
  const [kept, lends] = [p.kept.has(e.id), p.lends.has(e.id)];
  let after: State | undefined = undefined;
  for (const arm of e.arms) {
    let st: State | undefined = copyState(s);
    if (arm.guard !== undefined) {
      let guarded = copyState(s);
      value(p, tables, i, guarded, arm.guard!);
      st = assume(p, tables, i, copyState(guarded), arm.guard!, true);
      // A later arm runs after this guard did, or after a pattern that didn't match skipped it.
      const next = join(copyState(s), guarded);
      replace(s, next);
    }
    if (st === undefined) continue;
    let r = st!;
    const body: Ref<Expr | Extract<Stmt, { kind: "block" }>> = arm.body;
    if (body.kind === "block") {
      const around = p.arm.clone();
      p.arm = { after: undefined, held: [...outer], kept, lends };
      const ended = run(p, tables, i, r, body.body);
      after = join(after, join(ended, p.arm!.after.clone()));
      p.arm = around;
    } else {
      handed(p, body, kept, lends);
      value(p, tables, i, r, body);
      after = join(after, r);
    }
  }
  replace(s, after);
  return undefined;
}

// Whether evaluating an expression changes nothing, so a condition may be read again to narrow.
function pure(e: Ref<Expr>): boolean {
  switch (e.kind) {
    case "int":
    case "bigint":
    case "null":
    case "ident":
    case "this":
      return true;
    case "member":
      return pure(e.object);
    case "unary":
      return e.op !== "await" && e.op !== "delete" && pure(e.operand);
    case "binary":
      return pure(e.left) && pure(e.right);
    case "as":
    case "nonNull":
    case "satisfies":
      return pure(e.expr);
    default:
      return false;
  }
}

// What a pure expression is worth in a state, refusing nothing.
function quietly(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  e: Ref<Expr>,
): Known | undefined {
  const was = p.quiet;
  const mark = p.changed.length;
  p.quiet = true;
  let st = copyState(s);
  const out = value(p, tables, i, st, e);
  p.quiet = was;
  p.changed.splice(mark as i64);
  return out;
}

// Whether an `as` gives the integer it is given, rather than one truncated to its type.
function keepsValue(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
): boolean {
  const v = quietly(p, tables, i, s, e.expr);
  const to = i.types.get(e);
  const typed = to === undefined ? undefined : typeRange(tables, to!);
  return (
    v !== undefined &&
    typed !== undefined &&
    v!.lo >= typed!.lo &&
    v!.hi <= typed!.hi
  );
}

// A local and the constant added to it, if `e` is one read with a constant added or taken away.
function offsetLocal(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  e: Ref<Expr>,
): { local: LocalId; by: bigint } | undefined {
  if (e.kind === "ident") {
    const local = i.locals.get(e);
    return local === undefined ? undefined : { local: local!, by: 0n };
  }
  if (e.kind === "as")
    return keepsValue(p, tables, i, s, e)
      ? offsetLocal(p, tables, i, s, e.expr)
      : undefined;
  if (
    e.kind === "binary" &&
    (e.op === "+" || e.op === "-") &&
    e.right.kind === "int"
  ) {
    const inner = offsetLocal(p, tables, i, s, e.left);
    const by = e.op === "+" ? e.right.value : -e.right.value;
    return inner === undefined
      ? undefined
      : { local: inner!.local, by: inner!.by + by };
  }
  if (e.kind === "binary" && e.op === "+" && e.left.kind === "int") {
    const inner = offsetLocal(p, tables, i, s, e.right);
    return inner === undefined
      ? undefined
      : { local: inner!.local, by: inner!.by + e.left.value };
  }
  return undefined;
}

// An array's length and the constant added to it, if `e` is one. One not `exact` was truncated, so
// may be less, never more.
function offsetLength(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  e: Ref<Expr>,
): { key: string; by: bigint; exact: boolean } | undefined {
  if (e.kind === "member" && e.name === "length") {
    const key = keyOf(tables, i, e.object);
    return key === undefined ? undefined : { key: key!, by: 0n, exact: true };
  }
  if (e.kind === "as") {
    const inner = offsetLength(p, tables, i, s, e.expr);
    if (inner === undefined || keepsValue(p, tables, i, s, e)) return inner;
    const v = quietly(p, tables, i, s, e.expr);
    return v !== undefined && v!.lo >= 0n
      ? { key: inner!.key, by: inner!.by, exact: false }
      : undefined;
  }
  if (
    e.kind === "binary" &&
    (e.op === "+" || e.op === "-") &&
    e.right.kind === "int"
  ) {
    const inner = offsetLength(p, tables, i, s, e.left);
    const by = e.op === "+" ? e.right.value : -e.right.value;
    return inner === undefined
      ? undefined
      : { key: inner!.key, by: inner!.by + by, exact: inner!.exact };
  }
  return undefined;
}

const FLIPPED: Record<string, string> = {
  "<": ">",
  "<=": ">=",
  ">": "<",
  ">=": "<=",
  "===": "===",
  "!==": "!==",
  "==": "==",
  "!=": "!=",
};
const NEGATED: Record<string, string> = {
  "<": ">=",
  "<=": ">",
  ">": "<=",
  ">=": "<",
  "===": "!==",
  "!==": "===",
  "==": "!=",
  "!=": "==",
};

// The state where a condition came out as `truth`, or undefined when it can't. Reads nothing
// for panics: the condition was read for those already.
function assume(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: State,
  c: Ref<Expr>,
  truth: boolean,
): State | undefined {
  if (c.kind === "bool") {
    if (c.value !== truth) return undefined;
    return s;
  }
  if (c.kind === "unary" && c.op === "!")
    return assume(p, tables, i, s, c.operand, !truth);
  if (c.kind === "binary" && (c.op === "&&" || c.op === "||")) {
    const both = (c.op === "&&") === truth;
    // The left side was read before the right, so says nothing of what the right then changed.
    if (stale(p, tables, i, s, c.left, c.right)) {
      if (both) return assume(p, tables, i, s, c.right, truth);
      const late = assume(p, tables, i, copyState(s), c.right, truth);
      return join(s, late);
    }
    if (both) {
      const first = assume(p, tables, i, s, c.left, truth);
      return first === undefined
        ? undefined
        : assume(p, tables, i, first!, c.right, truth);
    }
    const left = assume(p, tables, i, copyState(s), c.left, truth);
    const passed = assume(p, tables, i, s, c.left, !truth);
    const right =
      passed === undefined
        ? undefined
        : assume(p, tables, i, passed!, c.right, truth);
    return join(left, right);
  }
  if (
    c.kind !== "binary" ||
    FLIPPED[c.op] === undefined ||
    !pure(c.left) ||
    !pure(c.right)
  )
    return s;
  if (EQUATES.includes(c.op) && (c.op === "===" || c.op === "==") === truth) {
    const key = isNull(i, c.right)
      ? keyOf(tables, i, c.left)
      : isNull(i, c.left)
        ? keyOf(tables, i, c.right)
        : undefined;
    if (key !== undefined) {
      let empty = s;
      empty.gone.push(key!);
      return empty;
    }
  }
  const op = truth ? c.op : NEGATED[c.op]!;
  const st = s;
  const a = quietly(p, tables, i, st, c.left);
  const b = quietly(p, tables, i, st, c.right);
  if (a === undefined || b === undefined) return st;
  let out: State | undefined = compared(
    p,
    tables,
    i,
    st,
    c.left,
    op,
    a!,
    b!,
    c.right,
  );
  if (out !== undefined)
    out = compared(p, tables, i, out!, c.right, FLIPPED[op]!, b!, a!, c.left);
  return out;
}

// Whether reading the right side of a condition may change something its left side reads.
function stale(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  left: Ref<Expr>,
  right: Ref<Expr>,
): boolean {
  if (pure(right)) return false;
  const was = p.quiet;
  const mark = p.changed.length;
  p.quiet = true;
  let st = copyState(s);
  value(p, tables, i, st, right);
  p.quiet = was;
  const keys = p.changed.splice(mark as i64);
  if (keys.length === 0) return false;
  let out = false;
  walk({ of: "expr", node: left }, (n) => {
    if (n.of !== "expr") return;
    const e = n.node;
    const local = e.kind === "ident" ? i.locals.get(e) : undefined;
    const name = local === undefined ? "this" : String(local!);
    if (
      (local !== undefined || e.kind === "this") &&
      keys.some((k) => k === "*" || k === name || k.startsWith(`${name}.`))
    )
      out = true;
  });
  return out;
}

// The state narrowed by `left op right`, for what `left` is: a local plus a constant, or a length
// plus a constant. `a` and `b` are both sides' values.
function compared(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: State,
  left: Ref<Expr>,
  op: string,
  a: Ref<Known>,
  b: Ref<Known>,
  right: Ref<Expr>,
): State | undefined {
  let st = s;
  const local = offsetLocal(p, tables, i, st, left);
  if (local !== undefined) {
    const by = local!.by;
    let bound: Known = plain(-HUGE, HUGE);
    if (op === "<") bound.hi = b.hi - 1n - by;
    else if (op === "<=") bound.hi = b.hi - by;
    else if (op === ">") bound.lo = b.lo + 1n - by;
    else if (op === ">=") bound.lo = b.lo - by;
    else if (op === "===" || op === "==") bound = plain(b.lo - by, b.hi - by);
    else if (b.lo === b.hi) bound.not = [b.lo - by];
    // How the right side stands to arrays' lengths carries over.
    if (op === "<" || op === "<=") {
      const less = op === "<" ? 1n : 0n;
      bound.below = b.below.map((x) => ({ key: x.key, by: x.by - less - by }));
      const length = offsetLength(p, tables, i, st, right);
      if (
        length !== undefined &&
        !bound.below.some((x) => x.key === length!.key)
      )
        bound.below.push({ key: length!.key, by: length!.by - less - by });
    }
    const was = factOf(st, local!.local);
    const k = {
      lo: a.lo - by,
      hi: a.hi - by,
      not: a.not.map((v) => v - by),
      below: shifted(a, -by),
    };
    const merged = meet(was !== undefined ? (meet(was!, k) ?? k) : k, bound);
    if (merged === undefined) return undefined;
    setFact(st, local!.local, merged);
    return st;
  }
  const length = offsetLength(p, tables, i, st, left);
  if (length !== undefined) {
    let floor = -HUGE;
    if (op === ">") floor = b.lo + 1n - length!.by;
    else if (op === ">=" || op === "===" || op === "==")
      floor = b.lo - length!.by;
    else if (
      (op === "!==" || op === "!=") &&
      b.lo === b.hi &&
      b.lo - length!.by === leastLength(st, length!.key)
    )
      floor = b.lo - length!.by + 1n;
    const had = leastLength(st, length!.key);
    if (length!.exact && op === "<" && b.hi - 1n - length!.by < had)
      return undefined;
    if (length!.exact && op === "<=" && b.hi - length!.by < had)
      return undefined;
    setLength(st, length!.key, floor);
  }
  return st;
}

// Forgets what is known of the locals a pattern names, which it gives new values, and of every
// place, since it may name any.
function forgetNamed(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  s: Mut<State>,
  pattern: Ref<Pattern>,
): void {
  let names: string[] = [];
  walk({ of: "pattern", node: pattern }, (n) => {
    if (n.of === "pattern") {
      const node = n.node;
      if (node.kind === "ident") names.push(node.name);
    } else if (n.of === "expr") {
      const node = n.node;
      if (node.kind === "ident") names.push(node.name);
    }
  });
  const facts = s.facts
    .filter((f) => !names.includes(tables.arenas.localOf(f.local).name))
    .map((f) => ({
      local: f.local,
      known: plain(f.known.lo, f.known.hi),
    }));
  forget(p, s, "*");
  s.facts = facts;
}

// The state after a list of statements, or undefined when control never comes out the end.
function run(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: State | undefined,
  stmts: Ref<Stmt[]>,
): State | undefined {
  if (s === undefined) return undefined;
  const outer = [...s!.held];
  let st: State | undefined = s;
  for (const stmt of stmts) {
    if (st === undefined) return undefined;
    if (i.unreached !== undefined && i.unreached!.has(stmt)) continue;
    const mark = p.pending;
    st = statement(p, tables, i, st!, stmt);
    p.pending = mark;
  }
  if (st !== undefined && stmts.length > 0) {
    const last: Ref<Stmt> = stmts[stmts.length - 1]!;
    leave(p, tables, st!, outer, { start: last.start, end: last.end });
  }
  return st;
}

function statement(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: State,
  stmt: Ref<Stmt>,
): State | undefined {
  let st = s;
  switch (stmt.kind) {
    case "expr":
      value(p, tables, i, st, stmt.expr);
      return st;
    case "let": {
      if (stmt.keyword === "using" || stmt.keyword === "await using") {
        refuse(p, stmt, "nopanic.using");
        return st;
      }
      for (const d of stmt.declarations) {
        const local =
          stmt.declarations.length === 1 && d.target.kind === "ident"
            ? i.locals.getById(stmt.id)
            : undefined;
        const type =
          local === undefined ? undefined : tables.arenas.localOf(local!).type;
        if (d.init !== undefined && type !== undefined)
          hand(p, tables, d.init!, type);
        const v =
          d.init === undefined ? undefined : value(p, tables, i, st, d.init!);
        if (local !== undefined && type !== undefined) {
          forget(p, st, String(local!));
          const typed = typeRange(tables, type!);
          if (v !== undefined && typed !== undefined)
            setFact(st, local!, meet(typed!, v!));
          const written =
            d.init === undefined ? undefined : literalLength(d.init!);
          if (written !== undefined) setLength(st, String(local!), written!);
          hold(p, tables, st, local!);
          if (d.init === undefined || isNull(i, d.init!))
            st.gone.push(String(local!));
        } else forgetNamed(p, tables, st, d.target);
      }
      return st;
    }
    case "return": {
      const arm = p.arm.clone();
      if (stmt.value !== undefined) {
        if (arm === undefined) hand(p, tables, stmt.value!, undefined);
        else handed(p, stmt.value!, arm!.kept, arm!.lends);
        value(p, tables, i, st, stmt.value!);
      }
      leave(p, tables, st, arm === undefined ? [] : arm!.held, stmt);
      // In a match arm's block it gives the arm's value.
      if (p.arm !== undefined) p.arm!.after = join(p.arm!.after.clone(), st);
      return undefined;
    }
    case "throw": {
      const mark = p.pending;
      hand(p, tables, stmt.value, undefined);
      value(p, tables, i, st, stmt.value);
      p.pending = mark;
      raise(p, tables, i, st, stmt);
      return undefined;
    }
    case "if": {
      value(p, tables, i, st, stmt.cond);
      const yes = assume(p, tables, i, copyState(st), stmt.cond, true);
      const no = assume(p, tables, i, st, stmt.cond, false);
      const a = run(p, tables, i, yes, stmt.then);
      const b =
        stmt.else === undefined ? no : run(p, tables, i, no, stmt.else!);
      return join(a, b);
    }
    case "block":
    case "unsafe":
      return run(p, tables, i, st, stmt.body);
    case "while":
      return loop(
        p,
        tables,
        i,
        st,
        stmt,
        stmt.cond,
        true,
        stmt.body,
        undefined,
        undefined,
        undefined,
      );
    case "doWhile":
      return loop(
        p,
        tables,
        i,
        st,
        stmt,
        stmt.cond,
        false,
        stmt.body,
        undefined,
        undefined,
        undefined,
      );
    case "for": {
      const outer = [...st.held];
      let started: State | undefined;
      if (stmt.init === undefined) started = st;
      else started = statement(p, tables, i, st, stmt.init!);
      if (started === undefined) return undefined;
      const passes = counted(p, tables, i, started!, stmt);
      let ended = loop(
        p,
        tables,
        i,
        started!,
        stmt,
        stmt.test,
        true,
        stmt.body,
        stmt.update,
        passes,
        undefined,
      );
      if (ended !== undefined) leave(p, tables, ended!, outer, stmt);
      return ended;
    }
    case "forOf":
    case "forIn": {
      value(p, tables, i, st, stmt.right);
      const held = heldBy(tables, typeOf(i, stmt.right));
      if (
        stmt.kind === "forOf" &&
        held.kind !== "array" &&
        held.kind !== "fixed" &&
        held.kind !== "string" &&
        !isCollection(tables, typeOf(i, stmt.right))
      ) {
        refuse(
          p,
          { start: stmt.right.start, end: stmt.right.end },
          "nopanic.forOf",
        );
        return st;
      }
      return loop(
        p,
        tables,
        i,
        st,
        stmt,
        undefined,
        true,
        stmt.body,
        undefined,
        MAX_LENGTH,
        stmt.left.id,
      );
    }
    case "labeled": {
      const inner: Ref<Stmt> = stmt.body;
      // A loop it labels takes the jumps to the label as its own.
      const looping =
        inner.kind === "while" ||
        inner.kind === "doWhile" ||
        inner.kind === "for" ||
        inner.kind === "forOf" ||
        inner.kind === "forIn";
      if (looping) p.labels.push(stmt.id);
      const outer = [...st.held];
      const after = statement(p, tables, i, st, inner);
      return join(after, taken(p, tables, outer, stmt, "breaks", [stmt.id]));
    }
    case "break":
    case "continue": {
      const to = i.jumps.get(stmt);
      if (to !== undefined) {
        const jump: Jump = { target: to!.id, state: copyState(st) };
        if (stmt.kind === "break") p.breaks.push(jump);
        else p.continues.push(jump);
      }
      return undefined;
    }
    case "switch": {
      value(p, tables, i, st, stmt.discriminant);
      compares(p, tables, typeOf(i, stmt.discriminant), {
        start: stmt.discriminant.start,
        end: stmt.discriminant.end,
      });
      const outer = [...st.held];
      let fall: State | undefined = undefined;
      let defaulted = false;
      // Every test runs before `default`'s body does, wherever it is written.
      let entries: State[] = [];
      for (const c of stmt.cases) {
        if (c.test === undefined) defaulted = true;
        else value(p, tables, i, st, c.test!);
        entries.push(copyState(st));
      }
      let at: usize = 0;
      for (const c of stmt.cases) {
        const entry =
          c.test === undefined ? copyState(st) : copyState(entries[at]!);
        at++;
        fall = run(p, tables, i, join(entry, fall), c.body);
      }
      const ended = defaulted ? fall : join(fall, st);
      return join(ended, taken(p, tables, outer, stmt, "breaks", [stmt.id]));
    }
    case "try": {
      const before = copyState(st);
      const mark = p.changed.length;
      const [breaks, continues] = [p.breaks.length, p.continues.length];
      const trying = p.trying.clone();
      const thrown = p.thrown.clone();
      const hasHandler =
        stmt.handler !== undefined && i.caught.get(stmt) !== undefined;
      if (hasHandler) {
        p.trying = [...before.held];
        p.thrown = undefined;
      }
      let out = run(p, tables, i, st, stmt.block);
      const raised = p.thrown.clone();
      p.trying = trying;
      p.thrown = thrown;
      if (hasHandler) {
        // An error may come after any of the block's changes, or before them all.
        let caught = interrupted(p, before, mark);
        if (raised !== undefined) caught.gone = [...raised!.gone];
        const type = i.caught.get(stmt);
        if (type !== undefined && risky(p, tables, type!))
          refuse(p, stmt, "nopanic.dropCaught");
        out = join(out, run(p, tables, i, caught, stmt.handler!));
      }
      if (stmt.finalizer === undefined) return out;
      const reached = out !== undefined;
      const gone: string[] = out === undefined ? [] : [...out!.gone];
      const stopped = interrupted(p, before, mark);
      const last = p.changed.length;
      let finished = run(p, tables, i, join(out, stopped), stmt.finalizer!);
      // The `break`s and `continue`s that left the block run it on their way.
      const keys = p.changed.slice(last as i64);
      for (let at = breaks; at < p.breaks.length; at++)
        drain(p.breaks[at]!.state, keys);
      for (let at = continues; at < p.continues.length; at++)
        drain(p.continues[at]!.state, keys);
      if (!reached || finished === undefined) return undefined;
      for (const key of gone)
        if (!touched(key, keys) && !finished!.gone.includes(key))
          finished!.gone.push(key);
      return finished;
    }
    default:
      // Declarations, `comptime` blocks run while compiling, and empty statements.
      return st;
  }
}

// The state before some statements as an error or a jump leaving them part way finds it, without
// anything they changed since `mark`.
function interrupted(p: Ref<Prover>, before: Ref<State>, mark: usize): State {
  let out = copyState(before);
  drain(out, p.changed.slice(mark as i64));
  return out;
}

// How many elements an array literal holds, when it spreads nothing.
function literalLength(e: Ref<Expr>): bigint | undefined {
  if (
    e.kind !== "array" ||
    !e.elements.every((x) => x !== undefined && x!.kind !== "spread")
  )
    return undefined;
  return BigInt(e.elements.length);
}

function isCollection(tables: Ref<Tables>, t: Type | undefined): boolean {
  if (t === undefined || typeof t === "string") return false;
  const r = tables.typing.recRef(t as Exclude<Type, string>);
  if (r.kind === "ref") return isCollection(tables, r.to);
  return r.kind === "map";
}

// The most passes a `for` loop makes, when it counts a local up by a constant to a bound no
// larger than any array's length and nothing else in it gives that local a value.
function counted(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  stmt: Ref<Extract<Stmt, { kind: "for" }>>,
): bigint | undefined {
  if (stmt.test === undefined || stmt.update === undefined) return undefined;
  const test: Ref<Expr> = stmt.test!;
  const step: Ref<Expr> = stmt.update!;
  if (test.kind !== "binary" || (test.op !== "<" && test.op !== "<="))
    return undefined;
  const counter = offsetLocal(p, tables, i, s, test.left);
  if (
    counter === undefined ||
    (offsetLength(p, tables, i, s, test.right) === undefined &&
      test.right.kind !== "int")
  )
    return undefined;
  if (test.right.kind === "int" && test.right.value > MAX_LENGTH)
    return undefined;
  let stepped: LocalId | undefined = undefined;
  if (
    step.kind === "update" &&
    step.op === "++" &&
    step.operand.kind === "ident"
  )
    stepped = i.locals.get(step.operand);
  if (
    step.kind === "assign" &&
    step.op === "+=" &&
    step.target.kind === "ident" &&
    step.value.kind === "int" &&
    step.value.value >= 1n
  )
    stepped = i.locals.get(step.target);
  if (stepped === undefined || stepped !== counter!.local) return undefined;
  const seen = writes(tables, i, stmt.body);
  if (
    seen.steps.some((x) => x.local === counter!.local) ||
    seen.blocked.includes(tables.arenas.localOf(counter!.local).name)
  )
    return undefined;
  // Counting from below 0 could take more passes than a length allows.
  const start = factOf(s, counter!.local);
  if (start === undefined || start!.lo < 0n) return undefined;
  return MAX_LENGTH + 1n;
}

// Takes out the jumps of one kind to any of `targets`, joined, each leaving the scopes of the
// locals `outer` hasn't.
function taken(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  outer: Ref<LocalId[]>,
  at: Ref<Span>,
  which: "breaks" | "continues",
  targets: Ref<usize[]>,
): State | undefined {
  let out: State | undefined = undefined;
  let kept: Jump[] = [];
  let list = which === "breaks" ? p.breaks.splice(0) : p.continues.splice(0);
  while (list.length > 0) {
    const j = list.shift()!;
    if (targets.includes(j.target)) {
      let st = copyState(j.state);
      leave(p, tables, st, outer, at);
      out = join(out, st);
    } else kept.push(j);
  }
  if (which === "breaks") p.breaks = kept;
  else p.continues = kept;
  return out;
}

// A loop run to a fixpoint: the state at its head grows until a pass adds nothing to it, a bound
// that grows pushed past every type's range, except a counter's, held by `counters`. Refusals made
// on the way hold for the fixpoint too, whose states are larger.
// `left` is a `for...of`'s variable, given a new value on each pass.
function loop(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: State,
  at: Ref<Span & { id: usize }>,
  cond: Ref<Expr | undefined>,
  condFirst: boolean,
  body: Ref<Stmt[]>,
  step: Ref<Expr | undefined>,
  passes: bigint | undefined,
  left: usize | undefined,
): State | undefined {
  const outer = [...s.held];
  let targets = [at.id];
  for (const l of p.labels.splice(0)) targets.push(l);
  const caps: Cap[] =
    passes === undefined ? [] : counters(tables, i, s, body, step, passes!);
  let head = capped(tables, copyState(s), caps);
  for (let round = 0; round < 8; round++) {
    taken(p, tables, outer, at, "breaks", targets);
    taken(p, tables, outer, at, "continues", targets);
    let entry = copyState(head);
    // A pattern whose names aren't known forgets everything.
    if (left !== undefined) {
      const local = i.locals.getById(left!);
      if (local !== undefined) {
        forget(p, entry, String(local!));
        if (risky(p, tables, tables.arenas.localOf(local!).type))
          refuse(p, at, "nopanic.dropValue");
      } else forget(p, entry, "*");
    }
    let exit: State | undefined = undefined;
    if (cond !== undefined && condFirst) value(p, tables, i, entry, cond!);
    // A `for...of` may end before any pass.
    if (cond === undefined) exit = copyState(entry);
    else if (condFirst)
      exit = assume(p, tables, i, copyState(entry), cond!, false);
    const passing =
      cond !== undefined && condFirst
        ? assume(p, tables, i, entry, cond!, true)
        : entry;
    const ran = run(p, tables, i, passing, body);
    let end = join(ran, taken(p, tables, outer, at, "continues", targets));
    if (end !== undefined && cond !== undefined && !condFirst) {
      let tested = end!;
      value(p, tables, i, tested, cond!);
      exit = join(exit, assume(p, tables, i, copyState(tested), cond!, false));
      end = assume(p, tables, i, tested, cond!, true);
    }
    if (end !== undefined && step !== undefined) {
      let stepped = end!;
      value(p, tables, i, stepped, step!);
      end = stepped;
    }
    exit = join(exit, taken(p, tables, outer, at, "breaks", targets));
    const next = capped(tables, join(copyState(head), end)!, caps);
    if (within(next, head)) return exit;
    head = capped(tables, widen(head, next), caps);
  }
  refuse(p, at, "nopanic.loop");
  return undefined;
}

// A counter's bounds at a loop's head: at most `hi`, at least `lo`.
type Cap = { local: LocalId; lo: bigint; hi: bigint };

// The locals a loop making at most `passes` passes only counts with: each write `n++` or
// `n += c` for a constant c, or each `n--` or `n -= c`, none in a loop inside it. One rises by at
// most the sum of its steps on each pass, so stays within its start plus that many times `passes`.
function counters(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Ref<State>,
  body: Ref<Stmt[]>,
  step: Ref<Expr | undefined>,
  passes: bigint,
): Cap[] {
  let seen = writes(tables, i, body);
  if (step !== undefined)
    walk({ of: "expr", node: step! }, (n) => noteStep(tables, i, seen, n));
  const { nested, blocked, steps } = seen;
  let caps: Cap[] = [];
  let done: LocalId[] = [];
  for (const x of steps) {
    if (done.includes(x.local)) continue;
    done.push(x.local);
    const mine = steps.filter((y) => y.local === x.local);
    if (blocked.includes(tables.arenas.localOf(x.local).name)) continue;
    if (mine.some((y) => y.by === undefined || nested.has(y.id))) continue;
    const up = mine.every((y) => y.by! > 0n);
    const down = mine.every((y) => y.by! < 0n);
    if (!up && !down) continue;
    let total = 0n;
    for (const y of mine) total = total + abs(y.by!);
    const start =
      factOf(s, x.local) ??
      typeRange(tables, tables.arenas.localOf(x.local).type);
    if (start === undefined) continue;
    caps.push(
      up
        ? { local: x.local, lo: -HUGE, hi: start!.hi + total * passes }
        : { local: x.local, lo: start!.lo - total * passes, hi: HUGE },
    );
  }
  return caps;
}

function writes(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  body: Ref<Stmt[]>,
): Seen {
  let seen: Seen = {
    nested: new Set<usize>(),
    blocked: [],
    read: new Set<usize>(),
    written: new Set<usize>(),
    steps: [],
  };
  walk({ of: "stmts", node: body }, (n) => noteStep(tables, i, seen, n));
  return seen;
}

// What a loop's body writes, as `counters` reads it: the expressions inside loops nested in it, the
// names a destructuring or a mutable reference may change, the names only read or written in place,
// the targets written, and each step taken.
type Seen = {
  nested: Set<usize>;
  blocked: string[];
  read: Set<usize>;
  written: Set<usize>;
  steps: { local: LocalId; by: bigint | undefined; id: usize }[];
};

function noteStep(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  seen: Mut<Seen>,
  n: AnyNode,
): void {
  if (n.of === "stmt") {
    const st = n.node;
    if (
      st.kind === "while" ||
      st.kind === "doWhile" ||
      st.kind === "for" ||
      st.kind === "forOf" ||
      st.kind === "forIn"
    ) {
      walk({ of: "stmt", node: st }, (m) => {
        if (m.of === "expr") seen.nested.add(m.node.id);
      });
    }
    return;
  }
  if (n.of !== "expr") return;
  const e = n.node;
  for (const l of stirred(tables, i, e))
    seen.blocked.push(tables.arenas.localOf(l).name);
  if (e.kind === "destructure") {
    walk({ of: "pattern", node: e.pattern }, (m) => {
      if (m.of === "pattern") {
        const node = m.node;
        if (node.kind === "ident") seen.blocked.push(node.name);
      } else if (m.of === "expr") {
        const node = m.node;
        if (node.kind === "ident") seen.blocked.push(node.name);
      }
    });
  }
  // Lent mutably, it may change through the reference; so may one that is a mutable reference
  // itself, anywhere but in arithmetic or as a target. Each parent is seen before its parts.
  if (e.kind === "binary" && e.op !== "??") {
    seen.read.add(e.left.id);
    seen.read.add(e.right.id);
  }
  const target =
    e.kind === "assign"
      ? e.target.id
      : e.kind === "update"
        ? e.operand.id
        : undefined;
  if (target !== undefined) {
    seen.read.add(target!);
    seen.written.add(target!);
  }
  const whole = e.kind === "object" ? typeOf(i, e) : undefined;
  if (e.kind === "object" && whole !== undefined && holdsMut(tables, whole!))
    for (const prop of e.props)
      if (prop.kind === "shorthand") seen.blocked.push(prop.name);
  if (e.kind === "index") seen.read.add(e.index.id);
  const lent = i.coercions.get(e);
  if (e.kind === "ident") {
    if (
      lent !== undefined
        ? holdsMut(tables, lent!)
        : !seen.read.has(e.id) && mutable(tables, i, e)
    )
      seen.blocked.push(e.name);
  } else if (
    passes(e) &&
    (seen.written.has(e.id) || (lent !== undefined && holdsMut(tables, lent!)))
  )
    // Which name inside it changes isn't followed: `n!++`, or `b ? n : m` lent.
    walk({ of: "expr", node: e }, (m) => {
      if (m.of !== "expr") return;
      const node = m.node;
      if (node.kind === "ident") seen.blocked.push(node.name);
    });
  if (e.kind === "update" && e.operand.kind === "ident") {
    const local = i.locals.get(e.operand);
    if (local !== undefined)
      seen.steps.push({
        local: local!,
        by: e.op === "++" ? 1n : -1n,
        id: e.id,
      });
  }
  if (e.kind === "assign" && e.target.kind === "ident") {
    const local = i.locals.get(e.target);
    let by: bigint | undefined = undefined;
    if (e.value.kind === "int" && e.value.value > 0n && e.op === "+=")
      by = e.value.value;
    if (e.value.kind === "int" && e.value.value > 0n && e.op === "-=")
      by = -e.value.value;
    if (local !== undefined) seen.steps.push({ local: local!, by, id: e.id });
  }
}

function capped(tables: Ref<Tables>, s: State, caps: Ref<Cap[]>): State {
  let st = s;
  for (const c of caps) {
    const k =
      factOf(st, c.local) ??
      typeRange(tables, tables.arenas.localOf(c.local).type);
    if (k === undefined) continue;
    let held = k!;
    held.lo = most(held.lo, c.lo);
    held.hi = least(held.hi, c.hi);
    if (held.lo <= held.hi) setFact(st, c.local, held);
  }
  return st;
}
