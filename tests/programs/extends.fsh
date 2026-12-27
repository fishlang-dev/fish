// case: extends
type Named = { id: i64 }

class Animal {
  legs: i64
  protected sound = 1

  constructor(public id: i64, legs: i64) {
    this.legs = legs
  }

  describe(): i64 {
    return this.id * 100 + this.legs
  }

  grow(this: Mut<this>) {
    this.legs++
  }

  get noise(): i64 {
    return this.sound
  }

  static kind(): i64 {
    return 42
  }
}

class Dog extends Animal {
  tricks = 0

  constructor(id: i64, public good: boolean) {
    super(id, 4)
    this.sound = 2
  }

  learn(this: Mut<this>) {
    this.tricks++
    super.grow()
  }

  describe(): i64 {
    return super.describe() + this.tricks * 10
  }
}

class Puppy extends Dog {
  wag(): i64 {
    return this.noise + this.legs
  }
}

class Point {
  constructor(public x: i64) {}

  sum(): i64 {
    return this.x
  }
}

class Point3 extends Point {
  z = 0

  sum(): i64 {
    return super.sum() + this.z
  }
}

function idOf(n: Named): i64 {
  return n.id
}

function main() {
  let d = new Dog(3, true)
  print(d.id, d.legs, d.good, d.noise)
  d.learn()
  d.grow()
  print(d.describe(), d.legs, d.tricks)
  print(Dog.kind(), idOf(d))
  let p = new Puppy(5, false)
  p.learn()
  print(p.wag(), p.describe(), p.good)
  // A literal builds the embedded base too.
  const q: Point3 = { x: 1, z: 2 }
  print(q.sum(), new Point3(7).sum())
}
// expect: 3 4 true 2
// expect: 316 6 1
// expect: 42 3
// expect: 7 515 false
// expect: 3 7
// case: extends_cycle
class A extends B {}
class B extends A {}

function main() {}
// error: embeds itself through 'extends'
// case: extends_no_super
class Base {
  constructor(public x: i64) {}
}

class Derived extends Base {
  constructor() {
    print(1)
    super(1)
  }
}

function main() {}
// error: a derived class's constructor must start with 'super(...)'
// case: extends_not_base
class Animal {
  legs = 4
}

class Dog extends Animal {}

function walk(a: Animal) {}

function main() {
  walk(new Dog())
}
// error: 'Dog' extends 'Animal' by embedding one, so it can't be used as 'Animal'; extract an interface both classes implement
// case: extends_override
class Greeter {
  greet(): i64 {
    return this.name()
  }

  name(): i64 {
    return 1
  }
}

class Loud extends Greeter {
  name(): i64 {
    return 2
  }
}

function main() {}
// error: overriding 'name' is an error here: 'Greeter' reaches it through 'this', and with 'extends' as embedding that would still run 'Greeter.name'; extract an interface instead
// case: extends_protected
class Base {
  protected secret = 1
}

class Derived extends Base {
  reveal(): i64 {
    return this.secret
  }
}

function main() {
  print(new Derived().reveal())
  print(new Derived().secret)
}
// error: property 'secret' is protected and only accessible within class 'Base' and its subclasses
// case: extends_redeclare
class Base {
  x = 1
}

class Derived extends Base {
  x = 2
}

function main() {}
// error: 'x' is already a field of 'Base'; with 'extends' as embedding it would be a second, separate field
// case: extends_super_elsewhere
class Base {}

class Derived extends Base {
  again(this: Mut<this>) {
    super()
  }
}

function main() {}
// error: 'super(...)' can only be the first statement of a derived class's constructor
// case: extends_super_field
// `super.n` reads a field of the base, or of the base's own base, as `this.n` does.
class Shape {
  sides: i64
  label: string = "shape"
  constructor(sides: i64) {
    this.sides = sides
  }
}
class Named extends Shape {
  name: string
  constructor(name: string, sides: i64) {
    super(sides)
    this.name = name
    print(`made ${this.name} with ${super.sides}`)
  }
  show(): string {
    return `${this.name}/${super.sides}/${super.label}`
  }
}
class Square extends Named {
  size: i64 = 2
  constructor() {
    super("square", 4)
  }
  show(): string {
    return `${super.show()} ${super.name.toUpperCase()} ${super.sides * this.size} ${super.label.length}`
  }
}
function main() {
  const s = new Square()
  print(s.show())
}
// expect: made square with 4
// expect: square/4/shape SQUARE 8 5
// case: extends_super_field_missing
// A name the base has no field, method or accessor for.
class Base {
  count: i64 = 1
}
class Derived extends Base {
  n(): i64 {
    return super.cont
  }
}
function main() {}
// error: extends_super_field_missing.fsh:7:12: error[E0502]: 'Base' has no field 'cont'; did you mean 'count'?
// case: extends_super_field_no_base
class Lone {
  n: i64 = 1
  get(): i64 {
    return super.n
  }
}
function main() {}
// error: extends_super_field_no_base.fsh:4:12: error[E0708]: 'super' can only be used in a class that extends another
// case: extends_super_field_before_fields
class Base {
  n: i64 = 1
}
class Derived extends Base {
  m: i64
  constructor() {
    super()
    this.m = super.n
  }
}
function main() {}
// error: 'super' can't be used until every field is assigned
// case: extends_unknown
class Dog extends Animal {}

