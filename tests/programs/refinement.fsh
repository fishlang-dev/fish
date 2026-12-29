// case: refinement_basic
type Age = i64 & Range<0, 150>
type Name = string & MinLength<1> & MaxLength<8>

function older(a: Age): Age {
  return (a + 1) as Age
}

function main() {
  const a: Age = 30
  const n: Name = "ann"
  const b = older(a)
  const raw: i64 = b
  console.log(a, b, raw + 1, n, n.length, n.toUpperCase())
  const typed = "bob" as Name
  const f: f64 & Range<-1, 1> = 0.5
  console.log(typed, f)
}
// expect: 30 31 32 ann 3 ANN
// expect: bob 0.5

// case: refinement_as_checks
type Percent = u8 & Range<0, 100>

function percent(n: i64): Percent {
  return n as Percent
}

function main() {
  console.log(percent(42))
  console.log(percent(101))
}
// expect: 42
// panic: 'as u8 & Range<0, 100>' failed: the value is not an integer from 0 to 100

// case: refinement_as_checks_folded
// A release build runs a call with literal arguments while compiling. One whose check fails is
// left to the run, which panics where the `as` is written.
// mode: release
type Percent = u8 & Range<0, 100>
type Unit = f64 & Range<0, 1>

function percent(n: i64): Percent {
  return n as Percent
}
function unit(n: f64): f64 {
  return n as Unit
}

function main() {
  console.log(percent(42), unit(0.5))
  console.log(percent(101))
}
// expect: 42 0.5
// panic: refinement_as_checks_folded.fsh:8:10:
// panic: 'as u8 & Range<0, 100>' failed: the value is not an integer from 0 to 100

// case: refinement_as_string_checks_folded
// mode: release
type Code = string & MinLength<1> & MaxLength<3>

function units(s: string): i64 {
  return (s as Code).length as i64
}

function main() {
  console.log(units("abc"), units("\u{1F600}a"))
  console.log(units("abcd"))
}
// expect: 3 3
// panic: 'as string & MinLength<1> & MaxLength<3>' failed: the value is not a string of 1 to 3 characters

// case: refinement_as_checks_comptime
type Percent = u8 & Range<0, 100>

function percent(n: i64): Percent {
  return n as Percent
}

const HALF = percent(50)

function main() {
  // As at run time, the value is made a u8 before it is checked.
  console.log(HALF, comptime percent(100), comptime percent(300))
}
// expect: 50 100 44

// case: refinement_as_fails_in_comptime
// error: 'as u8 & Range<0, 100>' failed: the value is not an integer from 0 to 100
type Percent = u8 & Range<0, 100>

function percent(n: i64): Percent {
  return n as Percent
}

function main() {
  console.log(comptime percent(101))
}

// case: refinement_as_fails_in_a_const
// error: 'as i64 & Range<0, 9>' failed: the value is not an integer from 0 to 9
type Digit = i64 & Range<0, 9>

function digit(n: i64): Digit {
  return n as Digit
}

const D = digit(12)

function main() {
  console.log(D)
}

// case: refinement_as_string_checks
type Code = string & MaxLength<3>

function main() {
  const s = "abcd".slice(0, 3)
  console.log(s as Code)
  const t = "abcd".slice(0, 4)
  console.log(t as Code)
}
// expect: abc
// panic: 'as string & MaxLength<3>' failed: the value is not a string of at most 3 characters

// case: refinement_as_checks_a_returned_string
type Code = string & MaxLength<3>

function code(s: string): Code {
  return s as Code
}

function main() {
  console.log(code("abcd".slice(0, 3)))
  console.log(code("abcd".slice(0, 4)))
}
// expect: abc
// panic: 'as string & MaxLength<3>' failed: the value is not a string of at most 3 characters

// case: refinement_as_checks_wherever_the_string_goes
type Code = string & MaxLength<3>
type Some = string & MinLength<1>
type Both = string & MinLength<1> & MaxLength<3>
class Box {
  constructor(public code: Code) {}
}
class Made {
  code: Code
  constructor(s: string) {
    this.code = s as Code
  }
}
class Holder<T> {
  constructor(public v: T) {}
  code(s: string): Code { return s as Code }
}
function fresh(s: string): string { return s + "" }
function same<T>(x: T): T { return x }
function maybe(s: string): Code | undefined { return s as Code }
function* codes(s: string): Generator<Code> { yield s as Code }
async function later(s: string): Promise<Code> {
  await sleep(1)
  return s as Code
}

// Each is a string's way into a place of its own, moved, made or copied there.
async function into(n: i64, s: string): Promise<string> {
  if (n === 0) { const v = s as Code; return v }
  if (n === 1) { let v = "x" as Code; if (s !== "") v = s as Code; return v }
  if (n === 2) return new Box(s as Code).code
  if (n === 3) return new Made(s).code
  if (n === 4) { const o = { ...{ code: s as Code }, n }; return o.code }
  if (n === 5) { let xs: Code[] = []; xs.push(s as Code); return xs.pop()! }
  if (n === 6) { const xs = [...[s as Code], "z" as Code]; return xs[0]! }
  if (n === 7) { let m = new Map<string, Code>(); m.set("k", s as Code); return m.get("k") ?? "none" }
  if (n === 8) { const f = () => s as Code; return f() }
  if (n === 9) return maybe(s) ?? "none"
  if (n === 10) { const v = n > 0 ? (s as Code) : ("z" as Code); return v }
  if (n === 11) { const v = (n > 0 ? s : "z") as Code; return v }
  if (n === 12) { const v = fresh(s) as Code; return v }
  if (n === 13) return `${fresh(s) as Code}`
  if (n === 14) { const v = (s as Some) as Both; return v }
  if (n === 15) { const v = (s as Code) as string; return v }
  if (n === 16) return same(s as Code)
  if (n === 17) return new Holder<i64>(1).code(s)
  if (n === 18) { const v: Code | i64 = s as Code; return typeof v === "string" ? v : "number" }
  if (n === 19) { for (const c of codes(s)) return c; return "none" }
  if (n === 20) return await later(s)
  if (n === 21) { const o = { s }; const v = o.s as Code; return v + o.s.slice(3) }
  const v = s as Code
  await sleep(1)
  return v
}

async function main(): Promise<void> {
  let kept = 0
  let panicked = 0
  for (let n = 0; n <= 22; n++) {
    if (await into(n, "abcd".slice(0, 3)) === "abc") kept++
    try {
      console.log(n, await spawn(into(n, "abcd".slice(0, 4))).join())
    } catch (e) {
      if (e.message.includes("'as string & ")) panicked++
    }
  }
  console.log(kept, panicked)
}
// expect: 23 23

// case: refinement_as_takes_the_member_out_of_a_union
type Percent = i64 & Range<0, 100>
type Low = i64 & Range<0, 10>
type High = i64 & Range<20, 30>
type Ratio = f64 & Range<0, 1>
type Code = string & MaxLength<3>
type Short = string & MaxLength<1>
type Either = Percent | string
interface Box { v: Either; c: Code | null }

function look(c: Ref<Code>): string { return `<${c}>` }
function low(n: Ref<Low>): string { return `<${n}>` }
function short(s: Ref<Short>): string { return `<${s}>` }
function part<T>(x: T | string): T { return x as T }
function made(n: i64): Code | Short | i64 { return n > 0 ? "abcd".slice(0, n) as Code : n }

function percent(x: Either): i64 { return x as Percent }
function lent(x: Ref<Either>): i64 { return x as Percent }
function ratio(x: Ratio | string): f64 { return x as Ratio }
function code(x: Code | i64): string { const c = x as Code; return c }
function maybe(x?: Percent): i64 { return x as Percent }
function field(b: Ref<Box>): string { return `${b.v as Percent} ${b.c as Code}` }
function element(xs: Ref<Either[]>, i: usize): i64 { return xs[i] as Percent }
function high(x: Low | High | string): i64 { return x as High }
function beside(x: i64 | Percent | string): i64 { return x as Percent }

async function run(n: i64, bad: boolean): Promise<string> {
  const either: Either = bad ? "ab" : 7 as Percent
  const wide: i64 | Percent | string = bad ? 700 : 7
  const text = "abcd".slice(0, 2) as Code
  const codes: Code | i64 = bad ? 3 : text
  const lows: Low | High | string = bad ? 25 as High : 7 as Low
  switch (n) {
    case 0: return `${percent(either)}`
    case 1: return `${lent(either)}`
    case 2: return `${ratio(bad ? "ab" : 0.5 as Ratio)}`
    case 3: return code(codes)
    case 4: return look(codes as Code)
    case 5: return `${bad ? maybe() : maybe(7 as Percent)}`
    case 6: return field({ v: either, c: text })
    case 7: return field({ v: 7 as Percent, c: bad ? null : text })
    case 8: return `${element([7 as Percent, "ab"], bad ? 1 : 0)}`
    case 9: return `${part<Percent>(either)}`
    case 10: return `${high(bad ? 7 as Low : 25 as High)}`
    case 11: return `${beside(wide)}`
    case 12: return low(lows as Low)
    case 13: return made(bad ? 2 : 1) as Short
    case 14: return short(made(bad ? 2 : 1) as Short)
    default: return `${(codes as Code).length}`
  }
}

