// case: destructure_array_moves
// error: an array pattern reads each element as 'xs[i]', and a 'P' would be moved out of the array, leaving a hole
class P { n: i64 = 1; } function main() { const ps = [new P()]; const [p] = ps; }
// case: destructure_array_short
// panic: index out of bounds: the len is 2 but the index is 2
function main() { const [a, b, c] = "x,y".split(","); console.log(a, b, c); }
// case: destructure_declarations
// expect: 1 ann1 none 5 2 bee
// expect: s1 3
// expect: x y missing 0
// expect: 10
// expect: 1 w2 3
// Object and array patterns in declarations: renames, defaults for null fields, nesting, rest,
// holes, tuples, arrays of copies with defaults and rest, and let names that change.
class P { n: i64; constructor(n: i64) { this.n = n; } }
type User = { id: i64; name: string; tag: string | null; pet: P; extra: { a: i64; b: string } };
function main() {
  const u: User = { id: 1, name: "ann" + 1, tag: null, pet: new P(5), extra: { a: 2, b: "bee" } };
  const { id, name: label, tag = "none", pet, extra: { a, b }, ...rest } = u;
  console.log(id, label, tag, pet.n, a, b);
  const t: [string, i64, P] = ["s" + 1, 2, new P(3)];
  const [first, , third] = t;
  console.log(first, third.n);
  const parts = "x,y,z".split(",");
  const [p0, p1 = "d", , p3 = "missing", ...others] = parts;
  console.log(p0, p1, p3, others.length);
  let { n } = new P(9);
  n = n + 1;
  console.log(n);
  const v = { q: 1, r: "w" + 2, s: 3 };
  const { q, ...left } = v;
  console.log(q, left.r, left.s);
}
// case: destructure_holes
// expect: got 2
// expect: drop 2
// expect: drop 1
// expect: drop 3
// expect: got 5
// expect: drop 5
// expect: drop 4
// expect: drop 6
// expect: drop 7
// expect: got 3
// expect: drop 1
// expect: drop 2
// expect: drop 3
// expect: 1 3 4
// expect: 1
// expect: 12 34
// Holes skip elements; a skipped element that doesn't copy is dropped with what it was read
// from: a temporary's at the end of the scope, a named tuple's with the tuple.
class Res {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose]() { console.log("drop", this.id); }
}
function three(): [Res, Res, Res] { return [new Res(1), new Res(2), new Res(3)]; }
function main() {
  {
    const [, b] = three();
    console.log("got", b.id);
  }
  {
    const t: [Res, Res, Res] = [new Res(4), new Res(5), new Res(6)];
    const [, e] = t;
    console.log("got", e.id);
  }
  {
    let a = new Res(7);
    [, , a] = three();
    console.log("got", a.id);
  }
  const xs = [1, 2, 3];
  const [first, , third = 9, fourth = 4] = xs;
  console.log(first, third, fourth);
  const [only, ,] = xs;
  console.log(only);
  const m = /(\d+)-(\d+)/.exec("12-34");
  if (m !== null) {
    const [, y, mo] = m;
    console.log(y, mo);
  }
}
// case: destructure_index_once
// expect: 1 2 1
// expect: f
// expect: 3 4
// expect: 3
// An index along a destructured path runs once, however many parts read through it.
type Pt = { x: i64; y: i64 };
function f(): usize { console.log("f"); return 1; }
function main() {
  const ps: Pt[] = [{ x: 1, y: 2 }, { x: 3, y: 4 }];
  let i: usize = 0;
  const { x, y } = ps[i++];
  console.log(x, y, i);
  const { x: a, y: b } = ps[f()];
  console.log(a, b);
  const { x: c } = ps[1 + 0];
  console.log(c);
}
// case: destructure_missing_field
// error: property 'zz' does not exist on type '{ a: i64 }'
function main() { const { zz } = { a: 1 }; }
// case: destructure_moved
// error: 'o.p.n' can't be used here because 'o.p' was moved
class P { n: i64 = 1; } function main() { const o = { p: new P(), k: 3 }; const { p } = o; console.log(o.p.n); }
// case: destructure_moves
// expect: 5 2 1
// expect: 1 3
// expect: 3 s3 3
// Destructuring a place moves only the parts it names, as Rust's let does; copies leave it whole,
// and a borrowed value lends its parts.
class P { n: i64 = 1; }
class Q { n: i64; s: string; constructor(n: i64) { this.n = n; this.s = "s" + n; } }
function show(q: Ref<Q>): string { const { n, s } = q; return `${n} ${s}`; }
function main() {
  const o = { a: 1, b: 2 };
  let { a, b } = o;
  a = 5;
  console.log(a, b, o.a);
  const h = { p: new P(), k: 3 };
  const { p } = h;
  console.log(p.n, h.k);
  const q = new Q(3);
  console.log(show(q), q.n);
}
// case: destructure_not_object
// error: '{ ... }' destructures an object or an instance, not 'i64'
function main() { const { a } = 5; }
// case: destructure_param_default
// expect: 1 2
// expect: 5 6
// expect: 7 0
// expect: 3 a
// expect: 9
// A destructured parameter's default runs when the argument is left out, after the parameters
// before it, and the parts are bound from whichever value it gets.
type Point = { x: i64; y: i64 };
function f({ x, y }: Point = { x: 1, y: 2 }): string { return `${x} ${y}`; }
function g(n: i64, { x, y = 0 }: { x: i64; y?: i64 } = { x: n }): string { return `${x} ${y}`; }
function h([a, b]: [i64, string] = [3, "a"]): string { return `${a} ${b}`; }
class C { sum({ x, y }: Point = { x: 4, y: 5 }): i64 { return x + y; } }
function main() {
  console.log(f());
  console.log(f({ x: 5, y: 6 }));
  console.log(g(7));
  console.log(h());
  console.log(new C().sum());
}
// case: destructure_param_default_untyped
// error: a destructured parameter with a default needs its type written, as in '{ a, b }: T = ...'
function f({ x } = { x: 1 }): i64 { return x; } function main() {}
// case: destructure_params
// expect: 25 a1
// expect: 2 7 2
// expect: a=1&b=2
// expect: 3
// expect: 5
// Destructured parameters on functions, constructors, methods and callbacks.
type Point = { x: i64; y: i64 };
class P { n: i64; constructor(n: i64) { this.n = n; } }
function len({ x, y }: Point): i64 { return x * x + y * y; }
function first([a, b]: [string, i64]): string { return `${a}${b}`; }
class Box { v: i64; constructor({ x }: Point) { this.v = x; } add({ y = 0 }: { y: i64 | null }): i64 { return this.v + y; } }
function own({ p, k }: { p: P; k: i64 }): i64 { return p.n + k; }
function main() {
  console.log(len({ x: 3, y: 4 }), first(["a", 1]));
  const b = new Box({ x: 2, y: 9 });
  console.log(b.v, b.add({ y: 5 }), b.add({ y: null }));
  const pairs: [string, i64][] = [["a", 1], ["b", 2]];
  console.log(pairs.map(([k, v]) => `${k}=${v}`).join("&"));
  const pts: Point[] = [{ x: 1, y: 2 }];
  console.log(pts.map(({ x, y }) => x + y).join());
  console.log(own({ p: new P(4), k: 1 }));
}
// case: destructure_property
// error: a parameter property can't be destructured; it names one field
class C { constructor(public { a }: { a: i64 }) {} } function main() {}
// case: destructure_sources
// expect: get
// expect: 1 2 3
// expect: 3 s3
// expect: s4 4
// expect: 8
// expect: 1 2
// expect: 5 6
// expect: 1
// expect: 1 2 1
// Patterns over a getter's result (read once), an instance with rest, a borrowed array with a
// default, a derived constructor's destructured parameter, a top-level const and an element.
class P { n: i64; constructor(n: i64) { this.n = n; } }
class S { get inner(): { o: { x: i64; y: i64; p: P } } { console.log("get"); return { o: { x: 1, y: 2, p: new P(3) } }; } }
class Q { n: i64; s: string; constructor(n: i64) { this.n = n; this.s = "s" + n; } }
type Pt = { x: i64; y: i64 };
class B { x: i64; constructor(x: i64) { this.x = x; } }
class D extends B { y: i64; constructor({ x, y }: Pt) { super(x); this.y = y; } }
class E { constructor(public k: i64, { x }: Pt) { console.log(k, x); } }
const CFG = { a: 1, s: "x", inner: { xs: [1, 2] } };
function f(xs: Ref<i64[]>): i64 { const [a, b = 7] = xs; return a + b; }
function main() {
  const s = new S();
  const { x, y, p } = s.inner.o;
  console.log(x, y, p.n);
  const q = new Q(3);
  const { n, ...r } = q;
  console.log(n, r.s);
  const { s: t, ...r2 } = new Q(4);
  console.log(t, r2.n);
  console.log(f([1]));
  const d = new D({ x: 1, y: 2 });
  console.log(d.x, d.y);
  new E(5, { x: 6, y: 7 });
  const { inner } = CFG;
  console.log(inner.xs[0]);
  const ps: Pt[] = [{ x: 1, y: 2 }];
  const { x: px, y: py } = ps[0];
  console.log(px, py, ps.length);
}
// case: destructure_tuple_rest
// expect: 1 [ 'b', true ] 2
// expect: a 2 []
// expect: x 7
// expect: [ 'b', true ]
// A fixed-length tuple's rest is a tuple of the elements after the names, typed as one.
function tail(t: [i64, string, boolean]): [string, boolean] {
  const [first, ...rest] = t;
  return rest;
}
function main() {
  const triple: [i64, string, boolean] = [1, "b", true];
  const [first, ...rest] = triple;
  console.log(first, rest, rest.length);
  const pair: [string, i64] = ["a", 2];
  const [s, n, ...none] = pair;
  console.log(s, n, none);
  const nested: [string, i64, i64] = ["x", 3, 4];
  const [label, ...[count, more]] = nested;
  console.log(label, count + more);
  console.log(tail(triple));
}
// case: destructuring_assignment
// expect: b2 a1
// expect: p1 2
// expect: 5 0 6
// expect: 1 2
// expect: 1 20
// expect: in1 9
// expect: 2 1
// expect: 7 8
// expect: 5 8
class Point {
  x: i64;
  y: i64;
  constructor(x: i64, y: i64) { this.x = x; this.y = y; }
  flip(this: Mut<this>): void { [this.x, this.y] = [this.y, this.x]; }
}
function pair(): [string, i64] { return ["p" + 1, 2]; }
function main() {
  let a = "a" + 1;
  let b = "b" + 2;
  [a, b] = [b, a];
  console.log(a, b);
  let n = 0;
  let s = "";
  [s, n] = pair();
  console.log(s, n);
  let x = 0, y = 0, z = 0;
  ({ x, y: z } = { x: 5, y: 6 });
  console.log(x, y, z);
  let first = 0;
  let rest: i64[] = [];
  [first, ...rest] = [1, 2, 3];
  console.log(first, rest.length);
  let d = 0;
  let e = 0;
  [d = 10, e = 20] = [1];
  console.log(d, e);
  let deep = "";
  let k = 0;
  const inner: [string[], { k: i64 }] = [["in" + 1], { k: 9 }];
  [[deep], { k }] = inner;
  console.log(deep, k);
  let p = new Point(1, 2);
  p.flip();
  console.log(p.x, p.y);
  let xs = [0, 0];
  [xs[0], xs[1]] = [7, 8];
  console.log(xs[0], xs[1]);
  let i = 0, j = 1;
  for (let t = 0; t < 5; t++) [i, j] = [j, i + j];
  console.log(i, j);
}
// case: destructuring_assignment_value
// error: a destructuring assignment can only be a statement of its own, as in '[a, b] = [b, a];', since its value can't be used here
function main() {
  let a = 1, b = 2;
  console.log([a, b] = [b, a]);
}
// case: destructuring_assignment_constant
// error: cannot assign to 'a' because it is a constant
function main() {
  const a = 1;
  let b = 2;
  [a, b] = [3, 4];
}
// case: destructuring_assignment_readonly
// error: cannot assign to 'x' because it is a read-only property
class P {
  readonly x: i64 = 1;
}
function main() {
  let p = new P();
  [p.x] = [2];
}
// case: destructuring_assignment_forupdate
// error: a destructuring assignment can only be a statement of its own, as in '[a, b] = [b, a];', since its value can't be used here
function main() {
  let i = 0, j = 1;
  for (let t = 0; t < 3; [i, j] = [j, i + j]) t++;
}
// case: destructuring_assignment_defaults_from_earlier
// expect: 5 5
// expect: 7 7
function main() {
  let a = 0, b = 0;
  [a, b = a] = [5];
  console.log(a, b);
  let x = 0, y = 0;
  const src: { x: i64; y?: i64 } = { x: 7 };
  ({ x, y = x } = src);
  console.log(x, y);
}
// case: destructuring_assignment_swaps_arrays
// expect: 1 0
function main() {
  let prev: i64[] = [0, 0];
  let curr: i64[] = [1, 1];
  [prev, curr] = [curr, prev];
  console.log(prev[0], curr[0]);
}
// case: destructuring_assignment_mixed_types
// expect: x 1
function main() {
  let s = "";
  let n = 0;
  [s, n] = ["x", 1];
  console.log(s, n);
}
// case: destructuring_assignment_literal_into_u8
// expect: 1
function main() {
  let a: u8 = 0;
  [a] = [1];
  console.log(a);
}
// case: destructuring_assignment_literal_into_union
// expect: on
function main() {
  let k: "on" | "off" = "off";
  [k] = ["on"];
  console.log(k);
}
// case: destructuring_assignment_narrowed_target
// expect: 5
function main() {
  let v: string | i64 = "s" + 1;
  if (typeof v === "string") {
    [v] = [5];
  }
  console.log(v);
}
// case: destructuring_assignment_in_constructors
// expect: a1 2
// expect: b1 3
class P {
  x: string;
  y: i64;
  constructor(x: string, y: i64) { [this.x, this.y] = [x, y]; }
}
class Q {
  x: string;
  y: i64;
  constructor(x: string, y: i64) { ({ x: this.x, y: this.y } = { x, y }); }
}
function main() {
  const p = new P("a" + 1, 2);
  console.log(p.x, p.y);
  const q = new Q("b" + 1, 3);
  console.log(q.x, q.y);
}
// case: destructuring_assignment_points_reference
// expect: x
class C { s: string; constructor(s: string) { this.s = s; } }
function main() {
  let x = new C("x");
  let r: Ref<C> = x;
  ({ r } = { r: x });
  console.log(r.s);
}
// case: destructuring_assignment_copies_from_places
// expect: 1 2 1
// expect: m1 n2 m1
function main() {
  const point = { x: 1, y: 2 };
  let x = 0, y = 0;
  ({ x, y } = point);
  console.log(x, y, point.x);
  const pair: [string, string] = ["m" + 1, "n" + 2];
  let u = "", w = "";
  [u, w] = pair;
  console.log(u, w, pair[0]);
}
// case: destructuring_assignment_strings_from_places
// expect: q2 p1
// expect: m1 n2 m1 n2
// expect: X1 Y2 X1
function main() {
  let s1 = "p" + 1, s2 = "q" + 2;
  [s1, s2] = [s2, s1];
  console.log(s1, s2);
  // place source
  let pair: [string, string] = ["m" + 1, "n" + 2];
  let u = "", w = "";
  [u, w] = pair;
  console.log(u, w, pair[0], pair[1]);
  // object source
  let pt = { x: "X" + 1, y: "Y" + 2 };
  let px = "", py = "";
  ({ x: px, y: py } = pt);
  console.log(px, py, pt.x);
}
// case: destructuring_assignment_moves_instances
// expect: t0 t1
// expect: took m0
// expect: m1
// expect: q0 p0
// expect: u1
// expect: k0 1 1
class C { s: string; constructor(s: string) { this.s = s; } }
function take(c: C): void { console.log("took", c.s); }
function main() {
  // tuple of instances, place source: partial move
  let t: [C, C] = [new C("t" + 0), new C("t" + 1)];
  let a = new C("a" + 0);
  let b = new C("b" + 0);
  [a, b] = t;
  console.log(a.s, b.s);
  // moved target re-assigned
  let m = new C("m" + 0);
  take(m);
  ({ m } = { m: new C("m" + 1) });
  console.log(m.s);
  // swap through a tuple-typed temporary
  let p = new C("p" + 0), q = new C("q" + 0);
  const sw: [C, C] = [q, p];
  [p, q] = sw;
  console.log(p.s, q.s);
  // object source with instance fields, temporary
  let u = new C("u" + 0);
  ({ u } = { u: new C("u" + 1) });
  console.log(u.s);
  // object place source, partial move
  let o = { k: new C("k" + 0), n: 1 };
  let kk = new C("kk");
  let nn = 0;
  ({ k: kk, n: nn } = o);
  console.log(kk.s, nn, o.n);
}
// case: destructuring_assignment_generic_default
// expect: 3
// expect: d3
// expect: 5
function pick<T>(x: T, init: T, d: T): T {
  let b = init;
  [b = d] = [x];
  return b;
}
function main() {
  console.log(pick<i64 | null>(null, 1, 3));
  console.log(pick<string | null>(null, "i" + 1, "d" + 3));
  console.log(pick<i64>(5, 1, 3));
}
// case: destructuring_assignment_generic_default_from_earlier
// expect: 7
// expect: 2
// expect: q1
// expect: v1
class C { s: string; constructor(s: string) { this.s = s; } }
function pick<T>(xs: [T, T], fallback: T): T {
  let a = fallback.clone();
  let b = fallback;
  [a, b = a] = xs;
  return b;
}
function main() {
  const n: [i64 | null, i64 | null] = [7, null];
  console.log(pick<i64 | null>(n, 0));
  console.log(pick<i64>([1, 2], 0));
  const m: [string | null, string | null] = ["q" + 1, null];
  console.log(pick<string | null>(m, "f"));
  console.log(pick<string>(["u" + 1, "v" + 1], "f"));
}
// case: destructuring_assignment_nested_instances
// expect: n m
class C { s: string; constructor(s: string) { this.s = s; } }
function main() {
  let x = new C("a"), b = new C("b");
  [[x], b] = [[new C("n")], new C("m")];
  console.log(x.s, b.s);
}
// case: destructuring_assignment_from_calls
// expect: mk
// expect: a1 b1
// expect: mk
// expect: b1
// expect: mk
// expect: a1 c1
// expect: obj
// expect: p1 r1
// expect: obj
// expect: p1 q1 r1
// expect: q2 tt1 u1 1
class C { s: string; constructor(s: string) { this.s = s; } }
function mk(): [C, C, C] { console.log("mk"); return [new C("a" + 1), new C("b" + 1), new C("c" + 1)]; }
function obj(): { p: C; q: C; r: string } { console.log("obj"); return { p: new C("p" + 1), q: new C("q" + 1), r: "r" + 1 }; }
function main() {
  let a = new C("x"), b = new C("y");
  [a, b] = mk();
  console.log(a.s, b.s);
  [, b] = mk();
  console.log(b.s);
  [a, , b] = mk();
  console.log(a.s, b.s);
  let p = new C("p"), r = "";
  ({ p, r } = obj());
  console.log(p.s, r);
  let rest = { q: new C("z"), r: "" };
  ({ p, ...rest } = obj());
  console.log(p.s, rest.q.s, rest.r);
  let n1 = [new C("n")];
  let x = new C("x0");
  let t: [C, string] = [new C("t"), "s"];
  [a, t] = [new C("q" + 2), [new C("tt" + 1), "u" + 1]];
  console.log(a.s, t[0].s, t[1], n1.length);
}
// case: destructuring_assignment_evaluation_order
// expect: a
// expect: c
// expect: b
// expect: 1 2
// expect: get
// expect: g1 2
// expect: x
// expect: y
// expect: z
// expect: 7 8
function f(tag: string, n: i64): i64 { console.log(tag); return n; }
class G { get pair(): [string, i64] { console.log("get"); return ["g" + 1, 2]; } }
function main() {
  let a = 0, b = 0;
  ({ b, a } = { a: f("a", 1), c: f("c", 3), b: f("b", 2) });
  console.log(a, b);
  const g = new G();
  let s = "";
  let n = 0;
  [s, n] = g.pair;
  console.log(s, n);
  [a, b] = [f("x", 7), f("y", 8), f("z", 9)];
  console.log(a, b);
}
// case: destructuring_assignment_computed_index_targets
// expect: 5
// expect: z1 9
// expect: q1 1
function at(f: () => usize): usize { return f(); }
function put<T>(xs: Mut<T[]>, v: T): void {
  let k: usize = 1;
  [xs[at((): usize => k)]] = [v];
}
class Box { items: string[] = ["a" + 1, "b" + 1]; n: usize = 0;
  set(this: Mut<this>, s: string): void { [this.items[at((): usize => 0)], this.n] = [s, 1]; }
}
function main() {
  let xs: i64[] = [0, 0];
  let k: usize = 1;
  [xs[at((): usize => k)]] = [5];
  console.log(xs[1]);
  let ss = ["x" + 1, "y" + 1];
  put<string>(ss, "z" + 1);
  put<i64>(xs, 9);
  console.log(ss[1], xs[1]);
  let b = new Box();
  b.set("q" + 1);
  console.log(b.items[0], b.n);
}
// case: destructuring_assignment_generic_default_wrong_type
// error: type '"str"' is not assignable to type 'i64 | null', what 'i64 | null' holds
function pick<T>(x: T, init: T): T {
  let b = init;
  [b = "str"] = [x];
  return b;
}
function main() {
  console.log(pick<i64 | null>(null, 1));
}
// case: destructuring_assignment_default_moved
// error: 'fallback' was moved, so it can't be used here
function pick<T>(x: T, fallback: T): T {
  let b = fallback;
  [b = fallback] = [x];
  return b;
}
function main() {
  console.log(pick<i64 | null>(null, 3));
  console.log(pick<i64>(1, 3));
}
// case: destructuring_assignment_third_getter2
// expect: get
// expect: g1 2
// expect: get
// expect: get
class G {
  n: i64 = 0;
  get pair(): [string, i64] { console.log("get"); return ["g" + 1, 2]; }
}
class H { g: G = new G(); }
function main() {
  const g = new G();
  let s = "";
  let n = 0;
  [s, n] = g.pair;
  console.log(s, n);
  const h = new H();
  [s, n] = h.g.pair;
  ({ 0: s } = g.pair);
}
// case: destructuring_assignment_third_miss
// expect: 1 5
// expect: 1 5
function main() {
  const xs: i64[] = [1];
  const [p, q = 5] = xs;
  console.log(p, q);
  let a = 0, b = 0;
  [a, b = 5] = xs;
  console.log(a, b);
}
// case: destructuring_assignment_third_pm
// expect: ra1 rc1
// expect: t0 t11
// expect: q
class C { s: string; constructor(s: string) { this.s = s; } }
function main() {
  let r = { a: new C("ra" + 1), b: new C("rb" + 1), c: new C("rc" + 1) };
  ({ a: r.b } = r);
  console.log(r.b.s, r.c.s);
  let t: [C, [C, C]] = [new C("t0"), [new C("t10"), new C("t11")]];
  let x = new C("x"), y = new C("y");
  [x, [, y]] = t;
  console.log(x.s, y.s);
  let u: { p: { q: C; w: C }; z: C } = { p: { q: new C("q"), w: new C("w") }, z: new C("z") };
  ({ p: { q: u.z } } = u);
  console.log(u.z.s);
}
// case: destructuring_assignment_third_setter
// expect: set5q1
// expect: set7r
class W { log: string = ""; set v(n: i64) { this.log = "set" + n; } set t(s: string) { this.log = this.log + s; } }
function main() {
  let w = new W();
  [w.v, w.t] = [5, "q" + 1];
  console.log(w.log);
  const src: [i64, string] = [7, "r"];
  [w.v, w.t] = src;
  console.log(w.log);
}
// case: destructuring_assignment_third_refsrc
// expect: x1 q1 2 p1 x1
function f(r: Ref<[string, string]>, o: Ref<{ x: string; y: i64 }>): void {
  let a = "", b = "", n = 0;
  [a, b] = r;
  ({ x: a, y: n } = o);
  console.log(a, b, n, r[0], o.x);
}
function main() {
  const t: [string, string] = ["p" + 1, "q" + 1];
  f(t, { x: "x" + 1, y: 2 });
}
// case: destructure_assign_nested_literal_read_in_order
// expect: 7 2
function clear(xs: Mut<i64[]>): i64 {
  const n = xs.length as i64;
  while (xs.length > 0) xs.pop();
  return n;
}
function main() {
  let xs: i64[] = [7, 8];
  let a: i64 = 0;
  let n: i64 = 0;
  [[a], n] = [[xs[0]!], clear(xs)];
  console.log(a, n);
}
// case: destructure_getter
class Shape {
  label: string;
  constructor(label: string) {
    this.label = label;
  }
  get title(): string {
    return `a ${this.label}`;
  }
}

