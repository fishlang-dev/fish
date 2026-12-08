// `return f(x)` in tail position compiled as LLVM's `musttail` call when the callee takes and gives
// the caller's own scalar types and nothing is left to drop after it.

// case: tail_calls_recursion
// A tail call reuses its frame, so recursion a hundred million deep runs in a dev build.
// expect: 5000000050000000
// expect: true
function sum(n: i64, acc: i64): i64 {
  if (n === 0) return acc;
  return sum(n - 1, acc + n);
}
function isEven(n: i64): boolean {
  if (n === 0) return true;
  return isOdd(n - 1);
}
function isOdd(n: i64): boolean {
  if (n === 0) return false;
  return isEven(n - 1);
}
function main() {
  console.log(sum(100000000, 0));
  console.log(isEven(100000000));
}

// case: tail_calls_ir
// mode: llvm
// ir: musttail call i64 @"fsh.sum"(i64
// ir: musttail call i1 @"fsh.isOdd"(i64
function sum(n: i64, acc: i64): i64 {
  if (n === 0) return acc;
  return sum(n - 1, acc + n);
}
function isEven(n: i64): boolean {
  if (n === 0) return true;
  return isOdd(n - 1);
}
function isOdd(n: i64): boolean {
  if (n === 0) return false;
  return isEven(n - 1);
}
function main() {
  console.log(sum(10, 0), isEven(4));
}

// case: tail_calls_other_prototype
// A callee taking other parameters than the caller's is an ordinary call.
// mode: llvm
// ir: call i64 @"fsh.add"(i64
// ir-not: musttail
function add(a: i64, b: i64): i64 {
  return a + b;
}
function inc(n: i64): i64 {
  return add(n, 1);
}
function main() {
  console.log(inc(1));
}

// case: tail_calls_drop_after
// A string the caller owns is dropped after the call, so the call stays ordinary.
// mode: llvm
// ir-not: musttail
function count(n: i64, s: string): i64 {
  const t = s + "!";
  if (n === 0) return t.length as i64;
  return count(n - 1, t);
}
function main() {
  console.log(count(3, "a"));
}
