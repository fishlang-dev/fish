// Pure Fish implementation of number parsing, shortest round-trip float printing,
// formatted float/integer conversion, float16 conversion, and template-literal
// numeric matching, matching the semantics of `src/runtime/numbers.c` and ECMAScript.

const DIGITS_LOWER = "0123456789abcdefghijklmnopqrstuvwxyz";
const LOG10_2: f64 = 0.30102999566398119521;

const POW10_EXACT: f64[] = [
  1.0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13,
  1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
];

const I64_MIN: i64 = -9223372036854775807 - 1;
const I64_MAX: i64 = 9223372036854775807;

export type ParseIntI64Result = {
  ok: boolean;
  value: i64;
};

export type ParseFloatResult = {
  ok: boolean;
  value: f64;
};

// --- IEEE 754 bit helpers ---

export function f64ToBits(x: f64): u64 {
  return unsafe { (ptrOf(x) as Ptr<u64>).read() };
}

export function bitsToF64(bits: u64): f64 {
  return unsafe { (ptrOf(bits) as Ptr<f64>).read() };
}

export function f32ToBits(x: f32): u32 {
  return unsafe { (ptrOf(x) as Ptr<u32>).read() };
}

export function bitsToF32(bits: u32): f32 {
  return unsafe { (ptrOf(bits) as Ptr<f32>).read() };
}

function f64NaN(): f64 {
  return bitsToF64(0x7ff8000000000000 as u64);
}

function f64Inf(negative: boolean): f64 {
  return bitsToF64(negative ? (0xfff0 as u64) << 48 : (0x7ff0 as u64) << 48);
}

function f64Zero(negative: boolean): f64 {
  return bitsToF64(negative ? (1 as u64) << 63 : (0 as u64));
}

export function isNaNF64(x: f64): boolean {
  const u = f64ToBits(x);
  return ((u >> 52) & 0x7ff) === 0x7ff && (u & 0x000fffffffffffff) !== 0;
}

export function isInfF64(x: f64): boolean {
  const u = f64ToBits(x);
  return ((u >> 52) & 0x7ff) === 0x7ff && (u & 0x000fffffffffffff) === 0;
}

export function isFiniteF64(x: f64): boolean {
  return ((f64ToBits(x) >> 52) & 0x7ff) !== 0x7ff;
}

export function signbitF64(x: f64): boolean {
  return f64ToBits(x) >> 63 !== 0;
}

export function signbitF32(x: f32): boolean {
  return f32ToBits(x) >> 31 !== 0;
}

function absF64(x: f64): f64 {
  return bitsToF64(f64ToBits(x) & (0x7fffffffffffffff as u64));
}

function nextafterPosF64(x: f64): f64 {
  const u = f64ToBits(x);
  if ((u & (0x7fffffffffffffff as u64)) === 0) return bitsToF64(1 as u64);
  return bitsToF64(u + 1);
}

function ldexpF64(x: f64, exp: i64): f64 {
  if (x === 0.0 || !isFiniteF64(x)) return x;
  let v = x;
  let e = exp;
  while (e > 1023) {
    v *= bitsToF64((2046 as u64) << 52);
    e -= 1023;
    if (!isFiniteF64(v)) return v;
  }
  while (e < -1022) {
    v *= bitsToF64((1 as u64) << 52);
    e += 1022;
    if (v === 0.0) return v;
  }
  const scale = bitsToF64(((e + 1023) as u64) << 52);
  return v * scale;
}

// --- IEEE 754 binary16 conversions ---

export function f64ToF16(x: f64): u16 {
  const u = f64ToBits(x);
  const sign = ((u >> 48) & 0x8000) as u16;
  const exp = ((u >> 52) & 0x7ff) as i64;
  const frac = u & 0x000fffffffffffff;
  if (exp === 0x7ff) {
    if (frac !== 0) return 0x7e00 as u16;
    return (sign | (0x7c00 as u16)) as u16;
  }
  if (exp === 0) return sign;
  const e = exp - 1023;
  if (e > 15) return (sign | (0x7c00 as u16)) as u16;
  if (e >= -14) {
    let hexp = e + 15;
    let mant = (frac >> 42) as u16;
    const rem = frac & 0x000003ffffffffff;
    const halfUlp: u64 = (1 as u64) << 41;
    if (rem > halfUlp || (rem === halfUlp && (mant & 1) !== 0)) {
      mant = (mant + 1) as u16;
      if (mant === 0x400) {
        mant = 0 as u16;
        hexp += 1;
        if (hexp === 31) return (sign | (0x7c00 as u16)) as u16;
      }
    }
    return (sign | ((hexp as u16) << 10) | mant) as u16;
  }
  if (e < -25) return sign;
  const sig = ((1 as u64) << 52) | frac;
  const shift = (28 - e) as u64;
  let mant = (sig >> shift) as u16;
  const mask = ((1 as u64) << shift) - 1;
  const rem = sig & mask;
  const halfUlp = (1 as u64) << (shift - 1);
  if (rem > halfUlp || (rem === halfUlp && (mant & 1) !== 0)) {
    mant = (mant + 1) as u16;
  }
  return (sign | mant) as u16;
}

export function f16ToF64(bits: u16): f64 {
  const sign = ((bits & 0x8000) as u64) << 48;
  const exp = ((bits >> 10) & 0x1f) as i64;
  let frac = (bits & 0x03ff) as u64;
  let u: u64 = 0;
  if (exp === 0) {
    if (frac === 0) {
      u = sign;
    } else {
      let e: i64 = -14;
      while ((frac & 0x0400) === 0) {
        frac <<= 1;
        e -= 1;
      }
      frac &= 0x03ff;
      u = sign | (((e + 1023) as u64) << 52) | (frac << 42);
    }
  } else if (exp === 31) {
    u =
      frac === 0
        ? sign | (0x7ff0000000000000 as u64)
        : (0x7ff8000000000000 as u64);
  } else {
    u = sign | (((exp - 15 + 1023) as u64) << 52) | (frac << 42);
  }
  return bitsToF64(u);
}

export function f16Round(x: f64): f64 {
  return f16ToF64(f64ToF16(x));
}

// --- Self-contained arbitrary-precision unsigned integer (base 2^32, little-endian) ---

function bigTrim(a: Mut<u32[]>): void {
  while (a.length > 0 && a[a.length - 1]! === 0) {
    a.pop();
  }
}

function bigClone(a: Ref<u32[]>): u32[] {
  let out: u32[] = [];
  for (let i: usize = 0; i < a.length; i++) out.push(a[i]!);
  return out;
}

function bigFromU64(v: u64): u32[] {
  if (v === 0) return [];
  const lo = (v & 0xffffffff) as u32;
  const hi = (v >> 32) as u32;
  if (hi === 0) return [lo];
  return [lo, hi];
}

function bigBitLength(a: Ref<u32[]>): i64 {
  if (a.length === 0) return 0;
  let top = a[a.length - 1]!;
  let bits: i64 = ((a.length as i64) - 1) * 32;
  while (top !== 0) {
    top >>= 1;
    bits += 1;
  }
  return bits;
}

function bigGetBit(a: Ref<u32[]>, bit: i64): u32 {
  if (bit < 0) return 0;
  const limb = (bit / 32) as usize;
  if (limb >= a.length) return 0;
  const shift = (bit % 32) as u32;
  return (a[limb]! >> shift) & 1;
}

