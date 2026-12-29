// case: dispose_declared
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const r = new Res("a");
  console.log(r.name);
}
// expect: a
// expect: dispose a
// case: dispose_read_only_receiver
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose]() { console.log(`dispose ${this.name}`); }
}
function main() {
  const r = new Res("a");
  console.log(r.name);
}
// expect: a
// expect: dispose a
// case: dispose_parameter
class Res {
  [Symbol.dispose](this: Mut<this>, force: boolean): void {}
}
function main() {}
// error: 2:37: error[E0710]: a '[Symbol.dispose]' method takes no parameters
// case: dispose_type_parameter
class Res {
  [Symbol.dispose]<T>(): void {}
}
function main() {}
// error: error[E0710]: a '[Symbol.dispose]' method takes no type parameters
// case: dispose_async
class Res {
  async [Symbol.dispose](): Promise<void> {}
}
function main() {}
// error: error[E0710]: a '[Symbol.dispose]' method can't be async, since a drop doesn't wait
// case: dispose_generator
class Res {
  *[Symbol.dispose](): Generator<i64> { yield 1; }
}
function main() {}
// error: error[E0710]: a '[Symbol.dispose]' method can't be a generator
// case: dispose_throws
class Res {
  [Symbol.dispose](): void throws Error { throw new Error("no"); }
}
function main() {}
// error: error[E0710]: a '[Symbol.dispose]' method can't throw, since a drop has nowhere to send an error; handle it inside
// case: dispose_static
class Res {
  static [Symbol.dispose](): void {}
}
function main() {}
// error: error[E0710]: a '[Symbol.dispose]' method can't be static, since it disposes one instance
// case: dispose_own_receiver
class Res {
  [Symbol.dispose](this: Own<this>): void {}
}
function main() {}
// error: 2:20: error[E0710]: a '[Symbol.dispose]' method borrows the instance being dropped, so it can't take 'this: Own<this>'
// case: dispose_returns_a_value
class Res {
  [Symbol.dispose](): i64 { return 1; }
}
function main() {}
// error: error[E0710]: a '[Symbol.dispose]' method returns nothing; write it as '[Symbol.dispose](this: Mut<this>): void { ... }'
// case: dispose_unwritten_return
class Res {
  [Symbol.dispose]() { return 1; }
}
function main() {}
// error: 2:31: error[E0101]: type 'i64' is not assignable to return type 'void'
// case: dispose_by_hand
class Res {
  [Symbol.dispose](): void {}
}
function main() {
  const r = new Res();
  r[Symbol.dispose]();
}
// error: 6:3: error[E0710]: a '[Symbol.dispose]' method runs when its value is dropped, so it can't be called by hand, which would dispose the value twice
// case: dispose_by_hand_on_this
class Res {
  [Symbol.dispose](): void {}
  close(this: Mut<this>): void { this[Symbol.dispose](); }
}
function main() {}
// error: error[E0710]: a '[Symbol.dispose]' method runs when its value is dropped, so it can't be called by hand
// case: dispose_by_hand_quoted
class Res {
  [Symbol.dispose](): void {}
}
function main() {
  const r = new Res();
  r["[Symbol.dispose]"]();
}
// error: error[E0710]: a '[Symbol.dispose]' method runs when its value is dropped, so it can't be called by hand
// case: dispose_quoted_name
class Res {
  "[Symbol.dispose]"(): void {}
}
function main() {}
// error: error[E0120]: '[Symbol.dispose]' as a quoted name would name a '[Symbol.dispose]' method, which is only written as '[Symbol.dispose]'
// case: dispose_object_literal
function main() {
  const o = { [Symbol.dispose]() {} };
}
// error: error[E0801]: '[Symbol.dispose]' members other than a class's method, which runs when an instance is dropped, are not supported yet
// case: dispose_interface_member
interface Closer {
  [Symbol.dispose](): void;
}
function main() {}
// error: error[E0801]: '[Symbol.dispose]' members other than a class's method, which runs when an instance is dropped, are not supported yet
// case: dispose_field
class Res {
  [Symbol.dispose]: i64 = 1;
}
function main() {}
// error: error[E0801]: '[Symbol.dispose]' members other than a class's method, which runs when an instance is dropped, are not supported yet
// case: dispose_not_printed
class Res {
  name: string;
  private n: i64 = 2;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const r = new Res("a");
  console.log(r);
  console.log(Object.keys(r));
  const copy = { ...r };
  console.log(copy);
}
// expect: Res { name: 'a', n: 2 }
// expect: [ 'name' ]
// expect: { name: 'a' }
// expect: dispose a
// case: dispose_spread_counted
class Res {
  static readonly disposed: Atomic<i64> = new Atomic(0);
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { Res.disposed.add(1); }
}
function run(): void {
  const r = new Res("a");
  const copy = { ...r, extra: 1 };
  console.log(copy.name, copy.extra);
}
function main() {
  run();
  console.log(Res.disposed.load());
}
// expect: a 1
// expect: 1
// case: dispose_spread_new_refused
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log("dispose"); }
}
function main() {
  const copy = { ...new Res("a") };
  console.log(copy.name);
}
// error: 7:18: error[E0214]: this spread would take apart a new 'Res', but 'Res' has a '[Symbol.dispose]' method
// case: dispose_spread_call_refused
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log("dispose"); }
}
function make(): Res { return new Res("a"); }
function main() {
  const copy = { ...make() };
  console.log(copy.name);
}
// error: error[E0214]: this spread would take apart a new 'Res'
// case: dispose_spread_choice_refused
class Res {
  static readonly disposed: Atomic<i64> = new Atomic(0);
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { Res.disposed.add(1); }
}
function run(c: boolean): void {
  const r = new Res("a");
  const o = { ...(c ? r : new Res("b")) };
  console.log(o.name);
}
function main() {
  run(true);
  run(false);
  console.log(Res.disposed.load());
}
// error: error[E0214]: this spread would take apart the 'Res' this choice moves, but 'Res' has a '[Symbol.dispose]' method
// case: dispose_spread_choice_of_places_refused
class Res {
  static readonly disposed: Atomic<i64> = new Atomic(0);
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { Res.disposed.add(1); }
}
function run(c: boolean): void {
  const r = new Res("a");
  const s = new Res("b");
  const o = { ...(c ? r : s) };
  console.log(o.name);
}
function main() {
  run(true);
  run(false);
  console.log(Res.disposed.load());
}
// error: error[E0214]: this spread would take apart the 'Res' this choice moves, but 'Res' has a '[Symbol.dispose]' method
// case: dispose_spread_nullish_refused
class Res {
  static readonly disposed: Atomic<i64> = new Atomic(0);
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { Res.disposed.add(1); }
}
function run(c: boolean): void {
  const m: Res | undefined = c ? new Res("m") : undefined;
  const o = { ...(m ?? new Res("b")) };
  console.log(o.name);
}
function main() {
  run(true);
  run(false);
  console.log(Res.disposed.load());
}
// error: error[E0214]: this spread would take apart the 'Res' this choice moves, but 'Res' has a '[Symbol.dispose]' method
// case: dispose_spread_match_refused
class Res {
  static readonly disposed: Atomic<i64> = new Atomic(0);
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { Res.disposed.add(1); }
}
function run(c: boolean): void {
  const r = new Res("a");
  const o = { ...match (c) { case true => r, case false => new Res("b") } };
  console.log(o.name);
}
function main() {
  run(true);
  run(false);
  console.log(Res.disposed.load());
}
// error: error[E0214]: this spread would take apart the 'Res' this choice moves, but 'Res' has a '[Symbol.dispose]' method
// case: dispose_scope_end
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const a = new Res("a");
  const b = new Res("b");
  {
    const inner = new Res("inner");
    console.log("in block");
  }
  console.log("body");
}
// expect: in block
// expect: dispose inner
// expect: body
// expect: dispose b
// expect: dispose a
// case: dispose_early_return
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function run(early: boolean): void {
  const a = new Res("a");
  if (early) {
    console.log("early");
    return;
  }
  const b = new Res("b");
  console.log("late");
}
function main() {
  run(true);
  run(false);
}
// expect: early
// expect: dispose a
// expect: late
// expect: dispose b
// expect: dispose a
// case: dispose_break
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  for (let i = 0; i < 3; i++) {
    const r = new Res(`r${i}`);
    if (i === 1) break;
    console.log(`end ${i}`);
  }
  console.log("after");
}
// expect: end 0
// expect: dispose r0
// expect: dispose r1
// expect: after
// case: dispose_reassigned
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  let r = new Res("first");
  r = new Res("second");
  console.log(r.name);
}
// expect: dispose first
// expect: second
// expect: dispose second
// case: dispose_temporary
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function make(name: string): Res { return new Res(name); }
function main() {
  new Res("unbound");
  console.log("between");
  make("unused");
  console.log(make("read").name);
  console.log("after");
}
// expect: dispose unbound
// expect: between
// expect: dispose unused
// expect: read
// expect: dispose read
// expect: after
// case: dispose_moved_into_function
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function consume(r: Res): void { console.log(`consume ${r.name}`); }
function main() {
  const r = new Res("a");
  consume(r);
  console.log("back");
}
// expect: consume a
// expect: dispose a
// expect: back
// case: dispose_moved_out_and_back
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function pass(r: Res): Res {
  console.log("pass");
  return r;
}
function main() {
  const a = new Res("a");
  const b = pass(a);
  const c = b;
  console.log(c.name);
}
// expect: pass
// expect: a
// expect: dispose a
// case: dispose_borrowed
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  rename(this: Mut<this>, name: string): void { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function show(r: Ref<Res>): void { console.log(`show ${r.name}`); }
function change(r: Mut<Res>): void { r.rename("changed"); }
function main() {
  let r = new Res("a");
  show(r);
  change(r);
  show(r);
}
// expect: show a
// expect: show changed
// expect: dispose changed
// case: dispose_array_elements
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  let xs = [new Res("x"), new Res("y")];
  xs.push(new Res("z"));
  const last = xs.pop()!;
  console.log(`${xs.length} ${last.name}`);
}
// expect: 2 z
// expect: dispose z
// expect: dispose x
// expect: dispose y
// case: dispose_map_values
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  let m = new Map<string, Res>();
  m.set("k", new Res("v"));
  m.set("k", new Res("w"));
  console.log(m.size);
  m.delete("k");
  console.log("deleted");
  m.set("j", new Res("u"));
}
// expect: dispose v
// expect: 1
// expect: dispose w
// expect: deleted
// expect: dispose u
// case: dispose_field_of_another
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
class Holder {
  res: Res;
  label: string;
  constructor(res: Res) {
    this.res = res;
    this.label = "holder";
  }
}
function main() {
  const h = new Holder(new Res("inner"));
  const o = { res: new Res("in object"), n: 1 };
  const maybe: Res | null = new Res("in option");
  console.log(`${h.label} ${o.n}`);
}
// expect: holder 1
// expect: dispose in option
// expect: dispose in object
// expect: dispose inner
// case: dispose_generic_class
class Box<T> {
  label: string;
  v: T;
  constructor(label: string, v: T) {
    this.label = label;
    this.v = v;
  }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose box of ${this.label}`); }
}
function main() {
  const a = new Box<i64>("i64", 1);
  const b = new Box<string[]>("strings", ["s"]);
  const c = new Box<Box<i64>>("boxes", new Box<i64>("inner", 2));
  console.log("body");
}
// expect: body
// expect: dispose box of boxes
// expect: dispose box of inner
// expect: dispose box of strings
// expect: dispose box of i64
// case: dispose_subclass_and_base
class Base {
  id: i64;
  constructor(id: i64) { this.id = id; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose base ${this.id}`); }
}
class Sub extends Base {
  name: string;
  constructor(name: string) {
    super(1);
    this.name = name;
  }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose sub ${this.name}`); }
}
class Plain extends Base {}
class Leaf extends Sub {
  constructor() { super("leaf"); }
}
function main() {
  const s = new Sub("s");
  const p = new Plain(2);
  const l = new Leaf();
  console.log("body");
}
// expect: body
// expect: dispose sub leaf
// expect: dispose base 1
// expect: dispose base 2
// expect: dispose sub s
// expect: dispose base 1
// case: dispose_subclass_of_plain_base
class Plain {
  id: i64 = 7;
}
class Sub extends Plain {
  name: string = "sub";
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name} ${this.id}`); }
}
function main() {
  const s = new Sub();
  console.log("body");
}
// expect: body
// expect: dispose sub 7
// case: dispose_abstract_base
abstract class Shape {
  abstract label(): string;
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.label()}`); }
}
class Circle extends Shape {
  label(): string { return "circle"; }
}
function main() {
  const c = new Circle();
  console.log("body");
}
// expect: body
// expect: dispose circle
// case: dispose_constructor_panics
class Res {
  name: string;
  share: i64;
  constructor(name: string, parts: i64) {
    this.name = name + "!";
    this.share = 10 / parts;
  }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const ok = new Res("ok", 2);
  console.log("made one");
  const bad = new Res("bad", 0);
  console.log(bad.share);
}
// expect: made one
// expect: dispose ok!
// panic: attempt to divide by zero
// case: dispose_constructor_throws
class Res {
  name: string;
  constructor(name: string) throws Error {
    if (name === "") throw new Error("no name");
    this.name = name;
  }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  try {
    const a = new Res("a");
    const b = new Res("");
    console.log(b.name);
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: dispose a
// expect: caught no name
// case: dispose_panic_unwinds
class Res {
  name: string;
  constructor(name: string) { this.name = name + "!"; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function deep(n: i64): i64 {
  const here = new Res(`level ${n}`);
  const xs: i64[] = [];
  if (n === 0) return xs[3]!;
  return deep(n - 1);
}
function main() {
  const r = new Res("main");
  console.log(deep(1));
}
// expect: dispose level 0!
// expect: dispose level 1!
// expect: dispose main!
// panic: index out of bounds
// case: dispose_panics_inside
class Res {
  name: string;
  parts: i64 = 0;
  constructor(name: string) { this.name = name + "!"; }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose ${this.name}`);
    console.log(10 / this.parts);
  }
}
function main() {
  const r = new Res("a");
  console.log("body");
}
// expect: body
// expect: dispose a!
// panic: attempt to divide by zero
// case: dispose_across_await
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
async function work(n: i64): Promise<i64> {
  const held = new Res(`work ${n}`);
  await sleep(1);
  return n + 1;
}
async function main() {
  const r = new Res("a");
  const n = await work(1);
  console.log(`got ${n} with ${r.name}`);
}
// expect: dispose work 1
// expect: got 2 with a
// expect: dispose a
// case: dispose_clone_refused
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const r = new Res("a");
  const copy = r.clone();
}
// error: error[E0213]: can't clone a 'Res': it has a '[Symbol.dispose]' method, which would then run for the copy too; declare 'clone(): Res' on the class to say what a copy is
// case: dispose_clone_of_holder_refused
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const xs = [new Res("a")];
  const copy = xs.clone();
}
// error: error[E0213]: can't clone a 'Res', or a value holding one: it has a '[Symbol.dispose]' method
// case: dispose_own_clone
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  clone(): Res { return new Res(`${this.name} again`); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const r = new Res("a");
  const copy = r.clone();
  console.log(copy.name);
}
// expect: a again
// expect: dispose a again
// expect: dispose a
// case: dispose_field_moved_out
class Res {
  tags: string[];
  constructor(tag: string) { this.tags = [tag]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.tags.length}`); }
}
export function keep(tags: string[]): void {}
function main() {
  const r = new Res("a");
  keep(r.tags);
}
// error: 9:8: error[E0214]: 'r.tags' can't be moved out of 'r': 'Res' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; use 'r.tags.clone()', or have a method of 'Res' give it
// case: dispose_field_cloned
class Res {
  tags: string[];
  constructor(tag: string) { this.tags = [tag]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.tags.length}`); }
}
function keep(tags: string[]): void { console.log(tags); }
function main() {
  const r = new Res("a");
  keep(r.tags.clone());
}
// expect: [ 'a' ]
// expect: dispose 1
// case: dispose_into_dyn
interface Named { name: string; }
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const d: Dyn<Named> = new Res("a");
  console.log(d.name);
}
// error: error[E0801]: values with a '[Symbol.dispose]' method held in a Dyn are not supported yet
// case: dispose_in_comptime
class Res {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function size(): i64 {
  const r = new Res(3);
  return r.n;
}
const SIZE = comptime size();
function main() {
  console.log(SIZE);
}
// error: a class with a '[Symbol.dispose]' method can't be made while compiling yet
// case: dispose_from_json
@derive(Json)
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  const r = JSON.parse<Res>("{}");
}
// error: error[E0509]: a class with a '[Symbol.dispose]' method can't be read from JSON
// case: dispose_narrowed_to_an_object
class Res {
  name: string;
  tags: string[];
  constructor(name: string) {
    this.name = name;
    this.tags = [name];
  }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
type Named = { name: string };
function made(): Named { return new Res("returned"); }
function main() {
  const fresh: Named = new Res("fresh");
  console.log(`kept ${fresh.name}`);
  const r = new Res("place");
  const from: Named = r;
  console.log(`kept ${from.name}`);
  const xs: Named[] = [new Res("element")];
  console.log(`kept ${xs[0]!.name} and ${made().name}`);
}
// expect: dispose fresh
// expect: kept fresh
// expect: kept place
// expect: dispose element
// expect: dispose returned
// expect: kept element and returned
// expect: dispose place
// case: dispose_many_owners
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function pick(flag: boolean): Res | null { return flag ? new Res("picked") : null; }
function* held(): Generator<i64> {
  const r = new Res("in generator");
  yield 1;
  yield 2;
}
function main() {
  const either = pick(true) ?? new Res("fallback");
  const none = pick(false) ?? new Res("fallback");
  let g = held();
  console.log(g.next());
  const s = shared(new Res("shared"));
  const pair = { either, none };
  console.log("body");
}
// expect: { done: false, value: 1 }
// expect: body
// expect: dispose picked
// expect: dispose fallback
// expect: dispose shared
// expect: dispose in generator
// case: dispose_destructured_out
class Res {
  tags: string[];
  constructor(tag: string) { this.tags = [tag]; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  const r = new Res("a");
  const { tags } = r;
}
// error: error[E0214]: 'r.tags' can't be moved out of 'r'
// case: dispose_map_get_copies
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  const m = new Map<string, Res>();
  const got = m.get("k");
}
// error: error[E0213]: can't clone a 'Res': it has a '[Symbol.dispose]' method
// case: dispose_abstract_base_and_subclass
abstract class Shape {
  abstract label(): string;
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.label()}`); }
}
class Circle extends Shape {
  label(): string { return "circle"; }
  [Symbol.dispose](this: Mut<this>): void { console.log("dispose circle itself"); }
}
function main() {}
// error: error[E0704]: 'Circle' can't declare a '[Symbol.dispose]' method: the one 'Shape' declares reaches an abstract member
// case: dispose_owned_receiver
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
  finish(this: Own<this>): void { console.log(`finish ${this.name}`); }
}
function main() {
  const r = new Res("a");
  r.finish();
  new Res("temporary").finish();
  console.log("end");
}
// expect: finish a
// expect: dispose a
// expect: finish temporary
// expect: dispose temporary
// expect: end
// case: dispose_in_a_stored_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function make(): () => void {
  const r = new Res("captured");
  return () => console.log(r.name);
}
function main() {
  make()();
}
// error: error[E0801]: closures holding a value with a '[Symbol.dispose]' method, when stored or passed on as function values, are not supported yet
// case: dispose_borrowed_by_a_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  const r = new Res("local");
  const show = () => console.log(`show ${r.name}`);
  show();
  show();
}
// expect: show local
// expect: show local
// expect: dispose local
// case: using_parses
// mode: parse
function f() {
  using x = open();
  using a: Res = open(), b = open();
  using(x);
  using = 1;
  using.y;
  using
  x = 2;
  using: for (;;) {}
  for (using of xs) {}
}
// case: using_reverse_order
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  {
    using a = new Res("a");
    using b = new Res("b");
    console.log(`${a.name} ${b.name}`);
  }
  console.log("after");
}
// expect: a b
// expect: dispose b
// expect: dispose a
// expect: after
// case: using_several_declarators
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  using a: Res = new Res("a"), b = new Res("b");
  console.log(`${a.name} ${b.name}`);
}
// expect: a b
// expect: dispose b
// expect: dispose a
// case: using_of_a_subclass
class Base {
  [Symbol.dispose](this: Mut<this>): void { console.log("dispose base"); }
}
class Sub extends Base {
  constructor() { super(); }
}
function main() {
  using s = new Sub();
  console.log("body");
}
// expect: body
// expect: dispose base
// case: using_no_value
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  using r: Res;
}
// error: 5:9: error[E0406]: 'using r' needs its value where it is declared, as TypeScript requires
// case: using_pattern
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  using { name } = new Res("a");
}
// error: 7:9: error[E0411]: a 'using' declaration binds one name, since its whole value is disposed at the end of the scope; name the value, and read its parts from that name
// case: using_no_disposer
class Plain {
  name: string;
  constructor(name: string) { this.name = name; }
}
function main() {
  using p = new Plain("a");
}
// error: 6:13: error[E0411]: 'p' can't be declared with 'using': its type 'Plain' has no disposer to run at the end of the scope; declare '[Symbol.dispose]()' in its class, or use 'const'
// case: using_a_reference
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
function borrow(r: Ref<Res>) {
  using again = r;
}
function main() {
  const r = new Res();
  borrow(r);
}
// error: error[E0411]: 'again' can't be declared with 'using': its type 'Ref<Res>' has no disposer
// case: using_option
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
function find(there: boolean): Res | null {
  return there ? new Res() : null;
}
function main() {
  using r = find(true);
}
// error: 8:13: error[E0411]: 'r' can't be declared with 'using': its value is a 'null | Res', which may be null; handle the null first, then declare the 'using' with the value that is there
// case: using_null
function main() {
  using r = null;
}
// error: error[E0411]: 'r' can't be declared with 'using': its type 'null' has no disposer
// case: using_top_level
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
using r = new Res();
function main() {}
// error: 4:1: error[E0404]: a top-level 'using' has no scope to end, so its value would never be disposed; declare it in the function that uses it
// case: using_for_head
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  for (using r = new Res(); ;) {
    break;
  }
}
// error: 5:8: error[E0411]: 'using' can't be declared in a 'for' head; declare it in the loop's body, where it is disposed at the end of each pass
// case: using_for_head_several
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  for (using a = new Res(), b = new Res(); ;) {
    break;
  }
}
// error: 5:8: error[E0411]: 'using' can't be declared in a 'for' head
// case: using_for_of_head
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  const all = [new Res()];
  for (using r of all) {}
}
// error: 6:8: error[E0411]: 'using' can't be declared in a 'for' head
// case: using_assigned
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  using r = new Res("a");
  r = new Res("b");
}
// error: 8:3: error[E0215]: cannot assign to 'r': it is declared with 'using', which keeps its value until its scope ends; declare another 'using' for another value
// case: using_assigned_in_a_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  using r = new Res("a");
  const swap = () => {
    r = new Res("b");
  };
  swap();
}
// error: error[E0215]: cannot assign to 'r': it is declared with 'using'
// case: using_field_changed
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  using r = new Res("a");
  r.name = "renamed";
}
// expect: dispose renamed
// case: using_passed_by_value
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function consume(r: Res): void {}
function main() {
  using r = new Res("a");
  consume(r);
}
// error: 9:11: error[E0215]: 'r' can't be moved: it is declared with 'using', so its value belongs to its scope, which disposes it; lend it instead, as a 'Ref<Res>' or a 'Mut<Res>'
// case: using_returned
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function make(): Res {
  using r = new Res("a");
  return r;
}
function main() {
  const r = make();
}
// error: 8:10: error[E0215]: 'r' can't be moved: it is declared with 'using', so its value belongs to its scope
// case: using_stored_in_a_variable
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  using r = new Res("a");
  const kept = r;
}
// error: 8:16: error[E0215]: 'r' can't be moved: it is declared with 'using', so its value belongs to its scope
// case: using_stored_in_an_array
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  let all: Res[] = [];
  using r = new Res("a");
  all.push(r);
}
// error: 9:12: error[E0215]: 'r' can't be moved: it is declared with 'using', so its value belongs to its scope
// case: using_stored_in_a_field
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
class Holder {
  res: Res;
  constructor(res: Res) { this.res = res; }
}
function main() {
  let h = new Holder(new Res("first"));
  using r = new Res("a");
  h.res = r;
}
// error: 13:11: error[E0215]: 'r' can't be moved: it is declared with 'using', so its value belongs to its scope
// case: using_held_by_a_move_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  using r = new Res("a");
  const show = move () => console.log(r.name);
  show();
}
// error: error[E0215]: 'r' can't be held by this closure: it is declared with 'using', so its value belongs to its scope, which disposes it; call a closure that borrows it where it is made, or lend 'r' to a function as a 'Ref<Res>' or a 'Mut<Res>'
// case: using_held_by_a_returned_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function make(): () => void {
  using r = new Res("a");
  return () => console.log(r.name);
}
function main() {
  make()();
}
// error: error[E0215]: 'r' can't be held by this closure: it is declared with 'using'
// case: using_moved_inside_a_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function consume(r: Res): void {}
function main() {
  using r = new Res("a");
  const once = () => consume(r);
  once();
}
// error: error[E0215]: 'r' can't be held by this closure: it is declared with 'using'
// case: using_held_by_an_async_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void {}
}
async function main() {
  using r = new Res("a");
  const work = async () => console.log(r.name);
  await work();
}
// error: error[E0215]: 'r' can't be held by this closure: it is declared with 'using'
// case: using_lent
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  rename(this: Mut<this>, name: string): void { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function show(r: Ref<Res>): void { console.log(`show ${r.name}`); }
function change(r: Mut<Res>): void { r.rename("changed"); }
function main() {
  using r = new Res("a");
  show(r);
  change(r);
  show(r);
  r.rename("renamed");
  console.log(r.name);
}
// expect: show a
// expect: show changed
// expect: renamed
// expect: dispose renamed
// case: using_borrowed_by_a_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  using r = new Res("local");
  const show = () => console.log(`show ${r.name}`);
  show();
  show();
  [1, 2].forEach((n) => console.log(`${n} ${r.name}`));
}
// expect: show local
// expect: show local
// expect: 1 local
// expect: 2 local
// expect: dispose local
// case: using_early_return
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function run(early: boolean): i64 {
  using a = new Res("a");
  {
    using b = new Res("b");
    if (early) {
      console.log("early");
      return 1;
    }
    console.log("late");
  }
  return 2;
}
function main() {
  console.log(run(true));
  console.log(run(false));
}
// expect: early
// expect: dispose b
// expect: dispose a
// expect: 1
// expect: late
// expect: dispose b
// expect: dispose a
// expect: 2
// case: using_break_and_continue
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  for (let i = 0; i < 4; i++) {
    using r = new Res(`r${i}`);
    if (i === 0) continue;
    if (i === 2) break;
    console.log(`end ${i}`);
  }
  console.log("after");
}
// expect: dispose r0
// expect: end 1
// expect: dispose r1
// expect: dispose r2
// expect: after
// case: using_throw_caught_outside
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function risky(fail: boolean): void throws Error {
  using r = new Res(fail ? "failing" : "fine");
  if (fail) throw new Error("failed");
  console.log("no throw");
}
function main() {
  try {
    risky(false);
    risky(true);
    console.log("not reached");
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: no throw
// expect: dispose fine
// expect: dispose failing
// expect: caught failed
// case: using_panic
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  using outer = new Res("outer");
  {
    using inner = new Res("inner");
    const xs: i64[] = [];
    console.log(xs[3]!);
  }
}
// expect: dispose inner
// expect: dispose outer
// panic: index out of bounds
// case: using_across_await
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
async function open(name: string): Promise<Res> {
  await sleep(1);
  return new Res(name);
}
async function work(): Promise<i64> {
  using first = new Res("first");
  using second = await open("second");
  await sleep(1);
  console.log(`${first.name} ${second.name}`);
  return 1;
}
async function main() {
  const n = await work();
  console.log(n);
  console.log("done");
}
// expect: first second
// expect: dispose second
// expect: dispose first
// expect: 1
// expect: done
// case: async_dispose_parses
// mode: parse
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function f() {
  await using x = open();
  await using a: Res = open(), b = open();
  await using;
  await using.y;
  await using
  x = 2;
}
// case: async_dispose_with_a_parameter
class Res {
  async [Symbol.asyncDispose](this: Mut<this>, hard: boolean): Promise<void> {}
}
function main() {}
// error: 2:48: error[E0710]: a '[Symbol.asyncDispose]' method takes no parameters, since nothing calls it with any; write it as 'async [Symbol.asyncDispose](this: Mut<this>): Promise<void> { ... }'
// case: async_dispose_not_async
class Res {
  [Symbol.asyncDispose](): void {}
}
function main() {}
// error: error[E0710]: a '[Symbol.asyncDispose]' method is async, since 'await using' awaits it
// case: async_dispose_gives_a_value
class Res {
  async [Symbol.asyncDispose](): Promise<i64> { return 1; }
}
function main() {}
// error: error[E0710]: a '[Symbol.asyncDispose]' method returns 'Promise<void>'
// case: async_dispose_returns_a_value_unwritten
class Res {
  async [Symbol.asyncDispose]() { return 1; }
}
async function main() {
  await using r = new Res();
}
// error: is not assignable to return type 'void'
// case: async_dispose_static
class Res {
  static async [Symbol.asyncDispose](): Promise<void> {}
}
function main() {}
// error: error[E0710]: a '[Symbol.asyncDispose]' method can't be static, since it disposes one instance
// case: async_dispose_owning
class Res {
  async [Symbol.asyncDispose](this: Own<this>): Promise<void> {}
}
function main() {}
// error: error[E0710]: a '[Symbol.asyncDispose]' method borrows the instance, which its scope still holds, so it can't take 'this: Own<this>'
// case: async_dispose_by_hand
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  let r = new Res();
  await r[Symbol.asyncDispose]();
}
// error: error[E0710]: a '[Symbol.asyncDispose]' method is awaited where an 'await using' declaration's scope ends, so it can't be called by hand
// case: async_dispose_on_an_interface
interface Closing {
  [Symbol.asyncDispose](): Promise<void>;
}
function main() {}
// error: '[Symbol.asyncDispose]' members other than a class's method, which an 'await using' declaration awaits, are not supported yet
// case: async_dispose_quoted_name
class Res {
  async "[Symbol.asyncDispose]"(): Promise<void> {}
}
function main() {}
// error: error[E0120]: '[Symbol.asyncDispose]' as a quoted name would name a '[Symbol.asyncDispose]' method
// case: await_using_outside_async
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
function main() {
  await using r = new Res();
}
// error: 5:3: error[E0301]: 'await using' can only be used inside an 'async' function
// case: await_using_no_async_disposer
class Plain {
  name: string;
  constructor(name: string) { this.name = name; }
}
async function main() {
  await using p = new Plain("a");
}
// error: 6:19: error[E0411]: 'p' can't be declared with 'await using': its type 'Plain' has no async disposer to await at the end of the scope; declare 'async [Symbol.asyncDispose]()' in its class
// case: await_using_sync_disposer_only
class Res {
  [Symbol.dispose](this: Mut<this>): void {}
}
async function main() {
  await using r = new Res();
}
// error: error[E0411]: 'r' can't be declared with 'await using': its type 'Res' has no async disposer to await at the end of the scope; declare 'async [Symbol.asyncDispose]()' in its class, or declare it with 'using', which runs its '[Symbol.dispose]()'
// case: using_async_disposer_only
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  using r = new Res();
}
// error: error[E0411]: 'r' can't be declared with 'using': its type 'Res' has no disposer to run at the end of the scope
// case: await_using_option
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
function find(there: boolean): Res | null {
  return there ? new Res() : null;
}
async function main() {
  await using r = find(true);
}
// error: error[E0411]: 'r' can't be declared with 'await using': its value is a 'null | Res', which may be null; handle the null first, then declare the 'await using' with the value that is there
// case: await_using_no_value
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  await using r: Res;
}
// error: error[E0406]: 'await using r' needs its value where it is declared, as TypeScript requires
// case: await_using_pattern
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  await using { name } = new Res("a");
}
// error: error[E0411]: a 'await using' declaration binds one name, since its whole value is disposed at the end of the scope
// case: await_using_top_level
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
await using r = new Res();
async function main() {}
// error: 4:1: error[E0404]: a top-level 'await using' has no scope to end, so its value would never be disposed; declare it in the function that uses it
// case: await_using_for_head
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  for (await using r = new Res(); ;) {
    break;
  }
}
// error: 5:8: error[E0411]: 'await using' can't be declared in a 'for' head; declare it in the loop's body, where it is disposed at the end of each pass
// case: await_using_for_of_head
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  const all = [new Res()];
  for (await using r of all) {}
}
// error: 6:8: error[E0411]: 'await using' can't be declared in a 'for' head
// case: await_using_in_a_generator
class Res {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function* each(): AsyncGenerator<i64> {
  await using r = new Res();
  yield 1;
}
async function main() {}
// error: 5:3: error[E0411]: 'await using' can't be declared in a generator, which may be dropped at a 'yield' before the scope ends; declare it in the async function that reads the generator
// case: await_using_passed_by_value
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
export function consume(r: Res): void {}
async function main() {
  await using r = new Res("a");
  consume(r);
}
// error: 9:11: error[E0215]: 'r' can't be moved: it is declared with 'using', so its value belongs to its scope, which disposes it; lend it instead, as a 'Ref<Res>' or a 'Mut<Res>'
// case: await_using_returned
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function make(): Promise<Res> {
  await using r = new Res("a");
  return r;
}
async function main() {
  const r = await make();
  console.log(r.name);
}
// error: error[E0215]: 'r' can't be moved: it is declared with 'using'
// case: await_using_assigned
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  await using r = new Res("a");
  r = new Res("b");
}
// error: error[E0215]: cannot assign to 'r': it is declared with 'using', which keeps its value until its scope ends
// case: await_using_held_by_a_move_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {}
}
async function main() {
  await using r = new Res("a");
  const show = move () => console.log(r.name);
  show();
}
// error: error[E0215]: 'r' can't be held by this closure: it is declared with 'using'
// case: await_using_block_end
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    console.log(`closed ${this.name}`);
  }
}
async function main() {
  await using c = new Conn("db");
  console.log(`using ${c.name}`);
  {
    await using inner = new Conn("inner");
    console.log("in block");
  }
  console.log("after block");
}
// expect: using db
// expect: in block
// expect: closed inner
// expect: after block
// expect: closed db
// case: await_using_awaited_value
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function connect(name: string): Promise<Conn> {
  await sleep(1);
  console.log(`opened ${name}`);
  return new Conn(name);
}
async function main() {
  await using c = await connect("db");
  console.log("working");
}
// expect: opened db
// expect: working
// expect: closed db
// case: await_using_return_value
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    console.log(`closed ${this.name}`);
  }
}
function describe(c: Ref<Conn>): string {
  console.log(`describing ${c.name}`);
  return `conn ${c.name}`;
}
async function work(early: boolean): Promise<string> {
  await using c = new Conn("a");
  if (early) return describe(c);
  console.log("working");
  return "late";
}
async function main() {
  const first = await work(true);
  console.log(first);
  const second = await work(false);
  console.log(second);
}
// expect: describing a
// expect: closed a
// expect: conn a
// expect: working
// expect: closed a
// expect: late
// case: await_using_return_nothing
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function work(early: boolean): Promise<void> {
  await using c = new Conn("a");
  if (early) {
    console.log("leaving");
    return;
  }
  console.log("staying");
}
async function main() {
  await work(true);
  await work(false);
}
// expect: leaving
// expect: closed a
// expect: staying
// expect: closed a
// case: await_using_return_awaited
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function query(c: Ref<Conn>): Promise<i64> {
  await sleep(1);
  console.log(`queried ${c.name}`);
  return 42;
}
async function work(): Promise<i64> {
  await using c = new Conn("a");
  return await query(c);
}
async function main() {
  const n = await work();
  console.log(n);
}
// expect: queried a
// expect: closed a
// expect: 42
// case: await_using_return_typed_as_declared
class Conn {
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function small(): Promise<i32> {
  await using c = new Conn();
  return 7;
}
async function none(): Promise<string | null> {
  await using c = new Conn();
  return null;
}
async function list(): Promise<string[]> {
  await using c = new Conn();
  return [];
}
async function main() {
  const n: i32 = await small();
  console.log(n);
  const s = await none();
  console.log(s === null);
  const xs = await list();
  console.log(xs.length);
}
// expect: closed
// expect: 7
// expect: closed
// expect: true
// expect: closed
// expect: 0
// case: await_using_break_and_continue
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    console.log(`closed ${this.name}`);
  }
}
async function main() {
  for (let i = 0; i < 4; i++) {
    await using c = new Conn(`${i}`);
    if (i === 1) continue;
    if (i === 3) break;
    console.log(`pass ${c.name}`);
  }
  console.log("done");
}
// expect: pass 0
// expect: closed 0
// expect: closed 1
// expect: pass 2
// expect: closed 2
// expect: closed 3
// expect: done
// case: await_using_break_past_it
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function main() {
  await using outer = new Conn("outer");
  let n = 0;
  while (true) {
    n++;
    if (n === 2) break;
    console.log(`pass ${n}`);
  }
  console.log("after the loop");
}
// expect: pass 1
// expect: after the loop
// expect: closed outer
// case: await_using_labeled_break
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function main() {
  outer: for (let i = 0; i < 2; i++) {
    await using a = new Conn(`a${i}`);
    for (let j = 0; j < 2; j++) {
      await using b = new Conn(`b${i}${j}`);
      if (j === 1) continue outer;
      if (i === 1) break outer;
      console.log(`pass ${i} ${j}`);
    }
  }
  console.log("done");
}
// expect: pass 0 0
// expect: closed b00
// expect: closed b01
// expect: closed a0
// expect: closed b10
// expect: closed a1
// expect: done
// case: await_using_two_in_one_block
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    console.log(`closed ${this.name}`);
  }
}
async function work(early: boolean): Promise<i64> {
  await using first = new Conn("first"), second = new Conn("second");
  if (early) return 1;
  await using third = new Conn("third");
  console.log(`${first.name} ${second.name} ${third.name}`);
  return 2;
}
async function main() {
  const a = await work(true);
  console.log(a);
  const b = await work(false);
  console.log(b);
}
// expect: closed second
// expect: closed first
// expect: 1
// expect: first second third
// expect: closed third
// expect: closed second
// expect: closed first
// expect: 2
// case: await_using_return_from_nested_scopes
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function find(want: i64): Promise<i64> {
  await using outer = new Conn("outer");
  for (let i = 0; i < 3; i++) {
    await using each = new Conn(`each ${i}`);
    if (i === want) {
      await using found = new Conn("found");
      return i * 10;
    }
  }
  return -1;
}
async function main() {
  const hit = await find(1);
  console.log(hit);
  const miss = await find(9);
  console.log(miss);
}
// expect: closed each 0
// expect: closed found
// expect: closed each 1
// expect: closed outer
// expect: 10
// expect: closed each 0
// expect: closed each 1
// expect: closed each 2
// expect: closed outer
// expect: -1
// case: await_using_with_using
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
class Guard {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`released ${this.name}`); }
}
async function main() {
  using before = new Guard("before");
  await using c = new Conn("conn");
  using after = new Guard("after");
  console.log("working");
}
// expect: working
// expect: released after
// expect: closed conn
// expect: released before
// case: await_using_lent_and_changed
class Counter {
  n: i64;
  constructor() { this.n = 0; }
  bump(this: Mut<this>): void { this.n++; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed at ${this.n}`); }
}
function twice(c: Mut<Counter>): void {
  c.bump();
  c.bump();
}
function read(c: Ref<Counter>): i64 {
  return c.n;
}
async function main() {
  await using c = new Counter();
  c.bump();
  twice(c);
  console.log(read(c));
}
// expect: 3
// expect: closed at 3
// case: await_using_of_a_subclass
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
class Pooled extends Conn {
  constructor() { super("pooled"); }
}
async function main() {
  await using c = new Pooled();
  console.log("working");
}
// expect: working
// expect: closed pooled
// case: await_using_in_an_async_closure
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function main() {
  const work = async (name: string): Promise<i64> => {
    await using c = new Conn(name);
    if (name === "short") return 1;
    console.log(`working with ${c.name}`);
    return 2;
  };
  const a = await work("short");
  console.log(a);
  const b = await work("long");
  console.log(b);
}
// expect: closed short
// expect: 1
// expect: working with long
// expect: closed long
// expect: 2
// case: await_using_in_a_method
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
class Pool {
  prefix: string;
  constructor(prefix: string) { this.prefix = prefix; }
  async run(this: Mut<this>, job: string): Promise<string> {
    await using c = new Conn(`${this.prefix}-${job}`);
    return `ran ${c.name}`;
  }
}
async function main() {
  let pool = new Pool("p");
  const out = await pool.run("one");
  console.log(out);
}
// expect: closed p-one
// expect: ran p-one
// case: await_using_in_a_switch_case_block
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function pick(n: i64): Promise<void> {
  await using outer = new Conn("outer");
  switch (n) {
    case 1: {
      await using one = new Conn("one");
      console.log("in one");
      break;
    }
    default:
      console.log("in default");
  }
  console.log("after the switch");
}
async function main() {
  await pick(1);
  await pick(2);
}
// expect: in one
// expect: closed one
// expect: after the switch
// expect: closed outer
// expect: in default
// expect: after the switch
// expect: closed outer
// case: await_using_throw_caught_outside
class Boom extends Error {}
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    console.log(`closed ${this.name}`);
  }
}
function risky(n: i64): i64 throws Boom {
  if (n > 1) throw new Boom("too big");
  return n;
}
async function work(n: i64): Promise<i64> throws Boom {
  await using c = new Conn(`conn ${n}`);
  const got = risky(n);
  console.log(`got ${got}`);
  return got;
}
async function main() {
  try {
    const a = await work(1);
    console.log(a);
    const b = await work(5);
    console.log(b);
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: got 1
// expect: closed conn 1
// expect: 1
// expect: closed conn 5
// expect: caught too big
// case: await_using_throw_statement
class Boom extends Error {}
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function work(fail: boolean): Promise<void> throws Boom {
  await using first = new Conn("first");
  {
    await using second = new Conn("second");
    if (fail) throw new Boom("failed");
    console.log("inner done");
  }
  console.log("outer done");
}
async function main() {
  try {
    await work(false);
    await work(true);
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: inner done
// expect: closed second
// expect: outer done
// expect: closed first
// expect: closed second
// expect: closed first
// expect: caught failed
// case: await_using_nothing_to_throw
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function work(n: i64): Promise<i64> {
  await using c = new Conn("a");
  let total = 0;
  for (let i = 0; i < n; i++) total += i;
  if (total > 5) return total;
  console.log("small");
  return 0;
}
async function main() {
  const a = await work(5);
  console.log(a);
  const b = await work(2);
  console.log(b);
}
// expect: closed a
// expect: 10
// expect: small
// expect: closed a
// expect: 0
// case: await_using_throwing_disposer
class Boom extends Error {}
class Conn {
  async [Symbol.asyncDispose](): Promise<void> throws Boom {
    console.log("closing");
    throw new Boom("close failed");
  }
}
async function atEnd(): Promise<void> throws Boom {
  await using c = new Conn();
  console.log("working");
}
async function atReturn(): Promise<i64> throws Boom {
  await using c = new Conn();
  return 1;
}
async function main() {
  try {
    await atEnd();
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
  try {
    const n = await atReturn();
    console.log(n);
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: working
// expect: closing
// expect: caught close failed
// expect: closing
// expect: caught close failed
// case: await_using_disposer_error_replaces_the_first
class Boom extends Error {}
class CloseFailed extends Error {}
class Conn {
  async [Symbol.asyncDispose](): Promise<void> throws CloseFailed {
    console.log("closing");
    throw new CloseFailed("close failed");
  }
}
async function work(): Promise<void> throws Boom | CloseFailed {
  await using c = new Conn();
  throw new Boom("work failed");
}
async function main() {
  try {
    await work();
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: closing
// expect: caught close failed
// case: await_using_disposer_error_undeclared
class Boom extends Error {}
class Conn {
  async [Symbol.asyncDispose](): Promise<void> throws Boom { throw new Boom("close failed"); }
}
async function work(): Promise<void> {
  await using c = new Conn();
  console.log("working");
}
async function main() {
  await work();
}
// error: error[E0602]: 'work' must declare 'throws Boom' after its return type
// case: await_using_disposer_error_inferred
class Boom extends Error {}
class Conn {
  async [Symbol.asyncDispose](): Promise<void> throws Boom {
    console.log("closing");
    throw new Boom("close failed");
  }
}
async function main() {
  const work = async () => {
    await using c = new Conn();
    console.log("working");
  };
  try {
    await work();
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: working
// expect: closing
// expect: caught close failed
// case: await_using_throw_past_two
class Boom extends Error {}
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    console.log(`closed ${this.name}`);
  }
}
async function fail(): Promise<i64> throws Boom {
  await sleep(1);
  throw new Boom("failed");
}
async function work(): Promise<i64> throws Boom {
  await using first = new Conn("first");
  await using second = new Conn("second");
  const n = await fail();
  return n;
}
async function main() {
  try {
    const n = await work();
    console.log(n);
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: closed second
// expect: closed first
// expect: caught failed
// case: await_using_throw_in_a_loop
class Boom extends Error {}
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
function check(i: i64): void throws Boom {
  if (i === 2) throw new Boom(`bad ${i}`);
}
async function main() {
  for (let i = 0; i < 4; i++) {
    try {
      await using c = new Conn(`${i}`);
      check(i);
      console.log(`ok ${i}`);
    } catch (e) {
      console.log(`caught ${e.message}`);
    }
  }
}
// expect: ok 0
// expect: closed 0
// expect: ok 1
// expect: closed 1
// expect: closed 2
// expect: caught bad 2
// expect: ok 3
// expect: closed 3
// case: await_using_inner_try_catch
class Boom extends Error {}
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
function risky(n: i64): i64 throws Boom {
  if (n > 1) throw new Boom("too big");
  return n;
}
async function work(n: i64): Promise<i64> {
  await using c = new Conn("a");
  try {
    return risky(n);
  } catch (e) {
    console.log(`handled ${e.message}`);
  }
  console.log("still open");
  return -1;
}
async function main() {
  const a = await work(1);
  console.log(a);
  const b = await work(5);
  console.log(b);
}
// expect: closed a
// expect: 1
// expect: handled too big
// expect: still open
// expect: closed a
// expect: -1
// case: await_using_both_disposers
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dropped ${this.name}`); }
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    console.log(`closed ${this.name}`);
  }
}
async function work(early: boolean): Promise<i64> {
  await using c = new Conn(early ? "early" : "late");
  if (early) return 1;
  console.log("working");
  return 2;
}
async function main() {
  const a = await work(true);
  console.log(a);
  const b = await work(false);
  console.log(b);
  for (let i = 0; i < 2; i++) {
    await using each = new Conn(`each ${i}`);
    if (i === 0) continue;
    console.log("last pass");
  }
}
// expect: closed early
// expect: 1
// expect: working
// expect: closed late
// expect: 2
// expect: closed each 0
// expect: last pass
// expect: closed each 1
// case: await_using_both_disposers_thrown_past
class Boom extends Error {}
class Conn {
  [Symbol.dispose](): void { console.log("dropped"); }
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function work(): Promise<void> throws Boom {
  await using c = new Conn();
  throw new Boom("failed");
}
async function main() {
  try {
    await work();
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: closed
// expect: caught failed
// case: await_using_both_disposers_panic
class Conn {
  [Symbol.dispose](): void { console.log("dropped"); }
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function main() {
  await using c = new Conn();
  const xs: i64[] = [];
  console.log(xs[3]!);
}
// expect: dropped
// panic: index out of bounds
// case: await_using_async_disposer_panic
class Conn {
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function main() {
  await using c = new Conn();
  const xs: i64[] = [];
  console.log(xs[3]!);
}
// panic: index out of bounds
// case: await_using_both_disposers_async_throws
class Boom extends Error {}
class Conn {
  [Symbol.dispose](): void { console.log("dropped"); }
  async [Symbol.asyncDispose](): Promise<void> throws Boom {
    console.log("closing");
    throw new Boom("close failed");
  }
}
async function work(): Promise<void> throws Boom {
  await using c = new Conn();
  console.log("working");
}
async function main() {
  try {
    await work();
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: working
// expect: closing
// expect: dropped
// expect: caught close failed
// case: await_using_both_disposers_declared_other_ways
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dropped ${this.name}`); }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function main() {
  using a = new Conn("using");
  const b = new Conn("const");
  await using c = new Conn("await using");
  console.log("working");
}
// expect: working
// expect: closed await using
// expect: dropped const
// expect: dropped using
// case: await_using_both_disposers_of_a_subclass
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dropped ${this.name}`); }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
class Pooled extends Conn {
  constructor() { super("pooled"); }
}
async function main() {
  await using c = new Pooled();
  console.log("working");
}
// expect: working
// expect: closed pooled
// case: await_using_in_a_match_arm
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
async function main() {
  const n: i64 = 1;
  match (n) {
    case 1 => {
      await using c = new Conn();
      console.log("one");
    },
    case _ => console.log("other"),
  }
}
// error: 8:7: error[E0411]: 'await using' can't be declared inside a match arm, where nothing can be awaited yet; declare it before the 'match'
// case: await_using_in_a_try_with_finally
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
async function main() {
  try {
    await using c = new Conn();
    console.log("working");
  } finally {
    console.log("done");
  }
}
// error: 6:5: error[E0411]: 'await using' can't be declared in a 'try' with a 'finally', where nothing can be awaited yet; declare it before the 'try'
// case: await_using_in_a_switch_case
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
async function main() {
  const n: i64 = 1;
  switch (n) {
    case 1:
      await using c = new Conn();
      console.log("one");
      break;
    default:
      console.log("other");
  }
}
// error: 8:7: error[E0411]: 'await using' can't be declared straight in a 'switch' case, whose scope is the whole 'switch' and not the case, as in TypeScript; put the case's statements in a block
// case: await_using_return_in_a_try_with_finally
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
async function work(): Promise<i64> {
  await using c = new Conn();
  try {
    return 1;
  } finally {
    console.log("done");
  }
}
async function main() {
  const n = await work();
  console.log(n);
}
// error: 7:5: error[E0412]: this 'return' leaves the scope of 'await using c' from inside a 'try' with a 'finally', where its disposer can't be awaited yet; leave the scope after the 'try', as by setting a variable in it and testing that after it
// case: await_using_break_in_a_try_with_finally
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
async function main() {
  for (let i = 0; i < 2; i++) {
    await using c = new Conn();
    try {
      break;
    } finally {
      console.log("done");
    }
  }
}
// error: 8:7: error[E0412]: this 'break' leaves the scope of 'await using c' from inside a 'try' with a 'finally'
// case: await_using_jump_inside_a_try_with_finally
class Conn {
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function main() {
  await using c = new Conn();
  try {
    for (let i = 0; i < 3; i++) {
      if (i === 1) break;
      console.log(`pass ${i}`);
    }
  } finally {
    console.log("done");
  }
}
// expect: pass 0
// expect: done
// expect: closed
// case: await_using_hidden_at_a_return
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
async function work(): Promise<i64> {
  await using c = new Conn();
  {
    const c = 5;
    return c;
  }
}
async function main() {
  const n = await work();
  console.log(n);
}
// error: 8:5: error[E0412]: this 'return' leaves the scope of 'await using c' where another 'c' hides it, so its disposer can't be awaited here; give the inner 'c' another name
// case: await_using_labeled_jump
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
async function main() {
  for (let i = 0; i < 2; i++) {
    await using c = new Conn();
    if (i === 0) skip: continue;
  }
}
// error: error[E0412]: this 'continue' is written straight after a label, where the disposer of 'await using c' can't be awaited before it; put it in a block, as in 'skip: { ... }'
// case: await_using_match_inside
class Conn {
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function work(n: i64): Promise<string> {
  await using c = new Conn();
  const name = match (n) {
    case 1 => {
      return "one";
    },
    case _ => "other",
  };
  console.log(`matched ${name}`);
  return name;
}
async function main() {
  const s = await work(1);
  console.log(s);
}
// expect: matched one
// expect: closed
// expect: one
// case: await_using_throw_through_a_finally
class Boom extends Error {}
class Conn {
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function work(): Promise<void> throws Boom {
  await using c = new Conn();
  try {
    throw new Boom("failed");
  } finally {
    console.log("finally");
  }
}
async function main() {
  try {
    await work();
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
}
// expect: finally
// expect: closed
// expect: caught failed
// case: await_using_error_wrapped_on_the_way_out
class DbError {
  constructor(public code: i64) {}
}
class ApiError implements From<DbError> {
  constructor(public status: i64) {}
  static from(e: DbError): ApiError {
    return new ApiError(500 + e.code);
  }
}
class Conn {
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
function query(n: i64): i64 throws DbError {
  if (n < 0) throw new DbError(7);
  return n;
}
async function handler(n: i64): Promise<i64> throws ApiError {
  await using c = new Conn();
  return query(n) * 2;
}
async function main() {
  try {
    const a = await handler(4);
    console.log(a);
    const b = await handler(-1);
    console.log(b);
  } catch (e) {
    console.log(`api ${e.status}`);
  }
}
// expect: closed
// expect: 8
// expect: closed
// expect: api 507
// case: await_using_error_undeclared_where_it_is_raised
class Boom extends Error {}
class Conn {
  async [Symbol.asyncDispose](): Promise<void> {}
}
function risky(n: i64): i64 throws Boom {
  if (n > 1) throw new Boom("too big");
  return n;
}
async function work(n: i64): Promise<i64> {
  await using c = new Conn();
  return risky(n);
}
async function main() {
  const n = await work(1);
  console.log(n);
}
// error: 11:10: error[E0602]: 'work' must declare 'throws Boom' after its return type since this can throw 'Boom', or catch it with try/catch
// case: await_using_both_disposers_future_dropped
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dropped ${this.name}`); }
  async [Symbol.asyncDispose](): Promise<void> { console.log(`closed ${this.name}`); }
}
async function slow(): Promise<i64> {
  await using c = new Conn("slow");
  await sleep(50);
  console.log("slow done");
  return 1;
}
async function fast(): Promise<i64> {
  await using c = new Conn("fast");
  await sleep(1);
  return 2;
}
async function main() {
  const n = await Promise.race([slow(), fast()]);
  console.log(n);
}
// expect: closed fast
// expect: dropped slow
// expect: 2
// case: using_never_read_is_not_unused
class Guard {
  [Symbol.dispose](): void { console.log("released"); }
}
function acquire(): Guard {
  return new Guard();
}
function main() {
  using guard = acquire();
  const spare = 1;
  console.log("working");
}
// warning: unused variable 'spare'
// expect: working
// expect: released
// case: await_using_never_read_is_not_unused
class Conn {
  async [Symbol.asyncDispose](): Promise<void> { console.log("closed"); }
}
async function main() {
  await using conn = new Conn();
  const spare = 1;
  console.log("working");
}
// warning: unused variable 'spare'
// expect: working
// expect: closed
// case: await_using_disposer_error_caught_inside
class Boom extends Error {}
class Conn {
  [Symbol.dispose](): void { console.log("dropped"); }
  async [Symbol.asyncDispose](): Promise<void> throws Boom {
    console.log("closing");
    throw new Boom("close failed");
  }
}
async function work(): Promise<i64> throws Boom {
  await using c = new Conn();
  try {
    return 1;
  } catch (e) {
    console.log(`inner caught ${e.message}`);
  }
  console.log("after");
  return 2;
}
async function main() {
  try {
    const n = await work();
    console.log(n);
  } catch (e) {
    console.log(`outer caught ${e.message}`);
  }
}
// expect: closing
// expect: inner caught close failed
// expect: after
// expect: dropped
// expect: 2
// case: dispose_in_an_async_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
async function main() {
  const r = new Res("captured");
  const show = async () => { console.log(r.name); };
  await show();
  console.log("after");
}
// expect: captured
// expect: dispose captured
// expect: after
// case: dispose_in_an_async_closure_called_twice
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
async function main() {
  const r = new Res("captured");
  const show = async () => { console.log(r.name); };
  await show();
  await show();
}
// error: 'show' was moved, so it can't be used here
// case: dispose_in_an_async_closure_never_called
// expect: before
// expect: dispose kept
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
async function main() {
  const r = new Res("kept");
  const show = async () => { console.log(r.name); };
  console.log("before");
}
// case: dispose_in_an_async_closure_called_often
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
async function twice(f: () => Promise<void>): Promise<void> {
  await f();
  await f();
}
async function main() {
  const r = new Res("captured");
  await twice(async () => { console.log(r.name); });
}
// error: 'twice' may call 'f' more than once, but this closure moves 'r' out, so it can run only once
// case: dispose_in_an_async_nested_function
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
async function main() {
  const r = new Res("captured");
  async function show(): Promise<void> { console.log(r.name); }
  await show();
}
// error: error[E0202]: the async nested function 'show' holds 'r', which only moves
// case: dispose_in_a_task_group_closure
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
async function use(r: Res): Promise<void> { console.log(`use ${r.name}`); }
async function main() {
  const r = new Res("captured");
  await taskGroup(async (group) => {
    group.spawn(use(r));
  });
  console.log("after");
}
// expect: use captured
// expect: dispose captured
// expect: after
// case: dispose_moved_into_a_task
// expect: use spawned
// expect: dispose spawned
// expect: after
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
async function use(r: Res): Promise<void> { console.log(`use ${r.name}`); }
async function main() {
  const r = new Res("spawned");
  const task = spawn(use(r));
  await task;
  console.log("after");
}
// case: dispose_in_a_stored_async_arrow
// expect: dispose held
// expect: 2
// An async arrow kept as a function value gives a boxed future, which may hold a disposable
// value across an await as any other future does.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](): void { console.log(`dispose ${this.name}`); }
}
type Work = (n: i64) => Promise<i64>;
async function main() {
  const work: Work = async (n: i64) => {
    using r = new Res("held");
    await sleep(1);
    return n + 1;
  };
  const v = await work(1);
  console.log(v);
}
// case: dispose_panic_at_scope_exit_drops_the_rest
class Res {
  name: string;
  parts: i64;
  constructor(name: string, parts: i64) { this.name = name; this.parts = parts; }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose ${this.name}`);
    console.log(10 / this.parts);
  }
}
function inner() {
  const _a = new Res("a", 1);
  const _b = new Res("b", 0);
  console.log("body");
}
function main() {
  const _outer = new Res("outer", 1);
  inner();
}
// expect: body
// expect: dispose b
// expect: dispose a
// expect: 10
// expect: dispose outer
// expect: 10
// panic: attempt to divide by zero
// case: dispose_panic_in_a_temporary_drops_the_locals
class Res {
  name: string;
  parts: i64;
  constructor(name: string, parts: i64) { this.name = name; this.parts = parts; }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose ${this.name}`);
    console.log(10 / this.parts);
  }
}
function main() {
  const _kept = new Res("kept", 5);
  console.log(new Res("temporary", 0).name);
}
// expect: temporary
// expect: dispose temporary
// expect: dispose kept
// expect: 2
// panic: attempt to divide by zero
// case: dispose_panic_in_a_subclass_runs_the_base
class Base {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose base ${this.name}`); }
}
class Sub extends Base {
  parts: i64 = 0;
  constructor(name: string) { super(name + "!"); }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose sub ${this.name}`);
    console.log(10 / this.parts);
  }
}
function main() {
  const _s = new Sub("s");
  console.log("body");
}
// expect: body
// expect: dispose sub s!
// expect: dispose base s!
// panic: attempt to divide by zero
// case: dispose_assigned_when_its_index_panics
class Res {
  name: string;
  constructor(name: string) { this.name = name + "!"; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function main() {
  let xs: Res[] = [new Res("a")];
  const i: usize = 5;
  xs[i] = new Res("b");
}
// expect: dispose b!
// expect: dispose a!
// panic: index out of bounds
// case: dispose_reassigned_over_a_panicking_value
class Res {
  name: string;
  d: i64;
  constructor(name: string, bad: boolean) { this.name = name; this.d = bad ? 0 : 1; }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose ${this.name}`);
    if (10 / this.d === 0) console.log("never");
  }
}
function main() {
  const _outer = new Res("outer", false);
  let r = new Res("old", true);
  r = new Res("new", false);
  console.log(r.name);
}
// expect: dispose old
// expect: dispose new
// expect: dispose outer
// panic: attempt to divide by zero
// case: dispose_map_set_over_a_panicking_value
class Res {
  name: string;
  d: i64;
  constructor(name: string, bad: boolean) { this.name = name; this.d = bad ? 0 : 1; }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose ${this.name}`);
    if (10 / this.d === 0) console.log("never");
  }
}
function main() {
  const _outer = new Res("outer", false);
  let m = new Map<string, Res>();
  m.set("k", new Res("old", true));
  m.set("k", new Res("new", false));
}
// expect: dispose old
// expect: dispose new
// expect: dispose outer
// panic: attempt to divide by zero
// case: dispose_returned_past_a_panicking_local
class Res {
  name: string;
  d: i64;
  constructor(name: string, bad: boolean) { this.name = name; this.d = bad ? 0 : 1; }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose ${this.name}`);
    if (10 / this.d === 0) console.log("never");
  }
}
function make(): Res {
  const _local = new Res("local", true);
  return new Res("returned", false);
}
function main() {
  const _outer = new Res("outer", false);
  const r = make();
  console.log(r.name);
}
// expect: dispose local
// expect: dispose returned
// expect: dispose outer
// panic: attempt to divide by zero
// case: dispose_moved_out_of_narrowing
// expect: overload
// expect: as
// expect: bang
// expect: dispose bang
// expect: dispose as
// expect: dispose overload
// A value with a disposer moves out of an overload's narrowed result, a narrowing 'as' and a '!'.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
function make(x: i64): Res;
function make(x: string): string;
function make(x: i64 | string): Res | string {
  if (typeof x === "string") return x;
  return new Res("overload");
}
function pick(u: Res | string): Res {
  return u as Res;
}
function main() {
  const a = make(1);
  console.log(a.name);
  const b = pick(new Res("as"));
  console.log(b.name);
  const u: Res | undefined = new Res("bang");
  const c = u!;
  console.log(c.name);
}
// case: dispose_moved_out_of_a_narrowed_variable_dev
// expect: 1 2 2
// expect: 3
// A value with a disposer moves out of a variable narrowed by control flow, through 'as' and '!'.
const drops = new Atomic<i64>(0);
class Res {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void { drops.add(1); }
}
function pickAs(k: i64): Res | string | i64 {
  if (k === 0) return 0;
  return new Res(k);
}
function pickBang(k: i64): Res | string | undefined {
  if (k === 0) return "s" + "";
  return new Res(k);
}
function main() {
  let u = pickAs(1);
  let a = 0;
  if (typeof u !== "number") {
    const r = u as Res;
    a = r.n;
  }
  const w = pickBang(2);
  let b = 0;
  if (typeof w !== "string") {
    const c = w!;
    b = c.n;
  }
  console.log(a, b, drops.load());
  {
    const x = pickAs(3);
    if (typeof x !== "number") { const _y = x as Res; }
  }
  console.log(drops.load());
}
// case: dispose_moved_out_of_a_narrowed_variable_release
// mode: release
// expect: 1 2 2
// expect: 3
// A value with a disposer moves out of a variable narrowed by control flow, through 'as' and '!'.
const drops = new Atomic<i64>(0);
class Res {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void { drops.add(1); }
}
function pickAs(k: i64): Res | string | i64 {
  if (k === 0) return 0;
  return new Res(k);
}
function pickBang(k: i64): Res | string | undefined {
  if (k === 0) return "s" + "";
  return new Res(k);
}
function main() {
  let u = pickAs(1);
  let a = 0;
  if (typeof u !== "number") {
    const r = u as Res;
    a = r.n;
  }
  const w = pickBang(2);
  let b = 0;
  if (typeof w !== "string") {
    const c = w!;
    b = c.n;
  }
  console.log(a, b, drops.load());
  {
    const x = pickAs(3);
    if (typeof x !== "number") { const _y = x as Res; }
  }
  console.log(drops.load());
}
// case: dispose_moved_out_of_a_redundant_bang_dev
// expect: 40 12
// A value with a disposer moves out through a `!` its declared type or narrowing made redundant,
// and out of a variable or a field narrowed to a smaller union.
const drops = new Atomic<i64>(0);
class Res {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void { drops.add(1); }
}
function pickU(k: i64): Res | undefined {
  if (k === 0) return undefined;
  return new Res(k);
}
function mk(k: i64): Res { return new Res(k); }
type Holder = { f: Res | string | undefined };
function early(k: i64): i64 {
  let u = pickU(k);
  if (u === undefined) return 0;
  const r = u!;
  return r.n;
}
function main() {
  let total = 0;
  {
    const a: Res = new Res(1);
    const r = a!;
    total += r.n;
    const b = pickU(2);
    if (typeof b !== "undefined") { const s = b!; total += s.n; }
    const c: Res | string | undefined = new Res(3);
    if (c !== undefined) { const t = c!; total += typeof t === "string" ? 0 : 1; }
    total += early(4);
    const m = mk(5)!;
    total += m.n;
    const d: Res | string | undefined = new Res(6);
    if (d !== undefined) { const w = d; total += typeof w === "string" ? 0 : 1; }
    const f: Res = new Res(7);
    const x: Res | string = f!;
    total += typeof x === "string" ? 0 : 1;
    const y: Res | string = mk(8)!;
    total += typeof y === "string" ? 0 : 1;
    let o: Holder = { f: new Res(9) };
    if (o.f !== undefined) { const g = o.f; total += typeof g === "string" ? 0 : 1; }
    o.f = new Res(10);
    if (typeof o.f !== "string") { const h = o.f!; total += h.n; }
    let q: Holder = { f: new Res(11) };
    if (q.f !== undefined) { const j = q.f!; total += typeof j === "string" ? 0 : 1; }
    let z: Holder = { f: new Res(12) };
    if (z.f !== undefined) { const l = z.f as Res; total += l.n; }
  }
  console.log(total, drops.load());
}
// case: dispose_moved_out_of_a_redundant_bang_release
// mode: release
// expect: 40 12
// A value with a disposer moves out through a `!` its declared type or narrowing made redundant,
// and out of a variable or a field narrowed to a smaller union.
const drops = new Atomic<i64>(0);
class Res {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void { drops.add(1); }
}
function pickU(k: i64): Res | undefined {
  if (k === 0) return undefined;
  return new Res(k);
}
function mk(k: i64): Res { return new Res(k); }
type Holder = { f: Res | string | undefined };
function early(k: i64): i64 {
  let u = pickU(k);
  if (u === undefined) return 0;
  const r = u!;
  return r.n;
}
function main() {
  let total = 0;
  {
    const a: Res = new Res(1);
    const r = a!;
    total += r.n;
    const b = pickU(2);
    if (typeof b !== "undefined") { const s = b!; total += s.n; }
    const c: Res | string | undefined = new Res(3);
    if (c !== undefined) { const t = c!; total += typeof t === "string" ? 0 : 1; }
    total += early(4);
    const m = mk(5)!;
    total += m.n;
    const d: Res | string | undefined = new Res(6);
    if (d !== undefined) { const w = d; total += typeof w === "string" ? 0 : 1; }
    const f: Res = new Res(7);
    const x: Res | string = f!;
    total += typeof x === "string" ? 0 : 1;
    const y: Res | string = mk(8)!;
    total += typeof y === "string" ? 0 : 1;
    let o: Holder = { f: new Res(9) };
    if (o.f !== undefined) { const g = o.f; total += typeof g === "string" ? 0 : 1; }
    o.f = new Res(10);
    if (typeof o.f !== "string") { const h = o.f!; total += h.n; }
    let q: Holder = { f: new Res(11) };
    if (q.f !== undefined) { const j = q.f!; total += typeof j === "string" ? 0 : 1; }
    let z: Holder = { f: new Res(12) };
    if (z.f !== undefined) { const l = z.f as Res; total += l.n; }
  }
  console.log(total, drops.load());
}
// case: dispose_moved_out_of_a_temporary_dev
// expect: 2
// expect: 3
// expect: 3 5
// expect: 4 6
// expect: 105 9
// expect: 7 11
// expect: 215 18
// expect: 119 23
// expect: 111 112 25
// Move-only fields move out of a temporary, directly, through '!' or a narrowing 'as', and nested,
// in sync, async and generator bodies; the rest of the temporary drops once.
const drops = new Atomic<i64>(0);
class Res {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void { drops.add(1); }
}
type O = { f: Res | string | undefined; g: Res };
type Q = { f: Res | undefined };
type P = { p: O; h: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: i64) { this.a = new Res(k); this.b = new Res(k + 1); }
}
function mkO(k: i64): O { return { f: new Res(k), g: new Res(k + 100) }; }
function mkQ(k: i64): Q { return { f: new Res(k) }; }
function mkP(k: i64): P { return { p: mkO(k), h: new Res(k + 200) }; }
async function mkA(k: i64): Promise<O> { return mkO(k); }
async function run(): Promise<i64> {
  const k = await mkA(7);
  const r = mkQ(k.g.n).f!;
  const s = mkP(8).p.g;
  return r.n + s.n;
}
function pass(r: Res): i64 { return r.n; }
function give(): Res { return mkO(12).g; }
function* gen(): Generator<i64> {
  const r = mkO(9).f as Res;
  yield r.n;
  const s = mkP(10).p.g;
  yield s.n;
}
async function main() {
  {
    const _r = mkO(1).f;
  }
  console.log(drops.load());
  {
    const _r = mkO(2).f!;
    console.log(drops.load());
  }
  {
    const r = mkO(3).f as Res;
    console.log(r.n, drops.load());
  }
  {
    const r = mkQ(4).f!;
    console.log(r.n, drops.load());
  }
  {
    const r = mkP(5).p.g;
    console.log(r.n, drops.load());
  }
  {
    const r = new C(6).b;
    console.log(r.n, drops.load());
  }
  const s = await run();
  console.log(s, drops.load());
  let sum = 0;
  for (const x of gen()) sum += x;
  console.log(sum, drops.load());
  console.log(pass(mkO(11).g), give().n, drops.load());
}
// case: dispose_moved_out_of_a_temporary_release
// mode: release
// expect: 2
// expect: 3
// expect: 3 5
// expect: 4 6
// expect: 105 9
// expect: 7 11
// expect: 215 18
// expect: 119 23
// expect: 111 112 25
// Move-only fields move out of a temporary, directly, through '!' or a narrowing 'as', and nested,
// in sync, async and generator bodies; the rest of the temporary drops once.
const drops = new Atomic<i64>(0);
class Res {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void { drops.add(1); }
}
type O = { f: Res | string | undefined; g: Res };
type Q = { f: Res | undefined };
type P = { p: O; h: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: i64) { this.a = new Res(k); this.b = new Res(k + 1); }
}
function mkO(k: i64): O { return { f: new Res(k), g: new Res(k + 100) }; }
function mkQ(k: i64): Q { return { f: new Res(k) }; }
function mkP(k: i64): P { return { p: mkO(k), h: new Res(k + 200) }; }
async function mkA(k: i64): Promise<O> { return mkO(k); }
async function run(): Promise<i64> {
  const k = await mkA(7);
  const r = mkQ(k.g.n).f!;
  const s = mkP(8).p.g;
  return r.n + s.n;
}
function pass(r: Res): i64 { return r.n; }
function give(): Res { return mkO(12).g; }
function* gen(): Generator<i64> {
  const r = mkO(9).f as Res;
  yield r.n;
  const s = mkP(10).p.g;
  yield s.n;
}
async function main() {
  {
    const _r = mkO(1).f;
  }
  console.log(drops.load());
  {
    const _r = mkO(2).f!;
    console.log(drops.load());
  }
  {
    const r = mkO(3).f as Res;
    console.log(r.n, drops.load());
  }
  {
    const r = mkQ(4).f!;
    console.log(r.n, drops.load());
  }
  {
    const r = mkP(5).p.g;
    console.log(r.n, drops.load());
  }
  {
    const r = new C(6).b;
    console.log(r.n, drops.load());
  }
  const s = await run();
  console.log(s, drops.load());
  let sum = 0;
  for (const x of gen()) sum += x;
  console.log(sum, drops.load());
  console.log(pass(mkO(11).g), give().n, drops.load());
}
// case: dispose_moved_out_of_a_temporary_partly_dev
// expect: drop temp.f
// expect: drop temp.h
// expect: kept temp.g
// expect: drop temp.g
// expect: drop place.f
// expect: kept place.g
// expect: drop place.g
// expect: drop list.r
// expect: moved
// expect: drop list.nr
// expect: end
// expect: drop place.h
// A move into a type keeping only some of an object's fields gives up the rest, out of a temporary
// and out of a variable, and a recursive type's block moves out of a temporary's field.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type O = { f: Res; g: Res };
type W = { o: O; h: Res };
type L = { r: Res; next: L | undefined };
function mkW(k: string): W { return { o: { f: new Res(k + ".f"), g: new Res(k + ".g") }, h: new Res(k + ".h") }; }
function mkL(k: string): L { return { r: new Res(k + ".r"), next: { r: new Res(k + ".nr"), next: undefined } }; }
function main() {
  {
    const k: { g: Res } = mkW("temp").o;
    console.log(`kept ${k.g.name}`);
  }
  const w = mkW("place");
  {
    const k: { g: Res } = w.o;
    console.log(`kept ${k.g.name}`);
  }
  {
    const x: L | undefined = mkL("list").next;
    console.log("moved");
  }
  console.log("end");
}
// case: dispose_moved_out_of_a_temporary_partly_release
// mode: release
// expect: drop temp.f
// expect: drop temp.h
// expect: kept temp.g
// expect: drop temp.g
// expect: drop place.f
// expect: kept place.g
// expect: drop place.g
// expect: drop list.r
// expect: moved
// expect: drop list.nr
// expect: end
// expect: drop place.h
// A move into a type keeping only some of an object's fields gives up the rest, out of a temporary
// and out of a variable, and a recursive type's block moves out of a temporary's field.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type O = { f: Res; g: Res };
type W = { o: O; h: Res };
type L = { r: Res; next: L | undefined };
function mkW(k: string): W { return { o: { f: new Res(k + ".f"), g: new Res(k + ".g") }, h: new Res(k + ".h") }; }
function mkL(k: string): L { return { r: new Res(k + ".r"), next: { r: new Res(k + ".nr"), next: undefined } }; }
function main() {
  {
    const k: { g: Res } = mkW("temp").o;
    console.log(`kept ${k.g.name}`);
  }
  const w = mkW("place");
  {
    const k: { g: Res } = w.o;
    console.log(`kept ${k.g.name}`);
  }
  {
    const x: L | undefined = mkL("list").next;
    console.log("moved");
  }
  console.log("end");
}
// case: dispose_moved_out_of_a_disposable_temporary
// error: can't be moved out of '(...)': 'D' has a '[Symbol.dispose]' method
// A field can't move out of a temporary whose disposer runs on the whole of it.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D`); }
}
function mkD(k: string): D { return new D(k); }
function main() {
  const s = mkD("e").b;
  console.log(s.name);
}
// case: dispose_moved_out_of_a_temporary_through_wrappers_dev
// expect: drop bang.b
// expect: got bang.a
// expect: drop bang.a
// expect: drop as.b
// expect: got as.a
// expect: drop as.a
// expect: drop inner.b
// expect: drop inner.h
// expect: got inner.a
// expect: drop inner.a
// expect: drop sat.b
// expect: drop sat.h
// expect: got sat.a
// expect: drop sat.a
// expect: drop opt.b
// expect: drop opt.h
// expect: got opt.a
// expect: drop opt.a
// expect: drop nar.b
// expect: drop nar.h
// expect: got nar.a
// expect: drop nar.a
// expect: drop deep.b
// expect: drop deep.h
// expect: drop deep.t
// expect: got deep.a
// expect: drop deep.a
// expect: drop part.a
// expect: drop part.h
// expect: kept part.b
// expect: drop part.b
// expect: drop place.a
// expect: kept place.b
// expect: drop place.b
// expect: drop cast.a
// expect: kept cast.b
// expect: drop cast.b
// expect: drop getter.b
// expect: got getter.a
// expect: drop getter.a
// expect: drop D copy.a
// expect: drop copy.a
// expect: copied 1
// expect: end
// expect: drop cast.h
// expect: drop place.h
// A move-only field moves out of a temporary through a '!' or a wrapper that converts nothing, through
// a '!' or a narrowing 'as' partway along the path, and out of a getter's value; a partial move through
// '!' or 'as' gives up what it leaves; a field that copies is copied out of a temporary with a disposer.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
type H = { e: E; h: Res };
type Hu = { e: E | undefined; h: Res };
type Deep = { u: Hu | undefined; t: Res };
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
class G {
  k: string;
  constructor(k: string) { this.k = k; }
  get made(): E { return mkE(this.k); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function mkH(k: string): H { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkHu(k: string): Hu { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkDeep(k: string): Deep { return { u: mkHu(k), t: new Res(k + ".t") }; }
function main() {
  {
    const x = mkE("bang")!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = (mkE("as") as E).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = mkH("inner")!.e!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = (mkH("sat").e satisfies E).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = mkHu("opt").e!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = (mkHu("nar").e as E).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = mkDeep("deep").u!.e!.a;
    console.log(`got ${x.name}`);
  }
  {
    const k: { b: Res } = mkHu("part").e!;
    console.log(`kept ${k.b.name}`);
  }
  const v = mkHu("place");
  {
    const k: { b: Res } = v.e!;
    console.log(`kept ${k.b.name}`);
  }
  const w = mkHu("cast");
  {
    const k: { b: Res } = w.e as E;
    console.log(`kept ${k.b.name}`);
  }
  {
    const x = new G("getter").made.a;
    console.log(`got ${x.name}`);
  }
  {
    const names = new D("copy").names;
    console.log(`copied ${names.length}`);
  }
  console.log("end");
}
// case: dispose_moved_out_of_a_temporary_through_wrappers_release
// mode: release
// expect: drop bang.b
// expect: got bang.a
// expect: drop bang.a
// expect: drop as.b
// expect: got as.a
// expect: drop as.a
// expect: drop inner.b
// expect: drop inner.h
// expect: got inner.a
// expect: drop inner.a
// expect: drop sat.b
// expect: drop sat.h
// expect: got sat.a
// expect: drop sat.a
// expect: drop opt.b
// expect: drop opt.h
// expect: got opt.a
// expect: drop opt.a
// expect: drop nar.b
// expect: drop nar.h
// expect: got nar.a
// expect: drop nar.a
// expect: drop deep.b
// expect: drop deep.h
// expect: drop deep.t
// expect: got deep.a
// expect: drop deep.a
// expect: drop part.a
// expect: drop part.h
// expect: kept part.b
// expect: drop part.b
// expect: drop place.a
// expect: kept place.b
// expect: drop place.b
// expect: drop cast.a
// expect: kept cast.b
// expect: drop cast.b
// expect: drop getter.b
// expect: got getter.a
// expect: drop getter.a
// expect: drop D copy.a
// expect: drop copy.a
// expect: copied 1
// expect: end
// expect: drop cast.h
// expect: drop place.h
// A move-only field moves out of a temporary through a '!' or a wrapper that converts nothing, through
// a '!' or a narrowing 'as' partway along the path, and out of a getter's value; a partial move through
// '!' or 'as' gives up what it leaves; a field that copies is copied out of a temporary with a disposer.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
type H = { e: E; h: Res };
type Hu = { e: E | undefined; h: Res };
type Deep = { u: Hu | undefined; t: Res };
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
class G {
  k: string;
  constructor(k: string) { this.k = k; }
  get made(): E { return mkE(this.k); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function mkH(k: string): H { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkHu(k: string): Hu { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkDeep(k: string): Deep { return { u: mkHu(k), t: new Res(k + ".t") }; }
function main() {
  {
    const x = mkE("bang")!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = (mkE("as") as E).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = mkH("inner")!.e!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = (mkH("sat").e satisfies E).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = mkHu("opt").e!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = (mkHu("nar").e as E).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = mkDeep("deep").u!.e!.a;
    console.log(`got ${x.name}`);
  }
  {
    const k: { b: Res } = mkHu("part").e!;
    console.log(`kept ${k.b.name}`);
  }
  const v = mkHu("place");
  {
    const k: { b: Res } = v.e!;
    console.log(`kept ${k.b.name}`);
  }
  const w = mkHu("cast");
  {
    const k: { b: Res } = w.e as E;
    console.log(`kept ${k.b.name}`);
  }
  {
    const x = new G("getter").made.a;
    console.log(`got ${x.name}`);
  }
  {
    const names = new D("copy").names;
    console.log(`copied ${names.length}`);
  }
  console.log("end");
}
// case: dispose_moved_out_of_an_unwrapped_disposable_temporary
// error: can't be moved out of '(...)!': 'D' has a '[Symbol.dispose]' method
// A field can't move out of a temporary with a disposer that '!' unwraps.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkD(k: string): D | undefined { return new D(k); }
function main() {
  const x = mkD("n")!.a;
  console.log(x.name);
}
// case: dispose_moved_out_of_a_narrowed_disposable_temporary
// error: can't be moved out of '(...)': 'D' has a '[Symbol.dispose]' method
// A field can't move out of a temporary with a disposer that 'as' narrows a union to.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkD(k: string): D | undefined { return new D(k); }
function main() {
  const x = (mkD("n") as D).a;
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_temporary_through_as
// error: can't be moved out of '(...)': 'D' has a '[Symbol.dispose]' method
// A field can't move out of a temporary with a disposer through an 'as' that converts nothing.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkD(k: string): D { return new D(k); }
function main() {
  const x = (mkD("n") as D).a;
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_temporary_through_a_redundant_bang
// error: can't be moved out of '(...)!': 'D' has a '[Symbol.dispose]' method
// A field can't move out of a temporary with a disposer through a '!' that unwraps nothing.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkD(k: string): D { return new D(k); }
function main() {
  const x = mkD("n")!.a;
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_field_of_a_temporary_through_a_bang
// error: can't be moved out of '(...).d!': 'D' has a '[Symbol.dispose]' method
// A field can't move out of a temporary's field with a disposer, read through '!'.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
type H = { d: D; h: Res };
function mkH(k: string): H { return { d: new D(k + ".d"), h: new Res(k + ".h") }; }
function main() {
  const x = mkH("n").d!.a;
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_conditional
// error: can't be moved out of '(...)': 'D' has a '[Symbol.dispose]' method
// A field can't move out of a value with a disposer that a conditional gives.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkD(k: string): D { return new D(k); }
function main() {
  const first = "n".length > 0;
  const x = (first ? mkD("n") : mkD("m")).a;
  console.log(x.name);
}
// case: dispose_moved_through_an_optional_chain
// error: moving 'o.r' out through '?.' is not supported yet
// A value that is never copied can't move out through '?.', off a variable or a temporary.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type O = { r: Res; s: string };
function mkO(k: string): O | undefined { return { r: new Res(k), s: k }; }
function main() {
  const o = mkO("place");
  const s = o?.s;
  const t = mkO("temp")?.s;
  console.log(s ?? "none", t ?? "none");
  const r = o?.r;
  console.log(r?.name ?? "none");
}
// case: dispose_converted_keeping_some_fields_dev
// expect: drop typed.a
// expect: kept typed.b
// expect: drop typed.b
// expect: drop as.b
// expect: kept as.a
// expect: drop as.a
// expect: drop field.b
// expect: got field.a
// expect: drop field.a
// expect: drop arg.b
// expect: got arg.a
// expect: drop arg.a
// expect: drop nested.b
// expect: drop nested.h
// expect: kept nested.a
// expect: drop nested.a
// expect: drop class.a
// expect: kept class.b
// expect: drop class.b
// expect: drop place.a
// expect: kept place.b
// expect: drop place.b
// expect: drop base.a
// expect: drop base.b
// expect: kept base.c
// expect: drop base.c
// expect: drop narrowed.a
// expect: kept narrowed.b
// expect: drop narrowed.b
// expect: drop call.a
// expect: drop call.b
// expect: named call.a
// expect: end
// A value that is never copied, converted to a type keeping only some of its fields, gives up the rest
// once: an object or an instance of a class with no disposer, made in place or held in a variable,
// through a declared type, an 'as', an argument's type, a field's type, and a narrowed union.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
type H = { e: E; h: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class C2 extends C {
  c: Res;
  constructor(k: string) { super(k); this.c = new Res(k + ".c"); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function mkH(k: string): H { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkC(k: string): C { return new C(k); }
function mkEu(k: string): E | undefined { return mkE(k); }
function id<T>(x: T): T { return x; }
function nameOf(k: { a: Res }): string { return k.a.name; }
function main() {
  {
    const k: { b: Res } = mkE("typed");
    console.log(`kept ${k.b.name}`);
  }
  {
    const k = mkE("as") as { a: Res };
    console.log(`kept ${k.a.name}`);
  }
  {
    const x = (mkE("field") as { a: Res }).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = id<{ a: Res }>(mkE("arg")).a;
    console.log(`got ${x.name}`);
  }
  {
    const k: { e: { a: Res } } = mkH("nested");
    console.log(`kept ${k.e.a.name}`);
  }
  {
    const k: { b: Res } = mkC("class");
    console.log(`kept ${k.b.name}`);
  }
  {
    const c = mkC("place");
    const k: { b: Res } = c;
    console.log(`kept ${k.b.name}`);
  }
  {
    const k: { c: Res } = new C2("base");
    console.log(`kept ${k.c.name}`);
  }
  const v = mkEu("narrowed");
  if (v !== undefined) {
    const k: { b: Res } = v;
    console.log(`kept ${k.b.name}`);
  }
  console.log(`named ${nameOf(mkE("call"))}`);
  console.log("end");
}
// case: dispose_converted_keeping_some_fields_release
// mode: release
// expect: drop typed.a
// expect: kept typed.b
// expect: drop typed.b
// expect: drop as.b
// expect: kept as.a
// expect: drop as.a
// expect: drop field.b
// expect: got field.a
// expect: drop field.a
// expect: drop arg.b
// expect: got arg.a
// expect: drop arg.a
// expect: drop nested.b
// expect: drop nested.h
// expect: kept nested.a
// expect: drop nested.a
// expect: drop class.a
// expect: kept class.b
// expect: drop class.b
// expect: drop place.a
// expect: kept place.b
// expect: drop place.b
// expect: drop base.a
// expect: drop base.b
// expect: kept base.c
// expect: drop base.c
// expect: drop narrowed.a
// expect: kept narrowed.b
// expect: drop narrowed.b
// expect: drop call.a
// expect: drop call.b
// expect: named call.a
// expect: end
// A value that is never copied, converted to a type keeping only some of its fields, gives up the rest
// once: an object or an instance of a class with no disposer, made in place or held in a variable,
// through a declared type, an 'as', an argument's type, a field's type, and a narrowed union.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
type H = { e: E; h: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class C2 extends C {
  c: Res;
  constructor(k: string) { super(k); this.c = new Res(k + ".c"); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function mkH(k: string): H { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkC(k: string): C { return new C(k); }
function mkEu(k: string): E | undefined { return mkE(k); }
function id<T>(x: T): T { return x; }
function nameOf(k: { a: Res }): string { return k.a.name; }
function main() {
  {
    const k: { b: Res } = mkE("typed");
    console.log(`kept ${k.b.name}`);
  }
  {
    const k = mkE("as") as { a: Res };
    console.log(`kept ${k.a.name}`);
  }
  {
    const x = (mkE("field") as { a: Res }).a;
    console.log(`got ${x.name}`);
  }
  {
    const x = id<{ a: Res }>(mkE("arg")).a;
    console.log(`got ${x.name}`);
  }
  {
    const k: { e: { a: Res } } = mkH("nested");
    console.log(`kept ${k.e.a.name}`);
  }
  {
    const k: { b: Res } = mkC("class");
    console.log(`kept ${k.b.name}`);
  }
  {
    const c = mkC("place");
    const k: { b: Res } = c;
    console.log(`kept ${k.b.name}`);
  }
  {
    const k: { c: Res } = new C2("base");
    console.log(`kept ${k.c.name}`);
  }
  const v = mkEu("narrowed");
  if (v !== undefined) {
    const k: { b: Res } = v;
    console.log(`kept ${k.b.name}`);
  }
  console.log(`named ${nameOf(mkE("call"))}`);
  console.log("end");
}
// case: dispose_converted_out_of_a_disposable_temporary
// error: '(...)' can't become a '{ a: Res }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// An instance with a disposer can't become a type keeping, without it, a field of it that is never copied.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
function main() {
  const k: { a: Res } = new D("n");
  console.log(k.a.name);
}
// case: dispose_converted_out_of_a_disposable_variable
// error: 'd' can't become a '{ a: Res }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// Nor can one held in a variable.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
function main() {
  const d = new D("n");
  const k: { a: Res } = d;
  console.log(k.a.name);
}
// case: dispose_converted_out_of_a_disposable_through_as
// error: can't become a '{ a: Res }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// Nor through an 'as' whose value is only read.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
function main() {
  console.log((new D("n") as { a: Res }).a.name);
}
// case: dispose_converted_out_of_a_disposable_argument
// error: can't become a '{ a: Res }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// Nor as an argument.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
function id<T>(x: T): T { return x; }
function main() {
  const x = id<{ a: Res }>(new D("n")).a;
  console.log(x.name);
}
// case: dispose_converted_out_of_a_disposable_field
// error: can't become a '{ d: { a: Res } }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// Nor can a value holding one in a field.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
type H = { d: D; h: Res };
function mkH(k: string): H { return { d: new D(k), h: new Res(k + ".h") }; }
function main() {
  const k: { d: { a: Res } } = mkH("n");
  console.log(k.d.a.name);
}
// case: dispose_converted_out_of_a_disposable_in_a_union
// error: which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// Nor can a union holding one.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
function mkDu(k: string): D | undefined { return new D(k); }
function main() {
  const k: { a: Res } | undefined = mkDu("n");
  console.log(k!.a.name);
}
// case: dispose_converted_out_of_a_union_keeping_some_fields
// error: which keeps only some fields of a value that is never copied, is not supported yet; check which member it holds first
// A union's member that is never copied can't yet become a type keeping only some of its fields.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
type E = { a: Res; b: Res };
function mkEu(k: string): E | undefined { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function main() {
  const k: { b: Res } | undefined = mkEu("n");
  console.log(k!.b.name);
}
// case: dispose_converted_into_a_union_member_dev
// expect: drop member.a
// expect: kept member.b
// expect: drop member.b
// expect: drop place.a
// expect: kept place.b
// expect: drop place.b
// expect: drop class.a
// expect: kept class.b
// expect: drop class.b
// expect: drop field.b
// expect: drop field.h
// expect: kept field.a
// expect: drop field.a
// expect: drop as.b
// expect: got as.a
// expect: drop as.a
// expect: drop arg.b
// expect: got arg.a
// expect: drop arg.a
// expect: drop call.b
// expect: drop call.a
// expect: named call.a
// expect: read read
// expect: drop D read.a
// expect: drop read.a
// expect: drop D copied.a
// expect: drop copied.a
// expect: copied 1
// expect: read 1
// expect: drop D inner.a
// expect: drop inner.a
// expect: end
// A value that is never copied, converted to a union whose member keeps only some of its fields, gives
// up the rest once, as itself or as a field. An instance with a disposer read through an 'as' keeping
// only fields that copy is dropped whole, and what is read is a copy.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
type H = { e: E; h: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
type HD = { d: D; s: string };
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function mkH(k: string): H { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkD(k: string): D { return new D(k); }
function mkHD(k: string): HD { return { d: new D(k), s: k }; }
function id<T>(x: T): T { return x; }
function nameOf(k: { a: Res } | undefined): string { return k === undefined ? "none" : k.a.name; }
function main() {
  {
    const k: { b: Res } | undefined = mkE("member");
    console.log(`kept ${k!.b.name}`);
  }
  {
    const v = mkE("place");
    const k: { b: Res } | undefined = v;
    console.log(`kept ${k!.b.name}`);
  }
  {
    const k: { b: Res } | undefined = new C("class");
    console.log(`kept ${k!.b.name}`);
  }
  {
    const k: { e: { a: Res } | undefined } = mkH("field");
    console.log(`kept ${k.e!.a.name}`);
  }
  {
    const x = (mkE("as") as { a: Res } | undefined)!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = id<{ a: Res } | undefined>(mkE("arg"))!.a;
    console.log(`got ${x.name}`);
  }
  console.log(`named ${nameOf(mkE("call"))}`);
  console.log(`read ${(mkD("read") as { names: string[] }).names[0]!}`);
  {
    const x = (mkD("copied") as { names: string[] }).names;
    console.log(`copied ${x.length}`);
  }
  console.log(`read ${(mkHD("inner") as { d: { names: string[] } }).d.names.length}`);
  console.log("end");
}
// case: dispose_converted_into_a_union_member_release
// mode: release
// expect: drop member.a
// expect: kept member.b
// expect: drop member.b
// expect: drop place.a
// expect: kept place.b
// expect: drop place.b
// expect: drop class.a
// expect: kept class.b
// expect: drop class.b
// expect: drop field.b
// expect: drop field.h
// expect: kept field.a
// expect: drop field.a
// expect: drop as.b
// expect: got as.a
// expect: drop as.a
// expect: drop arg.b
// expect: got arg.a
// expect: drop arg.a
// expect: drop call.b
// expect: drop call.a
// expect: named call.a
// expect: read read
// expect: drop D read.a
// expect: drop read.a
// expect: drop D copied.a
// expect: drop copied.a
// expect: copied 1
// expect: read 1
// expect: drop D inner.a
// expect: drop inner.a
// expect: end
// A value that is never copied, converted to a union whose member keeps only some of its fields, gives
// up the rest once, as itself or as a field. An instance with a disposer read through an 'as' keeping
// only fields that copy is dropped whole, and what is read is a copy.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
type H = { e: E; h: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
type HD = { d: D; s: string };
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function mkH(k: string): H { return { e: mkE(k), h: new Res(k + ".h") }; }
function mkD(k: string): D { return new D(k); }
function mkHD(k: string): HD { return { d: new D(k), s: k }; }
function id<T>(x: T): T { return x; }
function nameOf(k: { a: Res } | undefined): string { return k === undefined ? "none" : k.a.name; }
function main() {
  {
    const k: { b: Res } | undefined = mkE("member");
    console.log(`kept ${k!.b.name}`);
  }
  {
    const v = mkE("place");
    const k: { b: Res } | undefined = v;
    console.log(`kept ${k!.b.name}`);
  }
  {
    const k: { b: Res } | undefined = new C("class");
    console.log(`kept ${k!.b.name}`);
  }
  {
    const k: { e: { a: Res } | undefined } = mkH("field");
    console.log(`kept ${k.e!.a.name}`);
  }
  {
    const x = (mkE("as") as { a: Res } | undefined)!.a;
    console.log(`got ${x.name}`);
  }
  {
    const x = id<{ a: Res } | undefined>(mkE("arg"))!.a;
    console.log(`got ${x.name}`);
  }
  console.log(`named ${nameOf(mkE("call"))}`);
  console.log(`read ${(mkD("read") as { names: string[] }).names[0]!}`);
  {
    const x = (mkD("copied") as { names: string[] }).names;
    console.log(`copied ${x.length}`);
  }
  console.log(`read ${(mkHD("inner") as { d: { names: string[] } }).d.names.length}`);
  console.log("end");
}
// case: dispose_converted_keeping_copies_of_a_disposable_field
// error: can't become a '{ d: { names: string[] }; h: Res }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// A value that is taken apart can't keep copies of an instance with a disposer's fields in place of it.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
type H = { d: D; h: Res };
function mkH(k: string): H { return { d: new D(k), h: new Res(k + ".h") }; }
function main() {
  const k: { d: { names: string[] }; h: Res } = mkH("n");
  console.log(k.d.names.length, k.h.name);
}
// case: dispose_converted_keeping_copies_of_a_disposable_field_through_as
// error: can't become a '{ d: { names: string[] }; h: Res }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// Nor through an 'as' a field is then moved out of.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
type H = { d: D; h: Res };
function mkH(k: string): H { return { d: new D(k), h: new Res(k + ".h") }; }
function main() {
  const x = (mkH("n") as { d: { names: string[] }; h: Res }).h;
  console.log(x.name);
}
// case: dispose_generic_body_taking_a_type_argument_apart_dev
// expect: drop object.b
// expect: got object.a
// expect: drop object.a
// expect: drop class.b
// expect: got class.a
// expect: drop class.a
// expect: drop made.b
// expect: got made.a
// expect: drop made.a
// expect: drop narrowed.b
// expect: kept narrowed.a
// expect: drop narrowed.a
// expect: drop D whole.a whole.b
// expect: drop whole.a
// expect: drop whole.b
// expect: read whole.a whole.b
// expect: end
// A generic body that moves a field out of its type parameter, or converts it to fewer fields,
// compiles for a type argument with no disposer and drops the rest once; one that only reads
// compiles for a type argument with a disposer too.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function first<T extends { a: Res; b: Res }>(v: T): Res { return v.a; }
function made<T extends { a: Res; b: Res }>(make: () => T): Res { return make().a; }
function narrowed<T extends { a: Res; b: Res }>(v: T): { a: Res } { return v; }
function named<T extends { a: Res; b: Res }>(v: T): string { return v.a.name + " " + v.b.name; }
function main() {
  {
    const x = first(mkE("object"));
    console.log(`got ${x.name}`);
  }
  {
    const x = first(new C("class"));
    console.log(`got ${x.name}`);
  }
  {
    const x = made(() => mkE("made"));
    console.log(`got ${x.name}`);
  }
  {
    const k = narrowed(new C("narrowed"));
    console.log(`kept ${k.a.name}`);
  }
  console.log(`read ${named(new D("whole"))}`);
  console.log("end");
}
// case: dispose_generic_body_taking_a_type_argument_apart_release
// mode: release
// expect: drop object.b
// expect: got object.a
// expect: drop object.a
// expect: drop class.b
// expect: got class.a
// expect: drop class.a
// expect: drop made.b
// expect: got made.a
// expect: drop made.a
// expect: drop narrowed.b
// expect: kept narrowed.a
// expect: drop narrowed.a
// expect: drop D whole.a whole.b
// expect: drop whole.a
// expect: drop whole.b
// expect: read whole.a whole.b
// expect: end
// A generic body that moves a field out of its type parameter, or converts it to fewer fields,
// compiles for a type argument with no disposer and drops the rest once; one that only reads
// compiles for a type argument with a disposer too.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function first<T extends { a: Res; b: Res }>(v: T): Res { return v.a; }
function made<T extends { a: Res; b: Res }>(make: () => T): Res { return make().a; }
function narrowed<T extends { a: Res; b: Res }>(v: T): { a: Res } { return v; }
function named<T extends { a: Res; b: Res }>(v: T): string { return v.a.name + " " + v.b.name; }
function main() {
  {
    const x = first(mkE("object"));
    console.log(`got ${x.name}`);
  }
  {
    const x = first(new C("class"));
    console.log(`got ${x.name}`);
  }
  {
    const x = made(() => mkE("made"));
    console.log(`got ${x.name}`);
  }
  {
    const k = narrowed(new C("narrowed"));
    console.log(`kept ${k.a.name}`);
  }
  console.log(`read ${named(new D("whole"))}`);
  console.log("end");
}
// case: dispose_moved_out_of_a_disposable_type_argument
// error: 'v.a' can't be moved out of 'v': 'D', which 'T' stands for in a call of 'first', has a '[Symbol.dispose]' method
// A generic body can't move a field out of its type parameter when a type argument has a disposer.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function first<T extends { a: Res; b: Res }>(v: T): Res { return v.a; }
function main() {
  const x = first(new D("n"));
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_type_argument_made_in_place
// error: can't be moved out of '(...)': 'D', which 'T' stands for in a call of 'first', has a '[Symbol.dispose]' method
// Nor out of one a call in the body makes.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function first<T extends { a: Res; b: Res }>(make: () => T): Res { return make().a; }
function main() {
  const x = first(() => new D("n"));
  console.log(x.name);
}
// case: dispose_converted_out_of_a_disposable_type_argument
// error: 'v', a 'D' in a call of 'narrowed', can't become a '{ a: Res }', which would take a 'D' apart
// Nor convert it to a type keeping one of its fields.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function narrowed<T extends { a: Res; b: Res }>(v: T): { a: Res } { return v; }
function main() {
  const k = narrowed(new D("n"));
  console.log(k.a.name);
}
// case: dispose_moved_out_of_a_disposable_through_a_redundant_bang_on_a_field
// error: 'h.e!.a' can't be moved out of 'h': 'H' has a '[Symbol.dispose]' method
// A redundant '!' on the way to a field doesn't hide the instance with a disposer the field is read out of.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
class H {
  e: E;
  constructor(k: string) { this.e = { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop H ${this.e.a.name}`); }
}
function main() {
  const h = new H("n");
  const x = h.e!.a;
  console.log(x.name);
}
// case: dispose_generic_body_taking_a_field_of_a_type_argument_apart_dev
// expect: drop object.b
// expect: drop h1
// expect: got object.a
// expect: drop object.a
// expect: drop wide.b
// expect: drop wide.c
// expect: drop h2
// expect: got wide.a
// expect: drop wide.a
// expect: drop h3
// expect: kept class.a class.b
// expect: drop class.a
// expect: drop class.b
// expect: drop h4
// expect: kept count.a count.b
// expect: drop count.a
// expect: drop count.b
// expect: drop local.b
// expect: drop h5
// expect: got local.a
// expect: drop local.a
// expect: drop D whole.a whole.b
// expect: drop whole.a
// expect: drop whole.b
// expect: drop h6
// expect: read whole.a h6
// expect: end
// A generic body that moves a field out of a field of its type parameter, or reads that field
// whole, compiles for a type argument holding an object or an instance with no disposer there,
// and drops the rest once; one that only reads compiles for one holding an instance with a disposer.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function inner<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): Res { return v.d.a; }
function whole<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): { a: Res; b: Res } { return v.d; }
function local<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): Res {
  const d = v.d;
  return d.a;
}
function named<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): string { return v.d.a.name + " " + v.h.name; }
function main() {
  {
    const x = inner({ d: mkE("object"), h: new Res("h1") });
    console.log(`got ${x.name}`);
  }
  {
    const x = inner({ d: { a: new Res("wide.a"), b: new Res("wide.b"), c: new Res("wide.c") }, h: new Res("h2") });
    console.log(`got ${x.name}`);
  }
  {
    const k = whole({ d: new C("class"), h: new Res("h3") });
    console.log(`kept ${k.a.name} ${k.b.name}`);
  }
  {
    const k = whole({ d: { a: new Res("count.a"), b: new Res("count.b"), n: 1 }, h: new Res("h4") });
    console.log(`kept ${k.a.name} ${k.b.name}`);
  }
  {
    const x = local({ d: mkE("local"), h: new Res("h5") });
    console.log(`got ${x.name}`);
  }
  console.log(`read ${named({ d: new D("whole"), h: new Res("h6") })}`);
  console.log("end");
}
// case: dispose_generic_body_taking_a_field_of_a_type_argument_apart_release
// mode: release
// expect: drop object.b
// expect: drop h1
// expect: got object.a
// expect: drop object.a
// expect: drop wide.b
// expect: drop wide.c
// expect: drop h2
// expect: got wide.a
// expect: drop wide.a
// expect: drop h3
// expect: kept class.a class.b
// expect: drop class.a
// expect: drop class.b
// expect: drop h4
// expect: kept count.a count.b
// expect: drop count.a
// expect: drop count.b
// expect: drop local.b
// expect: drop h5
// expect: got local.a
// expect: drop local.a
// expect: drop D whole.a whole.b
// expect: drop whole.a
// expect: drop whole.b
// expect: drop h6
// expect: read whole.a h6
// expect: end
// A generic body that moves a field out of a field of its type parameter, or reads that field
// whole, compiles for a type argument holding an object or an instance with no disposer there,
// and drops the rest once; one that only reads compiles for one holding an instance with a disposer.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
type E = { a: Res; b: Res };
class C {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function mkE(k: string): E { return { a: new Res(k + ".a"), b: new Res(k + ".b") }; }
function inner<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): Res { return v.d.a; }
function whole<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): { a: Res; b: Res } { return v.d; }
function local<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): Res {
  const d = v.d;
  return d.a;
}
function named<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): string { return v.d.a.name + " " + v.h.name; }
function main() {
  {
    const x = inner({ d: mkE("object"), h: new Res("h1") });
    console.log(`got ${x.name}`);
  }
  {
    const x = inner({ d: { a: new Res("wide.a"), b: new Res("wide.b"), c: new Res("wide.c") }, h: new Res("h2") });
    console.log(`got ${x.name}`);
  }
  {
    const k = whole({ d: new C("class"), h: new Res("h3") });
    console.log(`kept ${k.a.name} ${k.b.name}`);
  }
  {
    const k = whole({ d: { a: new Res("count.a"), b: new Res("count.b"), n: 1 }, h: new Res("h4") });
    console.log(`kept ${k.a.name} ${k.b.name}`);
  }
  {
    const x = local({ d: mkE("local"), h: new Res("h5") });
    console.log(`got ${x.name}`);
  }
  console.log(`read ${named({ d: new D("whole"), h: new Res("h6") })}`);
  console.log("end");
}
// case: dispose_moved_out_of_a_disposable_field_of_a_type_argument
// error: 'v.d.a' can't be moved out of 'v.d': 'D', which 'v.d' is in a call of 'inner', has a '[Symbol.dispose]' method
// Nor out of an instance with a disposer that a field of the type argument holds, where the bound has an object type.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function inner<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): Res { return v.d.a; }
function main() {
  const x = inner({ d: new D("n"), h: new Res("h") });
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_field_of_a_type_argument_made_in_place
// error: can't be moved out of '(...).d': 'D', which '(...).d' is in a call of 'inner', has a '[Symbol.dispose]' method
// Nor out of such a field of one a call in the body makes.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function inner<T extends { d: { a: Res; b: Res }; h: Res }>(make: () => T): Res { return make().d.a; }
function main() {
  const x = inner(() => ({ d: new D("n"), h: new Res("h") }));
  console.log(x.name);
}
// case: dispose_converted_out_of_a_disposable_field_of_a_type_argument
// error: 'v.d', a 'D' in a call of 'whole', can't become a '{ a: Res; b: Res }', which would take a 'D' apart
// Reading such a field whole would keep its fields in place of the instance, so that is refused too.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function whole<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): { a: Res; b: Res } { return v.d; }
function main() {
  const k = whole({ d: new D("n"), h: new Res("h") });
  console.log(k.a.name);
}
// case: dispose_local_bound_to_a_disposable_field_of_a_type_argument
// error: 'v.d', a 'D' in a call of 'local', can't become a '{ a: Res; b: Res }', which would take a 'D' apart
// So no local holds one under the bound's type.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function local<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): Res {
  const d = v.d;
  return d.a;
}
function main() {
  const x = local({ d: new D("n"), h: new Res("h") });
  console.log(x.name);
}
// case: dispose_destructured_out_of_a_disposable_field_of_a_type_argument
// error: 'v.d.a' can't be moved out of 'v.d': 'D', which 'v.d' is in a call of 'inner', has a '[Symbol.dispose]' method
// Nor does a pattern take one apart.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function inner<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): Res {
  const { d: { a } } = v;
  return a;
}
function main() {
  const x = inner({ d: new D("n"), h: new Res("h") });
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_field_of_an_object_typed_parameter
// error: 'v.d.a' can't be moved out of 'v.d': 'D', which 'v.d' is in a call of 'inner', has a '[Symbol.dispose]' method
// A parameter with an object type is a type parameter in all but name.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function inner(v: { d: { a: Res; b: Res }; h: Res }): Res { return v.d.a; }
function make(): { d: D; h: Res } { return { d: new D("n"), h: new Res("h") }; }
function main() {
  const x = inner(make());
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_field_in_a_generic_class
// error: 'this.v.d.a' can't be moved out of 'this.v.d': 'D', which 'this.v.d' is in a call of
// Nor does a generic class's method.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
class Holder<T extends { d: { a: Res; b: Res } }> {
  v: T;
  constructor(v: T) { this.v = v; }
  take(this: Own<this>): Res { return this.v.d.a; }
}
function main() {
  const x = new Holder({ d: new D("n") }).take();
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_element_of_a_tuple_type_argument
// error: 't[0].a' can't be moved out of 't[0]': 'D', which 't[0]' is in a call of 'inner', has a '[Symbol.dispose]' method
// A tuple's element is read through the bound as a field is.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function inner<T extends [{ a: Res; b: Res }, i64]>(t: T): Res { return t[0].a; }
function main() {
  const t: [D, i64] = [new D("n"), 1];
  const x = inner(t);
  console.log(x.name);
}
// case: dispose_moved_out_of_a_disposable_optional_field_of_a_type_argument
// error: 'v.d.a' can't be moved out of 'v.d': 'D', which 'v.d' is in a call of 'inner', has a '[Symbol.dispose]' method
// A check that the field is there narrows the bound's type, not what the field holds.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function inner<T extends { d: { a: Res; b: Res } | undefined; h: Res }>(v: T): Res {
  if (v.d !== undefined) return v.d.a;
  return v.h;
}
function main() {
  const d: D | undefined = new D("n");
  const x = inner({ d, h: new Res("h") });
  console.log(x.name);
}
// case: dispose_field_of_a_type_argument_read_whole_leaving_a_field
// error: moving 'v.d', a '{ a: Res; b: Res; c: Res }' in a call of 'whole', as a '{ a: Res; b: Res }' is not supported yet, since nothing would drop its 'c'
// A field of the type argument holding more than the bound names can't be read whole yet: what the bound's type has no field for would be left where nothing drops it.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
function whole<T extends { d: { a: Res; b: Res }; h: Res }>(v: T): { a: Res; b: Res } { return v.d; }
function main() {
  const k = whole({ d: { a: new Res("n.a"), b: new Res("n.b"), c: new Res("n.c") }, h: new Res("h") });
  console.log(k.a.name);
}
// case: dispose_moved_out_of_a_generic_class_with_a_disposer
// error: 'b.v.a' can't be moved out of 'b': 'Box<T>' has a '[Symbol.dispose]' method
// A generic class with a disposer of its own is named as written: no type parameter stands for it.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  b: Res;
  constructor(k: string) { this.a = new Res(k + ".a"); this.b = new Res(k + ".b"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name} ${this.b.name}`); }
}
class Box<T extends { a: Res; b: Res }> {
  v: T;
  constructor(v: T) { this.v = v; }
  [Symbol.dispose](this: Mut<this>): void { console.log("drop Box " + this.v.a.name); }
}
function open<T extends { a: Res; b: Res }>(b: Box<T>): Res { return b.v.a; }
function main() {
  const x = open(new Box({ a: new Res("n.a"), b: new Res("n.b") }));
  console.log(x.name);
}
// case: dispose_disposable_field_of_a_type_argument_made_in_place_read_as_plain_data
// expect: drop D m.a
// expect: drop m.a
// expect: drop m.h
// expect: 2
// expect: drop D p.a
// expect: drop p.a
// expect: drop p.h
// expect: p-again
// expect: end
// Reading a value made in place as a type that copies takes copies, and the value is then dropped whole: its disposer runs once.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k, k + "-again"]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
function made<T extends { d: { names: string[] }; h: Res }>(make: () => T): { names: string[] } { return make().d; }
function passed<T extends { d: { names: string[] }; h: Res }>(v: T): { names: string[] } { return pass(v).d; }
function pass<T>(v: T): T { return v; }
function hold(k: string): { d: D; h: Res } { return { d: new D(k), h: new Res(k + ".h") }; }
function main() {
  const x = made(() => hold("m"));
  console.log(x.names.length);
  const y = passed(hold("p"));
  console.log(y.names[1]);
  console.log("end");
}
// case: dispose_field_of_a_type_argument_read_in_part_leaving_plain_data
// expect: drop p.h
// expect: p.a
// expect: read
// expect: drop k.a
// expect: drop k.h
// expect: k.a
// expect: end
// expect: drop p.a
// The part read moves out of the variable; the strings and the array the bound has no field for are dropped with what is left of it.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "alexander" : "bonifatius"; }
function part<T extends { d: { a: Res }; h: Res }>(v: T): { a: Res } { return v.d; }
function kept<T extends { d: { a: Res }; h: Res }>(v: T): string {
  const d = v.d;
  console.log("read");
  return d.a.name;
}
function main() {
  const k = key();
  const x = part({ d: { a: new Res("p.a"), note: k + "-note", tags: [k + "-tag", k + "-other"] }, h: new Res("p.h") });
  console.log(x.a.name);
  console.log(kept({ d: { a: new Res("k.a"), note: k + "-note", tags: [k + "-tag"] }, h: new Res("k.h") }));
  console.log("end");
}
// case: dispose_disposable_field_of_a_type_argument_read_as_plain_data
// error: 'v.d', a 'D' in a call of 'names', can't become a '{ names: string[] }', which would take a 'D' apart: 'D' has a '[Symbol.dispose]' method
// Moving the field out of a variable would leave nothing for the disposer to run on.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class D {
  a: Res;
  names: string[];
  constructor(k: string) { this.a = new Res(k + ".a"); this.names = [k, k + "-again"]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop D ${this.a.name}`); }
}
function names<T extends { d: { names: string[] }; h: Res }>(v: T): { names: string[] } { return v.d; }
function main() {
  const x = names({ d: new D("n"), h: new Res("n.h") });
  console.log(x.names.length);
}
// case: dispose_field_of_a_type_argument_made_in_place_read_whole_leaving_a_field
// error: moving '(...).d', a '{ a: Res; b: Res; c: Res }' in a call of 'made', as a '{ a: Res; b: Res }' is not supported yet, since nothing would drop its 'c'
// What is never copied is taken out of the value made in place, so the rest of it is dropped without that: a field the bound does not name would be left where nothing drops it.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
function made<T extends { d: { a: Res; b: Res }; h: Res }>(make: () => T): { a: Res; b: Res } { return make().d; }
function main() {
  const x = made(() => ({ d: { a: new Res("n.a"), b: new Res("n.b"), c: new Res("n.c") }, h: new Res("n.h") }));
  console.log(x.a.name);
}
// case: dispose_field_copied_out_of_a_disposable_through_an_unwrap_or_a_cast_dev
// expect: drop Conn 2 k1.r
// expect: drop k1.r
// expect: k1 2 7
// expect: drop Conn 2 k2.r
// expect: drop k2.r
// expect: k2 2 7
// expect: drop Conn 2 k3.r
// expect: drop k3.r
// expect: k3 2 7
// expect: drop Conn 2 k4.r
// expect: drop k4.r
// expect: k4 2 7
// expect: drop Conn 2 k5.r
// expect: drop k5.r
// expect: k5 2 7
// expect: drop Conn 2 k6.r
// expect: drop k6.r
// expect: k6 2 7
// expect: drop Conn 2 k7.r
// expect: drop k7.r
// expect: k7 2 7
// expect: drop Conn 2 k8.r
// expect: drop k8.r
// expect: k8 2 7
// expect: drop Conn 2 k9.r
// expect: drop k9.r
// expect: 2
// expect: drop Conn 2 k10.r
// expect: drop k10.r
// expect: 2
// expect: drop Pool 1 k11.r
// expect: drop k11.r
// expect: k11 1 9
// expect: drop Pool 1 k12.r
// expect: drop k12.r
// expect: 1
// expect: end
// A field read through a '!', a cast or a check that narrowed it, and a field of what one gives, is a copy where what it holds copies: the instance with a disposer it is read out of stays whole, and its disposer runs once.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Pool {
  spare: Addr | undefined;
  r: Res;
  constructor(k: string) { this.spare = { hosts: [k], port: 9 }; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Pool ${this.spare!.hosts.length} ${this.r.name}`); }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "k" : "j"; }
function none(): Addr { return { hosts: [], port: 0 }; }
function optional<T extends { d?: Addr }>(v: T): Addr { return v.d!; }
function unset<T extends { d: Addr | undefined }>(v: T): Addr { return v.d!; }
function checked<T extends { d: Addr | undefined }>(v: T): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function whole<T extends { d: Addr }>(v: T | undefined): Addr { return v!.d; }
function named<T extends { d?: Addr }>(v: T): Addr {
  const x = v.d!;
  return x;
}
function cast<T extends { d: Addr }>(v: T): Addr { return (v as T).d; }
function kept<T extends { d: Addr }>(v: T): Addr { return (v satisfies T).d; }
function either<T extends { d?: Addr }>(v: T): Addr | Res { return v.d!; }
function hosts<T extends { d?: Addr }>(v: T): string[] { return v.d!.hosts; }
function first<T extends Addr>(v: T | undefined): string[] { return v!.hosts; }
function spare<T extends { spare: Addr | undefined }>(p: T): Addr { return p.spare!; }
function spares(p: Pool): string[] { return p.spare!.hosts; }
function show(a: Addr): void { console.log(a.hosts[0], a.hosts.length, a.port); }
function main() {
  const k = key();
  const a: { d?: Conn; h: string } = { d: new Conn(k + "1"), h: k };
  show(optional(a));
  const b: { d: Conn | undefined; h: string } = { d: new Conn(k + "2"), h: k };
  show(unset(b));
  const c: { d: Conn | undefined; h: string } = { d: new Conn(k + "3"), h: k };
  show(checked(c));
  const d: { d: Conn; h: string } | undefined = { d: new Conn(k + "4"), h: k };
  show(whole(d));
  const e: { d?: Conn; h: string } = { d: new Conn(k + "5"), h: k };
  show(named(e));
  const f: { d: Conn; h: string } = { d: new Conn(k + "6"), h: k };
  show(cast(f));
  const g: { d: Conn; h: string } = { d: new Conn(k + "7"), h: k };
  show(kept(g));
  const h: { d?: Conn; h: string } = { d: new Conn(k + "8"), h: k };
  const x = either(h);
  if (!(x instanceof Res)) show(x);
  const i: { d?: Conn; h: string } = { d: new Conn(k + "9"), h: k };
  console.log(hosts(i).length);
  const j: Conn | undefined = new Conn(k + "10");
  console.log(first(j).length);
  show(spare(new Pool(k + "11")));
  console.log(spares(new Pool(k + "12")).length);
  console.log("end");
}
// case: dispose_field_copied_out_of_a_disposable_through_an_unwrap_or_a_cast_release
// mode: release
// expect: drop Conn 2 k1.r
// expect: drop k1.r
// expect: k1 2 7
// expect: drop Conn 2 k2.r
// expect: drop k2.r
// expect: k2 2 7
// expect: drop Conn 2 k3.r
// expect: drop k3.r
// expect: k3 2 7
// expect: drop Conn 2 k4.r
// expect: drop k4.r
// expect: k4 2 7
// expect: drop Conn 2 k5.r
// expect: drop k5.r
// expect: k5 2 7
// expect: drop Conn 2 k6.r
// expect: drop k6.r
// expect: k6 2 7
// expect: drop Conn 2 k7.r
// expect: drop k7.r
// expect: k7 2 7
// expect: drop Conn 2 k8.r
// expect: drop k8.r
// expect: k8 2 7
// expect: drop Conn 2 k9.r
// expect: drop k9.r
// expect: 2
// expect: drop Conn 2 k10.r
// expect: drop k10.r
// expect: 2
// expect: drop Pool 1 k11.r
// expect: drop k11.r
// expect: k11 1 9
// expect: drop Pool 1 k12.r
// expect: drop k12.r
// expect: 1
// expect: end
// A field read through a '!', a cast or a check that narrowed it, and a field of what one gives, is a copy where what it holds copies: the instance with a disposer it is read out of stays whole, and its disposer runs once.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Pool {
  spare: Addr | undefined;
  r: Res;
  constructor(k: string) { this.spare = { hosts: [k], port: 9 }; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Pool ${this.spare!.hosts.length} ${this.r.name}`); }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "k" : "j"; }
function none(): Addr { return { hosts: [], port: 0 }; }
function optional<T extends { d?: Addr }>(v: T): Addr { return v.d!; }
function unset<T extends { d: Addr | undefined }>(v: T): Addr { return v.d!; }
function checked<T extends { d: Addr | undefined }>(v: T): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function whole<T extends { d: Addr }>(v: T | undefined): Addr { return v!.d; }
function named<T extends { d?: Addr }>(v: T): Addr {
  const x = v.d!;
  return x;
}
function cast<T extends { d: Addr }>(v: T): Addr { return (v as T).d; }
function kept<T extends { d: Addr }>(v: T): Addr { return (v satisfies T).d; }
function either<T extends { d?: Addr }>(v: T): Addr | Res { return v.d!; }
function hosts<T extends { d?: Addr }>(v: T): string[] { return v.d!.hosts; }
function first<T extends Addr>(v: T | undefined): string[] { return v!.hosts; }
function spare<T extends { spare: Addr | undefined }>(p: T): Addr { return p.spare!; }
function spares(p: Pool): string[] { return p.spare!.hosts; }
function show(a: Addr): void { console.log(a.hosts[0], a.hosts.length, a.port); }
function main() {
  const k = key();
  const a: { d?: Conn; h: string } = { d: new Conn(k + "1"), h: k };
  show(optional(a));
  const b: { d: Conn | undefined; h: string } = { d: new Conn(k + "2"), h: k };
  show(unset(b));
  const c: { d: Conn | undefined; h: string } = { d: new Conn(k + "3"), h: k };
  show(checked(c));
  const d: { d: Conn; h: string } | undefined = { d: new Conn(k + "4"), h: k };
  show(whole(d));
  const e: { d?: Conn; h: string } = { d: new Conn(k + "5"), h: k };
  show(named(e));
  const f: { d: Conn; h: string } = { d: new Conn(k + "6"), h: k };
  show(cast(f));
  const g: { d: Conn; h: string } = { d: new Conn(k + "7"), h: k };
  show(kept(g));
  const h: { d?: Conn; h: string } = { d: new Conn(k + "8"), h: k };
  const x = either(h);
  if (!(x instanceof Res)) show(x);
  const i: { d?: Conn; h: string } = { d: new Conn(k + "9"), h: k };
  console.log(hosts(i).length);
  const j: Conn | undefined = new Conn(k + "10");
  console.log(first(j).length);
  show(spare(new Pool(k + "11")));
  console.log(spares(new Pool(k + "12")).length);
  console.log("end");
}
// case: dispose_narrowed_field_moved_out_of_a_disposable_type_argument
// error: 'v.d' can't be moved out of 'v': 'Link', which 'T' stands for in a call of 'pick', has a '[Symbol.dispose]' method
// A check that ruled the class out leaves the field's other member where the union holds it, so handing it on would empty a field of an instance whose disposer has yet to run.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function pick<T extends { d: Conn | Addr }>(v: T): Addr {
  if (v.d instanceof Conn) return none();
  return v.d;
}
function main() {
  console.log(pick(new Link("n")).hosts.length);
}
// case: dispose_narrowed_field_moved_out_of_a_disposable_object_typed_parameter
// error: 'v.d' can't be moved out of 'v': 'Link', which '{ d: { hosts: string[]; port: i64 } | Conn }' stands for in a call of 'pick', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function pick(v: { d: Conn | Addr }): Addr {
  if (v.d instanceof Conn) return none();
  return v.d;
}
function main() {
  console.log(pick(new Link("n")).hosts.length);
}
// case: dispose_narrowed_field_of_a_disposable_type_argument_bound_to_a_local
// error: 'v.d' can't be moved out of 'v': 'Link', which 'T' stands for in a call of 'pick', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function pick<T extends { d: Conn | Addr }>(v: T): Addr {
  if (!(v.d instanceof Conn)) {
    const x = v.d;
    return x;
  }
  return none();
}
function main() {
  console.log(pick(new Link("n")).hosts.length);
}
// case: dispose_narrowed_field_moved_out_of_a_disposable_type_argument_in_a_conditional
// error: 'v.d' can't be moved out of 'v': 'Link', which 'T' stands for in a call of 'pick', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function pick<T extends { d: Conn | Addr }>(v: T): Addr { return v.d instanceof Conn ? none() : v.d; }
function main() {
  console.log(pick(new Link("n")).hosts.length);
}
// case: dispose_field_of_a_narrowed_field_moved_out_of_a_disposable_type_argument
// error: 'v.d.hosts' can't be moved out of 'v': 'Link', which 'T' stands for in a call of 'listed', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function listed<T extends { d: Conn | Addr }>(v: T): string[] {
  if (v.d instanceof Conn) return [];
  const hosts = v.d.hosts;
  return hosts;
}
function main() {
  console.log(listed(new Link("n")).length);
}
// case: dispose_narrowed_field_of_a_disposable_type_argument_destructured
// error: 'v.d.hosts' can't be moved out of 'v': 'Link', which 'T' stands for in a call of 'pick', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function pick<T extends { d: Conn | Addr }>(v: T): Addr {
  if (v.d instanceof Conn) return none();
  const { hosts, port } = v.d;
  return { hosts, port };
}
function main() {
  console.log(pick(new Link("n")).hosts.length);
}
// case: dispose_narrowed_field_of_a_disposable_type_argument_moved_into_an_array
// error: 'v.d' can't be moved out of 'v': 'Link', which 'T' stands for in a call of 'listed', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function listed<T extends { d: Conn | Addr }>(v: T): Addr[] {
  if (v.d instanceof Conn) return [];
  return [v.d];
}
function main() {
  console.log(listed(new Link("n")).length);
}
// case: dispose_narrowed_field_moved_out_of_a_disposable_field_of_a_type_argument
// error: 'v.w.d' can't be moved out of 'v.w': 'Link', which 'v.w' is in a call of 'pick', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
function pick<T extends { w: { d: Conn | Addr } }>(v: T): Addr {
  if (v.w.d instanceof Conn) return none();
  return v.w.d;
}
function main() {
  console.log(pick({ w: new Link("n"), k: 1 }).hosts.length);
}
// case: dispose_narrowed_field_moved_out_of_a_disposable_in_a_generic_class
// error: 'this.v.d' can't be moved out of 'this.v': 'Link', which 'T' stands for in a call of 'Box<Link>.open', has a '[Symbol.dispose]' method
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Link {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 5 }; }
  held(): usize { return this.d instanceof Conn ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Link ${this.t} ${this.held()}`); }
}
function none(): Addr { return { hosts: [], port: 0 }; }
class Box<T extends { d: Conn | Addr }> {
  v: T;
  constructor(v: T) { this.v = v; }
  open(this: Own<this>): Addr {
    if (this.v.d instanceof Conn) return none();
    return this.v.d;
  }
}
function main() {
  const b = new Box(new Link("n"));
  console.log(b.open().hosts.length);
}
// case: dispose_field_copied_out_of_a_disposable_through_a_wrapped_unwrap_dev
// expect: drop Conn 2 k1.r
// expect: drop k1.r
// expect: k1 2 7
// expect: drop Conn 2 k2.r
// expect: drop k2.r
// expect: k2 2 7
// expect: drop Conn 2 k3.r
// expect: drop k3.r
// expect: k3 2 7
// expect: drop Conn 2 k4.r
// expect: drop k4.r
// expect: k4 2 7
// expect: drop Pool k5 2
// expect: drop Conn 2 k5.d.r
// expect: drop k5.d.r
// expect: k5.d 2 7
// expect: drop Pool k6 2
// expect: drop Conn 2 k6.d.r
// expect: drop k6.d.r
// expect: k6.d 2 7
// expect: drop Pool k7 2
// expect: drop Conn 2 k7.d.r
// expect: drop k7.d.r
// expect: k7.d 2 7
// expect: drop Pool k8 2
// expect: drop Conn 2 k8.d.r
// expect: drop k8.d.r
// expect: k8.d 2 7
// expect: drop Spare k9 2
// expect: k9 2 9
// expect: drop Spare k10 2
// expect: k10 2 9
// expect: drop Spare k11 2
// expect: k11 2 9
// expect: drop Spare k12 2
// expect: k12 2 9
// expect: end
// A '!' or a narrowing 'as' gives a copy of what it unwraps however many 'satisfies' or widening 'as' stand between it and the field, so the instance with a disposer the field is read out of stays whole and its disposer runs once.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Pool {
  d: Conn | undefined;
  t: string;
  constructor(t: string) { this.t = t; this.d = new Conn(t + ".d"); }
  held(): usize { return this.d === undefined ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Pool ${this.t} ${this.held()}`); }
}
class Spare {
  d: Addr | undefined;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 9 }; }
  held(): usize { return this.d === undefined ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Spare ${this.t} ${this.held()}`); }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "k" : "j"; }
function none(): Addr { return { hosts: [], port: 0 }; }
function show(a: Addr): void { console.log(a.hosts[0], a.hosts.length, a.port); }
function kept<T extends { d?: Addr }>(v: T): Addr { return (v.d satisfies Addr | undefined)!; }
function cast<T extends { d?: Addr }>(v: T): Addr { return (v.d as Addr | undefined)!; }
function picked<T extends { d?: Addr }>(v: T): Addr { return (v.d satisfies Addr | undefined) as Addr; }
function named<T extends { d?: Addr }>(v: T): Addr {
  const x = (v.d satisfies Addr | undefined)!;
  return x;
}
function keptSet<T extends { d: Addr | undefined }>(v: T): Addr { return (v.d satisfies Addr | undefined)!; }
function castSet<T extends { d: Addr | undefined }>(v: T): Addr { return (v.d as Addr | undefined)!; }
function pickedSet<T extends { d: Addr | undefined }>(v: T): Addr { return (v.d satisfies Addr | undefined) as Addr; }
function namedSet<T extends { d: Addr | undefined }>(v: T): Addr {
  const x = (v.d satisfies Addr | undefined)!;
  return x;
}
function main() {
  const k = key();
  const a: { d?: Conn; h: string } = { d: new Conn(k + "1"), h: k };
  show(kept(a));
  const b: { d?: Conn; h: string } = { d: new Conn(k + "2"), h: k };
  show(cast(b));
  const c: { d?: Conn; h: string } = { d: new Conn(k + "3"), h: k };
  show(picked(c));
  const d: { d?: Conn; h: string } = { d: new Conn(k + "4"), h: k };
  show(named(d));
  show(keptSet(new Pool(k + "5")));
  show(castSet(new Pool(k + "6")));
  show(pickedSet(new Pool(k + "7")));
  show(namedSet(new Pool(k + "8")));
  show(keptSet(new Spare(k + "9")));
  show(castSet(new Spare(k + "10")));
  show(pickedSet(new Spare(k + "11")));
  show(namedSet(new Spare(k + "12")));
  console.log("end");
}
// case: dispose_field_copied_out_of_a_disposable_through_a_wrapped_unwrap_release
// mode: release
// expect: drop Conn 2 k1.r
// expect: drop k1.r
// expect: k1 2 7
// expect: drop Conn 2 k2.r
// expect: drop k2.r
// expect: k2 2 7
// expect: drop Conn 2 k3.r
// expect: drop k3.r
// expect: k3 2 7
// expect: drop Conn 2 k4.r
// expect: drop k4.r
// expect: k4 2 7
// expect: drop Pool k5 2
// expect: drop Conn 2 k5.d.r
// expect: drop k5.d.r
// expect: k5.d 2 7
// expect: drop Pool k6 2
// expect: drop Conn 2 k6.d.r
// expect: drop k6.d.r
// expect: k6.d 2 7
// expect: drop Pool k7 2
// expect: drop Conn 2 k7.d.r
// expect: drop k7.d.r
// expect: k7.d 2 7
// expect: drop Pool k8 2
// expect: drop Conn 2 k8.d.r
// expect: drop k8.d.r
// expect: k8.d 2 7
// expect: drop Spare k9 2
// expect: k9 2 9
// expect: drop Spare k10 2
// expect: k10 2 9
// expect: drop Spare k11 2
// expect: k11 2 9
// expect: drop Spare k12 2
// expect: k12 2 9
// expect: end
// A '!' or a narrowing 'as' gives a copy of what it unwraps however many 'satisfies' or widening 'as' stand between it and the field, so the instance with a disposer the field is read out of stays whole and its disposer runs once.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Pool {
  d: Conn | undefined;
  t: string;
  constructor(t: string) { this.t = t; this.d = new Conn(t + ".d"); }
  held(): usize { return this.d === undefined ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Pool ${this.t} ${this.held()}`); }
}
class Spare {
  d: Addr | undefined;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 9 }; }
  held(): usize { return this.d === undefined ? 0 : this.d.hosts.length; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Spare ${this.t} ${this.held()}`); }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "k" : "j"; }
function none(): Addr { return { hosts: [], port: 0 }; }
function show(a: Addr): void { console.log(a.hosts[0], a.hosts.length, a.port); }
function kept<T extends { d?: Addr }>(v: T): Addr { return (v.d satisfies Addr | undefined)!; }
function cast<T extends { d?: Addr }>(v: T): Addr { return (v.d as Addr | undefined)!; }
function picked<T extends { d?: Addr }>(v: T): Addr { return (v.d satisfies Addr | undefined) as Addr; }
function named<T extends { d?: Addr }>(v: T): Addr {
  const x = (v.d satisfies Addr | undefined)!;
  return x;
}
function keptSet<T extends { d: Addr | undefined }>(v: T): Addr { return (v.d satisfies Addr | undefined)!; }
function castSet<T extends { d: Addr | undefined }>(v: T): Addr { return (v.d as Addr | undefined)!; }
function pickedSet<T extends { d: Addr | undefined }>(v: T): Addr { return (v.d satisfies Addr | undefined) as Addr; }
function namedSet<T extends { d: Addr | undefined }>(v: T): Addr {
  const x = (v.d satisfies Addr | undefined)!;
  return x;
}
function main() {
  const k = key();
  const a: { d?: Conn; h: string } = { d: new Conn(k + "1"), h: k };
  show(kept(a));
  const b: { d?: Conn; h: string } = { d: new Conn(k + "2"), h: k };
  show(cast(b));
  const c: { d?: Conn; h: string } = { d: new Conn(k + "3"), h: k };
  show(picked(c));
  const d: { d?: Conn; h: string } = { d: new Conn(k + "4"), h: k };
  show(named(d));
  show(keptSet(new Pool(k + "5")));
  show(castSet(new Pool(k + "6")));
  show(pickedSet(new Pool(k + "7")));
  show(namedSet(new Pool(k + "8")));
  show(keptSet(new Spare(k + "9")));
  show(castSet(new Spare(k + "10")));
  show(pickedSet(new Spare(k + "11")));
  show(namedSet(new Spare(k + "12")));
  console.log("end");
}
// case: dispose_checked_field_copied_out_of_a_disposable_storing_it_as_one_member_dev
// expect: drop Route k1 2
// expect: k1 2 9
// expect: drop Route k2 2
// expect: k2 2 9
// expect: drop Route k3 2
// expect: k3 2 9
// expect: drop Route k4 2
// expect: 2
// expect: drop Route k5 2
// expect: k5 2 9
// expect: drop Route k6 2
// expect: k6 2 9
// expect: end
// A field checked against a union its bound gives it, in an instance that stores it as one member alone, is read out as a copy, so the instance stays whole for its disposer.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Route {
  d: Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 9 }; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Route ${this.t} ${this.d.hosts.length}`); }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "k" : "j"; }
function none(): Addr { return { hosts: [], port: 0 }; }
function show(a: Addr): void { console.log(a.hosts[0], a.hosts.length, a.port); }
function checked<T extends { d: Addr | undefined }>(v: T): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function optional<T extends { d?: Addr }>(v: T): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function chosen<T extends { d: Addr | undefined }>(v: T): Addr { return v.d !== undefined ? v.d : none(); }
function hosts<T extends { d: Addr | undefined }>(v: T): string[] {
  if (v.d !== undefined) return v.d.hosts;
  return [];
}
function typed<T extends { d: Addr | string }>(v: T): Addr {
  if (typeof v.d !== "string") return v.d;
  return none();
}
function implicit(v: { d: Addr | undefined }): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function main() {
  const k = key();
  show(checked(new Route(k + "1")));
  show(optional(new Route(k + "2")));
  show(chosen(new Route(k + "3")));
  console.log(hosts(new Route(k + "4")).length);
  show(typed(new Route(k + "5")));
  show(implicit(new Route(k + "6")));
  console.log("end");
}
// case: dispose_checked_field_copied_out_of_a_disposable_storing_it_as_one_member_release
// mode: release
// expect: drop Route k1 2
// expect: k1 2 9
// expect: drop Route k2 2
// expect: k2 2 9
// expect: drop Route k3 2
// expect: k3 2 9
// expect: drop Route k4 2
// expect: 2
// expect: drop Route k5 2
// expect: k5 2 9
// expect: drop Route k6 2
// expect: k6 2 9
// expect: end
// A field checked against a union its bound gives it, in an instance that stores it as one member alone, is read out as a copy, so the instance stays whole for its disposer.
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class Conn {
  port: i64;
  hosts: string[];
  r: Res;
  constructor(k: string) { this.port = 7; this.hosts = [k, k + "-2"]; this.r = new Res(k + ".r"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Conn ${this.hosts.length} ${this.r.name}`); }
}
type Addr = { hosts: string[]; port: i64 };
class Route {
  d: Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "-2"], port: 9 }; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Route ${this.t} ${this.d.hosts.length}`); }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "k" : "j"; }
function none(): Addr { return { hosts: [], port: 0 }; }
function show(a: Addr): void { console.log(a.hosts[0], a.hosts.length, a.port); }
function checked<T extends { d: Addr | undefined }>(v: T): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function optional<T extends { d?: Addr }>(v: T): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function chosen<T extends { d: Addr | undefined }>(v: T): Addr { return v.d !== undefined ? v.d : none(); }
function hosts<T extends { d: Addr | undefined }>(v: T): string[] {
  if (v.d !== undefined) return v.d.hosts;
  return [];
}
function typed<T extends { d: Addr | string }>(v: T): Addr {
  if (typeof v.d !== "string") return v.d;
  return none();
}
function implicit(v: { d: Addr | undefined }): Addr {
  if (v.d !== undefined) return v.d;
  return none();
}
function main() {
  const k = key();
  show(checked(new Route(k + "1")));
  show(optional(new Route(k + "2")));
  show(chosen(new Route(k + "3")));
  console.log(hosts(new Route(k + "4")).length);
  show(typed(new Route(k + "5")));
  show(implicit(new Route(k + "6")));
  console.log("end");
}

// case: dispose_checked_field_of_checked_holder_below_type_parameter
// error: reaching the field 'd' through a type parameter, in a value held as one of several types, is not supported yet
type Inner = { d: string[] | i64; k: string };
type Outer = { w: Inner | undefined; t: string };
function key(): string { return "al"; }
function names<T extends { w: { d: string[] | i64 } | undefined }>(v: T): string[] {
  if (v.w === undefined) return [];
  if (typeof v.w.d !== "number") return v.w.d;
  return [];
}
function main() {
  const k = key();
  const full: Outer = { w: { d: [k, k + "2"], k }, t: k };
  const empty: Outer = { w: undefined, t: k };
  console.log(names(full).length);
  console.log(names(empty).length);
  console.log("end");
}

// case: dispose_checked_field_of_union_of_disposables_below_type_parameter
// error: reaching the field 'd' through a type parameter, in a value held as one of several types, is not supported yet
class Conn {
  id: i64;
  constructor() { this.id = 7; }
  [Symbol.dispose](this: Mut<this>): void { console.log("drop Conn"); }
}
type Addr = { hosts: string[]; port: i64 };
class Route {
  d: Conn | Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t, t + "2"], port: 5 }; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Route ${this.t} ${this.d instanceof Conn ? 0 : this.d.hosts.length}`); }
}
class Fixed {
  d: Addr;
  t: string;
  constructor(t: string) { this.t = t; this.d = { hosts: [t], port: 5 }; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Fixed ${this.t} ${this.d.hosts.length}`); }
}
function key(): string { return "al"; }
function none(): Addr { return { hosts: [], port: 0 }; }
function addr<T extends { d: Conn | Addr }>(v: T): Addr {
  if (v.d instanceof Conn) return none();
  return v.d;
}
function pick(first: boolean): Route | Fixed {
  return first ? new Route(key()) : new Fixed(key());
}
function main() {
  console.log(addr(pick(true)).hosts.length);
  console.log(addr(pick(false)).hosts.length);
  console.log("end");
}

// case: dispose_field_below_type_parameter_in_holder_of_several_types
// error: reaching the field 'd' through a type parameter, in a value held as one of several types, is not supported yet; use it where the value has its own type, not a type parameter's
type Addr = { hosts: string[]; port: i64 };
type Named = { d: { name: string; hosts: string[]; port: i64 }; x: string };
type Plain = { d: Addr; y: i64 };
type Holder = { w: Named | Plain; t: string };
function port<T extends { w: { d: Addr } }>(v: T): i64 {
  return v.w.d.port;
}
function main() {
  const h: Holder = { w: { d: { hosts: ["a"], port: 6 }, y: 3 }, t: "t" };
  console.log(port(h));
}

// case: dispose_field_moved_below_type_parameter_out_of_union_of_disposables
// error: reaching the field 'd' through a type parameter, in a value held as one of several types, is not supported yet
class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
class First {
  d: Conn | undefined;
  constructor() { this.d = new Conn("first"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop First ${this.d === undefined ? "emptied" : "whole"}`); }
}
class Second {
  d: Conn | undefined;
  constructor() { this.d = new Conn("second"); }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop Second ${this.d === undefined ? "emptied" : "whole"}`); }
}
function conn<T extends { d: Conn | undefined }>(v: T): Conn {
  if (v.d !== undefined) return v.d;
  return new Conn("none");
}
function pick(first: boolean): First | Second {
  return first ? new First() : new Second();
}
function main() {
  console.log(conn(pick(true)).name);
  console.log(conn(pick(false)).name);
}

// case: dispose_field_assigned_below_type_parameter_in_checked_holder
// error: reaching the field 'd' through a type parameter, in a value held as one of several types, is not supported yet; use it where the value has its own type, not a type parameter's
type Addr = { hosts: string[]; port: i64 };
type Inner = { d: Addr | undefined; k: string };
type Outer = { w: Inner | undefined; t: string };
function clear<T extends { w: { d: Addr | undefined } | undefined }>(v: Mut<T>): boolean {
  if (v.w === undefined) return false;
  if (v.w.d !== undefined) {
    v.w.d = undefined;
    return true;
  }
  return false;
}
function main() {
  let o: Outer = { w: { d: { hosts: ["a"], port: 5 }, k: "k" }, t: "t" };
  console.log(clear(o));
}

// case: dispose_large_async_frame
// A frame holding large values and the frames it awaits drops each once, last made first, however
// the function ends.
// expect: dropped first.y
// expect: dropped first.x
// expect: dropped second.y
// expect: dropped second.x
// expect: dropped outer.moved
// expect: dropped outer.a
// expect: 12
// expect: dropped first.y
// expect: dropped first.x
// expect: dropped second.y
// expect: dropped second.x
// expect: dropped outer.moved
// expect: dropped outer.a
// expect: second failed
class Guard {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(`dropped ${this.name}`);
  }
}

type Row = {
  a: Guard;
  b: string[];
  c: f64;
  d: f64;
  e: f64;
  f: f64;
  g: f64;
  h: f64;
  i: f64;
  j: f64;
  k: f64;
  l: f64;
  m: f64;
  n: f64;
  o: f64;
};

const row = (name: string): Row => ({
  a: new Guard(name),
  b: [name, name],
  c: 1,
  d: 2,
  e: 3,
  f: 4,
  g: 5,
  h: 6,
  i: 7,
  j: 8,
  k: 9,
  l: 10,
  m: 11,
  n: 12,
  o: 13,
});

async function inner(name: string, fail: boolean): Promise<i64> throws Error {
  const x = row(`${name}.x`);
  const y = row(`${name}.y`);
  await sleep(1);
  if (fail) throw new Error(`${name} failed`);
  return (x.b.length + y.b.length) as i64;
}

async function outer(fail: boolean): Promise<i64> throws Error {
  const a = row("outer.a");
  let moved = row("outer.moved");
  const n = await inner("first", false);
  const taken = moved;
  const m = await inner("second", fail);
  return n + m + (a.b.length as i64) + (taken.b.length as i64);
}

async function main() {
  for (const fail of [false, true]) {
    try {
      const n = await outer(fail);
      console.log(n);
    } catch (e) {
      console.log(e.message);
    }
  }
}


// case: dispose_large_async_frame_panics
// A disposer that panics as a large frame is dropped leaves nothing to drop twice.
// expect: dropped first.y
// expect: dropped first.x
// expect: dropped second.y
// expect: dropped second.x
// expect: dropped outer.moved
// expect: dropped outer.a
// panic: index out of bounds: the len is 0 but the index is 0
class Guard {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(`dropped ${this.name}`);
    if (this.name === "outer.moved") {
      const none: i64[] = [];
      console.log(none[0]!);
    }
  }
}

type Row = {
  z: Guard;
  b: string[];
  c: f64;
  d: f64;
  e: f64;
  f: f64;
  g: f64;
  h: f64;
  i: f64;
  j: f64;
  k: f64;
  l: f64;
  m: f64;
  n: f64;
  o: f64;
};

const row = (name: string): Row => ({
  z: new Guard(name),
  b: [name, name],
  c: 1,
  d: 2,
  e: 3,
  f: 4,
  g: 5,
  h: 6,
  i: 7,
  j: 8,
  k: 9,
  l: 10,
  m: 11,
  n: 12,
  o: 13,
});

async function inner(name: string, fail: boolean): Promise<i64> throws Error {
  const x = row(`${name}.x`);
  const y = row(`${name}.y`);
  await sleep(1);
  if (fail) throw new Error(`${name} failed`);
  return (x.b.length + y.b.length) as i64;
}

async function outer(fail: boolean): Promise<i64> throws Error {
  const a = row("outer.a");
  let moved = row("outer.moved");
  const n = await inner("first", false);
  const taken = moved;
  const m = await inner("second", fail);
  return n + m + (a.b.length as i64) + (taken.b.length as i64);
}

async function main() {
  try {
    const n = await outer(false);
    console.log(n);
  } catch (e) {
    console.log(e.message);
  }
}

// case: dispose_large_async_frame_ir
// Each way out of an async function empties a large place by one call, and its frame's type is
// named, so the IR doesn't grow with the frame's size at each.
// mode: llvm
// ir: call void @fsh.clear.
// ir: %"<f.
class Guard {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(`dropped ${this.name}`);
  }
}

type Row = {
  a: Guard;
  b: string[];
  c: f64;
  d: f64;
  e: f64;
  f: f64;
  g: f64;
  h: f64;
  i: f64;
  j: f64;
  k: f64;
  l: f64;
  m: f64;
  n: f64;
  o: f64;
};

const row = (name: string): Row => ({
  a: new Guard(name),
  b: [name, name],
  c: 1,
  d: 2,
  e: 3,
  f: 4,
  g: 5,
  h: 6,
  i: 7,
  j: 8,
  k: 9,
  l: 10,
  m: 11,
  n: 12,
  o: 13,
});

async function inner(name: string, fail: boolean): Promise<i64> throws Error {
  const x = row(`${name}.x`);
  const y = row(`${name}.y`);
  await sleep(1);
  if (fail) throw new Error(`${name} failed`);
  return (x.b.length + y.b.length) as i64;
}

async function outer(fail: boolean): Promise<i64> throws Error {
  const a = row("outer.a");
  let moved = row("outer.moved");
  const n = await inner("first", false);
  const taken = moved;
  const m = await inner("second", fail);
  return n + m + (a.b.length as i64) + (taken.b.length as i64);
}

async function main() {
  for (const fail of [false, true]) {
    try {
      const n = await outer(fail);
      console.log(n);
    } catch (e) {
      console.log(e.message);
    }
  }
}

// case: dispose_panics_and_the_rest_are_disposed
// expect: made a
// expect: drop a
// expect: drop b
// expect: drop c
// expect: caught bad
class A {
  name: string;
  bad: boolean;
  constructor(name: string, bad: boolean) { this.name = name; this.bad = bad; }
  [Symbol.dispose]() {
    console.log("drop", this.name);
    if (this.bad) panic("bad");
  }
}
type R = { a: A; b: A; c: A };
async function work(): Promise<void> {
  const r: R = { a: new A("a", true), b: new A("b", false), c: new A("c", false) };
  console.log("made", r.a.name);
}
async function main() {
  try { await spawn(work()).join(); } catch (e) { console.log("caught", e.message); }
}
// case: dispose_in_a_generator_held_in_dyn
class Res {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose ${this.name}`); }
}
async function* counts(name: string): AsyncGenerator<i64> {
  using _res = new Res(name);
  yield 1;
  yield 2;
}
async function first(all: Dyn<AsyncGenerator<i64>>): Promise<void> {
  let source = all;
  const x = await source.next();
  if (x.done === false) console.log(x.value);
}
async function main() {
  await first(counts("left early"));
  let whole: Dyn<AsyncGenerator<i64>> = counts("read whole");
  for await (const n of whole) console.log(n);
}
// expect: 1
// expect: dispose left early
// expect: 1
// expect: 2
// expect: dispose read whole
// case: dispose_moved_out_of_a_lent_value
// error: dispose_moved_out_of_a_lent_value.fsh:12:13: error[E0202]: '(...).r' can't be moved out of '(...)', which only borrows it
class Res {
  name = "r";
  [Symbol.dispose](): void {}
}
type Held = { r: Res };
function lent(h: Ref<Held>): Ref<Held> {
  return h;
}
function main() {
  const h: Held = { r: new Res() };
  const a = lent(h).r;
  console.log(a.name);
}
// case: dispose_moved_out_of_a_made_array
// error: dispose_moved_out_of_a_made_array.fsh:11:13: error[E0202]: '(...)[0]!.r' can't be moved out of its array
class Res {
  name = "r";
  [Symbol.dispose](): void {}
}
type Held = { r: Res };
function many(): Held[] {
  return [{ r: new Res() }];
}
function main() {
  const b = many()[0]!.r;
  console.log(b.name);
}
// case: dispose_reads_a_tested_part_after_a_return
// error: matched value doesn't live long enough: 'zs' still borrows it after the 'if' ends
class Shown {
  constructor(public zs: Mut<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.zs);
  }
}
type U = { k: "a"; v: string[] } | { k: "b" };
function main(): void {
  const u: U = { k: "a", v: ["a"] };
  const r = new Rc({ i: { u } });
  let zs: Ref<string>[] = [];
  using _shown = new Shown(zs);
  if (r.i.u matches { k: "a", v }) {
    zs.push(v[0]);
    return;
  }
}
// case: dispose_reads_a_block_binding
// error: 'v' doesn't live long enough: 'zs' still borrows it after its block ends
class Shown {
  constructor(public zs: Mut<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.zs);
  }
}
function main(): void {
  let zs: Ref<string>[] = [];
  using _shown = new Shown(zs);
  {
    const v = "a".repeat(30);
    zs.push(v);
  }
}
// case: dispose_reads_a_block_binding_after_a_break
// error: 'v' doesn't live long enough: 'zs' still borrows it after its block ends
class Shown {
  constructor(public zs: Mut<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.zs);
  }
}
function main(): void {
  let zs: Ref<string>[] = [];
  const _shown = new Shown(zs);
  while (true) {
    const v = "a".repeat(30);
    zs.push(v);
    break;
  }
}
// case: dispose_reads_a_block_binding_after_a_throw
// error: 'v' doesn't live long enough: 'zs' still borrows it after its block ends
class Shown {
  constructor(public zs: Mut<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.zs);
  }
}
function fails(n: usize): void throws Error {
  if (n > 0) throw new Error("failed");
}
function kept(): void throws Error {
  let zs: Ref<string>[] = [];
  using _shown = new Shown(zs);
  {
    const v = "a".repeat(30);
    zs.push(v);
    fails(v.length);
    zs = [];
  }
}
function main(): void {
  try {
    kept();
  } catch (e) {
    console.log(e.message);
  }
}
// case: dispose_reads_a_variable_declared_later
// error: 'v' doesn't live long enough: 'zs' still borrows it after its block ends
class Shown {
  constructor(public zs: Mut<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.zs);
  }
}
function main(): void {
  let zs: Ref<string>[] = [];
  using _shown = new Shown(zs);
  const v = "a".repeat(30);
  zs.push(v);
}
// case: dispose_reads_what_outlives_it
// expect: [ 'a' ]
// expect: []
// expect: 1
// expect: []
class Shown {
  constructor(public zs: Mut<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.zs);
  }
}
function main(): void {
  const v = "a".repeat(1);
  let zs: Ref<string>[] = [];
  {
    using _shown = new Shown(zs);
    zs.push(v);
  }
  let ys: Ref<string>[] = [];
  using _shown = new Shown(ys);
  {
    const w = "b".repeat(1);
    ys.push(w);
    ys = [];
  }
  let xs: Ref<string>[] = [];
  const moved = new Shown(xs);
  if (v.length > 0) gone(moved);
  else gone(moved);
  {
    const w = "c".repeat(1);
    xs.push(w);
    console.log(xs.length);
  }
}
function gone(_shown: Shown): void {}
// case: await_using_reads_a_variable_declared_later
// error: 'v' doesn't live long enough: 'zs' still borrows it after its block ends
type Kept = Ref<string>[];
class Shown {
  constructor(public zs: Mut<Kept>) {}
  async [Symbol.asyncDispose](): Promise<void> {
    console.log(this.zs);
  }
}
async function main(): Promise<void> {
  let zs: Kept = [];
  await using _shown = new Shown(zs);
  const v = "a".repeat(30);
  zs.push(v);
}
// case: await_using_reads_a_name_of_a_match_arm
// error: 'v[...]' doesn't live long enough: 'zs' still borrows it after its block ends
// error: '_shown' is disposed after that, and its '[Symbol.asyncDispose]' may still read it; declare '_shown' after what it reads
type Kept = Ref<string>[];
class Shown {
  constructor(public zs: Mut<Kept>) {}
  async [Symbol.asyncDispose](): Promise<void> {
    console.log(this.zs);
  }
}
async function main(): Promise<void> {
  let zs: Kept = [];
  await using _shown = new Shown(zs);
  match (["a".repeat(30)]) {
    case v => {
      zs.push(v[0]);
    },
  };
}
// case: await_using_reads_a_caught_error
// error: doesn't live long enough: 'zs' still borrows it after its block ends
type Kept = Ref<string>[];
class Shown {
  constructor(public zs: Mut<Kept>) {}
  async [Symbol.asyncDispose](): Promise<void> {
    console.log(this.zs);
  }
}
function fails(): void throws Error {
  throw new Error("a".repeat(30));
}
async function main(): Promise<void> {
  let zs: Kept = [];
  await using _shown = new Shown(zs);
  try {
    fails();
  } catch (e) {
    zs.push(e.message);
  }
}
// case: await_using_reads_a_block_binding_after_a_throw
// error: 'v' doesn't live long enough: 'zs' still borrows it after its block ends
type Kept = Ref<string>[];
class Shown {
  constructor(public zs: Mut<Kept>) {}
  async [Symbol.asyncDispose](): Promise<void> {
    console.log(this.zs);
  }
}
async function kept(): Promise<void> throws Error {
  let zs: Kept = [];
  await using _shown = new Shown(zs);
  {
    const v = "a".repeat(30);
    zs.push(v);
    throw new Error("left");
  }
}
async function main(): Promise<void> {
  try {
    await kept();
  } catch (e) {
    console.log(e.message);
  }
}
// case: await_using_reads_what_outlives_it
// expect: [ 'a' ]
// expect: []
// expect: [ 'a' ]
type Kept = Ref<string>[];
class Shown {
  constructor(public zs: Mut<Kept>) {}
  async [Symbol.asyncDispose](): Promise<void> {
    console.log(this.zs);
  }
}
async function main(): Promise<void> {
  const v = "a".repeat(1);
  let zs: Kept = [];
  await using _outer = new Shown(zs);
  zs.push(v);
  {
    let ys: Kept = [];
    await using _shown = new Shown(ys);
    ys.push(v);
  }
  let xs: Kept = [];
  await using _emptied = new Shown(xs);
  {
    const w = "d".repeat(1);
    xs.push(w);
    xs = [];
  }
}
// case: dispose_reads_a_list_emptied_first
// expect: 1
// expect: 0
class Held {
  zs: Ref<string>[] = [];
  add(this: Mut<this>, z: Ref<string>): void {
    this.zs.push(z);
  }
  [Symbol.dispose](): void {
    console.log(this.zs.length);
  }
}
function main(): void {
  let held = new Held();
  const v = "a".repeat(30);
  held.add(v);
  console.log(held.zs.length);
  held.zs = [];
}
// case: dispose_reads_a_list_beside_one_emptied
// error: 'v' doesn't live long enough: 'held' still borrows it after its block ends
class Held {
  zs: Ref<string>[] = [];
  ys: Ref<string>[] = [];
  add(this: Mut<this>, z: Ref<string>): void {
    this.ys.push(z);
  }
  [Symbol.dispose](): void {
    console.log(this.ys, this.zs.length);
  }
}
function main(): void {
  let held = new Held();
  const v = "a".repeat(30);
  held.add(v);
  held.zs = [];
}
// case: await_using_reads_a_match_name_when_an_error_is_caught
// error: matched value doesn't live long enough: 'zs' still borrows it after the 'if' ends
type Kept = Ref<string>[];
class Shown {
  constructor(public zs: Mut<Kept>) {}
  async [Symbol.asyncDispose](): Promise<void> {
    console.log(this.zs);
  }
}
async function main(): Promise<void> {
  const held = new Rc<{ v: string[] | null }>({ v: ["a".repeat(30)] });
  let zs: Kept = [];
  try {
    await using _shown = new Shown(zs);
    if (held.v matches Some(v)) {
      zs.push(v[0]);
      throw new Error("left");
    }
  } catch (e) {
    console.log(e.message);
  }
}
// case: dispose_reads_a_list_filled_again_from_itself
// error: 'v' doesn't live long enough: 'held' still borrows it after its block ends
class Held {
  zs: Ref<string>[] = [];
  add(this: Mut<this>, z: Ref<string>): void {
    this.zs.push(z);
  }
  [Symbol.dispose](): void {
    console.log(this.zs);
  }
}
function main(): void {
  let held = new Held();
  const v = "a".repeat(30);
  held.add(v);
  held.zs = held.zs.slice();
}
// case: dispose_cancelled_reads_its_frame
// expect: first
// expect: second
// expect: 1
// expect: third
// expect: done
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}

