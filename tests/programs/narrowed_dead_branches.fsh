// case: dead_branch_two_checks_deep
// expect: string s
// expect: array x,q
// A holder a check narrowed may itself be stored with a field that no later check gets past, so the
// change after both never runs.
type P = { a: { w: { xs: string[] } | string } | i64 };
function go(v: Mut<P>): void {
  if (typeof v.a === "number") return;
  if (typeof v.a.w === "string") console.log("string", v.a.w);
  else {
    v.a.w.xs.push("q");
    console.log("array", v.a.w.xs.join(","));
  }
}
function main() {
  let o: { a: { w: string; z: i64 } } = { a: { w: "s", z: 1 } };
  go(o);
  let p: { a: { w: { xs: string[] } | string }; y: i64 } = {
    a: { w: { xs: ["x"] } },
    y: 1,
  };
  go(p);
}
// case: dead_branch_three_checks_deep
// expect: string
// expect: s
type P = { a: { b: { w: { xs: string[] } | string } | i64 } | i64 };
function go(v: Mut<P>): void {
  if (typeof v.a === "number") return;
  if (typeof v.a.b === "number") return;
  if (typeof v.a.b.w === "string") console.log("string");
  else v.a.b.w.xs.length = 0;
}
function main() {
  let o: { a: { b: { w: string; z: i64 }; z: i64 } } = {
    a: { b: { w: "s", z: 1 }, z: 1 },
  };
  go(o);
  console.log(o.a.b.w);
}
// case: dead_branch_two_checks_deep_lent
// expect: string
// expect: s
// Nor is lending a part to a function or a method that changes it refused there.
class C {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n += 1;
  }
}
type P = { a: { w: { c: C } | string } | i64 };
function bump(c: Mut<C>): void {
  c.n += 1;
}
async function go(v: Mut<P>): Promise<void> {
  await sleep(1);
  if (typeof v.a === "number") return;
  if (typeof v.a.w === "string") console.log("string");
  else {
    bump(v.a.w.c);
    v.a.w.c.inc();
  }
}
async function main() {
  let o: { a: { w: string; z: i64 } } = { a: { w: "s", z: 1 } };
  await go(o);
  console.log(o.a.w);
}
// case: dead_else_of_in_with_every_field
// expect: x b,q
// expect: x b,q 3
// A value with all the fields of the member the `else` leaves is still read as the wider member.
type A = { xs: string[] };
type AB = { xs: string[]; b: string[] };
type P = { w: A | AB };
function go(v: Mut<P>): void {
  if ("b" in v.w) v.w.b.push("q");
  else v.w.xs.push("lost");
}
function tell(v: Mut<P>): void {
  if (!("b" in v.w)) v.w.xs.push("lost");
}
function main() {
  let o: { w: AB; z: i64 } = { w: { xs: ["x"], b: ["b"] }, z: 1 };
  go(o);
  tell(o);
  console.log(o.w.xs.join(","), o.w.b.join(","));
  let p: { w: { b: string[]; c: i64; xs: string[] } } = {
    w: { xs: ["x"], b: ["b", "q"], c: 3 },
  };
  tell(p);
  console.log(p.w.xs.join(","), p.w.b.join(","), p.w.c);
}
// case: dead_else_of_in_two_checks_deep
// expect: b
// expect: x
type A = { xs: string[] };
type AB = { xs: string[]; b: string[] };
type P = { a: { w: A | AB } | i64 };
function go(v: Mut<P>): void {
  if (typeof v.a === "number") return;
  if ("b" in v.a.w) console.log("b");
  else v.a.w.xs.push("lost");
}
function main() {
  let o: { a: { w: AB; z: i64 } } = { a: { w: { xs: ["x"], b: ["b"] }, z: 1 } };
  go(o);
  console.log(o.a.w.xs.join(","));
}
// case: dead_branch_lends_the_narrowed_field
// expect: number 4
class C {
  n: i64 = 1;
}
function bump(c: Mut<C>): void {
  c.n += 1;
}
function go(v: Mut<{ w: C | i64 }>): void {
  if (typeof v.w === "number") console.log("number", v.w);
  else bump(v.w);
}
function main() {
  let o: { w: i64; z: i64 } = { w: 4, z: 1 };
  go(o);
}
