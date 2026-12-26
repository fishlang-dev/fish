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
