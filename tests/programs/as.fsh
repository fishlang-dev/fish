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

// case: as_union_converts_its_numbers
// A cast of a union to a number converts whichever number it holds, as a cast of it alone does.
// expect: 7 9 8
// expect: 7 -1 44
// expect: 3 2 40 -5
// expect: 4 200 0.5
// expect: 8 12 6
// expect: 41 42
// expect: 5 6 true
type Percent = i32 & Range<0, 100>;
type Meters = Brand<i32, "Meters">;
enum Color {
  Red = 3,
  Blue = 4,
}

function wide(u: i32 | null, k: i64): i64 {
  return (u ?? k) as i64;
}

function refined(u: Percent | null, k: i64): i64 {
  return (u ?? k) as i64;
}

function small(x: i32 | i64 | string): u8 {
  return x === "" ? 0 : (x as i64 as u8);
}

function narrower(x: i32 | i64): i16 {
  return x as i16;
}

function whole(x: i64 | f64 | bigint | string | null): i64 {
  return x as i64;
}

function real(x: Color | u8 | f64 | string): f64 {
  return x as f64;
}

function meters(x: Meters | i64 | null): i32 {
  return (x as Meters) as i32;
}

function show(n: Ref<i64>): i64 {
  return n;
}

function lent(x: Ref<i32 | i64 | string>): i64 {
  return show(x as i64);
}

function made(n: i64): string | bigint | i64 {
  return n > 1 ? BigInt(40 + n) : n === 1 ? 41 : `text${n}`;
}

function kept(x: i64 | i32 | boolean): i64 | boolean {
  return typeof x === "boolean" ? x : (x as i64);
}

const FIXED: i64 = comptime whole(6.5);

function main(): void {
  console.log(wide(7, 9), wide(null, 9), refined(8 as Percent, 9));
  console.log(narrower(7 as i32), narrower(65535), small(300));
  console.log(whole(3), whole(2.9), whole(40n), whole(-5));
  console.log(real(Color.Blue), real(200 as u8), real(0.5));
  console.log(meters(8 as Meters), meters(12), FIXED);
  console.log(made(1) as i64, made(2) as i64);
  console.log(lent(5 as i32), kept(6 as i32), kept(true));
}

// case: as_union_stops_at_text
// expect: 5
// panic: 'as i64' failed: union held another member
function whole(x: i32 | i64 | string): i64 {
  return x as i64;
}

function main(): void {
  console.log(whole(5 as i32));
  console.log(whole(`text${process.argv.length}`));
}

// case: as_union_refinement_converts_nothing
// A refinement checks the member it is of: 2.5 made 2 first would pass a check it fails itself.
// expect: 7
// panic: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>;

function percent(x: Percent | f64): i64 {
  return x as Percent;
}

function main(): void {
  console.log(percent(7 as Percent));
  console.log(percent(2.5));
}

// case: as_union_stops_at_boolean
// expect: 5
// panic: 'as i64' failed: union held another member
function whole(x: i32 | i64 | boolean): i64 {
  return x as i64;
}

function main(): void {
  console.log(whole(5 as i32));
  console.log(whole(process.argv.length > 0));
}

// case: as_union_stops_at_absent
// error: 'as i64' failed: union held another member
function whole(x: i32 | i64 | null): i64 {
  return x as i64;
}

function main(): void {
  console.log(comptime whole(null));
}

// case: as_union_unlike_member
// error: 'number | string' can't be converted to 'i64' with 'as', since neither fits the other
function whole(x: f64 | string): i64 {
  return x as i64;
}

function main(): void {
  console.log(whole(1.5));
}

// case: as_choice_literal_beside_text
// A literal chosen inside another choice, or cast to a union, is the number type the cast names.
// expect: 3 4 5
// expect: 4 x
// expect: 4 x 4 4
// expect: 1.5 x
type Small = u8 & Range<0, 100>;

function inner(u: u8 | null, k: boolean): u8 {
  return (u ?? (k ? 4 : "x")) as u8;
}