function bigCmp(a: Ref<u32[]>, b: Ref<u32[]>): i32 {
  if (a.length !== b.length) return a.length < b.length ? -1 : 1;
  let i = a.length;
  while (i > 0) {
    i -= 1;
    const av = a[i]!;
    const bv = b[i]!;
    if (av !== bv) return av < bv ? -1 : 1;
  }
  return 0;
}

function bigAdd(a: Ref<u32[]>, b: Ref<u32[]>): u32[] {
  const n = a.length > b.length ? a.length : b.length;
  let out: u32[] = [];
  let carry: u64 = 0;
  for (let i: usize = 0; i < n; i++) {
    const av: u64 = i < a.length ? (a[i]! as u64) : 0;
    const bv: u64 = i < b.length ? (b[i]! as u64) : 0;
    const sum = av + bv + carry;
    out.push((sum & 0xffffffff) as u32);
    carry = sum >> 32;
  }
  if (carry !== 0) out.push(carry as u32);
  return out;
}

function bigAddSmallInPlace(a: Mut<u32[]>, add: u32): void {
  let carry: u64 = add as u64;
  for (let i: usize = 0; i < a.length && carry !== 0; i++) {
    const sum = (a[i]! as u64) + carry;
    a[i] = (sum & 0xffffffff) as u32;
    carry = sum >> 32;
  }
  if (carry !== 0) a.push(carry as u32);
}

// Computes a -= b in place; caller guarantees a >= b.
function bigSubInPlace(a: Mut<u32[]>, b: Ref<u32[]>): void {
  let borrow: i64 = 0;
  for (let i: usize = 0; i < a.length; i++) {
    const av = a[i]! as i64;
    const bv = i < b.length ? (b[i]! as i64) : 0;
    let diff = av - bv - borrow;
    if (diff < 0) {
      diff += (1 as i64) << 32;
      borrow = 1;
    } else {
      borrow = 0;
    }
    a[i] = diff as u32;
  }
  bigTrim(a);
}

function bigMulAddSmallInPlace(a: Mut<u32[]>, mul: u32, add: u32): void {
  let carry: u64 = add as u64;
  const m = mul as u64;
  for (let i: usize = 0; i < a.length; i++) {
    const prod = (a[i]! as u64) * m + carry;
    a[i] = (prod & 0xffffffff) as u32;
    carry = prod >> 32;
  }
  if (carry !== 0) a.push(carry as u32);
  bigTrim(a);
}

function bigMul(a: Ref<u32[]>, b: Ref<u32[]>): u32[] {
  if (a.length === 0 || b.length === 0) return [];
  let out: u32[] = [];
  const total = a.length + b.length;
  for (let k: usize = 0; k < total; k++) out.push(0);
  for (let i: usize = 0; i < a.length; i++) {
    let carry: u64 = 0;
    const av = a[i]! as u64;
    for (let j: usize = 0; j < b.length; j++) {
      const prod = av * (b[j]! as u64) + (out[i + j]! as u64) + carry;
      out[i + j] = (prod & 0xffffffff) as u32;
      carry = prod >> 32;
    }
    out[i + b.length] = carry as u32;
  }
  bigTrim(out);
  return out;
}

function bigShl(a: Ref<u32[]>, shift: i64): u32[] {
  if (a.length === 0 || shift <= 0) return bigClone(a);
  const whole = (shift / 32) as usize;
  const bits = (shift % 32) as u64;
  let out: u32[] = [];
  for (let i: usize = 0; i < whole; i++) out.push(0);
  if (bits === 0) {
    for (let i: usize = 0; i < a.length; i++) out.push(a[i]!);
    return out;
  }
  let carry: u64 = 0;
  for (let i: usize = 0; i < a.length; i++) {
    const shifted = ((a[i]! as u64) << bits) | carry;
    out.push((shifted & 0xffffffff) as u32);
    carry = shifted >> 32;
  }
  if (carry !== 0) out.push(carry as u32);
  return out;
}

function bigShr(a: Ref<u32[]>, shift: i64): u32[] {
  if (a.length === 0 || shift <= 0) return bigClone(a);
  const whole = (shift / 32) as usize;
  if (whole >= a.length) return [];
  const bits = (shift % 32) as u64;
  let out: u32[] = [];
  if (bits === 0) {
    for (let i = whole; i < a.length; i++) out.push(a[i]!);
    return out;
  }
  const rem = 32 - bits;
  for (let i = whole; i < a.length; i++) {
    const lo = (a[i]! as u64) >> bits;
    const hi = i + 1 < a.length ? ((a[i + 1]! as u64) << rem) & 0xffffffff : 0;
    out.push((lo | hi) as u32);
  }
  bigTrim(out);
  return out;
}

function bigPow5(exp: i64): u32[] {
  let result = bigFromU64(1);
  if (exp <= 0) return result;
  let base = bigFromU64(5);
  let e = exp;
  while (e > 0) {
    if ((e & 1) !== 0) {
      result = bigMul(result, base);
    }
    e >>= 1;
    if (e > 0) {
      base = bigMul(base, base);
    }
  }
  return result;
}

function bigPow10(exp: i64): u32[] {
  if (exp <= 0) return bigFromU64(1);
  const p5 = bigPow5(exp);
  return bigShl(p5, exp);
}

function bigDivModSmallInPlace(a: Mut<u32[]>, d: u32): u32 {
  let rem: u64 = 0;
  const dv = d as u64;
  let i = a.length;
  while (i > 0) {
    i -= 1;
    const cur = (rem << 32) | (a[i]! as u64);
    a[i] = (cur / dv) as u32;
    rem = cur % dv;
  }
  bigTrim(a);
  return rem as u32;
}

type BigDivModResult = {
  q: u32[];
  r: u32[];
};

function bigSetBit(a: Mut<u32[]>, bit: i64): void {
  const limb = (bit / 32) as usize;
  const shift = (bit % 32) as u32;
  while (a.length <= limb) a.push(0);
  a[limb] = a[limb]! | ((1 as u32) << shift);
}

// Exact unsigned binary long division for non-zero denominator.
function bigDivMod(num: Ref<u32[]>, den: Ref<u32[]>): BigDivModResult {
  if (bigCmp(num, den) < 0) {
    return { q: [], r: bigClone(num) };
  }
  const numBits = bigBitLength(num);
  const denBits = bigBitLength(den);
  let shift = numBits - denBits;
  let r = bigClone(num);
  let d = bigShl(den, shift);
  let q: u32[] = [];
  while (shift >= 0) {
    if (bigCmp(r, d) >= 0) {
      bigSubInPlace(r, d);
      bigSetBit(q, shift);
    }
    if (shift > 0) {
      d = bigShr(d, 1);
    }
    shift -= 1;
  }
  bigTrim(q);
  return { q, r };
}

function bigToU64(a: Ref<u32[]>): u64 {
  if (a.length === 0) return 0;
  const lo = a[0]! as u64;
  const hi = a.length > 1 ? (a[1]! as u64) : 0;
  return lo | (hi << 32);
}

