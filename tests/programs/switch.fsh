// case: switch
function name(n: i64): i64 {
  switch (n) {
    case 1:
      print("one")
    case 2:
      print("one or two")
      break
    default:
      print("other")
    case 3:
      print("three or other")
  }
  return n
}

function sign(n: i64): i64 {
  switch (n > 0) {
    case true:
      return 1
    default:
      return 0
  }
}

function main() {
  name(1)
  name(2)
  name(3)
  name(4)
  let seen = 0
  for (let i = 0; i < 3; i++) {
    switch (i) {
      case 1:
        break
      default:
        seen++
    }
  }
  print("seen", seen)
  // The discriminant runs once, though two cases test it.
  switch (name(7)) {
    case 5:
    case 6:
      print("no")
  }
  switch (2) {}
  print(sign(5), sign(-5))
  switch (1) {
    case 1:
      const inner = 10
    case 2:
      print("shared scope")
  }
}
// expect: one
// expect: one or two
// expect: one or two
// expect: three or other
// expect: other
// expect: three or other
// expect: seen 2
// expect: other
// expect: three or other
// expect: 1 0
// expect: shared scope
// case: switch_case_scope
function f(n: i64): i64 {
  switch (n) {
    case 1:
      const inner = 10
    case 2:
      return inner + 1
  }
  return 0
}

function main() {
  print(f(2))
}
// error: 'inner' is declared in another case of this switch, which jumping straight here skips; declare it before the switch
// case: switch_case_scope_own
function f(n: i64): i64 {
  switch (n) {
    case 1:
      const inner = 10
      return inner + 1
    case 2: {
      const inner = 20
      return inner
    }
  }
  return 0
}

function main() {
  print(f(1), f(2), f(3))
}
// expect: 11 20 0
// case: switch_case_scope_shorthand
function f(n: i64): i64 {
  switch (n) {
    case 1:
      let x = 1
      return x
    case 2:
      const o = { x }
      return o.x
  }
  return 0
}

function main() {
  print(f(2))
}
// error: 'x' is declared in another case of this switch, which jumping straight here skips; declare it before the switch
// case: switch_case_type
function main() {
  switch (1) {
    case true:
      print("no")
  }
}
// error: type 'boolean' is not comparable to type 'i64'
// case: switch_default_twice
function main() {
  switch (1) {
    default:
    default:
  }
}
// error: a 'switch' can have only one 'default'
// case: switch_literal_discriminant
function main() {
  const lim: u8 = 1;
  const big: u16 = 1;
  switch (1) { case big: console.log("big"); break; case lim: console.log("lim"); break; default: console.log("none"); }
}
// error: type 'u16' is not comparable to type 'i64'
// case: switch_return
function f(n: i64): i64 {
  switch (n) {
    case 1:
      return 1
  }
}

