// case: interface
// expect: 1
function main() {
  interface Point { x: i64 }
  const p: Point = { x: 1 };
  console.log(p.x);
}
// case: interface_argument
interface Animal {
  speak(): i64
}

function describe(a: Animal): i64 {
  return a.speak()
}

function main() {
  describe({ legs: 4 })
}
// error: argument of type '{ legs: i64 }' is not assignable to parameter of type 'Animal': method 'speak' is missing in type '{ legs: i64 }' but required in type 'Animal'
// case: interface_array
// error: an array can't hold the interface type 'Shape' directly, since its values may each be a different type; use 'Dyn<Shape>[]' to hold any of them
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
  const xs: Shape[] = [new Sq(2)];
}
// case: interface_builder
interface Builder {
  add(n: i64): Builder
  total(): i64
}

interface A {
  b(): B
}

interface B {
  a(): A
}

class Sum {
  constructor(public n: i64) {}

  add(n: i64): Sum {
    return new Sum(this.n + n)
  }

  total(): i64 {
    return this.n
  }
}

class Ping {
  b(): Pong {
    return new Pong()
  }
}

class Pong {
  a(): Ping {
    return new Ping()
  }
}

function finish(b: Builder): i64 {
  return b.add(2).add(3).total()
}

function bounce(x: A): i64 {
  return 1
}

function main() {
  print(finish(new Sum(1)), bounce(new Ping()))
}
// expect: 6 1
// case: interface_constructor
interface HasX {
  x: i64
}

class Pt {
  constructor(public y: i64, public x: i64) {}
}

class Flat {
  constructor(public x: i64) {}
}

class Holder {
  a: i64

  constructor(s: HasX) {
    this.a = s.x
  }
}

function main() {
  print(new Holder(new Pt(3, 4)).a, new Holder(new Flat(5)).a)
}
// expect: 4 5
// case: interface_double_dispatch
interface Visitor {
  visitLeaf(l: Leaf): i64
  visitPair(p: Pair): i64
}

interface Node {
  accept(v: Visitor): i64
}

class Leaf {
  constructor(public n: i64) {}

  accept(v: Visitor): i64 {
    return v.visitLeaf(this.clone())
  }
}

class Pair {
  constructor(public left: Leaf, public right: Leaf) {}

  accept(v: Visitor): i64 {
    return v.visitPair(this.clone())
  }
}

class Sum {
  visitLeaf(l: Leaf): i64 {
    return l.n
  }

  visitPair(p: Pair): i64 {
    return p.left.accept(this.clone()) + p.right.accept(this.clone())
  }
}

class Unused {
  accept(v: Visitor): i64 {
    return v.visitLeaf(new Leaf(0))
  }
}

function walk(n: Node): i64 {
  return n.accept(new Sum())
}

function main() {
  print(walk(new Leaf(3)), walk(new Pair(new Leaf(1), new Leaf(5))))
}
// expect: 3 6
// case: interface_duplicate
interface Named {
  name: i64
}

interface Labelled extends Named {
  name: boolean
}

function main() {}
// error: duplicate member 'name' in interface 'Labelled'
// case: interface_excess
interface Named {
  name: i64
}

function main() {
  const n: Named = { name: 1, extra: 2 }
}
// error: object literal may only specify known properties, and 'extra' does not exist in type 'Named'
// case: interface_extends_class
class Point {}

interface Shape extends Point {}

function main() {}
// error: an interface can only extend interfaces
// case: interface_field
interface Shape {
  area(): i64
}

class Holder {
  constructor(public shape: Shape) {}
}

function main() {}
// error: a field can't have the interface type 'Shape'; use a type parameter instead
// case: interface_generic_class
interface Put {
  put(v: i64): i64
}

class Box<T> {
  constructor(public value: T) {}

  put(v: T): i64 {
    return 1
  }
}

function use(p: Put): i64 {
  return p.put(2)
}

function main() {
  print(use(new Box<i64>(3)))
}
// expect: 1
// case: interface_missing
interface Shape {
  area(): i64
}

class Point implements Shape {
  constructor(public x: i64) {}
}