function bigToDecimalAscii(a: Ref<u32[]>): u8[] {
  if (a.length === 0) return [48];
  let rest = bigClone(a);
  let chunks: u32[] = [];
  while (rest.length > 0) {
    chunks.push(bigDivModSmallInPlace(rest, 1_000_000_000));
  }
  let out: u8[] = [];
  let idx = chunks.length;
  while (idx > 0) {
    idx -= 1;
    let c = chunks[idx]!;
    if (idx === chunks.length - 1) {
      let rev: u8[] = [];
      if (c === 0) {
        rev.push(48);
      } else {
        while (c > 0) {
          rev.push((48 + (c % 10)) as u8);
          c /= 10;
        }
      }
      let k = rev.length;
      while (k > 0) {
        k -= 1;
        out.push(rev[k]!);
      }
    } else {
      let rev: u8[] = [];
      for (let d: i64 = 0; d < 9; d++) {
        rev.push((48 + (c % 10)) as u8);
        c /= 10;
      }
      let k = rev.length;
      while (k > 0) {
        k -= 1;
        out.push(rev[k]!);
      }
    }
  }
  return out;
}

function asciiBytesToString(bytes: Ref<u8[]>): string {
  let out = "";
  for (let i: usize = 0; i < bytes.length; i++) {
    out += String.fromCharCode(bytes[i]! as u16);
  }
  return out;
}

function stringToUtf8Bytes(s: string): u8[] {
  let out: u8[] = [];
  const n = s.length;
  let i: usize = 0;
  while (i < n) {
    const unit = s.charCodeAt(i);
    if (unit < 0x80) {
      out.push(unit as u8);
      i += 1;
    } else if (unit < 0x800) {
      out.push((0xc0 | (unit >> 6)) as u8);
      out.push((0x80 | (unit & 0x3f)) as u8);
      i += 1;
    } else if (unit >= 0xd800 && unit <= 0xdbff && i + 1 < n) {
      const low = s.charCodeAt(i + 1);
      if (low >= 0xdc00 && low <= 0xdfff) {
        const cp: u32 =
          0x10000 + (((unit as u32) - 0xd800) << 10) + ((low as u32) - 0xdc00);
        out.push((0xf0 | (cp >> 18)) as u8);
        out.push((0x80 | ((cp >> 12) & 0x3f)) as u8);
        out.push((0x80 | ((cp >> 6) & 0x3f)) as u8);
        out.push((0x80 | (cp & 0x3f)) as u8);
        i += 2;
        continue;
      }
      out.push((0xe0 | (unit >> 12)) as u8);
      out.push((0x80 | ((unit >> 6) & 0x3f)) as u8);
      out.push((0x80 | (unit & 0x3f)) as u8);
      i += 1;
    } else {
      out.push((0xe0 | (unit >> 12)) as u8);
      out.push((0x80 | ((unit >> 6) & 0x3f)) as u8);
      out.push((0x80 | (unit & 0x3f)) as u8);
      i += 1;
    }
  }
  return out;
}

// --- JavaScript whitespace and digit scanning ---

export function jsSpaceBytes(bytes: Ref<u8[]>, pos: usize, end: usize): usize {
  if (pos >= end) return 0;
  const n = end - pos;
  const b0 = bytes[pos]!;
  if (b0 === 0x20 || (b0 >= 0x09 && b0 <= 0x0d)) return 1;
  if (n >= 2 && b0 === 0xc2 && bytes[pos + 1]! === 0xa0) return 2;
  if (n < 3) return 0;
  const b1 = bytes[pos + 1]!;
  const b2 = bytes[pos + 2]!;
  if (b0 === 0xe1 && b1 === 0x9a && b2 === 0x80) return 3;
  if (
    b0 === 0xe2 &&
    b1 === 0x80 &&
    (b2 <= 0x8a || b2 === 0xa8 || b2 === 0xa9 || b2 === 0xaf)
  ) {
    return 3;
  }
  if (b0 === 0xe2 && b1 === 0x81 && b2 === 0x9f) return 3;
  if (b0 === 0xe3 && b1 === 0x80 && b2 === 0x80) return 3;
  if (b0 === 0xef && b1 === 0xbb && b2 === 0xbf) return 3;
  return 0;
}

export function jsSkipSpaceBytes(
  bytes: Ref<u8[]>,
  start: usize,
  end: usize,
): usize {
  let i = start;
  while (i < end) {
    const w = jsSpaceBytes(bytes, i, end);
    if (w === 0) break;
    i += w;
  }
  return i;
}

export function digitValue(c: u8): i64 {
  if (c >= 48 && c <= 57) return (c - 48) as i64;
  if (c >= 97 && c <= 122) return (c - 97 + 10) as i64;
  if (c >= 65 && c <= 90) return (c - 65 + 10) as i64;
  return 99;
}

// --- parseInt ---

// Checked i64 parseInt matching `fsh_rt_parse_int` (overflow returns ok: false).
export function parseIntI64Bytes(
  bytes: Ref<u8[]>,
  radixIn: i64,
): ParseIntI64Result {
  const n = bytes.length;
  let i = jsSkipSpaceBytes(bytes, 0, n);
  const negative = i < n && bytes[i]! === 45;
  if (i < n && (bytes[i]! === 45 || bytes[i]! === 43)) i += 1;
  let radix = radixIn;
  if (radix !== 0 && (radix < 2 || radix > 36)) {
    return { ok: false, value: 0 };
  }
  if (
    (radix === 0 || radix === 16) &&
    i + 1 < n &&
    bytes[i]! === 48 &&
    (bytes[i + 1]! === 120 || bytes[i + 1]! === 88)
  ) {
    i += 2;
    radix = 16;
  }
  if (radix === 0) radix = 10;
  let v: i64 = 0;
  const start = i;
  while (i < n) {
    const d = digitValue(bytes[i]!);
    if (d >= radix) break;
    if (negative) {
      if (v < I64_MIN / radix) return { ok: false, value: 0 };
      const prod = v * radix;
      if (prod < I64_MIN + d) return { ok: false, value: 0 };
      v = prod - d;
    } else {
      if (v > I64_MAX / radix) return { ok: false, value: 0 };
      const prod = v * radix;
      if (prod > I64_MAX - d) return { ok: false, value: 0 };
      v = prod + d;
    }
    i += 1;
  }
  if (i === start) return { ok: false, value: 0 };
  return { ok: true, value: v };
}

// ECMAScript `parseInt(s, radix)`: returns f64 (NaN on invalid radix or no digits, -0 on "-0").
export function parseIntFish(s: string, radixIn: i64 = 0): f64 {
  const bytes = stringToUtf8Bytes(s);
  const n = bytes.length;
  let i = jsSkipSpaceBytes(bytes, 0, n);
  const negative = i < n && bytes[i]! === 45;
  if (i < n && (bytes[i]! === 45 || bytes[i]! === 43)) i += 1;
  let radix = radixIn;
  if (radix !== 0 && (radix < 2 || radix > 36)) return f64NaN();
  if (
    (radix === 0 || radix === 16) &&
    i + 1 < n &&
    bytes[i]! === 48 &&
    (bytes[i + 1]! === 120 || bytes[i + 1]! === 88)
  ) {
    i += 2;
    radix = 16;
  }
  if (radix === 0) radix = 10;
  const start = i;
  let v: f64 = 0.0;
  const r = radix as f64;
  while (i < n) {
    const d = digitValue(bytes[i]!);
    if (d >= radix) break;
    v = v * r + (d as f64);
    i += 1;
  }
  if (i === start) return f64NaN();
  if (v === 0.0) return f64Zero(negative);
  return negative ? -v : v;
}

// --- Exact decimal-to-f64 parser (fast path + exact BigUint rounding) ---

