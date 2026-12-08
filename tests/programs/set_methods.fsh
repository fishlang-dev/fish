// case: set_methods
// expect: Set(5) { 1, 2, 3, 4, 5 }
// expect: Set(2) { 3, 4 } Set(2) { 3, 4 }
// expect: Set(2) { 1, 2 } Set(1) { 5 }
// expect: Set(3) { 1, 2, 5 }
// expect: true false true false
// expect: true false
// expect: Set(4) { 1, 2, 3, 4 } Set(3) { 3, 4, 5 }
// ES2025's Set methods give a new Set in JavaScript's order, or a boolean, and change neither Set:
// an intersection walks the smaller Set, a symmetric difference the receiver's members first.
function main() {
  const a = new Set([1, 2, 3, 4]);
  const b = new Set([5, 4, 3]);
  console.log(a.union(b));
  console.log(a.intersection(b), b.intersection(a));
  console.log(a.difference(b), b.difference(a));
  console.log(a.symmetricDifference(b));
  console.log(new Set([3, 4]).isSubsetOf(a), a.isSubsetOf(b), a.isSupersetOf(new Set([1, 2])), b.isSupersetOf(a));
  console.log(a.isDisjointFrom(new Set([7, 8])), a.isDisjointFrom(b));
  console.log(a, b);
}
// case: set_methods_borrowed
// expect: x,y,z y
// expect: Set(3) { 1.5, 2, 0 } Set(1) { 9 }
// expect: true 2
// Strings, floats keyed as SameValueZero, a Ref<Set<T>> receiver, a field and a class extending Set.
class Tags extends Set<string> {
  constructor(xs: string[]) { super(xs) }
}
type Holder = { tags: Set<string> };
function common(s: Ref<Set<string>>, t: Ref<Set<string>>): Set<string> { return s.intersection(t); }
function main() {
  const s = new Set(["x", "y"]);
  const t = new Set(["y", "z"]);
  console.log([...s.union(t)].join(","), [...common(t, s)].join(","));
  let f = new Set([1.5, 2.0]);
  const u = f.union(new Set([2.0, -0.0]));
  f.add(9.0);
  console.log(u, f.difference(u));
  const h: Holder = { tags: new Set(["a", "b"]) };
  const tags = new Tags(["a"]);
  console.log(tags.isSubsetOf(h.tags), tags.union(h.tags).size);
}
// case: set_methods_mismatch
// error: the type argument for 'T' can't be both 'i64' and 'string'
function main() { const a = new Set([1, 2]); console.log(a.union(new Set(["x"]))); }
// case: set_methods_arity
// error: 'union' takes 1 argument, another Set of the same members
function main() { const a = new Set([1, 2]); console.log(a.union()); }
// case: set_methods_on_map
// error: 'Map' has no method 'union' yet
function main() { const m = new Map<string, i64>(); m.union(m); }