async function main(): Promise<void> {
  for (let n = 0; n <= 15; n++) {
    const kept = await run(n, false)
    try {
      console.log(n, kept, await spawn(run(n, true)).join())
    } catch (e) {
      console.log(n, kept, e.message)
    }
  }
}
// expect: 0 7 'as i64 & Range<0, 100>' failed: union held another member
// expect: 1 7 'as i64 & Range<0, 100>' failed: union held another member
// expect: 2 0.5 'as number & Range<0, 1>' failed: union held another member
// expect: 3 ab 'as string & MaxLength<3>' failed: union held another member
// expect: 4 <ab> 'as string & MaxLength<3>' failed: union held another member
// expect: 5 7 'as i64 & Range<0, 100>' failed: union held another member
// expect: 6 7 ab 'as i64 & Range<0, 100>' failed: union held another member
// expect: 7 7 ab 'as string & MaxLength<3>' failed: union held another member
// expect: 8 7 'as i64 & Range<0, 100>' failed: union held another member
// expect: 9 7 'as i64 & Range<0, 100>' failed: union held another member
// expect: 10 25 'as i64 & Range<20, 30>' failed: the value is not an integer from 20 to 30
// expect: 11 7 'as i64 & Range<0, 100>' failed: the value is not an integer from 0 to 100
// expect: 12 <7> 'as i64 & Range<0, 10>' failed: the value is not an integer from 0 to 10
// expect: 13 a 'as string & MaxLength<1>' failed: the value is not a string of at most 1 character
// expect: 14 <a> 'as string & MaxLength<1>' failed: the value is not a string of at most 1 character
// expect: 15 2 'as string & MaxLength<3>' failed: union held another member

// case: refinement_as_keeps_part_of_a_union
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>
type Id = Brand<i64, "Id">
type Key = Brand<i64, "Key">
type Tag = `a-${string}`

function lowOrHigh(n: i64): Low | High | boolean | null {
  return n < 0 ? null : n > 100 ? (n as High) : (n as Low)
}

function ids(n: i64): Id | Key | boolean {
  return n as Key
}

function mixed(n: i64): Low | High | i64 | string {
  return n
}

function tagged(): Tag | i64 | null {
  return "a-1"
}

function kept<T>(x: T | string | boolean): T | boolean {
  return x as T | boolean
}

function main() {
  console.log(lowOrHigh(250) as Low | High, lowOrHigh(50) as High | Low)
  console.log(lowOrHigh(250) as Low | High | null, lowOrHigh(-1) as Low | High | null)
  console.log(lowOrHigh(50) as Low, lowOrHigh(250) as High)
  console.log(ids(7) as Id | boolean, ids(7) as Key)
  console.log(mixed(250) as Low | i64, mixed(250) as i64)
  console.log(tagged() as Tag | null, tagged() as Tag)
  console.log((50 as Low) as Low | High, 7 as Id | Key)
  const one: Low | string | boolean = 5 as Low
  console.log(kept<Low>(one), kept<Low | null>(one))
}
// expect: 250 50
// expect: 250 null
// expect: 50 250
// expect: 7 7
// expect: 250 250
// expect: a-1 a-1
// expect: 50 7
// expect: 5 5

// case: refinement_as_drops_another_refinement
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>

function made(n: i64): Low | High | boolean {
  return n as High
}

function main() {
  console.log(made(250) as Low | boolean)
}
// error: 'as' can't narrow 'boolean | i64 & Range<0, 100> | i64 & Range<200, 300>' to 'boolean | i64 & Range<0, 100>'

// case: refinement_as_drops_another_refinement_beside_null
type Code = string & MaxLength<3>
type Name = string & MaxLength<30>

function made(n: i64): Code | Name | null {
  return `user ${n}` as Name
}

function main() {
  console.log(made(250) as Code | null)
}
// error: 'as' can't narrow

// case: refinement_as_drops_its_base
type Low = i64 & Range<0, 100>

function made(n: i64): Low | i64 | null {
  return n
}

function main() {
  console.log(made(250) as Low | null)
}
// error: 'as' can't narrow

// case: refinement_as_drops_a_literal
type Low = i64 & Range<0, 100>

function made(n: i64): Low | 700 | null {
  return 700
}

function main() {
  console.log(made(250) as Low | null)
}
// error: 'as' can't narrow

// case: refinement_as_drops_a_brand
type Low = i64 & Range<0, 100>
type Id = Brand<i64, "Id">

function made(n: i64): Low | Id | null {
  return n as Id
}

function main() {
  console.log(made(250) as Low | null)
}
// error: 'as' can't narrow

// case: refinement_as_drops_an_array_of_another
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>

function made(n: i64): Low[] | High[] | null {
  return [n as High]
}

function main() {
  console.log(made(250) as Low[])
}
// error: 'as' can't narrow

// case: refinement_as_drops_an_object_of_another
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>

function made(n: i64): { at: Low } | { at: High } | null {
  return { at: n as High }
}

function main() {
  console.log(made(250) as { at: Low })
}
// error: 'as' can't narrow

// case: refinement_as_drops_another_through_a_type_parameter
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>

function kept<T>(x: T | High | boolean): T | boolean {
  return x as T | boolean
}

function main() {
  const x: Low | High | boolean = 250 as High
  console.log(kept<Low>(x))
}
// error: 'as' can't narrow

// case: refinement_as_either_of_two_from_their_base
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>

function made(n: i64): i64 {
  return n
}

function main() {
  console.log(made(150) as Low | High)
}
// error: 'as' can't narrow 'i64' to 'i64 & Range<0, 100> | i64 & Range<200, 300>'

// case: refinement_as_either_of_two_from_another_number
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>

function made(n: i64): u8 {
  return n as u8
}

function main() {
  console.log(made(150) as Low | High)
}
// error: 'as' can't narrow 'u8' to 'i64 & Range<0, 100> | i64 & Range<200, 300>'

// case: refinement_as_either_of_two_from_a_string
type Code = string & MaxLength<3>
type Text = string & MinLength<30>

function made(n: i64): string {
  return `user ${n}`
}

function main() {
  console.log(made(150) as Code | Text)
}
// error: 'as' can't narrow 'string'

// case: refinement_references_that_fit
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>
type Name = string & MaxLength<8>
type Id = Brand<i64, "Id">
type Tag = `a-${string}`

class Box<T> {
  constructor(public v: T) {}
  get(): Ref<T> {
    return this.v
  }
}

function low(p: Ref<Low>): void {
  console.log("low", p)
}

function plain(p: Ref<i64>): void {
  console.log("plain", p)
}

function either(p: Ref<Low | High>): void {
  console.log("either", p)
}

function text(p: Ref<string>): void {
  console.log("text", p)
}

function total(p: Ref<i64[]>): i64 {
  return p.reduce((a, b) => a + b, 0)
}

function sizes(p: Ref<Map<string, i64>>): usize {
  return p.size
}

function field(o: { p: Ref<i64> }): void {
  console.log("field", o.p)
}

function pick<A extends Lifetime>(o: Ref<{ p: Ref<Low, A> }>): Ref<Low, A> {
  return o.p
}

function lent(l: Ref<Low>, n: Ref<Name>, i: Ref<Id>, t: Ref<Tag>, o: Ref<Low | null>): void {
  low(l)
  plain(l)
  either(l)
  text(n)
  plain(i)
  text(t)
  if (o !== null) low(o)
  const p: Ref<i64> = l
  field({ p })
  field({ p: l })
  low(pick({ p: l }))
}

function lists(xs: Ref<Low[]>, m: Ref<Map<string, Low>>, b: Ref<Box<Low>>): void {
  console.log(total(xs), sizes(m))
  for (const x of xs) low(x)
  low(b.v)
  low(b.get())
  plain(b.get())
}

function raise(p: Mut<Low>): void {
  p = 9 as Low
}

function through(p: Mut<Low>): void {
  raise(p)
  low(p)
  plain(p)
}

function main() {
  lent(5 as Low, "ann" as Name, 7 as Id, "a-1", 6 as Low)
  lists([1 as Low, 2 as Low], new Map<string, Low>([["a", 3 as Low]]), new Box<Low>(4 as Low))
  let n = 1 as Low
  through(n)
  console.log(n)
}
// expect: low 5
// expect: plain 5
// expect: either 5
// expect: text ann
// expect: plain 7
// expect: text a-1
// expect: low 6
// expect: field 5
// expect: field 5
// expect: low 5
// expect: 3 1
// expect: low 1
// expect: low 2
// expect: low 4
// expect: low 4
// expect: plain 4
// expect: low 9
// expect: plain 9
// expect: 9

// case: refinement_reference_from_its_base
type Low = i64 & Range<0, 100>

function need(p: Ref<Low>): void {
  console.log(p)
}

function via(h: Ref<i64>): void {
  need(h)
}

function main() {
  via(250)
}
// error: argument of type 'Ref<i64>' is not assignable to parameter of type 'Ref<i64 & Range<0, 100>>'

// case: refinement_reference_from_another
type Low = i64 & Range<0, 100>
type High = i64 & Range<200, 300>

function need(p: Ref<Low>): void {
  console.log(p)
}

function via(h: Ref<High>): void {
  need(h)
}

function main() {
  via(250 as High)
}
// error: argument of type 'Ref<i64 & Range<200, 300>>' is not assignable to parameter of type 'Ref<i64 & Range<0, 100>>'

// case: refinement_reference_narrowed
type Low = i64 & Range<0, 100>

function need(p: Ref<Low>): void {
  console.log(p)
}

function via(h: Ref<i64 | null>): void {
  if (h !== null) need(h)
}

function main() {
  via(250)
}
// error: argument of type 'Ref<i64>' is not assignable to parameter of type 'Ref<i64 & Range<0, 100>>'

// case: refinement_reference_of_an_array
type Low = i64 & Range<0, 100>

function need(p: Ref<Low[]>): void {
  console.log(p)
}

function via(h: Ref<i64[]>): void {
  need(h)
}

function main() {
  via([250])
}
// error: argument of type 'Ref<i64[]>' is not assignable to parameter of type 'Ref<i64 & Range<0, 100>[]>'

// case: refinement_reference_of_a_string
type Name = string & MaxLength<3>

function need(p: Ref<Name>): void {
  console.log(p)
}

function via(h: Ref<string>): void {
  need(h)
}

