// case: accessor_const
class Circle {
  constructor(public r: i64) {}

  set radius(value: i64) {
    this.r = value
  }
}

function main() {
  const c = new Circle(1)
  c.radius = 4
}
// error: cannot assign to 'c.radius' because 'c' is a constant
// case: accessor_getter_writes
class Circle {
  constructor(public r: i64) {}

  get grown(): i64 {
    this.r++
    return this.r
  }
}

function main() {}
// error: cannot assign to 'this.r' because 'this' is read-only here; declare 'this: Mut<this>'
// case: accessor_readonly
class Circle {
  constructor(public r: i64) {}

  get diameter(): i64 {
    return this.r * 2
  }
}

function main() {
  let c = new Circle(1)
  c.diameter = 4
}
// error: cannot assign to 'diameter' because it is a read-only property
// case: accessor_setter_only
class Circle {
  constructor(public r: i64) {}

  set radius(value: i64) {
    this.r = value
  }
}

function main() {
  print(new Circle(1).radius)
}
// error: property 'radius' has a setter but no getter

// case: setter_narrower_dyn
// error: type 'B' is not assignable to type 'Dyn<S>': the setter of 'v' takes only 'i64 & Range<0, 100>', where 'S' may be given any 'i64'; let the setter take that, or make 'v' readonly in 'S'
type Low = i64 & Range<0, 100>;
interface S {
  v: i64;
  name(): string;
}
class B {
  #q: Low = 5 as Low;
  get v(): i64 {
    return this.#q;
  }
  set v(x: Low) {
    this.#q = x;
  }
  name(): string {
    return `${this.#q}`;
  }
}
function main() {
  let b: Dyn<S> = new B();
  b.v = 250;
  console.log(b.name());
}

// case: setter_narrower_array
// error: the setter of 'v' takes only 'string[]'
interface S {
  v: string | string[];
  name(): string;
}
class B {
  #s: string[] = ["a"];
  get v(): string | string[] {
    return this.#s.clone();
  }
  set v(x: string[]) {
    this.#s = x;
  }
  name(): string {
    return `${this.#s.length} ${this.#s[0]}`;
  }
}
function main() {
  let b: Dyn<S> = new B();
  b.v = "zz".repeat(30);
  console.log(b.name());
}

// case: setter_narrower_null
// error: the setter of 'v' takes only 'string'
interface S {
  v: string | null;
  name(): string;
}
class B {
  #s: string = "a";
  get v(): string | null {
    return this.#s;
  }
  set v(x: string) {
    this.#s = x;
  }
  name(): string {
    return this.#s;
  }
}
function main() {
  let b: Dyn<S> = new B();
  b.v = null;
  console.log(b.name());
}

// case: setter_narrower_literal
// error: the setter of 'v' takes only '"a" | "b"', where 'S' may be given any 'string'
interface S {
  v: string;
  name(): string;
}
class B {
  #q: "a" | "b" = "a";
  get v(): string {
    return this.#q;
  }
  set v(x: "a" | "b") {
    this.#q = x;
  }
  name(): string {
    return this.#q;
  }
}
function main() {
  let b: Dyn<S> = new B();
  b.v = "zz";
  console.log(b.name());
}

// case: setter_narrower_brand
// error: the setter of 'v' takes only
type Id = Brand<string, "Id">;
interface S {
  v: string;
  name(): string;
}
class B {
  #q = "a" as Id;
  get v(): string {
    return this.#q;
  }
  set v(x: Id) {
    this.#q = x;
  }
  name(): string {
    return this.#q;
  }
}
function main() {
  let b: Dyn<S> = new B();
  b.v = "zz";
  console.log(b.name());
}

// case: setter_other_type
// error: the setter of 'v' takes only 'string', where 'S' may be given any 'i64'
interface S {
  v: i64;
  name(): string;
}
class B {
  #q: string = "s";
  get v(): i64 {
    return this.#q.length as i64;
  }
  set v(x: string) {
    this.#q = x;
  }
  name(): string {
    return this.#q;
  }
}
function main() {
  let b: Dyn<S> = new B();
  b.v = 250;
  console.log(b.name());
}

// case: setter_narrower_implements
// error: class 'B' incorrectly implements 'S': the setter of 'v' takes only 'i64 & Range<0, 100>'
type Low = i64 & Range<0, 100>;
interface S {
  v: i64;
}
class B implements S {
  #q: Low = 5 as Low;
  get v(): i64 {
    return this.#q;
  }
  set v(x: Low) {
    this.#q = x;
  }
}
function main() {
  console.log(new B().v);
}

// case: setter_narrower_bound
// error: the setter of 'v' takes only '"a"'
interface S {
  v: string;
}
class B {
  #q: "a" = "a";
  get v(): string {
    return this.#q;
  }
  set v(x: "a") {
    this.#q = x;
  }
}
function show<T extends S>(b: Ref<T>): string {
  return b.v;
}
function main() {
  console.log(show(new B()));
}

// case: setter_narrower_parameter
// error: the setter of 'v' takes only 'string'
interface S {
  v: string | null;
}
class B {
  #q: string = "a";
  get v(): string | null {
    return this.#q;
  }
  set v(x: string) {
    this.#q = x;
  }
}
function clear(b: Mut<S>) {
  b.v = null;
}
function main() {
  let b = new B();
  clear(b);
  console.log(b.v);
}

// case: setter_narrower_inherited
// error: the setter of 'v' takes only 'string'
interface S {
  v: string | null;
}
class A {
  #q: string = "a";
  get v(): string | null {
    return this.#q;
  }
  set v(x: string) {
    this.#q = x;
  }
}
class B extends A {}
function main() {
  let b: Dyn<S> = new B();
  b.v = null;
  console.log(b.v);
}