class Circle extends Shape {
  r: i64;
  constructor(r: i64) {
    super("circle");
    this.r = r;
  }
  get area(): i64 {
    console.log("area");
    return this.r * this.r * 3;
  }
  get hole(): i64 | null {
    return null;
  }
}

function describe({ area, title }: Circle): string {
  return `${title}: ${area}`;
}

function lent(c: Ref<Circle>): string {
  const { title, r } = c;
  return `${title} ${r}`;
}

function main() {
  const circle = new Circle(2);
  const { area } = circle;
  console.log(area);
  const { r, area: size, title, hole = 7 } = circle;
  console.log(r, size, title, hole);
  console.log(describe(new Circle(1)));
  console.log(lent(circle));
  let a: i64 = 0;
  ({ area: a } = circle);
  console.log(a);
}
// expect: area
// expect: 12
// expect: area
// expect: 2 12 a circle 7
// expect: area
// expect: a circle: 3
// expect: a circle 2
// expect: area
// expect: 12
// case: destructure_array_loop_rows
// expect: a=1
// expect: b=2
// expect: 3 4
// expect: 30
// expect: 7 8 9
function total(rows: Ref<P[][]>): i64 {
  let n = 0;
  for (const [x, y] of rows) n += x.n + y.n;
  return n;
}
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  const pairs: string[][] = [["a", "1"], ["b", "2"]];
  for (const [k, v] of pairs) console.log(k + "=" + v);
  const ps: P[][] = [[new P(3), new P(4)]];
  for (const [p, q] of ps) console.log(p.n, q.n);
  console.log(total([[new P(10), new P(20)]]));
  const nums: i64[][] = [[7, 8, 9]];
  for (const [a, ...rest] of nums) console.log(a, rest[0], rest[1]);
}
// case: destructure_array_temporary_moves
// expect: x y
// expect: 1 3 5
// expect: d e
// expect: p q
function mk(): string[][] { return [["p"], ["q"]]; }
function mk1(): string[][] { return [["d"]]; }
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  const xs: string[] = ["x"];
  const ys: string[] = ["y"];
  const [a, b] = [xs, ys];
  console.log(a[0], b[0]);
  const [p, , q, ...rest] = [new P(1), new P(2), new P(3), new P(5)];
  console.log(p.n, q.n, rest[0].n);
  const [one, two = ["e"]] = mk1();
  console.log(one[0], two[0]);
  const [[s], [t]] = mk();
  console.log(s, t);
}
// case: destructure_array_temporary_short
// panic: index out of bounds: the array has no element at index 1
class P { n: i64 = 1; }
function one(): P[] { return [new P()]; }
function main() { const [a, b] = one(); console.log(a.n, b.n); }
// case: destructure_array_loop_owned_moves
// error: can't move a value out of a reference to it, which only borrows it
// A loop over a temporary array of arrays lends each row, so its parts are borrowed, not taken.
class P { n: i64 = 1; }
export function eat(_p: P) {}
function mk(): P[][] { return [[new P()]]; }
function main() { for (const [p] of mk()) { console.log(p.n); eat(p); } }