function main() {
  via("abcdef")
}
// error: argument of type 'Ref<string>' is not assignable to parameter of type 'Ref<string & MaxLength<3>>'

// case: refinement_reference_of_a_brand
type Id = Brand<i64, "Id">
type Key = Brand<i64, "Key">

function need(p: Ref<Id>): void {
  console.log(p)
}

function via(h: Ref<Key>): void {
  need(h)
}

function main() {
  via(250 as Key)
}
// error: argument of type 'Ref<Brand<i64, "Key">>' is not assignable to parameter of type 'Ref<Brand<i64, "Id">>'

// case: refinement_reference_of_a_template_type
type Tag = `a-${string}`

function need(p: Ref<Tag>): void {
  console.log(p)
}

function via(h: Ref<string>): void {
  need(h)
}

function main() {
  via("zz")
}
// error: argument of type 'Ref<string>' is not assignable

// case: refinement_reference_assigned
type Low = i64 & Range<0, 100>

function via(h: Ref<i64>): void {
  const p: Ref<Low> = h
  console.log(p)
}

function main() {
  via(250)
}
// error: type 'Ref<i64>' is not assignable to type 'Ref<i64 & Range<0, 100>>'

// case: refinement_reference_returned
type Low = i64 & Range<0, 100>

function got<A extends Lifetime>(h: Ref<i64, A>): Ref<Low, A> {
  return h
}

function main() {
  const n: i64 = 250
  console.log(got(n))
}
// error: is not assignable to return type

// case: refinement_reference_in_a_field
type Low = i64 & Range<0, 100>

function show(o: { p: Ref<Low> }): void {
  console.log(o.p)
}

function via(h: Ref<i64>): void {
  show({ p: h })
}

function main() {
  via(250)
}
// error: is not assignable

// case: refinement_reference_in_a_shorthand_field
type Low = i64 & Range<0, 100>

function show(o: { p: Ref<Low> }): void {
  console.log(o.p)
}

function main() {
  const p: i64 = 250
  show({ p })
}
// error: write 'p: p' to lend 'p' here

// case: refinement_reference_made_mutable
type Low = i64 & Range<0, 100>

function set(p: Mut<i64>): void {
  p = 500
}

function via(p: Mut<Low>): void {
  set(p)
}

function main() {
  let n = 5 as Low
  via(n)
  console.log(n)
}
// error: argument of type 'Mut<i64 & Range<0, 100>>' is not assignable to parameter of type 'Mut<i64>'

// case: refinement_promises_and_holders_that_fit
// expect: 50
// expect: 60
// expect: 70
// expect: 80
// expect: 5
// expect: a-b
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
type Tag = `a-${string}`;

async function low(n: i64): Promise<Low> {
  return n as Low;
}

async function wait<T>(p: Promise<T>): Promise<T> {
  return await p;
}

function* lows(): Generator<Low> {
  yield 80 as Low;
}

function each(xs: Iterable<i64>): void {
  for (const x of xs) console.log(x);
}

function tags(xs: Iterable<Tag>): void {
  for (const x of xs) console.log(x);
}

function shown(c: Ref<Cell<Low>>): void {
  console.log(c.get());
}

async function main(): Promise<void> {
  const p: Promise<Low> = low(50);
  const q: Promise<i64> = p;
  console.log(await q);
  const r: Promise<Low | High> = low(60);
  console.log(await r);
  const v: Low = await wait(low(70));
  console.log(v);
  each(lows());
  const c = new Cell<Low>(5 as Low);
  shown(c);
  tags(["a-b"]);
}

// case: refinement_promise_from_its_base
// error: error[E0101]: type 'Promise<i64>' is not assignable to type 'Promise<i64 & Range<0, 100>>'
type Low = i64 & Range<0, 100>;

async function plain(n: i64): Promise<i64> {
  return n;
}

async function main(): Promise<void> {
  const p: Promise<Low> = plain(250);
  console.log(await p);
}

// case: refinement_promise_cast
// error: error[E0111]: 'Promise<i64>' can't be converted to 'Promise<i64 & Range<0, 100>>'
type Low = i64 & Range<0, 100>;

async function plain(n: i64): Promise<i64> {
  return n;
}

async function main(): Promise<void> {
  console.log(await (plain(250) as Promise<Low>));
}

// case: refinement_promise_stored
// error: error[E0101]: type 'Promise<i64>' is not assignable to type 'Promise<i64 & Range<0, 100>>'
type Low = i64 & Range<0, 100>;

async function plain(n: i64): Promise<i64> {
  return n;
}

async function main(): Promise<void> {
  const p: Promise<i64> = plain(250);
  const q: Promise<Low> = p;
  console.log(await q);
}

// case: refinement_promise_of_a_callback
// error: error[E0101]: argument of type
type Low = i64 & Range<0, 100>;

async function plain(n: i64): Promise<i64> {
  return n;
}

async function run(f: () => Promise<Low>): Promise<void> {
  console.log(await f());
}

async function main(): Promise<void> {
  await run(() => plain(250));
}

// case: refinement_generator_from_its_base
// error: error[E0101]: type
type Low = i64 & Range<0, 100>;

function* plain(): Generator<i64> {
  yield 250;
}

function main(): void {
  const g: Generator<Low> = plain();
  for (const x of g) console.log(x);
}

// case: refinement_iterable_from_its_base
// error: error[E0101]: argument of type 'i64[]'
type Low = i64 & Range<0, 100>;

function need(xs: Iterable<Low>): void {
  for (const x of xs) console.log(x);
}

function main(): void {
  const xs: i64[] = [250];
  need(xs);
}

// case: refinement_cell_written_as_its_base
// error: error[E0101]: argument of type 'Cell<i64 & Range<0, 100>>'
type Low = i64 & Range<0, 100>;

function put(c: Ref<Cell<i64>>): void {
  c.set(250);
}

function main(): void {
  const c = new Cell<Low>(5 as Low);
  put(c);
  console.log(c.get());
}

// case: refinement_channel_sent_its_base
// error: error[E0101]: argument of type 'Channel<i64 & Range<0, 100>>'
type Low = i64 & Range<0, 100>;

async function put(c: Ref<Channel<i64>>): Promise<void> {
  await c.send(250);
}

async function main(): Promise<void> {
  const c = new Channel<Low>(1);
  await put(c);
  console.log(await c.receive());
}

// case: refinement_as_says_what_works
// error: which is checked, as in 'x === null ? null : x as i64 & Range<0, 100>'
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;

function low(x: Low | High | null): Low | null {
  return x as Low | null;
}

function main(): void {
  console.log(low(5 as Low));
}

// case: refinement_json
type User = { name: string & MinLength<1> & MaxLength<8>; age: i64 & Range<0, 150> }

@derive(Json)
class Order {
  constructor(public qty: u32 & Range<1, 10>, public tags: (string & MaxLength<3>)[]) {}
}

function user(s: string) {
  try {
    const u = JSON.parse<User>(s)
    console.log(u.name, u.age)
  } catch (e) {
    console.log("error:", e.message)
  }
}

function order(s: string) {
  try {
    const o = JSON.parse<Order>(s)
    console.log(o.qty, o.tags)
  } catch (e) {
    console.log("error:", e.message)
  }
}

function main() {
  user(`{"name": "ann", "age": 30}`)
  user(`{"name": "ann", "age": 151}`)
  user(`{"name": "", "age": 3}`)
  user(`{"name": "anastasia", "age": 3}`)
  order(`{"qty": 2, "tags": ["a", "bc"]}`)
  order(`{"qty": 11, "tags": []}`)
  order(`{"qty": 1, "tags": ["long"]}`)
  try {
    console.log(JSON.parse<i64 & Range<1, 5>>("3"))
    console.log(JSON.parse<i64 & Range<1, 5>>("6"))
  } catch (e) {
    console.log("error:", e.message)
  }
}
// expect: ann 30
// expect: error: expected an integer from 0 to 150 at $.age
// expect: error: expected a string of 1 to 8 characters at $.name
// expect: error: expected a string of 1 to 8 characters at $.name
// expect: 2 [ 'a', 'bc' ]
// expect: error: expected an integer from 1 to 10 at $.qty
// expect: error: expected a string of at most 3 characters at $.tags[0]
// expect: 3
// expect: error: expected an integer from 1 to 5 at $

// case: refinement_literal_out_of_range
type Age = i64 & Range<0, 150>

function main() {
  const a: Age = 200
}
// error: 200 is not an integer from 0 to 150, which 'i64 & Range<0, 150>' holds

// case: refinement_literal_as_out_of_range
function main() {
  const a = -1 as i64 & Range<0, 150>
}
// error: -1 is not an integer from 0 to 150, which 'i64 & Range<0, 150>' holds

// case: refinement_string_literal_too_long
function main() {
  const s: string & MaxLength<2> = "abc"
}
// error: "abc" is not a string of at most 2 characters, which 'string & MaxLength<2>' holds

// case: refinement_from_base
type Age = i64 & Range<0, 150>

function main() {
  const n: i64 = 3
  const a: Age = n
}
// error: make one with 'as i64 & Range<0, 150>'

// case: refinement_alone
function main() {
  const a: Range<0, 1> = 1
}
// error: 'Range' refines the type it is intersected with, like 'i64 & Range<1, 100>'

// case: refinement_wrong_base
function main() {
  const a: string & Range<0, 1> = "a"
}
// error: 'Range' refines a number type, not 'string'

// case: refinement_bounds_reversed
function main() {
  const a: i64 & Range<5, 1> = 3
}
// error: 'Range' takes its least and greatest values as integers, the least first

// case: refinement_does_not_fit
function main() {
  const a: u8 & Range<0, 300> = 3
}
// error: 'Range<0, 300>' doesn't fit in 'u8', which holds 0 to 255

// case: refinement_other_refinement
type Small = i64 & Range<0, 10>
type Big = i64 & Range<0, 100>

