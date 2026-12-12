// Unbounded recursion ends as a panic does, with 101 and Rust's report, rather than a bare
// segfault; what was printed before it is still flushed.
// case: stack_overflow_main
// expect: before
// panic: thread 'main' has overflowed its stack
function down(n: i64): i64 {
  return down(n + 1) + 1;
}
function main() {
  console.log("before");
  console.log(down(0));
}

// spec: errors.panic implementation
// case: stack_overflow_async
// panic: thread 'worker' has overflowed its stack
function down(n: i64): i64 {
  return down(n + 1) + 1;
}
async function main(): Promise<void> {
  console.log(down(0));
}

// case: stack_overflow_deep_but_bounded
// expect: 100000
function down(n: i64): i64 {
  if (n === 0) return 0;
  return down(n - 1) + 1;
}
function main() {
  console.log(down(100000));
}