function matchesInfinityAt(
  bytes: Ref<u8[]>,
  start: usize,
  end: usize,
): boolean {
  if (end - start < 8) return false;
  return (
    bytes[start]! === 73 &&
    bytes[start + 1]! === 110 &&
    bytes[start + 2]! === 102 &&
    bytes[start + 3]! === 105 &&
    bytes[start + 4]! === 110 &&
    bytes[start + 5]! === 105 &&
    bytes[start + 6]! === 116 &&
    bytes[start + 7]! === 121
  );
}

// Length of longest StrDecimalLiteral starting at `start` (without sign), or 0.
function scanDecimalLiteral(bytes: Ref<u8[]>, start: usize, end: usize): usize {
  if (matchesInfinityAt(bytes, start, end)) return 8;
  let i = start;
  let digits: usize = 0;
  while (i < end && bytes[i]! >= 48 && bytes[i]! <= 57) {
    i += 1;
    digits += 1;
  }
  if (i < end && bytes[i]! === 46) {
    i += 1;
    while (i < end && bytes[i]! >= 48 && bytes[i]! <= 57) {
      i += 1;
      digits += 1;
    }
  }
  if (digits === 0) return 0;
  if (i < end && (bytes[i]! === 101 || bytes[i]! === 69)) {
    let j = i + 1;
    if (j < end && (bytes[j]! === 43 || bytes[j]! === 45)) j += 1;
    if (j < end && bytes[j]! >= 48 && bytes[j]! <= 57) {
      while (j < end && bytes[j]! >= 48 && bytes[j]! <= 57) j += 1;
      i = j;
    }
  }
  return i - start;
}

// Parses a validated StrDecimalLiteral slice [start, start + length) (including optional sign)
// to the exact IEEE 754 binary64 (round-to-nearest ties-to-even).
function parseDecimalLiteralToF64(
  bytes: Ref<u8[]>,
  start: usize,
  length: usize,
): f64 {
  const end = start + length;
  let i = start;
  const negative = i < end && bytes[i]! === 45;
  if (i < end && (bytes[i]! === 45 || bytes[i]! === 43)) i += 1;
  if (end - i === 8 && matchesInfinityAt(bytes, i, end)) {
    return f64Inf(negative);
  }

  // Collect significant digits (skip leading zeros, cap at 768 digits with sticky flag).
  let sig: u8[] = [];
  let sticky = false;
  let sawDot = false;
  let fracDigits: i64 = 0;
  let extraIntDigits: i64 = 0;
  const MAX_SIG: usize = 768;

  while (i < end) {
    const c = bytes[i]!;
    if (c === 46) {
      sawDot = true;
      i += 1;
      continue;
    }
    if (c === 101 || c === 69) break;
    const d = (c - 48) as u8;
    if (sig.length === 0 && d === 0) {
      if (sawDot) fracDigits += 1;
    } else if (sig.length < MAX_SIG) {
      sig.push(d);
      if (sawDot) fracDigits += 1;
    } else {
      if (d !== 0) sticky = true;
      if (!sawDot) extraIntDigits += 1;
    }
    i += 1;
  }

  // Trim trailing zeros from sig (if no sticky nonzero digit was dropped).
  let trimmedTrailing: i64 = 0;
  if (!sticky) {
    while (sig.length > 0 && sig[sig.length - 1]! === 0) {
      sig.pop();
      trimmedTrailing += 1;
    }
  }

  // Parse optional exponent.
  let expPart: i64 = 0;
  let expNeg = false;
  if (i < end && (bytes[i]! === 101 || bytes[i]! === 69)) {
    i += 1;
    if (i < end && bytes[i]! === 45) {
      expNeg = true;
      i += 1;
    } else if (i < end && bytes[i]! === 43) {
      i += 1;
    }
    while (i < end && bytes[i]! >= 48 && bytes[i]! <= 57) {
      if (expPart < 1_000_000) {
        expPart = expPart * 10 + ((bytes[i]! - 48) as i64);
      }
      i += 1;
    }
    if (expNeg) expPart = -expPart;
  }

  if (sig.length === 0) return f64Zero(negative);

  const e10 = expPart - fracDigits + extraIntDigits + trimmedTrailing;
  const totalExp10 = e10 + (sig.length as i64) - 1;
  if (totalExp10 > 309) return f64Inf(negative);
  if (totalExp10 < -325) return f64Zero(negative);

  // Fast path: <= 15 digits and |e10| <= 22 is provably exact in a single f64 op.
  if (!sticky && sig.length <= 15 && e10 >= -22 && e10 <= 22) {
    let mant: u64 = 0;
    for (let k: usize = 0; k < sig.length; k++) {
      mant = mant * 10 + (sig[k]! as u64);
    }
    const val =
      e10 >= 0
        ? (mant as f64) * POW10_EXACT[e10 as usize]!
        : (mant as f64) / POW10_EXACT[-e10 as usize]!;
    return negative ? -val : val;
  }

  // Exact BigUint path: construct D from sig.
  let dBig: u32[] = [];
  let idx: usize = 0;
  while (idx < sig.length) {
    let chunk: u32 = 0;
    let mult: u32 = 1;
    const limit = idx + 9 < sig.length ? idx + 9 : sig.length;
    while (idx < limit) {
      chunk = chunk * 10 + (sig[idx]! as u32);
      mult *= 10;
      idx += 1;
    }
    bigMulAddSmallInPlace(dBig, mult, chunk);
  }

  // Represent exact value as N / M.
  let num: u32[] = [];
  let den: u32[] = [];
  if (sticky) {
    // Replace D with (2*D + 1) / 2 to preserve strict > halfway comparison.
    let d2 = bigShl(dBig, 1);
    bigAddSmallInPlace(d2, 1);
    if (e10 >= 0) {
      num = bigMul(d2, bigPow10(e10));
      den = bigFromU64(2);
    } else {
      num = d2;
      den = bigShl(bigPow10(-e10), 1);
    }
  } else if (e10 >= 0) {
    num = bigMul(dBig, bigPow10(e10));
    den = bigFromU64(1);
  } else {
    num = dBig;
    den = bigPow10(-e10);
  }

  // Find binary exponent e2 such that 2^e2 <= num / den < 2^(e2 + 1).
  let e2 = bigBitLength(num) - bigBitLength(den);
  const cmpInitial =
    e2 >= 0 ? bigCmp(num, bigShl(den, e2)) : bigCmp(bigShl(num, -e2), den);
  if (cmpInitial < 0) {
    e2 -= 1;
  }

  if (e2 > 1023) return f64Inf(negative);
  if (e2 < -1075) return f64Zero(negative);

  // Target shift so quotient q is the 53-bit normal (or subnormal) significand.
  const isNormal = e2 >= -1022;
  const shift = isNormal ? e2 - 52 : -1074;

  let scaledNum: u32[] = [];
  let scaledDen: u32[] = [];
  if (shift >= 0) {
    scaledNum = num;
    scaledDen = bigShl(den, shift);
  } else {
    scaledNum = bigShl(num, -shift);
    scaledDen = den;
  }

  const dm = bigDivMod(scaledNum, scaledDen);
  let q = bigToU64(dm.q);
  const twiceRem = bigShl(dm.r, 1);
  const halfCmp = bigCmp(twiceRem, scaledDen);
  if (halfCmp > 0 || (halfCmp === 0 && (q & 1) !== 0)) {
    q += 1;
  }

  const signBit: u64 = negative ? (1 as u64) << 63 : 0;
  if (isNormal) {
    if (q === (1 as u64) << 53) {
      q >>= 1;
      e2 += 1;
    }
    if (e2 > 1023) return f64Inf(negative);
    const bits =
      signBit | (((e2 + 1023) as u64) << 52) | (q & 0x000fffffffffffff);
    return bitsToF64(bits);
  }
  if (q === (1 as u64) << 52) {
    // Subnormal rounded up to smallest normal 2^-1022.
    return bitsToF64(signBit | ((1 as u64) << 52));
  }
  return bitsToF64(signBit | q);
}

