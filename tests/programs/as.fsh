// case: as_non_number
// 'as' converts only between numbers so far.
function main() {
  const x = 1.5
  print(x as boolean)
}
// error: 'number' can't be converted to 'boolean' with 'as', since neither fits the other
// case: as_numbers
// 'as' converts between numbers as Rust's does: truncating or extending integers, rounding
// floats toward zero and saturating, and turning booleans and enum members into numbers.
enum Color { Red = 2, Green = 7 }
function main() {
  const big = 300
  print(300 as u8, big as u8, -1 as u32, -1 as u64, 200 as i8)
  const f = 2.9
  const nan: number = 0 / 0
  print(f as i32, -2.9 as i32, 1e20 as i32, -1e20 as i32, nan as i32, -5.5 as u8)
  print(true as i64, false as u8, Color.Green as i64, Color.Red as number)
  const small: u8 = 250
  print(small as i64 + 10, small as f32 / 3, (7 as number) / 2, 3.75 as f32)
  const q: f32 = 0.1
  print(q as number, 1 as i64 as number)
}
// expect: 44 44 4294967295 18446744073709551615 -56
// expect: 2 -2 2147483647 -2147483648 0 0
// expect: 1 0 7 2
// expect: 260 83.333336 3.5 3.75
// expect: 0.10000000149011612 1
// case: as_angle_numbers
// `<T>x` is the older spelling of `x as T`, binding as a prefix operator does.
class Box { n: i64 = 300 }
function main() {
  const f = 2.9
  const b = new Box()
  print(<u8>300, <i32>f, <i64>true, <u8>b.n, <number><i64>7 / 2)
}
// expect: 44 2 1 44 3.5
// case: as_angle_union
// It narrows and widens unions, and `<const>` keeps literal types, as `as` does.
function describe(v: string | i64): string {
  if (typeof v === "string") return (<string>v).toUpperCase()
  return `${<i64>v + 1}`
}
const KINDS = <const>["a", "b"];
type Kind = typeof KINDS[number];
function main() {
  const k: Kind = "b"
  const wide = <string | i64>"x"
  print(describe("hi"), describe(41), k, KINDS.length, describe(wide))
}
// expect: HI 42 b 2 X
// case: as_angle_error
// Its errors are `as`'s, at the assertion.
function main() {
  const x = 1.5
  print(<boolean>x)
}
// error: as_angle_error.fsh:4:9: error[E0111]: 'number' can't be converted to 'boolean' with 'as', since neither fits the other