async function local(): Promise<void> {
  const text: string = "first";
  using note = new Note(text);
  await sleep(100);
  console.log(note.text);
}

async function given(note: Note): Promise<void> {
  await sleep(100);
  console.log(note.text);
}

async function lends(): Promise<void> {
  const text: string = "second";
  await given(new Note(text));
  console.log(text);
}

function* closing(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

async function loops(): Promise<void> {
  const text: string = "third";
  for (const n of closing(text)) {
    console.log(n);
    await sleep(100);
  }
}

async function main(): Promise<void> {
  await Promise.race([local(), sleep(10)]);
  await Promise.race([lends(), sleep(10)]);
  await Promise.race([loops(), sleep(10)]);
  console.log("done");
}
// case: dispose_cancelled_newest_first
// expect: c
// expect: b
// expect: a
class Named {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log(this.name);
  }
}

async function work(): Promise<void> {
  using a = new Named("a");
  using b = new Named("b");
  {
    using c = new Named("c");
    await sleep(100);
    console.log(a.name, b.name, c.name);
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}
// case: dispose_after_what_it_reads_cancelled
// error: 'v[...]' doesn't live long enough: 'note' still borrows it after its block ends
// error: 'note' is dropped after that, and its '[Symbol.dispose]' may still read it
// error: a task cancelled at this 'await' leaves from here
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}