function main() {
  print(f(1))
}
// error: not all code paths return a value
// case: switch_union_case
function main() {
  const d: "a" | "b" = "a"
  switch (d) {
    case "z":
      print(1)
  }
}
// error: type '"z"' is not comparable to type '"a" | "b"'
// case: switch_later_case_test_init
// error: 's'
// An assignment in a later switch case test does not initialize 's' for earlier cases (F-2441).
function main() {
  let s: string;
  switch (0) {
    case 0:
      console.log(s);
      break;
    case (s = "ok" + "!").length as i64:
      break;
  }
}
// case: switch_later_case_test_move_earlier_ok
// expect: ok!
// A move in a later switch case test does not reject reading the value in an earlier case (F-2441).
function take(s: string): i64 { return s.length as i64; }
function main() {
  let s = "ok" + "!";
  switch (0) {
    case 0:
      console.log(s);
      break;
    case take(s):
      break;
  }
}
// case: switch_break_release_ok
// expect: a!
// expect: b!
// Loans of references declared inside a switch case are released on break (F-2441).
function main() {
  let s = "a" + "!";
  switch (1) {
    case 1:
      const r: Ref<string> = s;
      console.log(r);
      break;
  }
  s = "b" + "!";
  console.log(s);
}
// case: switch_move_only_discriminant_mutated
// error: cannot change 'u' while the 'switch' is reading 'u'
// Mutating a move-only switch discriminant in a case test is rejected (F-2708).
@derive(Eq)
class Guard {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function mkStr(_: Guard | string): string { return "bye" + "!"; }
function main() {
  let u: Guard | string = "init" + "!";
  switch (u) {
    case mkStr((u = "bye" + "!")):
      break;
  }
}
// case: switch_move_only_body_mutate_ok
// expect: ok
// Mutating a move-only switch discriminant inside a case body is allowed once tests finish (F-2708).
@derive(Eq)
class Guard {
  n: i64;
  constructor(n: i64) { this.n = n; }
  [Symbol.dispose](this: Mut<this>): void {}
}
function main() {
  let u: Guard | string = "init" + "!";
  switch (u) {
    case "init!":
      u = "ok";
      break;
    default:
      break;
  }
  console.log(u);
}
// case: switch_exhaustive_return
// A switch whose cases cover every member of a union always runs one, so it counts as returning.
type Shape = { kind: "circle"; r: i64 } | { kind: "square"; s: i64 }
function area(x: Shape): i64 {
  switch (x.kind) {
    case "circle":
      return x.r * 3
    case "square":
      return x.s * x.s
  }
}
function name(s: "a" | "b"): string {
  switch (s) {
    case "a":
    case "b":
      return "letter"
  }
}
enum Color { Red, Green }
function hex(c: Color): string {
  switch (c) {
    case Color.Red:
      return "f00"
    case Color.Green:
      return "0f0"
  }
}
function yes(b: boolean): i64 {
  switch (b) {
    case true:
      return 1
    case false:
      return 0
  }
}
function main() {
  print(area({ kind: "circle", r: 2 }))
  print(area({ kind: "square", s: 3 }))
  print(name("b"))
  print(hex(Color.Green))
  print(yes(false))
}
// expect: 6
// expect: 9
// expect: letter
// expect: 0f0
// expect: 0
// case: switch_exhaustive_missing_member
function name(s: "a" | "b" | "c"): string {
  switch (s) {
    case "a":
      return "A"
    case "b":
      return "B"
  }
}
function main() {
  print(name("a"))
}
// error: not all code paths return a value
// case: switch_exhaustive_break
function name(s: "a" | "b"): string {
  switch (s) {
    case "a":
      return "A"
    case "b":
      break
  }
}
function main() {
  print(name("a"))
}
// error: not all code paths return a value
// case: switch_default_never
// A default after cases covering every member is reached by nothing, so the value there is never.
function name(s: "a" | "b"): string {
  switch (s) {
    case "a":
      return "A"
    case "b":
      return "B"
    default:
      const unseen: never = s
      return unseen
  }
}
function main() {
  print(name("b"))
}
// expect: B
// case: switch_default_never_missing
function name(s: "a" | "b" | "c"): string {
  switch (s) {
    case "a":
      return "A"
    case "b":
      return "B"
    default:
      const unseen: never = s
      return unseen
  }
}
function main() {
  print(name("b"))
}
// error: type '"c"' is not assignable to type 'never'

// case: switch_on_a_value_that_is_always_null
// expect: 2 1
// expect: 1 1
// expect: 1
// expect: null
// expect: null
// expect: null
function kind<T>(o: T | null): i64 {
  switch (o) {
    case null:
      return 1;
    default:
      return 2;
  }
}
function main(): void {
  console.log(kind<i64>(3), kind<i64>(null));
  console.log(kind<null>(null), kind<i64 | null>(null));
  console.log(kind<void>(undefined));
  const n = null;
  const m = null;
  switch (n) {
    case m:
      console.log("null");
      break;
    default:
      console.log("other");
  }
  for (const v of [n, m]) {
    switch (v) {
      default:
        console.log("other");
        break;
      case null:
        console.log("null");
    }
  }
}
