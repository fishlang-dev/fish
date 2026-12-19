// case: main_params
function main(a: i64) {  // error: main() takes no parameters
}
// case: main_returns
function main() {  // error: main() returns nothing or an i32 exit code
  return 1
}
// case: main_returns_string
function main(): string {  // error: main() returns nothing or an i32 exit code
  return "no"
}
// case: main_exit_code_zero
function main(): i32 {
  console.log("ran")
  return 0
}
// expect: ran
// case: main_async_exit_code_zero
async function main(): Promise<i32> {
  console.log("ran")
  return 0
}
// expect: ran
// case: main_throwing_exit_code
class Oops extends Error {}
function main(): i32 throws Oops {
  console.log("ran")
  throw new Oops("bad")
}
// expect: ran
// fails: bad
