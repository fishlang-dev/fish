// case: copy_class_assigned
// expect: 1 2 a
// expect: 9 2 a
@derive(Copy)
class Point {
  x: i64;
  y: i64;
  label: string;
  constructor(x: i64, y: i64, label: string) {
    this.x = x;
    this.y = y;
    this.label = label;
  }
}
function main() {
  let p = new Point(1, 2, "a");
  let q = p;
  q.x = 9;
  console.log(p.x, p.y, p.label);
  console.log(q.x, q.y, q.label);
}

// case: copy_class_passed
// expect: 3
// expect: 3
@derive(Copy)
class Pair {
  a: i64;
  b: i64;
  constructor(a: i64, b: i64) {
    this.a = a;
    this.b = b;
  }
}
function sum(p: Pair): i64 {
  return p.a + p.b;
}
function main() {
  const p = new Pair(1, 2);
  console.log(sum(p));
  console.log(sum(p));
}

// case: copy_class_nested_and_base
// expect: 1 2 3
@derive(Copy)
class Inner {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
@derive(Copy)
class Base {
  a: i64;
  constructor(a: i64) {
    this.a = a;
  }
}
@derive(Copy)
class Outer extends Base {
  inner: Inner;
  t: [i64, boolean];
  constructor(a: i64, inner: Inner) {
    super(a);
    this.inner = inner;
    this.t = [3, true];
  }
}
function main() {
  const o = new Outer(1, new Inner(2));
  const kept = [o, o];
  console.log(kept[0]!.a, o.inner.v, kept[1]!.t[0]);
}

// case: copy_generic_instance
// expect: 5 5
// expect: x
@derive(Copy)
class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
}
function main() {
  const b = new Box<i64>(5);
  const c = b;
  console.log(b.value, c.value);
  const xs = new Box<string[]>(["x"]);
  const ys = xs;
  console.log(ys.value[0]!);
}

// case: copy_generic_instance_moves
// error: 'xs' was moved
@derive(Copy)
class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
}
function main() {
  const xs = new Box<string[]>(["x"]);
  const ys = xs;
  console.log(xs.value.length, ys.value.length);
}