// case: destructure_generic_elements_holding_null
// expect: 1 2
// expect: 3 null
// expect: null null
// expect: null x
// expect: 3 7 null
// expect: 3 null
// expect: null null
// expect: 3 | 7 null
// expect: null | 7 null
function own<T>(v: T): T {
  return v;
}
function pair<T>(x: T, y: T): void {
  const [a, b] = [own(x), own(y)];
  console.log(a, b);
}
function skip<T>(x: T, y: T): void {
  let [a, n, b] = [own(x), 7, own(y)];
  console.log(a, n, b);
}
function nested<T>(x: T, y: T): void {
  const [[a], [b]] = [[own(x)], [own(y)]];
  console.log(a, b);
}
function rest<T>(x: T): void {
  const [a, ...others] = [own(x), 7, null];
  console.log(a, "|", others[0], others[1]);
}
function main(): void {
  pair<i64>(1, 2);
  pair<i64 | null>(3, null);
  pair<null>(null, null);
  pair<string | null>(null, "x");
  skip<i64 | null>(3, null);
  nested<i64 | null>(3, null);
  nested<null>(null, null);
  rest<i64 | null>(3);
  rest<null>(null);
}

// case: destructure_taken_elements_holding_null
// expect: true 2
// expect: empty
// expect: 1 true
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
function boxes(): (Box | null)[] {
  return [null, new Box(2)];
}
function first(n: i64): i64 {
  const [a, b] = [n > 0 ? new Box(n) : null, null];
  return a === null || b !== null ? 0 : a.v;
}
function main(): void {
  const [a, b] = boxes();
  console.log(a === null, b === null ? 0 : b.v);
  const [c] = [boxes()[0] === null ? null : new Box(3)];
  console.log(c === null ? "empty" : "full");
  console.log(first(1), first(0) === 0);
}

