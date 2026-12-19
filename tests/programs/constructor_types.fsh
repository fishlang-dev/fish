// case: constructor_type_param
class Dog {
  name: string;
  constructor() {
    this.name = "dog";
  }
  speak(): string {
    return "woof";
  }
}
class Cat {
  name: string;
  constructor() {
    this.name = "cat";
  }
  speak(): string {
    return "meow";
  }
}
function make<T>(ctor: new () => T): T {
  return new ctor();
}
function main(): void {
  const d = make(Dog);
  const c = make(Cat);
  console.log(d.name, d.speak());
  console.log(c.name, c.speak());
}
// expect: dog woof
// expect: cat meow
// case: constructor_type_args
class Point {
  x: i64;
  y: i64;
  constructor(x: i64, y: i64) {
    this.x = x;
    this.y = y;
  }
}
function build<T>(ctor: new (x: i64, y: i64) => T, x: i64): T {
  return new ctor(x, x * 2);
}
function main(): void {
  const p = build(Point, 3);
  console.log(p.x, p.y);
}
// expect: 3 6
// case: constructor_typeof_param
class Counter {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
}
function twice(c: typeof Counter): i64 {
  const a = new c(1);
  const b = new c(2);
  return a.n + b.n;
}
function main(): void {
  console.log(twice(Counter));
}
// expect: 3
// case: constructor_class_in_const
class Box {
  v: string;
  constructor(v: string) {
    this.v = v;
  }
}
function main(): void {
  const K = Box;
  const b = new K("held");
  console.log(b.v);
}
// expect: held
// case: constructor_interface_bound
interface Named {
  name(): string;
}
class A {
  constructor() {}
  name(): string {
    return "a";
  }
}
class B {
  constructor() {}
  name(): string {
    return "b";
  }
}
function nameOf<T extends Named>(ctor: new () => T): string {
  return new ctor().name();
}
function main(): void {
  console.log(nameOf(A), nameOf(B));
}
// expect: a b
// case: constructor_type_needs_new
class Dog {
  constructor() {}
}
function make(ctor: new () => Dog): Dog {
  return ctor();
}
function main(): void {
  make(Dog);
}
// error: 'ctor' constructs a class, which takes 'new', as in 'new ctor(...)'
// case: constructor_type_refuses_arrow
class Dog {
  constructor() {}
}
function make(ctor: new () => Dog): Dog {
  return new ctor();
}
function main(): void {
  make(() => new Dog());
}
// error: is not assignable to parameter of type 'new () => Dog'
// case: constructor_class_not_a_function
class Dog {
  constructor() {}
}
function call(f: () => Dog): Dog {
  return f();
}
function main(): void {
  call(Dog);
}
// error: is not assignable to parameter of type '() => Dog'
// case: constructor_wrong_params
class Point {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
function make(ctor: new (s: string) => Point): Point {
  return new ctor("1");
}
function main(): void {
  make(Point);
}
// error: is not assignable to parameter of type 'new (s: string) => Point'
// case: constructor_abstract_value
abstract class Shape {
  constructor() {}
}
function main(): void {
  const s = Shape;
}
// error: 'Shape' is an abstract class, which can't be constructed, so it can't be used as a value
// case: constructor_generic_class_value
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
}
function main(): void {
  const b = Box;
}
// error: generic classes can't be used as values yet