async function work(): Promise<void> {
  const text: string = "outer";
  let note = new Note(text);
  {
    const v = ["value".repeat(9)];
    note = new Note(v[0]);
    await sleep(100);
    note = new Note(text);
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}
// case: dispose_after_what_it_reads
// error: 'v[...]' doesn't live long enough: 'note' still borrows it after its block ends
// error: 'note' is dropped after that, and its '[Symbol.dispose]' may still read it
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}

function main(): void {
  const text: string = "outer";
  let note = new Note(text);
  {
    const v = ["value".repeat(9)];
    note = new Note(v[0]);
  }
}
// case: dispose_after_what_it_reads_on_break
// error: 'text' doesn't live long enough: 'note' still borrows it after its block ends
// error: 'note' is dropped after that, and its '[Symbol.dispose]' may still read it
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}

function main(): void {
  const first: string = "first";
  let note = new Note(first);
  for (let i = 0; i < 3; i++) {
    const text = `text ${i}`;
    note = new Note(text);
    if (i === 1) break;
    note = new Note(first);
  }
}
// case: dispose_replaced_before_what_it_reads_goes
// expect: first
// expect: caught
// expect: text
// expect: first
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}

function fails(): void throws Error {
  throw new Error("no");
}

function main(): void {
  const first: string = "first";
  let note = new Note(first);
  {
    const text = ["text"];
    try {
      note = new Note(text[0]);
      fails();
    } catch (e) {
      console.log("caught");
    }
    note = new Note(first);
  }
}
// case: dispose_reads_an_element_of_a_grown_array
// error: cannot change 'zs' while 'note' borrows 'zs[...]' and is used later
// error: 'note' is dropped at the end of its block, and its '[Symbol.dispose]' may still read 'zs[...]'
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}
function main(): void {
  let zs = ["a".repeat(30)];
  const note = new Note(zs[0]);
  for (let i = 0; i < 20; i++) zs.push("b".repeat(30));
  console.log(zs.length);
}
// case: dispose_reads_a_part_a_call_gave
// error: cannot change 'zs' while 'note' borrows 'zs' and is used later
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}
function first(xs: Ref<string[]>): Ref<string> {
  return xs[0]!;
}
function main(): void {
  let zs = ["a".repeat(30)];
  const note = new Note(first(zs));
  zs.push("b".repeat(30));
}
// case: dispose_reads_a_narrowed_value_replaced
// error: cannot change 'u' while 'note' borrows 'u' and is used later
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}
function main(): void {
  let u: string | i64 = "a".repeat(30);
  if (typeof u === "string") {
    const note = new Note(u);
    u = 3;
  }
}
// case: dispose_changes_what_an_older_disposer_reads
// error: 'zs' can't stay borrowed by 'note', since a value dropped before that borrow ends may change it
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log(this.text);
  }
}
class Log {
  constructor(public lines: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    for (let i = 0; i < 20; i++) this.lines.push("end");
  }
}
function first(xs: Ref<string[]>): Ref<string> {
  return xs[0]!;
}
function main(): void {
  const text = "text";
  let zs = ["a".repeat(30)];
  let note = new Note(text);
  const log = new Log(zs);
  note = new Note(first(zs));
}
// case: dispose_changes_a_whole_value_in_use
// expect: two
// expect: 2
// expect: 3
// expect: [ 'one', 'two', 'end' ]
// expect: first
// expect: 1
// expect: 2
class Log {
  constructor(public lines: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    this.lines.push("end");
    console.log(this.lines.length);
  }
}
class Kept {
  lines: string[] = [];
  run(this: Mut<this>): void {
    using log = new Log(this.lines);
    this.lines.push("first");
    console.log(this.lines[0]);
    console.log(this.lines.length);
  }
}
function main(): void {
  let zs = ["one"];
  {
    using log = new Log(zs);
    zs.push("two");
    console.log(zs[1]);
    console.log(zs.length);
  }
  console.log(zs);
  let kept = new Kept();
  kept.run();
}
// case: dispose_cancelled_reads_through_a_variable
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
// error: a task cancelled at this 'await' leaves from here
class Show {
  constructor(public all: Ref<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.all);
  }
}