// case: destructure_past_the_end_of_elements_holding_null
// expect: true
// panic: index out of bounds: the array has no element at index 1
class Box {
  v: i64 = 1;
}
function boxes(): (Box | null)[] {
  return [null];
}
function main(): void {
  const [a] = boxes();
  console.log(a === null);
  const [b, c] = boxes();
  console.log(b === null, c === null);
}

// case: destructure_literal_each_name_its_own_type
// expect: 1 true 2
// expect: 1 null
// expect: 6 4
// expect: 3 1
// expect: 4 true 1 9
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
function maybe(v: i64): Box | null {
  return v > 1 ? new Box(v) : null;
}
function parts(): [Box, Box | null] {
  const [a, b] = [new Box(3), maybe(1)];
  return [a, b];
}
function main(): void {
  const [a, b, c] = [new Box(1), maybe(1), maybe(2)];
  console.log(a.v, b === null, c === null ? 0 : c.v);
  const [s, n] = ["x", null];
  console.log(s.length, n);
  const [add, m] = [(x: i64) => x + 1, 4];
  console.log(add(5), m);
  const [p, q] = parts();
  console.log(p.v, q === null ? 1 : q.v);
  let [d, e] = [new Box(1), maybe(2)];
  d = new Box(4);
  e = null;
  const [f, g = 9] = ["x"];
  console.log(d.v, e === null, f.length, g);
}

