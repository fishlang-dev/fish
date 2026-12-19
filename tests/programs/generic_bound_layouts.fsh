// case: bound_layout_temporary_field
// expect: drop al.a
// expect: al.r
// expect: end
// expect: drop al.r
// A never-copied field moved out of a call's result below a type parameter is the one the type
// argument stores under that name, and the rest drops with the temporary.
class Res {
  constructor(public k: string) {}
  [Symbol.dispose](): void { console.log(`drop ${this.k}`); }
}
function part<T extends { w: { r: Res } }>(make: () => T): Res { return make().w.r; }
function main() {
  const r = part(() => ({ w: { a: new Res("al.a"), r: new Res("al.r") }, t: "t" }));
  console.log(r.k);
  console.log("end");
}
// case: bound_layout_recursive_field_moves
// expect: drop a
// expect: n
// expect: end
// expect: drop n
// A field taken out of a recursive type's block leaves the block's others to drop, once each.
class Res {
  k: string;
  constructor(k: string) { this.k = k; }
  [Symbol.dispose](): void { console.log(`drop ${this.k}`); }
}
type Node = { v: string; r: Res; next: Node | null };
function node(k: string, next: Node | null): Node { return { v: "v".repeat(40), r: new Res(k), next }; }
function inner<T extends { next: { r: Res } | null }>(mk: () => T): Res { return mk().next!.r; }
function main() {
  const r = inner((): Node => node("a", node("n", null)));
  console.log(r.k);
  console.log("end");
}
// case: bound_layout_optional_field_moves
// expect: drop rest
// expect: kept
// expect: end
// expect: drop kept
// An optional field stored with more than the bound has, read through '!'.
class Res {
  k: string;
  constructor(k: string) { this.k = k; }
  [Symbol.dispose](): void { console.log(`drop ${this.k}`); }
}
type R = { r: Res };
type More = { a: Res; r: Res; s: string };
function taken<T extends { w: R | undefined }>(mk: () => T): Res { return mk().w!.r; }
function made(): { w: More | undefined; t: string } {
  return { w: { a: new Res("rest"), r: new Res("kept"), s: "s".repeat(40) }, t: "t".repeat(40) };
}
function main() {
  const r = taken(made);
  console.log(r.k);
  console.log("end");
}
// case: bound_layout_union_argument_matches
// expect: 5 6
// expect: 5 6
// An object pattern matches whichever member a union type argument holds.
type U = { a: i64; d: i64 } | { b: string; d: i64 };
function read<T extends { d: i64 }>(v: T): i64 { return match (v) { case { d } => d }; }
function orElse<T extends { d: i64 }>(v: T): i64 { return match (v) { case { d } => d, case _ => -1 }; }
function main() {
  const x: U = { a: 1, d: 5 };
  const y: U = { b: "b", d: 6 };
  console.log(read(x.clone()), read(y.clone()));
  console.log(orElse(x), orElse(y));
}
