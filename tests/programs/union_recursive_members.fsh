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
