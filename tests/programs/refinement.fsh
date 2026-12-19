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
