// case: recursive_arrow_local
// expect: 120
function main() {
  const fact = (n: i64): i64 => (n <= 1 ? 1 : n * fact(n - 1));
  console.log(fact(5));
}
// case: recursive_arrow_block_body
// expect: 55
function main() {
  const fib = (n: i64): i64 => {
    if (n < 2) return n;
    return fib(n - 1) + fib(n - 2);
  };
  console.log(fib(10));
}
// case: recursive_arrow_captures
// expect: 32
function main() {
  const base = 2;
  const pow = (n: i64): i64 => (n === 0 ? 1 : base * pow(n - 1));
  console.log(pow(5));
}
// case: recursive_arrow_needs_return_type
// error: 'fact' calls itself, so its return type has to be written
function main() {
  const fact = (n: i64) => (n <= 1 ? 1 : n * fact(n - 1));
  console.log(fact(5));
}