function main() {}
// error: class 'Point' incorrectly implements 'Shape': method 'area' is missing in type 'Point' but required in type 'Shape'
// case: interface_parameter_member
interface Animal {
  speak(): i64
}

function describe(a: Animal): i64 {
  return a.legs
}

function main() {}
// error: property 'legs' does not exist on type 'Animal'
// case: interface_parameters
interface Animal {
  legs: i64
  speak(): i64
}

class Dog {
  constructor(public legs: i64) {}

  speak(): i64 {
    return 1
  }
}

class Bird {
  legs = 2

  speak(): i64 {
    return this.legs * 10
  }
}

function describe(a: Animal): i64 {
  return a.speak() + a.legs * 100
}

function getX(p: { x: i64 }): i64 {
  return p.x
}

function loudest(a: Animal, b: Animal): i64 {
  return describe(a) + describe(b)
}

function pick(dog: boolean): Animal {
  return new Dog(dog ? 4 : 3)
}

function main() {
  print(describe(new Dog(4)), describe(new Bird()))
  print(loudest(new Dog(1), new Bird()))
  // Each shape gets its own instance, which reads x where that shape keeps it.
  const wide = { a: true, x: 2 }
  print(getX({ x: 1 }), getX(wide), getX(new Point3(3)))
  const a = pick(true)
  print(a.speak(), a.legs)
}

class Point3 {
  y = 0
  z = 0

  constructor(public x: i64) {}
}
// expect: 401 220
// expect: 321
// expect: 1 2 3
// expect: 1 4
// case: interface_private
interface Named {
  name: i64
}

class Secret {
  constructor(private name: i64) {}
}

function main() {
  const n: Named = new Secret(1)
}
// error: type 'Secret' is not assignable to type 'Named': property 'name' is missing in type 'Secret' but required in type 'Named'
// case: interface_return_two
interface Animal {
  legs: i64
}

class Dog {
  legs = 4
}

class Bird {
  legs = 2
}

function pick(dog: boolean): Animal {
  if (dog) return new Dog()
  return new Bird()
}

function main() {}
// error: type 'Bird' is not assignable to return type 'Dog'
// case: interface_return_unsatisfied
interface Animal {
  speak(): i64
}

function make(): Animal {
  return { legs: 4 }
}

function main() {}
// error: type '{ legs: i64 }' is not assignable to return type 'Animal': method 'speak' is missing in type '{ legs: i64 }' but required in type 'Animal'
// case: interface_returns_interface
interface Shape {
  area(): i64
}

interface Maker {
  make(): Shape
}

class Square {
  constructor(public side: i64) {}

  area(): i64 {
    return this.side * this.side
  }
}

class Factory implements Maker {
  make(): Shape {
    return new Square(3)
  }
}

function build<M extends Maker>(m: M): i64 {
  return m.make().area()
}

function main() {
  print(build(new Factory()))
}
// expect: 9
// case: interface_setter
interface HasX {
  x: i64
}

class Holder {
  a = 0

  set v(s: HasX) {
    this.a = s.x
  }
}

function main() {}
// error: a setter's parameter can't have the interface type 'HasX'
// case: interface_signature
interface Shape {
  scaled(by: i64): i64
}

class Square {
  scaled(by: boolean): i64 {
    return 1
  }
}

function main() {
  const s: Shape = new Square()
}
// error: type 'Square' is not assignable to type 'Shape': types of method 'scaled' are incompatible
// case: interface_top_level
interface Point { x: i64 }

function main() {
  const p: Point = { x: 1 }
  print(p.x)
}
// expect: 1
// case: interface_visitor
interface Shape {
  area(): i64
}

interface Visitor {
  visit(s: Shape): i64
}

class Square {
  constructor(public side: i64) {}

  area(): i64 {
    return this.side * this.side
  }
}

class Doubler implements Visitor {
  visit(s: Shape): i64 {
    return s.area() * 2
  }
}

function run(v: Visitor): i64 {
  return v.visit(new Square(3))
}

