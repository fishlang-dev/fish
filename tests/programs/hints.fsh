// `@inline` and `@cold` on functions, read as LLVM's inlining and cold attributes; the runtime's
// panics are declared cold, so every panic path is a cold path without a mark.

// case: hints_attributes
// mode: llvm
// ir: define internal i64 @"fsh.twice"(i64 %"x.arg") inlinehint
// ir: define internal i64 @"fsh.thrice"(i64 %"x.arg") alwaysinline
// ir: define internal i64 @"fsh.slow"(i64 %"x.arg") noinline cold
// ir: define internal void @"fsh.fail"(i64 %"code.arg") cold
// ir: declare void @fsh_rt_panic(ptr) noreturn cold
// ir: declare void @fsh_rt_panic_bounds(ptr, i64, i64) noreturn cold
@inline
function twice(x: i64): i64 {
  return x * 2;
}
@inline("always")
function thrice(x: i64): i64 {
  return x * 3;
}
@inline("never")
@cold
function slow(x: i64): i64 {
  return x - 1;
}
@cold
export function fail(code: i64) {
  console.log(code);
}
function main() {
  console.log(twice(1) + thrice(1) + slow(1));
  fail(1);
}

// case: hints_run
// A marked function runs as any other, in a dev and a release build.
// mode: release
// expect: 12
// expect: done
@inline("always")
function add(a: i64, b: i64): i64 {
  return a + b;
}
@cold
function report(s: string) {
  console.log(s);
}
function main() {
  console.log(add(5, 7));
  report("done");
}

// case: hints_bad_inline
// error: '@inline' takes "always" or "never", or nothing for a hint the optimizer may pass over
@inline("sometimes")
function f(): i64 {
  return 1;
}
function main() {
  console.log(f());
}

// case: hints_twice
// error: a function takes one '@inline' and one '@cold'
@inline
@inline("never")
function f(): i64 {
  return 1;
}
function main() {
  console.log(f());
}

// case: hints_not_a_function
// error: '@inline' and '@cold' mark a function with a body
@cold
interface Shape {
  area(): i64;
}
function main() {}

// case: hints_nested
// mode: llvm
// ir: define internal i64 @"fsh.main.closure0"(ptr %env, i64 %"x.arg") noinline cold
function main() {
  @inline("never")
  @cold
  function slow(x: i64): i64 {
    return x - 1;
  }
  console.log(slow(1));
}

// case: hints_declared
// error: '@inline' and '@cold' mark a function with a body
@cold
declare function abs(x: i32): i32;
function main() {}