function outer(u: u8 | null, k: boolean, d: boolean, s: string): u8 {
  return (d ? (u ?? 5) : k ? 4 : s) as u8;
}

function member(c: boolean, u: u8 | string): u8 | string {
  return (c ? 4 : u) as u8 | string;
}

function nested(u: u8 | null, k: boolean, s: string): u8 | string {
  return (u ?? (k ? 4 : s)) as u8 | string;
}

function alone(k: boolean): u8 {
  return (k ? 4 : "x") as u8;
}

function refined(u: Small | null, k: boolean): Small {
  return (u ?? (k ? 4 : "x")) as Small;
}

function real(c: boolean, s: string): f32 | string {
  return (c ? 1.5 : s) as f32 | string;
}

function main(): void {
  console.log(inner(3, true), inner(null, true), outer(null, true, true, "x"));
  console.log(member(true, "x"), member(false, "x"));
  console.log(nested(null, true, "x"), nested(null, false, "x"), alone(true), refined(null, true));
  console.log(real(true, "x"), real(false, "x"));
}

// case: as_union_into_union_converts
// A union with one number type takes any number as that type, and keeps its other members.
// expect: 3 null 4 -1
// expect: 44 abcabc abcabc
// expect: 4 x 2 7
// expect: 5 null
type Mixed = i32 | i64 | f64 | string | null;

function whole(x: i32 | i64 | null): i64 | null {
  return x as i64 | null;
}

function byte(x: u8 | i64 | string): u8 | string {
  return x as u8 | string;
}

function chosen(x: Mixed): i64 | string | null {
  return x as i64 | string | null;
}

const FIVE: i64 | null = comptime whole(5 as i32);
const NONE: i64 | null = comptime whole(null);

function main(): void {
  console.log(whole(3), whole(null), whole(4 as i32), whole(-1 as i32));
  const s = "abc".repeat(2);
  console.log(byte(300), byte(s), chosen(s));
  console.log(chosen(4 as i32), chosen("x"), chosen(2.9), chosen(7));
  console.log(FIVE, NONE);
}

// case: as_union_into_union_still_stops
// expect: 4
// panic: 'as i64 | null' failed: union held another member
function whole(x: i32 | i64 | string | null): i64 | null {
  return x as i64 | null;
}

function main(): void {
  console.log(whole(4 as i32));
  console.log(whole("4"));
}

// case: as_union_into_two_number_types
// error: 'i32 | i64 | string | u8' may hold a 'i64', which 'as' can't make one of 'i32 | u8'; cast to one number type
function pick(c: boolean, u: u8 | i32 | string): u8 | i32 {
  return (c ? 4 : u) as u8 | i32;
}

function main(): void {
  console.log(pick(true, "x"));
}

// case: as_union_bigint_into_brand
// error: may hold a 'bigint', which 'as' can't make one of
type UserId = Brand<i64, "UserId">;

function id(x: bigint | UserId): UserId {
  return x as UserId;
}

function main(): void {
  console.log(id(4n) as i64);
}

// case: as_union_into_literals_and_a_number
// A number converts to the target's number type beside an enum's members or number literals too.
// expect: 7 2.5 3 7
// expect: 1 9 44
// expect: 3
enum A {
  X = 1,
  Y = 7,
}

@noPanic
function real(x: A | i32 | f64): A | f64 {
  return x as A | f64;
}

function byte(x: 1 | 2 | i32 | u8): 1 | 2 | u8 {
  return x as 1 | 2 | u8;
}

function shown(x: A | f64): string {
  return `${x as f64}`;
}

const THREE: string = comptime shown(real(3 as i32));

function main(): void {
  console.log(real(A.Y), real(2.5), real(3 as i32), real(7 as i32));
  console.log(byte(1), byte(9 as u8), byte(300 as i32));
  console.log(THREE);
}

// case: as_union_into_literals_and_a_number_stops
// expect: 3
// panic: failed: union held another member
enum A {
  X = 1,
  Y = 7,
}

function real(x: A | i32 | f64 | null): A | f64 {
  return x as A | f64;
}

function main(): void {
  console.log(real(3 as i32));
  console.log(real(null));
}
