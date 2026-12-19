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