function main() {
  print(run(new Doubler()), new Doubler().visit(new Square(2)))
}
// expect: 18 8
// case: generic_interfaces
// expect: 10 w0/1 1 two
// expect: 20
interface Container<T> {
  size: i64;
  get(i: i64): T;
}
interface Pair<A, B> {
  first(): A;
  second(): B;
}
class Numbers implements Container<i64> {
  size: i64 = 2;
  get(i: i64): i64 { return i * 10; }
}
class Words implements Container<string> {
  size: i64 = 1;
  get(i: i64): string { return "w" + i; }
}
class Both implements Pair<i64, string> {
  first(): i64 { return 1; }
  second(): string { return "two"; }
}
function last<C extends Container<i64>>(c: Ref<C>): i64 {
  return c.get(c.size - 1);
}
function describe(c: Container<string>): string {
  return c.get(0) + "/" + c.size;
}
function sum(cs: Ref<Dyn<Container<i64>>[]>): i64 {
  let total = 0;
  for (const c of cs) total += c.get(1);
  return total;
}
function main() {
  const n = new Numbers();
  console.log(last(n), describe(new Words()), new Both().first(), new Both().second());
  const many: Dyn<Container<i64>>[] = [new Numbers(), new Numbers()];
  console.log(sum(many));
}
// case: generic_interfaces_in_generic_code
// expect: b 2 x 2
// expect: 7
interface Container<T> {
  get(i: i64): T;
  count(): i64;
}
class Stack<T> implements Container<T> {
  items: T[];
  constructor(items: T[]) { this.items = items; }
  get(i: i64): T { return this.items[i as usize].clone(); }
  count(): i64 { return this.items.length as i64; }
}
interface Link<T> {
  value(): T;
  rest(): Option<Dyn<Link<T>>>;
}
function firstOf<T>(c: Ref<Dyn<Container<T>>>): T {
  return c.get(0);
}
function main() {
  const s = new Stack(["a", "b"]);
  const d: Dyn<Container<string>> = new Stack(["x", "y"]);
  console.log(s.get(1), s.count(), firstOf(d), d.count());
  const n: Dyn<Container<i64>> = new Stack([7]);
  console.log(firstOf(n));
}
// case: generic_interface_unsatisfied
// error: class 'B' incorrectly implements 'Box<string>': types of method 'get' are incompatible
interface Box<T> { get(): T }
class B implements Box<string> {
  get(): i64 { return 1; }
}
function main() {}
// case: generic_interface_noargs
// error: interface 'Box' expects 1 type argument, but got 0
interface Box<T> { get(): T }
function f(b: Box): i64 { return 1; }
function main() {}
// case: generic_interface_toomany
// error: interface 'Box' expects 1 type argument, but got 2
interface Box<T> { get(): T }
function f(b: Box<i64, string>): i64 { return 1; }
function main() {}
// case: interface_method_more_params
// error: types of method 'f' are incompatible
interface Wide { f(x: i64, y: i64): i64 }
interface Narrow { f(x: i64): i64 }
class C { f(x: i64, y: i64): i64 { return x + y; } }
function narrow(n: Narrow): i64 { return n.f(1); }
function wide<W extends Wide>(w: W): i64 { return narrow(w); }
function main() { console.log(wide(new C())); }
// case: interface_method_generic_for_plain
// error: its method 'area' is generic, a family of methods made one per call, and a Dyn's table holds one function per method
interface Shape { area(x: i64): i64 }
class Sq { area<T>(x: i64): i64 { return x * x; } }
function main() {
  const d: Dyn<Shape> = new Sq();
  console.log(d.area(3));
}
// case: interface_method_dependent_bounds
// expect: 7
// expect: 7
interface Holder<T> { get(): T }
interface Pick {
  pick<X, Y extends Holder<X>>(a: X, b: Y): X;
}
interface Pick2 {
  pick<T, U extends Holder<T>>(a: T, b: U): T;
}
class P {
  pick<T, U extends Holder<T>>(a: T, b: U): T { return b.get(); }
}
class H { get(): i64 { return 7; } }
function use<M extends Pick>(m: M): i64 { return m.pick(1, new H()); }
function via<M extends Pick2>(m: M): i64 { return use(m); }
function main() { console.log(use(new P())); console.log(via(new P())); }
// case: interface_method_generic_uncalled
// expect: 1
interface Shape { area(x: i64): i64 }
class Sq implements Shape { area<T>(x: i64): i64 { return x * x; } }
function main() { console.log(1); }
// case: interface_method_generic_type_argument
// expect: 9
interface Shape { area(x: i64): i64 }
class Sq implements Shape { area<T>(x: i64): i64 { return x * x; } }
function main() { console.log(new Sq().area<string>(3)); }
// case: interface_method_generic_default_implements
// expect: 9
interface Shape { area(x: i64): i64 }
class Sq implements Shape { area<T = i64>(x: i64): i64 { return x * x; } }
function main() { console.log(new Sq().area(3)); }
// case: interface_method_generic_default_parameter
// expect: 16
interface Shape { area(x: i64): i64 }
class Sq { area<T = i64>(x: i64): i64 { return x * x; } }
function use(s: Shape): i64 { return s.area(4); }
function main() { console.log(use(new Sq())); }
// case: interface_method_generic_default_bound
// expect: 16
interface Shape { area(x: i64): i64 }
class Sq { area<T = i64>(x: i64): i64 { return x * x; } }
function use<S extends Shape>(s: S): i64 { return s.area(4); }
function main() { console.log(use(new Sq())); }
// case: interface_getter_dyn
// expect: 4
// expect: 12.5
// expect: 7
interface Shape {
  get area(): f64;
}

