import {
  bodyOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { integerMethod } from "./context.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { walk } from "./nodes.fsh";
import type { AnyNode } from "./walk.fsh";
import type { Expr, Pattern, Span, Stmt, TypeNode } from "./parser.fsh";
import {
  integerInfo,
  isInteger,
  range,
  type Integer,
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

// That a value is at most the length of the array named `key`, plus `by`.
type Below = { key: string; by: bigint };
// What is known of an integer: its least and greatest values, values within those it can't be,
// and how it stands to arrays' lengths.
type Known = { lo: bigint; hi: bigint; not: bigint[]; below: Below[] };
type Fact = { local: LocalId; known: Known };
type Length = { key: string; least: bigint };
type State = { facts: Fact[]; lengths: Length[] };
type Jump = { target: usize; state: State };

// One body's proof: what it is called, the first place it may panic, and the states `break` and
// `continue` carry to the statements they jump to. While `quiet`, nothing is refused: a
// condition's operands are read again only to narrow.
// `labels` are the labeled statements around the next loop, whose jumps it takes as its own.
type Prover = {
  name: string;
  refusal: CompileError | undefined;
  quiet: boolean;
  breaks: Jump[];
  continues: Jump[];
  labels: usize[];
};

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
    let p: Prover = {
      name: b.name,
      refusal: undefined,
      quiet: false,
      breaks: [],
      continues: [],
      labels: [],
    };
    const start: State = { facts: [], lengths: [] };
    run(p, tables, i, start, statementsOf(tables.arenas, i));
    if (
      p.refusal !== undefined &&
      (first === undefined || p.refusal!.start < first!.start)
    )
      first = p.refusal;
  }
  if (first !== undefined) throw first!;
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
  };
}