// case: destructure_literal_nested_spread_and_rest
// expect: 1 true x
// expect: 1 5 6 2
// expect: 1 2 0
// expect: 1 7
// expect: 1 1 7
// expect: 1 2 3
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
function maybe(v: i64): Box | null {
  return v > 1 ? new Box(v) : null;
}
function boxes(): Box[] {
  return [new Box(5), new Box(6)];
}
function main(): void {
  const [[a, b], c] = [[new Box(1), maybe(1)], "x"];
  console.log(a.v, b === null, c);
  const [s, t, u, ...rest] = ["s", ...boxes(), new Box(7), new Box(8)];
  console.log(s.length, t.v, u.v, rest.length);
  const [d, e, ...none] = [new Box(1), maybe(2)];
  console.log(d.v, e === null ? 0 : e.v, none.length);
  let [f, ...more] = ["f", 6];
  more.push(7);
  console.log(f.length, more[1]);
  const {
    p: [g, h = 7],
    q,
  } = { p: [new Box(1)], q: "q" };
  console.log(g.v, q.length, h);
  const [[i, ...js], k] = [[new Box(1), new Box(9), new Box(9)], 3];
  console.log(i.v, js.length, k);
}

// case: destructure_literal_nested_arrays_moved_out
// expect: 5 6 x
// expect: 5 1 null
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
function boxes(): Box[] {
  return [new Box(5), new Box(6)];
}
function pair(): [Box[], string] {
  return [boxes(), "x"];
}
function main(): void {
  const [[a, b], c] = pair();
  console.log(a.v, b.v, c);
  const [[d, ...rest], e] = [boxes(), null];
  console.log(d.v, rest.length, e);
}

