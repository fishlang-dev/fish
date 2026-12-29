// case: recursive_type_given_as_another
// expect: { up: { up: null, v: 'b' }, v: 'a' }
// expect: { up: { up: null, v: 'b' }, v: 'a' }
// expect: { up: { up: null, v: 'b' }, v: 'a' }
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
type C = { v: string; up: C | null };
function main(): void {
  const b: B = mk();
  console.log(b);
  const c: C = b;
  console.log(c);
  console.log(mk() as B);
}
// case: recursive_types_compared
// expect: true true false
// expect: false false true
// expect: true false
// expect: true true
// expect: true 1 true
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
const same = (): B => ({ v: "a", up: { v: "b", up: null } });
const other = (): B => ({ v: "a", up: null });
function main(): void {
  const a = mk();
  const b = same();
  console.log(a === b, b === a, a !== b);
  console.log(a === other(), other() === a, a !== other());
  const some: A | null = [1].length === 1 ? mk() : null;
  const none: B | null = [1].length === 1 ? null : same();
  console.log(some === b, some === none);
  const x = { n: 1, t: mk() };
  const y = { n: 1, t: same() };
  console.log(x === y, [mk() as B].includes(b));
  const list: B[] = [other(), same()];
  console.log(
    list.includes(mk() as B),
    list.indexOf(mk() as B),
    list.some((t) => t === mk()),
  );
}
// case: recursive_types_differing_in_name_only
// expect: { up: { up: null, v: 2 }, v: 1 }
// expect: { up: null, v: 5 } { up: null, v: 5 }
// expect: true false
// expect: 4 3
type P = { v: i64; up: P | null };
type Q = { v: i64; up: Q | null };
const mk = (): P => ({ v: 1, up: { v: 2, up: null } });
function main(): void {
  let q: Q = mk();
  console.log(q);
  q = { v: 5, up: null };
  const p: P = q.clone();
  console.log(p, q);
  console.log(p === q, mk() === q);
  let all: Q[] = [];
  for (let i: i64 = 0; i < 4; i++) {
    const one: P = { v: i, up: null };
    all.push(one);
  }
  console.log(all.length, all[3]!.v);
}
// case: recursive_type_dropping_a_field
// expect: {"v":"aaaaaaaaaaaaaaaaaaaa","up":{"v":"b","up":null}}
// expect: {"v":"aaaaaaaaaaaaaaaaaaaa","up":{"v":"b","up":null}}
// expect: true true
type A = { v: string; x: string; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({
  v: "a".repeat(20),
  x: "x".repeat(20),
  up: { v: "b", x: "", up: null },
});
function made(): B {
  const a = mk();
  return a;
}
function main(): void {
  let b: B = mk();
  console.log(JSON.stringify(b));
  b = made();
  console.log(JSON.stringify(b));
  console.log(b === mk(), mk() === b);
}
// case: recursive_type_put_into_places
// expect: ab ab ab
// expect: ab ab
// expect: ab
// expect: ab z
// expect: 3 ab
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
type Box = { t: B; n: i64 };
class Held {
  t: B = mk();
  u: B | null;
  constructor(u: B) {
    this.u = u;
  }
}
const show = (b: Ref<B>): string => `${b.v}${b.up === null ? "" : b.up.v}`;
function main(): void {
  const t = mk();
  const a = mk();
  let box: Box = { t, n: 1 };
  const spread: Box = { ...{ t: mk(), n: 2 } };
  const first = show(box.t);
  box.t = a;
  console.log(first, show(box.t), show(spread.t));
  let held = new Held(mk());
  held.t = mk();
  console.log(show(held.t), held.u === null ? "" : show(held.u));
  const byName = new Map<string, B>([["k", mk()]]);
  for (const b of byName.values()) console.log(show(b));
  let some: B | null = null;
  some ??= mk();
  const o: A | null = [1].length === 1 ? null : mk();
  const chosen: B = o ?? { v: "z", up: null };
  console.log(show(some), show(chosen));
  let all: B[] = [mk(), { v: "z", up: null }];
  all.push(mk());
  console.log(all.length, show(all[2]!));
}
// case: recursive_type_lent_as_another
// expect: 2 2 1
// expect: a a
// expect: 2 2 2
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
const len = (b: Ref<B>): i64 => (b.up === null ? 1 : 1 + len(b.up));
function main(): void {
  const a = mk();
  console.log(len(a), len(a as B), a.up === null ? 0 : len(a.up));
  const r: Ref<B> = a;
  console.log(r.v, a.v);
  let lengths: i64[] = [];
  for (let i = 0; i < 3; i++)
    lengths.push(len({ v: "a", up: { v: "b", up: null } }));
  console.log(lengths[0]!, lengths[1]!, lengths[2]!);
}
// case: recursive_type_through_calls
// expect: ab
// expect: ab ab
// expect: ab
// expect: caught late
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
interface Maker {
  get(): B;
}
class Made {
  get(): A {
    return mk();
  }
}
const show = (b: Ref<B>): string => `${b.v}${b.up === null ? "" : b.up.v}`;
function late(n: i64): B throws Error {
  const a = mk();
  if (n > 0) throw new Error("late");
  return a;
}
function* each(): Generator<B> {
  yield mk();
}
async function later(): Promise<B> {
  return mk();
}
async function main(): Promise<void> {
  const maker: Dyn<Maker> = new Made();
  console.log(show(maker.get()));
  const make: () => B = mk;
  for (const b of each()) console.log(show(make()), show(b));
  const waited = await later();
  console.log(show(waited));
  try {
    console.log(show(late(1)));
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: recursive_unions_given_as_another
// expect: (a b)
// expect: a
// expect: (b a)
// expect: true
type A = { k: "leaf"; v: "a" | "b" } | { k: "node"; l: A; r: A };
type B = { k: "leaf"; v: string } | { k: "node"; l: B; r: B };
const mk = (): A => ({
  k: "node",
  l: { k: "leaf", v: "a" },
  r: { k: "leaf", v: "b" },
});
function text(t: Ref<B>): string {
  return t.k === "leaf" ? t.v : `(${text(t.l)} ${text(t.r)})`;
}
function main(): void {
  const b: B = mk();
  console.log(text(b));
  const a = mk();
  if (a.k === "node") {
    const l: B = a.l;
    console.log(text(l));
  }
  const c = mk();
  switch (c.k) {
    case "node": {
      const { l, r } = c;
      const turned: B = { k: "node", l: r, r: l };
      console.log(text(turned));
      break;
    }
    case "leaf":
      break;
  }
  console.log(mk() === b);
}
// case: mutually_recursive_types_given_as_another
// expect: { g: { f: { g: null, n: 'b' } }, n: 'a' }
// expect: { g: { h: { f: [Object] } }, n: 'a' }
// expect: { up: { up: { up: null, v: 3 }, v: 2 }, v: 1 }
// expect: [ 'a', [ 'b', null ] ]
// expect: { up: { up: null, v: 'b' }, v: 'a' }
type F = { n: "a" | "b"; g: G | null };
type G = { f: F | null };
type T = { n: string; g: U | null };
type U = { f: T | null };
type R1 = { n: "a" | "b"; g: R2 | null };
type R2 = { h: R3 | null };
type R3 = { f: R1 | null };
type S1 = { n: string; g: S2 | null };
type S2 = { h: S3 | null };
type S3 = { f: S1 | null };
type Two = { v: i64; up: { v: i64; up: Two | null } | null };
type One = { v: i64; up: One | null };
type X = ["a" | "b", X | null];
type Y = [string, Y | null];
type List<V> = { v: V; up: List<V> | null };
function main(): void {
  const f: F = { n: "a", g: { f: { n: "b", g: null } } };
  const t: T = f;
  console.log(t);
  const r: R1 = { n: "a", g: { h: { f: { n: "b", g: null } } } };
  const s: S1 = r;
  console.log(s);
  const two: Two = { v: 1, up: { v: 2, up: { v: 3, up: null } } };
  const one: One = two;
  console.log(one);
  const x: X = ["a", ["b", null]];
  const y: Y = x;
  console.log(y);
  const l: List<"a" | "b"> = { v: "a", up: { v: "b", up: null } };
  const m: List<string> = l;
  console.log(m);
}
// case: recursive_class_given_as_an_object_type
// expect: {"v":"a","up":{"v":"b","up":null}}
class A {
  v: string;
  up: A | null;
  constructor(v: string, up: A | null) {
    this.v = v;
    this.up = up;
  }
}
type B = { v: string; up: B | null };
function main(): void {
  const b: B = new A("a", new A("b", null));
  console.log(JSON.stringify(b));
}
// case: recursive_types_in_comptime
// expect: a b true
// expect: a b true
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
function text(): string {
  const b: B = mk();
  const same: B = { v: "a", up: { v: "b", up: null } };
  return `${b.v} ${b.up?.v ?? ""} ${mk() === same}`;
}
const early: string = comptime text();
function main(): void {
  console.log(early);
  console.log(text());
}
// case: recursive_type_never_copied
// expect: 1
// expect: closed
// expect: closed
class D {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type P = { v: i64; d: D; up: P | null };
type Q = { v: i64; d: D; up: Q | null };
function main(): void {
  const p: P = { v: 1, d: new D(), up: { v: 2, d: new D(), up: null } };
  const q: Q = p;
  console.log(q.v);
}
// case: recursive_type_never_copied_into_another
// error: becomes a '{ d: D; up: null | B; v: string }' only by being copied, and it holds a value that is never copied; declare both with one type
class D {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type A = { v: "a" | "b"; d: D; up: A | null };
type B = { v: string; d: D; up: B | null };
function main(): void {
  const a: A = { v: "a", d: new D(), up: null };
  const b: B = a;
  console.log(b.v);
}

// case: read_through_a_parameter
type Kind = { kind: "a" | "b"; name: string; up: Kind | null };
type Named = { kind: string; name: string; up: Named | null };

function make(): Kind {
  return {
    kind: "a",
    name: "inner".repeat(4),
    up: { kind: "b", name: "outer".repeat(4), up: null },
  };
}

function last(n: Ref<Named>): string {
  return n.up === null ? n.name : last(n.up);
}

function above(n: Named): Named | null {
  return n.up;
}

function matched(n: Ref<Named>): string {
  return match (n) {
    case { up: null } => "none",
    case { up: { name } } if name.length > 90 => "long",
    case { up: { name } } => name,
  };
}

function taken(n: Named): string {
  const { up, name } = n;
  return up === null ? name : up.name;
}

function held(h: { n: Named; s: string }): string {
  return h.n.name + h.s;
}

async function waited(n: Named): Promise<string> {
  await sleep(1);
  const up = n.up;
  await sleep(1);
  return up === null ? "none" : up.name;
}

async function main(): Promise<void> {
  const k = make();
  // expect: outerouterouterouter innerinnerinnerinner
  console.log(last(k), k.name);
  // expect: { kind: 'b', name: 'outerouterouterouter', up: null }
  console.log(above(make()));
  // expect: outerouterouterouter outerouterouterouter
  console.log(matched(k), matched(k));
  // expect: outerouterouterouter
  console.log(taken(make()));
  // expect: innerinnerinnerinner!
  console.log(held({ n: make(), s: "!" }));
  // expect: outerouterouterouter
  console.log(await waited(make()));
}

// case: never_copied_through_a_parameter
class Handle {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type Kind = { kind: "a" | "b"; handle: Handle; up: Kind | null };
type Named = { kind: string; handle: Handle; up: Named | null };

function depth(n: Ref<Named>): i64 {
  // error: only by being copied, and it holds a value that is never copied
  return n.up === null ? 1 : 2;
}

function main(): void {
  const k: Kind = { kind: "a", handle: new Handle(), up: null };
  console.log(depth(k));
}

// case: never_copied_in_a_pattern
class Handle {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type Kind = { kind: "a" | "b"; handle: Handle; up: Kind | null };
type Named = { kind: string; handle: Handle; up: Named | null };

function above(n: Ref<Named>): string {
  return match (n) {
    case { up: null } => "none",
    // error: only by being copied, and it holds a value that is never copied
    case { up: { kind } } => kind,
  };
}

function main(): void {
  const k: Kind = { kind: "a", handle: new Handle(), up: null };
  console.log(above(k));
}

// case: named_through_a_bound
type Kind = { kind: "a" | "b"; name: string; up: Kind | null };
type Named = { kind: string; name: string; up: Named | null };
interface Holder {
  node: Named;
}

function make(): Kind {
  return {
    kind: "a",
    name: "inner".repeat(4),
    up: { kind: "b", name: "outer".repeat(4), up: null },
  };
}

function show(n: Ref<Named>): string {
  return n.name + (n.up === null ? "." : show(n.up));
}

function bound<T extends { node: Named }>(h: Ref<T>): string {
  const { node } = h;
  return show(node) + show(node);
}

function held(h: Ref<Holder>): string {
  const node: Ref<Named> = h.node;
  const say = (): string => show(node);
  return say() + say();
}

function parameter({ node: { name, up } }: Ref<Holder>): string {
  return name + (up === null ? "" : show(up));
}

function element(pair: Ref<[Named, string]>): string {
  const [node, end] = pair;
  return show(node) + end;
}

function looped<T extends { node: Named }>(hs: Ref<T[]>): string {
  let out = "";
  for (const { node } of hs) out += show(node);
  return out;
}

function tested(h: Ref<Holder>): string {
  if (h matches { node }) return show(node) + show(node);
  return "none";
}

function main(): void {
  const h = { node: make(), n: 1 };
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(bound(h));
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(held(h));
  // expect: innerinnerinnerinnerouterouterouterouter.
  console.log(parameter(h));
  const pair: [Kind, string] = [make(), "!"];
  // expect: innerinnerinnerinnerouterouterouterouter.!
  console.log(element(pair));
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(looped([{ node: make() }, { node: make() }]));
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(tested(h));
}

// case: named_across_an_await
type Kind = { kind: "a" | "b"; name: string; up: Kind | null };
type Named = { kind: string; name: string; up: Named | null };
interface Holder {
  node: Named;
}

function show(n: Ref<Named>): string {
  return n.name + (n.up === null ? "." : show(n.up));
}

async function late(h: Holder): Promise<string> {
  return match (h) {
    // error: a reference to the copy this converts to the type borrowed is used after the 'await' below
    case { node } => {
      await sleep(1);
      return show(node);
    },
  };
}

async function main(): Promise<void> {
  const node: Kind = { kind: "a", name: "inner", up: null };
  console.log(await late({ node }));
}

// case: shallower_value_read_as_a_recursive_field_through_a_parameter
type Link = { next: Link; s: string } | null;

function checked<T extends { next: Link }>(t: Ref<T>): string {
  if (t.next === null) return "end";
  return "more";
}

function chained<T extends { next: Link }>(t: Ref<T>): string {
  return t.next?.s ?? "none";
}

function shown<T extends { next: Link }>(t: Ref<T>): string {
  return JSON.stringify(t.next);
}

function lent<T extends { next: Link }>(t: Ref<T>): string {
  let out = "";
  const first: Ref<Link> = t.next;
  for (let i = 0; i < 3; i++) {
    const again: Ref<Link> = t.next;
    if (again === null) continue;
    out += again.s;
  }
  return `${out} ${first === null ? "none" : first.s}`;
}

function destructured<T extends { next: Link }>(t: Ref<T>): string {
  const { next } = t;
  return next === null ? "none" : next.s;
}

function moved<T extends { next: Link }>(t: T): Link {
  if (t.next === null) return null;
  const n = t.next;
  return n;
}

interface HasNext {
  next: Link;
}

function captured(t: Ref<HasNext>): string {
  const empty = () => t.next === null;
  return `${empty()} ${typeof t.next}`;
}

function main() {
  for (let i = 0; i < 2; i++) {
    const one = { next: { s: `a${i}`, next: null } };
    const two = { next: { s: `b${i}`, next: { s: `c${i}`, next: null } } };
    console.log(checked(one), chained(one), shown(one), lent(one));
    console.log(checked(two), chained(two), destructured(two), captured(two));
    const taken = moved(two);
    console.log(taken === null ? "none" : taken.s);
  }
  console.log(checked({ next: null }), chained({ next: null }));
}
// expect: more a0 {"next":null,"s":"a0"} a0a0a0 a0
// expect: more b0 b0 false object
// expect: b0
// expect: more a1 {"next":null,"s":"a1"} a1a1a1 a1
// expect: more b1 b1 false object
// expect: b1
// expect: end none

// case: shallower_value_moved_out_of_a_field_read_through_a_parameter
type Expr = { l: Expr; r: Expr; op: string } | i64 | null;

class Held<T extends { e: Expr }> {
  t: T;
  constructor(t: T) {
    this.t = t;
  }
  text(): string {
    return text(this.t.e);
  }
}

function text(e: Ref<Expr>): string {
  if (e === null) return "?";
  if (typeof e === "number") return `${e}`;
  return `(${text(e.l)}${e.op}${text(e.r)})`;
}

function whole<T extends { e: Expr }>(t: T): string {
  const o = { kept: t.e, n: 1 };
  return text(o.kept);
}

function main() {
  const plus = `+${1}`;
  console.log(
    new Held({ e: { l: 1, r: { l: null, r: 2, op: "-" }, op: plus } }).text(),
  );
  console.log(whole({ e: { l: { l: 3, r: 4, op: "*" }, r: null, op: plus } }));
}
// expect: (1+1(?-2))
// expect: ((3*4)+1?)

// case: field_taken_out_of_a_shallower_value_read_as_a_recursive_field
type A = { next?: A; s: string; o: string[] };
type L = { next: L; s: string } | null;

function taken<T extends { x: A }>(t: T): string {
  const o = t.x.o;
  return o.join();
}

function returned<T extends { x: A }>(t: T): string[] {
  return t.x.o;
}

function linked<T extends { x: A }>(t: T): string {
  const n = t.x.next;
  return n === undefined ? "none" : n.s;
}

function destructured<T extends { x: A }>(t: T): string {
  const { o, s } = t.x;
  return o.join() + s;
}

function beside<T extends { o: { n: L; q: string[] } }>(t: T): string {
  const q = t.o.q;
  const n = t.o.n;
  return q.join() + (n === null ? "none" : n.s);
}

function made(i: i64) {
  return {
    x: { s: `s${i}`, o: [`o${i}`], next: { s: `n${i}`, o: [`p${i}`] } },
  };
}

function main() {
  for (let i = 0; i < 2; i++) {
    console.log(taken(made(i)), returned(made(i)).join(), linked(made(i)));
    console.log(destructured(made(i)));
    console.log(beside({ o: { n: { s: `n${i}`, next: null }, q: [`q${i}`] } }));
  }
}
// expect: o0 o0 n0
// expect: o0s0
// expect: q0n0
// expect: o1 o1 n1
// expect: o1s1
// expect: q1n1

// case: field_looped_over_in_a_shallower_value_read_as_a_recursive_field
type A = { next?: A; s: string; o: string[]; m: Map<string, string[]> };
type Flat = { s: string; o: string[]; m: Map<string, string[]> };

function elements<T extends { x: A }>(t: Ref<T>): string {
  let out = "";
  for (const q of t.x.o) out += q;
  for (const [k, v] of t.x.m) out += k + v.join();
  return out;
}

function deeper<T extends { x: A }>(t: Ref<T>): string {
  let out = "";
  for (const q of t.x.next?.o ?? []) out += q;
  if (t.x.next === undefined) return "none";
  for (const q of t.x.next.o) out += q;
  return out;
}

function flat(i: i64): Flat {
  let m = new Map<string, string[]>();
  m.set(`k${i}`, [`v${i}`]);
  return { s: `s${i}`, o: [`o${i}`, `p${i}`], m };
}

function main() {
  const next: Flat | undefined = flat(3);
  for (let i = 0; i < 2; i++) {
    const one = { x: { ...flat(i), next: flat(i + 5) } };
    console.log(elements(one), deeper(one));
  }
  console.log(deeper({ x: { ...flat(1), next } }));
}
// expect: o0p0k0v0 o5p5o5p5
// expect: o1p1k1v1 o6p6o6p6
// expect: o3p3o3p3

// case: field_of_a_shallower_value_kept_across_an_await
type A = { next?: A; s: string; o: string[] };

async function kept<T extends { x: A }>(t: T): Promise<string> {
  const o = t.x.o;
  await sleep(1);
  return o.join() + t.x.s;
}

async function main() {
  const i = 1;
  const next = { s: `n${i}`, o: [`p${i}`] };
  console.log(await kept({ x: { s: `s${i}`, o: [`o${i}`], next } }));
}
// expect: o1s1

// case: shallower_value_with_a_disposer_read_as_a_recursive_field
class D {
  n: string;
  constructor(n: string) {
    this.n = n;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop", this.n);
  }
}
type A = { next: A; d: D } | null;

function read<T extends { next: A }>(t: Ref<T>): string {
  return t.next === null ? "none" : t.next.d.n;
}

function names(a: Ref<A>): string {
  return a === null ? "" : a.d.n + names(a.next);
}

function looked<T extends { next: A }>(t: Ref<T>): string {
  const lent: Ref<A> = t.next;
  const first = t.next?.d.n ?? "none";
  switch (t.next) {
    case null:
      return "none";
    default:
      return `${typeof t.next} ${first} ${names(t.next)} ${names(lent)}`;
  }
}

function second<T extends { next: A }>(t: Ref<T>): string {
  return `${t.next?.next?.d.n ?? "none"} ${t.next?.next?.next === null}`;
}

function moved<T extends { next: A }>(t: T): string {
  if (t.next === null) return "none";
  const n = t.next;
  return n.d.n;
}

function main() {
  const i = 1;
  const two = {
    next: { d: new D(`a${i}`), next: { d: new D(`b${i}`), next: null } },
  };
  console.log(read(two), looked(two));
  console.log(second(two));
  console.log(moved({ next: { d: new D(`c${i}`), next: null } }));
}
// expect: a1 object a1 a1b1 a1b1
// expect: b1 true
// expect: drop c1
// expect: c1
// expect: drop a1
// expect: drop b1

// case: reference_to_a_null_checked_field_of_a_shallower_value
type A = { next: A; v: i64; s: string } | null;

function shown(a: Ref<A>): string {
  return a === null ? "-" : a.s + a.v + shown(a.next);
}

function lent<T extends { next: A }>(t: Ref<T>): string {
  if (t.next !== null) {
    const r: Ref<A> = t.next;
    const between = `b${t.next.v}`;
    return between + shown(r);
  }
  return "none";
}

function main() {
  for (let i = 0; i < 2; i++) {
    const inner = { v: 2, s: `z${i}`, next: null };
    console.log(lent({ next: { v: i, s: `q${i}`, next: inner } }));
  }
}
// expect: b0q00z02-
// expect: b1q11z12-

// case: reference_to_a_narrowed_field_of_a_shallower_value
type E =
  | { k: "add"; l: E; r: E; tags: string[]; next?: E }
  | { k: "num"; v: string; tags: string[]; next?: E };

function shown(e: Ref<E>): string {
  switch (e.k) {
    case "add":
      return "(" + shown(e.l) + shown(e.r) + e.tags.join() + ")";
    case "num":
      return e.v + e.tags.join();
  }
}

class View {
  r: Ref<E>;
  constructor(r: Ref<E>) {
    this.r = r;
  }
}

function checked<T extends { e: E }>(t: Ref<T>): string {
  if (t.e.k === "add") {
    const r: Ref<E> = t.e;
    return shown(r);
  }
  return "num";
}

function switched<T extends { e: E }>(t: Ref<T>): string {
  switch (t.e.k) {
    case "add": {
      const r: Ref<E> = t.e;
      return shown(r);
    }
    case "num": {
      const r: Ref<E> = t.e;
      return shown(r);
    }
  }
}

function held<T extends { e: E }>(t: Ref<T>): string {
  if (t.e.k === "add") {
    const view = new View(t.e);
    const between = `b${t.e.tags.length}`;
    return between + shown(view.r);
  }
  return "num";
}

function num(s: string) {
  return { k: "num" as const, v: s + 1, tags: [s + "t"] };
}

function add(i: i64) {
  const r = { k: "add" as const, l: num("y"), r: num("z"), tags: [`in${i}`] };
  return { e: { k: "add" as const, l: num(`x${i}`), r, tags: [`top${i}`] } };
}

function main() {
  for (let i = 0; i < 2; i++) {
    console.log(checked(add(i)), checked({ e: num("p") }));
    console.log(switched(add(i)), switched({ e: num("p") }));
    console.log(held(add(i)), held({ e: num("p") }));
  }
}
// expect: (x01x0t(y1ytz1ztin0)top0) num
// expect: (x01x0t(y1ytz1ztin0)top0) p1pt
// expect: b1(x01x0t(y1ytz1ztin0)top0) num
// expect: (x11x1t(y1ytz1ztin1)top1) num
// expect: (x11x1t(y1ytz1ztin1)top1) p1pt
// expect: b1(x11x1t(y1ytz1ztin1)top1) num

// case: parts_of_a_shallower_value_kept_across_loop_turns
type Tag = { k: string[] };
type E =
  { k: "add"; l: E; r: E; tags: Tag[] } | { k: "num"; v: string; tags: Tag[] };
type A = { next?: A; o: string[] };

function shown(ks: Ref<Ref<Tag>[]>): string {
  return ks.map((k) => k.k.join()).join();
}

function looped<T extends { e: E }>(ts: Ref<T[]>): string {
  let ks: Ref<Tag>[] = [];
  for (const t of ts) for (const q of t.e.tags) ks.push(q);
  return shown(ks);
}

function indexed<T extends { e: E }>(ts: Ref<T[]>): string {
  let ks: Ref<Tag>[] = [];
  for (const t of ts) ks.push(t.e.tags[0]!);
  return shown(ks);
}

function narrowed<T extends { x: A }>(ts: Ref<T[]>): string {
  let ks: Ref<string[]>[] = [];
  for (const t of ts) {
    ks.push(t.x.o);
    if (t.x.next !== undefined) ks.push(t.x.next.o);
  }
  return ks.map((k) => k.join()).join();
}

function num(s: string) {
  return { k: "num" as const, v: s, tags: [{ k: [s + "t"] }] };
}

function made(i: i64) {
  const e = {
    k: "add" as const,
    l: num("x"),
    r: num("y"),
    tags: [{ k: [`top${i}`] }],
  };
  return { e, x: { o: [`q${i}`], next: { o: [`n${i}`] } } };
}

function main() {
  const ts = [made(1), made(2), made(3)];
  for (let i = 0; i < 2; i++)
    console.log(looped(ts), indexed(ts), narrowed(ts));
}
// expect: top1,top2,top3 top1,top2,top3 q1,n1,q2,n2,q3,n3
// expect: top1,top2,top3 top1,top2,top3 q1,n1,q2,n2,q3,n3

// case: element_of_a_copy_of_a_shallower_value_kept_across_loop_turns
type Tag = { k: string[] };
type E =
  { k: "add"; l: E; r: E; tags: Tag[] } | { k: "num"; v: string; tags: Tag[] };

function kept<T extends { e: E }>(ts: Ref<T[]>): i64 {
  let ks: Ref<Tag>[] = [];
  for (const t of ts) {
    match (t.e) {
      case { k: "add", tags } => {
        ks.push(tags[0]!);
      },
      case _ => {},
    };
  }
  return ks.length as i64;
}

function num(s: string) {
  return { k: "num" as const, v: s, tags: [{ k: [s] }] };
}

function main() {
  const e = {
    k: "add" as const,
    l: num("x"),
    r: num("y"),
    tags: [{ k: ["top"] }],
  };
  console.log(kept([{ e }]));
}
// error: 'ks' would keep a reference to the copy

// case: async_ref_to_recursive_field_with_disposer
class D {
  n: string;
  constructor(n: string) {
    this.n = n;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop", this.n);
  }
}

type A = { next: A; d: D; o: string[] } | null;

function mk(i: i64) {
  return { next: { d: new D("a" + i), o: ["o" + i], next: null } };
}

function mk2(i: i64) {
  return {
    next: {
      d: new D("a" + i),
      o: ["o" + i],
      next: { d: new D("b" + i), o: ["p" + i], next: null },
    },
  };
}

async function fr(a: Ref<A>): Promise<string> {
  await sleep(1);
  return a === null ? "e" : a.d.n;
}

async function h<T extends { next: A }>(t: T): Promise<string> {
  return await fr(t.next);
}

async function main() {
  for (let i = 0; i < 2; i++) {
    console.log(await h(mk(i)));
    console.log(await h(mk2(i)));
  }
}
// expect: drop a0
// expect: a0
// expect: drop a0
// expect: drop b0
// expect: a0
// expect: drop a1
// expect: a1
// expect: drop a1
// expect: drop b1
// expect: a1

// case: shorthand_moves_narrowed_boxed_union_into_unboxed
type Node =
  | { kind: "empty" }
  | {
      kind: "branch";
      a: string;
      b: string;
      c: string;
      d: string;
      e: string;
      f: string;
      children: Node[];
    }
  | { kind: "leaf"; v: i64 };

type Branch = Extract<Node, { kind: "branch" }>;
type NonEmpty = Extract<Node, { kind: "branch" | "leaf" }>;

function makeBranch(s: string): Node {
  return {
    kind: "branch",
    a: s + "a",
    b: s + "b",
    c: s + "c",
    d: s + "d",
    e: s + "e",
    f: s + "f",
    children: [{ kind: "leaf", v: 1 }, { kind: "empty" }],
  };
}

function intoMember(n: Node): { n: Branch } | null {
  if (n.kind !== "branch") return null;
  return { n };
}

function intoSubUnion(n: Node): { n: NonEmpty } | null {
  if (n.kind !== "branch") return null;
  return { n };
}

function intoSpread(n: Node): { tag: string; n: Branch } | null {
  if (n.kind !== "branch") return null;
  const base = { tag: "ok" };
  return { ...base, n };
}

function overwrittenBySpread(n: Node): { n: i64 } {
  const base = { n: 42 };
  return { n, ...base };
}

function main() {
  for (let i = 0; i < 3; i++) {
    const m = intoMember(makeBranch(`m${i}`));
    const u = intoSubUnion(makeBranch(`u${i}`));
    const s = intoSpread(makeBranch(`s${i}`));
    const o = overwrittenBySpread(makeBranch(`o${i}`));
    console.log(
      m === null ? "none" : `${m.n.a}:${m.n.f}`,
      u === null || u.n.kind !== "branch" ? "none" : `${u.n.a}:${u.n.f}`,
      s === null ? "none" : `${s.tag}:${s.n.a}:${s.n.f}`,
      o.n,
    );
  }
}
// expect: m0a:m0f u0a:u0f ok:s0a:s0f 42
// expect: m1a:m1f u1a:u1f ok:s1a:s1f 42
// expect: m2a:m2f u2a:u2f ok:s2a:s2f 42


// case: recursive_error_disposer_narrower_throws_error
// error: E0101
class Disp {
  v: i64;
  constructor(v: i64) { this.v = v; }
  [Symbol.dispose](this: Mut<this>): void { this.v = 0; }
}
type R = { d: Disp; extra: i64; next: R | null };
type Q = { d: Disp; next: Q | null };
function inner(): void throws R {
  throw { d: new Disp(1), extra: 2, next: null };
}
function outer(): void throws Q {
  inner();
}
function main(): void {
  try { outer(); } catch (_e) {}
}

// case: recursive_union_disposer_returns_wider_union_error
// error: E0101
class Disp2 {
  v: i64;
  constructor(v: i64) { this.v = v; }
  [Symbol.dispose](this: Mut<this>): void { this.v = 0; }
}
type R2 = { d: Disp2; extra: i64; next: R2 | null };
type P2 = { d: Disp2; next: P2 | null };
type Q2 = { d: Disp2; tag: i64; next: Q2 | null };
function widen(x: R2 | Q2 | null): P2 | Q2 | string | null {
  return x;
}
function main(): void {
  const _ = widen(null);
}
