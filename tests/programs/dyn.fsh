// case: dyn_boxing
// expect: built 3
interface Shape {
  area(): i64;
}

class Sq {
  side: i64;
  constructor(side: i64) {
    this.side = side;
  }
  area(): i64 {
    return this.side * this.side;
  }
}

class Named {
  name: string;
  tags: string[];
  constructor(name: string) {
    this.name = name;
    this.tags = [name + "!"];
  }
  area(): i64 {
    return 0;
  }
}

class Holder {
  shape: Dyn<Shape>;
  constructor(shape: Dyn<Shape>) {
    this.shape = shape;
  }
}

function make(big: boolean): Dyn<Shape> {
  if (big) return new Named("big" + "");
  return new Sq(3);
}

function main() {
  let shapes: Dyn<Shape>[] = [];
  shapes.push(new Sq(2));
  shapes.push(new Named("n" + ""));
  shapes.push(make(true));
  const one: Dyn<Shape> = new Named("one" + "");
  const h = new Holder(make(false));
  const moved = shapes.pop()!;
  const list: Dyn<Shape>[] = [new Sq(1), new Named("lit" + "")];
  console.log("built", shapes.length + 1);
}
// case: dyn_clone
// expect: 9 4 4
// expect: copy of a 1
interface Shape {
  area(): i64;
  grow(this: Mut<this>): void;
}

class Sq {
  side: i64;
  tags: string[] = ["t" + ""];
  constructor(side: i64) {
    this.side = side;
  }
  area(): i64 {
    return this.side * this.side;
  }
  grow(this: Mut<this>) {
    this.side++;
    this.tags.push("g");
  }
}

interface Labelled {
  label(): string;
}

class Tag {
  name: string;
  copies: i64;
  constructor(name: string, copies: i64) {
    this.name = name;
    this.copies = copies;
  }
  label(): string {
    return this.name + " " + this.copies;
  }
  clone(): Tag {
    return new Tag("copy of " + this.name, this.copies + 1);
  }
}

function main() {
  let a: Dyn<Shape> = new Sq(2);
  let b = a.clone();
  a.grow();
  const c = b.clone();
  console.log(a.area(), b.area(), c.area());
  const t: Dyn<Labelled> = new Tag("a" + "", 0);
  const u = t.clone();
  console.log(u.label());
}
// case: dyn_clone_atomic
// panic: this Dyn's value can't be cloned
// A Dyn whose interface changes its value clones it, and an Atomic can't be cloned.
interface Counter {
  count(this: Mut<this>): i64;
}

class Hits {
  n: Atomic<i64> = new Atomic(0);
  count(this: Mut<this>): i64 {
    return this.n.load();
  }
}

function main() {
  const d: Dyn<Counter> = new Hits();
  const e = d.clone();
}
// case: dyn_container_clone
// error: can't clone a value holding a Dyn
interface Counter { bump(): i64; }
class Hits {
  n: Atomic<i64> = new Atomic(0);
  bump(): i64 { return this.n.add(1); }
}
class Tag {
  name: string;
  constructor(name: string) { this.name = name; }
  bump(): i64 { return 0; }
  clone(): Tag { console.log("own clone"); return new Tag(this.name + "'"); }
}
function main() {
  let xs: Dyn<Counter>[] = [new Hits(), new Tag("t" + "")];
  const ys = xs.clone();
  xs[0].bump(); xs[0].bump();
  console.log(xs[0].bump(), ys[0].bump());
}
// case: dyn_copy_arr_copy
// panic: can't be copied
// A copy that panics part way through a value drops what it already copied.
interface Counter { bump(this: Mut<this>): i64; size(): i64; }
class Hits { n: Atomic<i64> = new Atomic(0); bump(this: Mut<this>): i64 { return this.n.add(1); } size(): i64 { return 1; } }
class Q { bump(this: Mut<this>): i64 { return 0; } size(): i64 { return 2; } }
type Fn = () => Promise<i64>;
async function main(): Promise<void> {
  let cs: Dyn<Counter>[] = [];
  cs.push(new Q());
  cs.push(new Q());
  cs.push(new Hits());
  const holder = { cs: cs };
  const f: Fn = async () => holder.cs[0].size();
  const n = await f();
  console.log(n);
}
// case: dyn_copy_nested
// expect: 1
// A Dyn whose interface changes it, holding another Dyn but nothing pinned, copies as values do.
interface Logger { log(s: string): i64; }
class L { log(s: string): i64 { return s.length as i64; } }
interface Stack { push(this: Mut<this>, x: i64): void; size(): i64; }
class S {
  items: i64[] = [];
  logger: Dyn<Logger>;
  constructor(l: Dyn<Logger>) { this.logger = l; }
  push(this: Mut<this>, x: i64) { this.items.push(x); }
  size(): i64 { return this.items.length as i64 + this.logger.log("") ; }
}
type Fn = () => Promise<i64>;
async function main(): Promise<void> {
  const l: Dyn<Logger> = new L();
  let s: Dyn<Stack> = new S(l);
  s.push(1);
  const holder = { s: s };
  const f: Fn = async () => holder.s.size();
  const n = await f();
  console.log(n);
}
// case: dyn_copy_own_clone
// expect: 1
// expect: h1
// A Dyn holding pinned state whose class has its own clone copies through that clone.
interface Counter { name: string; bump(this: Mut<this>): i64; }
class Hits {
  name: string = "h" + String(1);
  n: Atomic<i64> = new Atomic(0);
  bump(this: Mut<this>): i64 { return this.n.add(1); }
  clone(): Hits { let h = new Hits(); h.n.store(this.n.load()); return h; }
}
type Fn = () => Promise<string>;
async function main(): Promise<void> {
  let c: Dyn<Counter> = new Hits();
  c.bump();
  let d = c.clone();
  console.log(d.bump());
  const holder = { c: c };
  const f: Fn = async () => holder.c.name;
  const s = await f();
  console.log(s);
}
// case: dyn_copy_partial_copy
// panic: can't be copied
// A copy that panics part way through a value drops what it already copied.
interface Counter { bump(this: Mut<this>): i64; }
class Hits { n: Atomic<i64> = new Atomic(0); bump(this: Mut<this>): i64 { return this.n.add(1); } }
interface Plain { get(): i64; }
class P { get(): i64 { return 1; } }
interface Outer { total(): i64; poke(this: Mut<this>): void; }
class O {
  a: string; b: Dyn<Plain>; c: string[]; z: Dyn<Counter>;
  constructor(c: Dyn<Counter>) { this.a = "o" + String(1); this.b = new P(); this.c = ["x" + String(2)]; this.z = c; }
  total(): i64 { return this.a.length as i64; }
  poke(this: Mut<this>) { this.z.bump(); }
}
type Fn = () => Promise<i64>;
async function main(): Promise<void> {
  let o: Dyn<Outer> = new O(new Hits());
  const holder = { o: o };
  const f: Fn = async () => holder.o.total();
  const n = await f();
  console.log(n);
}
// case: dyn_from_reference
// error: can't move a value out of a reference to it into a Dyn
interface Shape { area(): i64; }
class Named {
  name: string;
  constructor(name: string) { this.name = name; }
  area(): i64 { return this.name.length as i64; }
}
function f(r: Ref<Named>): i64 {
  const d: Dyn<Shape> = r;
  return d.area();
}
function main() {
  const n = new Named("place" + "");
  console.log(f(n));
}
// case: dyn_generic_method
// error: its method 'draw' takes an interface or a function, so it has a version per argument type and no one to call through a Dyn
interface Pen {
  ink(): i64;
}

interface Canvas {
  draw(p: Pen): i64;
}

class Sheet {
  draw(p: Pen): i64 {
    return p.ink();
  }
}

function main() {
  const c: Dyn<Canvas> = new Sheet();
}
// case: dyn_holds_cell
// error: a 'Dyn<Counter>' may cross to another thread, so it can't hold a 'Cell<i64>', which changes without a lock
interface Counter {
  count(): i64;
}

class Local {
  n: Cell<i64> = new Cell(0);
  count(): i64 {
    return this.n.get();
  }
}

function main() {
  const c: Dyn<Counter> = new Local();
}
// case: dyn_holds_reference
// error: so it can't hold a 'Ref<string>', which borrows from where it was made
interface Named {
  label(): i64;
}

class View {
  text: Ref<string>;
  constructor(text: Ref<string>) {
    this.text = text;
  }
  label(): i64 {
    return 1;
  }
}

