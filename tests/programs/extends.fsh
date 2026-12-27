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
// error: 'p' is already a getter of 'A', which a field can't replace: 'A' reaches 'A.p' through 'this'; give the field another name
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

// case: extends_this_handed_to_an_interface
// error: overriding 'name' is an error here: 'A' hands on its 'this', and with 'extends' as embedding what gets it would still run 'A.name'; extract an interface instead
// error: 'this' is handed on here
interface Named { name(): string }
function show(n: Ref<Named>): string { return n.name() }
class A {
  name(): string { return "A" }
  greet(): string { return show(this) }
}
class B extends A {
  name(): string { return "B" }
}
function main() {
  console.log(new B().greet())
}

// case: extends_this_handed_to_its_own_class_two_levels_up
// error: overriding 'name' is an error here: 'B' hands on its 'this', and with 'extends' as embedding what gets it would still run 'A.name'
function show(b: Ref<B>): string { return b.name() }
class A {
  name(): string { return "A" }
}
class B extends A {
  greet(): string { return show(this) }
}
class C extends B {
  name(): string { return "C" }
}
function main() {
  console.log(new C().greet())
}

// case: extends_this_taken_apart
// error: overriding 'p' is an error here: 'A' hands on its 'this'
class A {
  get p(): string { return "A" }
  read(): string {
    const { p } = this
    return `${p}`
  }
}
class B extends A {
  get p(): string { return "B" }
}
function main() {
  console.log(new B().read())
}

// case: extends_this_kept_in_a_constant
// error: overriding 'name' is an error here: 'A' hands on its 'this'
class A {
  name(): string { return "A" }
  greet(): string {
    const self: Ref<A> = this
    return self.name()
  }
}
class B extends A {
  name(): string { return "B" }
}
function main() {
  console.log(new B().greet())
}

// case: extends_this_returned_as_the_base
// error: overriding 'name' is an error here: 'A' hands on its 'this'
class A {
  name(): string { return "A" }
  me(): Ref<A> { return this }
}
class B extends A {
  name(): string { return "B" }
}
function main() {
  const b = new B()
  console.log(b.me().name())
}

// case: extends_this_handed_to_a_stored_function
// error: overriding 'name' is an error here: 'A' hands on its 'this'
class A {
  name(): string { return "A" }
  each: (a: Ref<A>) => string = (a) => a.name()
  greet(): string { return this.each(this) }
}
class B extends A {
  name(): string { return "B" }
}
function main() {
  console.log(new B().greet())
}

// case: extends_this_written_in_a_template
// error: overriding 'toString' is an error here: 'A' hands on its 'this'
class A {
  toString(): string { return "A" }
  greet(): string { return `hello ${this}` }
}
class B extends A {
  toString(): string { return "B" }
}
function main() {
  console.log(new B().greet())
}

// case: extends_this_compared
// error: overriding 'equals' is an error here: 'A' hands on its 'this'
class A {
  k: i64 = 1
  equals(o: Ref<this>): boolean { return this.k === o.k }
  same(o: Ref<A>): boolean { return this === o }
}
class B extends A {
  equals(o: Ref<this>): boolean { return false }
}
function main() {
  console.log(new B().same(new A()))
}

// case: extends_this_changed_through_a_setter
// error: overriding 'p' is an error here: 'A' hands on its 'this'
function put(a: Mut<A>) { a.p = 5 }
class A {
  n: i64 = 0
  set p(v: i64) { this.n = v }
  go(this: Mut<this>) { put(this) }
}
class B extends A {
  set p(v: i64) { this.n = v * 2 }
}
function main() {
  let b = new B()
  b.go()
  console.log(b.n)
}

// case: extends_this_handed_on_without_its_override
// expect: A k
// expect: t
// expect: 6
// expect: B
// expect: A 1
function key(a: Ref<A>): string { return a.key() }
function tag(a: Ref<A>): string { return a.tag }
class A {
  tag: string = "t"
  n: i64 = 0
  name(): string { return "A" }
  key(): string { return "k" }
  readKey(): string { return key(this) }
  readTag(): string { return tag(this) }
  bump(this: Own<this>): this { this.n += 1; return this }
  add(this: Own<this>): this { this.n += 1; return this }
}
class B extends A {
  name(): string { return "B" }
  bump(this: Own<this>): this { this.n += 5; return this }
}
class C extends A {}
function main() {
  const a = new A()
  const b = new B()
  console.log(a.name(), b.readKey())
  console.log(b.readTag())
  console.log(new B().add().bump().n)
  console.log(b.name())
  console.log(new C().name(), new C().bump().n)
}

// case: extends_getter_hides_the_setter
// error: cannot assign to 'p' because it is a read-only property
class A {
  n: i64 = 0
  get p(): i64 { return this.n }
  set p(v: i64) { this.n = v }
}
class B extends A {
  get p(): i64 { return 4 }
}
function main() {
  let b = new B()
  b.p = 3
  console.log(b.n)
}

// case: extends_setter_hides_the_getter
// error: property 'p' has a setter but no getter
class A {
  n: i64 = 3
  get p(): i64 { return this.n }
  set p(v: i64) { this.n = v }
}
class B extends A {
  m: i64 = 0
  set p(v: i64) { this.m = v }
}
function main() {
  const b = new B()
  console.log(b.p)
}