async function work(): Promise<void> {
  let z: Ref<string>[] = [];
  using shown = new Show(z);
  try {
    const v = ["value".repeat(9)];
    z.push(v[0]);
    await sleep(100);
    z = [];
  } finally {
    console.log("ended");
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}
// case: dispose_cancelled_reads_what_a_loop_made
// error: 'z' would keep borrowing this temporary
// error: '[Symbol.dispose]' may still read it
class Item {
  constructor(public name: string) {}
}

class Show {
  constructor(public all: Ref<Ref<string>[]>) {}
  [Symbol.dispose](): void {
    console.log(this.all);
  }
}

async function work(): Promise<void> {
  let z: Ref<string>[] = [];
  using shown = new Show(z);
  try {
    for (const item of [new Item("item".repeat(9))]) {
      z.push(item.name);
      await sleep(100);
      z = [];
    }
  } finally {
    console.log("ended");
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}
// case: dispose_in_a_call_of_what_a_race_lost
// expect: closed value
// expect: race over
// expect: closed value
// expect: any over
// expect: closed value
// expect: rejected
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

async function holding(text: Ref<string>): Promise<void> {
  using note = new Note(text);
  await sleep(500);
}

async function calling(): Promise<void> {
  const text = "value".repeat(20);
  await holding(text);
}

async function failing(): Promise<void> throws Error {
  await sleep(10);
  throw new Error("no");
}

async function main(): Promise<void> {
  await Promise.race([calling(), sleep(10)]);
  console.log("race over");
  await Promise.any([calling(), sleep(10)]);
  console.log("any over");
  try {
    await Promise.all([calling(), failing()]);
  } catch (e) {
    console.log("rejected");
  }
}
// case: dispose_in_nested_calls_of_what_a_race_lost
// expect: closed inner
// expect: closed outer
// expect: over
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

async function holding(text: Ref<string>): Promise<void> {
  using note = new Note(text);
  await sleep(500);
}

async function calling(): Promise<void> {
  const outer = "outer".repeat(20);
  using note = new Note(outer);
  {
    const inner = "inner".repeat(20);
    await holding(inner);
  }
}

async function main(): Promise<void> {
  await Promise.race([calling(), sleep(10)]);
  console.log("over");
}
// case: dispose_across_an_async_yield
// expect: 1
// expect: 2
// expect: closed value
// expect: 1
// expect: closed value
// expect: 1
// expect: 2
// expect: end
// expect: closed value
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

async function* counted(): AsyncGenerator<i64> {
  const text = "value".repeat(20);
  using note = new Note(text);
  yield 1;
  yield 2;
}

async function step<G extends AsyncGenerator<i64>>(from: Mut<G>): Promise<void> {
  const next = await from.next();
  if (next.done === false) console.log(next.value);
}

async function main(): Promise<void> {
  for await (const n of counted()) console.log(n);
  for await (const n of counted()) {
    console.log(n);
    break;
  }
  let one = counted();
  await step(one);
  let moved = [one];
  await step(moved[0]);
  console.log("end");
}
// case: dispose_across_an_async_yield_is_not_copied
// error: can't clone a 'Note', or a value holding one
class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text);
  }
}