// case: destructure_literal_order_and_drops
// expect: make a
// expect: make b
// expect: make c
// expect: make d
// expect: a c
// expect: make e
// expect: make f
// expect: caught
// expect: 6 6
const made = new Atomic(0);
const gone = new Atomic(0);
class Named {
  name: string;
  constructor(name: string) {
    console.log("make", name);
    made.add(1);
    this.name = name;
  }
  [Symbol.dispose](): void {
    gone.add(1);
  }
}
function fails(): Named throws Error {
  throw new Error("no");
}
function kept(): void {
  const [a, , [c]] = [
    new Named("a"),
    new Named("b"),
    [new Named("c"), new Named("d")],
  ];
  console.log(a.name, c.name);
}
function thrown(): void throws Error {
  const [a, [b, c]] = [new Named("e"), [new Named("f"), fails()]];
  console.log(a.name, b.name, c.name);
}
function main(): void {
  kept();
  try {
    thrown();
  } catch {
    console.log("caught");
  }
  console.log(made.load(), gone.load());
}

// case: destructure_literal_in_a_generic_function
// expect: s 2
// expect: null 3
// expect: 5 4
// expect: 1
// expect: 1 7 8
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
function first<T>(x: T, n: i64): T {
  const [a, b] = [x, n + 1];
  console.log(b);
  return a;
}
function shown<T>(x: T, n: i64): void {
  const [[a], b] = [[x], n + 1];
  console.log(a, b);
}
function split<T, U>(x: T, ys: U[]): U[] {
  const [_x, ...rest] = [x, ...ys];
  return rest;
}
function main(): void {
  shown("s", 1);
  shown<i64 | null>(null, 2);
  const [box, n] = [new Box(5), 4];
  console.log(box.v, n);
  const [y, z] = split(box, [7, 8]);
  console.log(first(1, 0) === 1 ? 1 : 0, y, z);
}