// A known value with the values outside `lo..hi` and at its ends that it can't be taken off; an
// undefined result is a value no state reaches.
function tidy(k: Known): Known | undefined {
  let out = k;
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
  return { facts, lengths };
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
  return true;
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

// Forgets what is known of the array named `key` and the arrays inside it, which have changed.
function forgetArray(s: Mut<State>, key: string): void {
  const under = (k: string) => k === key || k.startsWith(`${key}.`);
  s.lengths = s.lengths.filter((l) => !under(l.key));
  for (let at: usize = 0; at < s.facts.length; at++)
    s.facts[at]!.known.below = s.facts[at]!.known.below.filter(
      (b) => !under(b.key),
    );
}

// A local given a new value: what it held is gone, and so is any array it named.
function forgetLocal(s: Mut<State>, local: LocalId): void {
  setFact(s, local, undefined);
  forgetArray(s, String(local));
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
  if (name === "bigint")
    return {
      lo: most(k.lo, -HUGE),
      hi: least(k.hi, HUGE),
      not: [],
      below: k.below,
    };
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
// `this`, then each field.
function keyOf(i: Ref<Instance>, e: Ref<Expr>): string | undefined {
  if (e.kind === "this") return "this";
  if (e.kind === "ident") {
    const local = i.locals.get(e);
    return local === undefined ? undefined : String(local);
  }
  if (e.kind === "member" && !e.optional && !i.calls.has(e)) {
    const inner = keyOf(i, e.object);
    return inner === undefined ? undefined : `${inner!}.${e.name}`;
  }
  return undefined;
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
  switch (e.kind) {
    case "int":
      return plain(e.value, e.value);
    case "ident": {
      const local = i.locals.get(e);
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
      if (e.args !== undefined)
        for (const a of e.args!) value(p, tables, i, s, a);
      const target = i.calls.get(e);
      if (target === undefined) refuse(p, e, "nopanic.callUnknown");
      else callee(p, tables, target!, e);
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
        if (x !== undefined) value(p, tables, i, s, x!);
      return undefined;
    case "object":
      for (const prop of e.props)
        if (prop.kind === "property" && typeof prop.key !== "string")
          value(p, tables, i, s, prop.key as Expr);
      for (const prop of e.props) {
        if (prop.kind === "property") value(p, tables, i, s, prop.value);
        else if (prop.kind === "spread") value(p, tables, i, s, prop.value);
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
      if (e.value !== undefined) value(p, tables, i, s, e.value!);
      return undefined;
    case "destructure": {
      value(p, tables, i, s, e.value);
      forgetNamed(tables, s, e.pattern);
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
}

function mayBeEmpty(tables: Ref<Tables>, t: Type): boolean {
  if (t === "null") return true;
  if (typeof t === "string") return false;
  const r = tables.typing.recRef(t as Exclude<Type, string>);
  if (r.kind === "ref") return mayBeEmpty(tables, r.to);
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
  const t = typeOf(i, e);
  const typed = t === undefined ? undefined : typeRange(tables, t!);
  if (e.name !== "length" || typed === undefined) return typed;
  const held = heldBy(tables, typeOf(i, e.object));
  if (held.kind === "fixed") return plain(held.size, held.size);
  if (held.kind !== "array" && held.kind !== "string") return typed;
  const key = keyOf(i, e.object);
  const lo = key === undefined ? 0n : leastLength(s, key!);
  return {
    lo,
    hi: least(typed!.hi, MAX_LENGTH),
    not: [],
    below: key === undefined ? noBelow() : [{ key: key!, by: 0n }],
  };
}

// An index proven inside what it reads: at least 0, and below the least length or a length it
// is known to stay under.
function inBounds(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "index" }>>,
): void {
  const held = heldBy(tables, typeOf(i, e.object));
  const at = value(p, tables, i, s, e.index);
  if (held.kind === "static") return;
  if (held.kind === "other" || at === undefined) {
    refuse(p, e, "nopanic.indexUnknown");
    return;
  }
  const key = keyOf(i, e.object);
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
  inBounds(p, tables, i, s, e);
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
  const a = value(p, tables, i, s, e.operand);
  const t = typeOf(i, e);
  const name = t === undefined ? undefined : integerOf(tables, t!);
  if (a === undefined || name === undefined) return undefined;
  if (e.op === "-") return fits(p, e, name!, plain(-a!.hi, -a!.lo), "Negating");
  if (e.op === "+") return a;
  if (e.op === "~") {
    const n = name!;
    const signed = n === "bigint" ? true : integerInfo(n).signed;
    if (signed) return plain(-a!.hi - 1n, -a!.lo - 1n);
    const top = limitsOf(name!).hi;
    return plain(top - a!.hi, top - a!.lo);
  }
  return undefined;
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
  store(tables, i, s, e.operand, copyKnown(after));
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
  if (e.kind === "member" && i.setters.has(e)) refuse(p, e, "nopanic.setter");
  return value(p, tables, i, s, e);
}

// Records what a target now holds: a local's value, or that an array it named changed.
function store(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Expr>,
  k: Known | undefined,
): void {
  if (e.kind === "ident") {
    const local = i.locals.get(e);
    if (local === undefined) return;
    forgetLocal(s, local!);
    const t = tables.arenas.localOf(local!).type;
    const typed = typeRange(tables, t);
    if (k !== undefined && typed !== undefined)
      setFact(s, local!, meet(typed!, k!));
    return;
  }
  if (e.kind === "member") {
    const key = keyOf(i, e);
    if (key !== undefined) forgetArray(s, key!);
    const object = keyOf(i, e.object);
    if (object !== undefined && e.name === "length") forgetArray(s, object!);
  }
}

function assign(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "assign" }>>,
): Known | undefined {
  if (e.op === "=") {
    if (e.target.kind === "index") inBounds(p, tables, i, s, e.target);
    else if (e.target.kind === "member") {
      value(p, tables, i, s, e.target.object);
      if (i.setters.has(e.target)) refuse(p, e.target, "nopanic.setter");
    }
    const v = value(p, tables, i, s, e.value);
    store(tables, i, s, e.target, v === undefined ? undefined : copyKnown(v!));
    return v;
  }
  const before = target(p, tables, i, s, e.target);
  if (e.op === "&&=" || e.op === "||=" || e.op === "??=") {
    let other = copyState(s);
    value(p, tables, i, other, e.value);
    const both = join(copyState(s), other);
    replace(s, both);
    store(tables, i, s, e.target, undefined);
    return undefined;
  }
  const v = value(p, tables, i, s, e.value);
  const t = typeOf(i, e.target);
  const name = t === undefined ? undefined : integerOf(tables, t!);
  const op = e.op.slice(0, (e.op.length as i64) - 1);
  const result =
    before === undefined || v === undefined || name === undefined
      ? undefined
      : operate(p, e, op, name!, before!, v!);
  store(
    tables,
    i,
    s,
    e.target,
    result === undefined ? undefined : copyKnown(result!),
  );
  return result;
}

function binary(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: Mut<State>,
  e: Ref<Extract<Expr, { kind: "binary" }>>,
): Known | undefined {
  if (e.op === "&&" || e.op === "||" || e.op === "??") {
    value(p, tables, i, s, e.left);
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
  const b = value(p, tables, i, s, e.right);
  const t = typeOf(i, e);
  const name = t === undefined ? undefined : integerOf(tables, t!);
  if (a === undefined || b === undefined || name === undefined)
    return undefined;
  return operate(p, e, e.op, name!, a!, b!);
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
      return plain(0n, top - 1n);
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

function power(
  p: Mut<Prover>,
  at: Ref<Span>,
  name: Num,
  a: Ref<Known>,
  b: Ref<Known>,
): Known {
  if (name === "bigint" || b.lo < 0n || b.hi > 256n) {
    refuseRanged(p, at, "nopanic.exponent", [], b);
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
  return fits(p, at, name, plain(-m, m), "Power");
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
    refuse(p, at, "nopanic.bigintShift");
    return limitsOf(name);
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
  let args: (Known | undefined)[] = [];
  for (const a of e.args) args.push(value(p, tables, i, s, a));
  const target = i.calls.get(e);
  if (target !== undefined) {
    callee(p, tables, target!, e);
    // What the callee is lent, it may change.
    const params = bodyOf(
      tables.arenas,
      tables.arenas.instanceOf(target!),
    ).params;
    for (let at: usize = 0; at < e.args.length; at++) {
      const a: Ref<Expr> = e.args[at]!;
      const key = keyOf(i, a);
      if (key !== undefined) forgetArray(s, key!);
      const lent = at < params.length && lentMutably(params[at]!.type);
      const local = a.kind === "ident" ? i.locals.get(a) : undefined;
      if (lent && local !== undefined) forgetLocal(s, local!);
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
  refuse(p, e, "nopanic.callStd");
  return typed;
}

function lentMutably(t: Ref<TypeNode | undefined>): boolean {
  return t !== undefined && t.kind === "ref" && t.name === "Mut";
}

// A user function called, read through or written through: it must be proven too.
function callee(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  target: InstanceId,
  at: Ref<Span>,
): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(target));
  if (b.noPanic !== true) refuse(p, at, "nopanic.callee", [b.name]);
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
  if (tables.refinedAs.has(e)) {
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
  const from = typeOf(i, e.expr);
  if (
    from !== undefined &&
    !tables.numericAs.has(e) &&
    narrowsUnion(tables, from!, to!)
  )
    refuse(p, e, "nopanic.unionAs");
  const typed = typeRange(tables, to!);
  if (typed === undefined) return undefined;
  // An integer 'as' truncates, keeping the value when it fits.
  return v !== undefined && v!.lo >= typed!.lo && v!.hi <= typed!.hi
    ? v
    : typed;
}

// Whether an `as` from a union picks out members, which panics when the value is another.
function narrowsUnion(tables: Ref<Tables>, from: Type, to: Type): boolean {
  if (typeof from === "string") return false;
  const f = tables.typing.recRef(from as Exclude<Type, string>);
  if (f.kind !== "union") return false;
  if (from === to) return false;
  let kept: Type[] = [to];
  if (typeof to !== "string") {
    const r = tables.typing.recRef(to as Exclude<Type, string>);
    if (r.kind === "union") kept = [...r.members];
  }
  return f.members.some(
    (m) => !kept.includes(m) && !kept.includes(tables.typing.unfold(m)),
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
  let after: State | undefined = undefined;
  for (const arm of e.arms) {
    let st = copyState(s);
    if (arm.guard !== undefined) value(p, tables, i, st, arm.guard!);
    const reached =
      arm.guard !== undefined ? assume(p, tables, i, st, arm.guard!, true) : st;
    if (reached === undefined) continue;
    let r = reached!;
    const body: Ref<Expr | Extract<Stmt, { kind: "block" }>> = arm.body;
    if (body.kind === "block")
      after = join(after, run(p, tables, i, r, body.body));
    else {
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
      return pure(e.expr);
    default:
      return false;
  }
}

// A local and the constant added to it, if `e` is one read with a constant added or taken away.
function offsetLocal(
  i: Ref<Instance>,
  e: Ref<Expr>,
): { local: LocalId; by: bigint } | undefined {
  if (e.kind === "ident") {
    const local = i.locals.get(e);
    return local === undefined ? undefined : { local: local!, by: 0n };
  }
  if (e.kind === "as") return offsetLocal(i, e.expr);
  if (
    e.kind === "binary" &&
    (e.op === "+" || e.op === "-") &&
    e.right.kind === "int"
  ) {
    const inner = offsetLocal(i, e.left);
    const by = e.op === "+" ? e.right.value : -e.right.value;
    return inner === undefined
      ? undefined
      : { local: inner!.local, by: inner!.by + by };
  }
  if (e.kind === "binary" && e.op === "+" && e.left.kind === "int") {
    const inner = offsetLocal(i, e.right);
    return inner === undefined
      ? undefined
      : { local: inner!.local, by: inner!.by + e.left.value };
  }
  return undefined;
}

// An array's length and the constant added to it, if `e` is one.
function offsetLength(
  i: Ref<Instance>,
  e: Ref<Expr>,
): { key: string; by: bigint } | undefined {
  if (e.kind === "member" && e.name === "length") {
    const key = keyOf(i, e.object);
    return key === undefined ? undefined : { key: key!, by: 0n };
  }
  if (e.kind === "as") return offsetLength(i, e.expr);
  if (
    e.kind === "binary" &&
    (e.op === "+" || e.op === "-") &&
    e.right.kind === "int"
  ) {
    const inner = offsetLength(i, e.left);
    const by = e.op === "+" ? e.right.value : -e.right.value;
    return inner === undefined
      ? undefined
      : { key: inner!.key, by: inner!.by + by };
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
  const op = truth ? c.op : NEGATED[c.op]!;
  const was = p.quiet;
  p.quiet = true;
  let st = s;
  const a = value(p, tables, i, st, c.left);
  const b = value(p, tables, i, st, c.right);
  p.quiet = was;
  if (a === undefined || b === undefined) return st;
  let out: State | undefined = compared(i, st, c.left, op, a!, b!, c.right);
  if (out !== undefined)
    out = compared(i, out!, c.right, FLIPPED[op]!, b!, a!, c.left);
  return out;
}

// The state narrowed by `left op right`, for what `left` is: a local plus a constant, or a length
// plus a constant. `a` and `b` are both sides' values.
function compared(
  i: Ref<Instance>,
  s: State,
  left: Ref<Expr>,
  op: string,
  a: Ref<Known>,
  b: Ref<Known>,
  right: Ref<Expr>,
): State | undefined {
  let st = s;
  const local = offsetLocal(i, left);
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
      const length = offsetLength(i, right);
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
  const length = offsetLength(i, left);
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
    if (op === "<" && b.hi - 1n - length!.by < leastLength(st, length!.key))
      return undefined;
    if (op === "<=" && b.hi - length!.by < leastLength(st, length!.key))
      return undefined;
    setLength(st, length!.key, floor);
  }
  return st;
}

// Forgets what is known of the locals a pattern names, which it gives new values.
function forgetNamed(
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
  const gone = s.facts
    .filter((f) => names.includes(tables.arenas.localOf(f.local).name))
    .map((f) => f.local);
  for (const local of gone) forgetLocal(s, local);
}

// The locals a list of statements assigns.
function assigned(i: Ref<Instance>, stmts: Ref<Stmt[]>): LocalId[] {
  let out: LocalId[] = [];
  walk({ of: "stmts", node: stmts }, (n) => {
    if (n.of !== "expr") return;
    const e = n.node;
    let local: LocalId | undefined = undefined;
    if (e.kind === "assign" && e.target.kind === "ident")
      local = i.locals.get(e.target);
    if (e.kind === "update" && e.operand.kind === "ident")
      local = i.locals.get(e.operand);
    if (local !== undefined) out.push(local!);
  });
  return out;
}

function forgetAll(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: State,
  stmts: Ref<Stmt[]>,
): State {
  let st = s;
  for (const local of assigned(i, stmts)) forgetLocal(st, local);
  // Names a destructuring or a nested pattern gives values to are forgotten by name.
  walk({ of: "stmts", node: stmts }, (n) => {
    if (n.of !== "expr") return;
    const node = n.node;
    if (node.kind === "destructure") forgetNamed(tables, st, node.pattern);
  });
  return st;
}

// The state after a list of statements, or undefined when control never comes out the end.
function run(
  p: Mut<Prover>,
  tables: Ref<Tables>,
  i: Ref<Instance>,
  s: State | undefined,
  stmts: Ref<Stmt[]>,
): State | undefined {
  let st = s;
  for (const stmt of stmts) {
    if (st === undefined) return undefined;
    if (i.unreached !== undefined && i.unreached!.has(stmt)) continue;
    st = statement(p, tables, i, st!, stmt);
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
        const v =
          d.init === undefined ? undefined : value(p, tables, i, st, d.init!);
        const local =
          stmt.declarations.length === 1 ? i.locals.get(stmt) : undefined;
        if (local !== undefined && d.target.kind === "ident") {
          forgetLocal(st, local!);
          const typed = typeRange(tables, tables.arenas.localOf(local!).type);
          if (v !== undefined && typed !== undefined)
            setFact(st, local!, meet(typed!, v!));
          const written =
            d.init === undefined ? undefined : literalLength(d.init!);
          if (written !== undefined) setLength(st, String(local!), written!);
        } else forgetNamed(tables, st, d.target);
      }
      return st;
    }
    case "return":
      if (stmt.value !== undefined) value(p, tables, i, st, stmt.value!);
      return undefined;
    case "throw":
      value(p, tables, i, st, stmt.value);
      return undefined;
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
      let started: State | undefined = undefined;
      if (stmt.init === undefined) started = st;
      else started = statement(p, tables, i, st, stmt.init!);
      if (started === undefined) return undefined;
      const passes = counted(i, started!, stmt);
      return loop(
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
      const after = statement(p, tables, i, st, inner);
      return join(after, taken(p, "breaks", [stmt.id]));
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
      let fall: State | undefined = undefined;
      let defaulted = false;
      for (const c of stmt.cases) {
        if (c.test === undefined) defaulted = true;
        else value(p, tables, i, st, c.test!);
        fall = run(p, tables, i, join(copyState(st), fall), c.body);
      }
      const ended = defaulted ? fall : join(fall, st);
      return join(ended, taken(p, "breaks", [stmt.id]));
    }
    case "try": {
      const before = copyState(st);
      const after = run(p, tables, i, st, stmt.block);
      const thrown = forgetAll(tables, i, copyState(before), stmt.block);
      const handled =
        stmt.handler === undefined
          ? undefined
          : run(p, tables, i, copyState(thrown), stmt.handler!);
      const out = stmt.handler === undefined ? after : join(after, handled);
      if (stmt.finalizer === undefined) return out;
      const reached = out !== undefined;
      const finished = run(p, tables, i, join(out, thrown), stmt.finalizer!);
      return reached ? finished : undefined;
    }
    default:
      // Declarations, `comptime` blocks run while compiling, and empty statements.
      return st;
  }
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
  i: Ref<Instance>,
  s: Ref<State>,
  stmt: Ref<Extract<Stmt, { kind: "for" }>>,
): bigint | undefined {
  if (stmt.test === undefined || stmt.update === undefined) return undefined;
  const test: Ref<Expr> = stmt.test!;
  const step: Ref<Expr> = stmt.update!;
  if (test.kind !== "binary" || (test.op !== "<" && test.op !== "<="))
    return undefined;
  const counter = offsetLocal(i, test.left);
  if (
    counter === undefined ||
    (offsetLength(i, test.right) === undefined && test.right.kind !== "int")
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
  if (assigned(i, stmt.body).includes(counter!.local)) return undefined;
  // Counting from below 0 could take more passes than a length allows.
  const start = factOf(s, counter!.local);
  if (start === undefined || start!.lo < 0n) return undefined;
  return MAX_LENGTH + 1n;
}

// Takes out the jumps of one kind to any of `targets`, joined.
function taken(
  p: Mut<Prover>,
  which: "breaks" | "continues",
  targets: Ref<usize[]>,
): State | undefined {
  let out: State | undefined = undefined;
  let kept: Jump[] = [];
  let list = which === "breaks" ? p.breaks.splice(0) : p.continues.splice(0);
  while (list.length > 0) {
    const j = list.shift()!;
    if (targets.includes(j.target)) out = join(out, copyState(j.state));
    else kept.push(j);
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
  let targets = [at.id];
  for (const l of p.labels.splice(0)) targets.push(l);
  const caps: Cap[] =
    passes === undefined ? [] : counters(tables, i, s, body, step, passes!);
  let head = capped(tables, copyState(s), caps);
  for (let round = 0; round < 8; round++) {
    taken(p, "breaks", targets);
    taken(p, "continues", targets);
    let entry = copyState(head);
    // A pattern whose names aren't known forgets everything.
    if (left !== undefined) {
      const local = i.locals.getById(left!);
      if (local !== undefined) forgetLocal(entry, local!);
      else entry.facts = [];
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
    let end = join(ran, taken(p, "continues", targets));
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
    exit = join(exit, taken(p, "breaks", targets));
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
  let seen: Seen = { nested: new Set<usize>(), blocked: [], steps: [] };
  walk({ of: "stmts", node: body }, (n) => noteStep(i, seen, n));
  if (step !== undefined)
    walk({ of: "expr", node: step! }, (n) => noteStep(i, seen, n));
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

// What a loop's body writes, as `counters` reads it: the expressions inside loops nested in it, the
// names a destructuring or a call may change, and each step taken.
type Seen = {
  nested: Set<usize>;
  blocked: string[];
  steps: { local: LocalId; by: bigint | undefined; id: usize }[];
};

function noteStep(i: Ref<Instance>, seen: Mut<Seen>, n: AnyNode): void {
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
  // A call may be lent a local to change.
  if (e.kind === "call") {
    for (const a of e.args) if (a.kind === "ident") seen.blocked.push(a.name);
  }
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