function main() {
  const s = "abc" + "";
  const v: Dyn<Named> = new View(s);
}
// case: dyn_in_shared
// expect: 800 800
interface Counter { bump(): i64; get(): i64; }
class Hits {
  n: Atomic<i64> = new Atomic(0);
  bump(): i64 { return this.n.add(1); }
  get(): i64 { return this.n.load(); }
}
class Plain {
  hits: Hits = new Hits();
}
async function work(st: shared<{ h: Dyn<Counter>; p: Plain }>): Promise<i64> {
  for (let i = 0; i < 100; i++) { st.h.bump(); st.p.hits.bump(); await yieldNow(); }
  return 0;
}
async function main() {
  const d: Dyn<Counter> = new Hits();
  const st = shared({ h: d, p: new Plain() });
  let ts: JoinHandle<i64>[] = [];
  for (let k = 0; k < 8; k++) ts.push(spawn(work(st.clone())));
  while (ts.length > 0) { const t = ts.pop()!; await t; }
  console.log(st.h.get(), st.p.hits.get());
}
// case: dyn_index_write
// error: this is part of a value read through a Dyn, which gives a copy, so writing it would change only the copy; change it through a method
interface HasInner { inner: Inner; }
class Inner { m: Map<string, i64> = new Map(); xs: i64[] = []; o: Map<string, i64> | null = new Map<string, i64>(); t: [Map<string, i64>, i64] = [new Map<string, i64>(), 1]; }
class H { inner: Inner = new Inner(); }
interface HasM { m: Map<string, i64>; }
class M { m: Map<string, i64> = new Map(); }
interface HasOpt { o: Map<string, i64> | null; }
class O { o: Map<string, i64> | null = new Map<string, i64>(); }
interface HasXs { xs: i64[]; }
class X { xs: i64[] = [1]; }
function main() { let h: Dyn<HasXs> = new X(); h.xs[0] = 4; console.log(h.xs[0]); }
// case: dyn_inherited_own
// expect: closed root
interface Door { close(this: Own<this>): string; }
class Base {
  pad: string;
  constructor() { this.pad = "root" + ""; }
  close(this: Own<this>): string { return "closed " + this.pad; }
}
class Derived extends Base {
  extra: string;
  constructor() { super(); this.extra = "e" + ""; }
}
function main() {
  const d: Dyn<Door> = new Derived();
  console.log(d.close());
}
// case: dyn_instanceof
// error: keeps no record of its value's class, so 'instanceof' can't test it
interface Shape { area(): i64; }
class Sq { s: string; constructor(s: string) { this.s = s; } area(): i64 { return this.s.length as i64; } }
function main() { const a: Dyn<Shape> = new Sq("a" + ""); console.log(a instanceof Sq); }
// case: dyn_instanceof_nullable
// error: a 'Dyn<Shape>' keeps no record of its value's class, so 'instanceof' can't test it; add a method to the interface that says
interface Shape { area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Dot { area(): i64 { return 0; } }
function isSq(s: Dyn<Shape> | null): boolean { return s instanceof Sq; }
function main() { console.log(isSq(new Sq())); }
// case: dyn_instanceof_or_else
// error: a 'Dyn<Shape>' keeps no record of its value's class, so 'instanceof' can't test it; add a method to the interface that says
interface Shape { area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Dot { area(): i64 { return 0; } }
function isSq(s: Dyn<Shape> | null, c: boolean): boolean {
  const r = s ?? (c ? new Sq() : new Dot());
  return r instanceof Sq;
}
function main() { console.log(isSq(null, true)); }
// case: dyn_instanceof_base
// error: a 'Dyn<Shape>' keeps no record of its value's class
interface Shape { area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Dot { area(): i64 { return 0; } }
class Named { name: string = "n"; }
class NamedSq extends Named { area(): i64 { return 1; } }
function isNamed(s: Dyn<Shape> | Named): boolean { return s instanceof Named; }
function main() {
  const s: Dyn<Shape> = new NamedSq();
  console.log(isNamed(s));
}
// case: dyn_instanceof_type_argument
// error: a 'Dyn<Shape>' keeps no record of its value's class
interface Shape { area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Dot { area(): i64 { return 0; } }
function isSq<T>(v: T): boolean { return v instanceof Sq; }
function main() {
  const s: Dyn<Shape> | null = new Sq();
  console.log(isSq(s));
}
// case: dyn_instanceof_recursive
// error: a 'Dyn<Shape>' keeps no record of its value's class
interface Shape { area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Dot { area(): i64 { return 0; } }
type Tree = Dyn<Shape> | null | Tree[];
function isSq(t: Tree): boolean { return t instanceof Sq; }
function main() {
  const s: Dyn<Shape> = new Sq();
  console.log(isSq(s));
}
// case: dyn_instanceof_wider
// error: a 'Dyn<Get<i64>>' keeps no record of its value's class
type Low = i64 & Range<0, 5>;
interface Get<T> { get(): T; }
class One { x: Low = 1; get(): Low { return this.x; } }
function isOne(g: Dyn<Get<i64>> | null): boolean { return g instanceof One; }
function main() {
  const s: Dyn<Get<Low>> = new One();
  console.log(s.get(), isOne(null));
}
// case: dyn_is_error_nullable
// error: a 'Dyn<Told>' keeps no record of its value's class, so 'Error.isError' can't test it
interface Told { message: string; }
function failed(t: Dyn<Told> | null): boolean { return Error.isError(t); }
function main() { console.log(failed(new TypeError("x"))); }
// case: dyn_beside_a_class_it_never_holds
// expect: 4 no
// expect: false true
// expect: false true
interface Shape { area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Dot { area(): i64 { return 0; } }
function text(s: Dyn<Shape> | Error): string {
  if (s instanceof Error) return s.message;
  return String(s.area());
}
function failed(s: Dyn<Shape> | Error): boolean { return Error.isError(s); }
function isDot(s: Dyn<Shape> | Dot): boolean { return s instanceof Dot; }
function main() {
  const shape = (): Dyn<Shape> => new Sq();
  console.log(text(shape()), text(new Error("no")));
  console.log(failed(shape()), failed(new Error("no")));
  console.log(isDot(shape()), isDot(new Dot()));
}
// case: dyn_class_pattern
// error: a 'Dyn<Shape>' keeps no record of its value's class, so a pattern naming a class can't test it; add a method to the interface that says
interface Shape { n: i64; area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Named { name: string = "n"; }
class NamedSq extends Named { n: i64 = 1; area(): i64 { return 1; } }
function name(s: Dyn<Shape> | Named): string {
  return match (s) { case Named({ name }) => name, case _ => "none" };
}
function main() {
  const s: Dyn<Shape> = new NamedSq();
  console.log(name(s));
}
// case: dyn_object_pattern
// error: a 'Dyn<Shape>' has the fields this pattern names, but a pattern can't read them through a Dyn; name the class the pattern is for, as in 'Circle({ radius })'
interface Shape { n: i64; area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Named { name: string = "n"; }
class NamedSq extends Named { n: i64 = 1; area(): i64 { return 1; } }
function n(s: Dyn<Shape> | Sq): i64 {
  return match (s) { case { n } => n, case _ => 0 };
}
function main() {
  const s: Dyn<Shape> = new NamedSq();
  console.log(n(s));
}
// case: dyn_beside_a_matched_class
// expect: n none
// expect: n none
interface Shape { n: i64; area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Named { name: string = "n"; }
class NamedSq extends Named { n: i64 = 1; area(): i64 { return 1; } }
function name(s: Dyn<Shape> | Named): string {
  return match (s) { case Named({ name }) => name, case _ => "none" };
}
function given(s: Dyn<Shape> | Named): string {
  return match (s) { case { name } => name, case _ => "none" };
}
function main() {
  const shape = (): Dyn<Shape> => new Sq();
  console.log(name(new Named()), name(shape()));
  console.log(given(new Named()), given(shape()));
}
// case: dyn_object_pattern_held_class
// error: a 'Dyn<Sh>' keeps no record of the fields its value adds beyond the interface, so an object pattern can't test it; add a method to the interface that says
interface Sh {
  area(): i64;
}
class Q {
  q: i64 = 7;
  area(): i64 {
    return 1;
  }
}
function pick(v: Dyn<Sh> | Q | null): i64 {
  return match (v) {
    case { q } => q,
    case _ => 0,
  };
}
function main() {
  const d: Dyn<Sh> = new Q();
  console.log(pick(d));
}
// case: dyn_interface_result
// error: 'make' returns the interface type 'Shape', which each type implementing 'Factory' gives its own way, so a Dyn can't call it; have it return 'Dyn<Shape>'
interface Shape {
  area(): i64;
}

interface Factory {
  make(): Shape;
}

class Sq {
  area(): i64 {
    return 1;
  }
}

class F {
  make(): Sq {
    return new Sq();
  }
}

function main() {
  const f: Dyn<Factory> = new F();
  const s = f.make();
}
// case: dyn_interface_result_slot
// expect: 7
interface Shape { area(): i64; }
interface Maker { make(): Shape; id(): i64; }
class Sq { area(): i64 { return 1; } }
class M { make(): Sq { return new Sq(); } id(): i64 { return 7; } }
function main() {
  const d: Dyn<Maker> = new M();
  console.log(d.id());
}
// case: dyn_into_other_dyn
// error: a 'Dyn<Shape>' can't become a 'Dyn<Empty>' yet
interface Empty {}
interface Shape { area(): i64; }
class Sq { s: string; constructor(s: string) { this.s = s; } area(): i64 { return this.s.length as i64; } }
function main() {
  const s: Dyn<Shape> = new Sq("abc" + "");
  const g: Dyn<Empty> = s;
  const h = g.clone();
  console.log(1);
}
// case: dyn_lend_mut
// error: this is part of a value read through a Dyn, which gives a copy, so lending it mutably would change only the copy; change it through a method
interface HasInner { inner: Inner; }
class Inner { m: Map<string, i64> = new Map(); xs: i64[] = []; o: Map<string, i64> | null = new Map<string, i64>(); t: [Map<string, i64>, i64] = [new Map<string, i64>(), 1]; }
class H { inner: Inner = new Inner(); }
interface HasM { m: Map<string, i64>; }
class M { m: Map<string, i64> = new Map(); }
interface HasOpt { o: Map<string, i64> | null; }
class O { o: Map<string, i64> | null = new Map<string, i64>(); }
interface Box { inner: Inner; touch(this: Mut<this>): void; get(): Inner; }
class B { inner: Inner = new Inner(); touch(this: Mut<this>) { this.inner.m.set("t", 1); this.inner.xs.push(1); this.inner.xs[0] = 5; } get(): Inner { return this.inner.clone(); } }
interface HasM2 { m: Map<string, i64>; } class M2 { m: Map<string, i64> = new Map<string, i64>(); } function g(m: Mut<Map<string, i64>>) { m.set("a", 1); } function main() { let d: Dyn<HasM2> = new M2(); g(d.m); console.log(d.m.size); }
// case: dyn_methods
// expect: 4 9 0 13
// expect: sq n n!
// expect: 5 6
// expect: closed main shutting
interface Shape {
  label: string;
  area(): i64;
  grow(this: Mut<this>, by: i64): void;
}

class Base {
  label: string;
  constructor(label: string) {
    this.label = label;
  }
  area(): i64 {
    return 0;
  }
}

class Sq {
  side: i64;
  label: string = "sq";
  constructor(side: i64) {
    this.side = side;
  }
  area(): i64 {
    return this.side * this.side;
  }
  grow(this: Mut<this>, by: i64) {
    this.side += by;
  }
}

class Named extends Base {
  tags: string[];
  constructor(name: string) {
    super(name);
    this.tags = [name + "!"];
  }
  grow(this: Mut<this>, by: i64) {
    this.tags.push("x");
  }
  get first(): string {
    return this.tags[0];
  }
}

interface Tagged {
  first: string;
}

interface Door {
  close(this: Own<this>): string;
}

class Gate {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  close(this: Own<this>): string {
    return "closed " + this.name;
  }
}

class Port {
  close(): string {
    return "shutting";
  }
}

function total(shapes: Ref<Dyn<Shape>[]>): i64 {
  let sum = 0;
  for (const s of shapes) sum += s.area();
  return sum;
}

function main() {
  let shapes: Dyn<Shape>[] = [new Sq(2), new Sq(3), new Named("n" + "")];
  console.log(shapes[0].area(), shapes[1].area(), shapes[2].area(), total(shapes));
  const t: Dyn<Tagged> = new Named("n" + "");
  console.log(shapes[0].label, shapes[2].label, t.first);
  let one: Dyn<Shape> = new Sq(2);
  one.grow(3);
  const big = one.area() / 5;
  one.grow(1);
  console.log(big, one.area() / 6);
  const g: Dyn<Door> = new Gate("main" + "");
  const p: Dyn<Door> = new Port();
  const a = g.close();
  const b = p.close();
  console.log(a, b);
}
// case: dyn_missing_method
// error: method 'area' is missing in type 'Circle' but required in type 'Shape'
interface Shape {
  area(): i64;
}

class Circle {
  r: i64 = 1;
}

function main() {
  const s: Dyn<Shape> = new Circle();
}
// case: dyn_mut_method
// error: 'bump' changes its object, and this one is read through a Dyn, which gives a copy; change it through a method
interface HasInner { inner: Inner; }
class Inner { m: Map<string, i64> = new Map(); xs: i64[] = []; o: Map<string, i64> | null = new Map<string, i64>(); t: [Map<string, i64>, i64] = [new Map<string, i64>(), 1]; }
class H { inner: Inner = new Inner(); }
interface HasM { m: Map<string, i64>; }
class M { m: Map<string, i64> = new Map(); }
interface HasOpt { o: Map<string, i64> | null; }
class O { o: Map<string, i64> | null = new Map<string, i64>(); }
interface Box { inner: Inner; touch(this: Mut<this>): void; get(): Inner; }
class B { inner: Inner = new Inner(); touch(this: Mut<this>) { this.inner.m.set("t", 1); this.inner.xs.push(1); this.inner.xs[0] = 5; } get(): Inner { return this.inner.clone(); } }
class C { n: i64 = 0; bump(this: Mut<this>) { this.n++; } } interface HasC { c: C; } class HC { c: C = new C(); } function main() { let d: Dyn<HasC> = new HC(); d.c.bump(); console.log(d.c.n); }
// case: dyn_mut_through_const
// error: cannot call 'bump' on 'one' because it is a constant
interface Counter {
  bump(this: Mut<this>): void;
}

class C {
  n: i64 = 0;
  bump(this: Mut<this>) {
    this.n++;
  }
}

function main() {
  const one: Dyn<Counter> = new C();
  one.bump();
}
// case: dyn_nested_clone
// expect: 0 1 2 3 4
// expect: 0 1
// Interfaces that change nothing share their Dyn's value between clones, inner Dyns too.
interface Counter { bump(): i64; }
interface Outerish { total(): i64; }
class Hits {
  n: Atomic<i64> = new Atomic(0);
  bump(): i64 { return this.n.add(1); }
}
class Outer {
  inner: Dyn<Counter>;
  constructor(c: Dyn<Counter>) { this.inner = c; }
  total(): i64 { return this.inner.bump(); }
}
function main() {
  const d: Dyn<Outerish> = new Outer(new Hits());
  const a = d.total();
  const b = d.total();
  const e = d.clone();
  const x = d.total();
  const y = e.total();
  const z = d.total();
  console.log(a, b, x, y, z);
  const h: Dyn<Counter> = new Hits();
  const h1 = h.bump();
  const h2 = h.bump();
  console.log(h1, h2);
}
// case: dyn_not_interface
// error: 'Dyn' takes the interface its values implement, like 'Dyn<Handler>'
function main() {
  const d: Dyn<i64> = 1;
}
// case: dyn_own_moves
// error: 'g' was moved, so it can't be used here
interface Door {
  close(this: Own<this>): string;
}

class Gate {
  close(this: Own<this>): string {
    return "closed";
  }
}

function main() {
  const g: Dyn<Door> = new Gate();
  const a = g.close();
  const b = g.close();
}
// case: dyn_own_panic
// panic: attempt to divide by zero
interface Door { close(this: Own<this>, by: i64): string; }
class Gate {
  name: string;
  constructor(name: string) { this.name = name; }
  close(this: Own<this>, by: i64): string { const z = 10 / by; return "closed " + this.name + z; }
}
class Port {
  name: string;
  constructor(name: string) { this.name = name; }
  close(by: i64): string { const z = 10 / by; return "shut " + this.name + z; }
}
function main() {
  const p: Dyn<Door> = new Port("p" + "");
  const s = "keep" + "";
  console.log(p.close(0));
}
// case: dyn_own_reference
// error: 'get' takes its object over and frees it, so the reference it gives would point at nothing
interface Named { get(this: Own<this>): Ref<string>; }
class Impl {
  name: string;
  constructor(name: string) { this.name = name; }
  get(): Ref<string> { return this.name; }
}
function main() {
  const d: Dyn<Named> = new Impl("hello" + " world");
  const r = d.get();
  const junk = "zzzzzzzzzzzzzzzz" + "zzzz";
  console.log(r, junk);
}
// case: dyn_primitive
// expect: 2
interface Empty {}
function main() {
  const e: Dyn<Empty> = "str" + "ing";
  const f: Dyn<Empty> = 5;
  let arr: Dyn<Empty>[] = [e, f];
  console.log(arr.length);
}
// case: dyn_reference_borrows
// error: cannot change 'd' while 'r' borrows 'd'
interface Named { get(): Ref<string>; }
class Impl {
  name: string;
  constructor(name: string) { this.name = name; }
  get(): Ref<string> { return this.name; }
}
function main() {
  let d: Dyn<Named> = new Impl("hello" + " world");
  const r = d.get();
  d = new Impl("other" + "");
  console.log(r);
}
// case: dyn_shared_state
// expect: 0 1 2
// expect: 3
// A Dyn whose interface changes nothing is shared by its copies, so state it keeps in an Atomic
// is one state, through an async callable's calls too.
interface Counter { next(): i64; }
class Ticks { n: Atomic<i64> = new Atomic(0); next(): i64 { return this.n.add(1); } }
type Fn = () => Promise<i64>;
async function main(): Promise<void> {
  const counter: Dyn<Counter> = new Ticks();
  const holder = { counter: counter };
  const f: Fn = async () => holder.counter.next();
  const a = await f();
  const b = await f();
  const c = await f();
  console.log(a, b, c);
  const g = f.clone();
  const d = await g();
  console.log(d);
}
// case: dyn_tasks
// expect: 3200 64
interface Handler {
  handle(n: i64): i64;
}

class Double {
  handle(n: i64): i64 {
    return n * 2;
  }
}

class Tagged {
  tag: string;
  constructor(tag: string) {
    this.tag = tag;
  }
  handle(n: i64): i64 {
    return n + (this.tag.length as i64);
  }
}

async function run(hs: Dyn<Handler>[], n: i64): Promise<i64> {
  let total = 0;
  for (const h of hs) {
    total += h.handle(n);
    await yieldNow();
  }
  return total;
}

async function main() {
  let tasks: JoinHandle<i64>[] = [];
  for (let n = 0; n < 64; n++) {
    let hs: Dyn<Handler>[] = [new Double(), new Tagged("ab" + "")];
    tasks.push(spawn(run(hs, 16)));
  }
  let sum = 0;
  let count = 0;
  for (let n = 0; n < 64; n++) {
    const t = tasks.pop()!;
    const got = await t;
    sum += got;
    count++;
  }
  console.log(sum, count);
}
// case: dyn_uncopyable
// panic: can't be copied
// A Dyn whose interface changes its value is copied by cloning; one holding an Atomic can't
// be, so the copy an async callable makes for its call panics rather than split the state.
interface Counter { label: string; bump(this: Mut<this>): i64; }
class Ticks { label: string = "ticks"; n: Atomic<i64> = new Atomic(0); bump(this: Mut<this>): i64 { return this.n.add(1); } }
type Fn = () => Promise<string>;
async function main(): Promise<void> {
  const counter: Dyn<Counter> = new Ticks();
  const holder = { counter: counter };
  const f: Fn = async () => holder.counter.label;
  const r = await f();
  console.log(r);
}
// case: dyn_undeclared_mut
// error: 'C' can't be a 'Dyn<Counter>': its method 'bump' changes its object, which 'Counter' doesn't declare; declare 'this: Mut<this>' on it in the interface
interface Counter {
  bump(): void;
}

class C {
  n: i64 = 0;
  bump(this: Mut<this>) {
    this.n++;
  }
}

function main() {
  let one: Dyn<Counter> = new C();
}
// case: dyn_into_union
// expect: 9
// expect: none
// A value no member of a union takes as it is goes into the union's one Dyn, boxed.
interface Shape { area(): i64; }
class Sq {
  s: i64;
  name: string;
  constructor(s: i64) { this.s = s; this.name = "sq" + s; }
  area(): i64 { return this.s * this.s; }
}
function describe(x: Dyn<Shape> | null): string {
  if (x === null) return "none";
  return String(x.area());
}
function main() {
  console.log(describe(new Sq(3)));
  console.log(describe(null));
}
// case: dyn_into_union_folded
// A release build runs calls with literal arguments while compiling, where a value goes into the
// union's Dyn as it does at run time.
// mode: release
// expect: 1 b
// expect: object 3 string
// expect: 2 2 1
// expect: 105 5 21
interface Get<T> {
  get(): T;
}
class Held<T> {
  constructor(public v: T) {}
  get(): T {
    return this.v.clone();
  }
}
class Twice extends Held<i64> {
  constructor(v: i64) {
    super(v);
  }
  override get(): i64 {
    return this.v * 2;
  }
}
class Name {
  constructor(public s: string) {}
}
type Any = Dyn<Get<i64>> | Name | string;
class Holder {
  held: Dyn<Get<i64>> | null = null;
}
function boxed<T>(v: T, d: T): T {
  const g: Dyn<Get<T>> | undefined = new Held<T>(v);
  return g !== undefined ? g.get() : d;
}
function made(n: i64): Any {
  if (n === 0) return "s";
  if (n === 1) return new Name("n");
  return new Twice(n);
}
function kind(n: i64): string {
  const a = made(n);
  return typeof a;
}
function which(n: i64): i64 {
  const a = made(n);
  return typeof a === "string" ? 1 : a instanceof Name ? 2 : 3;
}
function field(n: i64): i64 {
  let h = new Holder();
  h.held = new Held<i64>(n);
  return h.held === null ? 1 : 2;
}
function listed(n: i64): i64 {
  const xs: (Dyn<Get<i64>> | null)[] = [new Held<i64>(n), null, new Twice(n)];
  let k: i64 = 0;
  for (const x of xs) if (x !== null) k += 1;
  return k;
}
function mapped(n: i64): i64 {
  let m = new Map<string, Dyn<Get<i64>> | null>();
  m.set("a", new Held<i64>(n));
  m.set("b", null);
  return m.get("a") === null ? 2 : 1;
}
function preset(n: i64, g: Dyn<Get<i64>> | string = new Twice(9)): i64 {
  return typeof g === "string" ? n : n + 100;
}
function filled(n: i64): i64 {
  let g: Dyn<Get<i64>> | undefined = undefined;
  g ??= new Twice(n);
  return g === undefined ? 20 : 21;
}
function main(): void {
  console.log(boxed<i64>(1, 2), boxed<string>("b", "c"));
  console.log(kind(2), which(2), kind(0));
  console.log(field(5), listed(5), mapped(5));
  console.log(preset(5), preset(5, "s"), filled(5));
}
// case: dyn_into_union_comptime
// expect: 3 2 1
// expect: false
interface Shape {
  area(): i64;
}
class Sq {
  constructor(public s: i64) {}
  area(): i64 {
    return this.s * this.s;
  }
}
function made(n: i64): Dyn<Shape> | string | null {
  if (n === 0) return null;
  return n === 1 ? "s" : new Sq(n);
}
function which(n: i64): i64 {
  const m = made(n);
  return m === null ? 1 : typeof m === "string" ? 2 : 3;
}
const EMPTY = made(4) === null;
function main(): void {
  console.log(comptime which(2), comptime which(1), comptime which(0));
  console.log(EMPTY);
}
// case: dyn_out_of_union_folded
// A value read back out of an Option, or widened, while compiling is still in the Dyn it was
// boxed into.
// mode: release
// expect: 332 3 33
// expect: 3 3 9
interface Named {
  name(): string;
}
interface Sized {
  size(): i64;
}
class K {
  constructor(public s: string) {}
  name(): string {
    return this.s;
  }
}
type One = Dyn<Named> | string;
type Maybe = One | null;
type Two = Dyn<Named> | Dyn<Sized> | string | null;
function kind(v: Ref<Two>): i64 {
  return v === null ? 1 : typeof v === "string" ? 2 : 3;
}
function short(v: Ref<One>): i64 {
  return typeof v === "string" ? 2 : 3;
}
function made(n: i64): Maybe {
  return n === 0 ? null : new K("a");
}
function bang(n: i64): i64 {
  const xs: Maybe[] = [made(n), "s"];
  return short(made(n)!) * 100 + short(xs[0]!) * 10 + short(xs[1]!);
}
function mapped(n: i64): i64 {
  let m = new Map<string, One>();
  m.set("a", made(n)!);
  return short(m.get("a")!);
}
function widened(n: i64): i64 {
  const a: One = made(n)!;
  return kind(a as Maybe) * 10 + short(made(n) as One);
}
function two(n: i64): i64 {
  const d: Dyn<Named> = new K("a");
  const t: Two = d;
  return n > 0 ? kind(t!) : 0;
}
function some(n: i64): i64 {
  const m = made(n);
  return match (m) {
    case Some("x") => 5,
    case Some(x) => short(x),
    case None => 9,
  };
}
function main(): void {
  console.log(bang(1), mapped(1), widened(1));
  console.log(two(1), some(1), some(0));
}
// case: dyn_out_of_union_comptime
// expect: 332 3 33
// expect: 3 3 9
interface Named {
  name(): string;
}
interface Sized {
  size(): i64;
}
class K {
  constructor(public s: string) {}
  name(): string {
    return this.s;
  }
}
type One = Dyn<Named> | string;
type Maybe = One | null;
type Two = Dyn<Named> | Dyn<Sized> | string | null;
function kind(v: Ref<Two>): i64 {
  return v === null ? 1 : typeof v === "string" ? 2 : 3;
}
function short(v: Ref<One>): i64 {
  return typeof v === "string" ? 2 : 3;
}
function made(n: i64): Maybe {
  return n === 0 ? null : new K("a");
}
function bang(n: i64): i64 {
  const xs: Maybe[] = [made(n), "s"];
  return short(made(n)!) * 100 + short(xs[0]!) * 10 + short(xs[1]!);
}
function mapped(n: i64): i64 {
  let m = new Map<string, One>();
  m.set("a", made(n)!);
  return short(m.get("a")!);
}
function widened(n: i64): i64 {
  const a: One = made(n)!;
  return kind(a as Maybe) * 10 + short(made(n) as One);
}
function two(n: i64): i64 {
  const d: Dyn<Named> = new K("a");
  const t: Two = d;
  return n > 0 ? kind(t!) : 0;
}
function some(n: i64): i64 {
  const m = made(n);
  return match (m) {
    case Some("x") => 5,
    case Some(x) => short(x),
    case None => 9,
  };
}
function main(): void {
  console.log(comptime bang(1), comptime mapped(1), comptime widened(1));
  console.log(comptime two(1), comptime some(1), comptime some(0));
}
// case: union_member_kept_folded
// A value keeps the member it went into a union as while a release build runs a call, through a
// '?:' and an 'as', beside a class its Dyn holds.
// mode: release
// expect: ks1 b1 b1
// expect: 5
// expect: n1 btrue nil bfalse
interface Named {
  name(): string;
}
interface Sized {
  size(): i64;
}
class K {
  constructor(public s: string) {}
  name(): string {
    return this.s;
  }
}
class KS extends K {
  constructor(s: string) {
    super(s);
  }
  override name(): string {
    return "ks";
  }
}
type Beside = Dyn<Named> | K;
type Two = Dyn<Named> | Dyn<Sized>;
type Num = boolean | 1 | 2 | null;
function beside(n: i64): string {
  const u: Beside = new KS("b");
  return (u as Dyn<Named>).name() + n;
}
function boxed(n: i64): string {
  const d: Dyn<Named> = new K("b");
  const u: Beside = d;
  return (u as Dyn<Named>).name() + n;
}
function plain(n: i64): string {
  const u: Beside = new K("b");
  return (u as K).s + n;
}
function two(n: i64): Two {
  const d: Dyn<Named> = new K("b");
  return d;
}
function held(u: Ref<Two | null>): i64 {
  return u === null ? 0 : 5;
}
function chosen(n: i64): i64 {
  return held((n > 0 ? two(n) : two(0)) as Two | null);
}
function made(n: i64): Num {
  if (n === 0) return 1;
  if (n === 1) return true;
  return n === 2 ? null : false;
}
function told(v: Ref<Num>): string {
  if (v === null) return "nil";
  return typeof v === "boolean" ? `b${v}` : `n${v}`;
}
function widened(n: i64): string {
  return told((n >= 0 ? made(n) : made(0)) as Num);
}
function main(): void {
  console.log(beside(1), boxed(1), plain(1));
  console.log(chosen(1));
  console.log(widened(0), widened(1), widened(2), widened(3));
}
// case: union_member_kept_comptime
// expect: dyn1 dyn1 b1
// expect: 5
// expect: n1 btrue nil bfalse
interface Named {
  name(): string;
}
interface Sized {
  size(): i64;
}
class K {
  constructor(public s: string) {}
  name(): string {
    return this.s;
  }
}
class KS extends K {
  constructor(s: string) {
    super(s);
  }
  override name(): string {
    return "ks";
  }
}
type Beside = Dyn<Named> | K;
type Two = Dyn<Named> | Dyn<Sized>;
type Num = boolean | 1 | 2 | null;
function beside(n: i64): string {
  const u: Beside = new KS("b");
  const kept = u as Dyn<Named>;
  return `dyn${n}`;
}
function boxed(n: i64): string {
  const d: Dyn<Named> = new K("b");
  const u: Beside = d;
  const kept = u as Dyn<Named>;
  return `dyn${n}`;
}
function plain(n: i64): string {
  const u: Beside = new K("b");
  return (u as K).s + n;
}
function two(n: i64): Two {
  const d: Dyn<Named> = new K("b");
  return d;
}
function held(u: Ref<Two | null>): i64 {
  return u === null ? 0 : 5;
}
function chosen(n: i64): i64 {
  return held((n > 0 ? two(n) : two(0)) as Two | null);
}
function made(n: i64): Num {
  if (n === 0) return 1;
  if (n === 1) return true;
  return n === 2 ? null : false;
}
function told(v: Ref<Num>): string {
  if (v === null) return "nil";
  return typeof v === "boolean" ? `b${v}` : `n${v}`;
}
function widened(n: i64): string {
  return told((n >= 0 ? made(n) : made(0)) as Num);
}
function main(): void {
  console.log(comptime beside(1), comptime boxed(1), comptime plain(1));
  console.log(comptime chosen(1));
  console.log(comptime widened(0), comptime widened(1), comptime widened(2), comptime widened(3));
}
// case: union_member_asked_folded
// Which fields a value has, and whether it is a literal member, is told by the member it is held as
// while a release build runs a call.
// mode: release
// expect: ABB ABA true
// expect: true nil true true
type A = { x: i64 };
type B = { x: i64; y: i64 | null };
function which(u: Ref<A | B>): string {
  return "y" in u ? "B" : "A";
}
function chosen(k: i64): string {
  const a: A = { x: k };
  const b: B = { x: k, y: null };
  return which(a) + which(b) + which(k > 0 ? b : a);
}
function alone(k: i64): boolean {
  const b: B = { x: k, y: null };
  return "y" in b;
}
function told(k: i64): string {
  const u: true | string | null = k > 0 ? true : null;
  const v = u as true | null;
  return v === null ? "nil" : `${v}`;
}
function only(k: i64): boolean {
  const u: true | i64 = k > 0 ? true : 7;
  return u as true;
}
function over(x: i64): true;
function over(x: string): i64;
function over(x: i64 | string): true | i64 {
  return typeof x === "string" ? 5 : true;
}
function main(): void {
  console.log(chosen(1), chosen(0), alone(1));
  console.log(told(1), told(0), only(1), over(1));
}
// case: union_member_asked_comptime
// expect: ABB ABA true
// expect: true nil true true
type A = { x: i64 };
type B = { x: i64; y: i64 | null };
function which(u: Ref<A | B>): string {
  return "y" in u ? "B" : "A";
}
function chosen(k: i64): string {
  const a: A = { x: k };
  const b: B = { x: k, y: null };
  return which(a) + which(b) + which(k > 0 ? b : a);
}
function alone(k: i64): boolean {
  const b: B = { x: k, y: null };
  return "y" in b;
}
function told(k: i64): string {
  const u: true | string | null = k > 0 ? true : null;
  const v = u as true | null;
  return v === null ? "nil" : `${v}`;
}
function only(k: i64): boolean {
  const u: true | i64 = k > 0 ? true : 7;
  return u as true;
}
function over(x: i64): true;
function over(x: string): i64;
function over(x: i64 | string): true | i64 {
  return typeof x === "string" ? 5 : true;
}
function main(): void {
  console.log(comptime chosen(1), comptime chosen(0), comptime alone(1));
  console.log(comptime told(1), comptime told(0), comptime only(1), comptime over(1));
}
// case: dyn_quoted_member_names
// expect: 42
// Interface member names with quotes, backslashes, and newlines are hex-escaped in LLVM IR (F-2439).
interface Weird {
  "a\"b\\c\n;injected": string;
  "m\"()\n@evil"(): i64;
  ok(): i64;
}
class Impl {
  "a\"b\\c\n;injected": string = "ok";
  "m\"()\n@evil"(): i64 { return 99; }
  ok(): i64 { return 42; }
}
function main() {
  const d: Dyn<Weird> = new Impl();
  console.log(d.ok());
}
// case: dyn_field_write
// expect: 2 bo
// expect: 7 2
// A field written through a Dyn changes the value the Dyn holds, dropping what it held.
interface Counter { n: i64; name: string; }
class C { n: i64 = 1; name: string = "an" + ""; }
class D { extra: i64 = 0; n: i64 = 0; name: string = "d"; }
function bump(c: Mut<Dyn<Counter>>) { c.n = c.n + 5; }
function main() {
  let d: Dyn<Counter> = new C();
  d.n = 2;
  d.name = "bo" + "";
  console.log(d.n, d.name);
  let p: Dyn<Counter> = new D();
  p.n = 2;
  bump(p);
  let q = p.clone();
  q.n = 2;
  console.log(p.n, q.n);
}
// case: dyn_field_write_readonly
// error: cannot assign to 'id' because it is a read-only property
interface Keyed { readonly id: i64; }
class K { id: i64 = 1; }
function main() { let d: Dyn<Keyed> = new K(); d.id = 2; }
// case: dyn_field_write_shared
// error: because 'd' is a shared reference ('Ref'), which only reads
interface Counter { n: i64; }
class C { n: i64 = 1; }
function set(d: Ref<Dyn<Counter>>) { d.n = 2; }
function main() { let d: Dyn<Counter> = new C(); set(d); }
// case: dyn_field_write_const
// error: cannot assign to 'd.n'
interface Counter { n: i64; }
class C { n: i64 = 1; }
function main() { const d: Dyn<Counter> = new C(); d.n = 2; }
// case: dyn_field_write_setter
// expect: set 4
// expect: 4
// A class giving the field with accessors runs its setter.
interface Counter { n: i64; }
class C {
  v: i64 = 1;
  get n(): i64 { return this.v; }
  set n(x: i64) { console.log("set", x); this.v = x; }
}
function main() { let d: Dyn<Counter> = new C(); d.n = 4; console.log(d.n); }
// case: dyn_field_write_getter_only
// panic: cannot set 'n' through a Dyn: 'C' gives it with a getter alone
interface Counter { n: i64; }
class C { get n(): i64 { return 1; } }
function main() { let d: Dyn<Counter> = new C(); d.n = 4; }

// case: dyn_devirtualized
// A `const` Dyn declared with a value boxed in place calls its type's method directly; one given
// a Dyn made elsewhere still reads its vtable.
// mode: llvm
// ir: invoke i64 @"fsh.dyn.
interface Shape {
  area(): i64;
}
class Sq {
  side: i64;
  constructor(side: i64) {
    this.side = side;
  }
  area(): i64 {
    return this.side * this.side;
  }
}
function main() {
  const d: Dyn<Shape> = new Sq(3);
  console.log(d.area());
}

// case: dyn_devirtualized_runs
// expect: 9
// expect: 4
// expect: 9 4
interface Shape {
  area(): i64;
}
class Sq {
  side: i64;
  constructor(side: i64) {
    this.side = side;
  }
  area(): i64 {
    return this.side * this.side;
  }
}
class Rect {
  w: i64;
  h: i64;
  constructor(w: i64, h: i64) {
    this.w = w;
    this.h = h;
  }
  area(): i64 {
    return this.w * this.h;
  }
}
function pick(square: boolean): Dyn<Shape> {
  if (square) return new Sq(3);
  return new Rect(1, 4);
}
function main() {
  const d: Dyn<Shape> = new Sq(3);
  console.log(d.area());
  let e: Dyn<Shape> = new Sq(5);
  e = pick(false);
  console.log(e.area());
  const shapes: Dyn<Shape>[] = [new Sq(3), new Rect(2, 2)];
  console.log(shapes[0]!.area(), shapes[1]!.area());
}

// case: dyn_void_method_for_undefined
// error: types of method 'get' are incompatible
interface Source<T> {
  get(): T;
}
class Quiet {
  n = 1;
  get(): void {}
}
class Holder<T> {
  constructor(public s: Dyn<Source<T>>) {}
  go(): T {
    return this.s.get();
  }
}
function main(): void {
  const h = new Holder<undefined>(new Quiet());
  console.log(h.go() === undefined);
}

// case: dyn_narrower_refinement
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C(5 as Low); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_brand
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'Brand<i64, "Id">', and this may be any 'i64'
type Id = Brand<i64, "Id">;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Id) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C(5 as Id); b.v++; console.log(b.name()); }

// case: dyn_narrower_pattern
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only '`a-${string}`', and this may be any 'string'
type Key = `a-${string}`;
interface I { v: string; name(): string; }
class C implements I {
  constructor(public v: Key) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C("a-1"); b.v = "zz"; console.log(b.name()); }

// case: dyn_narrower_max_length
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'string & MaxLength<3>', and this may be any 'string'
type Short = string & MaxLength<3>;
interface I { v: string; name(): string; }
class C implements I {
  constructor(public v: Short) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C("abc" as Short); b.v = "long"; console.log(b.name()); }

// case: dyn_narrower_literal
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only '"a" | "b"', and this may be any 'string'
interface I { v: string; name(): string; }
class C implements I {
  constructor(public v: "a" | "b") {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C("a"); b.v = "zz"; console.log(b.name()); }

// case: dyn_narrower_optional
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64', and this may be any 'i64 | null'
interface I { v?: i64; name(): string; }
class C implements I {
  constructor(public v: i64) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C(1); b.v = undefined; console.log(b.name()); }

// case: dyn_narrower_union
// error: through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64'
interface I { v: i64 | string; name(): string; }
class C implements I {
  constructor(public v: i64) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C(1); b.v = "x"; console.log(b.name()); }

// case: dyn_narrower_array
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>[]', and this may be any 'i64[]'
type Low = i64 & Range<0, 100>;
interface I { v: i64[]; name(): string; }
class C implements I {
  constructor(public v: Low[]) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C([]); b.v = [250]; console.log(b.name()); }

// case: dyn_narrower_object
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only '{ w: i64; z: string }', and this may be any '{ w: i64 }'
interface I { v: { w: i64 }; name(): string; }
class C implements I {
  constructor(public v: { w: i64; z: string }) {}
  name(): string { return this.v.z; }
}
function main() { let b: Dyn<I> = new C({ w: 1, z: "z" }); b.v = { w: 2 }; console.log(b.name()); }

// case: dyn_narrower_inherited
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface J { v: i64; }
interface I extends J { name(): string; }
class B { constructor(public v: Low) {} }
class C extends B implements I {
  constructor() { super(5 as Low); }
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C(); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_generic
// error: cannot assign to 'v' through a 'Dyn<I<i64>>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I<T> { v: T; name(): string; }
class C implements I<Low> {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I<i64>> = new C(5 as Low); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_generic_class
// error: its 'v' takes only 'i64 & Range<0, 100>'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C<T> {
  constructor(public v: T) {}
  name(): string { return JSON.stringify(this.v); }
}
function f<T extends I>(x: T): Dyn<I> { return x; }
function main() { let b = f(new C<Low>(5 as Low)); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_setter
// error: class 'C' incorrectly implements 'I': the setter of 'v' takes only 'i64 & Range<0, 100>', where 'I' may be given any 'i64'; let the setter take that, or make 'v' readonly in 'I'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(private q: Low) {}
  get v(): Low { return this.q; }
  set v(x: Low) { this.q = x; }
  name(): string { return `${this.q}`; }
}
function main() { let b: Dyn<I> = new C(5 as Low); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_lent
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function f(b: Mut<Dyn<I>>) { b.v = 250; }
function main() { let b: Dyn<I> = new C(5 as Low); f(b); console.log(b.name()); }

// case: dyn_narrower_in_array
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function main() { let xs: Dyn<I>[] = []; xs.push(new C(5 as Low)); for (const x of mut xs) x.v = 250; }

// case: dyn_narrower_in_map
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function main() {
  let m = new Map<string, Dyn<I>>();
  m.set("k", new C(5 as Low));
  m.update("k", (x) => { x.v = 250; });
}

// case: dyn_narrower_argument
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function f(b: Dyn<I>): string { let c = b; c.v = 250; return c.name(); }
function main() { console.log(f(new C(5 as Low))); }

// case: dyn_narrower_return
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function f(): Dyn<I> { return new C(5 as Low); }
function main() { let b = f(); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_type_parameter
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function f<T extends I>(x: T): Dyn<I> { return x; }
function main() { let b = f(new C(5 as Low)); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_object_type
// error: cannot assign to 'v' through a 'Dyn<I>', which may hold a 'C': its 'v' takes only 'i64 & Range<0, 100>', and this may be any 'i64'
type Low = i64 & Range<0, 100>;
type I = { v: i64; name(): string };
class C {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
function main() { let b: Dyn<I> = new C(5 as Low); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_object_literals
// error: its 'v' takes only '"a" | "b"', and this may be any 'string'
interface I { v: string; }
function main() { const q: { v: "a" | "b" } = { v: "a" }; let b: Dyn<I> = q; b.v = "zz"; console.log(b.v); }

// case: dyn_narrower_unwritten
// expect: 5 5
// expect: C C
// expect: 1
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
interface Named { name: string; n?: i64; }
class Thing {
  name = "C";
  n: i64 = 1;
}
function main() {
  const b: Dyn<I> = new C(5 as Low);
  console.log(b.v, b.name());
  const d: Dyn<Named> = new Thing();
  console.log(d.name, `${d.name}`);
  console.log(d.n);
}

// case: dyn_narrower_other_dyn
// expect: 7 5
type Low = i64 & Range<0, 100>;
interface J { v: i64; }
interface I { v: i64; name(): string; }
class C implements I {
  constructor(public v: Low) {}
  name(): string { return `${this.v}`; }
}
class D { v: i64 = 1; }
function main() {
  let d: Dyn<J> = new D();
  d.v = 7;
  const b: Dyn<I> = new C(5 as Low);
  console.log(d.v, b.name());
}

// case: dyn_narrower_getter
// expect: 5 5
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(private q: Low) {}
  get v(): Low { return this.q; }
  name(): string { return `${this.q}`; }
}
function main() { const b: Dyn<I> = new C(5 as Low); console.log(b.v, b.name()); }

// case: dyn_narrower_setter_wide
// expect: 50
type Low = i64 & Range<0, 100>;
interface I { v: i64; name(): string; }
class C implements I {
  constructor(private q: Low) {}
  get v(): i64 { return this.q; }
  set v(x: i64) { this.q = (x % 100) as Low; }
  name(): string { return `${this.q}`; }
}
function main() { let b: Dyn<I> = new C(5 as Low); b.v = 250; console.log(b.name()); }

// case: dyn_narrower_same_types
// expect: 7 b 250
type Low = i64 & Range<0, 100>;
interface I { v: Low; s: "a" | "b"; u: i64 | string; }
class C implements I {
  v = 5 as Low;
  s: "a" | "b" = "a";
  u: i64 | string = "w";
}
function main() { let b: Dyn<I> = new C(); b.v = 7 as Low; b.s = "b"; b.u = 250; console.log(b.v, b.s, b.u); }

// case: dyn_narrower_object_refined
// expect: 250
type Low = i64 & Range<0, 100>;
// An object has no methods to read its field as what it was made with.
interface I { v: i64; }
function main() { const q = { v: 5 as Low }; let b: Dyn<I> = q; b.v = 250; console.log(b.v); }

// case: dyn_narrower_relabelled
// error: a 'Dyn<S<i64 & Range<0, 100>>>' can't become a 'Dyn<S<i64>>' yet
type Low = i64 & Range<0, 100>;
interface S<T> { set(this: Mut<this>, x: T): void; }
class C {
  constructor(public v: Low) {}
  set(this: Mut<this>, x: Low): void { this.v = x; }
}
function main() { const b: Dyn<S<Low>> = new C(5 as Low); let c: Dyn<S<i64>> = b; c.set(250); }

// case: dyn_narrower_relabelled_field
// error: a 'Dyn<I<i64>>' can't become a 'Dyn<I<i64 & Range<0, 100>>>' yet
type Low = i64 & Range<0, 100>;
interface I<T> { v: T; }
class K { v: i64 = 250; }
function main() { const b: Dyn<I<i64>> = new K(); const c: Dyn<I<Low>> = b; const x: Low = c.v; console.log(x); }

// case: dyn_narrower_relabelled_lent
// error: is not assignable to parameter of type 'Mut<Dyn<I<i64>>>'
type Low = i64 & Range<0, 100>;
interface I<T> { v: T; }
class C {
  constructor(public v: Low) {}
  set(this: Mut<this>, x: Low): void { this.v = x; }
}
function f(b: Mut<Dyn<I<i64>>>) { b.v = 250; }
function main() { let b: Dyn<I<Low>> = new C(5 as Low); f(b); console.log(b.v); }

// case: dyn_narrower_relabelled_read
// expect: 5
type Low = i64 & Range<0, 100>;
// Only read, a Dyn of the refined type is one of its base.
interface R<T> { readonly v: T; get(): T; }
class C { v: Low = 5 as Low; get(): Low { return this.v; } }
function main() { const b: Dyn<R<Low>> = new C(); const c: Dyn<R<i64>> = b; console.log(c.get()); }

// case: dyn_narrower_generic_same
// expect: 7
// expect: 250 25
// expect: 9
type Low = i64 & Range<0, 100>;
interface I<T> { v: T; }
class G<T> { constructor(public v: T) {} }
function make<T>(x: T): Dyn<I<T>> { return new G<T>(x); }
function put<T>(b: Mut<Dyn<I<T>>>, x: T): void { b.v = x; }
function main() {
  let a: Dyn<I<Low>> = new G<Low>(5 as Low);
  a.v = 7 as Low;
  console.log(a.v);
  let b = make<i64>(1);
  b.v = 250;
  let c = make<Low>(1 as Low);
  c.v = 25 as Low;
  console.log(b.v, c.v);
  put(a, 9 as Low);
  console.log(a.v);
}

// case: dyn_relabelled_returned
// error: type '() => Dyn<T0<i64 & Range<0, 100>>>' is not assignable to type '() => Dyn<T0<i64>>'
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
function mk(): Dyn<T0<Low>> {
  return new A();
}
function main() {
  const f: () => Dyn<T0<i64>> = mk;
  let d = f();
  d.v = 250;
  console.log(d.name());
}

// case: dyn_relabelled_argument
// error: is not assignable to parameter of type '() => Dyn<T0<i64>>'
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
function mk(): Dyn<T0<Low>> {
  return new A();
}
function run(f: () => Dyn<T0<i64>>) {
  let d = f();
  d.v = 250;
  console.log(d.name());
}
function main() {
  run(() => mk());
}

// case: dyn_relabelled_mapped
// error: is not assignable to type 'Dyn<T0<i64>>[]'
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
function main() {
  let xs: Dyn<T0<i64>>[] = [1, 2].map((_x): Dyn<T0<Low>> => new A());
  xs[0]!.v = 250;
  console.log(xs[0]!.name());
}

// case: dyn_relabelled_promised
// error: type 'Promise<Dyn<T0<i64 & Range<0, 100>>>>' is not assignable to type 'Promise<Dyn<T0<i64>>>'
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
async function mk(): Promise<Dyn<T0<Low>>> {
  return new A();
}
async function main(): Promise<void> {
  const p: Promise<Dyn<T0<i64>>> = mk();
  let d = await p;
  d.v = 250;
  console.log(d.name());
}

// case: dyn_relabelled_yielded
// error: is not assignable to type 'Generator<Dyn<T0<i64>>>'
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
function* mk(): Generator<Dyn<T0<Low>>> {
  yield new A();
}
function main() {
  const p: Generator<Dyn<T0<i64>>> = mk();
  for (const x of p) {
    let d = x;
    d.v = 250;
    console.log(d.name());
  }
}

// case: dyn_relabelled_by_method
// error: a 'Dyn<S<i64 & Range<0, 100>>>' can't become a 'Dyn<S<i64>>' yet
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
interface S<T> {
  get(): Dyn<T0<T>>;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
class B {
  get(): Dyn<T0<Low>> {
    return new A();
  }
}
function main() {
  const b: Dyn<S<Low>> = new B();
  const c: Dyn<S<i64>> = b;
  let d = c.get();
  d.v = 250;
  console.log(d.name());
}

// case: dyn_relabelled_parameter
// error: is not assignable to
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
function set(d: Dyn<T0<i64>>): string {
  let e = d;
  e.v = 250;
  return e.name();
}
function main() {
  const f: (d: Dyn<T0<Low>>) => string = set;
  console.log(f(new A()));
}

// case: dyn_relabelled_narrower
// error: is not assignable to type '() => Dyn<T0<i64 & Range<0, 100>>>'
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
}
class W {
  v: i64 = 250;
}
function mk(): Dyn<T0<i64>> {
  return new W();
}
function main() {
  const f: () => Dyn<T0<Low>> = mk;
  console.log(f().v);
}

// case: dyn_relabelled_by_method_promise
// error: a 'Dyn<S<i64 & Range<0, 100>>>' can't become a 'Dyn<S<i64>>' yet
type Low = i64 & Range<0, 100>;
interface T0<T> { v: T; name(): string; }
interface S<T> { get(): Promise<Dyn<T0<T>>>; }
class A { v = 5 as Low; name(): string { return `${this.v}`; } }
class B { async get(): Promise<Dyn<T0<Low>>> { return new A(); } }
async function main(): Promise<void> {
  const b: Dyn<S<Low>> = new B();
  const c: Dyn<S<i64>> = b;
  let d = await c.get();
  d.v = 250;
  console.log(d.name());
}

// case: dyn_relabelled_after_its_own
// error: is not assignable to type 'Dyn<Tree<i64>>[]'
type Low = i64 & Range<0, 100>;
interface Tree<T> { kids(): Dyn<Tree<T>>[]; v: T; name(): string; }
class Leaf {
  v = 5 as Low;
  kids(): Dyn<Tree<Low>>[] { return []; }
  name(): string { return `${this.v}`; }
}
function one(d: Dyn<Tree<Low>>): void {
  console.log(d.v);
}
function main() {
  one(new Leaf());
  const low: Dyn<Tree<Low>>[] = [new Leaf()];
  let wide: Dyn<Tree<i64>>[] = low;
  wide[0]!.v = 250;
  console.log(wide[0]!.name());
}

// case: dyn_relabelled_by_own_method
// error: is not assignable to type 'Dyn<Tree<i64>>[]'
type Low = i64 & Range<0, 100>;
interface Tree<T> { kids(): Dyn<Tree<T>>[]; v: T; name(): string; }
class Leaf {
  v = 5 as Low;
  kids(): Dyn<Tree<Low>>[] { return []; }
  name(): string { return `${this.v}`; }
}
function main() {
  const low: Dyn<Tree<Low>>[] = [new Leaf()];
  let wide: Dyn<Tree<i64>>[] = low;
  wide[0]!.v = 250;
  console.log(wide[0]!.name());
}

// case: dyn_relabelled_promises
// error: is not assignable to type 'Promise<Dyn<T0<i64>>>[]'
type Low = i64 & Range<0, 100>;
interface T0<T> { v: T; name(): string; }
class A { v = 5 as Low; name(): string { return `${this.v}`; } }
async function made(): Promise<Dyn<T0<Low>>> { return new A(); }
async function main(): Promise<void> {
  let low: Promise<Dyn<T0<Low>>>[] = [made()];
  let wide: Promise<Dyn<T0<i64>>>[] = low;
  let d = await wide.pop()!;
  d.v = 250;
  console.log(d.name());
}

// case: dyn_relabelled_only_read
// expect: 5 true
// expect: 5
type Low = i64 & Range<0, 100>;
interface Link<T> { next(): Dyn<Link<T>> | null; get(): T; }
class One {
  get(): Low { return 5 as Low; }
  next(): Dyn<Link<Low>> | null { return null; }
}
async function low(): Promise<Low> { return 5 as Low; }
async function main(): Promise<void> {
  const a: Dyn<Link<Low>> = new One();
  const b: Dyn<Link<i64>> = a;
  console.log(b.get(), b.next() === null);
  let ps: Promise<Low>[] = [low()];
  let qs: Promise<i64>[] = ps;
  console.log(await qs.pop()!);
}

// case: dyn_relabelled_lent
// expect: 5
// expect: 5 5
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
interface R<T> {
  readonly v: T;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
function show(d: Ref<Dyn<T0<i64>>>): string {
  return `${d.v}`;
}
function again(d: Ref<Dyn<T0<Low>>>): string {
  return show(d);
}
function mk(): Dyn<R<Low>> {
  return new A();
}
function main() {
  const a: Dyn<T0<Low>> = new A();
  console.log(show(a));
  const f: () => Dyn<R<i64>> = mk;
  console.log(again(a), f().v);
}

// case: dyn_relabelled_lent_cloned
// error: cannot assign to 'v' through a 'Dyn<T0<i64>>', which may hold a 'Dyn<T0<i64 & Range<0, 100>>>'
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
  name(): string;
}
class A {
  v = 5 as Low;
  name(): string {
    return `${this.v}`;
  }
}
function set(d: Ref<Dyn<T0<i64>>>): string {
  let e = d.clone();
  e.v = 250;
  return e.name();
}
function main() {
  const a: Dyn<T0<Low>> = new A();
  console.log(set(a));
}

// case: dyn_relabelled_lent_narrower
// error: is not assignable to
type Low = i64 & Range<0, 100>;
interface T0<T> {
  v: T;
}
class W {
  v: i64 = 250;
}
function show(d: Ref<Dyn<T0<Low>>>): string {
  return `${d.v}`;
}
function main() {
  const a: Dyn<T0<i64>> = new W();
  console.log(show(a));
}

// case: dyn_narrower_only_wide_instances
// expect: 250 g
type Low = i64 & Range<0, 100>;
interface I {
  v: i64;
  name(): string;
}
class G<T extends i64> {
  constructor(public v: T) {}
  name(): string {
    return "g";
  }
}
function box<T extends i64>(x: T): Dyn<I> {
  return new G<T>(x);
}
function main() {
  let b = box<i64>(5);
  b.v = 250;
  console.log(b.v, b.name());
}

// case: dyn_narrower_never_made
// expect: 7
interface I {
  v: i64;
}
class G<T extends i64> {
  constructor(public v: T) {}
}
class W {
  v: i64 = 5;
}
function box<T extends i64>(x: T): Dyn<I> {
  return new G<T>(x);
}
function main() {
  let b: Dyn<I> = new W();
  b.v = 7;
  console.log(b.v);
}

// case: dyn_narrower_one_instance
// error: which may hold a 'G<i64 & Range<0, 100>>': its 'v' takes only 'i64 & Range<0, 100>'
type Low = i64 & Range<0, 100>;
interface I {
  v: i64;
}
class G<T extends i64> {
  constructor(public v: T) {}
}
function box<T extends i64>(x: T): Dyn<I> {
  return new G<T>(x);
}
function main() {
  let b = box<i64>(5);
  b.v = 250;
  const c = box<Low>(5 as Low);
  console.log(b.v, c.v);
}

// case: dyn_narrower_renamed
// error: cannot assign to 'parent' through a 'Dyn<Entity<string>>', which may hold a 'User': its 'parent' takes only 'string', and this may be any 'null | string'
interface Entity<Id> {
  readonly id: Id;
  parent: string | null;
  show(): string;
}
type UserId = Brand<string, "UserId">;
class User {
  constructor(
    readonly id: UserId,
    public parent: string,
  ) {}
  show(): string {
    return this.parent;
  }
}
function main() {
  const u: Dyn<Entity<UserId>> = new User("u" as UserId, "root");
  let e: Dyn<Entity<string>> = u;
  e.parent = null;
  console.log(e.show());
}

// case: dyn_narrower_renamed_twice
// error: cannot assign to 'parent' through a 'Dyn<Entity<string>>', which may hold a 'User': its 'parent' takes only 'string', and this may be any 'null | string'
interface Entity<Id> {
  readonly id: Id;
  parent: string | null;
  show(): string;
}
type UserId = Brand<string, "UserId">;
class User {
  constructor(
    readonly id: UserId,
    public parent: string,
  ) {}
  show(): string {
    return this.parent;
  }
}
function main() {
  const u: Dyn<Entity<UserId>> = new User("u" as UserId, "root");
  const m: Dyn<Entity<string>> = u;
  let e: Dyn<Entity<string>> = m;
  e.parent = null;
  console.log(e.show());
}

// case: dyn_narrower_renamed_in_array
// error: cannot assign to 'parent' through a 'Dyn<Entity<string>>', which may hold a 'User': its 'parent' takes only 'string', and this may be any 'null | string'
interface Entity<Id> {
  readonly id: Id;
  parent: string | null;
  show(): string;
}
type UserId = Brand<string, "UserId">;
class User {
  constructor(
    readonly id: UserId,
    public parent: string,
  ) {}
  show(): string {
    return this.parent;
  }
}
function main() {
  const us: Dyn<Entity<UserId>>[] = [new User("u" as UserId, "root")];
  let es: Dyn<Entity<string>>[] = us;
  es[0].parent = null;
  console.log(es[0].show());
}

// case: dyn_narrower_renamed_in_field
// error: cannot assign to 'parent' through a 'Dyn<Entity<string>>', which may hold a 'User': its 'parent' takes only 'string', and this may be any 'null | string'
interface Entity<Id> {
  readonly id: Id;
  parent: string | null;
  show(): string;
}
type UserId = Brand<string, "UserId">;
class User {
  constructor(
    readonly id: UserId,
    public parent: string,
  ) {}
  show(): string {
    return this.parent;
  }
}
type Held<Id> = { e: Dyn<Entity<Id>> | null };
function main() {
  const u: Held<UserId> = { e: new User("u" as UserId, "root") };
  let h: Held<string> = u;
  if (h.e !== null) {
    h.e.parent = null;
    console.log(h.e.show());
  }
}

// case: dyn_narrower_renamed_refined
// error: cannot assign to 'p' through a 'Dyn<Holds<i64>>', which may hold a 'C': its 'p' takes only 'string'
type Low = i64 & Range<0, 100>;
interface Holds<T> {
  readonly v: T;
  p: string | null;
}
class C {
  v: Low = 4 as Low;
  p: string = "a";
}
function main() {
  const h: Dyn<Holds<Low>> = new C();
  let e: Dyn<Holds<i64>> = h;
  e.p = null;
  console.log(e.p);
}

// case: dyn_narrower_renamed_extended
// error: cannot assign to 'parent' through a 'Dyn<Node<string>>', which may hold a 'User': its 'parent' takes only 'string'
interface Entity<Id> {
  readonly id: Id;
  parent: string | null;
  show(): string;
}
type UserId = Brand<string, "UserId">;
class User {
  constructor(
    readonly id: UserId,
    public parent: string,
  ) {}
  show(): string {
    return this.parent;
  }
}
interface Node<Id> extends Entity<Id> {}
function main() {
  const u: Dyn<Node<UserId>> = new User("u" as UserId, "root");
  let e: Dyn<Node<string>> = u;
  e.parent = null;
  console.log(e.show());
}

// case: dyn_narrower_renamed_only_read
// expect: u root root
interface Entity<Id> {
  readonly id: Id;
  parent: string | null;
  show(): string;
}
type UserId = Brand<string, "UserId">;
class User {
  constructor(
    readonly id: UserId,
    public parent: string,
  ) {}
  show(): string {
    return this.parent;
  }
}
function main() {
  const u: Dyn<Entity<UserId>> = new User("u" as UserId, "root");
  const e: Dyn<Entity<string>> = u;
  console.log(e.id, e.parent ?? "-", e.show());
}

// case: dyn_narrower_renamed_takes_enough
// expect: c 1
type UserId = Brand<string, "UserId">;
interface Named<Id> {
  id: Id;
}
class Tag {
  id: UserId = "a" as UserId;
}
function main() {
  let t: Dyn<Named<UserId>> = new Tag();
  t.id = "c" as UserId;
  const r: Dyn<Named<string>> = new Tag();
  console.log(t.id, r.id.length);
}

// case: dyn_narrower_unannotated
// error: cannot assign to 'name' through a 'Dyn<Shape>', which may hold a 'Circle': its 'name' takes only '"circle"', and this may be any 'string'; its type there comes from the value it starts as, so declare it as 'name: string = "circle"', or change it through a method
interface Shape {
  name: string;
}
class Circle {
  name = "circle";
}
function main() {
  let s: Dyn<Shape> = new Circle();
  s.name = "round";
  console.log(s.name);
}

// case: dyn_narrower_unannotated_null
// error: so declare it as 'parent: null | string = null', or change it through a method
interface Tree {
  parent: string | null;
}
class Base {
  parent = null;
}
class Root extends Base {}
function main() {
  let t: Dyn<Tree> = new Root();
  t.parent = "a";
  console.log(t.parent);
}

// case: dyn_setter_taking_less
// expect: 59999 true
// What a class's setter takes less of is dropped.
import process from "node:process";
type Pair = { x: i64; y: string };
function big(i: i64): string {
  return `${"z".repeat(1000)}${i}`;
}
interface Holds {
  p: Pair;
}
class C implements Holds {
  #n: i64 = 0;
  get p(): Pair {
    return { x: this.#n, y: "y" };
  }
  set p(q: { x: i64 }) {
    this.#n = q.x;
  }
}
function main() {
  let h: Dyn<Holds> = new C();
  const before = process.memoryUsage().rss;
  for (let i = 0; i < 60000; i++) h.p = { x: i, y: big(i) };
  console.log(h.p.x, process.memoryUsage().rss - before < 40000000);
}

// case: dyn_field_giving_less
// expect: 60000 true
import process from "node:process";
type Pair = { x: i64; y: string };
function big(i: i64): string {
  return `${"z".repeat(1000)}${i}`;
}
interface Reads {
  readonly p: { x: i64 };
}
class C implements Reads {
  p: Pair = { x: 1, y: big(3) };
}
function main() {
  const h: Dyn<Reads> = new C();
  const before = process.memoryUsage().rss;
  let t = 0;
  for (let i = 0; i < 60000; i++) t += h.p.x;
  console.log(t, process.memoryUsage().rss - before < 40000000);
}

// case: dyn_error_giving_less
// expect: 60000 true
import process from "node:process";
type Pair = { x: i64; y: string };
function big(i: i64): string {
  return `${"z".repeat(1000)}${i}`;
}
interface Fails {
  m(k: i64): i64 throws { x: i64 };
}
class C implements Fails {
  m(k: i64): i64 throws Pair {
    if (k >= 0) throw { x: 1, y: big(k) };
    return 0;
  }
}
function main() {
  const h: Dyn<Fails> = new C();
  const before = process.memoryUsage().rss;
  let t = 0;
  for (let i = 0; i < 60000; i++) {
    try {
      t += h.m(i);
    } catch (e) {
      t += 1;
    }
  }
  console.log(t, process.memoryUsage().rss - before < 40000000);
}

// case: dyn_setter_taking_less_disposes
// expect: bye 1
// expect: set 5
// expect: bye 2
// expect: set 6
// expect: end
class Door {
  constructor(readonly n: i64) {}
  [Symbol.dispose](): void {
    console.log("bye", this.n);
  }
}
interface Holds {
  p: { d: Door; k: i64 };
}
class C implements Holds {
  get p(): { d: Door; k: i64 } {
    return { d: new Door(0), k: 0 };
  }
  set p(q: { k: i64 }) {
    console.log("set", q.k);
  }
}
function main() {
  let h: Dyn<Holds> = new C();
  h.p = { d: new Door(1), k: 5 };
  h.p = { d: new Door(2), k: 6 };
  console.log("end");
}

// case: dyn_narrower_written_by_generic
// error: its 'v' takes only 'string', and this may be any 'null | string'
interface Holds<T> {
  v: T;
}
class C {
  v: string = "a";
}
function put<T>(b: Mut<Dyn<Holds<T>>>, x: T) {
  b.v = x;
}
function main() {
  let b: Dyn<Holds<string | null>> = new C();
  put<string | null>(b, null);
  console.log(b.v);
}
// case: dyn_instanceof_map
interface Sh { area(): i64; }
class M extends Map<string, i64> {
  area(): i64 { return 3; }
}

function f(u: Dyn<Sh> | null): boolean { return u instanceof Map; }

function main() {
  const s: Dyn<Sh> = new M();
  console.log(f(s));
}
// error: a 'Dyn<Sh>' keeps no record of its value's class, so 'instanceof' can't test it
// case: dyn_instanceof_another_instance_of_a_generic
// error: a 'P<i64>' goes in a 'Dyn<Shape>' here
interface Shape { area(): i64; }
class P<T> { v: T; constructor(v: T) { this.v = v; } area(): i64 { return 1; } }
function f(s: Dyn<Shape> | P<string>): boolean { return s instanceof P; }
function main() { const b: Dyn<Shape> = new P<i64>(3); console.log(f(b)); }
// case: dyn_instanceof_generic_through_a_base
// error: a 'Q' goes in a 'Dyn<Shape>' here
interface Shape { area(): i64; }
class P<T> { v: T; constructor(v: T) { this.v = v; } area(): i64 { return 1; } }
class Q extends P<i64> { constructor() { super(1); } }
function f(s: Dyn<Shape> | P<string>): boolean { return s instanceof P; }
function main() { const b: Dyn<Shape> = new Q(); console.log(f(b)); }
// case: dyn_generic_class_pattern_of_another_instance
// error: a 'P<i64>' goes in a 'Dyn<Shape>' here
interface Shape { area(): i64; }
class P<T> { v: T; constructor(v: T) { this.v = v; } area(): i64 { return 1; } }
function f(s: Dyn<Shape> | P<string>): i64 { return match (s) { case P(_) => 1, case _ => 0 }; }
function main() { const b: Dyn<Shape> = new P<i64>(3); console.log(f(b), f(new P<string>("a"))); }
// case: dyn_instanceof_generic_not_stored
// A generic class no Dyn is given an instance of is still told apart.
// expect: false true 0 1
interface Shape { area(): i64; }
class P<T> { v: T; constructor(v: T) { this.v = v; } area(): i64 { return 1; } }
class O<T> { v: T; constructor(v: T) { this.v = v; } area(): i64 { return 2; } }
function f(s: Dyn<Shape> | P<string>): boolean { return s instanceof P; }
function g(s: Dyn<Shape> | P<string>): i64 { return match (s) { case P(_) => 1, case _ => 0 }; }
function main() {
  const b: Dyn<Shape> = new O<i64>(3);
  const c: Dyn<Shape> = new O<i64>(3);
  console.log(f(b), f(new P<string>("a" + "")), g(c), g(new P<string>("a" + "")));
}
// case: dyn_instanceof_names_the_first_store
// error: :6:45: note: a 'Sq' goes in a 'Dyn<Shape>' here
interface Shape { area(): i64; }
class Sq { n: i64 = 4; area(): i64 { return this.n; } }
class Dot { area(): i64 { return 0; } }
function f(s: Dyn<Shape> | Sq): boolean { return s instanceof Sq; }
function main() { const xs: Dyn<Shape>[] = [new Sq()]; const ys: Dyn<Shape>[] = [new Sq()]; console.log(f(new Dot()), xs.length, ys.length); }
