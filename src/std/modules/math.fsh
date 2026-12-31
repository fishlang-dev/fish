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
export function clz<T>(x: T): u32 {
  while (true) {}
}
export function ctz<T>(x: T): u32 {
  while (true) {}
}
export function popcount<T>(x: T): u32 {
  while (true) {}
}
export function bswap<T>(x: T): T {
  while (true) {}
}
export function rotl<T>(x: T, n: u32): T {
  while (true) {}
}
export function rotr<T>(x: T, n: u32): T {
  while (true) {}
}

// JavaScript 32-bit wrapping arithmetic on i64 and f64: matching ToInt32 (`x | 0` / `~~x`),
// ToUint32 (`x >>> 0`) and 32-bit wrapping shifts/add/sub without overflowing i64.

// Truncates an i64 to a signed 32-bit integer in [-2^31, 2^31 - 1], matching JavaScript ToInt32.
export function toInt32(x: i64): i64 {
  return (x as i32) as i64;
}

// Truncates an i64 to an unsigned 32-bit integer in [0, 2^32 - 1], matching JavaScript ToUint32.
export function toUint32(x: i64): i64 {
  return (x as u32) as i64;
}

// Left-shifts an i64 with JavaScript 32-bit wrapping (`(x << (n & 31)) | 0`), returning a signed
// 32-bit integer in [-2^31, 2^31 - 1].
export function shl32(x: i64, n: i64): i64 {
  const shift = (n as u32) & 31;
  return (((x as u32) << shift) as i32) as i64;
}

// Wrapping 32-bit signed addition, returning a value in [-2^31, 2^31 - 1].
export function add32(a: i64, b: i64): i64 {
  return ((a as u32).wrappingAdd(b as u32) as i32) as i64;
}

// Wrapping 32-bit signed subtraction, returning a value in [-2^31, 2^31 - 1].
export function sub32(a: i64, b: i64): i64 {
  return ((a as u32).wrappingSub(b as u32) as i32) as i64;
}

// Truncates an f64 to a signed 32-bit integer in [-2^31, 2^31 - 1], matching JavaScript ToInt32:
// NaN, +-0 and +-Infinity become 0, and finite values truncate toward zero modulo 2^32.
export function floatToInt32(x: f64): i64 {
  if (!Number.isFinite(x) || x === 0) return 0;
  const mod = Math.trunc(x) % 4294967296.0;
  const u = mod < 0 ? mod + 4294967296.0 : mod;
  return ((u as u64) as i32) as i64;
}

// Truncates an f64 to an unsigned 32-bit integer in [0, 2^32 - 1], matching JavaScript ToUint32.
export function floatToUint32(x: f64): i64 {
  if (!Number.isFinite(x) || x === 0) return 0;
  const mod = Math.trunc(x) % 4294967296.0;
  const u = mod < 0 ? mod + 4294967296.0 : mod;
  return ((u as u64) as u32) as i64;
}

// Integer math on i64, as Rust's num-integer gives it.

