// case: atomic_add_boolean
// error: 'add' needs an integer 'Atomic', not 'Atomic<boolean>'
function main() {
  const a = new Atomic(true);
  a.add(true);
}
// case: atomic_clone
// error: can't clone an 'Atomic', which is changed in place wherever it is shared
function main() {
  const a = new Atomic(1);
  const b = a.clone();
  console.log(b.load());
}
// case: atomic_holder_clone
// error: can't clone a value holding an 'Atomic'
class Counter {
  hits: Atomic<i64> = new Atomic(0);
}

function main() {
  const c = new Counter();
  const d = c.clone();
}
// case: atomic_in_union_field
// error: 'add' works on the 'Atomic' where it lives, so call it on a variable or a field; narrow a union to one member first
type U = { k: "a"; c: Atomic<i64> } | { k: "b"; c: Atomic<i64> };
function main() {
  const u: U = { k: "a", c: new Atomic(1) };
  u.c.add(5);
  console.log(u.c.load());
}
// case: atomic_methods
// expect: 5 5 7 9 9 4
// expect: 4 false 4 true 11
// expect: 250 0 0
// expect: false true true false
// expect: 3
function bump(n: Ref<Atomic<i64>>) {
  n.add(1);
}

class Counter {
  hits: Atomic<i64> = new Atomic(0);
}

function main() {
  const a = new Atomic(5);
  const loaded = a.load();
  const before = a.add(2);
  const added = a.load();
  a.store(9);
  const stored = a.load();
  const swapped = a.exchange(4);
  console.log(loaded, before, added, stored, swapped, a.load());
  const failed = a.compareExchange(5, 10);
  const same = a.load() === 4;
  const won = a.compareExchange(4, 11);
  console.log(failed, !same, won, a.load() === 11, a.load());
  const b: Atomic<u8> = new Atomic(250);
  const old = b.add(6);
  console.log(old, b.load(), b.sub(1));
  const flag = new Atomic(false);
  console.log(flag.exchange(true), flag.load(), flag.compareExchange(true, false), flag.load());
  const c = new Counter();
  bump(c.hits);
  bump(c.hits);
  c.hits.add(1);
  console.log(c.hits.load());
}
// case: atomic_of_string
// error: 'Atomic' holds an integer or a boolean, not 'string'; use a 'Lock' for other values
function main() {
  const a = new Atomic("one");
}
// case: atomic_through_unwrap
// error: 'add' works on the 'Atomic' where it lives, so call it on a variable or a field; narrow the Option
function main() {
  const a: Option<Atomic<i64>> = new Atomic(1);
  a!.add(2);
}
// case: atomic_boolean_through_unwrap
// error: 'store' works on the 'Atomic' where it lives, so call it on a variable or a field; narrow the Option
function main() {
  const b: Option<Atomic<boolean>> = new Atomic(true);
  b!.store(false);
}
// case: lock_through_unwrap
// error: 'update' works on the 'Lock' where it lives, so call it on a variable or a field; narrow the Option
function main() {
  const c: Option<Lock<i64>> = new Lock(1);
  c!.update((v) => { v += 5; });
}
// case: cell_through_unwrap
// error: 'set' works on the 'Cell' where it lives, so call it on a variable or a field; narrow the Option
function main() {
  const d: Option<Cell<i64>> = new Cell(1);
  d!.set(7);
}
// case: atomic_wrong_argument
// error: is not assignable to parameter of type 'i64'
function main() {
  const a = new Atomic(1);
  a.store("two");
}
// case: atomic_max_min_bits
// expect: 5 9 9 2
// expect: 2 200 200 10
// expect: 12 8 14 6
// expect: true false false true
// expect: true true true
function main() {
  const a = new Atomic(5);
  const m = a.max(9);
  const kept = a.max(3);
  const was = a.min(2);
  console.log(m, kept, was, a.load());
  const u: Atomic<u8> = new Atomic(2);
  const before = u.max(200);
  const bigger = u.min(250);
  const lower = u.min(10);
  console.log(before, bigger, lower, u.load());
  const b = new Atomic(12);
  const anded = b.and(10);
  const ored = b.or(6);
  const xored = b.xor(8);
  console.log(anded, ored, xored, b.load());
  const flag = new Atomic(true);
  const andWas = flag.and(false);
  const orWas = flag.or(false);
  const xorWas = flag.xor(true);
  console.log(andWas, orWas, xorWas, flag.load());
  const f = new Atomic(false);
  f.or(true);
  console.log(f.load(), f.xor(false), f.and(false));
}
// case: atomic_max_boolean
// error: 'max' needs an integer 'Atomic', not 'Atomic<boolean>'
function main() {
  const a = new Atomic(true);
  a.max(false);
}
// case: atomic_const_field
// expect: 7 7 9
// A constant's field is changed where it lives, reached directly, through a base class, a nested object, a
// tuple, a fixed array, a method, a getter, a reference and a closure.
class Base {
  based: Atomic<i64> = new Atomic(3);
}
class Part {
  a: Atomic<i64> = new Atomic(3);
}
class Counters extends Base {
  n = 1;
  a: Atomic<i64> = new Atomic(3);
  part: Part = new Part();
  held: { n: i64; a: Atomic<i64> } = { n: 1, a: new Atomic(3) };
  pair: [i64, Atomic<i64>] = [1, new Atomic(3)];
  fixed: FixedArray<Part, 2> = [new Part(), new Part()];

  up() {
    this.a.add(1);
  }