async function* counted(): AsyncGenerator<i64> {
  const text = "value".repeat(20);
  using note = new Note(text);
  yield 1;
}

async function main(): Promise<void> {
  const all = [counted()];
  const copies = all.clone();
}
// case: dispose_reads_a_tested_name_after_a_loop_using
// expect: closed value
// expect: end
type Item = { kind: "named"; names: string[] } | { kind: "none" };

class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

function item(): Item {
  return { kind: "named", names: ["value".repeat(20)] };
}

async function work(): Promise<void> {
  let total = 0;
  const held = new Rc<{ item: Item }>({ item: item() });
  if (held.item matches { kind: "named", names }) {
    using note = new Note(names[0]!);
    for (let i = 0; i < 20_000_000; i++) total += i % 3;
  }
}

async function others(): Promise<void> {
  for (let i = 0; i < 20; i++) {
    await sleep(2);
    let made: string[] = [];
    for (let j = 0; j < 30; j++) made.push(String(j).repeat(20));
  }
}

async function main(): Promise<void> {
  const rest = spawn(others());
  await spawn(work());
  rest.abort();
  console.log("end");
}
// case: dispose_reads_a_tested_name_after_a_loop_const
// expect: closed value
// expect: end
type Item = { kind: "named"; names: string[] } | { kind: "none" };

