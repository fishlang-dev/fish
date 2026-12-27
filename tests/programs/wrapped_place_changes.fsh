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
// case: wrapped_assignments_choices_and_new_values_lent
class Count {
  seen: i64[] = [];
  constructor(public v: i64) {}
  add(this: Mut<this>, k: i64): void {
    this.v += k;
    this.seen.push(k);
  }
}
type Held = { list: i64[]; text: string; count: Count };

function push(xs: Mut<i64[]>, k: i64): void {
  xs.push(k);
}
function append(s: Mut<string>, k: i64): void {
  s += `+${k}`;
}
function add(n: Mut<i64>, k: i64): void {
  n += k;
}
function bump(c: Mut<Count>, k: i64): void {
  c.add(k);
}
function put(m: Mut<Map<string, i64>>, k: i64): void {
  m.set("put", k);
}
function grow(n: Mut<bigint>, k: i64): void {
  n += BigInt(k);
}
function itself(h: Mut<Held>): Mut<Held> {
  return h;
}

// Each change reaches the place an assignment, a choice, a field or an element names.
function places(k: i64): void {
  let xs: i64[] = [];
  push((xs = [1, 2]) satisfies i64[], k);
  push((xs = xs.slice(0)) satisfies i64[] as i64[], k);
  push(((xs = xs.slice(0)) as i64[])!, k);
  let ys: i64[] = [];
  push((k > 0 ? (ys = [1]) : xs) satisfies i64[], k);
  console.log(xs.length, ys.length);
  let s = "a";
  append((s = "b") satisfies string, k);
  append((s += "c") as string, k);
  let n: i64 = 1;
  add((n = 5) satisfies i64, k);
  add((n += 5) as i64, k);
  console.log(s, n);
  let c = new Count(1);
  bump((c = new Count(30)) satisfies Count, k);
  ((c = new Count(c.v)) satisfies Count).add(k);
  let cs = [new Count(1), new Count(2)];
  let i: usize = 0;
  bump((cs[i++] = new Count(40)) satisfies Count, k);
  console.log(c.v, c.seen.length, cs[0].v, cs[0].seen.length, i);
  let h: Held = { list: [], text: "t", count: new Count(1) };
  push((h.list = [7]) satisfies i64[], k);
  push(itself(h).list satisfies i64[], k);
  append(itself(h).text! satisfies string, k);
  bump(itself(h).count as Count, k);
  console.log(h.list.length, h.text, h.count.v);
}

// A value made for the call is changed where it is held, and dropped once.
function made(k: i64): void {
  push([1, 2]!, k);
  push([1, 2]! satisfies i64[], k);
  push(([1, 2] as i64[])!, k);
  append(`a${k}`!, k);
  append(`a${k}`! satisfies string, k);
  bump(new Count(1)!, k);
  bump((new Count(1) satisfies Count)!, k);
  put(new Map<string, i64>([["a", 1]])!, k);
  put(new Map<string, i64>([["a", 1]])! satisfies Map<string, i64>, k);
  new Count(1)!.add(k);
  grow((BigInt(k) + 100000000000000000000n) as bigint, k);
  let big = 1n;
  grow((big = 100000000000000000000n + BigInt(k)) as bigint, k);
  console.log("made", big);
}

