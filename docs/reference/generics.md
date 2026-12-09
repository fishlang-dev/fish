<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Generics

Generic functions and classes are compiled once per set of type arguments, inferred from the call or written out.

### generics

Generic functions, classes and bounds.

```ts
interface Shape {
  side: i64
  area(): i64
}

class Square {
  constructor(public side: i64) {}

  area(): i64 {
    return this.side * this.side
  }
}

function identity<T>(x: T): T {
  return x
}

function first<A, B>(a: A, b: B): A {
  const kept = identity(a)
  return kept
}

function pair<T>(x: T, y: T): { left: T; right: T } {
  return { left: x, right: y }
}

function total<S extends Shape>(a: S, b: S): i64 {
  return a.area() + b.area() + a.side
}

function getX<P extends { x: i64 }>(p: P): i64 {
  return p.x * 10
}

function main() {
  print(identity(5), identity(true), identity<i64>(7))
  print(first(1, false), first(true, 2))
  const p = pair(3, 4)
  print(p.left, p.right)
  print(total(new Square(2), new Square(3)))
  print(getX({ x: 1 }), getX({ x: 2, y: 3 }), getX(identity({ x: 4, z: true })))
  const s = identity(new Square(5))
  print(s.area())
}
```

It prints:

```text
5 true 7
1 true
3 4
15
10 20 40
25
```

Checked as `generics.fsh` in [tests/programs/generics.fsh](../../tests/programs/generics.fsh).

### generic_print

A type parameter's value printed.

```ts
function show<T>(x: T) {
  print(x)
}

function main() {
  show(1);
  show({ x: ["a"] });
}
```

It prints:

```text
1
{ x: [ 'a' ] }
```

Checked as `generic.fsh > generic_print` in [tests/programs/generic.fsh](../../tests/programs/generic.fsh).
