// case: narrowed_field_stored_as_one_member
// expect: a,b,c
// expect: a,b
// expect: 2 2
// A field a check narrowed is changed where it lives, though its own type has no other member.
type Opts = { tags?: string[]; name: string };
function tag(o: Mut<Opts>, t: string): void {
  if (o.tags !== undefined) o.tags.push(t);
}
function untag(o: Mut<Opts>): void {
  if (o.tags !== undefined) o.tags.pop();
}
class Counter { n: i64 = 1; inc(this: Mut<this>): void { this.n += 1; } }
function bump<T extends { w: Counter | i64 }>(v: Mut<T>): void {
  if (typeof v.w !== "number") v.w.inc();
}
function inside<T extends { w: { xs?: i64[] } }>(v: Mut<T>): void {
  if (v.w.xs !== undefined) v.w.xs.push(2);
}
function main() {
  let o = { tags: ["a"], name: "n" };
  tag(o, "b");
  tag(o, "c");
  console.log(o.tags.join(","));
  untag(o);
  console.log(o.tags.join(","));
  let c = { w: new Counter() };
  bump(c);
  let h = { w: { xs: [1] } };
  inside(h);
  console.log(c.w.n, h.w.xs.length);
}
// case: narrowed_field_stored_as_fewer_members
// expect: x,q,r
// So is one stored as a union with fewer members than the bound's.
function add<T extends { xs: string[] | i64 | undefined }>(v: Mut<T>): void {
  if (typeof v.xs === "number" || v.xs === undefined) return;
  v.xs.push("q");
  v.xs.push("r");
}
function main() {
  let o: { a: string; xs: string[] | undefined } = { a: "a", xs: ["x"] };
  add(o);
  if (o.xs !== undefined) console.log(o.xs.join(","));
}
// case: narrowed_field_stored_beside_a_wider_member
// expect: x!x
// expect: 5
// The caller's union may hold another member that fits the one read, which is then read as a copy.
type I = { xs: string[] };
type J = { a: string; xs: string[] };
function go(v: Ref<{ w: I | undefined }>): void {
  if (v.w === undefined) return;
  console.log(v.w.xs.join(","));
}
type A = { kind: "a"; n: i64 };
type A2 = { kind: "a"; b: string; n: i64 };
type B = { kind: "b"; s: string };
function tagged(v: Ref<{ w: A | B }>): i64 { return v.w.kind === "a" ? v.w.n : 0; }
function main() {
  let o: { w: I | J | undefined } = { w: { a: "a!a", xs: ["x!x"] } };
  go(o);
  const p: { w: A | A2 | B } = { w: { kind: "a", b: "b", n: 5 } };
  console.log(tagged(p));
}
// case: narrowed_field_change_in_a_branch_never_run
// expect: 3
// expect: 1
// expect: num
// expect: none
// A change is fine where the caller stores nothing the branch reads, as the branch never runs.
type P = { xs: string[] | i64 };
function add(v: Mut<P>): void { if (typeof v.xs !== "number") v.xs.push("q"); }
type Q = { tags?: string[] | Set<string> };
function tag(v: Mut<Q>): void {
  if (v.tags === undefined) return;
  if (v.tags instanceof Set) v.tags.add("t"); else v.tags.push("t");
}
class C { n: i64 = 1; inc(this: Mut<this>): void { this.n += 1; } }
type H = { w: { c: C } | i64 };
function inc(v: Mut<H>): void { if (typeof v.w === "number") console.log("num"); else v.w.c.inc(); }
type U = { xs: string[] | undefined };
function maybe(v: Mut<U>): void { if (v.xs !== undefined) v.xs.push("q"); else console.log("none"); }
function main() {
  let o: { xs: i64; z: i64 } = { xs: 3, z: 1 };
  add(o);
  console.log(o.xs);
  let q = { tags: new Set<string>(), z: 1 };
  tag(q);
  console.log(q.tags.size);
  let h: { w: i64; z: i64 } = { w: 1, z: 1 };
  inc(h);
  let u: { xs: undefined; z: i64 } = { xs: undefined, z: 1 };
  maybe(u);
}
// case: narrowed_holder_lent_in_a_branch_never_run
// expect: str
// expect: q
// Nor is setting an array's length, or lending a part to a function that changes it, refused there.
class C { n: i64 = 1; }
type P = { w: { xs: string[]; c: C } | string };
function bump(c: Mut<C>): void { c.n += 1; }
function go(v: Mut<P>): void {
  if (typeof v.w !== "string") { v.w.xs.length = 1; bump(v.w.c); } else console.log("str");
}
function main() {
  let a: { w: string; z: i64 } = { w: "q", z: 1 };
  go(a);
  console.log(a.w);
}
