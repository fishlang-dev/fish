// What a reference points at is one place, however the value holding the reference was read: a change
// through it reaches that place, not a copy of it.

// case: a_field_changed_through_a_reference_its_narrowed_holder_keeps
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> } | i64 }>): void {
  if (typeof v.a === "number") return;
  v.a.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_reference_that_may_be_null_under_a_narrowed_holder
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> | null } | i64 }>): void {
  if (typeof v.a === "number") return;
  if (v.a.r === null) return;
  v.a.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A> | null; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_holder_that_may_be_null
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> } | null }>): void {
  if (v.a === null) return;
  v.a.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } | null } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_reference_to_a_union_narrowed_to_one_member
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A | string> } | i64 }>): void {
  if (typeof v.a === "number") return;
  if (typeof v.a.r === "string") return;
  v.a.r.xs.push("q");
}
function main() {
  let x: A | string = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A | string>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  if (typeof x !== "string") console.log(x.xs.join(","));
}

// case: a_member_of_a_union_the_reference_points_at
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<{ in: A | i64 }> } | i64 }>): void {
  if (typeof v.a === "number") return;
  if (typeof v.a.r.in === "number") return;
  v.a.r.in.xs.push("q");
}
function main() {
  let x: { in: A | i64 } = { in: { xs: ["x"] } };
  {
    let o: { a: { r: Mut<{ in: A | i64 }>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  if (typeof x.in !== "number") console.log(x.in.xs.join(","));
}

// case: a_holder_stored_as_a_union
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> } | i64 }>): void {
  if (typeof v.a === "number") return;
  v.a.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } | i64 } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_reference_that_may_be_null_in_a_holder_stored_as_a_union
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> | null } | i64 }>): void {
  if (typeof v.a === "number") return;
  if (v.a.r === null) return;
  v.a.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A> | null; z: i64 } | i64 } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_reference_reached_through_another
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<{ s: Mut<A> }> } | i64 }>): void {
  if (typeof v.a === "number") return;
  v.a.r.s.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let m: { s: Mut<A> } = { s: x };
    let o: { a: { r: Mut<{ s: Mut<A> }>; z: i64 } } = { a: { r: m, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_narrowed_reference_reached_through_another
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<{ s: Mut<A> | null }> } | i64 }>): void {
  if (typeof v.a === "number") return;
  if (v.a.r.s === null) return;
  v.a.r.s.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let m: { s: Mut<A> | null } = { s: x };
    let o: { a: { r: Mut<{ s: Mut<A> | null }>; z: i64 } } = {
      a: { r: m, z: 1 },
    };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: an_instance_changed_through_its_reference
// expect: x,q 6
type A = { xs: string[] };
class K {
  xs: string[];
  n: i64;
  constructor() {
    this.xs = ["x"];
    this.n = 0;
  }
  add(this: Mut<this>, s: string): void {
    this.xs.push(s);
    this.n += 1;
  }
}
function go(v: Mut<{ a: { r: Mut<K> } | i64 }>): void {
  if (typeof v.a === "number") return;
  v.a.r.n += 5;
  v.a.r.n++;
  v.a.r.xs.push("q");
}
function main() {
  let x = new K();
  {
    let o: { a: { r: Mut<K>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","), x.n);
}

// case: the_place_lent_and_kept
// expect: x,q,w
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> } | i64 }>): void {
  if (typeof v.a === "number") return;
  const r: Mut<string[]> = v.a.r.xs;
  r.push("q");
  r.push("w");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: the_place_returned
// expect: x,q
type A = { xs: string[] };
function xsOf<X extends Lifetime>(
  v: Mut<{ a: { r: Mut<A, X> } | null }, X>,
  d: Mut<string[], X>,
): Mut<string[], X> {
  if (v.a === null) return d;
  return v.a.r.xs;
}
function main() {
  let x: A = { xs: ["x"] };
  let d: string[] = [];
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    xsOf(o, d).push("q");
  }
  console.log(x.xs.join(","));
}