class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

function item(): Item {
  return { kind: "named", names: ["value".repeat(20)] };
}

async function work(): Promise<void> {
  let total = 0;
  const held = new Rc<{ item: Item }>({ item: item() });
  if (held.item matches { kind: "named", names }) {
    const note = new Note(names[0]!);
    for (let i = 0; i < 20_000_000; i++) total += i % 3;
  }
}

async function others(): Promise<void> {
  for (let i = 0; i < 20; i++) {
    await sleep(2);
    let made: string[] = [];
    for (let j = 0; j < 30; j++) made.push(String(j).repeat(20));
  }
}

async function main(): Promise<void> {
  const rest = spawn(others());
  await spawn(work());
  rest.abort();
  console.log("end");
}
// case: dispose_reads_a_tested_name_after_a_loop_else_if
// expect: closed value
// expect: end
type Item = { kind: "named"; names: string[] } | { kind: "none" };

class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

function item(): Item {
  return { kind: "named", names: ["value".repeat(20)] };
}

async function work(): Promise<void> {
  let total = 0;
  const held = new Rc<{ item: Item }>({ item: item() });
  if (held.item matches { kind: "none" }) {
    total = 1;
  } else if (held.item matches { kind: "named", names }) {
    using note = new Note(names[0]!);
    for (let i = 0; i < 20_000_000; i++) total += i % 3;
  }
}

