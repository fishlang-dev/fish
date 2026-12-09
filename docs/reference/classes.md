<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Classes and interfaces

Classes are nominal, with fields, constructors, methods and accessors; interfaces are satisfied by shape.

### classes

Fields, a constructor, methods, getters and `extends`.

```ts
type HasX = { x: i64 }

class Point {
  x: i64
  y: i64

  constructor(x: i64, y: i64) {
    this.x = x
    this.y = y
  }
}

class Counter {
  count = 0
  step: i64 = 1
  limit: i64
  origin = new Point(0, 0)

  constructor(limit: i64) {
    this.limit = limit
    // Every field is set, so `this` is usable from here on.
    this.count = this.limit - this.step
  }
}

class Pair {
  constructor(public left: i64, public right: boolean) {}
}

class Empty {}

function shift(p: Point, by: i64): Point {
  let moved = p
  moved.x += by
  return moved
}

function readX(h: HasX): i64 {
  return h.x
}

function main() {
  const p = new Point(1, 2)
  print(p.x, p.y)
  const c = new Counter(10)
  print(c.count, c.step, c.limit, c.origin.y)
  const pair = new Pair(3, true)
  print(pair.left, pair.right)
  const q = shift(p.clone(), 5)
  print(q.x, p.x)
  // An instance fits a structural type through its fields.
  print(readX(q))
  let r = new Point(7, 8)
  r.y = 9
  r.x++
  print(r.x, r.y)
  const e = new Empty()
  print(new Point(4, 5).y)
}
```

It prints:

```text
1 2
9 1 10 0
3 true
6 1
6
8 9
5
```

Checked as `classes.fsh` in [tests/programs/classes.fsh](../../tests/programs/classes.fsh).

### interface

An object literal typed by an interface.

```ts
function main() {
  interface Point { x: i64 }
  const p: Point = { x: 1 };
  console.log(p.x);
}
```

It prints:

```text
1
```

Checked as `interface.fsh > interface` in [tests/programs/interface.fsh](../../tests/programs/interface.fsh).

### interface_missing

A missing member is a compile error naming it.

```ts
interface Shape {
  area(): i64
}

class Point implements Shape {
  constructor(public x: i64) {}
}

function main() {}
```

It fails to compile with:

```text
class 'Point' incorrectly implements 'Shape': method 'area' is missing in type 'Point' but required in type 'Shape'
```

Checked as `interface.fsh > interface_missing` in [tests/programs/interface.fsh](../../tests/programs/interface.fsh).