// --- parseFloat ---

export function parseFloatBytes(bytes: Ref<u8[]>): ParseFloatResult {
  const n = bytes.length;
  const i = jsSkipSpaceBytes(bytes, 0, n);
  const sign: usize = i < n && (bytes[i]! === 45 || bytes[i]! === 43) ? 1 : 0;
  const length = scanDecimalLiteral(bytes, i + sign, n);
  if (length === 0) return { ok: false, value: f64NaN() };
  return { ok: true, value: parseDecimalLiteralToF64(bytes, i, sign + length) };
}

export function parseFloatFish(s: string): f64 {
  const res = parseFloatBytes(stringToUtf8Bytes(s));
  return res.ok ? res.value : f64NaN();
}

// --- parseNumber (Number(s)) ---

export function parseNumberBytes(bytes: Ref<u8[]>): ParseFloatResult {
  let n = bytes.length;
  const i = jsSkipSpaceBytes(bytes, 0, n);
  // Strip trailing JS whitespace (1 to 3 bytes per character).
  let k: usize = 1;
  while (n > i && k <= 3 && k <= n - i) {
    if (jsSpaceBytes(bytes, n - k, n) === k) {
      n -= k;
      k = 1;
    } else {
      k += 1;
    }
  }
  if (i === n) return { ok: true, value: 0.0 };

  // Non-decimal integer prefixes: 0x/0X, 0o/0O, 0b/0B.
  if (n - i > 2 && bytes[i]! === 48) {
    const p1 = bytes[i + 1]!;
    const radix: i64 =
      p1 === 120 || p1 === 88
        ? 16
        : p1 === 111 || p1 === 79
          ? 8
          : p1 === 98 || p1 === 66
            ? 2
            : 0;
    if (radix !== 0) {
      const bitsPerDigit: i64 = radix === 16 ? 4 : radix === 8 ? 3 : 1;
      let used: i64 = 0;
      let sticky: u64 = 0;
      let top: u64 = 0;
      let shift: i64 = 0;
      for (let idx = i + 2; idx < n; idx++) {
        const d = digitValue(bytes[idx]!);
        if (d >= radix) return { ok: false, value: f64NaN() };
        let b = bitsPerDigit - 1;
        while (b >= 0) {
          const bit = ((d >> b) & 1) as u64;
          if (used === 0 && bit === 0) {
            b -= 1;
            continue;
          }
          if (used < 64) {
            top = (top << 1) | bit;
            used += 1;
          } else {
            shift += 1;
            sticky |= bit;
          }
          b -= 1;
        }
      }
      const clampedShift = shift > 2000 ? 2000 : shift;
      return { ok: true, value: ldexpF64((top | sticky) as f64, clampedShift) };
    }
  }

  const sign: usize = bytes[i]! === 45 || bytes[i]! === 43 ? 1 : 0;
  const length = scanDecimalLiteral(bytes, i + sign, n);
  if (length === 0 || length !== n - i - sign) {
    return { ok: false, value: f64NaN() };
  }
  return { ok: true, value: parseDecimalLiteralToF64(bytes, i, n - i) };
}

export function parseNumberFish(s: string): f64 {
  const res = parseNumberBytes(stringToUtf8Bytes(s));
  return res.ok ? res.value : f64NaN();
}

// --- Shortest round-trip float printing (Dragon4 + ECMAScript formatting) ---

type DecimalRep = {
  digits: u8[];
  k: i64; // Number of digits before decimal point (first digit has weight 10^(k-1))
};

function dragon4Shortest(
  mant: u64,
  e2: i64,
  lowBoundaryCloser: boolean,
  acceptBounds: boolean,
): DecimalRep {
  let r: u32[] = [];
  let s: u32[] = [];
  let mPlus: u32[] = [];
  let mMinus: u32[] = [];

  if (e2 >= 0) {
    if (lowBoundaryCloser) {
      r = bigShl(bigFromU64(mant), e2 + 2);
      s = bigFromU64(4);
      mPlus = bigShl(bigFromU64(1), e2 + 1);
      mMinus = bigShl(bigFromU64(1), e2);
    } else {
      r = bigShl(bigFromU64(mant), e2 + 1);
      s = bigFromU64(2);
      mPlus = bigShl(bigFromU64(1), e2);
      mMinus = bigShl(bigFromU64(1), e2);
    }
  } else {
    if (lowBoundaryCloser) {
      r = bigShl(bigFromU64(mant), 2);
      s = bigShl(bigFromU64(1), 2 - e2);
      mPlus = bigFromU64(2);
      mMinus = bigFromU64(1);
    } else {
      r = bigShl(bigFromU64(mant), 1);
      s = bigShl(bigFromU64(1), 1 - e2);
      mPlus = bigFromU64(1);
      mMinus = bigFromU64(1);
    }
  }

  let mantBits: i64 = 0;
  let tmp = mant;
  while (tmp !== 0) {
    tmp >>= 1;
    mantBits += 1;
  }
  const approxLog10 = ((e2 + mantBits - 1) as f64) * LOG10_2;
  let k: i64 = Math.floor(approxLog10) as i64;
  k += 1;

  if (k >= 0) {
    s = bigMul(s, bigPow10(k));
  } else {
    const p10 = bigPow10(-k);
    r = bigMul(r, p10);
    mPlus = bigMul(mPlus, p10);
    mMinus = bigMul(mMinus, p10);
  }

  // Adjust k so (r + mPlus) / s is in (0.1, 1].
  while (true) {
    const rPlus = bigAdd(r, mPlus);
    const c = bigCmp(rPlus, s);
    if (acceptBounds ? c >= 0 : c > 0) {
      bigMulAddSmallInPlace(s, 10, 0);
      k += 1;
    } else {
      break;
    }
  }
  while (true) {
    let rPlus10 = bigAdd(r, mPlus);
    bigMulAddSmallInPlace(rPlus10, 10, 0);
    const c = bigCmp(rPlus10, s);
    if (acceptBounds ? c < 0 : c <= 0) {
      bigMulAddSmallInPlace(r, 10, 0);
      bigMulAddSmallInPlace(mPlus, 10, 0);
      bigMulAddSmallInPlace(mMinus, 10, 0);
      k -= 1;
    } else {
      break;
    }
  }

  let digits: u8[] = [];
  while (true) {
    bigMulAddSmallInPlace(r, 10, 0);
    bigMulAddSmallInPlace(mPlus, 10, 0);
    bigMulAddSmallInPlace(mMinus, 10, 0);
    // Quotient digit is in 0..9.
    let digit: u8 = 0;
    while (bigCmp(r, s) >= 0) {
      bigSubInPlace(r, s);
      digit += 1;
    }
    const cmpLow = bigCmp(r, mMinus);
    const low = acceptBounds ? cmpLow <= 0 : cmpLow < 0;
    const rPlus = bigAdd(r, mPlus);
    const cmpHigh = bigCmp(rPlus, s);
    const high = acceptBounds ? cmpHigh >= 0 : cmpHigh > 0;
    if (!low && !high) {
      digits.push((48 + digit) as u8);
    } else {
      if (low && !high) {
        digits.push((48 + digit) as u8);
      } else if (high && !low) {
        digits.push((48 + digit + 1) as u8);
      } else {
        const c = bigCmp(bigShl(r, 1), s);
        if (c < 0) {
          digits.push((48 + digit) as u8);
        } else if (c > 0) {
          digits.push((48 + digit + 1) as u8);
        } else {
          // Exact tie: round to even per ECMAScript Number::toString.
          digits.push((48 + ((digit & 1) === 0 ? digit : digit + 1)) as u8);
        }
      }
      break;
    }
  }

  return { digits, k };
}