function main() {
  const s = 3 as Small
  const b: Big = s
}
// error: type 'i64 & Range<0, 10>' is not assignable to type 'i64 & Range<0, 100>'

// case: refinement_and_its_base_as_class_arguments
type Age = i64 & Range<0, 150>;
type Name = string & MinLength<1>;
class Se<T> {
  constructor(public v: T) {}
}
async function later<T>(x: T): Promise<{ s: Se<T>; g: i64 }> {
  return { s: new Se<T>(x), g: 1 };
}
async function main(): Promise<void> {
  const a = { s: new Se<i64>(1), g: 1 };
  const b = { s: new Se<Age>(2 as Age), g: 1 };
  const c = new Se<Name>("n" as Name);
  console.log(a, b, c);
  const m = new Map<string, Se<Age>>([["k", new Se<Age>(3 as Age)]]);
  const n = new Map<string, Se<i64>>([["k", new Se<i64>(4)]]);
  console.log(m, n);
  const t: [Se<Age>, i64] = [new Se<Age>(5 as Age), 1];
  const u: [Se<i64>, i64] = [new Se<i64>(6), 1];
  console.log(t, u);
  const x = new Se<Se<Age>>(new Se<Age>(7 as Age));
  const y = new Se<Se<i64>>(new Se<i64>(8));
  console.log(x.v.v, y.v.v);
  console.log(await later<Name>("p" as Name), await later<string>("q"));
}
// expect: { g: 1, s: Se { v: 1 } } { g: 1, s: Se { v: 2 } } Se { v: 'n' }
// expect: Map(1) { 'k' => Se { v: 3 } } Map(1) { 'k' => Se { v: 4 } }
// expect: [ Se { v: 5 }, 1 ] [ Se { v: 6 }, 1 ]
// expect: 7 8
// expect: { g: 1, s: Se { v: 'p' } } { g: 1, s: Se { v: 'q' } }

// case: refinement_as_a_class_argument_is_checked_apart_from_its_base
type Age = i64 & Range<0, 150>;
@derive(Json)
class Se<T> {
  constructor(public v: T) {}
}
function whole(s: string): void {
  try {
    console.log(JSON.parse<{ s: Se<i64>; g: i64 }>(s).s.v);
  } catch (e) {
    console.log("refused");
  }
}
function aged(s: string): void {
  try {
    console.log(JSON.parse<{ s: Se<Age>; g: i64 }>(s).s.v);
  } catch (e) {
    console.log("refused");
  }
}
function main(): void {
  whole('{"s":{"v":900},"g":1}');
  aged('{"s":{"v":900},"g":1}');
  aged('{"s":{"v":90},"g":1}');
}
// expect: 900
// expect: refused
// expect: 90

// case: refinement_as_from_a_union_comptime
// An `as` from a union to a refinement takes the member of its base, then checks it.
// expect: 7 8 9
type Percent = i64 & Range<0, 100>
type Small = i64 & Range<0, 10>
type Id = Brand<i64, "Id">

function small(x: Percent | Small): i64 { return x as Small }
function id(x: Percent | Id): i64 { return x as Percent }
function whole(x: Percent | i64): i64 { return x as Percent }

function main() {
  console.log(comptime small(7 as Percent), comptime id(8 as Id), comptime whole(9))
}

// case: refinement_as_from_a_mixed_union_comptime
// mode: llvm
// ir: (i64 71)
// ir: (i64 72)
// ir: (i64 73)
// ir: (i64 74)
// ir: (i64 75)
type Percent = i64 & Range<0, 100>

function text(x: Percent | string): i64 { return x as Percent }
function flag(x: Percent | boolean): i64 { return x as Percent }
function float(x: Percent | f64): i64 { return x as Percent }
function big(x: Percent | bigint): i64 { return x as Percent }
function some(x: Percent | null): i64 { return x as Percent }
function show(n: i64): void { console.log(n) }

function main() {
  show(comptime text(71 as Percent))
  show(comptime flag(72 as Percent))
  show(comptime float(73 as Percent))
  show(comptime big(74 as Percent))
  show(comptime some(75 as Percent))
}

// case: refinement_as_from_a_union_string
// error: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>

function taken(x: Percent | string): i64 {
  return x as Percent
}

function main() {
  console.log(comptime taken("7"))
}

// case: refinement_as_from_a_union_boolean
// error: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>

function taken(x: Percent | boolean): i64 {
  return x as Percent
}

function main() {
  console.log(comptime taken(true))
}

// case: refinement_as_from_a_union_float
// error: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>

function taken(x: Percent | f64): i64 {
  return x as Percent
}

function main() {
  console.log(comptime taken(0.5))
}

// case: refinement_as_from_a_union_unit
// error: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>
type Unit = f64 & Range<0, 1>

function taken(x: Percent | Unit): i64 {
  return x as Percent
}

function main() {
  console.log(comptime taken(0.5 as Unit))
}

// case: refinement_as_from_a_union_bigint
// error: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>

function taken(x: Percent | bigint): i64 {
  return x as Percent
}

function main() {
  console.log(comptime taken(7n))
}

// case: refinement_as_from_a_union_whole
// error: 'as number & Range<0, 1>' failed: union held another member
type Unit = f64 & Range<0, 1>

function taken(x: Unit | i64): f64 {
  return x as Unit
}

function main() {
  console.log(comptime taken(1))
}

// case: refinement_as_from_a_union_null
// error: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>

function taken(x: Percent | null): i64 {
  return x as Percent
}

function main() {
  console.log(comptime taken(null))
}

// case: refinement_as_from_a_union_number_as_text
// error: 'as string & MaxLength<3>' failed: union held another member
type Code = string & MaxLength<3>

function taken(x: Code | i64): string {
  return x as Code
}

function main() {
  console.log(comptime taken(3))
}

// case: refinement_as_from_a_union_refined_number_as_text
// error: 'as string & MaxLength<3>' failed: union held another member
type Percent = i64 & Range<0, 100>
type Code = string & MaxLength<3>

function taken(x: Code | Percent): string {
  return x as Code
}

function main() {
  console.log(comptime taken(3 as Percent))
}

// case: refinement_as_from_a_union_null_as_text
// error: 'as string & MaxLength<3>' failed: union held another member
type Code = string & MaxLength<3>

function taken(x: Code | null): string {
  return x as Code
}

function main() {
  console.log(comptime taken(null))
}

// case: refinement_as_from_a_union_out_of_range
// error: 'as i64 & Range<0, 100>' failed: the value is not an integer from 0 to 100
type Percent = i64 & Range<0, 100>

function taken(x: Percent | i64): i64 {
  return x as Percent
}

function main() {
  console.log(comptime taken(101))
}

// case: brand_of_boolean_folded
// mode: release
// expect: 1 0
type Flag = Brand<boolean, "Flag">

function told(b: boolean): i64 {
  const f = b as Flag
  return f === true ? 1 : 0
}

function main() {
  console.log(told(true), told(false))
}

// case: refinement_read_from_json_where_it_is_held
// expect: 5 null
// expect: expected null | i64 & Range<0, 150> at $.age
// expect: expected an integer from 0 to 150 at $.ages.b
// expect: expected a key that is a string of 2 to 5 characters at $.names.x
// expect: expected an integer from 0 to 150 at $.pair[0]
// expect: expected an integer from 0 to 150 at $.kids[0].v
// expect: expected an integer from 0 to 150 at $.kept[0].Of
// expect: expected null | i64 & Range<0, 150> at $.c.age
// expect: 900 expected i64 & Range<0, 150> | i64 & Range<200, 300> at $
// JSON checks a refinement wherever the type holds it: in an optional, a Map's value or key, a
// tuple, a recursive type, an enum's variant and a class. A union takes what any member takes, so
// one with the refinement's base beside it takes any number.
type Age = i64 & Range<0, 150>
type Score = i64 & Range<200, 300>
type Name = string & MinLength<2> & MaxLength<5>
type Tree = { v: Age; kids: Tree[] }
@derive(Json)
enum Kept { Of(Age), None }
@derive(Json)
class C {
  age: Age | null
  constructor(age: Age | null) { this.age = age }
}
type All = {
  age: Age | null
  ages?: Map<string, Age>
  names?: Map<Name, i64>
  pair?: [Age, string]
  kids?: Tree[]
  kept?: Kept[]
  c?: C
}
function read<T>(text: string): string {
  try {
    const v = JSON.parse<T>(text)
    return JSON.stringify(v)
  } catch (e) {
    return e.message
  }
}
function main() throws JsonError {
  const all = JSON.parse<All>('{"age":5,"ages":{"a":1},"names":{"abc":1},"pair":[1,"a"],"kids":[{"v":1,"kids":[]}],"kept":["None",{"Of":3}],"c":{"age":7}}')
  console.log(all.age, JSON.parse<All>("{}").age)
  for (const text of [
    '{"age":900}',
    '{"ages":{"a":1,"b":900}}',
    '{"names":{"x":1}}',
    '{"pair":[900,"a"]}',
    '{"kids":[{"v":900,"kids":[]}]}',
    '{"kept":[{"Of":900}]}',
    '{"c":{"age":900}}',
  ])
    console.log(read<All>(text))
  console.log(read<Age | i64>("900"), read<Age | Score>("170"))
}

// case: refinement_compound_literal
// error: 5:3: error[E0103]: operator '+=' gives a 'i64', which a 'i64 & Range<0, 100>' is made from only with 'as'; write it as an assignment, like 'a = (a + 1) as i64 & Range<0, 100>'
type Low = i64 & Range<0, 100>;
function main(): void {
  let a: Low = 100 as Low;
  a += 1;
  console.log(a);
}

