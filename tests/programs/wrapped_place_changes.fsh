// case: constant_changed_through_a_wrapper_and_a_bang
// error: cannot call 'bump' on 'k' because it is a constant
// A wrapper that converts nothing is judged as the place it wraps, whatever is read through it.
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const k = new J(5);
  (k as J)!.bump();
}
// case: constant_array_element_changed_through_wrappers
// error: cannot call 'bump' on 'o.js[...]' because 'o' is a constant
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = h();
  ((o.js as J[])[0]! as J).bump();
}
// case: constant_unwrapped_array_lent_through_a_satisfies
// error: can't lend this mutably through '!'
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = h();
  inc((o.a! satisfies FA)[1]);
}
// case: constant_wrapped_array_unwrapped_and_lent
// error: can't lend this mutably through '!'
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = h();
  inc((o.a satisfies FA | undefined)![1]);
}
// case: constant_tuple_element_lent_through_an_as
// error: cannot mutably borrow 'o.t[0]' because 'o' is a constant
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = h();
  inc((o.t as [N, i64])[0]);
}
// case: constant_optional_changed_through_a_satisfies
// error: can't call 'bump' through '!', which would change a copy
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = h();
  (o.q satisfies J | undefined)!.bump();
}
// case: constant_captured_changed_through_an_as
// error: cannot call 'bump' on 'o.j' because 'o' is a constant
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = h();
  const f = () => {
    (o.j as J).bump();
  };
  f();
}
// case: read_only_this_changed_through_an_as
// error: cannot call 'bump' on 'this.js[...]' because 'this' is read-only here
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
class C {
  js: J[];
  constructor() {
    this.js = [new J(1)];
  }
  go(): void {
    ((this.js as J[])[0]! as J).bump();
  }
}
function main() {
  new C().go();
}
// case: constant_array_element_field_lent_mutably
// error: cannot mutably borrow 'o.js[...].j' because 'o' is a constant
// The same holds with no wrapper, below an element read with a `!`.
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = { js: [{ j: new J(1) }] };
  const r: Mut<J> = o.js[0]!.j;
  r.bump();
}
// case: elements_and_fields_changed_through_wrappers
// expect: 7 2 8 102 104
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  let o = h();
  (o.j as J).v = 6;
  (o.j satisfies J).v++;
  (o.js as J[]).push(new J(7));
  ((o.js as J[])[1]! as J).bump();
  inc((o.t as [N, i64])[0]);
  if (o.a !== undefined) inc((o.a satisfies FA)[1]);
  console.log(o.j.v, o.js.length, o.js[1]!.v, o.a![1].v, o.t[0].v);
}
// case: field_of_a_generic_class_changed_through_an_as
// expect: 2 1
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
class Box<T> {
  ts: T[];
  constructor() {
    this.ts = [];
  }
  add(this: Mut<this>, t: T): void {
    (this.ts as T[]).push(t);
  }
}
function main() {
  let b = new Box<i64>();
  b.add(1);
  b.add(2);
  let s = new Box<string>();
  s.add("x");
  console.log(b.ts.length, s.ts.length);
}
// case: changes_through_wrappers_while_compiling
// expect: 7 7
// The interpreter and native code change the same place.
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function calc(): i64 {
  let j = new J(5);
  (j as J).bump();
  const r: Mut<J> = j satisfies J;
  r.bump();
  return j.v;
}
const X = comptime calc();
function main() {
  console.log(X, calc());
}
// case: field_of_a_place_narrowed_to_several_members_returned
// error: can't return a reference to a temporary or a copy
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
type P = { v: i64 };
type V =
  { kind: "a"; n: P } | { kind: "b"; n: P; k: i64 } | { kind: "c"; k: i64 };
function pick(o: Ref<{ v: V }>): Ref<P> {
  if (o.v.kind !== "c") return (o.v satisfies V).n;
  panic("no");
}
function main() {
  const o: { v: V } = { v: { kind: "a", n: { v: 5 } } };
  console.log(pick(o).v);
}
// case: loop_over_a_wrapped_part_of_an_unwrapped_field
// expect: 1 a
// expect: 2 b
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type N = { v: i64; name: string };
type FA = FixedArray<N, 2>;
type H = { j: J; a: FA | undefined; js: J[]; t: [N, i64]; q: J | undefined };
function h(): H {
  return {
    j: new J(1),
    a: [
      { v: 1, name: "a" },
      { v: 2, name: "b" },
    ],
    js: [new J(3)],
    t: [{ v: 4, name: "t" }, 1],
    q: new J(5),
  };
}
function inc(n: Mut<N>): void {
  n.v += 100;
}
function main() {
  const o = h();
  let keep: Ref<N>[] = [];
  for (const n of (o as H).a!) keep.push(n);
  for (const n of keep) console.log(n.v, n.name);
}
// case: wrapped_place_changes_loop_counter_converted
// error: can only assign to a variable or a field
function main() {
  const xs = [1, 2, 3];
  for (let i = 0; i < xs.length; i++) {
    (i as i64) += 1;
  }
}
// case: wrapped_place_changes_loop_counter_stepped
// error: can only assign to a variable or a field
function main() {
  const xs = [1, 2, 3];
  for (let i = 0; i < xs.length; (i as i64)++) console.log(xs[i]);
}
// case: wrapped_place_changes_loop_counter_set
// error: can only assign to a variable or a field
function main() {
  const xs = [1, 2, 3];
  for (let i = 0; i < xs.length; i++) {
    (<i64>i) = 5;
  }
}
// case: wrapped_place_changes_loop_counter_as_itself
// expect: 1
// expect: 3
function main() {
  const xs = [1, 2, 3];
  for (let i = 0; i < xs.length; i++) {
    (i as usize)! += 1;
    console.log(i);
  }
}
