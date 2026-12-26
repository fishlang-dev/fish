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
// typeof "number" reads any number as an f64, rounding a large integer as TypeScript does; a
// type predicate gets the integer back exactly.
function isI64(u: Ref<unknown>): u is i64 {
  return typeof u === "number"
}
function main() {
  const big: unknown = 9007199254740993
  if (typeof big === "number") console.log(big)
  if (isI64(big)) console.log(big)
}
// expect: 9007199254740992
// expect: 9007199254740993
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