// case: refinement_compound_every_place
// errors: 6
// error: like 'h.v = (h.v * 2) as i64 & Range<0, 100>'
// error: like 'xs[0]! = (xs[0]! - 7) as i64 & Range<0, 100>'
// error: like 'x = (x << 3) as i64 & Range<0, 100>'
// error: like 'this.v = (this.v + 1) as i64 & Range<0, 100>'
// error: like 'a = (a + 1) as number & Range<0, 1>'
// error: like 's = (s + "d") as string & MaxLength<3>'
type Low = i64 & Range<0, 100>;
type Part = f64 & Range<0, 1>;
type Name = string & MaxLength<3>;

function field(h: Mut<{ v: Low }>): void {
  h.v *= 2;
}

function element(xs: Mut<Low[]>): void {
  xs[0]! -= 7;
}

function whole(x: Mut<Low>): void {
  x <<= 3;
}

class Held {
  v: Low = 100 as Low;

  up(this: Mut<this>): void {
    this.v++;
  }
}

function float(): Part {
  let a = 0.5 as Part;
  a += 1;
  return a;
}

function text(): Name {
  let s = "abc" as Name;
  s += "d";
  return s;
}

function main(): void {
  let h = { v: 100 as Low };
  field(h);
  let xs: Low[] = [5 as Low];
  element(xs);
  let x = 60 as Low;
  whole(x);
  let held = new Held();
  held.up();
  console.log(h, xs, x, held.v, float(), text());
}

// case: refinement_compound_with_as
// expect: 41 [ 30 ] 7
type Low = i64 & Range<0, 100>;

function main(): void {
  let a = 40 as Low;
  a = (a + 1) as Low;
  let xs: Low[] = [60 as Low];
  xs[0]! = (xs[0]! / 2) as Low;
  let plain: i64 = 5;
  plain += 2;
  console.log(a, xs, plain);
}

// case: refinement_field_checked_empty
// errors: 3
// error: 9:27: error[E0101]: type 'i64' is not assignable to type 'null | i64 & Range<0, 100>'
// error: 15:11: error[E0101]: type 'i64' is not assignable to type 'null | i64 & Range<0, 100>'
// error: 25:27: error[E0101]: type 'i64' is not assignable to type 'null | i64 & Range<0, 100>'
type Low = i64 & Range<0, 100>;

function checked(n: i64): void {
  let h: { v: Low | null } = { v: null };
  if (h.v === null) h.v = n;
  console.log(h);
}

function empty(n: i64): void {
  let h: { v: Low | null } = { v: null };
  h.v ??= n;
  console.log(h);
}

class Box {
  v: Low | null = null;
}

function instance(n: i64): void {
  let b = new Box();
  if (b.v === null) b.v = n;
  console.log(b.v);
}

function main(): void {
  checked(500);
  empty(500);
  instance(500);
}

// case: refinement_field_checked_other_member
// errors: 4
// error: type 'i64' is not assignable to type 'string | i64 & Range<0, 100>'
// error: type 'i64' is not assignable to type 'null | i64 & Range<0, 100>'
// error: type 'i64' is not assignable to type 'i64 & Range<0, 100>'
// error: type '{ low: i64 }' is not assignable to type 'null | { low: i64 & Range<0, 100> }'
type Low = i64 & Range<0, 100>;

function mixed(n: i64): void {
  let h: { v: Low | string } = { v: "a" };
  if (typeof h.v === "string") h.v = n;
  console.log(h);
}

function deep(n: i64): void {
  let h: { p: { v: Low | null } } = { p: { v: 5 as Low } };
  if (h.p.v !== null) h.p.v = n;
  console.log(h);
}

function lists(n: i64): void {
  let h: { v: Low[] | null } = { v: null };
  h.v ??= [n];
  console.log(h);
}

function objects(n: i64): void {
  let h: { v: { low: Low } | null } = { v: null };
  const made = { low: n };
  h.v ??= made;
  console.log(h);
}

function main(): void {
  mixed(500);
  deep(500);
  lists(500);
  objects(500);
}

// case: refinement_field_checked_then_filled
// expect: { v: 7, w: 8 } { v: [ 9 ] } 3
type Low = i64 & Range<0, 100>;

function main(): void {
  const n: i64 = 7;
  let h: { v: Low | null; w: Low | null } = { v: null, w: null };
  if (h.v === null) h.v = n as Low;
  h.w ??= 8 as Low;
  let l: { v: Low[] | null } = { v: null };
  l.v ??= [9 as Low];
  let plain: { v: i64 | null } = { v: 2 };
  if (plain.v !== null) plain.v += 1;
  console.log(h, l, plain.v ?? 0);
}

// case: refined_field_written_through_mut
// error: 250 is not an integer from 0 to 100, which 'i64 & Range<0, 100>' holds
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ v: i64 }>): void {
  b.v = 250;
}
function main(): void {
  let b: { v: Low } = { v: 5 as Low };
  f(b);
  console.log(b);
}

// case: refined_field_updated_through_mut
// error: operator '++' gives a 'i64', which a 'i64 & Range<0, 100>' is made from only with 'as'
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ v: i64 }>): void {
  b.v++;
}
function main(): void {
  let b: { v: Low } = { v: 100 as Low };
  f(b);
  console.log(b);
}

// case: refined_field_lent_on_through_mut
// error: cannot mutably borrow 'b.v' here: this call's argument holds 'i64 & Range<0, 100>' there, and what is written as 'i64' may not be one
import { replace } from "std:mem";
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ v: i64 }>): void {
  replace(b.v, 250);
}
function main(): void {
  let b: { v: Low } = { v: 5 as Low };
  f(b);
  console.log(b);
}

// case: refined_elements_pushed_through_mut
// error: cannot push to 'b.xs' here: this call's argument holds 'i64 & Range<0, 100>[]' there, and what is written as 'i64[]' may not be one
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ xs: i64[] }>): void {
  b.xs.push(250);
}
function main(): void {
  let b: { xs: Low[] } = { xs: [] };
  f(b);
  console.log(b);
}

// case: refined_elements_pushed_narrowed_through_mut
// error: cannot push to 'b.xs' here: this call's argument holds 'i64 & Range<0, 100>[]' there, and what is written as 'i64[]' may not be one
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ xs: i64[] | null }>): void {
  if (b.xs !== null) b.xs.push(250);
}
function main(): void {
  let b: { xs: Low[] | null } = { xs: [] };
  f(b);
  console.log(b);
}

// case: refined_element_field_written_through_mut
// error: 250 is not an integer from 0 to 100, which 'i64 & Range<0, 100>' holds
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ xs: { v: i64 }[] }>): void {
  b.xs[0]!.v = 250;
}
function main(): void {
  let b: { xs: { v: Low }[] } = { xs: [{ v: 5 as Low }] };
  f(b);
  console.log(b);
}

// case: refined_element_written_through_mut
// error: 250 is not an integer from 0 to 100, which 'i64 & Range<0, 100>' holds
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ xs: i64[] }>): void {
  b.xs[0] = 250;
}
function main(): void {
  let b: { xs: Low[] } = { xs: [5 as Low] };
  f(b);
  console.log(b);
}

// case: refined_map_added_to_through_mut
// error: cannot add to 'b.m' here: this call's argument holds 'Map<string, i64 & Range<0, 100>>' there, and what is written as 'Map<string, i64>' may not be one
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ m: Map<string, i64> }>): void {
  b.m.set("k", 250);
}
function main(): void {
  let b: { m: Map<string, Low> } = { m: new Map<string, Low>() };
  f(b);
  console.log(b);
}

// case: refined_elements_lent_by_loop_through_mut
// error: cannot mutably borrow the elements of 'b.xs' here: this call's argument holds '{ v: i64 & Range<0, 100> }[]' there, and what is written as '{ v: i64 }[]' may not be one
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ xs: { v: i64 }[] }>): void {
  for (const x of mut b.xs) x.v = 250;
}
function main(): void {
  let b: { xs: { v: Low }[] } = { xs: [{ v: 5 as Low }] };
  f(b);
  console.log(b);
}

// case: refined_field_written_in_an_optional_object
// error: 250 is not an integer from 0 to 100, which 'i64 & Range<0, 100>' holds
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ o: { v: i64 } | null }>): void {
  if (b.o !== null) b.o.v = 250;
}
function main(): void {
  let b: { o: { v: Low } | null } = { o: { v: 5 as Low } };
  f(b);
  console.log(b);
}

// case: refined_field_destructured_into_through_mut
// error: type 'i64' is not assignable to type 'i64 & Range<0, 100>'; make one with 'as i64 & Range<0, 100>'
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ v: i64 }>): void {
  [b.v] = [250];
}
function main(): void {
  let b: { v: Low } = { v: 5 as Low };
  f(b);
  console.log(b);
}

// case: refined_field_written_through_a_bound
// error: 250 is not an integer from 0 to 100, which 'i64 & Range<0, 100>' holds
type Low = i64 & Range<0, 100>;
class Box<T extends { v: i64 }> {
  constructor(public a: T) {}
  set(this: Mut<this>): void {
    this.a.v = 250;
  }
}
function main(): void {
  let b = new Box<{ v: Low }>({ v: 5 as Low });
  b.set();
  console.log(b.a.v);
}

// case: refined_class_field_pushed_through_mut
// error: cannot push to 'b.xs' here: this call's argument holds 'i64 & Range<0, 100>[]' there, and what is written as 'i64[]' may not be one
type Low = i64 & Range<0, 100>;
class C {
  constructor(public xs: Low[]) {}
}
function f(b: Mut<{ xs: i64[] }>): void {
  b.xs.push(250);
}
function main(): void {
  let b = new C([]);
  f(b);
  console.log(b.xs);
}

// case: length_checked_field_written_through_mut
// error: "zzzzz" is not a string of at most 3 characters
type Name = string & MaxLength<3>;
function f(b: Mut<{ v: string }>): void {
  b.v = "zzzzz";
}
function main(): void {
  let b: { v: Name } = { v: "abc" as Name };
  f(b);
  console.log(b);
}