function shortestDigitsF64(x: f64): DecimalRep {
  const u = f64ToBits(x);
  const exp = ((u >> 52) & 0x7ff) as i64;
  const frac = u & 0x000fffffffffffff;
  const mant = exp > 0 ? ((1 as u64) << 52) | frac : frac;
  const e2 = exp > 0 ? exp - 1075 : -1074;
  const lowCloser = frac === 0 && exp > 1;
  const acceptBounds = (mant & 1) === 0;
  return dragon4Shortest(mant, e2, lowCloser, acceptBounds);
}

function shortestDigitsF32(x: f32): DecimalRep {
  const u = f32ToBits(x);
  const exp = ((u >> 23) & 0xff) as i64;
  const frac = (u & 0x007fffff) as u64;
  const mant = exp > 0 ? ((1 as u64) << 23) | frac : frac;
  const e2 = exp > 0 ? exp - 150 : -149;
  const lowCloser = frac === 0 && exp > 1;
  const acceptBounds = (mant & 1) === 0;
  return dragon4Shortest(mant, e2, lowCloser, acceptBounds);
}

function pushExponent(out: Mut<u8[]>, exp: i64): void {
  out.push(101); // 'e'
  let e = exp;
  if (e < 0) {
    out.push(45); // '-'
    e = -e;
  } else {
    out.push(43); // '+'
  }
  if (e === 0) {
    out.push(48);
    return;
  }
  let rev: u8[] = [];
  while (e > 0) {
    rev.push((48 + (e % 10)) as u8);
    e /= 10;
  }
  let i = rev.length;
  while (i > 0) {
    i -= 1;
    out.push(rev[i]!);
  }
}

function formatEcmaFromRep(negative: boolean, rep: Ref<DecimalRep>): string {
  const len = rep.digits.length as i64;
  const n = rep.k;
  let out: u8[] = [];
  if (negative) out.push(45);
  if (len <= n && n <= 21) {
    for (let i: usize = 0; i < rep.digits.length; i++) out.push(rep.digits[i]!);
    for (let i = len; i < n; i++) out.push(48);
  } else if (0 < n && n <= 21) {
    for (let i: i64 = 0; i < n; i++) out.push(rep.digits[i as usize]!);
    out.push(46);
    for (let i = n; i < len; i++) out.push(rep.digits[i as usize]!);
  } else if (-6 < n && n <= 0) {
    out.push(48);
    out.push(46);
    for (let i: i64 = 0; i < -n; i++) out.push(48);
    for (let i: usize = 0; i < rep.digits.length; i++) out.push(rep.digits[i]!);
  } else {
    out.push(rep.digits[0]!);
    if (len > 1) {
      out.push(46);
      for (let i: usize = 1; i < rep.digits.length; i++) {
        out.push(rep.digits[i]!);
      }
    }
    pushExponent(out, n - 1);
  }
  return asciiBytesToString(out);
}

// ECMAScript String(x) for f64 (-0 -> "0").
export function formatFloatFish(x: f64): string {
  if (isNaNF64(x)) return "NaN";
  if (isInfF64(x)) return signbitF64(x) ? "-Infinity" : "Infinity";
  if (x === 0.0) return "0";
  const neg = signbitF64(x);
  const rep = shortestDigitsF64(absF64(x));
  return formatEcmaFromRep(neg, rep);
}

// Console/inspect float format for f64 (-0 -> "-0").
export function formatFloatSignedFish(x: f64): string {
  if (x === 0.0 && signbitF64(x)) return "-0";
  return formatFloatFish(x);
}

// ECMAScript String(x) for f32 (-0 -> "0").
export function formatF32Fish(x: f32): string {
  const xd = x as f64;
  if (isNaNF64(xd)) return "NaN";
  if (isInfF64(xd)) return signbitF32(x) ? "-Infinity" : "Infinity";
  if (xd === 0.0) return "0";
  const neg = signbitF32(x);
  const absX = bitsToF32(f32ToBits(x) & (0x7fffffff as u32));
  const rep = shortestDigitsF32(absX);
  return formatEcmaFromRep(neg, rep);
}

// Console/inspect float format for f32 (-0 -> "-0").
export function formatF32SignedFish(x: f32): string {
  if ((x as f64) === 0.0 && signbitF32(x)) return "-0";
  return formatF32Fish(x);
}

// --- toFixed, toExponential, toPrecision ---

function cmpMantPow10(mantBig: Ref<u32[]>, e2: i64, p: i64): i32 {
  let lhs: u32[] = [];
  let rhs: u32[] = [];
  if (p >= 0) {
    if (e2 >= 0) {
      lhs = bigShl(mantBig, e2);
      rhs = bigPow10(p);
    } else {
      lhs = bigClone(mantBig);
      rhs = bigShl(bigPow10(p), -e2);
    }
  } else {
    if (e2 >= 0) {
      lhs = bigMul(bigShl(mantBig, e2), bigPow10(-p));
      rhs = bigFromU64(1);
    } else {
      lhs = bigMul(mantBig, bigPow10(-p));
      rhs = bigShl(bigFromU64(1), -e2);
    }
  }
  return bigCmp(lhs, rhs);
}

// Computes the k significant digits of finite x > 0, rounded half away from zero
// (matching ECMAScript toExponential/toPrecision and `fsh_significant` in numbers.c).
function exactSignificantDigits(x: f64, k: i64): DecimalRep {
  const u = f64ToBits(x);
  const exp = ((u >> 52) & 0x7ff) as i64;
  const frac = u & 0x000fffffffffffff;
  const mant = exp > 0 ? ((1 as u64) << 52) | frac : frac;
  const e2 = exp > 0 ? exp - 1075 : -1074;

  let mantBits: i64 = 0;
  let tmp = mant;
  while (tmp !== 0) {
    tmp >>= 1;
    mantBits += 1;
  }

  // Estimate e = floor(log10(x)), then refine exactly so 10^e <= x < 10^(e+1).
  let e: i64 = Math.floor(((e2 + mantBits - 1) as f64) * LOG10_2) as i64;
  const mantBig = bigFromU64(mant);

  while (cmpMantPow10(mantBig, e2, e + 1) >= 0) e += 1;
  while (cmpMantPow10(mantBig, e2, e) < 0) e -= 1;

  // Scale x by 10^(k - 1 - e) so value is in [10^(k-1), 10^k), then round half up.
  const scale = k - 1 - e;
  let q: u32[] = [];
  let roundUp = false;
  if (scale >= 0) {
    const scaled = bigMul(mantBig, bigPow10(scale));
    if (e2 >= 0) {
      q = bigShl(scaled, e2);
      roundUp = false;
    } else {
      q = bigShr(scaled, -e2);
      roundUp = bigGetBit(scaled, -e2 - 1) === 1;
    }
  } else {
    const p10 = bigPow10(-scale);
    let num: u32[] = [];
    let den: u32[] = [];
    if (e2 >= 0) {
      num = bigShl(mantBig, e2);
      den = p10;
    } else {
      num = mantBig;
      den = bigShl(p10, -e2);
    }
    const dm = bigDivMod(num, den);
    q = dm.q;
    roundUp = bigCmp(bigShl(dm.r, 1), den) >= 0;
  }

  if (roundUp) {
    bigAddSmallInPlace(q, 1);
  }
  let digits = bigToDecimalAscii(q);
  if ((digits.length as i64) > k) {
    digits.pop();
    e += 1;
  }
  return { digits, k: e + 1 };
}

