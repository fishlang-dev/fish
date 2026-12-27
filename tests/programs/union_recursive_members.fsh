// case: recursive_member_every_way_in
// expect: L1 N1[N2[-]] N2[-]
// expect: N1[N2[-]] N2[-] N2[-]
// expect: N2[-] N2[-] N2[-] N2[-] N2[-]
// expect: N2[-] N3[-] N2[-]
// expect: N2[-] L9 N2[-] L9 N2[-]
// expect: N2[-] N2[-] true N
type T = L | N;
type L = { v: i64 };
type N = { v: i64; next: T | null };
class Box {
  t: T;
  constructor(n: N) {
    this.t = n;
  }
  set(this: Mut<this>, n: N): void {
    this.t = n;
  }
}
function at(k: i64): N {
  const n: N = { v: k, next: null };
  return n;
}
function show(t: Ref<T>): string {
  if (!("next" in t)) return `L${t.v}`;
  return `N${t.v}[${t.next === null ? "-" : show(t.next)}]`;
}
function byValue(t: T): string {
  return show(t);
}
function given(n: N): T {
  return n;
}
function same<X>(x: X): X {
  return x;
}
function bump(t: Mut<T>): void {
  if ("next" in t) t.v += 1;
}
function some(k: i64): T | null {
  return k > 0 ? at(k) : null;
}
function main(): void {
  const l: L = { v: 1 };
  const n = at(2);
  const up: N = { v: 1, next: at(2) };
  console.log(show(l), show(up), show(n));
  console.log(byValue(up), byValue(at(2)), show(given(at(2))));
  const held: { t: T } = { t: at(2) };
  let list: T[] = [at(2)];
  list.push(at(2));
  let set: T = { v: 1 };
  set = at(2);
  console.log(
    show(held.t),
    show(list[0]!),
    show(list[1]!),
    show(set),
    show(same<T>(at(2))),
  );
  bump(set);
  const box = new Box(at(2));
  let other = new Box(at(5));
  other.set(at(2));
  console.log(show(box.t), show(set), show(other.t));
  const map = new Map<string, T>([["a", at(2)]]);
  const back = (k: i64): T => (k > 0 ? at(k) : { v: 9 });
  const got = map.get("a");
  console.log(
    got === undefined ? "none" : show(got),
    show(back(0)),
    show(back(2)),
    show(some(0) ?? { v: 9 }),
    show(some(2)!),
  );
  const spread: T = { ...n };
  const t: T = at(2);
  const which = match (t) {
    case { next: _, v: _ } => "N",
    case _ => "L",
  };
  console.log(show(spread), show(t), t === spread, which);
}
// case: recursive_member_among_three
// expect: M(m1 L(l)) M(m2 -)
// expect: N(n1 M(m1 L(l)) M(m2 -),L(e))
// expect: N(n2 M(m2 -) M(m2 -),L(e))
type T = L | M | N;
type L = { v: string };
type M = { v: string; a: T | null };
type N = { v: string; a: T | null; b: T[] };
function m(k: i64): M {
  const m: M = { v: `m${k}`, a: k > 1 ? null : { v: "l" } };
  return m;
}
function n(k: i64): N {
  const n: N = { v: `n${k}`, a: m(k), b: [m(2), { v: "e" }] };
  return n;
}
function show(t: Ref<T>): string {
  if ("b" in t)
    return `N(${t.v} ${t.a === null ? "-" : show(t.a)} ${t.b.map((x) => show(x)).join(",")})`;
  if ("a" in t) return `M(${t.v} ${t.a === null ? "-" : show(t.a)})`;
  return `L(${t.v})`;
}
function main(): void {
  const t: T = n(1);
  console.log(show(m(1)), show(m(2)));
  console.log(show(t));
  console.log(show(n(2)));
}
// case: recursive_member_among_three_release
// mode: release
// expect: M(m1 L(l)) M(m2 -)
// expect: N(n1 M(m1 L(l)) M(m2 -),L(e))
// expect: N(n2 M(m2 -) M(m2 -),L(e))
type T = L | M | N;
type L = { v: string };
type M = { v: string; a: T | null };
type N = { v: string; a: T | null; b: T[] };
function m(k: i64): M {
  const m: M = { v: `m${k}`, a: k > 1 ? null : { v: "l" } };
  return m;
}
function n(k: i64): N {
  const n: N = { v: `n${k}`, a: m(k), b: [m(2), { v: "e" }] };
  return n;
}
function show(t: Ref<T>): string {
  if ("b" in t)
    return `N(${t.v} ${t.a === null ? "-" : show(t.a)} ${t.b.map((x) => show(x)).join(",")})`;
  if ("a" in t) return `M(${t.v} ${t.a === null ? "-" : show(t.a)})`;
  return `L(${t.v})`;
}
function main(): void {
  const t: T = n(1);
  console.log(show(m(1)), show(m(2)));
  console.log(show(t));
  console.log(show(n(2)));
}
// case: recursive_member_comptime
// expect: false true true
type T = L | N;
type L = { v: i64 };
type N = { v: i64; next: T | null };
function n(k: i64): N {
  const n: N = { v: k, next: k > 1 ? null : { v: 3 } };
  return n;
}
function long(t: Ref<T>): boolean {
  return "next" in t;
}
function main(): void {
  const l: L = { v: 1 };
  console.log(long(l), comptime long(n(1)), comptime long(n(2)));
}
// case: recursive_member_through_containers
// expect: true true true
// expect: true true true
// expect: true true false
type A = L | InArray;
type B = L | InMap;
type C = L | InTuple;
type L = { v: i64 };
type InArray = { v: i64; of: A[] };
type InMap = { v: i64; of: Map<string, B> };
type InTuple = { v: i64; of: [i64, C] | null };
type D = L | Up;
type Up = { v: i64; down: Down | null };
type Down = { w: i64; up: D };
const a = (t: Ref<A>): boolean => "of" in t;
const b = (t: Ref<B>): boolean => "of" in t;
const c = (t: Ref<C>): boolean => "of" in t;
const d = (t: Ref<D>): boolean => "down" in t;
function up(k: i64): Up {
  const inner: Up = { v: k, down: null };
  const u: Up = { v: k, down: { w: 1, up: inner } };
  return u;
}
function main(): void {
  const x: InArray = { v: 1, of: [] };
  const y: InMap = { v: 1, of: new Map() };
  const z: InTuple = { v: 1, of: [1, { v: 2 }] };
  console.log(a(x), b(y), c(z));
  const [p, q, r]: [A, B, C] = [x, y, z];
  console.log(a(p), b(q), c(r));
  const u = up(1);
  const t: D = up(2);
  const l: L = { v: 1 };
  console.log(d(u), d(t), d(l));
}
// case: union_member_keeping_most_fields
// expect: true false
// expect: true false
type T = { v: i64 } | { v: i64; next: i64 };
const long = (t: Ref<T>): boolean => "next" in t;
function main(): void {
  const p = { v: 1, next: 2, z: 3 };
  const q = { v: 1, z: 3 };
  console.log(long(p), long(q));
  const [s, t]: [T, T] = [p, q];
  console.log("next" in s, "next" in t);
}
// case: recursive_member_of_a_named_union
// expect: M0
// expect: M1(M0)
// expect: M2(M1(-) M0 M0)
// expect: M2(M1(-) M0 M0) M1(M0)
type M0 = { v: string };
type M1 = { v: string; a: T | null };
type M2 = { v: string; a: T | null; b: T[]; c: [i64, T] };
type Named = M1 | M2;
type T = Named | M0;
function m0(k: i64): T {
  const m: M0 = { v: `${k}` };
  return m;
}
function m1(k: i64): M1 {
  const m: M1 = { v: `${k}`, a: k > 1 ? null : m0(k) };
  return m;
}
function m2(k: i64): M2 {
  const m: M2 = { v: `${k}`, a: m1(2), b: [m0(k)], c: [k, m0(k)] };
  return m;
}
function show(t: Ref<T>): string {
  if ("b" in t)
    return `M2(${t.a === null ? "-" : show(t.a)} ${show(t.b[0]!)} ${show(t.c[1])})`;
  if ("a" in t) return `M1(${t.a === null ? "-" : show(t.a)})`;
  return "M0";
}
function both(k: i64): string {
  const t: T = m2(k);
  const o: { a: T; b: Named } = { a: m1(k), b: m2(k) };
  return `${show(t)} ${show(o.a)}`;
}
function main(): void {
  console.log(show(m0(1)));
  console.log(show(m1(1)));
  console.log(show(m2(1)));
  console.log(both(1));
}
// case: recursive_member_of_a_named_union_release
// mode: release
// expect: M0
// expect: M1(M0)
// expect: M2(M1(-) M0 M0)
// expect: M2(M1(-) M0 M0) M1(M0)
type M0 = { v: string };
type M1 = { v: string; a: T | null };
type M2 = { v: string; a: T | null; b: T[]; c: [i64, T] };
type Named = M1 | M2;
type T = Named | M0;
function m0(k: i64): T {
  const m: M0 = { v: `${k}` };
  return m;
}
function m1(k: i64): M1 {
  const m: M1 = { v: `${k}`, a: k > 1 ? null : m0(k) };
  return m;
}
function m2(k: i64): M2 {
  const m: M2 = { v: `${k}`, a: m1(2), b: [m0(k)], c: [k, m0(k)] };
  return m;
}
function show(t: Ref<T>): string {
  if ("b" in t)
    return `M2(${t.a === null ? "-" : show(t.a)} ${show(t.b[0]!)} ${show(t.c[1])})`;
  if ("a" in t) return `M1(${t.a === null ? "-" : show(t.a)})`;
  return "M0";
}
function both(k: i64): string {
  const t: T = m2(k);
  const o: { a: T; b: Named } = { a: m1(k), b: m2(k) };
  return `${show(t)} ${show(o.a)}`;
}
function main(): void {
  console.log(show(m0(1)));
  console.log(show(m1(1)));
  console.log(show(m2(1)));
  console.log(both(1));
}
// case: recursive_member_of_a_field_read_narrowed
// expect: Large(1 Large(2 -))
// expect: Large(3 Small)
// expect: Large(1 Large(2 -)) Small
type T = Small | Mid | Large;
type Small = { v: i64 };
type Mid = { v: i64; tag: string };
type Large = { v: i64; tag: string; a: T | null };
type Holder = { a: T | null; n: i64 };
function large(k: i64): T {
  const a: Large = { v: k, tag: `t${k}`, a: null };
  return a;
}
function show(t: Ref<T>): string {
  if ("a" in t) return `Large(${t.v} ${t.a === null ? "-" : show(t.a)})`;
  return "tag" in t ? "Mid" : "Small";
}
function main(): void {
  const l: Large = { v: 1, tag: "a", a: large(2) };
  console.log(show(l));
  const s: Large = { v: 3, tag: "b", a: { v: 4 } };
  console.log(show(s));
  const h: Holder = { a: l, n: 1 };
  const i: Holder = { a: s.a.clone(), n: 1 };
  console.log(h.a === null ? "-" : show(h.a), i.a === null ? "-" : show(i.a));
}

