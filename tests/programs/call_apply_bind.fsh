// case: this_function_call
// expect: 6
// expect: 9
// expect: 12
// expect: 3 2
class Point {
  constructor(public x: i64, public y: i64) {}
}
function sum(this: Point, k: i64): i64 {
  return (this.x + this.y) * k;
}
function both(this: Point, a: i64, b: string): void {
  console.log(this.x + a, b);
}
function main() {
  const p = new Point(1, 2);
  console.log(sum.call(p, 2));
  console.log(sum.apply(p, [3]));
  const t: [i64] = [4];
  console.log(sum.apply(p, t));
  const u: [i64, string] = [2, "2"];
  both.apply(p, u);
}
// case: this_function_mut
// expect: 5
class Counter {
  n: i64 = 0;
}
function add(this: Mut<Counter>, by: i64): void {
  this.n += by;
}
function main() {
  let c = new Counter();
  add.call(c, 2);
  add.apply(c, [3]);
  console.log(c.n);
}
// case: this_function_arrow
// A `this` read inside an arrow is the function's own.
// expect: 11,12
class Base {
  constructor(public n: i64) {}
}
function shifted(this: Base, xs: i64[]): i64[] {
  return xs.map((x) => x + this.n);
}
function main() {
  const b = new Base(10);
  console.log(shifted.call(b, [1, 2]).join(","));
}
// case: this_function_bind
// expect: 7
// expect: 9
class Box {
  constructor(public n: i64) {}
}
function plus(this: Box, k: i64): i64 {
  return this.n + k;
}
function run(f: (k: i64) => i64, k: i64): i64 {
  return f(k);
}
function main() {
  const b = new Box(5);
  const g = plus.bind(b);
  console.log(g(2));
  console.log(run(plus.bind(b), 4));
}
// case: this_void
// expect: 3
function three(this: void): i64 {
  return 3;
}
function main() {
  console.log(three());
}
// case: no_this_receiver
// `f.call(undefined, ...)` and `f.apply(null, ...)` on a function with no `this` call it.
// expect: 3
// expect: 7
// expect: 9
function add(a: i64, b: i64): i64 {
  return a + b;
}
function main() {
  console.log(add.call(undefined, 1, 2));
  console.log(add.apply(null, [3, 4]));
  const f = (x: i64): i64 => x * 3;
  console.log(f.call(undefined, 3));
}
// case: method_call_apply_bind
// expect: a1
// expect: b2
// expect: b3
class Named {
  constructor(public name: string) {}
  tag(n: i64): string {
    return `${this.name}${n}`;
  }
}
function main() {
  const a = new Named("a");
  const b = new Named("b");
  console.log(a.tag.call(a, 1));
  console.log(a.tag.apply(b, [2]));
  const g = a.tag.bind(b);
  console.log(g(3));
}
// case: this_function_plain_call
// error: error[E0708]: 'size' has a 'this' parameter, which a plain call gives nothing; call it as 'size.call(o, ...)', or bind its 'this' with 'size.bind(o)'
class Box {
  constructor(public n: i64) {}
}
function size(this: Box): i64 {
  return this.n;
}
function main() {
  console.log(size());
}
// case: this_function_wrong_receiver
// error: error[E0101]
class Box {
  constructor(public n: i64) {}
}
class Other {
  constructor(public m: string) {}
}
function size(this: Box): i64 {
  return this.n;
}
function main() {
  const o = new Other("x");
  console.log(size.call(o));
}
// case: no_this_given_one
// error: error[E0708]: 'add' has no 'this' parameter to receive what '.call' gives it; pass 'undefined', or call 'add' directly
function add(a: i64, b: i64): i64 {
  return a + b;
}
class C {}
function main() {
  const c = new C();
  console.log(add.call(c, 1, 2));
}
// case: bind_outlives_receiver
// error: this closure borrows 'b', but a stored callable owns what it captures
class Box {
  constructor(public n: i64) {}
}
function size(this: Box): i64 {
  return this.n;
}
function make(): () => i64 {
  const b = new Box(1);
  return size.bind(b);
}
function main() {
  console.log(make()());
}
// case: bind_temporary_receiver
// error: error[E0801]: a bound function borrows its 'this', so 'size.bind' needs one in a variable; write 'const o = ...' first, then 'size.bind(o)'
class Box {
  constructor(public n: i64) {}
}
function size(this: Box): i64 {
  return this.n;
}
function main() {
  const g = size.bind(new Box(1));
  console.log(g());
}
// case: method_call_other_class
// error: error[E0101]: '.call' gives 'tag' a 'this' whose own 'tag' would run instead of the one named; give it a 'A', or call 'tag' on it directly
class A {
  tag(): string {
    return "a";
  }
}
class B {
  tag(): string {
    return "b";
  }
}
function main() {
  const a = new A();
  const b = new B();
  console.log(a.tag.call(b));
}
// case: apply_too_many
// error: error[E0504]: '.apply' takes the 'this' and one tuple or array of the arguments
function add(a: i64, b: i64): i64 {
  return a + b;
}
function main() {
  console.log(add.apply(null, [1], [2]));
}
