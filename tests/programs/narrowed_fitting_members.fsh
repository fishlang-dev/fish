// case: live_else_of_in_changes_the_field
// expect: B
// expect: q,k 5 3
// expect: z,k,k
// The object with fewer fields is changed where it lives, though the other member would fit it.
class C {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n += 1;
  }
}
type A = { xs: string[]; n: i64; c: C };
type AB = { xs: string[]; n: i64; c: C; b: string[] };
function add(xs: Mut<string[]>): void {
  xs.push("k");
}
function go(v: Mut<{ w: A | AB }>): void {
  if ("b" in v.w) console.log("B");
  else {
    v.w.xs[0] = "q";
    add(v.w.xs);
    v.w.n += 4;
    v.w.c.inc();
    v.w.c.n += 1;
  }
}
function swap(v: Mut<{ w: A | AB }>): void {
  if ("b" in v.w) return;
  v.w.xs = ["z"];
  v.w.xs.push("k");
  add(v.w.xs);
}
function main() {
  let o: { w: AB; z: i64 } = {
    w: { xs: ["x"], n: 1, c: new C(), b: [] },
    z: 1,
  };
  go(o);
  let p: { w: A | AB; z: i64 } = { w: { xs: ["x"], n: 1, c: new C() }, z: 1 };
  go(p);
  console.log(p.w.xs.join(","), p.w.n, p.w.c.n);
  swap(p);
  console.log(p.w.xs.join(","));
}
// case: live_else_of_in_across_pauses
// expect: x,k,g
type A = { xs: string[] };
type AB = { xs: string[]; b: string[] };
async function go(v: Mut<{ w: A | AB }>): Promise<void> {
  await sleep(1);
  if (!("b" in v.w)) v.w.xs.push("k");
}
function* each(v: Mut<{ w: A | AB }>): Generator<i64> {
  yield 1;
  if (!("b" in v.w)) v.w.xs.push("g");
  yield 2;
}
async function main() {
  let o: { w: A | AB; z: i64 } = { w: { xs: ["x"] }, z: 1 };
  await go(o);
  for (const _ of each(o)) {
  }
  console.log(o.w.xs.join(","));
}
// case: live_else_of_in_through_a_mut_field
// expect: x,q
// expect: ran x,q,r
// expect: x,q,r
// A reference to the union points at the member the check left, stored as an Option of one or not.
type A = { xs: string[] };
type AB = { xs: string[]; b: string[] };
function go(v: Mut<{ r: Mut<A | AB>; q: i64 }>): void {
  if ("b" in v.r) console.log("B");
  else v.r.xs.push("q");
}
function maybe(v: Mut<{ r: Mut<A | AB> | null; q: i64 }>): void {
  if (v.r === null || "b" in v.r) return;
  v.r.xs.push("r");
  console.log("ran", v.r.xs.join(","));
}
function main() {
  let x: A | AB = { xs: ["x"] };
  {
    let o: { r: Mut<A | AB>; q: i64 } = { r: x, q: 1 };
    go(o);
  }
  console.log(x.xs.join(","));
  {
    let o: { r: Mut<A | AB>; q: i64 } = { r: x, q: 1 };
    maybe(o);
  }
  console.log(x.xs.join(","));
}
// case: assigning_in_a_dead_branch_refused
// error: reaching the field 'n' through a type parameter, in a value held as one of several types
type G = { n: i64; s: string };
function go(v: Mut<{ a: { w: G | string } | i64 }>): void {
  if (typeof v.a === "number") return;
  if (typeof v.a.w === "string") console.log("string");
  else v.a.w.n = 4;
}
function main() {
  let o: { a: { w: string; z: i64 } } = { a: { w: "s", z: 1 } };
  go(o);
}
// case: optional_field_left_out_assigned_refused
// error: cannot assign to 'v.w.b' here: in this call 'v.w' is a '{ xs: string[] }', which has no 'b' to change
function go(v: Mut<{ w: { xs: string[]; b?: i64 } | i64 }>): void {
  if (typeof v.w !== "number") v.w.b = 4;
}
function main() {
  let o: { w: { xs: string[] }; z: i64 } = { w: { xs: [] }, z: 1 };
  go(o);
}
// case: dead_branch_of_a_type_holding_itself_refused
// error: reaching the field 'xs' through a type parameter, in a value held as one of several types
// Reading the wider list as the narrower one would convert it link by link, with no end.
type T = { xs: string[]; next: T | null };
type N = { xs: string[]; next: N | null; v: i64 };
function go(v: Mut<{ w: T | N }>): void {
  if ("v" in v.w) console.log("v");
  else v.w.xs.push("q");
}
function main() {
  let o: { w: N; z: i64 } = { w: { xs: ["a"], next: null, v: 1 }, z: 1 };
  go(o);
  console.log(o.w.xs.join(","));
}
// case: change_below_a_copied_holder_of_unknown_refused
// error: reaching the field 'w' through a type parameter, in a value held as one of several types
// An `unknown` may hold what the check found, so the change is no dead code.
class C {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n += 1;
  }
}
function go(v: Mut<{ a: { w: unknown } | i64 }>): void {
  if (typeof v.a === "number") return;
  if (v.a.w instanceof C) v.a.w.inc();
}
function main() {
  let o: { a: { w: unknown; z: i64 } } = { a: { w: new C(), z: 1 } };
  go(o);
  if (o.a.w instanceof C) console.log(o.a.w.n);
}