// case: changes_made_in_a_closure
// expect: x,q,w
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> } | i64 }>): void {
  const add = (s: string): void => {
    if (typeof v.a === "number") return;
    v.a.r.xs.push(s);
  };
  add("q");
  add("w");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: an_async_function_lending_the_place_across_a_pause
// expect: x,l,m
type A = { xs: string[] };
async function add(a: Mut<string[]>): Promise<void> {
  await Promise.resolve(1);
  a.push("l");
  await Promise.resolve(1);
  a.push("m");
}
async function go(v: Mut<{ a: { r: Mut<A> } | i64 }>): Promise<void> {
  if (typeof v.a === "number") return;
  await add(v.a.r.xs);
}
async function main(): Promise<void> {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    await go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_generator_keeping_the_place_across_yields
// expect: 1
// expect: 2
// expect: x,w,e
type A = { xs: string[] };
function* go(v: Mut<{ a: { r: Mut<A> } | i64 }>): Generator<i64> {
  if (typeof v.a === "number") return;
  const k: Mut<string[]> = v.a.r.xs;
  yield 1;
  k.push("w");
  yield 2;
  k.push("e");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    for (const n of go(o)) console.log(n);
  }
  console.log(x.xs.join(","));
}

// case: generators_moved_while_they_keep_the_place
// expect: y,w
// expect: x,w,e
type A = { xs: string[] };
function* go(v: Mut<{ a: { r: Mut<A> } | i64 }>): Generator<i64> {
  if (typeof v.a === "number") return;
  const k: Mut<string[]> = v.a.r.xs;
  yield 1;
  k.push("w");
  yield 2;
  k.push("e");
}
function main() {
  let x: A = { xs: ["x"] };
  let y: A = { xs: ["y"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    let o2: { a: { r: Mut<A>; z: i64 } } = { a: { r: y, z: 2 } };
    let gs = [go(o)];
    gs[0].next();
    gs.push(go(o2));
    gs[0].next();
    gs[1].next();
    gs[1].next();
    gs[0].next();
  }
  console.log(y.xs.join(","));
  console.log(x.xs.join(","));
}

// case: an_async_generator
// expect: 1
// expect: 2
// expect: x,q,w
type A = { xs: string[] };
async function* go(v: Mut<{ a: { r: Mut<A> } | i64 }>): AsyncGenerator<i64> {
  if (typeof v.a === "number") return;
  v.a.r.xs.push("q");
  yield 1;
  await Promise.resolve(1);
  if (typeof v.a === "number") return;
  v.a.r.xs.push("w");
  yield 2;
}
async function main(): Promise<void> {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    for await (const n of go(o)) console.log(n);
  }
  console.log(x.xs.join(","));
}

// case: the_changed_array_indexed_out_of_bounds
// panic: index out of bounds: the len is 2 but the index is 7
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> } | i64 }>): void {
  if (typeof v.a === "number") return;
  v.a.r.xs.push("q");
  console.log(v.a.r.xs[7]);
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_release_build
// mode: release
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { r: Mut<A> } | i64 }>): void {
  if (typeof v.a === "number") return;
  v.a.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { r: Mut<A>; z: i64 } } = { a: { r: x, z: 1 } };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_reference_read_where_the_caller_stores_null
// expect: none
type A = { n: i64 };
function f(v: Ref<{ a: { r: Ref<A> } | null }>): void {
  if (v.a !== null) console.log(v.a.r.n);
  else console.log("none");
}
function main() {
  const o = { a: null };
  f(o);
}

// case: a_reference_read_where_the_caller_stores_another_member
// expect: c
type A = { n: i64 };
type P = { k: "p"; r: Ref<A> };
type Q = { k: "q"; c: string };
function f(v: Ref<{ a: P | Q }>): void {
  if (v.a.k === "p") console.log(v.a.r.n);
  else console.log(v.a.c);
}
function main() {
  const q: Q = { k: "q", c: "c" };
  const o = { a: q };
  f(o);
}

// case: a_reference_read_beside_a_member_pointing_at_another_type
// expect: 1
type A = { xs: string[]; n: i64 };
type B = { ys: i64[] };
function f(v: Ref<{ a: { k: "p"; r: Ref<A> } | { k: "q"; r: Ref<B> } }>): void {
  if (v.a.k === "p") console.log(v.a.r.n);
}
function main() {
  const x: A = { xs: ["x"], n: 1 };
  const i: { k: "p"; r: Ref<A>; z: i64 } = { k: "p", r: x, z: 1 };
  const o: {
    a: { k: "p"; r: Ref<A>; z: i64 } | { k: "q"; r: Ref<B>; z: i64 };
  } = { a: i };
  f(o);
}