export function formatFixedFish(x: f64, f: i64): string {
  if (f < 0 || f > 100 || isNaNF64(x) || absF64(x) >= 1e21) {
    return formatFloatFish(x);
  }
  const neg = x < 0.0;
  const ax = absF64(x);
  let digits: u8[] = [];
  if (ax === 0.0) {
    digits = [48];
  } else {
    const u = f64ToBits(ax);
    const exp = ((u >> 52) & 0x7ff) as i64;
    const frac = u & 0x000fffffffffffff;
    const mant = exp > 0 ? ((1 as u64) << 52) | frac : frac;
    const e2 = exp > 0 ? exp - 1075 : -1074;
    const scaled = bigMul(bigFromU64(mant), bigPow10(f));
    let q: u32[] = [];
    if (e2 >= 0) {
      q = bigShl(scaled, e2);
    } else {
      q = bigShr(scaled, -e2);
      if (bigGetBit(scaled, -e2 - 1) === 1) {
        bigAddSmallInPlace(q, 1);
      }
    }
    digits = bigToDecimalAscii(q);
  }

  let out: u8[] = [];
  if (neg) out.push(45);
  if (f <= 0) {
    for (let i: usize = 0; i < digits.length; i++) out.push(digits[i]!);
    return asciiBytesToString(out);
  }
  const len = digits.length as i64;
  if (len <= f) {
    out.push(48);
    out.push(46);
    for (let i: i64 = 0; i < f - len; i++) out.push(48);
    for (let i: usize = 0; i < digits.length; i++) out.push(digits[i]!);
  } else {
    const split = (len - f) as usize;
    for (let i: usize = 0; i < split; i++) out.push(digits[i]!);
    out.push(46);
    for (let i = split; i < digits.length; i++) out.push(digits[i]!);
  }
  return asciiBytesToString(out);
}

export function formatExponentialFish(x: f64, f: i64): string {
  if (f < -1 || f > 100 || !isFiniteF64(x)) return formatFloatFish(x);
  let out: u8[] = [];
  let ax = x;
  if (ax < 0.0) {
    out.push(45);
    ax = -ax;
  }
  let digits: u8[] = [];
  let e: i64 = 0;
  if (ax === 0.0) {
    const count = f < 0 ? 1 : f + 1;
    for (let i: i64 = 0; i < count; i++) digits.push(48);
    e = 0;
  } else if (f < 0) {
    const rep = shortestDigitsF64(ax);
    digits = rep.digits;
    e = rep.k - 1;
  } else {
    const rep = exactSignificantDigits(ax, f + 1);
    digits = rep.digits;
    e = rep.k - 1;
  }
  out.push(digits[0]!);
  if (digits.length > 1) {
    out.push(46);
    for (let i: usize = 1; i < digits.length; i++) out.push(digits[i]!);
  }
  pushExponent(out, e);
  return asciiBytesToString(out);
}

export function formatPrecisionFish(x: f64, p: i64): string {
  if (p <= 0 || p > 100 || !isFiniteF64(x)) return formatFloatFish(x);
  let out: u8[] = [];
  let ax = x;
  if (ax < 0.0) {
    out.push(45);
    ax = -ax;
  }
  let digits: u8[] = [];
  let e: i64 = 0;
  if (ax === 0.0) {
    for (let i: i64 = 0; i < p; i++) digits.push(48);
    e = 0;
  } else {
    const rep = exactSignificantDigits(ax, p);
    digits = rep.digits;
    e = rep.k - 1;
  }
  if (e < -6 || e >= p) {
    out.push(digits[0]!);
    if (digits.length > 1) {
      out.push(46);
      for (let i: usize = 1; i < digits.length; i++) out.push(digits[i]!);
    }
    pushExponent(out, e);
  } else if (e >= 0) {
    const whole = (e + 1) as usize;
    for (let i: usize = 0; i < whole; i++) out.push(digits[i]!);
    if (whole < digits.length) {
      out.push(46);
      for (let i = whole; i < digits.length; i++) out.push(digits[i]!);
    }
  } else {
    out.push(48);
    out.push(46);
    for (let i: i64 = 0; i < -(e + 1); i++) out.push(48);
    for (let i: usize = 0; i < digits.length; i++) out.push(digits[i]!);
  }
  return asciiBytesToString(out);
}

// --- Radix formatting for floats and integers ---

function doubleExponent(x: f64): i64 {
  const biased = ((f64ToBits(x) >> 52) & 0x7ff) as i64;
  return biased === 0 ? -1074 : biased - 1075;
}

export function formatRadixFish(x: f64, single: boolean, radix: i64): string {
  if (radix < 2 || radix > 36) return "";
  if (radix === 10) {
    return single ? formatF32Fish(x as f32) : formatFloatFish(x);
  }
  if (isNaNF64(x)) return "NaN";
  if (isInfF64(x)) return signbitF64(x) ? "-Infinity" : "Infinity";

  const negative = x < 0.0;
  const ax = negative ? -x : x;
  let integer = Math.floor(ax);
  let fraction = ax - integer;
  const minSubnormal = bitsToF64(1 as u64);
  let delta = 0.5 * (nextafterPosF64(ax) - ax);
  if (delta < minSubnormal) delta = minSubnormal;

  let fracDigits: u8[] = [];
  if (fraction >= delta) {
    while (true) {
      fraction *= radix as f64;
      delta *= radix as f64;
      const digit = Math.floor(fraction) as i64;
      fracDigits.push(DIGITS_LOWER.charCodeAt(digit as usize) as u8);
      fraction -= digit as f64;
      if (fraction > 0.5 || (fraction === 0.5 && (digit & 1) !== 0)) {
        if (fraction + delta > 1.0) {
          while (true) {
            if (fracDigits.length === 0) {
              integer += 1.0;
              break;
            }
            const c = fracDigits.pop()!;
            const last = c > 57 ? ((c - 97 + 10) as i64) : ((c - 48) as i64);
            if (last + 1 < radix) {
              fracDigits.push(
                DIGITS_LOWER.charCodeAt((last + 1) as usize) as u8,
              );
              break;
            }
          }
          break;
        }
      }
      if (fraction < delta) break;
    }
  }

  let intRev: u8[] = [];
  const rf = radix as f64;
  while (doubleExponent(integer / rf) > 0) {
    integer /= rf;
    intRev.push(48);
  }
  while (true) {
    const remainder = integer % rf;
    intRev.push(DIGITS_LOWER.charCodeAt(remainder as i64 as usize) as u8);
    integer = (integer - remainder) / rf;
    if (integer <= 0.0) break;
  }

  let out: u8[] = [];
  if (negative) out.push(45);
  let i = intRev.length;
  while (i > 0) {
    i -= 1;
    out.push(intRev[i]!);
  }
  if (fracDigits.length > 0) {
    out.push(46);
    for (let j: usize = 0; j < fracDigits.length; j++) {
      out.push(fracDigits[j]!);
    }
  }
  return asciiBytesToString(out);
}