async function others(): Promise<void> {
  for (let i = 0; i < 20; i++) {
    await sleep(2);
    let made: string[] = [];
    for (let j = 0; j < 30; j++) made.push(String(j).repeat(20));
  }
}

async function main(): Promise<void> {
  const rest = spawn(others());
  await spawn(work());
  rest.abort();
  console.log("end");
}
// case: dispose_reads_a_tested_name_after_a_loop_while
// expect: closed value
// expect: end
type Item = { kind: "named"; names: string[] } | { kind: "none" };

class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

function item(): Item {
  return { kind: "named", names: ["value".repeat(20)] };
}

async function work(): Promise<void> {
  let total = 0;
  const held = new Rc<{ item: Item }>({ item: item() });
  if (held.item matches { kind: "named", names }) {
    using note = new Note(names[0]!);
    let i = 0;
    while (i < 20_000_000) {
      i++;
      total += i % 3;
    }
  }
}

async function others(): Promise<void> {
  for (let i = 0; i < 20; i++) {
    await sleep(2);
    let made: string[] = [];
    for (let j = 0; j < 30; j++) made.push(String(j).repeat(20));
  }
}

async function main(): Promise<void> {
  const rest = spawn(others());
  await spawn(work());
  rest.abort();
  console.log("end");
}
// case: dispose_reads_a_tested_name_after_a_loop_in_an_object
// expect: 1
// expect: closed value
// expect: end
type Item = { kind: "named"; names: string[] } | { kind: "none" };

class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

function item(): Item {
  return { kind: "named", names: ["value".repeat(20)] };
}

async function work(): Promise<void> {
  let total = 0;
  const held = new Rc<{ item: Item }>({ item: item() });
  if (held.item matches { kind: "named", names }) {
    const pair = { note: new Note(names[0]!), count: 1 };
    console.log(pair.count);
    for (let i = 0; i < 20_000_000; i++) total += i % 3;
  }
}

async function others(): Promise<void> {
  for (let i = 0; i < 20; i++) {
    await sleep(2);
    let made: string[] = [];
    for (let j = 0; j < 30; j++) made.push(String(j).repeat(20));
  }
}

async function main(): Promise<void> {
  const rest = spawn(others());
  await spawn(work());
  rest.abort();
  console.log("end");
}
// case: dispose_reads_a_tested_name_after_a_loop_in_an_array
// expect: closed value
// expect: end
type Item = { kind: "named"; names: string[] } | { kind: "none" };

class Note {
  constructor(public text: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("closed", this.text.slice(0, 5));
  }
}

function item(): Item {
  return { kind: "named", names: ["value".repeat(20)] };
}

async function work(): Promise<void> {
  let total = 0;
  const held = new Rc<{ item: Item }>({ item: item() });
  if (held.item matches { kind: "named", names }) {
    let notes: Note[] = [];
    notes.push(new Note(names[0]!));
    for (let i = 0; i < 20_000_000; i++) total += i % 3;
  }
}

async function others(): Promise<void> {
  for (let i = 0; i < 20; i++) {
    await sleep(2);
    let made: string[] = [];
    for (let j = 0; j < 30; j++) made.push(String(j).repeat(20));
  }
}

async function main(): Promise<void> {
  const rest = spawn(others());
  await spawn(work());
  rest.abort();
  console.log("end");
}
// case: dispose_of_a_match_subject_reads_what_an_arm_replaces
// error: error[E0203]: cannot change 'xs' while a temporary borrows 'xs[...]' and is used later
// error: dropped at the end of the statement it is made in, and its '[Symbol.dispose]' may still read 'xs[...]'
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function main() {
  let xs = ["one"];
  match (new Note(xs[0], "a")) {
    case _ => {
      xs = ["two"];
    }
  };
}
// case: dispose_reads_what_an_arm_replaces_for_a_field_of_a_subject
// error: error[E0203]: cannot change 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function main() {
  let xs = ["one"];
  match (new Note(xs[0], "a").name) {
    case _ => {
      xs = ["two"];
    }
  };
}
// case: dispose_reads_what_an_arm_replaces_for_a_chosen_subject
// error: error[E0203]: cannot change 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function main() {
  let xs = ["one"];
  match (xs.length > 0 ? new Note(xs[0], "a") : new Note(xs[0], "b")) {
    case _ => {
      xs = ["two"];
    }
  };
}
// case: dispose_of_a_match_subject_reads_what_a_guard_empties
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function main() {
  let xs = ["one"];
  match (new Note(xs[0], "a")) {
    case _ if empty(xs) === 0 => {},
    case _ => {}
  };
}
// case: dispose_of_a_match_subject_reads_what_a_finally_replaces
// error: error[E0203]: cannot change 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

async function work(): Promise<void> {
  let xs = ["one"];
  match (new Note(xs[0], "a")) {
    case _ => {
      out: {
        try {
          while (true) await sleep(100);
        } finally {
          xs = ["two"];
          break out;
        }
      }
    }
  };
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(1)]);
}
// case: dispose_of_a_match_subject_reads_what_a_method_replaces
// error: error[E0203]: cannot mutably lend 'this' while a temporary borrows 'this.xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

class Store {
  xs: string[] = ["one"];
  reset(this: Mut<this>): void {
    this.xs = ["two"];
  }
  run(this: Mut<this>): void {
    match (new Note(this.xs[0], "a")) {
      case _ => {
        this.reset();
      }
    };
  }
}

function main() {
  let s = new Store();
  s.run();
}
// case: dispose_of_a_temporary_reads_what_a_later_operand_empties
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function main() {
  let xs = ["one"];
  console.log(size(new Note(xs[0], "a")) + empty(xs));
}
// case: dispose_of_a_temporary_reads_what_a_later_argument_empties
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function main() {
  let xs = ["one"];
  console.log(new Note(xs[0], "a").name, empty(xs));
}
// case: dispose_of_a_temporary_reads_what_a_later_branch_empties
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function main() {
  let xs = ["one"];
  console.log(new Note(xs[0], "a").name === "a" ? empty(xs) : 1);
}
// case: dispose_of_a_temporary_reads_what_a_later_case_test_empties
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function main() {
  let xs = ["one"];
  switch (new Note(xs[0], "a").name.length) {
    case empty(xs):
      break;
    default:
  }
}
// case: dispose_of_a_temporary_reads_what_a_later_pipe_empties
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function main() {
  let xs = ["one"];
  console.log(new Note(xs[0], "a") |> size(%) + empty(xs));
}
// case: dispose_of_a_temporary_reads_what_a_chained_argument_empties
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function find(text: Ref<string>): Note | null {
  return new Note(text, "a");
}

function main() {
  let xs = ["one"];
  console.log(find(xs[0])?.name.at(empty(xs) as i64));
}
// case: dispose_of_a_temporary_reads_what_a_callback_replaces
// error: error[E0203]: cannot mutably lend 'xs' while a temporary borrows 'xs[...]' and is used later
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function then(_n: usize, f: () => void): void {
  f();
}

function main() {
  let xs = ["one"];
  then(size(new Note(xs[0], "a")), () => {
    xs = ["two"];
  });
}
// case: dispose_of_a_temporary_before_what_it_reads_changes
// expect: closed side one
// expect: 4
// expect: closed if two
// expect: closed switch three
// expect: closed while four
// expect: closed of five
// expect: closed u six
// expect: 1
// expect: closed match six
// expect: closed whole nine
// expect: seven
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function size(n: Ref<Note>): usize {
  return n.name.length;
}

function empty(xs: Mut<string[]>): usize {
  xs.pop();
  return 0;
}

function add(a: usize, b: usize): usize {
  return a + b;
}

function main() {
  let xs = ["one"];
  console.log(add(xs.length > 0 ? size(new Note(xs[0], "side")) : 0, empty(xs)));
  xs = ["two"];
  if (new Note(xs[0], "if").name === "if") xs = ["three"];
  switch (new Note(xs[0], "switch").name) {
    case "switch":
      xs = ["four"];
  }
  while (size(new Note(xs[0], "while")) > 0) {
    xs = ["five"];
    break;
  }
  for (const c of new Note(xs[0], "of").name) xs = [c];
  for (let i: usize = 0; i < 1; i += size(new Note(xs[0], "u"))) xs = ["six"];
  try {
    match (new Note(xs[0], "match")) {
      case _ => {
        console.log(xs.length);
        throw new Error("no");
      }
    };
  } catch (_e) {
    xs = ["seven"];
  }
  let whole = "eight";
  match (new Note(whole, "whole")) {
    case _ => {
      whole = "nine";
    }
  };
  console.log(xs[0]);
}
// case: dispose_of_a_match_subject_across_a_yield
// expect: 2
// expect: closed a oneone
class Note {
  constructor(public text: Ref<string>, public name: string) {}
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}

function* steps(): Generator<i64> {
  const text = "one".repeat(2);
  match ([new Note(text, "a")]) {
    case _ => {
      yield 1;
      yield 2;
    }
  };
}

function started(): Generator<i64> {
  let g = steps();
  g.next();
  return g;
}

function main() {
  const g = started();
  for (const v of g) console.log(v);
}
// case: dispose_changes_what_a_borrow_made_before_it_refers_to
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
// error: 'c' is dropped at the end of its block, and its '[Symbol.dispose]' may change 'xs[...]'; clone what you need, borrow it after that, or give it only the part it changes
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  {
    using c = new Clear(xs);
    r.push(xs[0]);
  }
  console.log(r[0]);
}
// case: dispose_of_a_const_changes_what_is_borrowed
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  {
    const _c = new Clear(xs);
    r.push(xs[0]);
  }
  console.log(r[0]);
}
// case: dispose_of_a_field_changes_what_is_borrowed
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  {
    const _c = { held: [new Clear(xs)] };
    r.push(xs[0]);
  }
  console.log(r[0]);
}
// case: dispose_through_a_call_changes_what_is_borrowed
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function wipe(v: Mut<string[]>): void {
  v.pop();
}

class Wipe {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    wipe(this.v);
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  {
    using c = new Wipe(xs);
    r.push(xs[0]);
  }
  console.log(r[0]);
}
// case: dispose_of_a_match_subject_changes_what_an_arm_borrows
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
// error: this value is dropped at the end of the statement it is made in, and its '[Symbol.dispose]' may change 'xs[...]'; keep it to the end of the block with 'using', as in 'using t = ...;', clone what you need, borrow it after that, or give it only the part it changes
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  match (new Clear(xs).v.length) {
    case _ => {
      r.push(xs[0]);
    }
  };
  console.log(r[0]);
}
// case: dispose_of_a_capture_changes_what_is_borrowed
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  {
    const c = new Clear(xs);
    const f = move () => {
      console.log(c.v.length);
    };
    f();
    r.push(xs[0]);
  }
  console.log(r[0]);
}
// case: dispose_changes_what_a_borrow_past_a_break_refers_to
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  for (const _i of [1, 2]) {
    using c = new Clear(xs);
    r.push(xs[0]);
    break;
  }
  console.log(r[0]);
}
// case: dispose_changes_what_a_catch_reads
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let r: Ref<string>[] = [];
  try {
    using c = new Clear(xs);
    r.push(xs[0]);
    throw new Error("no");
  } catch (_e) {
    console.log(r[0]);
  }
  console.log(r[0]);
}
// case: dispose_changes_what_a_finally_reads_after_a_cancel
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
// error: a task cancelled at this 'await' leaves from here
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

async function work(): Promise<void> {
  let xs = ["one"];
  let r: Ref<string>[] = [];
  try {
    using c = new Clear(xs);
    r.push(xs[0]);
    await sleep(100);
    r = [];
  } finally {
    if (r.length > 0) console.log(r[0]);
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(1)]);
}
// case: dispose_changes_what_a_return_gives
// error: error[E0203]: can't give away a borrow of 'xs[...]' here, since a value dropped after this may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function first(xs: Mut<string[]>): Ref<string> {
  using c = new Clear(xs);
  return xs[0];
}

function main() {
  let xs = ["one"];
  console.log(first(xs));
}
// case: dispose_changes_what_this_keeps
// error: error[E0203]: can't give away a borrow of 'xs[...]' here, since a value dropped after this may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

class Keep {
  r: Ref<string>;
  constructor(xs: Mut<string[]>) {
    using c = new Clear(xs);
    this.r = xs[0];
  }
}

function main() {
  let xs = ["one"];
  console.log(new Keep(xs).r);
}
// case: dispose_changes_what_a_yield_gives
// error: error[E0203]: can't give away a borrow of 'xs[...]' here, since a value dropped after this may change it
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  using c = new Clear(xs);
  yield xs[0];
}

function main() {
  let xs = ["one"];
  for (const s of each(xs)) console.log(s);
}
// case: dispose_awaited_changes_what_is_borrowed
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
// error: 'c' is disposed at the end of its block, and its '[Symbol.asyncDispose]' may change 'xs[...]'; clone what you need, borrow it after that, or give it only the part it changes
class Clear {
  constructor(public v: Mut<string[]>) {}
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await sleep(1);
    this.v.pop();
  }
}

async function main(): Promise<void> {
  let xs = ["one"];
  let r: Ref<string>[] = [];
  {
    await using c = new Clear(xs);
    r.push(xs[0]);
  }
  console.log(r[0]);
}
// case: dispose_finally_of_a_generator_changes_what_is_borrowed
// error: error[E0203]: 'xs[...]' can't stay borrowed by 'r', since a value dropped before that borrow ends may change it
// error: 'g' is dropped at the end of its block, and a 'finally' in a generator it holds may change 'xs[...]'
function* drain(xs: Mut<string[]>): Generator<i64> {
  try {
    yield 1;
  } finally {
    xs.pop();
  }
}

function main() {
  let xs = ["one"];
  let r: Ref<string>[] = [];
  {
    let g = drain(xs);
    g.next();
    r.push(xs[0]);
  }
  console.log(r[0]);
}
// case: dispose_changing_what_no_later_borrow_reads
// expect: 1 a
// expect: 0
// expect: left 2
// expect: one
// expect: one two
// expect: three
// expect: 0
// expect: row 0
class Clear {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](this: Mut<this>): void {
    while (this.v.length > 0) this.v.pop();
  }
}

type Count = { depth: i64; names: string[] };

class Deeper {
  constructor(public c: Mut<Count>) {
    this.c.depth += 1;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.c.depth -= 1;
  }
}

class Report {
  constructor(public v: Mut<string[]>) {}
  [Symbol.dispose](): void {
    console.log("left", this.v.length);
  }
}

class Store {
  count: Count = { depth: 0, names: [] };
  rows: string[] = ["row"];
  first(this: Mut<this>): Ref<string> {
    using d = new Deeper(this.count);
    return this.rows[0];
  }
}

function emptied(xs: Mut<string[]>): Mut<string[]> {
  {
    using c = new Clear(xs);
    console.log(xs[0]);
  }
  xs.push("new");
  using d = new Clear(xs);
  return xs;
}

function main() {
  let xs = ["one", "two"];
  let counts: Ref<Count>[] = [];
  let count: Count = { depth: 0, names: ["a"] };
  {
    using d = new Deeper(count);
    counts.push(count);
    console.log(count.depth, count.names[0]);
  }
  console.log(counts[0].depth);
  let kept: Ref<string>[] = [];
  {
    using p = new Report(xs);
    kept.push(xs[0]);
  }
  console.log(kept[0]);
  {
    using c = new Clear(xs);
    let r: Ref<string>[] = [];
    r.push(xs[0]);
    const own = xs[1].clone();
    console.log(r[0], own);
  }
  xs.push("three");
  console.log(emptied(xs).length);
  let s = new Store();
  console.log(s.first(), s.count.depth);
}