// case: union_member_chosen_by_each_side_of_a_conditional
// expect: L L
// expect: L N
// expect: L N
// expect: N
// expect: P Q
// expect: N N
// expect: N L
// expect: N L
// expect: L
// expect: Q P
type T = L | N;
type L = { v: i64 };
type N = { v: i64; next: T | null };
type U = P | Q;
type P = { v: i64 };
type Q = { v: i64; w: i64 | null };
function l(): L {
  return { v: 3 };
}
function n(): N {
  return { v: 1, next: null };
}
function p(): P {
  return { v: 3 };
}
function q(): Q {
  return { v: 1, w: null };
}
function maybe(k: i64): L | null {
  return k > 0 ? { v: 4 } : null;
}
function named(t: Ref<T>): string {
  return "next" in t ? "N" : "L";
}
function plain(t: Ref<U>): string {
  return "w" in t ? "Q" : "P";
}
function chosen(k: i64): T {
  return k > 1 ? n() : l();
}
function ways(k: i64): void {
  const a = l();
  const b = n();
  console.log(named(chosen(k)), named(k > 1 ? n() : l()));
  console.log(named(k > 1 ? b : a), named(k > 1 ? a : b));
  const xs: T[] = [k > 1 ? n() : l(), k > 1 ? l() : n()];
  console.log(named(xs[0]!), named(xs[1]!));
  const c: T = maybe(k - 1) ?? n();
  console.log(named(c));
  const u: U = k > 1 ? q() : p();
  const o: { u: U } = { u: k > 1 ? p() : k > 0 ? q() : p() };
  console.log(plain(u), plain(o.u));
}
function main(): void {
  ways(1);
  ways(2);
}