// case: copy_not_derived_moves
// error: 'p.x' can't be used here because 'p' was moved
class P {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
function main() {
  const p = new P(1);
  const q = p;
  console.log(p.x, q.x);
}

// case: copy_field_moves
// error: 'derive(Copy)' can't copy field 'items' of type 'i64[]'
@derive(Copy)
class Bag {
  n: i64;
  items: i64[];
  constructor() {
    this.n = 0;
    this.items = [];
  }
}
function main() {
  console.log(new Bag().n);
}

// case: copy_field_class_moves
// error: 'derive(Copy)' can't copy field 'inner' of type 'Inner'
class Inner {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
@derive(Copy)
class Outer {
  inner: Inner;
  constructor() {
    this.inner = new Inner(1);
  }
}
function main() {
  console.log(new Outer().inner.v);
}

// case: copy_base_moves
// error: 'derive(Copy)' needs the base class to copy, and 'Base' doesn't
class Base {
  a: i64;
  constructor(a: i64) {
    this.a = a;
  }
}
@derive(Copy)
class Child extends Base {
  constructor() {
    super(1);
  }
}
function main() {
  console.log(new Child().a);
}

// case: copy_disposer_refused
// error: a class deriving 'Copy' can't have a '[Symbol.dispose]' method
@derive(Copy)
class Handle {
  fd: i64;
  constructor(fd: i64) {
    this.fd = fd;
  }
  [Symbol.dispose]() {
    console.log("closed");
  }
}
function main() {
  console.log(new Handle(1).fd);
}

// case: copy_enum_refused
// error: 'derive(Copy)' applies to a class
@derive(Copy)
enum Color {
  Red,
  Green,
}
function main() {
  console.log(Color.Red === Color.Green);
}

// case: copy_own_method_leaves_place
// expect: 2v1! 1 v1
// expect: 6v5! 5 v5 6v5! 5v5 8v7! v7
// expect: 11v10! v10 11v10! v10
// expect: 21v20! v20
// expect: 21v20! v20
// expect: 3v2! v2 2v1! v1
// expect: 2v1! v1
// expect: 2v1! v1
// expect: 3v2! v2
// expect: 4v3! 4v3! v3
// expect: 31v30! v30
// expect: 3 1 9v8!
// expect: 2v1! v1 2v1! v1
// expect: 2v1! 1
// A method taking `this: Own<this>` works on a copy of an object whose class copies, as a parameter
// does, so the place it is called on keeps its value.
@derive(Copy)
class V {
  n: i64;
  s: string;
  constructor(n: i64) {
    this.n = n;
    this.s = `v${n}`;
  }
  spent(this: Own<this>): string {
    this.n += 1;
    this.s += "!";
    return `${this.n}${this.s}`;
  }
  next(this: Own<this>): V {
    this.n += 1;
    return this;
  }
}
interface Spends {
  spent(this: Own<this>): string;
}
class Holder {
  v: V = new V(10);
  kept: V | null = new V(20);
  get shown(): V {
    return this.v;
  }
}
const top = new V(7);
function given(v: V): string {
  return `${v.spent()} ${v.n}${v.s}`;
}
function generic<T extends Spends>(x: T): string {
  return x.spent();
}
function first(xs: Ref<V[]>): Ref<V> | null {
  return xs.length > 0 ? xs[0]! : null;
}
function main() {
  let v = new V(1);
  console.log(v.spent(), v.n, v.s);
  const c = new V(5);
  console.log(c.spent(), c.n, c.s, given(c), top.spent(), top.s);
  const h = new Holder();
  console.log(h.v.spent(), h.v.s, h.shown.spent(), h.shown.s);
  if (h.kept !== null) console.log(h.kept.spent(), h.kept.s);
  console.log(h.kept?.spent(), h.kept?.s);
  const xs = [new V(1), new V(2)];
  console.log(xs[1]!.spent(), xs[1]!.s, xs.at(0)?.spent(), xs[0]!.s);
  console.log(first(xs)?.spent(), xs[0]!.s);
  for (const x of xs) console.log(x.spent(), x.s);
  const m = new Map<string, V>([["a", new V(3)]]);
  console.log(m.get("a")?.spent(), m.get("a")!.spent(), m.get("a")?.s);
  let u: V | string = xs.length > 1 ? new V(30) : "none";
  if (typeof u !== "string") console.log(u.spent(), u.s);
  console.log(v.next().next().n, v.n, new V(8).spent());
  const call = () => `${v.spent()} ${v.s}`;
  console.log(call(), generic(v), v.s);
  const d: Dyn<Spends> = v;
  console.log(d.spent(), v.n);
}

// case: copy_own_method_bases_and_errors
// expect: b a1
// expect: 2v1! 1 v1 t1
// expect: 2v1! 1v1 t1? 1 v1 t1
// expect: 4v1! 3
// expect: v1! 3 v1
@derive(Copy)
class V {
  n: i64;
  s: string;
  constructor(n: i64) {
    this.n = n;
    this.s = `v${n}`;
  }
  spent(this: Own<this>, by: i64): string throws Error {
    this.n += by;
    this.s += "!";
    if (this.n > 5) throw new Error(this.s);
    return `${this.n}${this.s}`;
  }
}
@derive(Copy)
class W extends V {
  t: string;
  constructor(n: i64) {
    super(n);
    this.t = `t${n}`;
  }
  own(this: Own<this>): string throws Error {
    const base = super.spent(1);
    this.t += "?";
    return `${base} ${this.n}${this.s} ${this.t}`;
  }
}
@derive(Copy)
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  put(this: Own<this>, v: T): T {
    this.v = v;
    return this.v;
  }
}
function main() {
  const w = new W(1);
  let v = new V(1);
  const b = new Box<string>(`a${v.n}`);
  console.log(b.put("b"), b.v);
  try {
    console.log(w.spent(1), w.n, w.s, w.t);
    console.log(w.own(), w.n, w.s, w.t);
    console.log(v.spent((v.n = 3)), v.n);
    console.log(v.spent(9));
  } catch (e) {
    console.log(e.message, v.n, v.s);
  }
}

// case: copy_own_method_async_and_generator
// expect: 1 2v1! 1 v1
// expect: 2v1! 2v1! 1 2,3 1
@derive(Copy)
class V {
  n: i64;
  s: string;
  constructor(n: i64) {
    this.n = n;
    this.s = `v${n}`;
  }
  async later(this: Own<this>): Promise<string> {
    this.n += 1;
    await sleep(1);
    this.s += "!";
    return `${this.n}${this.s}`;
  }
  *steps(this: Own<this>): Generator<i64> {
    this.n += 1;
    yield this.n;
    this.n += 1;
    yield this.n;
  }
}
async function main(): Promise<void> {
  const v = new V(1);
  const started = v.later();
  console.log(v.n, await started, v.n, v.s);
  const [a, b] = await Promise.all([v.later(), v.later()]);
  console.log(a, b, v.n, [...v.steps()].join(), v.n);
}

// case: copy_own_method_comptime
// expect: 6 5 605 2 1
// expect: 6 5 605 2 1
// Run while compiling, it works on a copy too.
@derive(Copy)
class Base {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
  spent(this: Own<this>): i64 {
    this.n += 1;
    return this.n;
  }
}
@derive(Copy)
class Sub extends Base {
  constructor(n: i64) {
    super(n);
  }
  own(this: Own<this>): i64 {
    const base = super.spent();
    return base * 100 + this.n;
  }
}
function run(): string {
  const c = new Sub(5);
  const xs = [new Base(1)];
  return `${c.spent()} ${c.n} ${c.own()} ${xs[0]!.spent()} ${xs[0]!.n}`;
}
const early = comptime run();
function main() {
  console.log(early);
  console.log(run());
}

// case: copy_own_method_optional_generator
// expect: a
// expect: a!
// expect: none
// expect: a!
// expect: 1 a
// An `Own<this>` generator called through `?.` runs over a copy, as does an `Own<this>` method
// called on a constant Map's entry.
@derive(Copy)
class Name {
  s: string;
  constructor(s: string) {
    this.s = s;
  }
  *each(this: Own<this>): Generator<string> {
    yield this.s;
    this.s += "!";
    yield this.s;
  }
  loud(this: Own<this>): string {
    this.s += "!";
    return this.s;
  }
}
function named(k: i64): Name | null {
  return k > 9 ? null : new Name("a");
}
function show(v: Name | null): void {
  const all = v?.each();
  if (all === undefined) {
    console.log("none");
    return;
  }
  for (const s of all) console.log(s);
}
function main(): void {
  const k = process.argv.length as i64;
  show(named(k));
  show(named(k + 9));
  const m = new Map<string, Name>([["x", new Name("a")]]);
  console.log(m.get("x")!.loud());
  m.get("x")!.loud();
  console.log(`${m.size} ${m.get("x")!.s}`);
}