// case: setter_narrower_generic
// error: the setter of 'v' takes only 'i64 & Range<0, 100>', where 'S' may be given any 'i64'
type Low = i64 & Range<0, 100>;
interface S {
  v: i64;
}
class G<T extends i64> {
  #q: T;
  constructor(q: T) {
    this.#q = q;
  }
  get v(): i64 {
    return this.#q;
  }
  set v(x: T) {
    this.#q = x;
  }
}
function box<T extends i64>(x: T): Dyn<S> {
  return new G<T>(x);
}
function main() {
  let b = box<Low>(5 as Low);
  b.v = 250;
  console.log(b.v);
}

// case: setter_taking_enough
// expect: 50 ok
// expect: 5 5
// expect: 9 9
// expect: 250
// expect: b
type Low = i64 & Range<0, 100>;
interface S {
  v: i64;
  name(): string;
}
class Wide implements S {
  #q: Low = 5 as Low;
  get v(): Low {
    return this.#q;
  }
  set v(x: i64 | string) {
    this.#q = (typeof x === "string" ? 1 : x % 100) as Low;
  }
  name(): string {
    return "ok";
  }
}
interface Reads {
  readonly v: i64;
}
class Narrow implements Reads {
  #q: Low = 5 as Low;
  get v(): i64 {
    return this.#q;
  }
  set v(x: Low) {
    this.#q = x;
  }
}
class Same implements S {
  #q: i64 = 5;
  get v(): i64 {
    return this.#q;
  }
  set v(x: i64) {
    this.#q = x;
  }
  name(): string {
    return `${this.#q}`;
  }
}
interface V {
  v: i64;
}
class G<T extends i64> {
  #q: T;
  constructor(q: T) {
    this.#q = q;
  }
  get v(): i64 {
    return this.#q;
  }
  set v(x: T) {
    this.#q = x;
  }
}
function box<T extends i64>(x: T): Dyn<V> {
  return new G<T>(x);
}
interface Of<T> {
  v: T;
}
class Held implements Of<"a" | "b"> {
  #q: "a" | "b" = "a";
  get v(): "a" | "b" {
    return this.#q;
  }
  set v(x: "a" | "b") {
    this.#q = x;
  }
}
function set<T extends S>(b: Mut<T>, to: i64) {
  b.v = to;
}
function main() {
  let w: Dyn<S> = new Wide();
  w.v = 250;
  console.log(w.v, w.name());
  const n = new Narrow();
  const r: Dyn<Reads> = new Narrow();
  console.log(n.v, r.v);
  let s = new Same();
  set(s, 9);
  console.log(s.v, s.name());
  let g = box<i64>(5);
  g.v = 250;
  console.log(g.v);
  let h: Dyn<Of<"a" | "b">> = new Held();
  h.v = "b";
  console.log(h.v);
}

// case: setter_wider_through_dyn
// expect: 251 1250
// expect: -1
// expect: qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq
// expect: 18
interface S {
  v: i64;
}
class Any implements S {
  q: i64 = 5;
  get v(): i64 {
    return this.q;
  }
  set v(x: i64 | string | null) {
    this.q = typeof x === "string" ? 1000 : x === null ? -1 : x;
  }
}
interface N {
  v: string;
}
class Named implements N {
  #q: string = "x";
  get v(): string {
    return this.#q;
  }
  set v(x: string | null) {
    this.#q = x ?? "none";
  }
}
class Base {
  q: i64 = 1;
  pad: string = "pad";
  get v(): i64 {
    return this.q;
  }
  set v(x: i64 | string) {
    this.q = typeof x === "string" ? 3 : x * 2;
  }
}
class Derived extends Base {
  z: string = "z";
}
function main() {
  let w: Dyn<S> = new Any();
  w.v = 250;
  w.v += 1;
  let a = new Any();
  a.v = "abc";
  console.log(w.v, a.v + w.v - 1);
  a.v = null;
  console.log(a.v);
  let n: Dyn<N> = new Named();
  n.v = "q".repeat(40);
  console.log(n.v);
  let d: Dyn<S> = new Derived();
  d.v = 9;
  console.log(d.v);
}

// case: setter_generic_only_wide
// expect: 250 251 5
type Low = i64 & Range<0, 100>;
interface S {
  v: i64;
}
class G<T extends i64> implements S {
  #q: T;
  constructor(q: T) {
    this.#q = q;
  }
  get v(): i64 {
    return this.#q;
  }
  set v(x: T) {
    this.#q = x;
  }
}
class Held<T extends i64> {
  #q: T;
  constructor(q: T) {
    this.#q = q;
  }
  get v(): i64 {
    return this.#q;
  }
  set v(x: T) {
    this.#q = x;
  }
}
function box<T extends i64>(x: T): Dyn<S> {
  return new G<T>(x);
}
function held<T extends i64>(x: T): Dyn<S> {
  return new Held<T>(x);
}
function main() {
  let b = box<i64>(5);
  b.v = 250;
  let h = held<i64>(6);
  h.v = 251;
  const g = new Held<Low>(5 as Low);
  console.log(b.v, h.v, g.v);
}

// case: setter_assignment_lent_as_mut_refused
// expect-error: E0207
class Boxed {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
  set v(x: i64) {
    this.n = x;
  }
}
function take(b: Boxed) {
  let x = 0;
  (b.v = 1) as unknown;
  x = 1;
}
function main() {
  const b = new Boxed(0);
  take(b);
}

