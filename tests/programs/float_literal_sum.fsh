// case: reduce_float_literal
// Whole-number literals starting a reduce or reduceRight over floats take the element's float type
// when combined with it, while counting and integer reductions stay i64.
function main() {
  const prices: number[] = [1.5, 2.5, 3.0];
  const sum = prices.reduce((a, b) => a + b, 0);
  const sumRight = prices.reduceRight((a, b) => a + b, 0);
  const negZero = prices.reduce((a, b) => a + b, -0);
  const prod = prices.reduce((a, b) => a * b, 1);
  const peak = prices.reduce((a, b) => Math.max(a, b), 0);
  const count: i64 = prices.reduce((n, p) => (p > 2.0 ? n + 1 : n), 0);

  const floats32: f32[] = [1.5, 2.5];
  const sum32: f32 = floats32.reduce((a, b) => a + b, 0);
  const sum32Right: f32 = floats32.reduceRight((a, b) => a + b, 0);

  const ints: i64[] = [1, 2, 3];
  const intSum: i64 = ints.reduce((a, b) => a + b, 0);

  console.log(sum, sumRight, negZero, prod, peak, count);
  console.log(sum32, sum32Right, intSum);
}
// expect: 7 7 7 11.25 3 2
// expect: 4 4 6

// case: let_literal_float_sum
// An unannotated let initialized from a whole-number literal takes the float type of its first
// float use, while integer-only uses keep i64.
function main() {
  const prices: number[] = [1.5, 2.5, 3.0];
  let total = 0;
  for (const p of prices) total += p;

  let rem = 10;
  rem -= 2.5;

  let prod = 1;
  prod *= 2.5;

  let quot = 9;
  quot /= 2.0;

  let added = 0;
  added = added + 1.5;

  let replaced = 0;
  replaced = 3.5;

  const floats32: f32[] = [1.25, 2.75];
  let total32 = 0;
  for (const p of floats32) total32 += p;
  const check32: f32 = total32;

  let n = 0;
  n += 1;
  const checkInt: i64 = n;

  console.log(total, rem, prod, quot, added, replaced);
  console.log(check32, checkInt);
}
// expect: 7 7.5 2.5 4.5 1.5 3.5
// expect: 4 1

// case: let_annotated_i64_float_add_error
// An explicit i64 annotation is not widened to a float.
function main() {
  let n: i64 = 0;
  n += 1.5;
  console.log(n);
}
// error: operator '+' can't mix 'i64' and 'number'

// case: let_fixed_i64_then_float_error
// Once an earlier use fixes an unannotated let to i64, a later float use still fails.
function takeI64(x: i64): i64 {
  return x;
}
function main() {
  let n = 0;
  console.log(takeI64(n));
  n += 1.5;
  console.log(n);
}
// error: E0111

// case: reduce_annotated_i64_acc_error
// An explicitly annotated i64 accumulator is not widened to a float.
function main() {
  const prices: number[] = [1.5, 2.5];
  console.log(prices.reduce((a: i64, b) => a + b, 0));
}
// error: operator '+' can't mix 'i64' and 'number'
