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
// expect: 5 true 7
// expect: 1 true
// expect: 3 4
// expect: 15
// expect: 10 20 40
// expect: 25
// case: generic_async_callback
// expect: 3 x-y
// expect: 7
// A type parameter in the Promise an async callback gives is inferred from the callback, or taken
// from the type arguments written.
type Add = { a: i64; b: i64 };
async function run<P, R>(params: P, handler: (params: P) => Promise<R>): Promise<R> {
  return await handler(params);
}
class Box {
  n: i64 = 0;
  async call<P, R>(params: P, handler: (params: P) => Promise<R | string>): Promise<R | string> {
    return await handler(params);
  }
}
async function main(): Promise<void> {
  const sum = await run({ a: 1, b: 2 }, async (p: Add): Promise<i64> => p.a + p.b);
  const joined = await run<string[], string>(["x", "y"], async (p: string[]): Promise<string> => p.join("-"));
  console.log(sum, joined);
  const box = new Box();
  const got = await box.call<Add, i64>({ a: 3, b: 4 }, async (p: Add): Promise<i64 | string> => p.a + p.b);
  console.log(got);
}