// case: template_field_written_through_mut
// error: type '"zz"' is not assignable to type '`a-${string}`'
function f(b: Mut<{ v: string }>): void {
  b.v = "zz";
}
function main(): void {
  let b: { v: `a-${string}` } = { v: "a-1" };
  f(b);
  console.log(b);
}

// case: template_argument_changed_through_mut
// error: cannot call 'set' on 'b.box' here: this call's argument holds 'Box<`a-${string}`>' there, and what is written as 'Box<string>' may not be one
class Box<T> {
  constructor(public v: T) {}
  set(this: Mut<this>, x: T): void {
    this.v = x;
  }
}
function f(b: Mut<{ box: Box<string> }>): void {
  b.box.set("zz");
}
function main(): void {
  let b: { box: Box<`a-${string}`> } = { box: new Box<`a-${string}`>("a-1") };
  f(b);
  console.log(b.box.v);
}

// case: brand_field_written_through_mut
// error: type 'i64' is not assignable to type 'Brand<i64, "Id">'; make one with 'as Brand<i64, "Id">'
type Id = Brand<i64, "Id">;
function f(b: Mut<{ id: i64 }>): void {
  b.id = 250;
}
function main(): void {
  let b: { id: Id } = { id: 5 as Id };
  f(b);
  console.log(b);
}

// case: refined_field_kept_beside_a_write
// expect: 5 255
type Low = i64 & Range<0, 100>;
function g(b: Mut<{ n: i64 }>): void {
  b.n += 250;
}
function f(b: Mut<{ v: i64; n: i64 }>): void {
  b.n = b.v;
  g(b);
}
function main(): void {
  let b: { v: Low; n: i64 } = { v: 5 as Low, n: 1 };
  f(b);
  console.log(b.v, b.n);
}

// case: refined_elements_reordered_through_mut
// expect: 1 2
// expect: 0
type Low = i64 & Range<0, 100>;
function f(b: Mut<{ xs: i64[]; m: Map<string, i64> }>): void {
  b.xs.sort((x, y) => x - y);
  b.xs.pop();
  b.m.delete("a");
}
function main(): void {
  let b: { xs: Low[]; m: Map<string, Low> } = {
    xs: [3 as Low, 1 as Low, 2 as Low],
    m: new Map([["a", 1 as Low]]),
  };
  f(b);
  console.log(b.xs[0], b.xs[1]);
  console.log(b.m.size);
}

// case: refined_fields_written_as_themselves
// expect: 7 8 9 4
type Low = i64 & Range<0, 100>;
type Id = Brand<i64, "Id">;
function f(b: Mut<{ v: Low; xs: Low[]; id: Id }>, n: i64): void {
  b.v = n as Low;
  b.xs.push(1 as Low);
  b.xs[0] = 8 as Low;
  b.id = 9 as Id;
}
function main(): void {
  let b: { v: Low; xs: Low[]; id: Id; k: i64 } = { v: 5 as Low, xs: [], id: 1 as Id, k: 4 };
  f(b, 7);
  console.log(b.v, b.xs[0], b.id, b.k);
}

// case: refined_copy_changed_as_its_base
// expect: 250
type Low = i64 & Range<0, 100>;
function f(b: { v: i64 }): i64 {
  let c: { v: i64 } = b;
  c.v = 250;
  return c.v;
}
function main(): void {
  const b: { v: Low } = { v: 5 as Low };
  console.log(f(b));
}

// case: refinement_union_beside_owned
// expect: 1 250
// expect: abc 1
// expect: abc [ 1 ] 250
// expect: [ { m: [ 1 ], q: 250 }, 5 ]
// expect: Unexpected token } in JSON at position 18
// expect: expected i64 & Range<0, 150> | i64 & Range<200, 300> at $[1].q
type Age = i64 & Range<0, 150>
type Hi = i64 & Range<200, 300>
type Name = string & MinLength<2>
type Q = { m: i64[]; q: Age | Hi }
function failure<T>(text: string): string {
  try {
    const v = JSON.parse<T>(text)
    return JSON.stringify(v)
  } catch (e) {
    return e.message
  }
}
function main() throws JsonError {
  const v = JSON.parse<{ z: { k: Age | Hi }; a: Q }>('{"a":{"m":[2],"q":1},"z":{"k":5},"a":{"m":[1],"q":250}}')
  console.log(v.a.m.length, v.a.q)
  const n = JSON.parse<{ a: { m: i64; q: Name | string } }>('{"a":{"m":1,"q":"abc"}}')
  console.log(n.a.q, n.a.m)
  const f = JSON.parse<{ f: FixedArray<Q, 1>; o?: Q; s: Name | string }>('{"f":[{"m":[1],"q":250}],"s":"abc"}')
  console.log(f.s, f.f[0].m, f.f[0].q)
  console.log(JSON.parse<[Q, (Age | Hi)?]>('[{"m":[1],"q":250},5]'))
  console.log(failure<{ a: Q }>('{"a":{"m":[1],"q":}}'))
  console.log(failure<Q[]>('[{"m":[1],"q":1},{"m":[1],"q":170}]'))
}

// case: refinement_union_carried
// expect: { m: [ 1 ], q: 25 } 250
// expect: { m: [ 1 ], q: 25 } 25
// expect: { m: [ 1 ], q: 25 }
// expect: [ { m: [ 1 ], q: 25 }, { m: [ 1 ], q: 25 } ]
// expect: { m: [ 1 ], q: 25 }
// expect: { m: [ 1 ], q: 25 }
// expect: { m: [ 1 ], q: 25 } 25
// expect: { m: [ 1 ], q: 25 }
type Age = i64 & Range<0, 150>
type Hi = i64 & Range<200, 300>
type Q = { m: i64[]; q: Age | Hi }
interface Holder {
  held: Q
  swap(v: Q): Q
  later(v: Age | Hi): Promise<Age | Hi>
}
class One implements Holder {
  held: Q
  constructor(held: Q) { this.held = held }
  swap(v: Q): Q { return v }
  async later(v: Age | Hi): Promise<Age | Hi> { await sleep(1); return v }
}
function made(): Q {
  const q: Age = 25
  return { m: [1], q }
}
async function get(ms: i64): Promise<Q> {
  await sleep(ms)
  return made()
}
async function* each(): AsyncGenerator<Q> {
  yield made()
}
async function main() {
  const calls: ((v: Q, n: Age | Hi) => Age | Hi)[] = [(v, n) => { console.log(v, n); return v.q }]
  for (const call of calls) {
    const high: Hi = 250
    const got = call(made(), high)
    console.log(made(), got)
  }
  const holders: Dyn<Holder>[] = [new One(made())]
  for (const holder of holders) console.log(holder.swap(made()))
  console.log(await Promise.all([get(1), get(2)]))
  const [first, second]: [Promise<Q>, Promise<Q>] = [get(1), get(50)]
  console.log(await Promise.race([first, second]))
  for (const o of await Promise.allSettled([get(1)])) if (o.status === "fulfilled") console.log(o.value)
  for (const holder of holders) {
    const q: Age = 25
    console.log(holder.held, await holder.later(q))
  }
  let stored: Dyn<AsyncGenerator<Q>> = each()
  for await (const v of stored) console.log(v)
}

// case: refinement_union_received
// expect: 250 3
// expect: { value: 250 }
// expect: [ 25, 'x' ]
// expect: 250 250 null
// A union of refinements is read out of a channel, and settles a promise, as the base it is held as.
type Age = i64 & Range<0, 150>;
type Hi = i64 & Range<200, 300>;
async function main(): Promise<void> throws Error {
  const c = new Channel<Age | Hi>(2);
  await c.send(250 as Hi);
  await c.send(3 as Age);
  const [a, b] = await Promise.all([c.receive(), c.receive()]);
  console.log(a, b);
  const held = new Channel<{ value: Age | Hi }>(1);
  await held.send({ value: 250 as Hi });
  console.log(await held.receive());
  const pair = new Channel<[Age | Hi, string]>(1);
  await pair.send([25 as Age, "x"]);
  console.log(await pair.receive());
  const made = await new Promise<Age | Hi>((ok) => { ok(250 as Hi); });
  const d = Promise.withResolvers<Age | Hi>();
  d.resolve(250 as Hi);
  c.close();
  console.log(made, await d.promise, await c.receive());
}

// case: refinement_union_generator_result
// expect: { done: false, value: 25 }
// expect: in 250
// expect: { done: true, value: 250 }
// expect: { done: true, value: 7 }
// What a generator returns, and what `return(v)` hands it, is held in its frame as its base too.
type Age = i64 & Range<0, 150>;
type Hi = i64 & Range<200, 300>;
function* ages(): Generator<Age | Hi, Age | Hi, Age | Hi> {
  const sent = yield 25 as Age;
  console.log("in", sent);
  return sent;
}
function main(): void {
  let g = ages();
  console.log(g.next(3 as Age));
  console.log(g.next(250 as Hi));
  let stopped = ages();
  stopped.next(3 as Age);
  console.log(stopped.return(7 as Age));
}

// case: refinement_generic_json_class
// expect: [ 1, 2 ] 2
// expect: Map(1) { 'a' => 7 } 7
// expect: [ 'x', 'y' ] y
// expect: 9
// A generic function reading JSON into a generic class of its own type parameter lays the class out
// as each caller's type is held.
type Low = i64 & Range<0, 9>;
type Id = Brand<string, "Id">;
@derive(Json)
class C<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
}
function read<T>(s: string): C<T> throws JsonError {
  return JSON.parse<C<T>>(s);
}
function main(): void throws JsonError {
  const lows = read<Low[]>('{"v":[1,2]}');
  console.log(lows.v, lows.v[1]);
  const byName = read<Map<string, Low>>('{"v":{"a":7}}');
  console.log(byName.v, byName.v.get("a"));
  const ids = read<Id[]>('{"v":["x","y"]}');
  console.log(ids.v, ids.v[1]);
  console.log(read<Low>('{"v":9}').v);
}