export function formatU128Fish(v: u128): string {
  let rev: u8[] = [];
  let rest = v;
  while (true) {
    rev.push((48 + ((rest % (10 as u128)) as i64)) as u8);
    rest /= 10 as u128;
    if (rest === (0 as u128)) break;
  }
  let out: u8[] = [];
  let i = rev.length;
  while (i > 0) {
    i -= 1;
    out.push(rev[i]!);
  }
  return asciiBytesToString(out);
}

export function formatI128Fish(v: i128): string {
  const negative = v < (0 as i128);
  const mag: u128 = negative ? ~(v as u128) + (1 as u128) : (v as u128);
  const digits = formatU128Fish(mag);
  return negative ? `-${digits}` : digits;
}

export function formatIntToFixedFish(
  v: i128,
  isSigned: boolean,
  f: i64,
): string {
  const base = isSigned ? formatI128Fish(v) : formatU128Fish(v as u128);
  if (f <= 0) return base;
  const clamped = f > 100 ? 100 : f;
  let zeros: u8[] = [];
  zeros.push(46);
  for (let i: i64 = 0; i < clamped; i++) zeros.push(48);
  return `${base}${asciiBytesToString(zeros)}`;
}

export function formatIntRadixFish(
  v: i128,
  isSigned: boolean,
  radix: i64,
): string {
  if (radix < 2 || radix > 36) return "";
  const negative = isSigned && v < (0 as i128);
  let rest: u128 = negative ? ~(v as u128) + (1 as u128) : (v as u128);
  const r = radix as u128;
  let rev: u8[] = [];
  while (true) {
    rev.push(DIGITS_LOWER.charCodeAt((rest % r) as i64 as usize) as u8);
    rest /= r;
    if (rest === (0 as u128)) break;
  }
  let out: u8[] = [];
  if (negative) out.push(45);
  let i = rev.length;
  while (i > 0) {
    i -= 1;
    out.push(rev[i]!);
  }
  return asciiBytesToString(out);
}

// --- Template literal type matching (`fsh_rt_str_fits`) ---

function bytesEqualRange(
  a: Ref<u8[]>,
  aStart: usize,
  b: Ref<u8[]>,
  bStart: usize,
  len: usize,
): boolean {
  for (let i: usize = 0; i < len; i++) {
    if (a[aStart + i]! !== b[bStart + i]!) return false;
  }
  return true;
}

function bytesCompareRange(
  a: Ref<u8[]>,
  aStart: usize,
  b: Ref<u8[]>,
  bStart: usize,
  len: usize,
): i32 {
  for (let i: usize = 0; i < len; i++) {
    const av = a[aStart + i]!;
    const bv = b[bStart + i]!;
    if (av !== bv) return av < bv ? -1 : 1;
  }
  return 0;
}

function sliceBytes(src: Ref<u8[]>, start: usize, len: usize): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < len; i++) out.push(src[start + i]!);
  return out;
}

function matchHole(
  typeBytes: Ref<u8[]>,
  holePos: usize,
  sBytes: Ref<u8[]>,
  pPos: usize,
  n: usize,
): boolean {
  const tag = typeBytes[holePos]!;
  if (tag === 115) return true; // 's'
  if (tag === 110) {
    // 'n'
    if (jsSkipSpaceBytes(sBytes, pPos, pPos + n) === pPos + n) return false;
    const sub = sliceBytes(sBytes, pPos, n);
    const parsed = parseNumberBytes(sub);
    return parsed.ok && isFiniteF64(parsed.value);
  }
  const negative = n > 0 && sBytes[pPos]! === 45;
  const pStart = negative ? pPos + 1 : pPos;
  const pLen = negative ? n - 1 : n;
  let boundPos = holePos;
  if (!negative) {
    while (boundPos < typeBytes.length && typeBytes[boundPos]! !== 32) {
      boundPos += 1;
    }
    boundPos += 1;
  }
  let most: usize = 0;
  while (
    boundPos + most < typeBytes.length &&
    typeBytes[boundPos + most]! >= 48 &&
    typeBytes[boundPos + most]! <= 57
  ) {
    most += 1;
  }
  if (
    pLen === 0 ||
    pLen > most ||
    (sBytes[pStart]! === 48 && (negative || pLen > 1))
  ) {
    return false;
  }
  for (let i: usize = 0; i < pLen; i++) {
    const c = sBytes[pStart + i]!;
    if (c < 48 || c > 57) return false;
  }
  return (
    pLen < most ||
    bytesCompareRange(sBytes, pStart, typeBytes, boundPos, pLen) <= 0
  );
}

type PieceRead = {
  start: usize;
  length: usize;
  next: usize;
};

function readPiece(typeBytes: Ref<u8[]>, at: usize): PieceRead {
  let p = at;
  let length: usize = 0;
  while (p < typeBytes.length && typeBytes[p]! !== 58) {
    length = length * 10 + ((typeBytes[p]! - 48) as usize);
    p += 1;
  }
  const start = p + 1;
  return { start, length, next: start + length };
}

export function strFitsTemplateBytes(
  sBytes: Ref<u8[]>,
  typeBytes: Ref<u8[]>,
): boolean {
  let hole: usize = 0;
  let pipePos: usize = 0;
  while (pipePos < typeBytes.length && typeBytes[pipePos]! !== 124) {
    pipePos += 1;
  }
  let pieces = pipePos + 1;
  let end = sBytes.length;

  const first = readPiece(typeBytes, pieces);
  pieces = first.next;
  let at = first.length;
  if (end < at || !bytesEqualRange(sBytes, 0, typeBytes, first.start, at)) {
    return false;
  }

  const last = readPiece(typeBytes, pieces);
  pieces = last.next;
  if (end < last.length) return false;
  end -= last.length;
  if (
    end < at ||
    !bytesEqualRange(sBytes, end, typeBytes, last.start, last.length)
  ) {
    return false;
  }

  let half = false;
  while (true) {
    let next = hole;
    while (next < typeBytes.length && typeBytes[next]! !== 59) next += 1;
    next += 1;
    let split = half;
    let to = end;
    let pieceLen: usize = 0;
    if (next < typeBytes.length && typeBytes[next]! !== 124) {
      const piece = readPiece(typeBytes, pieces);
      pieces = piece.next;
      pieceLen = piece.length;
      to = at + ((half ? 4 : 0) as usize);
      half = false;
      if (pieceLen > 0) {
        while (
          to + pieceLen <= end &&
          !bytesEqualRange(sBytes, to, typeBytes, piece.start, pieceLen)
        ) {
          to += 1;
        }
        if (to + pieceLen > end) return false;
      } else if (!split) {
        if (at >= end) return false;
        const c = sBytes[at]!;
        half = c >= 0xf0;
        split = half;
        if (!half) {
          to += (c < 0x80 ? 1 : c < 0xe0 ? 2 : 3) as usize;
        }
      }
    }
    const ok = split
      ? typeBytes[hole]! === 115
      : matchHole(typeBytes, hole, sBytes, at, to - at);
    if (!ok) return false;
    if (next < typeBytes.length && typeBytes[next]! === 124) return true;
    at = to + pieceLen;
    hole = next;
  }
}

export function strFitsTemplateFish(s: string, typeDesc: string): boolean {
  return strFitsTemplateBytes(
    stringToUtf8Bytes(s),
    stringToUtf8Bytes(typeDesc),
  );
}
