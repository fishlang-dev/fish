// Integer and float math beyond JavaScript's Math, imported as std:math.

// Bit operations on any integer type, as Rust's methods of the same names: the checker recognises
// each call and codegen gives it LLVM's intrinsic, so these bodies never run. The counts give a
// u32, and a rotation's amount is taken modulo the type's width.
export function countOnes<T>(x: T): u32 {
  while (true) {}
}
export function leadingZeros<T>(x: T): u32 {
  while (true) {}
}
export function trailingZeros<T>(x: T): u32 {
  while (true) {}
}
export function rotateLeft<T>(x: T, n: u32): T {
  while (true) {}
}
export function rotateRight<T>(x: T, n: u32): T {
  while (true) {}
}
export function swapBytes<T>(x: T): T {
  while (true) {}
}

// Integer math on i64, as Rust's num-integer gives it.

// A magnitude as an unsigned number, so i64's MIN has one.
function magnitude(x: i64): u64 {
  return x < 0 ? (0 as u64).wrappingSub(x as u64) : x as u64;
}

// The greatest common divisor of a and b, never negative, by Euclid's algorithm: gcd(0, 0) is 0.
// One that doesn't fit in an i64, as gcd(MIN, 0), panics.
export function gcd(a: i64, b: i64): i64 {
  let x = magnitude(a);
  let y = magnitude(b);
  while (y !== 0) {
    const r = x % y;
    x = y;
    y = r;
  }
  if (x > 9223372036854775807) panic("attempt to calculate gcd with overflow");
  return x as i64;
}

// The least common multiple of a and b, never negative: 0 when either is. One that doesn't fit in
// an i64 panics.
export function lcm(a: i64, b: i64): i64 {
  if (a === 0 || b === 0) return 0;
  const product = (magnitude(a) / magnitude(gcd(a, b))).checkedMul(magnitude(b));
  if (product === null || product! > 9223372036854775807) panic("attempt to calculate lcm with overflow");
  return product! as i64;
}

// The integer square root of n, the largest r with r * r <= n. A negative n panics.
export function isqrt(n: i64): i64 {
  if (n < 0) panic("argument of integer square root cannot be negative");
  // The float root is within one of the answer, which the exact squares settle.
  let r = Math.sqrt(n as f64) as i64;
  while ((r as i128) * (r as i128) > (n as i128)) r--;
  while (((r + 1) as i128) * ((r + 1) as i128) <= (n as i128)) r++;
  return r;
}

// base to the exp, modulo m, by squaring: in [0, m) for any base. exp must not be negative and m
// must be positive, or it panics.
export function powMod(base: i64, exp: i64, m: i64): i64 {
  if (exp < 0) panic("powMod's exponent must not be negative");
  if (m <= 0) panic("powMod's modulus must be positive");
  const mod = m as i128;
  let b = ((base as i128) % mod + mod) % mod;
  let result: i128 = 1 % mod;
  let e = exp;
  while (e > 0) {
    if ((e & 1) === 1) result = (result * b) % mod;
    b = (b * b) % mod;
    e = e >> 1;
  }
  return result as i64;
}

// base to the exp, or null when that overflows an i64. A negative exp panics.
export function checkedPow(base: i64, exp: i64): i64 | null {
  if (exp < 0) panic("checkedPow's exponent must not be negative");
  let result: i64 = 1;
  let b = base;
  let e = exp;
  while (true) {
    if ((e & 1) === 1) {
      const next = result.checkedMul(b);
      if (next === null) return null;
      result = next!;
    }
    e = e >> 1;
    if (e === 0) return result;
    const squared = b.checkedMul(b);
    if (squared === null) return null;
    b = squared!;
  }
}