  get own(): Ref<Atomic<i64>> {
    return this.a;
  }
}
// expect: 7 7 7 7
const counters: Counters = new Counters();
function bump(a: Ref<Atomic<i64>>) {
  a.add(2);
}
function main() {
  counters.a.add(2);
  bump(counters.a);
  counters.based.add(4);
  const wide = counters.a.load();
  counters.up();
  const f = () => counters.a.add(1);
  f();
  counters.own.add(0);
  console.log(wide, counters.based.load(), counters.own.load());
  counters.part.a.add(4);
  counters.held.a.add(4);
  counters.pair[1].add(4);
  counters.fixed[1].a.add(4);
  console.log(
    counters.part.a.load(),
    counters.held.a.load(),
    counters.pair[1].load(),
    counters.fixed[1].a.load(),
  );
}
// case: atomic_const_field_startup
// expect: 5 5
// The same for a constant made before main and one made on its first read.
class Made {
  names: string[];
  a: Atomic<i64> = new Atomic(3);

  constructor() {
    this.names = ["a"];
  }
}
const made: Made = new Made();
const later: Lazy<Made> = lazy(() => new Made());
function main() {
  made.a.add(2);
  later.a.add(2);
  console.log(made.a.load(), later.a.load());
}
// case: atomic_const_field_threads
// expect: 3003
class Hits {
  n = 1;
  a: Atomic<i64> = new Atomic(3);
}
const hits: Hits = new Hits();
async function work() {
  for (let i = 0; i < 1000; i++) hits.a.add(1);
}
async function main() {
  const [a, b, c] = [spawn(work()), spawn(work()), spawn(work())];
  await a;
  await b;
  await c;
  console.log(hits.a.load());
}
// case: atomic_getter_field
// expect: 7
class Inner {
  a: Atomic<i64> = new Atomic(3);
}
class Outer {
  i: Inner = new Inner();

  get inner(): Ref<Inner> {
    return this.i;
  }
}
function main() {
  const o = new Outer();
  o.inner.a.add(2);
  o.inner.a.add(2);
  console.log(o.i.a.load());
}
// case: atomic_const_field_copied
// error: 'hits.a' can't be copied, since 'Atomic' changes in place and a change to a copy would be lost; use 'hits.a' where it is, or lend it to a 'Ref<Atomic<i64>>' parameter
class Hits {
  a: Atomic<i64> = new Atomic(3);
}
const hits: Hits = new Hits();
function main() {
  const a = hits.a;
  a.add(2);
}
// case: atomic_const_field_borrowed
// expect: 6 3
// A name may borrow a constant's field, over an await too.
class Hits {
  a: Atomic<i64> = new Atomic(3);
  each: FixedArray<Atomic<i64>, 2> = [new Atomic(3), new Atomic(1)];
}
const hits: Hits = new Hits();
async function up(a: Ref<Atomic<i64>>) {
  await sleep(1);
  a.add(1);
}
async function main() {
  const a: Ref<Atomic<i64>> = hits.a;
  const last: Ref<Atomic<i64>> = hits.each[1];
  await sleep(1);
  a.add(2);
  last.add(2);
  await up(hits.a);
  console.log(hits.a.load(), hits.each[1].load());
}
// case: atomic_call_field_copied
// error: can't be copied, since 'Atomic' changes in place
class Hits {
  a: Atomic<i64> = new Atomic(3);
}
function same(h: Ref<Hits>): Ref<Hits> {
  return h;
}
function main() {
  const h = new Hits();
  const a = same(h).a;
  a.add(2);
}
// case: atomic_getter_field_copied
// error: 'h.inner.a' can't be copied, since 'Atomic' changes in place and a change to a copy would be lost; use 'h.inner.a' where it is, or lend it to a 'Ref<Atomic<i64>>' parameter
class Inner {
  a: Atomic<i64> = new Atomic(0);
}
class Holder {
  i: Inner = new Inner();

  get inner(): Ref<Inner> {
    return this.i;
  }
}
function main() {
  const h = new Holder();
  const a = h.inner.a;
  a.add(1);
}
// case: atomic_getter_field_set
// error: 'h.inner.a' can't be copied, since 'Atomic' changes in place
class Inner {
  a: Atomic<i64> = new Atomic(0);
}
class Holder {
  i: Inner = new Inner();
  kept: Atomic<i64> = new Atomic(9);

  get inner(): Ref<Inner> {
    return this.i;
  }

  set given(x: Atomic<i64>) {
    this.kept = x;
  }
}
function main() {
  let h = new Holder();
  h.given = h.inner.a;
}
// case: atomic_getter_field_lent
// expect: 3
// A getter's field is changed where it lives when it is lent, or taken by a pattern.
class Inner {
  a: Atomic<i64> = new Atomic(0);
}
class Holder {
  i: Inner = new Inner();

  get inner(): Ref<Inner> {
    return this.i;
  }
}
function bump(a: Ref<Atomic<i64>>) {
  a.add(1);
}
function main() {
  const h = new Holder();
  bump(h.inner.a);
  const { a } = h.inner;
  a.add(1);
  h.inner.a.add(1);
  console.log(h.i.a.load());
}
// case: atomic_wider_union
// expect: 3 3
// Lent to a reference to a wider union, a value is changed where it lives.
class Hits {
  a: Atomic<i64> = new Atomic(0);
}
const kept: Hits = new Hits();
function named(x: Ref<Hits | string>) {
  if (typeof x !== "string") x.a.add(1);
}
function maybe(x: Ref<Hits | null>) {
  if (x !== null) x.a.add(1);
}
function main() {
  const own = new Hits();
  named(own);
  named(own);
  maybe(own);
  named(kept);
  maybe(kept);
  maybe(kept);
  console.log(own.a.load(), kept.a.load());
}