// case: refinement_failed_reads_free
// expect: fields kept nothing
// expect: a union kept nothing
// expect: brands kept nothing
// expect: a fixed array kept nothing
// expect: a tuple kept nothing
// expect: a class kept nothing
// expect: a query kept nothing
// A read that fails, or finds a key twice, frees the refined and branded strings it had read, and
// the text they are parts of.
import process from "node:process";
type Name = string & MaxLength<5000>;
type Two = string & MinLength<2>;
type Id = Brand<string, "Id">;
@derive(Json)
class C {
  v: Name;
  w: i64;
  constructor(v: Name) {
    this.v = v;
    this.w = 0;
  }
}
function grown(what: string, read: () => void): void {
  let before: i64 = 0;
  for (let i = 0; i < 1100; i++) {
    if (i === 100) before = process.memoryUsage().heapUsed;
    read();
  }
  const grew = process.memoryUsage().heapUsed - before;
  console.log(what, grew < 1000000 ? "kept nothing" : `kept ${grew} bytes`);
}
function bad<T>(text: string): void {
  try {
    JSON.parse<T>(text);
    console.log("read", text.length);
  } catch (e) {
    return;
  }
}
function long(): string {
  return "x".repeat(4000);
}
function cut(): string {
  return `{"v":"${long()}","w":`;
}
function twice(): string {
  return `{"v":"${long()}","v":"${long()}","w":"no"}`;
}
function main(): void {
  grown("fields", () => {
    bad<{ v: Name; w: i64 }>(cut());
    bad<{ v: Name; w: i64 }>(twice());
  });
  grown("a union", () => {
    bad<{ v: Name | Two | null; w: i64 }>(cut());
    bad<{ v: Name | i64; w: i64 }>(twice());
  });
  grown("brands", () => {
    bad<{ v: Id; w: i64 }>(cut());
    bad<{ v: Name | Id; w: i64 }>(twice());
  });
  grown("a fixed array", () => bad<FixedArray<Name, 2>>(`["${long()}",5]`));
  grown("a tuple", () => bad<[Name, i64]>(`["${long()}","no"]`));
  grown("a class", () => {
    bad<C>(cut());
    bad<C>(twice());
  });
  grown("a query", () => {
    try {
      const q = new Request(`http://h/?v=${long()}&w=300`).query<{ v: Name; w: u8 }>();
      console.log("read", q.w);
    } catch (e) {
      return;
    }
  });
}

// case: refinement_converted_and_kept
// expect: name 1 name 1
// expect: 2 2
// expect: [ 'name 3', 'id 3' ] name 3
// expect: { n: 'name 4', t: 'id 4' }
// expect: { n: 'name 1', t: 'id 1' }
// A refined or branded string goes into a union of plain types, and out again, with one owner.
type Name = string & MaxLength<60>;
type Id = Brand<string, "Id">;
type Plain = { n: string | i64; t: string | i64 };
function name(i: i64): Name | i64 {
  return i === 2 ? i : (`name ${i}` as Name);
}
function shown(i: i64): void {
  const held = name(i);
  const wide: string | i64 = held;
  const again: string | i64 | null = name(i);
  console.log(wide, again);
}
function main(): void {
  shown(1);
  shown(2);
  let all: (string | i64)[] = [];
  all.push(name(3));
  all.push("id 3" as Id);
  console.log(all, all[0]);
  let plain: Plain = { n: name(4), t: "id 4" as Id };
  console.log(plain);
  plain = { n: name(1), t: "id 1" as Id };
  console.log(plain);
}

// case: refined_choice_cast_and_lent
// Strings join as a 'string', but a side of each choice here already holds to the refinement.
// expect: ab
// expect: zz
// expect: ab
// expect: cd
// expect: zz [ 'cd' ] 7
type Name = string & MinLength<1>;
type Low = i64 & Range<1, 100>;
function show(x: Ref<Name>): void {
  console.log(x);
}
function f(a: Name, b: Name, n: Low, k: i64): void {
  show((k > 0 ? a : ("zz" as Name)) as Name);
  show((k > 1 ? a : ("zz" as Name)) as Name);
  show(((k > 0 ? a : b) as Name) as Name);
  show((k > 1 ? a : k > 2 ? a : b) as Name);
  const z: Name = (k > 1 ? a : ("zz" as Name)) as Name;
  const m: Low = (k > 0 ? n : (3 as Low)) as Low;
  console.log(z, [(k > 1 ? a : b) as Name], m);
}
function main(): void {
  f("ab" as Name, "cd" as Name, 7 as Low, process.argv.length > 90 ? 2 : 1);
}

// case: refined_choice_checked_and_lent
// A side that may not hold to the refinement is checked, and what is lent is the checked value.
// expect: ab
// expect: s1
// expect: yy
// panic: 'as string & MinLength<1>' failed
type Name = string & MinLength<1>;
function show(x: Ref<Name>): void {
  console.log(x);
}
function f(a: Name, c: string, empty: string, k: i64): void {
  show((k > 0 ? a : c) as Name);
  show((k > 1 ? a : c) as Name);
  show((k > 1 ? "zz" : "yy") as Name);
  show((k > 0 ? empty : c) as Name);
}
function main(): void {
  f("ab" as Name, "s1", "", process.argv.length > 90 ? 2 : 1);
}

// case: refined_choice_checked_and_kept
// error: 'z' would keep borrowing this temporary, which is gone once its statement ends
type Name = string & MinLength<1>;
function f(a: string, b: string, k: i64): void {
  const z: Ref<Name> = (k > 0 ? a : b) as Name;
  console.log(z);
}
function main(): void {
  f("a", "b", process.argv.length as i64);
}

// case: refined_statement_cast_checked
// A cast nothing takes the value of is checked too, whatever it is written under.
// expect: before
// panic: 'as string & MinLength<1>' failed
type Name = string & MinLength<1>;
function check(s: string, k: i64): void {
  match (k) {
    case 9 => "none",
    case _ => s,
  } as Name;
}
function main(): void {
  console.log("before");
  check("", process.argv.length > 90 ? 9 : 1);
}

// case: refined_statement_cast_checked_under_satisfies
// expect: before
// panic: 'as string & MinLength<1>' failed
type Name = string & MinLength<1>;
function check(s: string, k: i64): void {
  match (k) {
    case 9 => "none",
    case _ => s,
  } as Name satisfies string;
}
function main(): void {
  console.log("before");
  check("", process.argv.length > 90 ? 9 : 1);
}

// case: refined_statement_cast_checked_under_void
// expect: before
// panic: 'as string & MinLength<1>' failed
type Name = string & MinLength<1>;
function check(s: string, k: i64): void {
  void (match (k) {
    case 9 => "none",
    case _ => s,
  } as Name);
}
function main(): void {
  console.log("before");
  check("", process.argv.length > 90 ? 9 : 1);
}

// case: refined_statement_cast_checked_in_unsafe
// expect: before
// panic: 'as string & MinLength<1>' failed
type Name = string & MinLength<1>;
function check(s: string, k: i64): void {
  unsafe {
    match (k) {
      case 9 => "none",
      case _ => s,
    } as Name;
  }
}
function main(): void {
  console.log("before");
  check("", process.argv.length > 90 ? 9 : 1);
}

// case: refined_statement_cast_checked_under_another
// expect: before
// panic: 'as string & MinLength<1>' failed
type Name = string & MinLength<1>;
function check(s: string, k: i64): void {
  match (k) {
    case 9 => "none",
    case _ => s,
  } as Name as string;
}
function main(): void {
  console.log("before");
  check("", process.argv.length > 90 ? 9 : 1);
}

// case: refined_literal_beside_a_refinement
// A literal is the type the cast makes it, beside a refinement of a type that isn't an i64.
// expect: 100 5
// expect: 100 5
// expect: 100 5
// expect: 60000 7
// expect: 9.5 2.5
// expect: 3 2.5
// expect: -4 6
// expect: none ab
// expect: 100 7
// expect: 100
type Low = u8 & Range<1, 100>;
type Wide = u32 & Range<1, 100000>;
type Ratio = f32 & Range<1, 10>;
type Near = i8 & Range<-5, 100>;
type Name = string & MinLength<1>;
type Id = Brand<u64, "Id">;
function nullish(u: Low | null): Low {
  return (u ?? 100) as Low;
}
function matched(k: i64, v: Low): Low {
  return match (k) {
    case 1 => 100,
    case _ => v,
  } as Low;
}
function either(k: i64, u: Low | null): Low {
  return (k > 1 ? u : 100) as Low;
}
function product(u: Wide | null): Wide {
  return (u ?? 60 * 1000) as Wide;
}
function ratio(u: Ratio | null): Ratio {
  return (u ?? 9.5) as Ratio;
}
function whole(u: Ratio | null): Ratio {
  return (u ?? 3) as Ratio;
}
function near(u: Near | null): Near {
  return (u ?? -4) as Near;
}
function name(u: Name | null, k: i64): Name {
  return (k > 1 ? u : "none") as Name;
}
function id(u: Id | null): Id {
  return (u ?? 100) as Id;
}
function show(x: Ref<Low>): void {
  console.log(x);
}
function run(k: i64, none: Low | null): void {
  console.log(nullish(none), nullish(5 as Low));
  console.log(matched(k, 5 as Low), matched(k + 1, 5 as Low));
  console.log(either(k, none), either(k + 1, 5 as Low));
  console.log(product(null), product(7 as Wide));
  console.log(ratio(null), ratio(2.5 as Ratio));
  console.log(whole(null), whole(2.5 as Ratio));
  console.log(near(null), near(6 as Near));
  console.log(name(null, k), name("ab" as Name, k + 1));
  console.log(id(null), id(7 as Id));
  show((none ?? 100) as Low);
}
function main(): void {
  run(process.argv.length > 90 ? 2 : 1, null);
}

