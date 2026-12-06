// case: never_let_from_throw
// A never value is never read: code after a throw expression doesn't run.
function main() throws i64 {
  let x = throw 1
  let y: i64 = x
  print(y)
}
// fails: Error: 1
// case: never_conditional_of_throws
// A never value is never read: code after a throw expression doesn't run.
function f(c: boolean): i64 throws i64 {
  return c ? throw 1 : throw 2
}
function main() throws i64 { print(f(true)) }
// fails: Error: 1
// case: never_return_throw_in_void
// A never value is never read: code after a throw expression doesn't run.
function f(): void throws i64 { return throw 5 }
function main() throws i64 { f() }
// fails: Error: 5
// case: never_throw_in_union_return
// A never value is never read: code after a throw expression doesn't run.
function show(v: i64 | boolean): i64 { return typeof v === "number" ? v : 0 }
function f(c: boolean): i64 | boolean throws i64 {
  return c ? true : throw 1
}
function g(c: boolean): i64 | boolean throws i64 {
  if (c) return true
  return throw 2
}
function main() throws i64 { print(f(true)); print(show(throw 3)) }
// expect: true
// fails: Error: 3
// case: never_after_last_early_exit
// Once every member of a union has left early, the value is never.
type Shape = { kind: "circle"; r: i64 } | { kind: "square"; s: i64 }
function f(s: "a" | "b"): i64 {
  if (s === "a") return 1
  if (s === "b") return 2
  const unseen: never = s
  return unseen
}
function area(x: Shape): i64 {
  if (x.kind === "circle") return x.r * 3
  if (x.kind === "square") return x.s * x.s
  const unseen: never = x
  return unseen
}
function main() {
  print(f("b"))
  print(area({ kind: "square", s: 4 }))
}
// expect: 2
// expect: 16
// case: never_member_left
function f(s: "a" | "b" | "c"): i64 {
  if (s === "a") return 1
  if (s === "b") return 2
  const unseen: never = s
  return unseen
}
function main() { print(f("a")) }
// error: type '"c"' is not assignable to type 'never'
// case: never_assert_message
function f(s: "a" | "b"): i64 {
  if (s === "a") return 1
  if (s === "b") return 2
  assert(false, s)
  return 0
}
function main() { print(f("b")) }
// expect: 2
