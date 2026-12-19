// case: copy_class_assigned
// expect: 1 2 a
// expect: 9 2 a
@derive(Copy)
class Point {
  x: i64;
  y: i64;
  label: string;
  constructor(x: i64, y: i64, label: string) {
    this.x = x;
    this.y = y;
    this.label = label;
  }
}
function main() {
  let p = new Point(1, 2, "a");
  let q = p;
  q.x = 9;
  console.log(p.x, p.y, p.label);
  console.log(q.x, q.y, q.label);
}

// case: copy_class_passed
// expect: 3
// expect: 3
@derive(Copy)
class Pair {
  a: i64;
  b: i64;
  constructor(a: i64, b: i64) {
    this.a = a;
    this.b = b;
  }
}
function sum(p: Pair): i64 {
  return p.a + p.b;
}
function main() {
  const p = new Pair(1, 2);
  console.log(sum(p));
  console.log(sum(p));
}

// case: copy_class_nested_and_base
// expect: 1 2 3
@derive(Copy)
class Inner {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
@derive(Copy)
class Base {
  a: i64;
  constructor(a: i64) {
    this.a = a;
  }
}
@derive(Copy)
class Outer extends Base {
  inner: Inner;
  t: [i64, boolean];
  constructor(a: i64, inner: Inner) {
    super(a);
    this.inner = inner;
    this.t = [3, true];
  }
}
function main() {
  const o = new Outer(1, new Inner(2));
  const kept = [o, o];
  console.log(kept[0]!.a, o.inner.v, kept[1]!.t[0]);
}

// case: copy_generic_instance
// expect: 5 5
// expect: x
@derive(Copy)
class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
}
function main() {
  const b = new Box<i64>(5);
  const c = b;
  console.log(b.value, c.value);
  const xs = new Box<string[]>(["x"]);
  const ys = xs;
  console.log(ys.value[0]!);
}

// case: copy_generic_instance_moves
// error: 'xs' was moved
@derive(Copy)
class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
}
function main() {
  const xs = new Box<string[]>(["x"]);
  const ys = xs;
  console.log(xs.value.length, ys.value.length);
}

// case: copy_not_derived_moves
// error: 'p.x' can't be used here because 'p' was moved
class P {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
function main() {
  const p = new P(1);
  const q = p;
  console.log(p.x, q.x);
}

// case: copy_field_moves
// error: 'derive(Copy)' can't copy field 'items' of type 'i64[]'
@derive(Copy)
class Bag {
  n: i64;
  items: i64[];
  constructor() {
    this.n = 0;
    this.items = [];
  }
}
function main() {
  console.log(new Bag().n);
}

// case: copy_field_class_moves
// error: 'derive(Copy)' can't copy field 'inner' of type 'Inner'
class Inner {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
@derive(Copy)
class Outer {
  inner: Inner;
  constructor() {
    this.inner = new Inner(1);
  }
}
function main() {
  console.log(new Outer().inner.v);
}

// case: copy_base_moves
// error: 'derive(Copy)' needs the base class to copy, and 'Base' doesn't
class Base {
  a: i64;
  constructor(a: i64) {
    this.a = a;
  }
}
@derive(Copy)
class Child extends Base {
  constructor() {
    super(1);
  }
}
function main() {
  console.log(new Child().a);
}

// case: copy_disposer_refused
// error: a class deriving 'Copy' can't have a '[Symbol.dispose]' method
@derive(Copy)
class Handle {
  fd: i64;
  constructor(fd: i64) {
    this.fd = fd;
  }
  [Symbol.dispose]() {
    console.log("closed");
  }
}
function main() {
  console.log(new Handle(1).fd);
}

// case: copy_enum_refused
// error: 'derive(Copy)' applies to a class
@derive(Copy)
enum Color {
  Red,
  Green,
}
function main() {
  console.log(Color.Red === Color.Green);
}