// A magnitude as an unsigned number, so i64's MIN has one.
function magnitude(x: i64): u64 {
  return x < 0 ? (0 as u64).wrappingSub(x as u64) : (x as u64);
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
  const product = (magnitude(a) / magnitude(gcd(a, b))).checkedMul(
    magnitude(b),
  );
  if (product === null || product! > 9223372036854775807)
    panic("attempt to calculate lcm with overflow");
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
  let b = (((base as i128) % mod) + mod) % mod;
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

// Statistics on f64 arrays.

// The sum of values, by Neumaier's compensated summation, so a long list of mixed magnitudes
// loses no more than one rounding.
function total(values: Ref<f64[]>): f64 {
  let sum = 0.0;
  let lost = 0.0;
  for (const x of values) {
    const t = sum + x;
    if (Math.abs(sum) >= Math.abs(x)) lost += sum - t + x;
    else lost += x - t + sum;
    sum = t;
  }
  return sum + lost;
}

// values sorted ascending, or null when one is Number.NaN, which has no place in the order.
function ordered(values: Ref<f64[]>): f64[] | null {
  for (const x of values) if (Number.isNaN(x)) return null;
  return values.toSorted((a, b) => a - b);
}

// The arithmetic mean of values: NaN when there are none.
export function mean(values: Ref<f64[]>): f64 {
  if (values.length === 0) return Number.NaN;
  return total(values) / (values.length as f64);
}

// The middle value of values once sorted, or the mean of the two middle ones for an even count:
// NaN when there are none or one is NaN.
export function median(values: Ref<f64[]>): f64 {
  return percentile(values, 50);
}

// The p-th percentile of values, p from 0 to 100, interpolating linearly between the two nearest
// ranks as Excel's PERCENTILE.INC and NumPy's default do: NaN when there are none or one is NaN.
// A p outside 0 to 100 panics.
export function percentile(values: Ref<f64[]>, p: f64): f64 {
  if (!(p >= 0 && p <= 100))
    panic(`percentile: p must be from 0 to 100, not ${p}`);
  const sorted = ordered(values);
  if (sorted === null || sorted!.length === 0) return Number.NaN;
  const rank = (p / 100) * ((sorted!.length - 1) as f64);
  const below = Math.floor(rank) as usize;
  const above = Math.ceil(rank) as usize;
  return (
    sorted![below]! +
    (sorted![above]! - sorted![below]!) * (rank - (below as f64))
  );
}

// The population standard deviation of values, the root of the mean squared distance from their
// mean: NaN when there are none.
export function stddev(values: Ref<f64[]>): f64 {
  const m = mean(values);
  let squares: f64[] = [];
  for (const x of values) squares.push((x - m) * (x - m));
  return Math.sqrt(mean(squares));
}

// The least of values, as Math.min gives it: Infinity when there are none, and NaN when one is NaN.
export function min(values: Ref<f64[]>): f64 {
  let least = Number.POSITIVE_INFINITY;
  for (const x of values) {
    if (Number.isNaN(x)) return Number.NaN;
    if (x < least || (x === 0 && least === 0 && 1 / x < 0)) least = x;
  }
  return least;
}

// The greatest of values, as Math.max gives it: Number.NEGATIVE_INFINITY when there are none, and NaN when one
// is NaN.
export function max(values: Ref<f64[]>): f64 {
  let most = Number.NEGATIVE_INFINITY;
  for (const x of values) {
    if (Number.isNaN(x)) return Number.NaN;
    if (x > most || (x === 0 && most === 0 && 1 / most < 0)) most = x;
  }
  return most;
}

// A float's bits as an integer ordered as IEEE 754's totalOrder orders the floats: a negative
// float's bits other than its sign are flipped, so more negative sorts lower.
function totalKey(x: f64): i64 {
  const bits = unsafe { (ptrOf(x) as Ptr<i64>).read() };
  return bits ^ ((((bits >> 63) as u64) >> 1) as i64);
}

// Floats compared by IEEE 754's totalOrder, as Rust's f64::total_cmp.
export class Float {
  // -1, 0 or 1 as a orders before, with or after b: -NaN < -Infinity < ... < -0 < 0 < ... <
  // Infinity < NaN, so every float, NaN included, has one place, and a sort by it is total.
  static totalCmp(a: f64, b: f64): i64 {
    const x = totalKey(a);
    const y = totalKey(b);
    return x < y ? -1 : x > y ? 1 : 0;
  }
}

// Whether a and b differ by at most epsilon. Equal infinities are equal, and NaN equals nothing.
export function approxEqual(a: f64, b: f64, epsilon: f64): boolean {
  return a === b || Math.abs(a - b) <= epsilon;
}

// How formatNumber writes a number: `group` between each three integer digits, "," unless given
// ("" for none); `decimals` digits after the point, rounded as toFixed rounds, or as many as
// String(n) writes when not given; and `point` between the integer digits and the fraction, "."
// unless given.
export type FormatNumberOptions = {
  group?: string;
  decimals?: i64;
  point?: string;
};

// n written for people to read, as 1,234,567.89, with no locale data: Intl.NumberFormat's grouping
// for the separators given. NaN, the infinities and numbers String or toFixed write with an
// exponent are written as they write them.
export function formatNumber(
  n: f64,
  options: FormatNumberOptions = {},
): string {
  const text =
    options.decimals !== undefined ? n.toFixed(options.decimals!) : String(n);
  if (!Number.isFinite(n) || text.includes("e")) return text;
  const negative = text.startsWith("-");
  const digits = negative ? text.slice(1) : text;
  const dot = digits.indexOf(".");
  const whole = dot < 0 ? digits : digits.slice(0, dot);
  const group = options.group ?? ",";
  let out = "";
  for (let i: usize = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 === 0) out += group;
    out += whole[i]!;
  }
  if (dot >= 0) out += (options.point ?? ".") + digits.slice(dot + 1);
  return negative ? "-" + out : out;
}