// case: destructure_literal_rows_of_a_loop
// expect: 1 false
// expect: 3 true
// expect: 1 2
// expect: 2 0
// expect: 1 x 3
// expect: 2 y 4
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
function maybe(v: i64): Box | null {
  return v > 1 ? new Box(v) : null;
}
function main(): void {
  for (const [a, b] of [
    [new Box(1), maybe(2)],
    [new Box(3), null],
  ])
    console.log(a.v, b === null);
  for (const [a, ...rest] of [["x", 1, 2], ["yy"]])
    console.log(a.length, rest.length);
  for (const [[a, b], c] of [
    [[new Box(1), "x"], 2],
    [[new Box(2), "y"], 3],
  ])
    console.log(a.v, b, c + 1);
}

// case: destructure_literal_too_short_a_spread
// expect: 1
// panic: index out of bounds: the array has no element at index 1
class Box {
  v: i64 = 1;
}
function main(): void {
  const none: Box[] = [];
  const [a] = [new Box(), ...none];
  console.log(a.v);
  const [b, c] = [new Box(), ...none];
  console.log(b.v, c.v);
}

// case: destructure_literal_number_takes_a_later_type
// A number written in a literal takes the integer type a later use needs, as `let n = 0` does.
// expect: 3
// expect: 5 5
// expect: 2 1
// expect: 5 7
// expect: 3 2
// expect: 3 9 4
// expect: 3 0
// expect: 1 8 7
// expect: 6
// expect: 2 1
class Cursor {
  at: usize = 0;
  skip(this: Mut<this>, xs: Ref<i64[]>): void {
    let [step, seen] = [0, this.at];
    step = xs.length;
    this.at = seen + step;
  }
}
function search<T>(sorted: T[], want: usize): usize {
  let [lo, hi] = [0, sorted.length];
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (mid < want) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}
function main(): void {
  const xs: i64[] = [5, 6, 7];
  let [n, best] = [xs.length, 0];
  best = n;
  console.log(best);
  const x: i32 = 5;
  let [a, b] = [x, 0];
  b = x;
  console.log(a, b);
  let [lo, hi] = [0, xs.length];
  while (lo < hi) {
    lo++;
    hi--;
  }
  console.log(lo, hi);
  let [i, j] = [0, 2];
  console.log(xs[i], xs[j]);
  let { from, to: end } = { from: 0, to: 2 };
  from = xs.length;
  console.log(from, xs.slice(0, end).length);
  let [[c], { d }, e = 1] = [[0], { d: 9 }, 4];
  c = xs.length;
  console.log(c, d, e);
  let [late, kept] = [0, 0];
  const set = () => {
    late = xs.length;
  };
  set();
  console.log(late, kept);
  const outer = 7;
  {
    let [p, q, r] = [1, 0, outer];
    q = p + r;
    console.log(p, q, r);
  }
  let cursor = new Cursor();
  cursor.skip(xs);
  cursor.skip(xs);
  console.log(cursor.at);
  console.log(search([1, 2, 3], 2), search(["a", "b"], 1));
}

