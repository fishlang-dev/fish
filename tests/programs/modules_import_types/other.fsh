export type Pair = { left: i64; right: i64 };
export type Box<T> = { value: T };
export namespace Shapes {
  export type Size = { width: i64 };
}
export function twice(x: i64): i64 { return x * 2; }
export function add(a: i64, b: i64): i64 { return a + b; }
