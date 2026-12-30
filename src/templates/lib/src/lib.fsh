// {{name}}: a Fish library package.

// Clamps `value` into the inclusive range `[lo, hi]`.
export function clamp(value: i64, lo: i64, hi: i64): i64 {
  if (value < lo) return lo;
  if (value > hi) return hi;
  return value;
}

// The greatest common divisor of `a` and `b`.
export function gcd(a: i64, b: i64): i64 {
  let x = a < 0 ? -a : a;
  let y = b < 0 ? -b : b;
  while (y !== 0) {
    const r = x % y;
    x = y;
    y = r;
  }
  return x;
}

// The sum of integers from 1 through `n` (0 for `n <= 0`).
export function sumTo(n: i64): i64 {
  let total: i64 = 0;
  for (let i: i64 = 1; i <= n; i++) total += i;
  return total;
}