// case: refined_literal_beside_a_refinement_checked
// expect: 100
// panic: 'as u8 & Range<1, 100>' failed: the value is not an integer from 1 to 100
type Low = u8 & Range<1, 100>;
function f(u: Low | null, k: i64): Low {
  return (u ?? (k > 1 ? 100 : 101)) as Low;
}
function g(u: Low | null): Low {
  return (u ?? 101) as Low;
}
function main(): void {
  console.log(f(null, process.argv.length > 90 ? 1 : 2));
  console.log(g(null));
}

// case: refined_literal_never_fits
// error: '300' doesn't fit in 'u8', which holds 0 to 255
type Low = u8 & Range<1, 100>;
function f(u: Low | null): Low {
  return (u ?? 300) as Low;
}
function main(): void {
  console.log(f(null));
}

// case: refined_or_else_choice_with_literal
// expect: lit
// expect: abcdefghij1
// expect: given
// expect: in
// expect: abcdefghij1!
// expect: 9 4 7
// expect: 9 20
type Short = string & MaxLength<60>;
type Percent = u8 & Range<0, 100>;

function text(u: Short | null, c: boolean, v: Short): string {
  return u ?? (c ? "lit" : v);
}

function nested(u: Short | null, c: boolean, d: boolean, v: Short): string {
  return `${u ?? (c ? (d ? "in" : v) : "out")}`;
}

function percent(u: Percent | null, c: boolean): Percent {
  return (u ?? (c ? null : 4) ?? 9) as Percent;
}

function given(u: Percent | null, c: boolean, n: u8): Percent {
  return (u ?? (c ? null : n) ?? 9) as Percent;
}

function main(): void {
  const v = `${"abcdefghij"}${process.argv.length > 0 ? 1 : 2}` as Short;
  console.log(text(null, true, v));
  console.log(text(null, false, v));
  console.log(text("given" as Short, true, v));
  console.log(nested(null, true, true, v));
  console.log(nested(null, true, false, v) + "!");
  console.log(percent(null, true), percent(null, false), percent(7 as Percent, true));
  console.log(given(null, true, 200), given(null, false, 20));
}

// case: refinement_cast_away_beside_literal
// expect: 4 7
// expect: 5 200 7
// expect: 9 -4 7
// expect: -4 8
// expect: 7 -4 200
// expect: 20 7 20.5 3 2
// expect: 1.5 2
// expect: lit in given
type Percent = i32 & Range<0, 100>;
type Small = u8 & Range<0, 100>;
type Ratio = f64 & Range<0, 10>;
type Narrow = f32 & Range<0, 10>;
type Short = string & MaxLength<60>;

function plain(u: Percent | null): i32 {
  return (u ?? 4) as i32;
}

function chosen(u: Small | null, c: boolean): u8 {
  return (u ?? (c ? 5 : 200)) as u8;
}

function absent(u: Percent | null, c: boolean): i32 {
  return (u ?? (c ? null : -4) ?? 9) as i32;
}

function negative(u: Percent | null): i32 {
  return (u ?? -4) as i32;
}

function matched(k: i64, p: Percent): i32 {
  return (match (k) {
    case 0 => p,
    case 1 => -4,
    case _ => 200,
  }) as i32;
}

function ratio(u: Ratio | null): f64 {
  return (u ?? 20) as f64;
}

function ratioOf(u: Ratio | null, c: boolean): f64 {
  return (u ?? (c ? 20.5 : 3)) as f64;
}

function narrow(u: Narrow | null): f32 {
  return (u ?? 1.5) as f32;
}

function text(u: Short | null, c: boolean): string {
  return (u ?? (c ? "lit" : null) ?? "in") as string;
}

function main(): void {
  console.log(plain(null), plain(7 as Percent));
  console.log(chosen(null, true), chosen(null, false), chosen(7 as Small, true));
  console.log(absent(null, true), absent(null, false), absent(7 as Percent, true));
  console.log(negative(null), negative(8 as Percent));
  console.log(matched(0, 7 as Percent), matched(1, 7 as Percent), matched(2, 7 as Percent));
  console.log(ratio(null), ratio(7 as Ratio), ratioOf(null, true), ratioOf(null, false), ratioOf(2 as Ratio, true));
  console.log(narrow(null), narrow(2 as Narrow));
  console.log(text(null, true), text(null, false), text("given" as Short, true));
}

// case: nullish_refined_string_and_nested_number_literal
// expect: lit hi 4 9 7
type ShortText = string & MaxLength<60>;
type SmallU8 = u8 & Range<0, 20>;
function pickText(u: ShortText | null): ShortText {
  return u ?? "lit";
}
function pickNested(u: SmallU8 | null, c: boolean): SmallU8 {
  return u ?? (c ? null : 4) ?? 9;
}
function main(): void {
  console.log(
    pickText(null),
    pickText("hi" as ShortText),
    pickNested(null, false),
    pickNested(null, true),
    pickNested(7 as SmallU8, true),
  );
}

// case: narrowed_nullable_field_reassigned_with_own_read
// expect: 6 11
type Low = i64 & Range<0, 100>;
type Holder = { v: Low | null; n: i64 | null };
function bump(h: Mut<Holder>): void {
  if (h.v !== null) h.v = (h.v + 1) as Low;
  if (h.n !== null) h.n = h.n + 1;
}
function main(): void {
  let h: Holder = { v: 5 as Low, n: 10 };
  bump(h);
  console.log(h.v ?? -1, h.n ?? -1);
}

// case: choice_plain_and_refined_usable_as_plain
// expect: x a
// expect: 6 11
type ShortStr = string & MaxLength<10>;
type SmallNum = i64 & Range<0, 100>;
function pickStr(c: boolean, v: ShortStr): string {
  let out: string[] = [];
  for (const x of c ? ["x"] : [v]) out.push(x);
  return out.join(",");
}
function pickNum(c: boolean, n: i64, v: SmallNum): i64 {
  const k = c ? n : v;
  return k + 1;
}
function main(): void {
  console.log(pickStr(true, "a" as ShortStr), pickStr(false, "a" as ShortStr));
  console.log(pickNum(true, 5, 10 as SmallNum), pickNum(false, 5, 10 as SmallNum));
}

// case: recursive_object_with_refined_field_holds_self
// expect: 5 3
type LowNum = i64 & Range<0, 10>;
type RecLow = { v: LowNum; next: RecLow | null };
function main(): void {
  const c: RecLow = { v: 3 as LowNum, next: null };
  const b: RecLow = { v: 5 as LowNum, next: c };
  console.log(b.v, b.next!.v);
}

// case: refined_recursive_literal_flatmap_iterable_default
// expect: 1 2
// expect: 2,3
// expect: 2
// expect: 5
type LowR = i64 & Range<0, 10>;
type RNode = { v: LowR; next: RNode | null };
function countIter(xs: Ref<Iterable<LowR>>): i64 {
  let n: i64 = 0;
  for (const _ of xs) n++;
  return n;
}
function main(): void {
  const node: RNode = { v: 1 as LowR, next: { v: 2 as LowR, next: null } };
  console.log(node.v, node.next!.v);
  const xs: i64[] = [1, 2];
  const ys: LowR[] = xs.flatMap((x) => [(x + 1) as LowR]);
  console.log(ys.map((y) => `${y}`).join(","));
  console.log(countIter([1 as LowR, 2 as LowR]));
  let x: LowR = 0 as LowR;
  const o: { x: LowR | null } = { x: null };
  ({ x = 5 as LowR } = o);
  console.log(x);
}

// case: refinement_as_before_await_runs_first
// error: E0801
type ShortCode = string & MaxLength<3>;
async function aid(s: string): Promise<string> {
  console.log("should-not-run");
  await sleep(1);
  return s;
}
async function main(): Promise<void> {
  const s = "toolong";
  const out = `${s as ShortCode}${await aid(s)}`;
  console.log(out);
}

// case: lent_plain_param_for_of_mut_and_partial_borrow
// expect: true true 2
type BrandId = Brand<string, "RowId">;
type Row = { id: BrandId; done: boolean };
type User = { id: BrandId; seen: boolean };
type Entry = { id: BrandId; n: i64 };
function touch(u: Mut<{ seen: boolean }>): void {
  u.seen = true;
}
function markAll<T extends { rows: { id: string; done: boolean }[]; user: { id: string; seen: boolean }; m: Map<string, { id: string; n: i64 }> }>(
  t: Mut<T>,
): void {
  for (const r of mut t.rows) r.done = true;
  touch(t.user);
  t.m.get("k")!.n += 1;
}
function main(): void {
  let m = new Map<string, Entry>();
  m.set("k", { id: "e1" as BrandId, n: 1 });
  let state = {
    rows: [{ id: "r1" as BrandId, done: false }],
    user: { id: "u1" as BrandId, seen: false },
    m,
  };
  markAll(state);
  console.log(state.rows[0]!.done, state.user.seen, state.m.get("k")!.n);
}

// case: lent_plain_param_map_get_refined_write_refused
// error: E0101
type BrandId2 = Brand<string, "RowId2">;
type Entry2 = { id: BrandId2; n: i64 };
function badWrite<T extends { m: Map<string, { id: string; n: i64 }> }>(
  t: Mut<T>,
): void {
  t.m.get("k")!.id = "bad";
}
function main(): void {
  let m = new Map<string, Entry2>();
  m.set("k", { id: "e1" as BrandId2, n: 1 });
  let state = { m };
  badWrite(state);
}
