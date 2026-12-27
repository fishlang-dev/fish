// case: overload_functions
// expect: [  ab] [    ab]
// expect: hello
// expect: 404 not found
// expect: 4 3.5
// expect: point list
// expect: 3 a 6
// Calls checked against the first signature their arguments pass for: by count, by type, with
// void signatures, numeric literals, object and array arguments, generics and rest parameters.
function pad(s: string): string;
function pad(s: string, width: i64): string;
function pad(s: string, width?: i64): string {
  let out = s;
  while ((out.length as i64) < (width ?? 4)) out = " " + out;
  return out;
}
function log(msg: string): void;
function log(code: i64, msg: string): void;
function log(a: string | i64, b?: string): void {
  if (typeof a === "string") console.log(a);
  else console.log(a, b ?? "");
}
function next(x: u8): u8;
function next(x: f64): f64;
function next(x: u8 | f64): u8 | f64 {
  if (typeof x === "number") return x;
  return x;
}
type Point = { x: i64; y: i64 };
function describe(p: Point): string;
function describe(xs: i64[]): string;
function describe(v: Point | i64[]): string { return Array.isArray(v) ? "list" : "point"; }
function id<T>(x: T): T;
function id<T>(x: T, times: i64): T;
function id<T>(x: T, times?: i64): T { return x; }
export function sum(...xs: i64[]): i64;
export function sum(...xs: i64[]): i64 { let t = 0; for (const x of xs) t += x; return t; }
function main() {
  console.log(`[${pad("ab")}] [${pad("ab", 6)}]`);
  log("hello");
  log(404, "not found");
  const small: u8 = next(3);
  const big: f64 = next(2.5);
  console.log(small + 1, big + 1);
  console.log(describe({ x: 1, y: 2 }), describe([1]));
  console.log(id(3), id("a", 2), sum(1, 2, 3));
}
// case: overload_narrowing
// expect: hi! 42
// The signature's return type is what the call gives, narrowed from the implementation's union.
function f(x: string): string;
function f(x: i64): i64;
function f(x: string | i64): string | i64 {
  if (typeof x === "string") return x + "!";
  return x * 2;
}
function main() {
  const a: string = f("hi");
  const b: i64 = f(21);
  console.log(a, b);
}
// case: overload_methods
// expect: 7 n=7 0
// expect: v v
// expect: 1
// Instance methods with a mutable receiver, static methods, a generic class's methods and a
// local class's.
class Box {
  n: i64 = 0;
  add(x: i64): i64;
  add(x: string): string;
  add(this: Mut<this>, x: i64 | string): i64 | string {
    if (typeof x === "string") return x + this.n;
    this.n += x;
    return this.n;
  }
  static of(n: i64): Box;
  static of(s: string): Box;
  static of(v: i64 | string): Box {
    let b = new Box();
    if (typeof v !== "string") b.n = v;
    return b;
  }
}
class Slot<T> {
  v: T;
  constructor(v: T) { this.v = v; }
  get(): T;
  get(n: i64): T;
  get(n: i64 = 0): T { return this.v.clone(); }
}
function main() {
  let b = Box.of(5);
  const n: i64 = b.add(2);
  const s: string = b.add("n=");
  console.log(n, s, Box.of("x").n);
  const c = new Slot<string>("v");
  console.log(c.get(), c.get(1));
  class L { m(x: i64): i64; m(x: string): i64; m(x: i64 | string): i64 { return 1; } }
  console.log(new L().m("a"));
}
// case: overload_function_beside_others
// expect: 20 1
// A signature taking a callback after other parameters is chosen by its arguments, and a
// callback passed through a rest parameter of the implementation is boxed into its array.
type Step = (x: i64) => i64;
class Inner { n: i64 = 1; }
class Steps {
  total: i64 = 0;
  add(this: Mut<this>, name: string, label: string, step: Step): void;
  add(this: Mut<this>, name: string, inner: Inner): void;
  add(this: Mut<this>, name: string, b: string | Inner, ...steps: Step[]): void {
    if (typeof b === "string") {
      for (const s of steps) this.total += s(2);
    } else {
      this.total += b.n;
    }
  }
}
function main() {
  let a = new Steps();
  a.add("a", "b", (x) => x * 10);
  let b = new Steps();
  b.add("a", new Inner());
  console.log(a.total, b.total);
}
// case: overload_comptime
// expect: 8 abab
// A top-level const calling an overloaded function runs its signature while compiling.
const K: i64 = twice(4);
function twice(x: i64): i64;
function twice(x: string): string;
function twice(x: i64 | string): i64 | string {
  if (typeof x === "string") return x + x;
  const n: i64 = x * 2;
  return n;
}
function main() { console.log(K, twice("ab")); }
// case: overload_narrowing_panic
// panic: the implementation returned a value this overload signature doesn't declare
function f(x: i64): string;
function f(x: string): i64;
function f(x: i64 | string): i64 | string { return x; }
function main() { const s: string = f(1); console.log(s); }
// case: overload_no_match
// error: no overload of 'f' takes (boolean); its overloads are (x: i64): string, (x: string): string
function f(x: i64): string;
function f(x: string): string;
function f(x: i64 | string): string { return "a"; }
function main() { console.log(f(true)); }
// case: overload_method_no_match
// error: no overload of 'A.m' takes (boolean); its overloads are (x: i64): i64, (x: string): i64
class A { m(x: i64): i64; m(x: string): i64; m(x: i64 | string): i64 { return 1; } }
function main() { const a = new A(); console.log(a.m(true)); }
// case: overload_param_incompatible
// error: this overload signature is not compatible with its implementation: argument of type 'boolean' is not assignable to parameter of type 'i64 | string'
function f(x: boolean): string;
function f(x: i64 | string): string { return "a"; }
function main() {}
// case: overload_arity_incompatible
// error: this overload signature is not compatible with its implementation: expected 1 argument, but got 2
function f(x: i64, y: i64): string;
function f(x: i64): string { return ""; }
function main() {}
// case: overload_return_incompatible
// error: this overload signature is not compatible with its implementation, which returns 'string', never a 'boolean'
function f(x: i64): boolean;
function f(x: i64 | string): string { return "a"; }
function main() {}
// case: overload_no_implementation
// error: 'f' has no implementation; follow its overload signatures with a 'function f' that has a body
function f(x: i64): string;
function main() {}
// case: overload_method_no_implementation
// error: 'm' has no implementation; follow its overload signatures with a 'm' method that has a body
class A { m(x: i64): i64; n(): void {} }
function main() {}
// case: overload_default
// error: an overload signature can't give a parameter a default; give it in the implementation
function f(x: i64 = 1): string;
function f(x: i64): string { return ""; }
function main() {}
// case: overload_return_type
// error: an overload signature needs its return type, as in 'function f(x: string): string;'
function f(x: i64);
function f(x: i64): string { return ""; }
function main() {}
// case: overload_value
// error: 'f' is overloaded, so it can't be used as a value yet; pass an arrow that calls it, as in '(x) => f(x)'
function f(x: i64): string;
function f(x: i64): string { return ""; }
function main() { const g = f; }
// case: overload_spread
// expect: 3
// expect: 7
// expect: 7
// expect: a
// Spread arguments meet overloads: an array passes for the rest parameter by its element type,
// and a tuple from a variable is its elements before an overload is chosen.
function f(...xs: i64[]): i64;
function f(...xs: i64[]): i64 { let t = 0; for (const x of xs) t += x; return t; }
function g(x: i64, y: i64): string;
function g(x: string): string;
function g(x: i64 | string, y?: i64): string { return typeof x === "string" ? x : `${x + (y ?? 0)}`; }
function main() {
  const xs = [1, 2];
  console.log(f(...xs));
  console.log(f(4, ...xs));
  const p: [i64, i64] = [3, 4];
  console.log(g(...p));
  const one: [string] = ["a"];
  console.log(g(...one));
}
// case: overload_spread_no_rest
// error: no overload of 'g' takes (...i64[]); its overloads are (x: i64): string, (x: string): string
function g(x: i64): string;
function g(x: string): string;
function g(x: i64 | string): string { return ""; }
function main() { const xs = [1]; g(...xs); }
// case: overload_async
// expect: hi! 42
// expect: log 3
// expect: log x
// expect: 0 1 2 | 2 3 4
// expect: 5 | 1 2
// Async functions and generators: an async signature's Promise gives the narrowed awaited value,
// and a generator signature hands on the implementation's generator. Signatures may be written
// with or without `async`, as TypeScript's are without `*`.
async function f(x: string): Promise<string>;
function f(x: i64): Promise<i64>;
async function f(x: string | i64): Promise<string | i64> {
  if (typeof x === "string") return x + "!";
  return x * 2;
}
function log(x: i64): Promise<void>;
function log(x: string): Promise<void>;
async function log(x: i64 | string): Promise<void> {
  if (typeof x === "string") console.log("log " + x);
  else console.log("log", x);
}
function range(end: i64): Generator<i64>;
function range(start: i64, end: i64): Generator<i64>;
function* range(a: i64, b: i64 = -1): Generator<i64> {
  let lo = 0;
  let hi = a;
  if (b >= 0) {
    lo = a;
    hi = b;
  }
  for (let i = lo; i < hi; i++) yield i;
}
function ticks(n: i64): AsyncGenerator<i64>;
function ticks(s: string): AsyncGenerator<i64>;
async function* ticks(x: i64 | string): AsyncGenerator<i64> {
  if (typeof x === "string") {
    yield x.length as i64;
  } else {
    yield x;
    yield x + 1;
  }
}
function joined(g: Generator<i64>): string {
  let parts: string[] = [];
  for (const v of g) parts.push(`${v}`);
  return parts.join(" ");
}
async function main(): Promise<void> {
  const a: string = await f("hi");
  const b: i64 = await f(21);
  console.log(a, b);
  await log(3);
  await log("x");
  console.log(joined(range(3)), "|", joined(range(2, 5)));
  let got: string[] = [];
  for await (const v of ticks("hello")) got.push(`${v}`);
  got.push("|");
  for await (const v of ticks(1)) got.push(`${v}`);
  console.log(got.join(" "));
}
// case: overload_async_methods
// expect: #7 3
// expect: 7 8 | 3
// Async and generator methods, their signatures written with and without the modifier.
class Store {
  async get(k: i64): Promise<string>;
  get(k: string): Promise<i64>;
  async get(k: i64 | string): Promise<string | i64> {
    if (typeof k === "string") return k.length as i64;
    return `#${k}`;
  }
  items(n: i64): Generator<i64>;
  items(s: string): Generator<i64>;
  *items(x: i64 | string): Generator<i64> {
    if (typeof x === "string") {
      yield x.length as i64;
    } else {
      yield x;
      yield x + 1;
    }
  }
  static make(n: i64): Promise<Store>;
  static make(s: string): Promise<Store>;
  static async make(x: i64 | string): Promise<Store> {
    return new Store();
  }
}
async function main(): Promise<void> {
  const s = await Store.make(1);
  const a: string = await s.get(7);
  const b: i64 = await s.get("abc");
  console.log(a, b);
  let got: string[] = [];
  for (const v of s.items(7)) got.push(`${v}`);
  got.push("|");
  for (const v of s.items("abc")) got.push(`${v}`);
  console.log(got.join(" "));
}
// case: overload_async_return_type
// error: an async function's return type is 'Promise<T>', the type of what it gives once awaited
function f(x: i64): string;
async function f(x: i64 | string): Promise<string> { return ""; }
function main() {}
// case: overload_static_mixed
// error: the overload signatures of 'm' have to be static or not as its implementation is
class A { static m(x: i64): i64; m(x: i64 | string): i64 { return 1; } }
function main() {}
// case: overload_constructor
// expect: 3 3
// expect: 7 0
// expect: 1 2
// A class's constructor signatures choose at each `new`; the implementation runs for every one.
class Point {
  x: i64;
  y: i64;
  constructor(text: string);
  constructor(x: i64, y: i64);
  constructor(a: string | i64, b?: i64) {
    this.x = typeof a === "string" ? a.length as i64 : a;
    this.y = typeof a === "string" ? a.length as i64 : b ?? 0;
  }
}
function main() {
  const p = new Point("abc");
  console.log(p.x, p.y);
  const q = new Point(7, 0);
  console.log(q.x, q.y);
  const r = new Point(1, 2);
  console.log(r.x, r.y);
}
// case: overload_constructor_generic
// expect: 5
// expect: 9
class Box<T> {
  value: T;
  constructor(value: T);
  constructor(value: T, again: T);
  constructor(value: T, again?: T) {
    this.value = again ?? value;
  }
}
function main() {
  console.log(new Box(5).value);
  console.log(new Box<i64>(1, 9).value);
}
// case: overload_constructor_super
// expect: named 3
// expect: plain 0
// expect: named 5
// A derived class's `super(...)`, and `new` of one with no constructor, take the base's signatures.
class Base {
  label: string;
  n: i64;
  constructor();
  constructor(label: string, n: i64);
  constructor(label?: string, n?: i64) {
    this.label = label ?? "plain";
    this.n = n ?? 0;
  }
}
class Named extends Base {
  constructor(n: i64) {
    super("named", n);
  }
}
class Plain extends Base {}
function main() {
  const a = new Named(3);
  console.log(a.label, a.n);
  const b = new Plain();
  console.log(b.label, b.n);
  const c = new Plain("named", 5);
  console.log(c.label, c.n);
}
// case: overload_constructor_no_match
// error: no overload of 'new A' takes (boolean); its overloads are (x: i64), (x: string)
class A {
  constructor(x: i64);
  constructor(x: string);
  constructor(x: i64 | string | boolean) {}
}
function main() { new A(true); }
// case: overload_constructor_implementation_hidden
// error: no overload of 'new A' takes (); its overloads are (x: i64)
class A {
  constructor(x: i64);
  constructor(x?: i64) {}
}
function main() { new A(); }
// case: overload_constructor_super_no_match
// error: no overload of 'new A' takes ("no"); its overloads are (x: i64)
class A {
  constructor(x: i64);
  constructor(x: i64 | string) {}
}
class B extends A {
  constructor() { super("no"); }
}
function main() { new B(); }
// case: overload_constructor_derived_no_match
// error: no overload of 'new A' takes ("no"); its overloads are (x: i64)
class A {
  constructor(x: i64);
  constructor(x: i64 | string) {}
}
class B extends A {}
function main() { new B("no"); }
// case: overload_constructor_after
// error: a constructor overload signature comes before the implementation, not after it
class A {
  constructor(x: i64 | string) {}
  constructor(x: i64);
}
function main() {}
// case: overload_constructor_missing
// error: constructor overload signatures need an implementation after them
class A {
  constructor(x: i64);
  constructor(x: string);
}
function main() {}
// case: overload_constructor_property
// error: a parameter property belongs in the constructor's implementation, not an overload signature
class A {
  constructor(private x: i64);
  constructor(x: i64) {}
}
function main() {}
// case: overload_constructor_default
// error: an overload signature can't give a parameter a default; give it in the implementation
class A {
  constructor(x: i64 = 1);
  constructor(x: i64) {}
}
function main() {}
// case: overload_interface
// expect: 3 a! 5 b! 7 c!
// expect: 2
// An interface's method with several signatures, satisfied by a class's matching overloads and
// called through a Dyn, a type parameter bounded by it and a parameter typed by it.
interface I {
  f(x: i64): i64;
  f(x: string): string;
}
class C {
  f(x: i64): i64;
  f(x: string): string;
  f(x: i64 | string): i64 | string {
    if (typeof x === "string") return x + "!";
    return x + 1;
  }
}
interface Counter {
  bump(this: Mut<this>, by: i64): i64;
  bump(this: Mut<this>, by: string): i64;
}
class Hits {
  n: i64 = 0;
  bump(by: i64): i64;
  bump(by: string): i64;
  bump(this: Mut<this>, by: i64 | string): i64 { this.n += typeof by === "string" ? 1 : by; return this.n; }
}
function bounded<T extends I>(x: T): string {
  const n: i64 = x.f(4);
  const s: string = x.f("b");
  return `${n} ${s}`;
}
function typed(x: I): string {
  const n: i64 = x.f(6);
  const s: string = x.f("c");
  return `${n} ${s}`;
}
function main() {
  const d: Dyn<I> = new C();
  const n: i64 = d.f(2);
  const s: string = d.f("a");
  console.log(n, s, bounded(new C()), typed(new C()));
  let h: Dyn<Counter> = new Hits();
  h.bump("x");
  console.log(h.bump(1));
}
// case: overload_interface_missing
// error: overload 1 of method 'f' is missing in type 'C' but required in type 'I'
// A class's one method doesn't satisfy an interface's overloads, which need its own.
interface I { f(x: i64): i64; f(x: string): string; }
class C { f(x: i64 | string): i64 | string { return x; } }
function main() { const d: Dyn<I> = new C(); }
// case: overload_interface_no_match
// error: no overload of 'f' takes (boolean); its overloads are (i64): i64, (string): string
interface I { f(x: i64): i64; f(x: string): string; }
class C {
  f(x: i64): i64;
  f(x: string): string;
  f(x: i64 | string): i64 | string { return x; }
}
function main() { const d: Dyn<I> = new C(); d.f(true); }
// case: overload_literal_types
// expect: one many 1 s
// Numeric and boolean literal-type signatures are taken by a literal of their value.
function f(x: 1): "one";
function f(x: i64): "many";
function f(x: i64): "one" | "many" { if (x === 1) return "one"; return "many"; }
function g(x: true): i64;
function g(x: boolean): string;
function g(x: boolean): i64 | string { if (x) return 1; return "s"; }
function main() { console.log(f(1), f(2), g(true), g(false)); }
// case: overload_literal_range
// expect: small big big
// A numeric literal out of a signature's range or sign falls through to the next one.
function h(x: u8): "small";
function h(x: i64): "big";
function h(x: u8 | i64): "small" | "big" { if (typeof x === "number") return "big"; return "big"; }
function k(x: u8): string;
function k(x: i64): string;
function k(x: u8 | i64): string { return "small"; }
function main() { const a: "big" = h(300); const b: "big" = h(-1); console.log(k(3), a, b); }
// case: overload_override
// expect: s! 2
// expect: B
// expect: 11
// expect: q4
// A subclass overriding an overloaded method, with or without signatures of its own, and calls
// through super and this.
class A {
  m(x: i64): i64;
  m(x: string): string;
  m(x: i64 | string): i64 | string { return x; }
}
class B extends A {
  m(x: i64): i64;
  m(x: string): string;
  m(x: i64 | string): i64 | string { if (typeof x === "string") return x + "!"; return x + 1; }
}
class C extends A {
  m(x: i64 | string): i64 | string { return "B"; }
}
class D extends A {
  m(x: i64): i64;
  m(x: string): string;
  m(x: i64 | string): i64 | string { const r: i64 = super.m(1); return r + 10; }
}
class E extends A {
  k(): string { const s: string = super.m("q"); const n: i64 = this.m(4); return s + n; }
}
function main() {
  const b = new B();
  const s: string = b.m("s");
  const n: i64 = b.m(1);
  console.log(s, n);
  console.log(new C().m(1));
  const d: i64 = new D().m(1);
  console.log(d);
  console.log(new E().k());
}
// case: overload_arrows
// expect: S 2
// An arrow with typed parameters takes the signature whose function type takes them.
function f(cb: (x: i64) => i64): i64;
function f(cb: (x: string) => string): string;
function f<F>(cb: F): i64 | string { return "S"; }
function g(cb: (x: i64) => i64): i64;
function g(cb: (x: i64) => i64, n: i64): string;
function g(cb: (x: i64) => i64, n?: i64): i64 | string { return cb(1); }
function main() {
  const r: string = f((s: string) => s);
  const n: i64 = g((x) => x + 1);
  console.log(r, n);
}
// case: overload_literal_return
// error: this overload signature is not compatible with its implementation: it returns '"a"', narrower than the implementation's 'string', which isn't a union whose members it could be narrowed to; give the implementation a union return type, as in '"a" | ...'
function f(x: i64): "a";
function f(x: string): string;
function f(x: i64 | string): string { return "zzz"; }
function main() { console.log(f(1)); }
// case: overload_destructured
// error: no overload of 'f' takes (boolean); its overloads are ({ x: i64 }): i64, (s: string): i64
function f({ x }: { x: i64 }): i64;
function f(s: string): i64;
function f(v: { x: i64 } | string): i64 { return 1; }
function main() { console.log(f(true)); }
// case: overload_narrowing_panic_release
// mode: release
// panic: the implementation returned a value this overload signature doesn't declare
function f(x: i64): string;
function f(x: string): i64;
function f(x: i64 | string): i64 | string { return x; }
function main() { const s: string = f(1); console.log(s); }
// case: overload_narrowing_comptime
// error: this comptime code panicked: the implementation returned a value this overload signature doesn't declare
function f(x: i64): string;
function f(x: string): i64;
function f(x: i64 | string): i64 | string { return x; }
const K: string = f(1);
function main() { console.log(K); }
// case: overload_nested
// expect: 3
// expect: x!
// expect: 3
// expect: flag count
// Overloads in a function's body, and in a block inside it, chosen as a top-level function's are.
function main() {
  function pick(x: i64): i64;
  function pick(x: string): string;
  function pick(x: i64 | string): i64 | string {
    if (typeof x === "string") return x + "!";
    return x + 1;
  }
  function count(x: i64): i64;
  function count(x: string): i64;
  function count(x: i64 | string): i64 {
    if (typeof x === "string") return count(x.length as i64);
    return x;
  }
  const n: i64 = pick(2);
  const s: string = pick("x");
  console.log(n);
  console.log(s);
  console.log(count("abc"));
  {
    function label(x: boolean): string;
    function label(x: i64): string;
    function label(x: boolean | i64): string {
      return typeof x === "boolean" ? "flag" : "count";
    }
    console.log(label(true), label(3));
  }
}
// case: overload_nested_no_match
// error: no overload of 'f' takes (boolean); its overloads are (x: i64): string, (x: string): string
function main() {
  function f(x: i64): string;
  function f(x: string): string;
  function f(x: i64 | string): string { return "a"; }
  console.log(f(true));
}
// case: overload_nested_capture
// error: 'f' is overloaded, so it is made apart from the function around it and can't use 'k' from there; pass it as a parameter, or declare it at the top level
function main() {
  const k = 1;
  function f(x: i64): i64;
  function f(x: i64 | string): i64 { return k; }
  console.log(f(1));
}
// A subclass's `#name` is its own, overload signatures and all, whatever its base declares.
// case: overload_private_redeclared
// expect: A1 As
// expect: B2 Bt!
// expect: C C null
class A {
  #put(x: i64): string;
  #put(x: string): string;
  #put(x: i64 | string): string {
    return typeof x === "string" ? "A" + x : `A${x}`;
  }
  a(): string {
    return this.#put(1) + " " + this.#put("s");
  }
}
class B extends A {
  #put(x: string): string;
  #put(x: i64): string;
  #put(x: i64 | string): string {
    return typeof x === "string" ? "B" + x + "!" : `B${x}`;
  }
  b(): string {
    return this.#put(2) + " " + this.#put("t");
  }
}
class C extends B {
  #put(x: i64): string;
  #put(x: string): string;
  #put(x: null): string;
  #put(x: i64 | string | null): string {
    return x === null ? "C null" : "C";
  }
  c(): string {
    return this.#put(3) + " " + this.#put(null);
  }
}
function main() {
  const c = new C();
  console.log(c.a());
  console.log(c.b());
  console.log(c.c());
}
// case: overload_private_redeclared_release
// mode: release
// expect: as at bs bt
// expect: 13 200
class A<T> {
  n = 0;
  constructor(protected tag: T) {}
  #put(this: Mut<this>, x: i64): void;
  #put(this: Mut<this>, x: string): void;
  #put(this: Mut<this>, x: i64 | string): void {
    this.n += typeof x === "string" ? (x.length as i64) : x;
  }
  static #name(x: i64): string;
  static #name(x: string): string;
  static #name(x: i64 | string): string {
    return typeof x === "string" ? "a" + x : "a";
  }
  static names(): string {
    return ["s", "t"].map((x) => A.#name(x)).join(" ");
  }
  a(this: Mut<this>): void {
    this.#put("abc");
    this.#put(10);
  }
}
class B extends A<string> {
  m = 0;
  #put(this: Mut<this>, x: i64): void;
  #put(this: Mut<this>, x: string): void;
  #put(this: Mut<this>, x: i64 | string): void {
    this.m += 100;
  }
  static #name(x: i64): string;
  static #name(x: string): string;
  static #name(x: i64 | string): string {
    return typeof x === "string" ? "b" + x : "b";
  }
  static names2(): string {
    return ["s", "t"].map((x) => B.#name(x)).join(" ");
  }
  b(this: Mut<this>): void {
    this.#put("abc");
    this.#put(10);
  }
}
function main() {
  let b = new B("tag");
  b.a();
  b.b();
  console.log(B.names(), B.names2());
  console.log(b.n, b.m);
}
// case: overload_private_redeclared_no_match
// error: no overload of 'B.#put' takes (boolean); its overloads are (x: i64): i64, (x: string): i64
class A {
  #put(x: i64): i64;
  #put(x: string): i64;
  #put(x: i64 | string): i64 {
    return 1;
  }
  a(): i64 {
    return this.#put(1);
  }
}
class B extends A {
  #put(x: i64): i64;
  #put(x: string): i64;
  #put(x: i64 | string): i64 {
    return 2;
  }
  b(): i64 {
    return this.#put(true);
  }
}
function main() {
  console.log(new B().b());
}
// case: overload_private_redeclared_no_body
// error: '#put' has no implementation; follow its overload signatures with a '#put' method that has a body
class A {
  #put(x: i64): i64 {
    return x;
  }
  a(): i64 {
    return this.#put(1);
  }
}
class B extends A {
  #put(x: i64): i64;
  #put(x: string): i64;
  b(): i64 {
    return 1;
  }
}
function main() {
  console.log(new B().b());
}
// The interface's string signature would run the base's method, where the subclass's is called.
// case: overload_interface_partly_redeclared
// error: argument of type 'B' is not assignable to parameter of type 'Puts'
interface Puts {
  put(x: i64): string;
  put(x: string): string;
}
class A {
  put(x: i64): string;
  put(x: string): string;
  put(x: i64 | string): string {
    return "A";
  }
}
class B extends A {
  put(x: string): string {
    return "B";
  }
}
function both(p: Puts): string {
  return p.put(1) + p.put("s");
}
function main() {
  console.log(both(new B()));
}
// case: overload_interface_inherited
// expect: 0 1 s b
interface Puts {
  put(x: i64): string;
  put(x: string): string;
}
abstract class A {
  abstract tag(): string;
  put(x: i64): string;
  put(x: string): string;
  put(x: i64 | string): string {
    return typeof x === "string" ? x : `${x}`;
  }
}
class B extends A {
  tag(): string {
    return "b";
  }
}
function all(p: Puts): string {
  return p.put(0) + " " + p.put(1) + " " + p.put("s");
}
function main() {
  console.log(all(new B()), new B().tag());
}
