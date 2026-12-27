// case: optional_fixed_element_kept_across_yield
// expect: 0
// expect: 2
// expect: b
// expect: done
// A `!` on an optional field holding a fixed array reads the array where the field keeps it, so
// a reference to its element points into the generator's frame and not at a copy made for the
// one step.
type N = { v: i64; name: string };
type O = { arr?: FixedArray<N, 2>; k: i64 };
function* go(k: i64): Generator<i64> {
  const o: O = { arr: [{ v: 1, name: "a" }, { v: 2, name: "b" }], k };
  const x: Ref<N> = o.arr![1];
  yield 0;
  yield x.v;
  console.log(x.name);
}
function main() {
  for (const v of go(5)) console.log(v);
  console.log("done");
}
// case: optional_fixed_element_in_a_moved_generator
// expect: 0
// expect: 6
// expect: b
// expect: done
// The reference moves with the frame it points into.
type N = { v: i64; name: string };
type O = { arr: FixedArray<N, 2> | undefined; k: i64 };
function* go(k: i64): Generator<i64> {
  const o: O = { arr: [{ v: k, name: "a" }, { v: k + 1, name: "b" }], k };
  const x: Ref<N> = o.arr![1];
  yield 0;
  yield x.v;
  console.log(x.name);
}
function step<G extends Generator<i64>>(g: Mut<G>): boolean {
  const a = g.next();
  if (a.done === false) {
    console.log(a.value);
    return true;
  }
  console.log("done");
  return false;
}
function main() {
  let g = go(5);
  step(g);
  let hs = [g];
  for (let i = 0; i < 40; i++) hs.push(go(5));
  let h = hs.shift()!;
  while (step(h)) {}
}
// case: union_local_fixed_element_kept_across_yield
// expect: 0
// expect: 6
// expect: 7
// expect: done
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  const arr: FixedArray<N, 2> | undefined =
    k > 0 ? [{ v: k, name: "a" }, { v: k + 1, name: "b" }] : undefined;
  const nums: FixedArray<i64, 3> | null = k > 0 ? [k, k + 1, k + 2] : null;
  const x: Ref<N> = arr![1];
  const n: Ref<i64> = nums![2];
  yield 0;
  yield x.v;
  yield n;
}
function main() {
  for (const v of go(5)) console.log(v);
  console.log("done");
}
// case: optional_row_element_kept_across_yield
// expect: 0
// expect: 6
// expect: b
// expect: done
// An array's element is a place, and so is what a `!` reads out of it.
type N = { v: i64; name: string };
function* go(k: i64): Generator<i64> {
  const grid: (FixedArray<N, 2> | undefined)[] = [
    [{ v: k, name: "a" }, { v: k + 1, name: "b" }],
    undefined,
  ];
  const x: Ref<N> = grid[0]![1];
  yield 0;
  yield x.v;
  console.log(x.name);
}
function smash(n: i64): i64 {
  if (n === 0) return 0;
  const s = `x${n}`;
  return smash(n - 1) + (s.length as i64);
}
function main() {
  let g = go(5);
  while (true) {
    smash(300);
    const a = g.next();
    if (a.done !== false) break;
    console.log(a.value);
  }
  console.log("done");
}
// case: nested_optional_fixed_element_kept_across_yield
// expect: 0
// expect: 7
// expect: 6
// expect: c b
// expect: done
type N = { v: i64; name: string };
type I = { arr?: FixedArray<N, 3>; own: FixedArray<N, 2>; z: i64 };
type O = { inner?: I; k: i64 };
function* go(k: i64): Generator<i64> {
  const o: O = {
    inner: {
      arr: [{ v: k, name: "a" }, { v: k + 1, name: "b" }, { v: k + 2, name: "c" }],
      own: [{ v: k, name: "a" }, { v: k + 1, name: "b" }],
      z: 1,
    },
    k,
  };
  const x: Ref<N> = o.inner!.arr![2];
  const y: Ref<N> = o.inner!.own[1];
  yield 0;
  yield x.v;
  yield y.v;
  console.log(`${x.name} ${y.name}`);
}
function main() {
  for (const v of go(5)) console.log(v);
  console.log("done");
}
// case: this_optional_fixed_element_kept_across_yield
// expect: 0
// expect: 6
// expect: b
// expect: done
type N = { v: i64; name: string };
class H {
  arr?: FixedArray<N, 2>;
  constructor(k: i64) {
    this.arr = [{ v: k, name: "a" }, { v: k + 1, name: "b" }];
  }
  *go(): Generator<i64> {
    const x: Ref<N> = this.arr![1];
    yield 0;
    yield x.v;
    console.log(x.name);
  }
}
function main() {
  const h = new H(5);
  for (const v of h.go()) console.log(v);
  console.log("done");
}
// case: shared_field_fixed_element_kept_across_yield
// expect: 0
// expect: 6
// expect: b
// expect: done
// A field every member of a union holds as one type has one place, whichever member is held.
type N = { v: i64; name: string };
type A = { kind: "a"; arr: FixedArray<N, 2> };
type B = { kind: "b"; arr: FixedArray<N, 2> };
function mk(k: i64): A | B {
  if (k > 3)
    return { kind: "a", arr: [{ v: k, name: "a" }, { v: k + 1, name: "b" }] };
  return { kind: "b", arr: [{ v: k, name: "a" }, { v: k + 1, name: "b" }] };
}
function* go(k: i64): Generator<i64> {
  const u = mk(k);
  const x: Ref<N> = u.arr[1];
  yield 0;
  yield x.v;
  console.log(x.name);
}
function main() {
  for (const v of go(5)) console.log(v);
  console.log("done");
}
// case: unwrapped_element_reads_a_later_change
// expect: 41
// expect: 7
// The reference and the field are one element: a change made through either is read through
// the other.
type N = { v: i64; c: Cell<i64> };
type O = { arr?: FixedArray<N, 2>; k: i64 };
function main() {
  const o: O = {
    arr: [{ v: 1, c: new Cell(0) }, { v: 2, c: new Cell(0) }],
    k: 1,
  };
  const x: Ref<N> = o.arr![1];
  if (o.arr !== undefined) o.arr[1].c.set(41);
  console.log(x.c.get());
  x.c.set(7);
  if (o.arr !== undefined) console.log(o.arr[1].c.get());
}
// case: unwrapped_element_returned
// expect: 6 b
// A function returning a reference to the element returns one into its argument.
type N = { v: i64; name: string };
type O = { arr?: FixedArray<N, 2>; k: i64 };
function pick<A extends Lifetime>(o: Ref<O, A>): Ref<N, A> {
  return o.arr![1];
}
function smash(n: i64): i64 {
  if (n === 0) return 0;
  const s = `x${n}`;
  return smash(n - 1) + (s.length as i64);
}
function main() {
  const o: O = { arr: [{ v: 5, name: "a" }, { v: 6, name: "b" }], k: 1 };
  const x = pick(o);
  smash(200);
  console.log(`${x.v} ${x.name}`);
}
// case: elements_of_each_row_kept
// expect: 2 6
// Each run of the loop reads another row, and every reference kept points into its own row.
type N = { v: i64; name: string };
function row(k: i64): FixedArray<N, 2> | undefined {
  return k > 0 ? [{ v: k, name: "a" }, { v: k + 1, name: "b" }] : undefined;
}
function main() {
  const rows: (FixedArray<N, 2> | undefined)[] = [row(1), row(5)];
  let keep: Ref<N>[] = [];
  for (let i: usize = 0; i < 2; i++) keep.push(rows[i]![1]);
  console.log(`${keep[0]!.v} ${keep[1]!.v}`);
}
// case: copied_array_element_kept_across_yield
// error: a reference to the copy this reads out of an Option or a union is used after the 'yield' below
// A `!` through a reference to an Option reads a copy of what it holds, and the element of a
// copied fixed array is in the copy, which a paused generator doesn't keep.
type N = { v: i64; name: string };
function* go(r: Ref<FixedArray<N, 2> | undefined>): Generator<i64> {
  const x: Ref<N> = r![1];
  yield 0;
  yield x.v;
}
function main() {
  const held: FixedArray<N, 2> | undefined = [
    { v: 5, name: "a" },
    { v: 6, name: "b" },
  ];
  for (const v of go(held)) console.log(v);
}
// case: copied_array_element_returned
// error: can't return a reference to a temporary or a copy
type N = { v: i64; name: string };
type O = { arr: FixedArray<N, 2> | string | undefined; k: i64 };
function pick<A extends Lifetime>(o: Ref<O, A>): Ref<N, A> {
  return (o.arr! as FixedArray<N, 2>)[1];
}
function main() {
  const o: O = { arr: [{ v: 5, name: "a" }, { v: 6, name: "b" }], k: 1 };
  console.log(pick(o).v);
}
// case: copied_array_elements_kept_across_runs
// error: 'keep' would keep a reference to the copy this reads out of an Option or a union while an earlier run's is still used
// Each run copies another row into the one slot the loop's copy has.
type N = { v: i64; name: string };
function row(k: i64): FixedArray<N, 2> | undefined {
  return k > 0 ? [{ v: k, name: "a" }, { v: k + 1, name: "b" }] : undefined;
}
function main() {
  const rows: (FixedArray<N, 2> | undefined)[] = [row(1), row(5)];
  let keep: Ref<N>[] = [];
  for (const q of rows) keep.push(q![1]);
  console.log(`${keep[0]!.v} ${keep[1]!.v}`);
}
// case: index_empties_the_unwrapped_place
// error: cannot mutably lend 'o' while 'o.arr' is lent to the read of 'o.arr![...]' for this call
// The array is found behind the `!` before the index runs, so an index that could empty the field
// is refused.
type N = { v: i64; name: string };
type O = { arr?: FixedArray<N, 2>; k: i64 };
function clear(o: Mut<O>): usize {
  o.arr = undefined;
  return 1;
}
function main() {
  let o: O = {
    arr: [{ v: 5, name: `a${5}` }, { v: 6, name: `b${6}` }],
    k: 1,
  };
  console.log(o.arr![clear(o)].name);
}