class Square {
  side: f64;
  constructor(side: f64) {
    this.side = side;
  }
  get area(): f64 {
    return this.side * this.side;
  }
}

class Rect {
  w: f64;
  h: f64;
  constructor(w: f64, h: f64) {
    this.w = w;
    this.h = h;
  }
  get area(): f64 {
    return this.w * this.h;
  }
}

class Fixed {
  area: f64;
  constructor(area: f64) {
    this.area = area;
  }
}

function main() {
  const shapes: Dyn<Shape>[] = [new Square(2.0), new Rect(2.5, 5.0), new Fixed(7.0)];
  for (const s of shapes) console.log(s.area);
}
// case: interface_getter_parameter
// expect: 9
interface Shape { get area(): f64 }
class Square {
  side: f64;
  constructor(side: f64) { this.side = side; }
  get area(): f64 { return this.side * this.side; }
}
function describe(s: Shape): f64 { return s.area; }
function main() { console.log(describe(new Square(3.0))); }
// case: interface_getter_implements
// expect: 6
interface Named { get size(): i64 }
class Box implements Named {
  get size(): i64 { return 6; }
}
function main() { console.log(new Box().size); }
// case: interface_getter_wrong_type
// error: types of property 'area' are incompatible
interface Shape { get area(): f64 }
class Label {
  get area(): string { return "big"; }
}
function main() {
  const s: Dyn<Shape> = new Label();
}
// case: interface_getter_private
// error: property 'area' is missing
interface Shape { get area(): f64 }
class Hidden {
  private get area(): f64 { return 1.0; }
}
function main() {
  const s: Dyn<Shape> = new Hidden();
}
// case: interface_getter_readonly
// error: read-only property
interface Shape { get area(): f64 }
class Fixed {
  area: f64;
  constructor(area: f64) { this.area = area; }
}
function main() {
  let s: Dyn<Shape> = new Fixed(1.0);
  s.area = 2.0;
}
// case: interface_getter_untyped
// error: getter 'area' implicitly returns 'any'; add a return type
interface Shape { get area() }
function main() {}
// case: interface_setter_member
// error: setters in interfaces are not supported yet
interface Shape { set area(value: f64) }
function main() {}

// case: interface_void_method_for_undefined
// error: types of method 'get' are incompatible
interface Source {
  get(): undefined;
}
class Quiet {
  get(): void {}
}
function read(s: Source): void {
  console.log(s.get() === undefined);
}
function main(): void {
  read(new Quiet());
}

// case: interface_void_method_for_option
// error: types of method 'get' are incompatible
interface Source {
  get(): i64 | undefined;
}
class Quiet {
  get(): void {}
}
function read(s: Source): void {
  console.log(s.get() === undefined);
}
function main(): void {
  read(new Quiet());
}