// case: dispose_inherited_own_method
// expect: drop q1 a1
// expect: a1
// expect: drop q2 a2!
// expect: a2!
// expect: drop q3 a3
// expect: a3 a3
// expect: drop q4 a4!
// expect: a4!
// expect: drop q5 a5
// expect: a5
// expect: drop q6 a6
// expect: drop q7 a7?
// expect: a7?
// expect: drop q8 a8
// expect: a8
// expect: drop q9 a9!
// expect: a9!
// expect: end
// expect: drop q0 a0
// A method of a base that takes its object over takes the whole of an instance whose class has a
// disposer, which runs once, with every field still there, when the method lets go of it.
class Base {
  a: string;
  xs: i64[];
  constructor(k: i64) {
    this.a = `a${k}`;
    this.xs = [k];
  }
  now(this: Own<this>): string {
    return this.a;
  }
  changed(this: Own<this>): string {
    this.a += "!";
    return this.a;
  }
  twice(this: Own<this>): string {
    const f = () => this.a;
    return `${f()} ${f()}`;
  }
  chain(this: Own<this>): string {
    return this.changed();
  }
  failing(this: Own<this>): string throws Error {
    this.a += "?";
    if (this.xs.length > 0) throw new Error(this.a);
    return this.a;
  }
  // Never called, so its move doesn't refuse 'Held'.
  take(this: Own<this>): i64[] {
    return this.xs;
  }
}
class Held extends Base {
  q: string;
  constructor(k: i64) {
    super(k);
    this.q = `q${k}`;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.q} ${this.a}`);
  }
  up(this: Own<this>): string {
    return super.changed();
  }
}
class Kept extends Held {
  zs: string[] = ["z"];
}
interface Now {
  now(this: Own<this>): string;
}
function generic<T extends Now>(x: T): string {
  return x.now();
}
function maybe(k: i64): Held | null {
  return k > 0 ? new Held(k) : null;
}
function main() {
  const last = new Held(0);
  const e = new Held(1);
  shown(e.now());
  shown(new Held(2).changed());
  shown(new Held(3).twice());
  shown(new Held(4).chain());
  shown(new Kept(5).now());
  {
    const _unused = new Held(6);
  }
  try {
    console.log(new Held(7).failing());
  } catch (error) {
    console.log(error.message);
  }
  shown(generic(new Held(8)));
  const m = maybe(9);
  if (m !== null) shown(m.up());
  console.log("end");
}
function shown(s: string): void {
  console.log(s);
}

// case: dispose_inherited_own_async
// expect: a1w
// expect: a1w end
// expect: drop a1w end
// expect: got a1w
// expect: a2
// expect: drop a2
// expect: made
// expect: drop a3
// expect: drop a4
// expect: caught
// expect: drop a5
// expect: got a5
// expect: end
// An async method or a generator of a base takes the whole instance over too, run to its end,
// left part way or never started, and a call whose argument throws drops the instance made for it.
class Base {
  a: string;
  constructor(k: i64) {
    this.a = `a${k}`;
  }
  async later(this: Own<this>): Promise<string> {
    this.a += "w";
    await sleep(1);
    console.log(this.a);
    const a = this.a;
    this.a += " end";
    console.log(this.a);
    return a;
  }
  *each(this: Own<this>): Generator<string> {
    yield this.a;
    this.a += " more";
    yield this.a;
  }
  plus(this: Own<this>, n: i64): string {
    return `${this.a}${n}`;
  }
  now(this: Own<this>): string {
    return this.a;
  }
}
class Held extends Base {
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.a}`);
  }
}
function failing(k: i64): i64 throws Error {
  if (k > 0) throw new Error("no");
  return k;
}
function maybe(k: i64): Held | null {
  return k > 0 ? new Held(k) : null;
}
async function main(): Promise<void> {
  const e = new Held(1);
  const s = await e.later();
  console.log(`got ${s}`);
  for (const x of new Held(2).each()) {
    console.log(x);
    break;
  }
  {
    const _unused = new Held(3).each();
    console.log("made");
  }
  try {
    console.log(new Held(4).plus(failing(process.argv.length as i64)));
  } catch (error) {
    console.log("caught");
  }
  const got = maybe(5)?.now();
  console.log(`got ${got ?? "none"}`);
  console.log("end");
}

// case: dispose_inherited_own_moves
// error: 'this.xs' can't be moved out of 'this': 'Held' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped
class Base {
  xs: i64[] = [1];
  take(this: Own<this>): i64[] {
    return this.xs;
  }
}
class Held extends Base {
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.xs.length}`);
  }
}
function main() {
  const e = new Held();
  console.log(e.take().length);
}

// case: dispose_inherited_own_returned
// error: 'Held' extends 'Base' by embedding one, so its 'this' can't be returned as 'Base'; write the return type as 'this'
class Base {
  xs: i64[] = [1];
  same(this: Own<this>): Base {
    return this;
  }
}
class Held extends Base {
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.xs.length}`);
  }
}
function main() {
  const e = new Held();
  console.log(e.same().xs.length);
}

// case: dispose_inherited_own_generic
// expect: drop 1 a
// expect: a
// expect: drop 1 ap
// expect: ap
// expect: drop 1 a
// expect: a
// expect: drop 1 abstract!
// expect: abstract!
// expect: drop 1 aup
// expect: aup
// expect: drop 1 abstract by 2
// expect: abstract by 2
// expect: end
// A generic class, one extending it and one extending an abstract class each take the whole
// instance over through the base's method, `super.` calls too.
class Base<T> {
  a: string = "a";
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  plus(this: Own<this>, p: string): string {
    this.a += p;
    return this.a;
  }
  now(this: Own<this>): string {
    return this.a;
  }
}
class Held<T> extends Base<T> {
  all: T[];
  constructor(v: T, w: T) {
    super(v);
    this.all = [w];
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.all.length} ${this.a}`);
  }
  now(this: Own<this>): string {
    return super.now();
  }
}
class Kept<T> extends Held<T> {
  up(this: Own<this>): string {
    return super.plus("up");
  }
}
abstract class Shape {
  a: string = "abstract";
  loud(this: Own<this>): string {
    this.a += "!";
    return this.a;
  }
  by(this: Own<this>, k: i64): string;
  by(this: Own<this>, k: string): string;
  by(this: Own<this>, k: i64 | string): string {
    this.a += typeof k === "string" ? k : ` by ${k}`;
    return this.a;
  }
}
class Square extends Shape {
  sides: i64[] = [1];
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.sides.length} ${this.a}`);
  }
}
function main() {
  const one = new Held<i64>(1, 2);
  shown(one.now());
  shown(new Held("x", "y").plus("p"));
  shown(new Kept<string[]>(["x"], ["y"]).now());
  shown(new Square().loud());
  shown(new Kept(1, 2).up());
  shown(new Square().by(2));
  console.log("end");
}
function shown(s: string): void {
  console.log(s);
}

// case: dispose_inherited_own_lends
// expect: a1 lent
// expect: true a1! a1!
// expect: a1!? cb
// expect: closed q1 a1!?. 1
// expect: got a1!?.
// expect: later a2~
// expect: closed q2 a2~ 1
// expect: a2~
// expect: each a3
// expect: a3+
// expect: closed q3 a3+ 1
// expect: closed q4 a4 1
// expect: 2 a4 a4
// expect: 5
// expect: closed q5 new 1
// expect: new
// expect: closed q6 a6 1
// expect: a6 lent
// expect: end
// A base's method that takes its object over may lend it as the base, in a class with a disposer
// too: what is lent is the base's part, so what a `Mut` changes there the disposer sees.
class Base {
  a: string;
  xs: i64[] = [1];
  constructor(a: string) {
    this.a = a;
  }
  same(o: Ref<Base>): boolean {
    return this.a === o.a;
  }
  static shown(o: Ref<Base>): string {
    return o.a;
  }
  run(this: Own<this>, f: (b: Mut<Base>) => string): string {
    console.log(lent(this));
    marked(this, "!");
    const b: Ref<Base> = this;
    console.log(`${this.same(this)} ${Base.shown(this)} ${b.a}`);
    console.log(f(this));
    const add = () => marked(this, ".");
    add();
    return `got ${this.a}`;
  }
  async later(this: Own<this>): Promise<string> {
    const b: Mut<Base> = this;
    await sleep(1);
    marked(b, "~");
    console.log(await waited(this));
    return this.a;
  }
  *each(this: Own<this>): Generator<string> {
    yield `each ${lent(this).slice(0, 2)}`;
    marked(this, "+");
    yield Base.shown(this);
  }
  picked(this: Own<this>): string {
    const all: Ref<Base>[] = [this, this];
    return `${all.length} ${chosen(this)} ${chosen(this, 1)}`;
  }
  inferred(this: Own<this>): string {
    return applied(this, lent);
  }
  replaced(this: Own<this>): string {
    let me = this;
    renewed(me);
    return me.a;
  }
}
function applied<T>(b: Ref<T>, f: (b: Ref<T>) => string): string {
  return f(b);
}
function lent(b: Ref<Base>): string {
  return `${b.a} lent`;
}
function marked(b: Mut<Base>, by: string): void {
  b.a += by;
}
function renewed(b: Mut<Base>): void {
  console.log(b.xs.length + 4);
  b.a = "new";
}
async function waited(b: Ref<Base>): Promise<string> {
  await sleep(1);
  return `later ${b.a}`;
}
function chosen(b: Ref<Base>): string;
function chosen(b: Ref<Base>, n: i64): string;
function chosen(b: Ref<Base>, n: i64 = 0): string {
  return n > 1 ? "" : b.a;
}
class Middle extends Base {
  q: string;
  constructor(k: i64) {
    super(`a${k}`);
    this.q = `q${k}`;
  }
}
class Held extends Middle {
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`closed ${this.q} ${this.a} ${this.xs.length}`);
  }
}
async function main(): Promise<void> {
  const e = new Held(1);
  const got = e.run((b) => {
    b.a += "?";
    return `${b.a} cb`;
  });
  console.log(got);
  const s = await new Held(2).later();
  console.log(s);
  for (const x of new Held(3).each()) console.log(x);
  const picked = new Held(4).picked();
  console.log(picked);
  const r = new Held(5).replaced();
  console.log(r);
  const i = new Held(6).inferred();
  console.log(i);
  console.log("end");
}

// case: dispose_inherited_own_stores
// error: 'Held' extends 'Base' by embedding one, so it can't be used as 'Base'
class Base {
  xs: i64[] = [1];
  into(this: Own<this>, all: Mut<Base[]>): void {
    all.push(this);
  }
}
class Held extends Base {
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.xs.length}`);
  }
}
function main() {
  let all: Base[] = [];
  new Held().into(all);
  console.log(all.length);
}

// case: dispose_inherited_own_outlives
// error: cannot move 'this' while 'last' borrows 'this' and is used later
class Base {
  xs: i64[] = [1];
  kept(this: Own<this>): i64 {
    let last: Ref<Base> = this;
    this.gone();
    return last.xs[0]!;
  }
  gone(this: Own<this>): void {}
}
class Held extends Base {
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.xs.length}`);
  }
}
function main() {
  console.log(new Held().kept());
}

// case: dispose_inherited_own_lends_generic
// expect: closed 2
// expect: 2 2
// A generic function's type argument is read from the base's part too.
class Box<T> {
  all: T[];
  constructor(one: T) {
    this.all = [one];
  }
  counted(this: Own<this>, by: T): string {
    this.all.push(by);
    return `${held(this)} ${new View<T>(this).count()}`;
  }
}
class View<A extends Lifetime, T> {
  of: Ref<Box<T>, A>;
  constructor(of: Ref<Box<T>, A>) {
    this.of = of;
  }
  count(): usize {
    return this.of.all.length;
  }
}
function held<T>(b: Ref<Box<T>>): usize {
  return b.all.length;
}
class Held extends Box<string> {
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`closed ${this.all.length}`);
  }
}
function main() {
  const s = new Held("a").counted("b");
  console.log(s);
}
// case: dispose_inherited_own_generic_super
// expect: closed 1
// expect: ab
// expect: closed 2
// expect: abc
// expect: closed 3
// expect: [ 'a', 'b' ]
// expect: closed 4
// expect: a!b
// expect: closed 5
// expect: ad
class Base<T> {
  constructor(public id: T) {}
  take(this: Own<this>): string {
    return "a";
  }
  shown(): string {
    return "a";
  }
  async wait(this: Own<this>): Promise<string> {
    return "a";
  }
  *each(this: Own<this>): Generator<string> {
    yield "a";
  }
}
class Middle<U> extends Base<U> {
  take(this: Own<this>): string {
    return super.take() + "b";
  }
  later(this: Own<this>): string {
    const f = (): string => super.shown() + "d";
    return f();
  }
  shown(): string {
    return "wrong";
  }
  async wait(this: Own<this>): Promise<string> {
    return `${await super.wait()}!b`;
  }
  *each(this: Own<this>): Generator<string> {
    for (const s of super.each()) yield s;
    yield "b";
  }
}
class Plain<T> extends Middle<T> {
  [Symbol.dispose](this: Mut<this>): void {
    console.log("closed", this.id);
  }
}
class Over<T> extends Middle<T> {
  take(this: Own<this>): string {
    return super.take() + "c";
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("closed", this.id);
  }
}
async function main(): Promise<void> {
  const plain = new Plain(1).take();
  console.log(plain);
  const over = new Over("2").take();
  console.log(over);
  const each = [...new Plain("3").each()];
  console.log(each);
  const waited = await new Plain(4).wait();
  console.log(waited);
  const later = new Plain(5).later();
  console.log(later);
}
// case: dispose_recursive_made_into_fewer_fields
// expect: drop returned1
// expect: returned1
// expect: drop returned0
// expect: drop moved1
// expect: moved1
// expect: drop moved0
// expect: drop bound0
// expect: bound0
// expect: drop first0
// expect: drop second0
// expect: second0
// expect: drop element0
// expect: 1
// expect: drop pushed0
// expect: 1
// expect: drop field1
// expect: field1
// expect: drop field0
// expect: drop tail0
// expect: false
// expect: drop tail1
// expect: drop yielded0
// expect: yielded0
// expect: drop awaited0
// expect: awaited0
// expect: drop generic0
// expect: generic0
// expect: drop kid
// expect: drop top
// expect: top
// expect: drop more
// A recursive object made into a type with no place for its disposer drops it, wherever it goes.
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.name}`);
  }
}
type Node = { v: string; res: Res; next: Node | null };
type Less = { v: string; next: Node | null };
function node(k: string, n: i64): Node {
  return {
    v: k + n,
    res: new Res(k + n),
    next: n === 0 ? null : node(k, n - 1),
  };
}
type Tree = { v: string; res: Res; kids: Tree | null; more: Tree | null };
function returned(): Less {
  return node("returned", 1);
}
function moved(): Less {
  const n = node("moved", 1);
  return n;
}
function* yielded(): Generator<Less> {
  yield node("yielded", 0);
}
async function awaited(): Promise<Less> {
  return node("awaited", 0);
}
function generic<T extends { v: string; next: Node | null }>(x: T): Less {
  return x;
}
function tree(): { v: string; more: Tree | null } {
  const leaf = (k: string): Tree => ({
    v: k,
    res: new Res(k),
    kids: null,
    more: null,
  });
  const t: Tree = {
    v: "top",
    res: new Res("top"),
    kids: leaf("kid"),
    more: leaf("more"),
  };
  return t;
}
async function main() {
  {
    const a = returned();
    console.log(a.v);
  }
  {
    const a = moved();
    console.log(a.v);
  }
  {
    const a: Less = node("bound", 0);
    console.log(a.v);
  }
  {
    let a: Less = node("first", 0);
    a = node("second", 0);
    console.log(a.v);
  }
  {
    const a: Less[] = [node("element", 0)];
    console.log(a.length);
  }
  {
    let a: Less[] = [];
    a.push(node("pushed", 0));
    console.log(a.length);
  }
  {
    const a = { x: 1, held: node("field", 1) };
    const b: Less = a.held;
    console.log(b.v);
  }
  {
    const a = node("tail", 1);
    const b: Less | null = a.next;
    console.log(b === null);
  }
  {
    for (const a of yielded()) console.log(a.v);
  }
  {
    const a = await awaited();
    console.log(a.v);
  }
  {
    const a = generic(node("generic", 0));
    console.log(a.v);
  }
  {
    const a = tree();
    console.log(a.v);
  }
}
// case: dispose_recursive_inside_what_keeps_fewer_fields
// expect: drop inner1
// expect: drop other
// expect: inner1
// expect: drop inner0
// expect: drop held0
// expect: drop beside
// expect: held0
// expect: null
// expect: text
// expect: drop member1
// expect: member1
// expect: drop member0
// So does one in a field or a union, by whichever member it holds.
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.name}`);
  }
}
type Node = { v: string; res: Res; next: Node | null };
type Less = { v: string; next: Node | null };
function node(k: string, n: i64): Node {
  return {
    v: k + n,
    res: new Res(k + n),
    next: n === 0 ? null : node(k, n - 1),
  };
}
type Holder = { node: Node; other: Res };
function some(n: i64): Node | string | null {
  return n === 0 ? null : n === 1 ? "text" : node("member", 1);
}
function holder(): Holder {
  return { node: node("inner", 1), other: new Res("other") };
}
function inField(): { node: Less } {
  return holder();
}
function held(): { node: Less } {
  const h: Holder = { node: node("held", 0), other: new Res("beside") };
  return h;
}
function main() {
  {
    const a = inField();
    console.log(a.node.v);
  }
  {
    const a = held();
    console.log(a.node.v);
  }
  for (let i = 0; i < 3; i++) {
    const a: Less | string | null = some(i);
    console.log(a === null ? "null" : typeof a === "string" ? a : a.v);
  }
}
// case: dispose_recursive_field_of_a_temporary_with_fewer_fields
// expect: drop a1
// expect: drop a other
// expect: a1
// expect: drop b other
// expect: b1
// expect: drop b0
// expect: drop b1
// expect: drop a0
// One read out of a temporary leaves the rest of both to drop.
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.name}`);
  }
}
type Node = { v: string; res: Res; next: Node | null };
type Less = { v: string; next: Node | null };
function node(k: string, n: i64): Node {
  return {
    v: k + n,
    res: new Res(k + n),
    next: n === 0 ? null : node(k, n - 1),
  };
}
function pair(k: string): { node: Node; other: Res } {
  return { node: node(k, 1), other: new Res(k + " other") };
}
function main() {
  const a: Less = pair("a").node;
  console.log(a.v);
  const b: { v: string; res: Res; next: Node | null } = pair("b").node;
  console.log(b.v);
}
// case: dispose_recursive_read_as_the_same_fields_written_out
// expect: a1 b1
// expect: drop b0
// expect: drop b1
// expect: drop a0
// expect: drop a1
// Every field is kept, and the block the next one was in is freed.
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.name}`);
  }
}
type Node = { v: string; res: Res; next: Node | null };
type Less = { v: string; next: Node | null };
function node(k: string, n: i64): Node {
  return {
    v: k + n,
    res: new Res(k + n),
    next: n === 0 ? null : node(k, n - 1),
  };
}
function whole(k: string): { v: string; res: Res; next: Node | null } {
  return node(k, 1);
}
function main() {
  const a = whole("a");
  const n = node("b", 1);
  const b: { v: string; res: Res; next: Node | null } = n;
  console.log(a.v, b.v);
}
// case: dispose_made_into_a_recursive_type_that_copies
// expect: drop a
// expect: drop c
// expect: a b false
// expect: in a
// expect: drop d
// What a recursive type that copies keeps of a value with a disposer is a copy, made once.
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`drop ${this.name}`);
  }
}
type Node = { v: string; res: Res; next: Node | null };
type Less = { v: string; next: Node | null };
function node(k: string, n: i64): Node {
  return {
    v: k + n,
    res: new Res(k + n),
    next: n === 0 ? null : node(k, n - 1),
  };
}
type Link = { v: string; more: Link | null };
type Owner = { v: string; res: Res; more: Link | null };
function owner(k: string): Owner {
  return { v: k, res: new Res(k), more: { v: "in " + k, more: null } };
}
function main() {
  const a: Link = owner("a");
  const b: Link = { v: "b", more: owner("c") };
  const q = owner("d");
  const d: Link | null = q;
  console.log(a.v, b.v, d === null);
  console.log(a.more!.v);
}
// case: recursive_field_made_into_fewer_through_bound
// expect: a0 long enough for the heap ok
// A field read through a type parameter's bound frees the fields the bound's type leaves out.
type Whole = { v: string; big: string[]; next: Whole | null };
type Part = { v: string; next: Whole | null };
function whole(k: string, n: i64): Whole {
  return {
    v: k + n + " long enough for the heap ok",
    big: [k + n + " another long string for heap", "x"],
    next: n === 0 ? null : whole(k, n - 1),
  };
}
function part<T extends { n: Part }>(w: T): Part {
  return w.n;
}
function main() {
  console.log(part({ n: whole("a", 1) }).next!.v);
}
// case: dispose_field_moved_out_through_a_bang
// expect: a1 a2
// expect: kept a
// expect: b1
// expect: c1
// expect: d1 d
// expect: end
// expect: drop d1
// expect: drop c1
// expect: drop b1
// expect: drop b2
// expect: drop a2
// expect: drop a1
// A field moved out through a '!', an 'as' or a wrapper on a parameter leaves its place empty.
class Res {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.k);
  }
}
type Pair = { x: Res; y: Res };
type Holder = { pair: Pair | null; name: string };
type Tagged = { of: { k: "p"; x: Res } | { k: "q"; n: i64 }; name: string };
function holder(k: string): Holder {
  return { pair: { x: new Res(k + "1"), y: new Res(k + "2") }, name: k };
}
function wrapped(h: { x: Res }): Res {
  return (h as { x: Res }).x;
}
function main() {
  const a = holder("a");
  const x = a.pair!.x;
  const y = a.pair!.y;
  console.log(x.k, y.k);
  console.log("kept", a.name);
  const b = holder("b");
  const bx = b.pair!.x;
  console.log(bx.k);
  const c = wrapped({ x: new Res("c1") });
  console.log(c.k);
  const t: Tagged = { of: { k: "p", x: new Res("d1") }, name: "d" };
  const d = (t.of as { k: "p"; x: Res }).x;
  console.log(d.k, t.name);
  console.log("end");
}
// case: dispose_field_returned_through_a_bang
// expect: drop p2
// expect: p1
// expect: drop p1
class Res {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.k);
  }
}
type Holder = { pair: { x: Res; y: Res } | null };
function first(h: Holder): Res {
  return h.pair!.x;
}
function main() {
  const r = first({ pair: { x: new Res("p1"), y: new Res("p2") } });
  console.log(r.k);
}
// case: dispose_recursive_field_moved_out_through_a_bang
// expect: a1 a0
// expect: drop b0
// expect: b0
// expect: drop b1
// expect: drop b2
// expect: drop a0
// expect: drop a1
// expect: drop a2
class Res {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.k);
  }
}
type Node = { v: string; res: Res; next: Node | null };
type Less = { v: string; next: Node | null };
function node(k: string, n: i64): Node {
  return {
    v: k + n,
    res: new Res(k + n),
    next: n === 0 ? null : node(k, n - 1),
  };
}
function main() {
  const a = node("a", 2);
  const r = a.next!.res;
  const rest = a.next!.next;
  console.log(r.k, rest!.v);
  const b = node("b", 2);
  const less: Less | null = b.next!.next;
  console.log(less!.v);
}
// case: dispose_field_moved_out_of_a_borrow_through_a_bang
// error: 'h.pair!.x' can't be moved out of 'h', which only borrows it
class Res {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.k);
  }
}
type Holder = { pair: { x: Res; y: Res } | null };
function first(h: Ref<Holder>): Res {
  return h.pair!.x;
}
function main() {
  const h: Holder = { pair: null };
  console.log(first(h).k);
}
// case: dispose_field_moved_out_through_an_as_with_fewer_fields
// error: moving 'x' out of a value read as a type with fewer fields than it was made with is not supported yet
class Res {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.k);
  }
}
type Pair = { x: Res; y: Res };
function main() {
  const p: Pair = { x: new Res("x"), y: new Res("y") };
  const x = (p as { x: Res }).x;
  console.log(x.k);
}
// case: dispose_field_moved_out_through_a_bound_with_fewer_fields
// error: moving 'x' out of a value read as a type with fewer fields than it was made with is not supported yet
class Res {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.k);
  }
}
type Holder = { pair: { x: Res; y: Res } | null };
function first<T extends { pair: { x: Res } | null }>(h: T): Res {
  return h.pair!.x;
}
function main() {
  const h: Holder = { pair: { x: new Res("x"), y: new Res("y") } };
  console.log(first(h).k);
}
// case: dispose_field_moved_out_of_a_union_through_a_bang
// error: moving 'x' out of a value that may be any of several union members is not supported yet, since 'x' is never copied; check which member it holds first
class Res {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.k);
  }
}
type A = { k: "a"; x: Res; y: Res };
type B = { k: "b"; x: Res; name: string };
function first(h: A | B | null): Res {
  return h!.x;
}
function main() {
  console.log(first({ k: "a", x: new Res("x"), y: new Res("y") }).k);
}

// case: disposer_mutating_unrelated_field_keeps_loan
// expect: a,b 0
class Pool {
  active: i64 = 0;
  items: string[] = ["a", "b"];
  acquire(this: Mut<this>): Guard {
    this.active++;
    return new Guard(this);
  }
}
class Guard {
  pool: Mut<Pool>;
  constructor(pool: Mut<Pool>) {
    this.pool = pool;
  }
  names(this: Ref<this>): Ref<string[]> {
    return this.pool.items;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.active--;
  }
}
function main() {
  let pool = new Pool();
  let seen: string[] = [];
  for (const r of pool.acquire().names()) seen.push(r);
  console.log(seen.join(","), pool.active);
}

// case: dispose_subclass_panics_before_base_and_outer
// expect: body
// expect: dispose sub s
// expect: dispose base s
// expect: dispose outer
// panic: attempt to divide by zero
class Outer {
  [Symbol.dispose](this: Mut<this>): void { console.log("dispose outer"); }
}
class Base {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`dispose base ${this.name}`); }
}
class Sub extends Base {
  zero: i64 = 0;
  constructor(name: string) { super(name); }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`dispose sub ${this.name}`);
    console.log(1 / this.zero);
  }
}
function main() {
  const _outer = new Outer();
  const _sub = new Sub("s");
  console.log("body");
}

// case: dispose_panics_during_active_unwind
// expect: dispose bad
// panic: attempt to divide by zero
class Bad {
  zero: i64 = 0;
  [Symbol.dispose](this: Mut<this>): void {
    console.log("dispose bad");
    console.log(1 / this.zero);
  }
}
function main() {
  const _b = new Bad();
  const xs: i64[] = [];
  console.log(xs[0]!);
}
