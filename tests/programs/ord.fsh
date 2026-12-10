// case: ord_derive
// expect: true true false false
// expect: false true false true
// expect: a 1
// expect: a 5
// expect: b 1
// expect: b 1
@derive(Ord)
class P {
  constructor(public name: string, public n: i64) {}
}
function main() {
  const a = new P("a", 2);
  const b = new P("a", 3);
  const c = new P("a", 2);
  console.log(a < b, a <= b, a > b, a >= b);
  console.log(a < c, a <= c, a > c, a >= c);
  let ps = [new P("b", 1), new P("a", 5), new P("a", 1)];
  ps.sort();
  for (const p of ps) console.log(p.name, p.n);
  const top = ps.toSorted();
  console.log(top[2].name, top[2].n);
}
// case: ord_nested_and_base
// expect: true false
// expect: true
// expect: 1 2 3
@derive(Ord)
class Inner {
  constructor(public v: i64) {}
}
@derive(Ord)
class Outer {
  constructor(public inner: Inner, public tag: string) {}
}
@derive(Ord)
class Base {
  constructor(public rank: i64) {}
}
@derive(Ord)
class Child extends Base {
  label: string;
  constructor(rank: i64, label: string) {
    super(rank);
    this.label = label;
  }
}
function main() {
  const x = new Outer(new Inner(1), "z");
  const y = new Outer(new Inner(2), "a");
  console.log(x < y, y < x);
  console.log(new Child(1, "z") < new Child(2, "a"));
  let cs = [new Child(3, "a"), new Child(1, "b"), new Child(2, "c")];
  cs.sort();
  console.log(cs[0].rank, cs[1].rank, cs[2].rank);
}
// case: ord_own_compare
// expect: true
// A class's own 'compare' is what '<' calls, and derive leaves it in place.
@derive(Ord)
class Rev {
  constructor(public n: i64) {}
  compare(other: Ref<this>): i64 {
    return other.n - this.n;
  }
}
function main() {
  console.log(new Rev(5) < new Rev(1));
}
// case: ord_tuples
// expect: true false true true
// expect: false true
// expect: 1 y
// expect: 1 z
// expect: 2 x
function main() {
  const t: [i64, string] = [1, "b"];
  const u: [i64, string] = [1, "c"];
  const v: [i64, string] = [1, "b"];
  console.log(t < u, t > u, t <= v, t >= v);
  console.log(v < t, u > t);
  let ts: [i64, string][] = [[2, "x"], [1, "z"], [1, "y"]];
  ts.sort();
  for (const p of ts) console.log(p[0], p[1]);
}
// case: ord_missing
// error: operator '<' orders instances through 'compare(other: Ref<this>): i64', which 'Q' doesn't have; add one, or '@derive(Ord)'
class Q {
  constructor(public n: i64) {}
}
function main() {
  console.log(new Q(1) < new Q(2));
}
// case: ord_tuple_temporary
// error: compares tuples element by element, reading each side more than once
function pair(): [i64, i64] {
  return [1, 2];
}
function main() {
  const t: [i64, i64] = [1, 1];
  console.log(t < pair());
}
// case: ord_enum
// error: 'derive(Ord)' applies to a class; an enum's members have no order to compare by
@derive(Ord)
enum E { A, B }
function main() {
  console.log(E.A);
}
// case: ord_unordered_field
// error: operator '<' cannot be applied to types 'boolean' and 'boolean'
@derive(Ord)
class F {
  constructor(public on: boolean) {}
}
function main() {
  console.log(new F(true) < new F(false));
}