// case: recursive_union_elements_written
// expect: S A1 B2
// expect: B3 A4 S
// expect: A5 B6
// expect: C7 null
type S = { v: string };
type A = {
  v: string;
  a1: i64;
  a2: i64;
  a3: i64;
  a4: i64;
  a5: i64;
  a6: i64;
  n: T | null;
};
type B = { v: string; b: i64; n: T | null };
type C = { v: string; n: T | null; m: T[] };
type T = C | B | A | S;
function a(k: i64): A {
  return { v: `${k}`, a1: 1, a2: 2, a3: 3, a4: 4, a5: 5, a6: 6, n: null };
}
function b(k: i64): B {
  return { v: `${k}`, b: k, n: a(k) };
}
function c(k: i64): C {
  return { v: `${k}`, n: b(k), m: [a(k)] };
}
function name(t: Ref<T>): string {
  if ("a6" in t) return `A${t.v}`;
  if ("b" in t) return `B${t.b}`;
  if ("m" in t) return `C${t.v}`;
  return "S";
}
function main(): void {
  let xs: T[] = [{ v: "" }, { v: "" }, { v: "" }];
  xs[1] = a(1);
  xs[2] = b(2);
  console.log(name(xs[0]!), name(xs[1]!), name(xs[2]!));
  xs[0] = b(3);
  xs[1] = a(4);
  xs[2] = { v: "" };
  console.log(name(xs[0]!), name(xs[1]!), name(xs[2]!));
  let o: { t: T; ts: T[] } = { t: c(5), ts: [c(6)] };
  o.t = a(5);
  o.ts[0] = b(6);
  console.log(name(o.t), name(o.ts[0]!));
  let ys: (T | null)[] = [null, a(7)];
  ys[0] = c(7);
  ys[1] = null;
  console.log(name(ys[0]!), JSON.stringify(ys[1]));
}