// case: a_change_beside_a_member_pointing_at_another_type
// expect: x,q 5
type A = { xs: string[]; n: i64 };
type B = { ys: i64[] };
function f(v: Mut<{ a: { k: "p"; r: Mut<A> } | { k: "q"; r: Mut<B> } }>): void {
  if (v.a.k !== "p") return;
  v.a.r.xs.push("q");
  v.a.r.n = 5;
}
function main() {
  let x: A = { xs: ["x"], n: 1 };
  {
    let i: { k: "p"; r: Mut<A>; z: i64 } = { k: "p", r: x, z: 1 };
    let o: {
      a: { k: "p"; r: Mut<A>; z: i64 } | { k: "q"; r: Mut<B>; z: i64 };
    } = { a: i };
    f(o);
  }
  console.log(x.xs.join(","), x.n);
}

// case: a_reference_two_fields_below_a_holder_stored_as_a_union
// expect: x,q
type A = { xs: string[] };
function go(v: Mut<{ a: { b: { r: Mut<A> } } | i64 }>): void {
  if (typeof v.a === "number") return;
  v.a.b.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let o: { a: { b: { r: Mut<A>; z: i64 }; y: i64 } | i64 } = {
      a: { b: { r: x, z: 1 }, y: 2 },
    };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_change_where_members_keep_the_middle_field_differently
// expect: x,q
type A = { xs: string[] };
type P = { y: i64; b: { r: Mut<A>; z: i64 } };
type Q = { w: string; b: { b0: string; r: Mut<A> } };
function go(v: Mut<{ a: { b: { r: Mut<A> } } | null }>): void {
  if (v.a === null) return;
  v.a.b.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let i: Q = { w: "w", b: { b0: "b", r: x } };
    let o: { a: P | Q | null } = { a: i };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_cell_set_where_members_keep_the_middle_field_differently
// expect: 9
type C = { c: Cell<i64> };
type P = { y: i64; b: { r: Ref<C>; z: i64 } };
type Q = { w: string; b: { b0: string; r: Ref<C> } };
function go(v: Ref<{ a: { b: { r: Ref<C> } } | null }>): void {
  if (v.a !== null) v.a.b.r.c.set(9);
}
function main() {
  const x: C = { c: new Cell<i64>(1) };
  const i: Q = { w: "w", b: { b0: "b", r: x } };
  const o: { a: P | Q | null } = { a: i };
  go(o);
  console.log(x.c.get());
}

// case: a_change_three_fields_deep_where_members_differ
// expect: x,q
type A = { xs: string[] };
type P = { y: i64; b: { q: i64; c: { r: Mut<A>; z: i64 } } };
type Q = { w: string; b: { p: string; c: { b0: string; r: Mut<A> } } };
type R = { b: { c: { k: i64; m: i64; r: Mut<A> } } };
function go(v: Mut<{ a: { b: { c: { r: Mut<A> } } } | null }>): void {
  if (v.a === null) return;
  v.a.b.c.r.xs.push("q");
}
function main() {
  let x: A = { xs: ["x"] };
  {
    let i: Q = { w: "w", b: { p: "p", c: { b0: "b", r: x } } };
    let o: { a: P | Q | R | null } = { a: i };
    go(o);
  }
  console.log(x.xs.join(","));
}

// case: a_cell_lent_from_a_reference_narrowed_to_several_members
// error: E0801
// error: reaching the field 'xs' through a type parameter
type A = { xs: Cell<i64>; k: i64 };
type B = { xs: Cell<i64>; j: string };
type C = { n: i64 };
function add(c: Ref<Cell<i64>>): void {
  c.set(9);
}
function go(v: Ref<{ r: Ref<A | B | C> }>): void {
  if ("n" in v.r) return;
  add(v.r.xs);
}
function main() {
  const x: A | B | C = { xs: new Cell<i64>(1), k: 1 };
  const o: { r: Ref<A | B | C> } = { r: x };
  go(o);
}