// case: destructure_literal_numbers_of_two_types
// error: type 'i32' is not assignable to type 'usize'
function main(): void {
  const xs = [1, 2];
  const small: i32 = 5;
  let [a, b] = [0, 1];
  a = xs.length;
  a = small;
  console.log(a, b);
}

// case: destructure_literal_default_for_undefined
// expect: 5 2
// expect: 1 10 2
// expect: x x
// expect: 3 s
// expect: 7 8
function given<T>(d: T): T {
  const [a = d] = [undefined];
  return a;
}
function main(): void {
  const [a = 5, b = 6] = [undefined, 2];
  console.log(a, b);
  let calls = 0;
  const next = () => {
    calls++;
    return calls;
  };
  const [c = next(), d = next(), e = next()] = [undefined, 10, undefined];
  console.log(c, d, e);
  const [f = "x", g = f] = [undefined, undefined];
  console.log(f, g);
  console.log(given(3), given("s"));
  const { k = 7, l = 6 } = { k: undefined, l: 8 };
  console.log(k, l);
}

// case: null_guard_on_what_is_never_null
// error: this comparison appears to be unintentional because the types 'Box' and 'null' have no overlap
class Box {
  v: i64 = 1;
}
function main(): void {
  const [a] = [new Box(), null];
  if (a !== null) console.log(a.v);
}
