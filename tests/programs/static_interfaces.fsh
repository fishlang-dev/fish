// case: static_interface_parse
// expect: 1 2
// expect: 7
interface Parse {
  static parse(s: string): this;
}
class Point {
  constructor(public x: i64, public y: i64) {}
  static parse(s: string): Point {
    const parts = s.split(",");
    return new Point(parseInt(parts[0])!, parseInt(parts[1])!);
  }
}
class Count {
  constructor(public n: i64) {}
  static parse(s: string): Count {
    return new Count(s.length as i64);
  }
}
function load<T extends Parse>(s: string): T {
  return T.parse(s);
}
function main() {
  const p = load<Point>("1,2");
  console.log(p.x, p.y);
  const c: Count = load<Count>("abcdefg");
  console.log(c.n);
}

// case: static_interface_with_methods
// expect: 1
// expect: 4
interface Shape {
  area(): f64;
  static unit(): this;
}
class Square {
  constructor(public side: f64) {}
  area(): f64 {
    return this.side * this.side;
  }
  static unit(): Square {
    return new Square(1);
  }
}
class Rect {
  constructor(public w: f64, public h: f64) {}
  area(): f64 {
    return this.w * this.h;
  }
  static unit(): Rect {
    return new Rect(2, 2);
  }
}
function unitArea<T extends Shape>(): f64 {
  const u = T.unit();
  return u.area();
}
function main() {
  console.log(unitArea<Square>());
  console.log(unitArea<Rect>());
}

// case: static_interface_this_parameters
// expect: 5
interface Monoid {
  static empty(): this;
  static combine(a: this, b: this): this;
}
class Sum {
  constructor(public n: i64) {}
  static empty(): Sum {
    return new Sum(0);
  }
  static combine(a: Sum, b: Sum): Sum {
    return new Sum(a.n + b.n);
  }
}
function fold<T extends Monoid>(items: T[]): T {
  let acc = T.empty();
  for (const x of items) acc = T.combine(acc, x);
  return acc;
}
function main() {
  const total = fold<Sum>([new Sum(2), new Sum(3)]);
  console.log(total.n);
}

// case: static_interface_inferred
// expect: 3
interface Make {
  static make(n: i64): this;
}
class Box {
  constructor(public n: i64) {}
  static make(n: i64): Box {
    return new Box(n);
  }
}
function twice<T extends Make>(seed: T, n: i64): T[] {
  return [seed, T.make(n)];
}
function main() {
  const boxes = twice(new Box(1), 2);
  console.log(boxes[0].n + boxes[1].n);
}

// case: static_interface_extends
// expect: 3 ok
interface Named {
  static label(): string;
}
interface Parsed extends Named {
  static parse(s: string): this;
}
class Word {
  constructor(public text: string) {}
  static label(): string {
    return "ok";
  }
  static parse(s: string): Word {
    return new Word(s);
  }
}
function read<T extends Parsed>(s: string): string {
  T.parse(s);
  return T.label();
}
function main() {
  const w = Word.parse("abc");
  console.log(w.text.length, read<Word>("x"));
}

// case: static_interface_generic_class
// expect: 9
interface Parse {
  static parse(s: string): this;
}
class Num {
  constructor(public n: i64) {}
  static parse(s: string): Num {
    return new Num(parseInt(s)!);
  }
}
class Reader<T extends Parse> {
  read(s: string): T {
    return T.parse(s);
  }
}
function main() {
  const r = new Reader<Num>();
  console.log(r.read("9").n);
}

// case: static_interface_default_bound
// expect: 0 ""
interface Default {
  static default(): this;
}
@derive(Default)
class Config {
  retries: i64;
  name: string;
}
function fresh<T extends Default>(): T {
  return T.default();
}
function main() {
  const c = fresh<Config>();
  console.log(c.retries, JSON.stringify(c.name));
}

// case: static_interface_implements
// expect: 4
interface Parse {
  static parse(s: string): this;
}
class Len implements Parse {
  constructor(public n: i64) {}
  static parse(s: string): Len {
    return new Len(s.length as i64);
  }
}
function main() {
  console.log(Len.parse("abcd").n);
}

// case: static_interface_missing
// error: static method 'parse' is missing in type 'Point' but required in type 'Parse'
interface Parse {
  static parse(s: string): this;
}
class Point {
  constructor(public x: i64) {}
  parse(s: string): Point {
    return new Point(1);
  }
}
function load<T extends Parse>(s: string): T {
  return T.parse(s);
}
function main() {
  load<Point>("1");
}

// case: static_interface_incompatible
// error: types of static method 'parse' are incompatible
interface Parse {
  static parse(s: string): this;
}
class Point {
  constructor(public x: i64) {}
  static parse(s: i64): Point {
    return new Point(s);
  }
}
function load<T extends Parse>(s: string): T {
  return T.parse(s);
}
function main() {
  load<Point>("1");
}

// case: static_interface_primitive
// error: only a class has static methods
interface Parse {
  static parse(s: string): this;
}
function load<T extends Parse>(s: string): T {
  return T.parse(s);
}
function main() {
  load<i64>("1");
}

// case: static_interface_undeclared
// error: property 'build' does not exist on type parameter 'T'
interface Parse {
  static parse(s: string): this;
}
function load<T extends Parse>(s: string): T {
  return T.build(s);
}
function main() {}

// case: static_interface_argument
// error: argument of type 'i64' is not assignable to parameter of type 'string'
interface Parse {
  static parse(s: string): this;
}
function load<T extends Parse>(n: i64): T {
  return T.parse(n);
}
function main() {}

// case: static_interface_implements_missing
// error: class 'Len' incorrectly implements 'Parse': static method 'parse' is missing
interface Parse {
  static parse(s: string): this;
}
class Len implements Parse {
  constructor(public n: i64) {}
}
function main() {}

// case: static_interface_property
// error: an interface's static member is a method
interface Parse {
  static count: i64;
}
function main() {}

// case: static_interface_object_type
// error: only an interface declaration can declare static members
function load(p: { static parse(s: string): i64 }): i64 {
  return 0;
}
function main() {}

// case: static_interface_this_parameter
// error: a static method has no 'this'
interface Parse {
  static parse(this: Parse, s: string): this;
}
function main() {}
