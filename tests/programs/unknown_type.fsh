// case: unknown_type_typeof
// An unknown narrows by typeof to what it holds; any number reads as an f64, as in TypeScript.
function describe(u: unknown): string {
  if (typeof u === "string") return `string of ${u.length}`
  if (typeof u === "number") return `number ${u + 1}`
  if (typeof u === "boolean") return `boolean ${!u}`
  if (typeof u === "bigint") return `bigint ${u * 2n}`
  if (typeof u === "undefined") return "nothing"
  return "something else"
}
function main() {
  console.log(describe("fish"))
  console.log(describe(41))
  console.log(describe(2.5))
  console.log(describe(7 as u8))
  console.log(describe(true))
  console.log(describe(21n))
  console.log(describe(null))
  console.log(describe([1, 2]))
}
// expect: string of 4
// expect: number 42
// expect: number 3.5
// expect: number 8
// expect: boolean false
// expect: bigint 42
// expect: nothing
// expect: something else
// case: unknown_type_instanceof
class Animal {
  constructor(public name: string) {}
}
class Dog extends Animal {
  constructor(name: string, public tricks: i64) { super(name) }
}
class Rock {
  constructor(public weight: i64) {}
}
function main() {
  const things: unknown[] = [new Dog("rex", 3), new Animal("cat"), new Rock(9), "pebble"]
  for (const t of things) {
    if (t instanceof Dog) console.log("dog", t.name, t.tricks)
    else if (t instanceof Animal) console.log("animal", t.name)
    else if (t instanceof Rock) console.log("rock", t.weight)
    else console.log("not an object")
  }
}
// expect: dog rex 3
// expect: animal cat
// expect: rock 9
// expect: not an object
// case: unknown_type_predicate
type Box = { label: string; size: i64 }
function isBox(u: Ref<unknown>): u is Box {
  return typeof u !== "string" && typeof u !== "number"
}
function isNumber(u: Ref<unknown>): u is f64 {
  return typeof u === "number"
}
function main() {
  const values: unknown[] = [{ label: "crate", size: 3 }, "label", 7]
  for (const v of values) {
    if (isBox(v)) console.log(v.label, v.size)
    else if (isNumber(v)) console.log(v / 2)
    else console.log("neither")
  }
}
// expect: crate 3
// expect: neither
// expect: 3.5
// case: unknown_type_predicate_wrong
function isText(u: Ref<unknown>): u is string {
  return typeof u !== "boolean"
}
function main() {
  const v: unknown = 5
  if (isText(v)) console.log(v)
}
// panic: the type predicate 'isText' said 'v' is 'string', but it holds a 'i64'
// case: unknown_type_print
class Point {
  constructor(public x: i64, public y: i64) {}
}
function main() {
  const values: unknown[] = [1, "two", 3.5, true, null, new Point(1, 2), { a: [1, 2] }, 10n]
  for (const v of values) console.log(v)
  const few: unknown[] = [1, "two", null]
  console.log(few)
  let m = new Map<string, unknown>()
  m.set("n", 1)
  m.set("s", "x")
  console.log(m)
}
// expect: 1
// expect: two
// expect: 3.5
// expect: true
// expect: null
// expect: Point { x: 1, y: 2 }
// expect: { a: [ 1, 2 ] }
// expect: 10n
// expect: [ 1, 'two', null ]
// expect: Map(2) { 'n' => 1, 's' => 'x' }
// case: unknown_type_places
// An unknown is held in fields, returned, reassigned and given to generic code.
class Holder {
  value: unknown
  constructor(value: unknown) { this.value = value }
}
function wrap<T>(x: T): unknown {
  return x
}
function id<T>(x: T): T {
  return x
}
function main() {
  const h = new Holder("held")
  if (typeof h.value === "string") console.log(h.value.toUpperCase())
  const w = wrap(20)
  if (typeof w === "number") console.log(w * 2)
  const back = id(w)
  console.log(back)
  let v: unknown = 1
  v = "now a string"
  console.log(v)
  let later: unknown
  later = false
  console.log(later)
  const opt: unknown | null = null
  console.log(opt)
}
// expect: HELD
// expect: 40
// expect: 20
// expect: now a string
// expect: false
// expect: null
// case: unknown_type_defaults
// An optional or defaulted unknown parameter holds null when left out, which '??' replaces.
function shown(x: unknown = 5): unknown {
  return x
}
function maybe(x?: unknown): unknown {
  return x ?? "fallback"
}
function pick(b: boolean): unknown {
  return b ? "text" : 2
}
function main() {
  console.log(shown(), shown("given"), maybe(), maybe(3))
  let xs: unknown[] = []
  xs.push(1.5)
  xs.push("q")
  const o: { v: unknown } = { v: [1] }
  const t: [unknown, i64] = ["t", 1]
  console.log(xs, pick(true), pick(false), o, t)
}
// expect: 5 given fallback 3
// expect: [ 1.5, 'q' ] text 2 { v: [ 1 ] } [ 't', 1 ]
// case: unknown_type_references
function half(u: Ref<unknown>) {
  if (typeof u === "number") console.log(u / 2)
}
function rename(u: Mut<unknown>) {
  if (typeof u === "string") u = "renamed"
}
function main() {
  const a: unknown = 7
  const b: unknown = 2.5
  half(a)
  half(b)
  let s: unknown = "first"
  rename(s)
  console.log(s)
}
// expect: 3.5
// expect: 1.25
// expect: renamed
// case: unknown_type_compare
function main() {
  const values: unknown[] = [2, "b", null, true]
  for (const v of values) {
    if (v === 2) console.log("two")
    if (v === "b") console.log("bee")
    if (v === null) console.log("empty")
    if (v !== true) console.log("not true")
  }
}
// expect: two
// expect: not true
// expect: bee
// expect: not true
// expect: empty
// expect: not true
// case: unknown_type_compare_numbers
// Numbers in an unknown are JavaScript's, equal across the kinds Fish has.
function main() {
  const one: unknown = 1
  const float: unknown = 1.0
  const byte: unknown = 7 as u8
  if (one === 1.0) console.log("1 is 1.0")
  if (float === 1) console.log("1.0 is 1")
  if (byte === 7) console.log("7 as u8 is 7")
  if (one === float) console.log("both one")
  if (one !== "1") console.log("not the string")
}
// expect: 1 is 1.0
// expect: 1.0 is 1
// expect: 7 as u8 is 7
// expect: both one
// expect: not the string
// case: unknown_type_compare_integers
// Integers of different kinds compare exactly, never through an f64.
function main() {
  const a: unknown = 9007199254740992
  const b: unknown = 9007199254740993 as u64
  const neg: unknown = -1
  const byte: unknown = 255 as u8
  console.log(a === b, a === 9007199254740992 as u64, neg === byte, byte === 255)
}
// expect: false true false true
// case: unknown_type_exact_integer
// A type predicate gets a large integer back from an unknown exactly.
function isI64(u: Ref<unknown>): u is i64 {
  return typeof u === "number"
}
function main() {
  const big: unknown = 9007199254740993
  if (isI64(big)) console.log(big)
}
// expect: 9007199254740993
// case: unknown_type_inexact_number_panics
// Reading an inexact integer as 'number' after typeof === "number" panics instead of rounding silently.
function main() {
  const big: unknown = 9007199254740993
  if (typeof big === "number") console.log(big)
}
// panic: the number has no exact 'number'
// case: unknown_type_inferred
function put<T>(xs: Mut<T[]>, x: T) {
  xs.push(x)
}
function main() {
  let xs: unknown[] = []
  put(xs, "s")
  put(xs, 4)
  console.log(xs)
}
// expect: [ 's', 4 ]
// case: unknown_type_optional_field
type Options = { extra?: unknown; size: i64 }
function main() {
  const o: Options = { size: 1 }
  const p: Options = { extra: "more", size: 2 }
  console.log(o.extra ?? "none", p.extra ?? "none")
}
// expect: none more
// case: unknown_type_json
function main() {
  const values: unknown[] = ["s", 1, [true, false], { a: 1 }]
  console.log(JSON.stringify(values))
}
// expect: ["s",1,[true,false],{"a":1}]
// case: unknown_type_comptime
function kind(u: unknown): string {
  if (typeof u === "number") return "number"
  if (typeof u === "string") return "string"
  return "other"
}
function made(): unknown {
  return 5
}
const k = comptime kind(5)
const j = comptime kind("x")
const m = comptime made()
function main() {
  console.log(k, j, m)
}
// expect: number string 5
// case: unknown_type_nothing_stored
function show(u: unknown) {
  if (typeof u === "string") console.log(u)
}
function main() {
  console.log("nothing goes in")
}
// expect: nothing goes in
// case: unknown_type_moves
function main() {
  const a: unknown = "s"
  const b = a
  console.log(a, b)
}
// error: unknown_type_moves.fsh:4:15: error[E0201]: 'a' was moved, so it can't be used here
// case: unknown_type_unnarrowed_property
function main() {
  const u: unknown = "fish"
  console.log(u.length)
}
// error: unknown_type_unnarrowed_property.fsh:3:15: error[E0502]: an 'unknown' could hold anything, so it has no property 'length' until it is narrowed; check what it holds first, with 'typeof', 'instanceof' or a type predicate
// case: unknown_type_unnarrowed_method
function main() {
  const u: unknown = "fish"
  console.log(u.toUpperCase())
}
// error: unknown_type_unnarrowed_method.fsh:3:15: error[E0502]: an 'unknown' could hold anything, so it has no property 'toUpperCase' until it is narrowed
// case: unknown_type_unnarrowed_assign
function main() {
  const u: unknown = 1
  const n: i64 = u
}
// error: unknown_type_unnarrowed_assign.fsh:3:18: error[E0101]: type 'unknown' is not assignable to type 'i64'
// case: unknown_type_unnarrowed_arithmetic
function main() {
  const u: unknown = 1
  console.log(u + 1)
}
// error: unknown_type_unnarrowed_arithmetic.fsh:3:15: error[E0103]: operator '+' cannot be applied to types 'unknown' and 'i64'
// case: unknown_type_as
function main() {
  const u: unknown = 1
  console.log(u as i64)
}
// error: unknown_type_as.fsh:3:15: error[E0111]: 'as' can't narrow 'unknown' to 'i64'
// case: unknown_type_holds_function
function main() {
  const u: unknown = (x: i64) => x
}
// error: unknown_type_holds_function.fsh:2:22: error[E0101]: type '(x: i64) => i64' is not assignable to type 'unknown'
// case: unknown_type_compare_values
@derive(Eq)
class P {
  constructor(public x: i64) {}
}
function main() {
  const values: unknown[] = [new P(1), [1, 2], 3]
  for (const v of values) {
    if (v === new P(1)) console.log("equal point")
    if (v === [1, 2]) console.log("equal array")
    if (v !== 3) console.log("not three")
  }
}
// expect: equal point
// expect: not three
// expect: equal array
// expect: not three
// case: unknown_type_json_bigint
function main() {
  const u: unknown = 10n
  console.log(JSON.stringify(u))
}
// error: unknown_type_json_bigint.fsh:3:30: error[E0509]: this 'unknown' can't be written as JSON, since the program puts a 'bigint' in one, which has no JSON form
// case: unknown_type_json_parse
function main() {
  const u = JSON.parse<unknown>("1")
}
// error: unknown_type_json_parse.fsh:2:24: error[E0509]: 'JSON.parse' can't read into an 'unknown'
// case: unknown_type_enum_string
// An enum's member in an unknown reads as the string it is, wherever it came from.
enum Level { Low = "low", High = "high" }
const enum Mode { Fast = "fast", Slow = "slow" }
function kept(v: unknown): string {
  if (typeof v === "string") return `${v} ${v.length} ${v.toUpperCase()}`
  return typeof v
}
function lent(v: Ref<unknown>): string {
  if (typeof v === "string") return "lent " + v
  return typeof v
}
function boxed<T>(v: T): string {
  return kept(v)
}
class Alarm {
  constructor(public level: Level) {}
}
function main() {
  const level: Level = Level.High
  const levels: Level[] = [Level.High, Level.Low]
  const alarm = new Alarm(Level.Low)
  const pair: [Level, Mode] = [Level.High, Mode.Slow]
  const byName = new Map<string, Level>([["a", Level.High]])
  console.log(kept(level), lent(level))
  console.log(kept(levels[1]), lent(levels[0]))
  console.log(kept(alarm.level), lent(alarm.level))
  console.log(kept(pair[1]), lent(pair[0]))
  const found = byName.get("a")
  if (found !== undefined) console.log(kept(found), lent(found))
  console.log(boxed(level), levels.map((l) => lent(l)).join())
  const held: unknown[] = [Level.Low, Mode.Fast]
  for (const h of held) console.log(lent(h), typeof h)
  console.log(held, JSON.stringify(held))
}
// expect: high 4 HIGH lent high
// expect: low 3 LOW lent high
// expect: low 3 LOW lent low
// expect: slow 4 SLOW lent high
// expect: high 4 HIGH lent high
// expect: high 4 HIGH lent high,lent low
// expect: lent low string
// expect: lent fast string
// expect: [ 'low', 'fast' ] ["low","fast"]
// case: unknown_type_enum_number
// A number enum's member reads as an f64, as any other number does, and equals one of any kind.
enum Code { Ok = 0, Lost = -3, Teapot = 418 }
function next(v: unknown): string {
  if (typeof v === "number") return `${v} ${v + 0.5}`
  return typeof v
}
function lent(v: Ref<unknown>): string {
  if (typeof v === "number") return `lent ${v}`
  return typeof v
}
function same(v: Ref<unknown>, f: f64, u: u8): string {
  return `${v === 418} ${v === f} ${v === u} ${v === Code.Teapot} ${v === "418"}`
}
function main() {
  const codes: Code[] = [Code.Ok, Code.Lost, Code.Teapot]
  for (const c of codes) console.log(next(c), lent(c), same(c, 418.0, 0))
  console.log(lent(codes[2]))
}
// expect: 0 0.5 lent 0 false false true false false
// expect: -3 -2.5 lent -3 false false false false false
// expect: 418 418.5 lent 418 true true false true false
// expect: lent 418
// case: unknown_type_enum_predicate
// A predicate naming the plain type holds for an enum's member too.
enum Level { Low = "low", High = "high" }
enum Code { Ok = 1, Lost = 2 }
function isText(v: Ref<unknown>): v is string {
  return typeof v === "string"
}
function isCode(v: Ref<unknown>): v is Code {
  return typeof v === "number"
}
function isPlain(v: Ref<unknown>): v is string | number {
  return typeof v === "string" || typeof v === "number"
}
function text(v: unknown): string {
  return isText(v) ? "text " + v : "other"
}
function code(v: unknown): string {
  if (isCode(v)) return v === Code.Lost ? "lost" : "ok"
  return "other"
}
function plain(v: unknown): string {
  if (!isPlain(v)) return "other"
  return typeof v === "string" ? "text " + v : `number ${v + 0.5}`
}
function main() {
  console.log(text(Level.High), text(Code.Lost))
  console.log(code(Level.High), code(Code.Lost), code(Code.Ok))
  console.log(plain(Level.Low), plain(Code.Lost))
}
// expect: text high other
// expect: other lost ok
// expect: text low number 2.5
// case: unknown_type_numbers_while_compiling
function same(a: unknown, b: unknown): boolean {
  return a === b
}
function two(v: Ref<unknown>): boolean {
  return v === 2
}
function differ(a: unknown, b: f64): boolean {
  return b !== a
}
function inside(a: unknown, b: unknown): boolean {
  const x: { v: unknown; all: unknown[] } = { v: 1, all: [a, 1] }
  const y: { v: unknown; all: unknown[] } = { v: 1.0, all: [b, 1.0] }
  return x === y
}
function kinds(a: i64 | f64, b: i64 | f64): boolean {
  return a === b
}
function answers(): string {
  const nan: f64 = 0.0 / 0.0
  const wide: u64 = 18446744073709551615
  const least: i64 = -1
  const big: i128 = 2
  const small: u8 = 2
  return `${same(2, 2.0)} ${same(2.5, 2)} ${two(2.0)} ${two(3.0)} ${differ(2, 2.0)}\n${same(small, 2)} ${same(big, 2.0)} ${same(wide, least)} ${same(2n, 2)} ${same("2", 2)}\n${same(nan, nan)} ${same(0, -0.0)} ${same(9007199254740993, 9007199254740992)}\n${inside(2, 2.0)} ${inside(2, 3)} ${inside("a", "a")} ${kinds(2, 2)}`
}
const made = comptime answers()
function main() {
  console.log(answers())
  console.log(answers() === made)
}
// expect: true false true false false
// expect: true true false false false
// expect: false true false
// expect: true false true true
// expect: true
// case: unknown_type_narrowed_integer_while_compiling
function half(v: unknown): string {
  if (typeof v !== "number") return "no"
  return `${v === 2} ${v / 4}`
}
const made = comptime half(2)
function main() {
  console.log(half(2), half(3.0), made)
}
// expect: true 0.5 false 0.75 true 0.5
// case: unknown_type_numbers_while_compiling_release
// mode: release
function same(a: unknown, b: unknown): boolean {
  return a === b
}
function two(v: Ref<unknown>): boolean {
  return v === 2
}
function differ(a: unknown, b: f64): boolean {
  return b !== a
}
function inside(a: unknown, b: unknown): boolean {
  const x: { v: unknown; all: unknown[] } = { v: 1, all: [a, 1] }
  const y: { v: unknown; all: unknown[] } = { v: 1.0, all: [b, 1.0] }
  return x === y
}
function kinds(a: i64 | f64, b: i64 | f64): boolean {
  return a === b
}
function answers(): string {
  const nan: f64 = 0.0 / 0.0
  const wide: u64 = 18446744073709551615
  const least: i64 = -1
  const big: i128 = 2
  const small: u8 = 2
  return `${same(2, 2.0)} ${same(2.5, 2)} ${two(2.0)} ${two(3.0)} ${differ(2, 2.0)}\n${same(small, 2)} ${same(big, 2.0)} ${same(wide, least)} ${same(2n, 2)} ${same("2", 2)}\n${same(nan, nan)} ${same(0, -0.0)} ${same(9007199254740993, 9007199254740992)}\n${inside(2, 2.0)} ${inside(2, 3)} ${inside("a", "a")} ${kinds(2, 2)}`
}
const made = comptime answers()
function main() {
  console.log(answers())
  console.log(answers() === made)
}
// expect: true false true false false
// expect: true true false false false
// expect: false true false
// expect: true false true true
// expect: true
// case: unknown_type_narrowed_integer_while_compiling_release
// mode: release
function half(v: unknown): string {
  if (typeof v !== "number") return "no"
  return `${v === 2} ${v / 4}`
}
const made = comptime half(2)
function main() {
  console.log(half(2), half(3.0), made)
}
// expect: true 0.5 false 0.75 true 0.5
// case: unknown_type_numbers_in_parts_while_compiling
@derive(Eq)
enum Shape {
  Dot(unknown),
  Row(i64, unknown),
}
type Tree = { below: Tree | null; v: unknown }
function dots(a: unknown, b: unknown): boolean {
  return Shape.Dot(a) === Shape.Dot(b)
}
function rows(a: unknown, b: unknown): boolean {
  return Shape.Row(1, a) === Shape.Row(1, b)
}
function trees(a: unknown, b: unknown): boolean {
  const x: Tree = { below: { below: null, v: a }, v: 1 }
  const y: Tree = { below: { below: null, v: b }, v: 1.0 }
  return x === y
}
function lists(a: unknown, b: unknown): boolean {
  const x: [i64, ...unknown[]] = [1, a]
  const y: [i64, ...unknown[]] = [1, b]
  return x === y
}
function answers(): string {
  return `${dots(2, 2.0)} ${dots(2, 3.0)} ${rows(2.0, 2)} ${rows(2, "2")} ${trees(2, 2.0)} ${trees(2, 3)} ${lists(2, 2.0)} ${lists(2, 3)}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: true false true false true false true false true
// case: unknown_type_numbers_in_parts_while_compiling_release
// mode: release
@derive(Eq)
enum Shape {
  Dot(unknown),
  Row(i64, unknown),
}
type Tree = { below: Tree | null; v: unknown }
function dots(a: unknown, b: unknown): boolean {
  return Shape.Dot(a) === Shape.Dot(b)
}
function rows(a: unknown, b: unknown): boolean {
  return Shape.Row(1, a) === Shape.Row(1, b)
}
function trees(a: unknown, b: unknown): boolean {
  const x: Tree = { below: { below: null, v: a }, v: 1 }
  const y: Tree = { below: { below: null, v: b }, v: 1.0 }
  return x === y
}
function lists(a: unknown, b: unknown): boolean {
  const x: [i64, ...unknown[]] = [1, a]
  const y: [i64, ...unknown[]] = [1, b]
  return x === y
}
function answers(): string {
  return `${dots(2, 2.0)} ${dots(2, 3.0)} ${rows(2.0, 2)} ${rows(2, "2")} ${trees(2, 2.0)} ${trees(2, 3)} ${lists(2, 2.0)} ${lists(2, 3)}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: true false true false true false true false true

// case: unknown_type_enum_guard
// A guard for an enum takes its members and the plain values equal to them, each read as the member.
enum Level { Low = "low", High = "high" }
enum Code { Ok = 1, Lost = -2 }
enum Only { One = "one" }
enum Mixed { Text = "text", Five = 5 }
function joined(a: string, b: string): string { return a + b }
function isLevel(v: Ref<unknown>): v is Level { return v === "low" || v === "high" }
function isCode(v: Ref<unknown>): v is Code { return v === 1 || v === -2 }
function isOnly(v: Ref<unknown>): v is Only { return v === "one" }
function isMixed(v: Ref<unknown>): v is Mixed { return v === "text" || v === 5 }
function isLetter(v: Ref<unknown>): v is "a" | "b" { return v === "a" || v === "b" }
function isAny(v: Ref<unknown>): v is Level | Code | null { return v === null || isLevel(v) || isCode(v) }
function mustBe(v: Ref<unknown>): asserts v is Level throws Error {
  if (!isLevel(v)) throw new Error("not a level")
}
function level(l: Level): string {
  switch (l) {
    case Level.Low: return "Low"
    case Level.High: return "High"
  }
}
function name(v: Ref<unknown>): string {
  let out: string[] = []
  if (isLevel(v)) out.push(level(v))
  if (isCode(v)) out.push(v === Code.Ok ? "Ok" : "Lost")
  if (isOnly(v)) out.push("Only " + v)
  if (isMixed(v)) out.push(v === Mixed.Text ? "Text" : "Five")
  if (isLetter(v)) out.push(v === "a" ? "first" : "second")
  if (isAny(v)) out.push(v === null ? "null" : typeof v === "string" ? "any " + v : `any ${v}`)
  return out.length === 0 ? "none" : out.join(", ")
}
function kept(v: unknown): Level {
  return isLevel(v) ? v : Level.Low
}
function main() {
  const texts: unknown[] = [joined("lo", "w"), joined("hi", "gh"), "one", "text", "b", "other", Level.High, Only.One]
  for (const t of texts) console.log(name(t))
  const numbers: unknown[] = [1, -2.0, 5 as u8, 2.5, Code.Lost, Mixed.Five, true, null]
  for (const n of numbers) console.log(name(n))
  console.log(level(kept(joined("hi", "gh"))), level(kept("other")))
  const v: unknown = joined("hi", "gh")
  try {
    mustBe(v)
    console.log(level(v))
  } catch (e) {
    console.log(e.message)
  }
}
// expect: Low, any low
// expect: High, any high
// expect: Only one
// expect: Text
// expect: second
// expect: none
// expect: High, any high
// expect: Only one
// expect: Ok, any 1
// expect: Lost, any -2
// expect: Five
// expect: none
// expect: Lost, any -2
// expect: Five
// expect: none
// expect: null
// expect: High Low
// expect: High

// case: unknown_type_enum_guard_beside_string
// Whether any string is put in an unknown elsewhere doesn't change what a guard says.
enum Level { Low = "low", High = "high" }
function isLevel(v: Ref<unknown>): v is Level { return v === Level.Low || v === Level.High }
function show(v: Ref<unknown>): string { return isLevel(v) ? "level " + v : "other" }
function main() {
  console.log(show(Level.High), show("high"), show("x"))
}
// expect: level high level high other

// case: unknown_type_enum_guard_other_enum
// An enum's member equal to another enum's is accepted as its string would be.
enum Level { Low = "low", High = "high" }
enum Heat { Cold = "cold", High = "high" }
function isLevel(v: Ref<unknown>): v is Level { return v === "low" || v === "high" }
function show(v: Ref<unknown>): string { return isLevel(v) ? (v === Level.High ? "High" : "Low") : "other" }
function main() {
  console.log(show(Heat.High), show(Heat.Cold), show(Level.Low))
}
// expect: High other Low

// case: unknown_type_enum_guard_lies
enum Level { Low = "low", High = "high" }
function isLevel(v: Ref<unknown>): v is Level { return typeof v === "string" }
function main() {
  const v: unknown = "medium"
  if (isLevel(v)) console.log(v)
}
// panic: the type predicate 'isLevel' said 'v' is 'Level', but it holds a 'string'

// case: unknown_type_enum_guard_lies_number
enum Code { Ok = 1, Lost = 2 }
function isCode(v: Ref<unknown>): v is Code { return typeof v === "number" }
function main() {
  const v: unknown = 1.5
  if (isCode(v)) console.log(v)
}
// panic: the type predicate 'isCode' said 'v' is 'Code', but it holds a 'number'

// case: unknown_type_enum_guard_narrow_no
// A guard may say no to a member of its type, and the value reads as what was left before it.
enum Level { Low = "low", High = "high" }
function isUrgent(v: Ref<unknown>): v is Level { return v === "high" }
function isPlain(v: Ref<unknown>): v is string | number {
  return typeof v === "string" || typeof v === "number"
}
function byTypeof(v: Ref<unknown>): string {
  if (typeof v === "string" || typeof v === "number") {
    if (isUrgent(v)) return "urgent"
    return typeof v === "string" ? "text " + v : `number ${v}`
  }
  return "neither"
}
function byGuard(v: Ref<unknown>): string {
  if (!isPlain(v)) return "neither"
  if (!isUrgent(v)) return typeof v === "string" ? "text " + v : `number ${v}`
  return "urgent"
}
function main() {
  const values: unknown[] = ["low", "high", "other", 3, Level.Low, null]
  for (const v of values) console.log(byTypeof(v), "|", byGuard(v))
}
// expect: text low | text low
// expect: urgent | urgent
// expect: text other | text other
// expect: number 3 | number 3
// expect: text low | text low
// expect: neither | neither

// case: unknown_type_enum_guard_wrong_no
// A wrong no leaves only the other enum, which the value is none of.
enum Level { Low = "low", High = "high" }
enum Code { Ok = 1, Lost = 2 }
function isEither(v: Ref<unknown>): v is Level | Code { return true }
function isLevel(v: Ref<unknown>): v is Level { return v === "high" }
function main() {
  const v: unknown = "low"
  if (isEither(v) && !isLevel(v)) console.log(v)
}
// panic: the type predicate 'isLevel' said 'v' is not 'Level', but it holds a 'string'

// case: unknown_type_enum_guard_no_leaves_enum
// What a guard for a branded string leaves is checked by its value too.
enum Level { Low = "low", High = "high" }
type Id = string & { readonly __brand: "Id" }
function isLevelOrId(v: Ref<unknown>): v is Level | Id { return typeof v === "string" }
function isId(v: Ref<unknown>): v is Id { return typeof v === "string" && v.length > 5 }
function show(v: Ref<unknown>): void {
  if (isLevelOrId(v)) {
    if (isId(v)) console.log("id")
    else console.log("level", v)
  }
}
function main() {
  show("longer")
  show("high")
  show("zz")
}
// expect: id
// expect: level high
// panic: the type predicate 'isId' said 'v' is not 'string & { __brand: "Id" }', but it holds a 'string'

// case: unknown_type_number_guard_after_enum
// A number enum's member is a number too, so a later check for one leaves it as it was.
enum Level { Low = "low", High = "high" }
enum Code { Ok = 1, Lost = 2 }
function isEither(v: Ref<unknown>): v is Level | Code {
  return v === "low" || v === "high" || v === 1 || v === 2
}
function isPlain(v: Ref<unknown>): v is string | number {
  return typeof v === "string" || typeof v === "number"
}
function show(v: Ref<unknown>): void {
  if (isEither(v) && isPlain(v)) console.log(v, v === Code.Lost)
}
function main() {
  show("high")
  show(1)
  show(Code.Lost)
}
// expect: high false
// expect: 1 false
// expect: 2 true

// case: unknown_type_enum_guard_reads_less
// After the first guard, a wrong yes from the second would read what is left as a Code.
enum Level { Low = "low", High = "high" }
enum Code { Ok = 1, Lost = 2 }
function isNumber(v: Ref<unknown>): v is number { return typeof v === "number" }
function isEither(v: Ref<unknown>): v is Level | Code { return true }
function main() {
  const values: unknown[] = [2, 7]
  for (const v of values) if (isNumber(v) && isEither(v)) console.log(v === Code.Lost)
}
// expect: true
// panic: the type predicate 'isEither' said 'v' is

// case: unknown_type_number_enum_guard_after_typeof
// A number left by an earlier check may equal an enum's member or a literal, whatever kind of
// number it is held as.
enum Code { Below = -1, Ok = 1, Lost = 300 }
type Die = 1 | 2 | 3
function isCode(v: Ref<unknown>): v is Code { return v === -1 || v === 1 || v === 300 }
function isDie(v: Ref<unknown>): v is Die { return v === 1 || v === 2 || v === 3 }
function isNumber(v: Ref<unknown>): v is number { return typeof v === "number" }
function assertDie(v: Ref<unknown>): asserts v is Die throws TypeError {
  if (!isDie(v)) throw new TypeError("not a die")
}
function code(c: Code): string {
  return c === Code.Below ? "below" : c === Code.Ok ? "ok" : "lost"
}
function face(d: Die): string { return d === 1 ? "one" : d === 2 ? "two" : "three" }
type Box = { value: unknown }
function byTypeof(v: Ref<unknown>): string {
  if (typeof v !== "number") return "-"
  if (isCode(v)) return code(v)
  return isDie(v) ? face(v) : `${v}`
}
function byGuard(v: Ref<unknown>): string { return isNumber(v) && isCode(v) ? code(v) : "-" }
function among(v: Ref<unknown>): string {
  if (typeof v === "string" || typeof v === "number") return isDie(v) ? face(v) : "no die"
  return "-"
}
function ofField(b: Ref<Box>): string {
  return typeof b.value === "number" && isDie(b.value) ? face(b.value) : "-"
}
function asserted(v: Ref<unknown>): string {
  try {
    if (typeof v === "number") {
      assertDie(v)
      return face(v)
    }
  } catch (e) {
    return "threw"
  }
  return "-"
}
function main() {
  const values: unknown[] = [-1, 1, 300, 2.0, 2.5, 7, "1", null, Code.Ok, 3 as u8, 300 as i16, 1 as i32, 2 as f32]
  for (const v of values) {
    const box: Box = { value: v.clone() }
    console.log(byTypeof(v), byGuard(v), among(v), ofField(box), asserted(v))
  }
}
// expect: below below no die - threw
// expect: ok ok one one one
// expect: lost lost no die - threw
// expect: two - two two two
// expect: 2.5 - no die - threw
// expect: 7 - no die - threw
// expect: - - no die - -
// expect: - - - - -
// expect: ok ok one one one
// expect: three - three three three
// expect: lost lost no die - threw
// expect: ok ok one one one
// expect: two - two two two

// case: unknown_type_number_enum_guard_after_typeof_lies
// A wrong yes still panics for a number that is no member, even one between two members.
enum Code { Ok = 1, Lost = 2 }
function isCode(v: Ref<unknown>): v is Code { return typeof v === "number" }
function main() {
  const values: unknown[] = [2, 1.5]
  for (const v of values) if (typeof v === "number" && isCode(v)) console.log(v === Code.Lost)
}
// expect: true
// panic: the type predicate 'isCode' said 'v' is 'Code', but it holds a 'number'

// case: unknown_type_overlapping_enum_guards
// Members of two enums with one value are each read as the enum asked about last.
enum Level { Low = "low", High = "high" }
enum Heat { Hot = "high", Up = "up" }
function isLevel(v: Ref<unknown>): v is Level { return v === "low" || v === "high" }
function isHeat(v: Ref<unknown>): v is Heat { return v === "high" || v === "up" }
function heat(h: Heat): string { return h === Heat.Hot ? "hot" : "up" }
function level(l: Level): string { return l === Level.High ? "high" : "low" }
function show(v: Ref<unknown>): string {
  if (isLevel(v)) return isHeat(v) ? heat(v) : level(v)
  return "neither"
}
function main() {
  const values: unknown[] = ["low", "high", "up", Level.High, Heat.Hot, 3]
  for (const v of values) console.log(show(v))
}
// expect: low
// expect: hot
// expect: neither
// expect: hot
// expect: hot
// expect: neither

// case: number_enum_guard_on_a_number
// A plain number a guard says is a member stays a number.
enum Code { Ok = 1, Lost = 2 }
function isCode(v: Ref<unknown>): v is Code { return v === 1 || v === 2 }
function main() {
  const values = [1.0, 1.5, 2.0]
  for (const v of values) console.log(isCode(v) ? `code ${v}` : `number ${v}`)
  const lost: number = 2
  if (isCode(lost)) console.log(lost + 1)
}
// expect: code 1
// expect: number 1.5
// expect: code 2
// expect: 3

// case: unknown_type_guards_with_unions
// What two guards agree on is read as either's type, whichever the code that uses it takes.
enum Level { Low = "low", High = "high" }
enum Heat { Hot = "high", Up = "up" }
enum Code { Ok = 1, Lost = 2 }
type Port = number & { readonly __brand: "Port" }
function isLevel(v: Ref<unknown>): v is Level { return v === "low" || v === "high" }
function isHeat(v: Ref<unknown>): v is Heat { return v === "high" || v === "up" }
function isCode(v: Ref<unknown>): v is Code { return v === 1 || v === 2 }
function isPortOrCode(v: Ref<unknown>): v is Port | Code { return typeof v === "number" }
function isTextOrNull(v: Ref<unknown>): v is string | null { return v === null || typeof v === "string" }
function isLevelOrNull(v: Ref<unknown>): v is Level | null { return v === null || isLevel(v) }
function code(c: Code): string { return c === Code.Lost ? "lost" : "ok" }
function level(l: Ref<Level | null>): string {
  return l === null ? "null" : l === Level.High ? "high" : "low"
}
function heat(h: Heat): string { return h === Heat.Hot ? "hot" : "up" }
function text(s: string): string { return s.toUpperCase() }
type Reply = { code: unknown }
function ofField(r: Ref<Reply>): string {
  if (isPortOrCode(r.code)) return isCode(r.code) ? code(r.code) : "port"
  return "-"
}
function ofUnion(v: Ref<unknown>): string {
  if (isTextOrNull(v)) return isLevelOrNull(v) ? level(v) : "other"
  return "-"
}
function ofString(v: Ref<unknown>): string {
  if (typeof v === "string" && isLevel(v)) return `${level(v)} ${v.length} ${text(v)}`
  return "-"
}
function ofBoth(v: Ref<unknown>): string {
  return isLevel(v) && isHeat(v) ? `${level(v)} ${heat(v)}` : "-"
}
function main() {
  const values: unknown[] = ["low", "high", "up", null, 1, 2, 8080, Level.High, Heat.Hot, Code.Lost, 443 as Port]
  for (const v of values) {
    const reply: Reply = { code: v.clone() }
    console.log(ofField(reply), "|", ofUnion(v), "|", ofString(v), "|", ofBoth(v))
  }
}
// expect: - | low | low 3 LOW | -
// expect: - | high | high 4 HIGH | high hot
// expect: - | other | - | -
// expect: - | null | - | -
// expect: ok | - | - | -
// expect: lost | - | - | -
// expect: port | - | - | -
// expect: - | high | high 4 HIGH | high hot
// expect: - | high | high 4 HIGH | high hot
// expect: lost | - | - | -
// expect: port | - | - | -

// case: unknown_type_branded_number_guards_after_number
// A number a guard says is a branded one, or an enum's member, or null, is still a number.
enum Code { Ok = 1, Lost = 2 }
type Port = number & { readonly __brand: "Port" }
function isPort(v: Ref<unknown>): v is Port { return typeof v === "number" && v > 1 }
function isPortOrCode(v: Ref<unknown>): v is Port | Code { return typeof v === "number" }
function isPortOrNull(v: Ref<unknown>): v is Port | null { return v === null || typeof v === "number" }
function isCode(v: Ref<unknown>): v is Code { return v === 1 || v === 2 }
function port(p: Port): string { return `port ${p}` }
function twice(n: number): number { return n * 2 }
function either(v: Ref<Port | null>): string { return v === null ? "null" : `port ${v}` }
function main() {
  const values: unknown[] = [1, 2.5, Code.Lost, 443 as Port, 2 as u8, null]
  for (const v of values) {
    if (typeof v === "number" && isPort(v)) console.log(port(v), twice(v))
    if (typeof v === "number" && isPortOrCode(v)) console.log(twice(v))
    if (typeof v === "number" && isPortOrNull(v)) console.log(either(v))
    if (isCode(v) && isPortOrNull(v)) console.log("code", either(v))
  }
}
// expect: 2
// expect: port 1
// expect: code port 1
// expect: port 2.5 5
// expect: 5
// expect: port 2.5
// expect: port 2 4
// expect: 4
// expect: port 2
// expect: code port 2
// expect: port 443 886
// expect: 886
// expect: port 443
// expect: port 2 4
// expect: 4
// expect: port 2
// expect: code port 2

// case: unknown_type_string_enum_guard_after_typeof_lies
// A string a guard wrongly says is a member is caught where it is used as one.
enum Level { Low = "low", High = "high" }
function isLevel(v: Ref<unknown>): v is Level { return typeof v === "string" }
function length(v: Ref<unknown>): usize { return typeof v === "string" && isLevel(v) ? v.length : 0 }
function level(l: Level): string { return l === Level.High ? "high" : "low" }
function name(v: Ref<unknown>): string { return typeof v === "string" && isLevel(v) ? level(v) : "-" }
function main() {
  console.log(length("other"), name("high"))
  console.log(name("other"))
}
// expect: 5 high
// panic: the type predicate 'isLevel' said 'v' is 'Level', but it holds a 'string'

// case: unknown_type_guard_forgotten_on_assignment
// Another value assigned to the variable is read as neither guard's type.
enum Level { Low = "low", High = "high" }
function isLevel(v: Ref<unknown>): v is Level { return v === "low" || v === "high" }
function level(l: Level): string { return l === Level.High ? "high" : "low" }
function main() {
  let v: unknown = "low"
  if (typeof v === "string" && isLevel(v)) {
    console.log(level(v))
    v = "other"
    console.log(level(v))
  }
}
// error: is not assignable to parameter of type 'Level'

// case: unknown_type_change_string
// A string added to or lent out of an unknown is the one it holds from then on, though nothing but
// an enum's member was ever put in one.
enum S { Lo = "lo", Hi = "hi" }
class Label {
  v: unknown
  constructor(v: unknown) { this.v = v }
  grow(this: Mut<this>): void { if (typeof this.v === "string") this.v += "!" }
}
function add(s: Mut<string>): void { s += "xx" }
function through(v: Mut<unknown>): void {
  if (typeof v === "string") {
    add(v)
    v += "y"
  }
}
function given<T>(x: T): unknown {
  let u: unknown = x
  if (typeof u === "string") u += "?"
  return u
}
async function paused(): Promise<unknown> {
  let u: unknown = S.Lo
  if (typeof u === "string") {
    await sleep(1)
    u += "w".repeat(20)
    await sleep(1)
    u += "."
  }
  return u
}
async function main(): Promise<void> {
  let z: unknown = S.Lo
  if (typeof z === "string") {
    const old = z
    z += "q"
    add(z)
    z += z
    console.log(old, z)
  }
  console.log(z, z === "loqxxloqxx")
  let label = new Label(S.Hi)
  label.grow()
  if (typeof label.v === "string") {
    label.v += "z"
    add(label.v)
    console.log(label.v.toUpperCase())
  }
  console.log(label.v)
  let u: unknown = S.Lo
  through(u)
  console.log(u)
  const kept = new Lock<unknown>(S.Hi)
  kept.update((v) => { if (typeof v === "string") v += "k" })
  kept.update((v) => { console.log(v) })
  const block = new Rc({ lock: new Lock<unknown>(S.Lo) })
  block.lock.update((v) => { if (typeof v === "string") v += "r" })
  block.lock.update((v) => { console.log(v) })
  const both = shared({ lock: new Lock<unknown>(S.Lo) })
  both.lock.update((v) => { if (typeof v === "string") v += "s" })
  both.lock.update((v) => { console.log(v) })
  const last = await paused()
  console.log(given(S.Hi), last)
}
// expect: lo loqxxloqxx
// expect: loqxxloqxx true
// expect: HI!ZXX
// expect: hi!zxx
// expect: loxxy
// expect: hik
// expect: lor
// expect: los
// expect: hi? lowwwwwwwwwwwwwwwwwwww.

// case: unknown_type_change_number
// A number in an unknown is changed as JavaScript's number, whichever kind it was put there as.
enum N { One = 1, Neg = -3 }
type Box = { v: unknown }
function inc(n: Mut<f64>): void { n += 1 }
function show(n: Ref<f64>): void { console.log("show", n) }
function field(b: Mut<Box>): void { if (typeof b.v === "number") b.v *= 2 }
function given<T>(x: T): unknown {
  let u: unknown = x
  if (typeof u === "number") u += 0.5
  return u
}
async function half(): Promise<f64> {
  await sleep(1)
  return 2.5
}
async function paused(): Promise<unknown> {
  let u: unknown = 3
  if (typeof u === "number") {
    u += await half()
    await sleep(1)
    u++
  }
  return u
}
async function main(): Promise<void> {
  let n: unknown = -3
  if (typeof n === "number") {
    n += 1
    console.log(n)
  }
  let u: unknown = 7
  if (typeof u === "number") {
    const first = u++
    const second = ++u
    console.log(first, second, u--, --u)
  }
  let z: unknown = N.One
  if (typeof z === "number") {
    z **= 2
    z -= 5
    z /= 2
    z *= 7
    z %= 4
  }
  console.log(n, u, z)
  let lent: unknown = 7
  if (typeof lent === "number") {
    show(lent)
    inc(lent)
    show(lent)
    const bump = (): void => { let q: unknown = 2; if (typeof q === "number") { inc(q); q++; console.log(q) } }
    bump()
  }
  let box: Box = { v: 21 }
  field(box)
  if (typeof box.v === "number") {
    show(box.v)
    box.v++
    inc(box.v)
    console.log(box.v + 0)
  }
  console.log(lent, box)
  let small: unknown = 5 as i32
  let single: unknown = 1.5 as f32
  let wide: unknown = 9007199254740992
  if (typeof small === "number") small += 1
  if (typeof single === "number") --single
  if (typeof wide === "number") show(wide)
  console.log(small, single, wide)
  let swapped: unknown = 4
  if (typeof swapped === "number") [swapped] = ["text"]
  const last = await paused()
  console.log(swapped, given(3), given(N.Neg), last)
}
// expect: -2
// expect: 7 9 9 7
// expect: -2 7 -2
// expect: show 7
// expect: show 8
// expect: 4
// expect: show 42
// expect: 44
// expect: 8 { v: 44 }
// expect: show 9007199254740992
// expect: 6 0.5 9007199254740992
// expect: text 3.5 -2.5 6.5

// case: unknown_type_change_predicate
// What a predicate or an assertion finds in an unknown is changed where it is, as after a typeof.
enum Level { Lo = "lo", Hi = "hi" }
class Base {
  n: i64 = 1
  bump(this: Mut<this>): void { this.n += 1 }
}
class Sub extends Base {
  extra: string = "e"
}
function isText(v: Ref<unknown>): v is string { return typeof v === "string" }
function isWhole(v: Ref<unknown>): v is i64 { return typeof v === "number" }
function isBase(v: Ref<unknown>): v is Base { return v instanceof Base }
function mustBeText(v: Ref<unknown>): asserts v is string throws Error {
  if (typeof v !== "string") throw new Error("not text")
}
function add(s: Mut<string>): void { s += "x" }
function inc(n: Mut<i64>): void { n += 1 }
function change(b: Mut<Base>): void { b.n += 10 }
function through(v: Mut<unknown>): void {
  if (isText(v)) {
    add(v)
    v += "w"
  }
  if (isWhole(v)) {
    inc(v)
    v++
  }
  if (isBase(v)) {
    change(v)
    v.bump()
  }
  if (v instanceof Base) change(v)
}
function main() {
  let text: unknown = Level.Hi
  let whole: unknown = 5
  let sub: unknown = new Sub()
  through(text)
  through(whole)
  through(sub)
  console.log(text, whole, sub)
  if (isWhole(whole)) {
    whole += 1
    inc(whole)
  }
  let holder = { v: Level.Lo as unknown }
  if (isText(holder.v)) {
    holder.v += "k"
    add(holder.v)
  }
  console.log(whole, holder)
  let sure: unknown = Level.Hi
  try {
    mustBeText(sure)
    sure += "z"
    add(sure)
  } catch (e) {
    console.log(e.message)
  }
  console.log(sure)
}
// expect: hixw 7 Sub { n: 22, extra: 'e' }
// expect: 9 { v: 'lokx' }
// expect: hizx

// case: unknown_type_lend_several
// An enum isn't laid out in an unknown as it is alone, so it can't be lent out of one to be changed.
enum Level { Lo = "lo", Hi = "hi" }
function isLevel(v: Ref<unknown>): v is Level { return v === "lo" || v === "hi" }
function set(l: Mut<Level>): void { l = Level.Lo }
function change(v: Mut<unknown>): void { if (isLevel(v)) set(v) }
function main() {
  let u: unknown = Level.Hi
  change(u)
}
// error: 5:62: error[E0101]: an 'unknown' holds each of 'Level' in its own way, so it can't be lent mutably as 'Level'

// case: unknown_type_lent_across_waits
// mode: release
// A number read out of an unknown is lent as a converted copy, which an async function or a
// generator keeps for as long as what it was lent to runs, stopped or not.
enum S { Lo = "lo", Hi = "hi" }
type Deep = { a: { v: unknown } }
class Holder { v: unknown = 2.5 }
async function plus(n: Ref<f64>): Promise<f64> { await sleep(1); return n + 1 }
async function text(s: Ref<string>): Promise<string> { await sleep(1); return s + "1" }
async function add(n: Mut<f64>): Promise<void> { await sleep(1); n += 1 }
async function sum(a: Ref<f64>, b: Ref<f64>, m: Mut<f64>): Promise<f64> {
  await sleep(1)
  m += a
  await sleep(1)
  return a * b + m
}
async function through(v: Ref<unknown>): Promise<void> {
  if (typeof v === "number") {
    const first = await plus(v)
    await sleep(1)
    const second = await plus(v)
    console.log("through", first, second)
  }
  if (typeof v === "string") console.log("through", await text(v))
}
function* twice(n: Ref<f64>): Generator<f64> { yield n; yield n + 1 }
function* outer(v: Ref<unknown>): Generator<f64> {
  if (typeof v === "number") {
    yield* twice(v)
    for (const x of twice(v)) yield x * 10
  }
}
async function* slow(n: Ref<f64>): AsyncGenerator<f64> { yield n; await sleep(1); yield n + 1 }
async function main(): Promise<void> {
  const half: unknown = 2.5
  const four: unknown = 4
  const hi: unknown = S.Hi
  if (typeof half === "number") console.log(await plus(half))
  if (typeof four === "number") console.log(await plus(four))
  if (typeof half === "number" && typeof four === "number") {
    console.log(await Promise.all([plus(four), plus(half)]))
    let m: unknown = 7
    if (typeof m === "number") console.log(await sum(four, half, m))
    for await (const x of slow(four)) {
      await sleep(1)
      console.log("slow", x)
    }
  }
  if (typeof hi === "string") console.log(await text(hi))
  await through(four)
  await through(half)
  await through(hi)
  const holder = new Holder()
  if (typeof holder.v === "number") console.log("field", await plus(holder.v))
  let deep: Deep = { a: { v: 4 } }
  if (typeof deep.a.v === "number") {
    await add(deep.a.v)
    console.log("field", await plus(deep.a.v), deep.a.v)
  }
  let count: unknown = 0
  while (typeof count === "number" && count < 2) {
    const next = await plus(count)
    count = next
  }
  console.log(count)
  for (const x of outer(four)) console.log("outer", x)
}
// expect: 3.5
// expect: 5
// expect: [ 5, 3.5 ]
// expect: 21
// expect: slow 4
// expect: slow 5
// expect: hi1
// expect: through 5 5
// expect: through 3.5 3.5
// expect: through hi1
// expect: field 3.5
// expect: field 6 5
// expect: 2
// expect: outer 4
// expect: outer 5
// expect: outer 40
// expect: outer 50

// case: unknown_type_lent_kept
// mode: release
// A reference to what an unknown holds, kept in a variable or an object, or given back by a
// function, still reads it after other calls.
enum S { Lo = "lo", Hi = "hi" }
function pick(v: Ref<unknown>): Ref<string> { if (typeof v === "string") { return v } return pick(v) }
function noise(n: i64): i64 { const a: i64[] = [n, n + 1, n + 2]; return (a.length as i64) + n }
function main(): void {
  const hi: unknown = S.Hi
  const given = pick(hi)
  console.log(["a"].join(), given + "1")
  const four: unknown = 4
  if (typeof four === "number") {
    const kept: Ref<f64> = four
    const held: { n: Ref<f64> } = { n: four }
    const read = (): f64 => kept + 2
    console.log(noise(3), kept + 1, held.n + 1, read())
  }
  let each: unknown = 1
  for (let i = 0; i < 2; i++) {
    each = i
    if (typeof each === "number") {
      const now: Ref<f64> = each
      console.log(now + 0.5)
    }
  }
}
// expect: a hi1
// expect: 6 5 5 6
// expect: 0.5
// expect: 1.5

// case: unknown_type_return_number
// An unknown may hold a number as another kind than the one it is read as, so a reference to it
// refers to a copy.
function pick(v: Ref<unknown>): Ref<f64> { if (typeof v === "number") return v; return pick(v) }
function main() {
  const u: unknown = 7
  console.log(pick(u))
}
// error: 3:78: error[E0204]: can't return a reference to a temporary or a copy, which is gone once the function returns; return an owned value instead

// case: unknown_type_number_kept_across_wait
async function main(): Promise<void> {
  const u: unknown = 7
  if (typeof u === "number") {
    const r: Ref<f64> = u
    await sleep(1)
    console.log(r)
  }
}
// error: 4:25: error[E0204]: a reference to the copy this converts to the type borrowed is used after the 'await' below

// case: unknown_type_change_several
// A value a predicate found to be one of several is changed once a check says which.
class A {
  n: i64 = 1
  up(this: Mut<this>): void { this.n++ }
}
class B { s: string = "b" }
class C { m: i64 = 2 }
function isAB(v: Ref<unknown>): v is A | B { return v instanceof A || v instanceof B }
function isText(v: Ref<unknown>): v is string | A[] { return typeof v === "string" || Array.isArray(v) }
function isHeld(v: Ref<A | B | C>): v is A | B { return v instanceof A || v instanceof B }
function change(v: Mut<unknown>): void {
  if (isAB(v) && v instanceof A) {
    v.n += 5
    v.up()
  }
  if (isText(v)) {
    if (typeof v === "string") v += "!"
    else v.push(new A())
  }
}
function changeField<L extends Lifetime>(h: { m: Mut<unknown, L> }): void {
  if (isAB(h.m) && h.m instanceof B) h.m.s += "f"
}
function declared(v: Mut<A | B | C>): void { if (isHeld(v) && v instanceof A) v.n += 5 }
function main() {
  let a: unknown = new A()
  change(a)
  let b: unknown = new B()
  changeField({ m: b })
  let text: unknown = "t"
  change(text)
  let list: unknown = [new A()]
  change(list)
  let one: A | B | C = new A()
  declared(one)
  console.log(a, b, text, list, one)
}
// expect: A { n: 7 } B { s: 'bf' } t! [ A { n: 1 }, A { n: 1 } ] A { n: 6 }

// case: unknown_type_lent_only_floats
// mode: release
// Where a program puts no number but floats in an unknown, one read out of it through a reference
// needs no copy, and is lent across a wait from where it is held.
async function plus(n: Ref<f64>): Promise<f64> { await sleep(1); return n + 1 }
function* twice(n: Ref<f64>): Generator<f64> { yield n; yield n + 1 }
function* outer(v: Ref<unknown>): Generator<f64> { if (typeof v === "number") yield* twice(v) }
async function through(x: Ref<unknown>, y: Mut<unknown>): Promise<void> {
  if (typeof x === "number" && typeof y === "number") {
    console.log("param", await Promise.all([plus(x), plus(y)]))
    for (const z of twice(y)) {
      await sleep(1)
      console.log("param", z)
    }
  }
}
async function main(): Promise<void> {
  const xs: unknown[] = [2.5, 3.5]
  for (const x of xs) {
    if (typeof x === "number") {
      console.log("loop", await plus(x))
      for (const y of twice(x)) console.log("loop", y)
    }
  }
  const m = new Map<string, unknown>([["a", 4.5]])
  for (const [k, v] of m) if (typeof v === "number") console.log(k, await plus(v))
  const found = m.get("a")
  if (typeof found === "number") console.log("get", await plus(found))
  let last: unknown = 6.5
  await through(xs[0], last)
  for (const x of outer(last)) console.log("outer", x)
}
// expect: loop 3.5
// expect: loop 2.5
// expect: loop 3.5
// expect: loop 4.5
// expect: loop 3.5
// expect: loop 4.5
// expect: a 5.5
// expect: get 5.5
// expect: param [ 3.5, 7.5 ]
// expect: param 6.5
// expect: param 7.5
// expect: outer 6.5
// expect: outer 7.5

// case: unknown_type_lent_loop_mixed
// mode: release
// A loop's variable that may hold either kind of number is lent as a copy that the wait keeps.
async function plus(n: Ref<f64>): Promise<f64> { await sleep(1); return n + 1 }
async function main(): Promise<void> {
  const xs: unknown[] = [4, 3.5]
  for (const x of xs) if (typeof x === "number") console.log(await plus(x))
  const m = new Map<string, unknown>([["a", 7]])
  for (const [k, v] of m) if (typeof v === "number") console.log(k, await plus(v))
}
// expect: 5
// expect: 4.5
// expect: a 8

// case: unknown_type_add_through
function add(v: Mut<unknown>): void { if (typeof v === "number") v += 1 }
function main() {
  let u: unknown = 2.5
  add(u)
}
// error: 1:66: error[E0206]: can't change 'v' in place here, since an 'unknown' may hold a number as another kind than the one it is read as; assign it a new value instead, as in 'v = v + 1'

// case: unknown_type_assign_through
function add(v: Mut<unknown>): void { if (typeof v === "number") v = v + 1 }
function main() {
  let u: unknown = 2.5
  add(u)
  console.log(u)
}
// expect: 3.5

// case: unknown_type_lent_wrapped
// mode: release
// A `!` or an `as` that changes nothing lends the same kept copy as the name it wraps.
async function plus(n: Ref<f64>): Promise<f64> { await sleep(1); return n + 1 }
function* twice(n: Ref<f64>): Generator<f64> { yield n; yield n + 1 }
async function through(x: Ref<unknown>): Promise<void> {
  if (typeof x === "number") {
    console.log(await plus(x!), await plus(x as f64))
    for (const y of twice(x!)) {
      await sleep(1)
      console.log(y)
    }
  }
}
async function main(): Promise<void> {
  const u: unknown = 4
  await through(u)
  const w: unknown = 2.5
  await through(w)
  if (typeof u === "number") console.log(await plus(u!))
}
// expect: 5 5
// expect: 4
// expect: 5
// expect: 3.5 3.5
// expect: 2.5
// expect: 3.5
// expect: 5

// case: unknown_type_number_lent_as_union
type Part = { v: number | string }
class Kept {
  constructor(public v: number | null) {}
}
function read(n: Ref<number | string>): string {
  return typeof n === "number" ? `num ${n / 2}` : `str ${n}`
}
function wide(v: Ref<number | string | boolean>): string {
  return typeof v === "boolean" ? "bool" : read(v)
}
function lent(v: Ref<unknown>): string {
  if (typeof v === "number" || typeof v === "string") return read(v)
  return "-"
}
function lentTwice(v: Ref<unknown>): string {
  if (typeof v === "number" || typeof v === "string" || typeof v === "boolean") return wide(v)
  return "-"
}
function given(v: unknown): number | string {
  if (typeof v === "number" || typeof v === "string") return v
  return "none"
}
function field(v: unknown): string {
  if (typeof v !== "number" && typeof v !== "string") return "-"
  const p: Part = { v }
  return read(p.v)
}
function listed(v: unknown): string {
  if (typeof v !== "number" && typeof v !== "string") return "-"
  const xs: (number | string)[] = [v]
  return read(xs[0])
}
function kept(v: unknown): boolean {
  if (typeof v !== "number") return false
  return new Kept(v).v === 2
}
function bound(v: Ref<unknown>): string {
  if (typeof v !== "number" && typeof v !== "string") return "-"
  const w: Ref<number | string> = v
  return read(w)
}
function answers(): string {
  const small: u8 = 6
  return `${lent(2)} ${lent("a")} ${lent(1.5)} ${lent(small)}; ${lentTwice(2)} ${lentTwice(true)}; ${read(given(2))}; ${field(2)}; ${listed(2)}; ${kept(2)}; ${bound(2)}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: num 1 str a num 0.75 num 3; num 1 bool; num 1; num 1; num 1; true; num 1 true

// case: unknown_type_number_lent_as_union_release
// mode: release
type Part = { v: number | string }
class Kept {
  constructor(public v: number | null) {}
}
function read(n: Ref<number | string>): string {
  return typeof n === "number" ? `num ${n / 2}` : `str ${n}`
}
function wide(v: Ref<number | string | boolean>): string {
  return typeof v === "boolean" ? "bool" : read(v)
}
function lent(v: Ref<unknown>): string {
  if (typeof v === "number" || typeof v === "string") return read(v)
  return "-"
}
function lentTwice(v: Ref<unknown>): string {
  if (typeof v === "number" || typeof v === "string" || typeof v === "boolean") return wide(v)
  return "-"
}
function given(v: unknown): number | string {
  if (typeof v === "number" || typeof v === "string") return v
  return "none"
}
function field(v: unknown): string {
  if (typeof v !== "number" && typeof v !== "string") return "-"
  const p: Part = { v }
  return read(p.v)
}
function listed(v: unknown): string {
  if (typeof v !== "number" && typeof v !== "string") return "-"
  const xs: (number | string)[] = [v]
  return read(xs[0])
}
function kept(v: unknown): boolean {
  if (typeof v !== "number") return false
  return new Kept(v).v === 2
}
function bound(v: Ref<unknown>): string {
  if (typeof v !== "number" && typeof v !== "string") return "-"
  const w: Ref<number | string> = v
  return read(w)
}
function answers(): string {
  const small: u8 = 6
  return `${lent(2)} ${lent("a")} ${lent(1.5)} ${lent(small)}; ${lentTwice(2)} ${lentTwice(true)}; ${read(given(2))}; ${field(2)}; ${listed(2)}; ${kept(2)}; ${bound(2)}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: num 1 str a num 0.75 num 3; num 1 bool; num 1; num 1; num 1; true; num 1 true
