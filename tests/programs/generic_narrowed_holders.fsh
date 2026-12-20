// case: bound_layout_narrowed_holder_lent
// error: only a place holding exactly
// A holder a check narrowed, stored as more than the bound's member, is read as a copy, so a
// mutable borrow of its field is refused rather than losing the change.
type NS = { names: string[]; n: i64 };
type In = { d: { a: string; names: string[]; n: i64 }; k: string };
function add(x: Mut<NS>): void { x.n += 1; x.names.push("added"); }
function look<T extends { w: { d: NS } | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  add(v.w.d);
}
function main() {
  let o: { w: In | undefined; t: string } = { w: { d: { a: "a", names: ["x"], n: 7 }, k: "k" }, t: "t" };
  look(o);
}
// case: bound_layout_narrowed_holder_called
// error: reaching the field 'xs' through a type parameter
// So is a call that changes the field.
type In = { k: string; xs: string[] };
function grow<T extends { w: { xs: string[] } | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  v.w.xs.push("q");
}
function main() {
  let o: { w: In | undefined; t: string } = { w: { k: "k", xs: ["p"] }, t: "t" };
  grow(o);
}
// case: bound_layout_narrowed_holder_exact
// expect: 8 x,added p,q
// Stored exactly as the bound has it, the holder is changed where it lives.
type NS = { names: string[]; n: i64 };
type In = { d: NS; xs: string[] };
function add(x: Mut<NS>): void { x.n += 1; x.names.push("added"); }
function grow<T extends { w: In | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  add(v.w.d);
  v.w.xs.push("q");
}
function main() {
  let o: { w: In | undefined; t: string } = { w: { d: { names: ["x"], n: 7 }, xs: ["p"] }, t: "t" };
  grow(o);
  if (o.w !== undefined) console.log(o.w.d.n, o.w.d.names.join(","), o.w.xs.join(","));
}
// case: bound_layout_narrowed_holder_setter
// error: reaching the field 'top' through a type parameter
// A setter changes what it is called on, as a method does.
class Pile {
  xs: i64[];
  constructor() { this.xs = [1]; }
  get top(): i64 { return this.xs.length as i64; }
  set top(x: i64) { this.xs.push(x); }
}
function go<T extends { w: { c: Pile } | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  v.w.c.top = 6;
}
function main() {
  let o: { w: { a: string; c: Pile } | undefined } = { w: { a: "a", c: new Pile() } };
  go(o);
}
// case: bound_layout_narrowed_holder_fixed_element
// error: reaching the field 'p' through a type parameter
// A `FixedArray` holds its elements itself, so a copy of it has its own.
function go<T extends { w: { p: FixedArray<i64, 3> } | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  v.w.p[0] = 8;
}
function main() {
  let o: { w: { a: string; p: FixedArray<i64, 3> } | undefined } = { w: { a: "a", p: [1, 2, 3] } };
  go(o);
}
// case: bound_layout_narrowed_holder_in_place
// expect: 9,2,3 1 2
// A copy of an array shares its elements, and one of a Map or Set is the same table.
function tidy<T extends { w: { xs: i64[]; m: Map<string, i64>; s: Set<i64> } | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  v.w.xs.sort((a, b) => a - b);
  v.w.xs[0] = 9;
  v.w.m.set("k", 1);
  v.w.s.add(4);
}
function main() {
  let o: { w: { id: string; xs: i64[]; m: Map<string, i64>; s: Set<i64> } | undefined } = {
    w: { id: "i", xs: [3, 1, 2], m: new Map<string, i64>(), s: new Set<i64>([3]) },
  };
  tidy(o);
  if (o.w !== undefined) console.log(o.w.xs.join(","), o.w.m.size, o.w.s.size);
}
// case: bound_layout_narrowed_holder_shared
// expect: 13,14,13,14
// expect: 10
// expect: 5,1
// So do `copyWithin` and a loop lending the elements, and what a `Dyn` or a `Mut` points at.
interface Counter { n: i64; inc(this: Mut<this>): void; }
class One implements Counter { n: i64 = 1; inc(this: Mut<this>): void { this.n += 1; } }
type P = { x: i64 };
type In = { ps: P[]; d: Dyn<Counter> };
type Lent<A extends Lifetime> = { r: Mut<i64[], A> };
type More<A extends Lifetime> = { a: string; r: Mut<i64[], A> };
function go<T extends { w: In | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  for (const p of mut v.w.ps) p.x += 10;
  v.w.ps.copyWithin(0, 2);
  v.w.d.n = 9;
  v.w.d.inc();
}
function through<A extends Lifetime, T extends { w: Lent<A> | undefined }>(v: Mut<T>): void {
  if (v.w === undefined) return;
  v.w.r.push(5);
  v.w.r.sort((a, b) => b - a);
}
function run<A extends Lifetime>(xs: Mut<i64[], A>): void {
  const j: More<A> = { a: "a", r: xs };
  let o: { w: More<A> | undefined } = { w: j };
  through(o);
}
function main() {
  let o: { w: { a: string; ps: P[]; d: Dyn<Counter> } | undefined } = {
    w: { a: "a", ps: [{ x: 1 }, { x: 2 }, { x: 3 }, { x: 4 }], d: new One() },
  };
  go(o);
  if (o.w !== undefined) {
    const w = o.w;
    console.log(w.ps.map((p) => p.x).join(","));
    console.log(w.d.n);
  }
  let xs: i64[] = [1];
  run(xs);
  console.log(xs.join(","));
}