function main() {}
// error: cannot find class 'Animal'
// case: extends_private_constructor
// error: 3:22: error[E0709]: can't extend 'Token': its constructor is private, so only code inside 'Token' may
class Token { private constructor(readonly id: i64) {} }
class Forged extends Token { constructor() { super(1); } }
function main() { new Forged(); }
// case: extends_private_constructor_generic
// error: can't extend 'Token<i64>': its constructor is private
class Token<T> { private constructor(readonly id: T) {} }
class Forged extends Token<i64> {}
function main() { new Forged(1); }
// case: new_private_constructor
// error: 3:19: error[E0709]: the constructor of class 'Token' is private, so only code inside 'Token' can call it
class Token { private constructor(readonly id: i64) {} }
function main() { new Token(1); }
// case: new_protected_constructor
// error: the constructor of class 'Token' is protected, so only code inside 'Token' or a class extending it can call it
class Token { protected constructor(readonly id: i64) {} }
class Kind extends Token {}
function main() { new Kind(1); }
// case: protected_constructor_in_a_subclass
// expect: 4 3 7 5 6
// As in TypeScript, any code of a class extending the declaring one calls its protected constructor.
class Shape { protected constructor(readonly sides: i64) {} }
class Square extends Shape {
  static make(): Square { return new Square(4); }
  static base(): Shape { return new Shape(7); }
  copies(): i64[] { return [5].map((n) => new Square(n).sides); }
}
class Tri extends Square { static make(): Tri { return new Tri(3); } }
class Held<T> { protected constructor(readonly held: T) {} }
class Kept extends Held<i64> { static make(): Kept { return new Kept(6); } }
function main() {
  console.log(Square.make().sides, Tri.make().sides, Square.base().sides, Tri.make().copies()[0], Kept.make().held);
}
// case: protected_constructor_in_a_subclass_field
// expect: 5 6 9
// The subclass writes no constructor, and its field is still its own code: it reads its own private
// static too.
class Shape { protected constructor(readonly sides: i64) {} }
class Square extends Shape {
  private static mine(): i64 { return 9; }
  a = new Shape(5).sides;
  b = Square.mine();
  get c(): i64 { return new Shape(6).sides; }
  static make(): Square { return new Square(4); }
}
function main() {
  const s = Square.make();
  console.log(s.a, s.c, s.b);
}
// case: private_static_of_a_base_in_a_field
// error: property 'hidden' is private and only accessible within class 'Shape'
class Shape {
  protected constructor(readonly sides: i64) {}
  private static hidden(): i64 { return 7; }
}
class Square extends Shape {
  a = Shape.hidden();
  static make(): Square { return new Square(4); }
}
function main() { console.log(Square.make().a); }
// case: protected_constructor_beside_a_subclass
// error: the constructor of class 'Shape' is protected
class Shape { protected constructor(readonly sides: i64) {} }
class Square extends Shape {}
class Other { static make(): Square { return new Square(4); } }
function main() { console.log(Other.make().sides); }
// case: private_constructor_as_a_value
// error: the constructor of class 'Token' is private, so only code inside 'Token' can call it
class Token { private constructor(readonly id: i64) {} }
function make(C: new (id: i64) => Token): Token { return new C(1); }
function main() { console.log(make(Token).id); }
// case: hidden_constructors_from_inside
// expect: 1 2 3 4 5 6
// As in TypeScript, a private constructor is a class's own to call and to extend, one written in its
// body included, while a protected one is any subclass's to call as it is built.
class Token {
  private constructor(readonly id: i64) {}
  static one(): Token { return new Token(1); }
  static two(): i64 {
    class Next extends Token { constructor() { super(2); } }
    return new Next().id;
  }
  static three(): i64 {
    class Same extends Token {}
    class Maker { make(): i64 { return new Same(3).id; } }
    return new Maker().make();
  }
  static all(): i64[] { return [4].map((n) => new Token(n).id); }
}
class Box<T> {
  private constructor(readonly held: T) {}
  static of<U>(held: U): Box<U> { return new Box(held); }
}
class Shape { protected constructor(readonly sides: i64) {} }
class Hexagon extends Shape { constructor() { super(6); } }
function main() {
  console.log(Token.one().id, Token.two(), Token.three(), Token.all()[0], Box.of(5).held, new Hexagon().sides);
}
// A member of another kind would leave the base's method in use, where TypeScript runs the
// subclass's.
// case: extends_field_over_method
// error: 'p' is already a method of 'A', which a field can't replace: 'A.p' would still be used in places; declare 'p' as a method here too, or give the field another name
class A {
  p(): string { return "A" }
}
class B extends A {
  p: () => string = () => "B"
}
function main() {
  console.log(new B().p())
}
// case: extends_field_over_method_through_interface
// error: 'p' is already a method of 'A', which a field can't replace: 'A.p' would still be used in places; declare 'p' as a method here too, or give the field another name
interface I { p(): string }
class A {
  p(): string { return "A" }
}
class B extends A {
  p: i64 = 7
}
function use(i: Ref<I>): string { return i.p() }
function main() {
  console.log(use(new B()))
}
// case: extends_parameter_property_over_method
// error: 'p' is already a method of 'A', which a field can't replace: 'A.p' would still be used in places; declare 'p' as a method here too, or give the field another name
class A {
  p(): string { return "A" }
}
class B extends A {
  constructor(public p: () => string) { super() }
}
function main() {
  console.log(new B(() => "B").p())
}
// case: extends_field_over_overloaded_method_far_up
// error: 'p' is already a method of 'A<i64>', which a field can't replace: 'A<i64>.p' would still be used in places; declare 'p' as a method here too, or give the field another name
class A<T> {
  constructor(readonly t: T) {}
  protected p(x: i64): string
  protected p(x: string): string
  protected p(x: i64 | string): string { return "A" }
}
class M<T> extends A<T> {}
class B extends M<i64> {
  p: (x: string) => string = (_x) => "B"
}
function main() {
  console.log(new B(1).p("s"))
}
// case: extends_getter_over_method
// error: 'p' is already a method of 'A', which a getter can't replace: 'A.p' would still be used in places; declare 'p' as a method here too, or give the getter another name
class A {
  p(): string { return "A" }
}
class B extends A {
  get p(): () => string { return () => "B" }
}
function main() {
  console.log(new B().p())
}
// case: extends_method_over_getter
// error: 'p' is already a getter of 'A', which a method can't replace: 'A.p' would still be used in places; declare 'p' as a getter here too, or give the method another name
class A {
  get p(): string { return "A" }
}
class B extends A {
  p(): string { return "B" }
}
function main() {
  console.log(new B().p === "A")
}
// case: extends_static_field_over_method
// error: 'p' is already a static method of 'A', which a static field can't replace: 'A.p' would still be used in places; declare 'p' as a static method here too, or give the static field another name
class A {
  static p(): string { return "A" }
}
class B extends A {
  static readonly p: string = "B"
}
function main() {
  console.log(B.p())
}
// case: extends_static_method_over_field
// error: 'p' is already a static field of 'A', which a static method can't replace: 'A.p' would still be used in places; declare 'p' as a static field here too, or give the static method another name
class A {
  static readonly p: string = "A"
}
class B extends A {
  static p(): string { return "B" }
}
function main() {
  console.log(B.p === "A")
}
// case: extends_field_over_getter_read_through_this
// error: 'p' is already a getter of 'A', which a field can't replace: 'A.p' would still be used in places; declare 'p' as a getter here too, or give the field another name
class A {
  get p(): string { return "A" }
  q(): string { return this.p }
}
class B extends A {
  p: string = "B"
}
function main() {
  console.log(new B().q())
}
// case: extends_field_beside_members_of_its_name
// expect: B B
// expect: A B
// expect: A B
// expect: C C
interface I { readonly p: string }
abstract class A {
  abstract get p(): string
  static s(): string { return "A" }
  #h(): string { return "A" }
  h(): string { return this.#h() }
}
class B extends A {
  p: string = "B"
  s: string = "B"
  #h: string = "B"
  h2(): string { return this.#h }
}
abstract class Shape {
  abstract get p(): string
  q(): string { return this.p }
}
class C extends Shape {
  constructor(readonly p: string) { super() }
}
function use(i: Ref<I>): string { return i.p }
function main() {
  const b = new B()
  console.log(b.p, use(b))
  console.log(B.s(), b.s)
  console.log(b.h(), b.h2())
  const c = new C("C")
  console.log(c.p, c.q())
}
// case: extends_private_name_in_errors
// error: 'B' has no method '#n'
class A {
  #n: i64 = 1
  a(): i64 { return this.#n }
}
class B extends A {
  #n: i64 = 2
  b(): i64 { return this.#n() }
}
function main() {
  console.log(new B().b())
}
