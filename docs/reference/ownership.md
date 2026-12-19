<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Ownership and moves

Each value has one owner. Assigning or passing an object moves it, and the old name can't be used until it is given a value again; numbers, booleans and other small values are copied.

### moves

Objects move, copy values don't, and `clone()` makes a second owner.

```ts
// Objects move when handed over and Copy values never do; reads borrow, and assigning a
// moved variable gives it a value again.
type Point = { x: i64; y: i64 }

enum Color {
  Red,
  Green,
}

class Counter {
  n: i64 = 1
  get twice(): i64 {
    return this.n * 2
  }
  next(): i64 {
    return this.n + 1
  }
}

function sum(p: Point): i64 {
  return p.x + p.y
}

function keep(p: Point): Point {
  return p
}

function main() {
  const n = 3
  const c = Color.Green
  const u: 1 | 2 = 2
  print(n + n, c === Color.Green, c === Color.Red, u + u)
  let p: Point = { x: 1, y: 2 }
  const total = sum(p)
  p = { x: 10, y: 20 }
  const q = keep(p)
  p = q.clone()
  const r = { at: p, n }
  const k = new Counter()
  print(total, q.x, r.at.y, k.next(), k.next(), k.twice, k.twice, typeof k === "object")
}
```

It prints:

```text
6 true false 4
3 10 20 2 2 2 2 true
```

Checked as `moves.fsh` in [tests/programs/moves.fsh](../../tests/programs/moves.fsh).

### move_after_let

Using a name after its value moved is a compile error.

```ts
class Box {
  n: i64 = 1
}

function main() {
  const a = new Box()
  const b = a
  print(a.n + b.n)
}
```

It fails to compile with:

```text
'a.n' can't be used here because 'a' was moved
note: 'a' moved here: 'b' owns it now; use 'a.clone()' to keep a copy
```

Checked as `move.fsh > move_after_let` in [tests/programs/move.fsh](../../tests/programs/move.fsh).

### move_after_call

Passing a value to a function that takes it moves it too.

```ts
type Point = { x: i64; y: i64 }

export function sum(p: Point): i64 {
  return p.x + p.y
}

function main() {
  const p: Point = { x: 1, y: 2 }
  print(sum(p))
  print(p.x)
}
```

It fails to compile with:

```text
10:9: error[E0201]: 'p.x' can't be used here because 'p' was moved
9:13: note: 'p' moved here: passing it to 'sum' hands it over, as if 'sum' kept it; pass 'p.clone()' to keep a copy
```

Checked as `move.fsh > move_after_call` in [tests/programs/move.fsh](../../tests/programs/move.fsh).