// case: extends_half_an_accessor_used_alone
// expect: k
// expect: b
// expect: 14 6
// expect: 5
class A {
  v: i64 = 1
  get p(): i64 { return this.v }
  set p(x: i64) { this.v = x }
  get r(): string { return "A" }
}
class B extends A {
  s: string = ""
  get p(): i64 { return 5 }
  set r(v: string) { this.s = v }
}
class C extends B {
  get p(): i64 { return 6 }
  set p(x: i64) { this.v = x * 2 }
}
class D extends A {
  get r(): string { return "b" }
}
interface P { readonly p: i64 }
function read(x: Ref<P>): i64 { return x.p }
function main() {
  let b = new B()
  b.r = "k"
  console.log(b.s)
  console.log(new D().r)
  let c = new C()
  c.p = 7
  console.log(c.v, c.p)
  console.log(read(b))
}

// case: extends_getter_hides_the_setter_through_an_interface
// error: cannot assign to 'p' because it is a read-only property
interface P { p: i64 }
class A {
  v: i64 = 1
  get p(): i64 { return this.v }
  set p(x: i64) { this.v = x }
}
class B extends A {
  get p(): i64 { return 5 }
}
function put(x: Mut<P>) { x.p = 8 }
function main() {
  let b = new B()
  put(b)
  console.log(b.v)
}

// case: extends_getter_hides_the_setter_its_base_hands_on
// error: overriding 'p' is an error here: 'A' hands on its 'this'
class A {
  v: i64 = 1
  get p(): i64 { return this.v }
  set p(x: i64) { this.v = x }
  go(this: Mut<this>) { put(this) }
}
class B extends A {
  get p(): i64 { return 5 }
}
function put(a: Mut<A>) { a.p = 7 }
function main() {
  let b = new B()
  b.go()
  console.log(b.v)
}

// case: extends_error_with_a_stack_field
// expect: s
class E extends Error { stack: string = "s" }
function main() {
  console.log(new E("q").stack)
}

// case: extends_field_over_method_its_base_calls
// error: 'p' is already a method of 'A', which a field can't replace: 'A' reaches 'A.p' through 'this'; give the field another name
class A {
  p(): string { return "A" }
  q(): string { return this.p() }
}
class B extends A {
  p: () => string = () => "B"
}
function main() {
  console.log(new B().p())
}

// case: extends_overrides_a_base_never_hands_its_this_to
// expect: A
// expect: own
class A {
  name(): string { return "A" }
  same(o: Ref<A>): string { return o.name() }
  shown(): string { return show(this) }
}
class B extends A {
  name(): string { return "B" }
  shown(): string { return "own" }
}
function show(a: Ref<A>): string { return a.name() }
function main() {
  const b = new B()
  console.log(b.same(new A()))
  console.log(b.shown())
}

// case: extends_this_handed_on_through_super
// error: overriding 'name' is an error here: 'A' hands on its 'this'
class A {
  name(): string { return "A" }
  shown(): string { return show(this) }
}
class B extends A {
  name(): string { return "B" }
  shown(): string { return super.shown() }
}
function show(a: Ref<A>): string { return a.name() }
function main() {
  console.log(new B().shown())
}

// case: extends_this_looped_over
// error: overriding '[Symbol.iterator]' is an error here: 'A' hands on its 'this'
class A {
  *[Symbol.iterator](): Generator<i64> { yield 1 }
  total(): i64 {
    let sum: i64 = 0
    for (const x of this) sum += x
    return sum
  }
}
class B extends A {
  *[Symbol.iterator](): Generator<i64> { yield 5 }
}
function main() {
  console.log(new B().total())
}

// case: extends_this_taken_apart_in_a_closure
// error: overriding 'p' is an error here: 'A' hands on its 'this', and with 'extends' as embedding what gets it would still run 'A.p'; extract an interface instead
// error: 'this' is handed on here
class A {
  get p(): i64 { return 1 }
  go(): i64 {
    const f = () => {
      const { p } = this
      return p
    }
    return f()
  }
}
class B extends A {
  get p(): i64 { return 2 }
}
function main() {
  console.log(new B().go())
}

// case: extends_this_looped_over_in_a_closure
// error: overriding '[Symbol.iterator]' is an error here: 'A' hands on its 'this'
class A {
  *[Symbol.iterator](): Generator<i64> { yield 1 }
  total(): i64 {
    const add = () => {
      const all = () => {
        let sum: i64 = 0
        for (const x of this) sum += x
        return sum
      }
      return all()
    }
    return add()
  }
}
class B extends A {
  *[Symbol.iterator](): Generator<i64> { yield 5 }
}
function main() {
  console.log(new B().total())
}

// case: extends_this_in_a_template_in_a_closure
// error: overriding 'toString' is an error here: 'A' hands on its 'this'
class A {
  toString(): string { return "A" }
  shown(): string {
    const f = () => `${this}`
    return f()
  }
}
class B extends A {
  toString(): string { return "B" }
}
function main() {
  console.log(new B().shown())
}

// case: extends_overrides_what_a_closure_leaves_alone
// expect: 1 B
class A {
  get p(): i64 { return 1 }
  name(): string { return "A" }
  go(): i64 {
    const f = () => {
      const { p } = this
      return p
    }
    return f()
  }
}
class B extends A {
  name(): string { return "B" }
}
function main() {
  const b = new B()
  console.log(b.go(), b.name())
}
