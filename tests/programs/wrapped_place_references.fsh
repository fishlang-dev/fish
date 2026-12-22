// case: elements_through_a_satisfies_kept
// expect: 6 b5
// expect: 7 c5
// expect: 21 b20
// expect: 22 c20
// A wrapper that converts nothing gives the place it wraps, so a reference through it points there.
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
function main() {
  const hs: O[] = [mk(5), mk(20)];
  let keep: Ref<N>[] = [];
  for (const h of hs)
    for (let i: usize = 1; i < 3; i++) keep.push((h.arr! satisfies FA)[i]);
  for (const n of keep) show(n);
}
// case: elements_through_an_as_kept_with_no_union
// expect: 6 b5
// expect: 21 b20
// expect: 6 b5
// expect: 21 b20
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type S = { arr: FA };
function main() {
  const hs: S[] = [{ arr: mk(5).arr! }, { arr: mk(20).arr! }];
  let keep: Ref<N>[] = [];
  for (const h of hs) keep.push((h.arr as FA)[1]);
  for (const h of hs) keep.push((h.arr satisfies FA)[1]);
  for (const n of keep) show(n);
}
// case: element_through_an_as_in_a_moved_generator
// expect: 0
// expect: 6
// expect: 6 b5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
function* go(k: i64): Generator<i64> {
  const o = mk(k);
  const x: Ref<N> = ((o as O).arr! as FA)[1];
  yield 0;
  yield x.v;
  show(x);
}
function main() {
  let g = go(5);
  const first = g.next();
  if (first.done === false) console.log(first.value);
  let gs = [g];
  for (let i = 0; i < 40; i++) gs.push(go(9));
  let h = gs.shift()!;
  for (const v of h) console.log(v);
}
// case: element_through_a_satisfies_across_an_await
// expect: 6 b5
// expect: 7 c5
// expect: 21 b20
// expect: 22 c20
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
async function tick(): Promise<void> {
  await sleep(1);
}
async function go(k: i64): Promise<void> {
  const o = mk(k);
  const x: Ref<N> = (o.arr! satisfies FA)[1];
  const y: Ref<N> = (o.arr satisfies FA | undefined)![2];
  await tick();
  show(x);
  show(y);
}
async function main() {
  await Promise.all([go(5), go(20)]);
}
// case: fields_through_wrappers_kept
// expect: 5 a
// expect: 20 a
// expect: 5 a
// expect: 20 a
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type S = { n: N };
function main() {
  const hs: S[] = [{ n: { v: 5, name: "a" } }, { n: { v: 20, name: "a" } }];
  let keep: Ref<N>[] = [];
  for (const h of hs) keep.push(h.n satisfies N);
  for (const h of hs) keep.push(h.n as N);
  for (const n of keep) show(n);
}
// case: match_names_through_a_satisfies_kept
// expect: 5 m5
// expect: 6 m6
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type V = { kind: "a"; n: N } | { kind: "b"; k: i64 };
type H = { v: V };
function make(k: i64): H {
  return { v: { kind: "a", n: { v: k, name: `m${k}` } } };
}
function main() {
  const hs = [make(5), make(6)];
  let keep: Ref<N>[] = [];
  for (const h of hs)
    match (h.v satisfies V) {
      case { kind: "a", n } => {
        keep.push(n);
      },
      case _ => {},
    };
  for (const n of keep) show(n);
}
// case: loop_over_an_unwrapped_field_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
// The loop runs over the array in its union's payload, not over a copy it owns.
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
function main() {
  const o = mk(5);
  let keep: Ref<N>[] = [];
  for (const n of o.arr!) keep.push(n);
  for (const n of keep) show(n);
}
// case: loop_over_a_narrowing_as_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type U = { u: FA | string };
function main() {
  const o: U = { u: mk(5).arr! };
  let keep: Ref<N>[] = [];
  for (const n of o.u as FA) keep.push(n);
  for (const n of keep) show(n);
}
// case: loop_over_an_unwrapped_local_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
function main() {
  const a: FA | undefined = mk(5).arr;
  let keep: Ref<N>[] = [];
  for (const n of a!) keep.push(n);
  for (const n of keep) show(n);
}
// case: loop_over_a_satisfies_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
function main() {
  const a: FA = mk(5).arr!;
  let keep: Ref<N>[] = [];
  for (const n of a satisfies FA) keep.push(n);
  for (const n of keep) show(n);
}
// case: loop_over_an_unwrap_inside_an_unwrap_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type W = { o: O | undefined };
function main() {
  const ws: W[] = [{ o: mk(5) }];
  let keep: Ref<N>[] = [];
  for (const n of ws[0]!.o!.arr!) keep.push(n);
  for (const n of keep) show(n);
}
// case: loop_over_a_recursive_holder_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type R = { arr: FA | undefined; next: R | undefined };
function main() {
  const r: R = { arr: undefined, next: { arr: mk(5).arr, next: undefined } };
  let keep: Ref<N>[] = [];
  for (const n of r.next!.arr!) keep.push(n);
  for (const n of keep) show(n);
}
// case: loop_over_a_field_every_member_holds_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type A = { arr: FA; z: i64 };
type B = { a0: string; arr: FA };
function pick(k: i64): A | B {
  if (k > 9) return { a0: "x", arr: mk(k).arr! };
  return { arr: mk(k).arr!, z: 1 };
}
function main() {
  const o = pick(5);
  let keep: Ref<N>[] = [];
  for (const n of o.arr) keep.push(n);
  for (const n of keep) show(n);
}
// case: loop_over_an_unwrapped_field_of_this_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
class C {
  arr: FA | undefined;
  constructor() {
    this.arr = mk(5).arr;
  }
  run(): void {
    let keep: Ref<N>[] = [];
    for (const n of this.arr!) keep.push(n);
    for (const n of keep) show(n);
  }
}
function main() {
  new C().run();
}
// case: loop_in_a_generic_function_returns_references
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
function all<T>(o: Ref<{ arr: FixedArray<T, 3> | undefined }>): Ref<T>[] {
  let keep: Ref<T>[] = [];
  for (const n of o.arr!) keep.push(n);
  return keep;
}
function main() {
  const o = { arr: mk(5).arr };
  for (const n of all(o)) show(n);
}
// case: loop_in_a_moved_generator_kept
// expect: 5
// expect: 6
// expect: 7
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
// The frame's pointer to the array moves with the frame the array lies in.
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
function* go(k: i64): Generator<i64> {
  const o = mk(k);
  let keep: Ref<N>[] = [];
  for (const n of o.arr!) {
    keep.push(n);
    yield n.v;
  }
  for (const n of keep) show(n);
}
function main() {
  let g = go(5);
  const first = g.next();
  if (first.done === false) console.log(first.value);
  let gs = [g];
  for (let i = 0; i < 40; i++) gs.push(go(9));
  let h = gs.shift()!;
  for (const v of h) console.log(v);
}
// case: loop_across_awaits_kept
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
async function tick(): Promise<void> {
  await sleep(1);
}
async function main() {
  const o = mk(5);
  let keep: Ref<N>[] = [];
  for (const n of o.arr!) {
    keep.push(n);
    await tick();
  }
  for (const n of keep) show(n);
}
// case: loop_in_an_async_generator_kept
// expect: 5
// expect: 6
// expect: 7
// expect: 5 a5
// expect: 6 b5
// expect: 7 c5
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
async function tick(): Promise<void> {
  await sleep(1);
}
async function* go(): AsyncGenerator<i64> {
  const o = mk(5);
  let keep: Ref<N>[] = [];
  for (const n of o.arr! as FA) {
    keep.push(n);
    await tick();
    yield n.v;
  }
  for (const n of keep) show(n);
}
async function main() {
  for await (const v of go()) console.log(v);
}
// case: loop_over_an_unwrapped_array_with_disposers
// expect: 1
// expect: 2
// expect: end
// expect: drop 1
// expect: drop 2
// Nothing is copied, so a value that may not be can be looped over.
class D {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.id}`);
  }
}
function main() {
  const o: { ds: FixedArray<D, 2> | undefined } = { ds: [new D(1), new D(2)] };
  for (const d of o.ds!) console.log(d.id);
  console.log("end");
}
// case: element_of_a_converted_array_kept_across_a_yield
// error: a reference to the copy this reads out of an Option or a union is used after the 'yield' below
// An `as` that converts makes a value of its own.
type N = { v: i64; name: string };
type FA = FixedArray<N, 3>;
type O = { arr: FA | undefined; k: i64 };
function mk(k: i64): O {
  return {
    arr: [
      { v: k, name: `a${k}` },
      { v: k + 1, name: `b${k}` },
      { v: k + 2, name: `c${k}` },
    ],
    k,
  };
}
function show(n: Ref<N>): void {
  console.log(`${n.v} ${n.name}`);
}
type S = { arr: FA };
function* go(): Generator<i64> {
  const o: S = { arr: mk(5).arr! };
  const x: Ref<N> = (o.arr as FA | undefined)![1];
  yield 0;
  show(x);
}
function main() {
  for (const v of go()) console.log(v);
}
// case: changes_through_wrappers_reach_the_place
// expect: 8
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type H = { j: J };
function inc(j: Mut<J>): void {
  j.v += 1;
}
function main() {
  let o: H = { j: new J(4) };
  inc(o.j satisfies J);
  inc((o as H).j);
  (o.j as J).bump();
  ((o satisfies H).j as J).bump();
  console.log(o.j.v);
}
// case: constant_changed_through_a_satisfies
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
type H = { j: J };
function inc(j: Mut<J>): void {
  j.v += 1;
}
function main() {
  const o: H = { j: new J(4) };
  (o.j satisfies J).bump();
}
// case: constant_lent_mutably_through_a_wrapped_holder
// error: cannot mutably borrow 'o.j' because 'o' is a constant
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type H = { j: J };
function inc(j: Mut<J>): void {
  j.v += 1;
}
function main() {
  const o: H = { j: new J(4) };
  inc((o satisfies H).j);
}
// case: shared_reference_changed_through_an_as
// error: cannot mutably borrow 'h.j' because 'h' is a shared reference
class J {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  bump(this: Mut<this>): void {
    this.v += 1;
  }
}
type H = { j: J };
function inc(j: Mut<J>): void {
  j.v += 1;
}
function f(h: Ref<H>): void {
  inc(h.j as J);
}
function main() {
  f({ j: new J(4) });
}