// case: nullish_chain_keeps_members
// expect: Q Q Q
// expect: R Q Q
// expect: P P P
// expect: Q R
// expect: Q P
// expect: Q
type P = { v: i64 };
type Q = { v: i64; w: string };
type R = { v: i64; w: string; n: U | null };
type U = P | Q | R;
function p(k: i64): P | null {
  return k > 0 ? { v: k } : null;
}
function q(k: i64): Q | null {
  return k > 0 ? { v: k, w: "w" } : null;
}
function r(k: i64): R | null {
  return k > 0 ? { v: k, w: "w", n: p(1) } : null;
}
function name(t: Ref<U>): string {
  return "n" in t ? "R" : "w" in t ? "Q" : "P";
}
function either(k: i64): U | null {
  return p(k) ?? q(k + 1);
}
function chain(k: i64): U {
  return p(k) ?? q(k + 1) ?? { v: 0 };
}
function chosen(k: i64): U {
  const t: U = (k > 1 ? p(k) : null) ?? (k > 0 ? r(k)! : q(1)!);
  return t;
}
function matched(k: i64): U {
  return (
    p(k) ??
    match (k) {
      case 0 => q(1)!,
      case _ => r(1)!,
    }
  );
}
function assigned(k: i64): U {
  let t: U | null = null;
  t ??= p(k) ?? q(k + 1);
  return t ?? { v: 0 };
}
function lent(o: Ref<{ p: P | null; q: Q }>): string {
  return name(o.p ?? o.q);
}
function main(): void {
  console.log(name(either(0)!), name(chain(0)), name(assigned(0)));
  console.log(name(chosen(1)), name(chosen(0)), name(matched(0)));
  console.log(name(either(1)!), name(chain(1)), name(assigned(1)));
  console.log(name(p(0) ?? q(1)!), name(matched(-1)));
  const kept: { u: U }[] = [{ u: p(0) ?? q(1) ?? r(1)! }, { u: chain(-1) }];
  console.log(name(kept[0]!.u), name(kept[1]!.u));
  console.log(lent({ p: null, q: { v: 1, w: "w" } }));
}
// case: recursive_members_left_after_null_through_reference
// The checks before leave neither `null` nor what they named in what a later one reads.
// expect: 0 Pp Qqq Rrr 5
// expect: 0 p q r q
// expect: 0 0 qp r2
type P = { v: string };
type Q = { v: string; w: string; next: U | null };
type R = { v: string; w: string; next: U | null; n: i64 };
type U = P | Q | R;
type Held = { at: U | null };
function named(t: Ref<U | null>): string {
  return t === null
    ? "0"
    : "n" in t
      ? `R${t.w}${t.v} ${t.n}`
      : "w" in t
        ? `Q${t.w}${t.v}`
        : `P${t.v}`;
}
function read(t: Ref<U | null>): string {
  if (t === undefined) return "0";
  if ("n" in t) return t.v;
  return t.v;
}
function field(h: Ref<Held>): string {
  if (h.at === null || !("w" in h.at)) return "0";
  if ("n" in h.at) return `${h.at.w}${h.at.n}`;
  return `${h.at.v}${read(h.at.next)}`;
}
function p(): U {
  return { v: "p" };
}
function q(): U {
  return { v: "q", w: "q", next: p() };
}
function r(): U {
  return { v: "r", w: "r", next: q(), n: 5 };
}
function main(): void {
  console.log(named(null), named(p()), named(q()), named(r()));
  const all: (U | null)[] = [null, p(), q(), r()];
  let out = "";
  for (const t of all) out += `${read(t)} `;
  console.log(`${out}${read(r()) === "r" ? read(q()) : ""}`);
  console.log(
    field({ at: null }),
    field({ at: p() }),
    field({ at: q() }),
    field({ at: { v: "r", w: "r", next: null, n: 2 } }),
  );
}
// case: recursive_union_lent_to_optional_reference
// A place of a recursive union is lent to an optional reference as any other is.
// expect: none Pa Qbw Pa
// expect: Qbw Pc none
type P = { v: string };
type Q = { v: string; w: string; next: U | null };
type U = P | Q;
function name(t: Ref<U> | undefined): string {
  return t === undefined ? "none" : "w" in t ? `Q${t.v}${t.w}` : `P${t.v}`;
}
function made(v: string): U {
  return { v };
}
function main(): void {
  let p: U = { v: "a" };
  const q: U = { v: "b", w: "w", next: { v: "a" } };
  console.log(
    name(undefined),
    name(p),
    name(q),
    name("w" in q && q.next !== null ? q.next : undefined),
  );
  p = q.clone();
  console.log(name(p), name(made("c")), name(null));
}
// case: checks_in_a_row_on_a_recursive_union_keep_no_memory
// A check of what the ones before it left of a lent union reads the block it is in, making none.
// expect: 1200000 true
type Leaf = { text: string };
type Pair = { left: Tree; right: Tree; name: string; tag: string };
type List = { items: Tree[]; name: string };
type Tree = Leaf | Pair | List | null;
function isPair(t: Ref<Tree>): t is Pair {
  return t !== null && "left" in t && "right" in t && "tag" in t;
}
function size(t: Ref<Tree>): i64 {
  if (t === null) return 0;
  if ("text" in t) return 1;
  if ("name" in t && "items" in t) {
    let n: i64 = 0;
    for (const x of t.items) n += size(x);
    return n;
  }
  return isPair(t) ? size(t.left) + size(t.right) : 0;
}
function main(): void {
  const t: Tree = {
    left: { text: "a" },
    right: { items: [{ text: "b" }, null], name: "l" },
    name: "p",
    tag: "t",
  };
  const before = process.memoryUsage().rss;
  let n: i64 = 0;
  for (let i: i64 = 0; i < 600000; i++) n += size(t);
  console.log(n, process.memoryUsage().rss - before < 40000000);
}

// case: a_key_tested_after_a_predicate_says_no
// What a predicate leaves of a recursive union is lent to the next check.
// expect: false true false
type Tree = { a: string; c: string[]; next: Node };
type Full = { a: string; b: string; c: string[]; d: string; f: string };
type Part = { b: string; c: string[]; d: string; e: string[]; f: string };
type Node = Tree | Full | Part | string | null;
function isFull(x: Ref<Node>): x is Full {
  return x !== null && typeof x !== "string" && "a" in x && "d" in x;
}
function told(x: Ref<Node>): boolean {
  if (x === null || typeof x === "string") return false;
  return !isFull(x) && "b" in x;
}
function main(): void {
  const full: Node = { a: "a", b: "b", c: [], d: "d", f: "f" };
  const part: Node = { b: "b", c: [], d: "d", e: [], f: "f" };
  const tree: Node = { a: "a", c: [], next: null };
  console.log(told(full), told(part), told(tree));
}