function main(): void {
  const k: i64 = process.argv.length > 90 ? 2 : 1;
  places(k);
  made(k);
}
// expect: 5 2
// expect: b+1c+1 12
// expect: 32 1 41 1 1
// expect: 3 t+1 2
// expect: made 100000000000000000002n
// case: wrapped_assignment_lent_twice_refuses
function both(a: Mut<i64[]>, b: Ref<i64[]>): void {
  a.push(b.length as i64);
}
function main(): void {
  let xs: i64[] = [1];
  both((xs = [1, 2]) satisfies i64[], xs);
}
// error: cannot use 'xs' while 'xs' is lent mutably to 'both' for this call
// case: compound_assignment_under_a_bang_lent_twice_refuses
function both(a: Mut<i64>, b: Ref<i64>): void {
  a += b;
}
function main(): void {
  let n: i64 = 1;
  both((n += 1)!, n);
}
// error: cannot use 'n' while 'n' is lent mutably to 'both' for this call
// case: temporary_kept_through_an_unsafe_refuses
function main(): void {
  const xs: Mut<i64[]> = unsafe { [1, 2] };
  xs.push(3);
}
// error: 'xs' would keep borrowing this temporary
// case: choice_under_a_bang_bound_to_a_reference
type O = { n: i64; s: string };
class D {
  constructor(public n: i64) {}
  [Symbol.dispose](): void {
    console.log("drop", this.n);
  }
}
function mk(n: i64): O {
  return { n, s: `m${n}` };
}
function read(d: Ref<D>): void {
  console.log("read", d.n);
}
function run(k: i64): void {
  let x = mk(1);
  let y = mk(2);
  const z: Ref<O> = (k > 0 ? x : y)!;
  console.log(z.n, z.s);
  const w: Ref<O> = ((k > 9 ? x : (y = mk(3)))! satisfies O)!;
  console.log(w.n, w.s);
  const m: Mut<O> = (k > 9 ? x : y)!;
  m.s += "!";
  console.log(y.s);
  let d = new D(1);
  read((k > 9 ? d : (d = new D(2)))!);
  console.log("end", d.n);
}
function main(): void {
  run(process.argv.length as i64);
}
// expect: 1 m1
// expect: 3 m3
// expect: m3!
// expect: drop 1
// expect: read 2
// expect: end 2
// expect: drop 2
// case: choice_of_a_reference_or_nothing_returned
type Item = { name: string };
class Items {
  items: Item[] = [{ name: "first item" }, { name: "second item" }];
  at(i: usize): Ref<Item> {
    return this.items[i];
  }
}
function find<A extends Lifetime>(
  xs: Ref<Items, A>,
  i: usize | undefined,
): Ref<Item, A> | undefined {
  return i !== undefined ? xs.at(i) : undefined;
}
function main(): void {
  const xs = new Items();
  console.log(find(xs, 1)?.name, find(xs, undefined) === undefined);
}
// expect: second item true
// case: made_choice_under_a_bang_kept_refuses
type O = { n: i64; s: string };
function mk(n: i64): O {
  return { n, s: `m${n}` };
}
function run(k: i64): void {
  let x = mk(1);
  const z: Ref<O> = (k > 0 ? mk(2) : x)!;
  console.log(z.n, z.s);
}
function main(): void {
  run(process.argv.length as i64);
}
// error: 'z' would keep borrowing this temporary
// case: assigned_disposable_handed_on
class D {
  constructor(public n: i64) {}
  [Symbol.dispose](): void {
    console.log("drop", this.n);
  }
}
type H = { l: i64[]; d: D };
function own(d: D): void {
  console.log("own", d.n);
}
function maybe(d: D | null): void {
  console.log("maybe", d === null);
}
function mkh(n: i64): H {
  return { l: [n], d: new D(n) };
}
function run(k: i64): void {
  let x = new D(1);
  own((x = new D(2)));
  x = new D(3);
  maybe((x = new D(4)));
  let y = new D(5);
  y = x = new D(6);
  own(k > 9 ? y : (x = new D(7)));
  let o: D | null = null;
  own((o = new D(10))!);
  maybe((o = new D(11)) as D);
  const n: D | null = mkh(8).d as D;
  maybe(mkh(9).d satisfies D);
  console.log(n === null);
}
function main(): void {
  run(process.argv.length as i64);
}
// expect: drop 1
// expect: own 2
// expect: drop 2
// expect: drop 3
// expect: maybe false
// expect: drop 4
// expect: drop 5
// expect: own 7
// expect: drop 7
// expect: own 10
// expect: drop 10
// expect: maybe false
// expect: drop 11
// expect: maybe false
// expect: drop 9
// expect: false
// expect: drop 8
// expect: drop 6
// case: assigned_disposable_converted_to_fewer_fields_refuses
class D {
  [Symbol.dispose](): void {}
}
function main(): void {
  let x = { d: new D(), s: "a" };
  const y: { d: D } = (x = { d: new D(), s: "b" });
}
// error: assign first, then hand over the variable
// case: assigned_disposable_used_after_it_is_handed_on_refuses
class D {
  constructor(public n: i64) {}
  [Symbol.dispose](): void {}
}
function own(d: D): void {}
function main(): void {
  let x = new D(1);
  own((x = new D(2)));
  console.log(x.n);
}
// error: 'x'
// case: new_value_lent_as_a_wider_type_is_replaced
class D {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log("drop", this.name);
  }
}
function swap(d: Mut<D | null>, k: i64): void {
  d = new D(`new ${k}`);
}
function clear(d: Mut<D | null>): void {
  d = null;
}
function list(l: Mut<string[] | null>, k: i64): void {
  l = [`text number ${k}`];
}
function text(s: Mut<string | i64>, k: i64): void {
  s = `text number ${k}`;
}
function run(k: i64): void {
  swap(new D(`old ${k}`), k);
  swap(new D(`old ${k + 1}`)!, k);
  clear(new D(`old ${k + 2}`));
  list([`text number ${k}`], k);
  text(`text number ${k}`, k);
  text("text", k);
  swap(null, k);
  grow(7n, k);
}
function grow(n: Mut<bigint>, k: i64): void {
  n += 100000000000000000000n + BigInt(k);
}
function main(): void {
  run(process.argv.length > 90 ? 2 : 1);
}
// expect: drop old 1
// expect: drop new 1
// expect: drop old 2
// expect: drop new 1
// expect: drop old 3
// expect: drop new 1
// case: literal_bound_to_a_mutable_reference_refuses
function main(): void {
  const s: Mut<string> = "text";
  s += "!";
  console.log(s);
}
// error: 's' would keep borrowing this temporary
// case: assignment_lent_as_a_wider_type_refuses
class C {
  constructor(public n: i64) {}
}
function change(c: Mut<C | null>): void {
  c = null;
}
function main(): void {
  let o: C | null = new C(1);
  change((o = new C(5))!);
  console.log(o === null);
}
// error: only a place holding exactly 'null | C' can be lent mutably
// case: part_of_a_new_value_lent_as_a_wider_type_refuses
type H = { list: string[] };
function mkh(k: i64): H {
  return { list: [`text number ${k}`] };
}
function change(l: Mut<string[] | null>, k: i64): void {
  l = [`text number ${k}`];
}
function main(): void {
  change(mkh(1).list, 2);
}
// error: only a place holding exactly 'null | string[]' can be lent mutably
// case: sort_through_an_unsafe_refuses
function main(): void {
  let l: i64[] = [3, 1, 2];
  (unsafe { l }).sort((a, b) => a - b);
  console.log(l);
}
// error: cannot call 'sort' on this through an 'as', a 'satisfies' or an 'unsafe'
// case: sort_of_an_assignment_refuses
function main(): void {
  let l: i64[] = [];
  (l = [3, 1, 2]).sort((a, b) => a - b);
  console.log(l);
}
// error: 'sort' changes its array, so call it on a variable or a field
// case: match_and_choices_of_new_values_lent
class D {
  seen: string[] = [];
  constructor(public n: i64) {}
  add(this: Mut<this>, k: i64): void {
    this.n += k;
    this.seen.push(`seen ${k}`);
  }
  [Symbol.dispose](): void {
    console.log("drop", this.n, this.seen.length);
  }
}
type H = { l: string[]; d: D };
type Percent = i64 & Range<1, 100>;
function mkh(k: i64): H {
  return { l: [`text number ${k}`], d: new D(k) };
}
function maybe(k: i64): string[] | null {
  return k > 0 ? [`maybe number ${k}`] : null;
}
function push(l: Mut<string[]>, k: i64): void {
  l.push(`pushed ${k}`);
  console.log(l);
}
function change(l: Mut<string[] | null>, k: i64): void {
  l = [`changed ${k}`];
}
function bump(d: Mut<D>, k: i64): void {
  d.add(k);
}
function show(p: Mut<Percent>): void {
  p = 7 as Percent;
}
function run(k: i64): void {
  push(match (k) { case 90 => ["q"], case _ => mkh(1).l }, k);
  push(match (mkh(2)) { case { l } => l }, k);
  push(match (k) { case 1 => { let l = mkh(3).l; return l; }, case _ => mkh(0).l }, k);
  push((k > 0 ? mkh(4).l : ["q"])!, k);
  push(maybe(0) ?? mkh(5).l, k);
  change(match (k) { case 90 => ["q"], case _ => mkh(6).l }, k);
  bump(match (k) { case 1 => mkh(10).d, case _ => new D(20) }, k);
  bump((k > 90 ? new D(20) : mkh(11).d) satisfies D, k);
  show((k + 4) as Percent);
}
function main(): void {
  run(process.argv.length > 90 ? 2 : 1);
}
// expect: drop 1 0
// expect: [ 'text number 1', 'pushed 1' ]
// expect: drop 2 0
// expect: [ 'text number 2', 'pushed 1' ]
// expect: drop 3 0
// expect: [ 'text number 3', 'pushed 1' ]
// expect: [ 'text number 4', 'pushed 1' ]
// expect: drop 4 0
// expect: drop 5 0
// expect: [ 'text number 5', 'pushed 1' ]
// expect: drop 6 0
// expect: drop 11 1
// expect: drop 12 1
// case: match_giving_an_assignment_lent_refuses
function push(l: Mut<string[]>, k: i64): void {
  l.push(`pushed ${k}`);
}
function run(k: i64): void {
  let l: string[] = [];
  push(match (k) { case 1 => (l = ["b"]), case _ => ["c"] }, k);
  console.log(l);
}
function main(): void {
  run(process.argv.length as i64);
}
// error: can't lend this mutably where it stands
// case: checked_refinement_lent_refuses
type Percent = i64 & Range<1, 100>;
function show(p: Mut<Percent>): void {
  console.log("percent", p);
}
function main(): void {
  let m: i64 = 500 * (process.argv.length as i64);
  show(m as Percent);
}
// error: can't lend this mutably where it stands
// case: checked_length_lent_refuses
type Name = string & MinLength<3>;
function show(p: Mut<Name>): void {
  console.log("name", p);
}
function main(): void {
  let m = process.argv.length > 90 ? "abcd" : "a";
  show(m as Name);
}
// error: can't lend this mutably where it stands
// case: refinement_of_a_new_value_lent_is_checked
type Percent = i64 & Range<1, 100>;
type H = { n: i64 };
function mkh(n: i64): H {
  return { n };
}
function show(p: Mut<Percent>): void {
  console.log("percent", p);
}
function main(): void {
  show(mkh(50).n as Percent);
  show(mkh(500).n as Percent);
}
// expect: percent 50
// panic: 'as i64 & Range<1, 100>' failed
// case: cast_to_fewer_fields_lent_refuses
function add(d: Mut<{ a: string }>): void {
  d.a += "!";
}
function main(): void {
  let p = { a: "x", b: "y" };
  add(p as { a: string });
  console.log(p.a);
}
// error: can't lend this mutably where it stands
// case: cast_to_fewer_fields_bound_to_a_mutable_reference_refuses
function main(): void {
  let p = { a: "x", b: "y" };
  const r: Mut<{ a: string }> = p as { a: string };
  r.a = "new";
  console.log(p.a);
}
// error: can't lend this mutably where it stands
// case: top_level_constant_lent_mutably_refuses
const GS: string = "global";
function add(d: Mut<string>): void {
  d += "!";
}
function main(): void {
  add(GS);
  console.log(GS);
}
// error: can't lend this mutably where it stands
// case: new_value_in_an_unsafe_bound_to_a_reference_refuses
function mk(): string[] {
  return ["a"];
}
function main(): void {
  const r: Ref<string[]> = unsafe { mk() };
  console.log(r);
}
// error: 'r' would keep borrowing this temporary
// case: choice_of_an_element_under_a_bang_awaited_refuses
// error: the awaited Promise would keep borrowing this temporary
type Q = { l: string[] };
function mk(n: i64): Q {
  return { l: [`l${n}`] };
}
function mks(n: i64): Q[] {
  return [{ l: [`l${n}`] }, { l: [`l${n + 1}`] }];
}
async function add(d: Mut<Q>): Promise<void> {
  await yieldNow();
  d.l.push("z");
}
async function main(): Promise<void> {
  const k = process.argv.length;
  await add((k > 0 ? mks(26)[0] : mk(34))!);
}
// case: choice_of_an_element_in_a_satisfies_awaited_refuses
// error: the awaited Promise would keep borrowing this temporary
type Q = { l: string[] };
function mks(n: i64): Q[] {
  return [{ l: [`l${n}`] }, { l: [`l${n + 1}`] }];
}
async function show(d: Ref<Q>): Promise<void> {
  await yieldNow();
  console.log(d.l);
}
async function main(): Promise<void> {
  const k = process.argv.length;
  await show((k > 0 ? mks(26)[0] : mks(28)[1]) satisfies Q);
}
// case: element_in_an_unsafe_awaited_refuses
// error: the awaited Promise would keep borrowing this temporary
type Q = { l: string[] };
function mks(n: i64): Q[] {
  return [{ l: [`l${n}`] }, { l: [`l${n + 1}`] }];
}
async function show(d: Ref<Q>): Promise<void> {
  await yieldNow();
  console.log(d.l);
}
async function main(): Promise<void> {
  await Promise.all([show(unsafe { mks(26)[0] }), show(unsafe { mks(28)[0] })]);
}
// case: choice_of_variables_under_wrappers_awaited
// expect: [ 'a', 'z', 'z', 'z' ] [ 'b' ]
type Q = { l: string[] };
async function add(d: Mut<Q>): Promise<void> {
  await yieldNow();
  d.l.push("z");
}
async function main(): Promise<void> {
  const k = process.argv.length;
  let a: Q = { l: ["a"] };
  let b: Q = { l: ["b"] };
  await add((k > 0 ? a : b)!);
  await add((k > 0 ? a : b) satisfies Q);
  await add(unsafe { k > 0 ? a : b });
  console.log(a.l, b.l);
}
// case: element_in_an_unsafe_lent_to_a_disposable
// expect: [ 'l3' ]
// expect: drop
type Q = { l: string[] };
class V<A extends Lifetime> {
  constructor(public r: Mut<Q, A>) {}
  show(): void {
    console.log(this.r.l);
  }
  [Symbol.dispose](): void {
    console.log("drop");
  }
}
function mks(n: i64): Q[] {
  return [{ l: [`l${n}`] }];
}
function main(): void {
  new V(unsafe { mks(3)[0] }).show();
}
// case: match_blocks_returning_variables_lent_refuses
// error: can't lend this mutably through a 'match', which would lend a copy; lend it in each branch
function push(d: Mut<string[]>): void {
  d.push("p");
}
function main(): void {
  const k = process.argv.length;
  let a = ["a"];
  let b = ["b"];
  push(
    match (k) {
      case 90 => {
        return a;
      },
      case _ => {
        return b;
      },
    },
  );
  console.log(a, b);
}
// case: match_blocks_returning_what_they_make_lent
// expect: [ 'c', 'p' ]
// expect: [ 'outer' ]
function push(d: Mut<string[]>): void {
  d.push("p");
  console.log(d);
}
function main(): void {
  const k = process.argv.length;
  let a = ["outer"];
  push(
    match (k) {
      case 90 => {
        return ["b"];
      },
      case _ => {
        let a = ["c"];
        return a;
      },
    },
  );
  console.log(a);
}
// case: match_blocks_returning_variables_sorted_refuses
// error: can't call 'sort' through 'match', which would change a copy
function main(): void {
  const k = process.argv.length;
  let a = ["b", "a"];
  (match (k) {
    case 90 => {
      return ["c"];
    },
    case _ => {
      return a;
    },
  }).sort();
  console.log(a);
}
// case: sort_of_a_wrapped_field_a_call_lends_refuses
// error: 'sort' changes its array, so call it on a variable or a field
type H = { f: string[] };
function pick<A extends Lifetime>(d: Mut<H, A>): Mut<H, A> {
  return d;
}
function main(): void {
  let h: H = { f: ["b", "a"] };
  (pick(h).f satisfies string[]).sort();
  console.log(h.f);
}
// case: choice_of_a_variable_and_a_new_value_lent_refuses
// error: give it a name with 'let' first, and lend that, or call in each branch
function push(d: Mut<string[]>): void {
  d.push("p");
}
function main(): void {
  const k = process.argv.length;
  let a = ["a"];
  push(k > 0 ? a : ["b"]);
  console.log(a);
}
// case: number_changed_through_a_checked_refinement_refuses
// error: can't lend this mutably where it stands, as a change to it could be lost; give it a name with 'let' first
type Low = i64 & Range<1, 100>;
function up(x: Mut<Low>): void {
  x = 9 as Low;
}
function main(): void {
  let p: i64 = (process.argv.length as i64) + 40;
  up(p as Low);
  console.log(p);
}
