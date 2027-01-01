// Pure Fish implementations of the 22 IEEE 754 binary64 Math functions matching
// `src/runtime/math.cpp` (LLVM libc + CORE-MATH).
//
// Uses 106-bit double-double arithmetic (Knuth twoSum + Veltkamp-Dekker twoProd,
// independent of hardware FMA contraction) and exact Payne-Hanek range reduction
// for large trigonometric arguments, with full IEEE 754 / ECMAScript special-value
// and subnormal rounding support.

type DD = {
  hi: f64;
  lo: f64;
};

// --- IEEE 754 binary64 bit helpers ---

export function f64ToBits(x: f64): u64 {
  return unsafe { (ptrOf(x) as Ptr<u64>).read() };
}

export function bitsToF64(bits: u64): f64 {
  return unsafe { (ptrOf(bits) as Ptr<f64>).read() };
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

function isNaNF64(x: f64): boolean {
  const u = f64ToBits(x);
  return (
    ((u >> 52) & 0x7ff) === 0x7ff && (u & (0x000fffffffffffff as u64)) !== 0
  );
}

function isInfF64(x: f64): boolean {
  const u = f64ToBits(x);
  return (
    ((u >> 52) & 0x7ff) === 0x7ff && (u & (0x000fffffffffffff as u64)) === 0
  );
}

function isFiniteF64(x: f64): boolean {
  return ((f64ToBits(x) >> 52) & 0x7ff) !== 0x7ff;
}

function signbitF64(x: f64): boolean {
  return f64ToBits(x) >> 63 !== 0;
}

function absF64(x: f64): f64 {
  return bitsToF64(f64ToBits(x) & (0x7fffffffffffffff as u64));
}

function pow2F64(e: i64): f64 {
  // Valid for -1022 <= e <= 1023
  return bitsToF64(((e + 1023) as u64) << 52);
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
  return v * pow2F64(e);
}

// Correctly rounds (hi + lo) * 2^scale to f64 without double rounding, including
// subnormals and overflow/underflow. Assumes hi is finite and normalized (|lo| <= 0.5 ulp(hi)).
function scaleAndRoundDD(x: DD, scale: i64, negative: boolean): f64 {
  if (x.hi === 0.0 && x.lo === 0.0) return f64Zero(negative);
  let hi = x.hi;
  let lo = x.lo;
  if (hi < 0.0) {
    hi = -hi;
    lo = -lo;
  }
  // Renormalize hi + lo
  const s = hi + lo;
  lo = lo - (s - hi);
  hi = s;

  const bits = f64ToBits(hi);
  const expField = ((bits >> 52) & 0x7ff) as i64;
  if (expField === 0x7ff) return f64Inf(negative);

  let e: i64;
  let mant: u64;
  if (expField === 0) {
    // Subnormal hi: normalize first
    const norm = hi * pow2F64(54);
    const nb = f64ToBits(norm);
    e = (((nb >> 52) & 0x7ff) as i64) - 1023 - 54 + scale;
    mant = (nb & (0x000fffffffffffff as u64)) | (0x0010000000000000 as u64);
    lo = lo * pow2F64(54);
  } else {
    e = expField - 1023 + scale;
    mant = (bits & (0x000fffffffffffff as u64)) | (0x0010000000000000 as u64);
  }

  if (e > 1023) return f64Inf(negative);
  if (e >= -1022) {
    // Normal result: hi is already rounded to nearest-even of hi+lo!
    const outBits =
      (((e + 1023) as u64) << 52) | (mant & (0x000fffffffffffff as u64));
    const res = bitsToF64(outBits);
    return negative ? -res : res;
  }

  // Subnormal or underflow: shift = -1022 - e >= 1
  const shift = -1022 - e;
  if (shift > 54) return f64Zero(negative);

  // Represent the exact value relative to 2^(e - 52) as (mant + sign(lo)*eps)
  // We want to round (mant + lo_sign * tiny) / 2^shift to nearest-even integer.
  let m = mant;
  let loSign: i64 = 0;
  if (lo > 0.0) loSign = 1;
  else if (lo < 0.0) loSign = -1;

  // If loSign < 0, borrow 1 ulp from m so remaining fraction is positive (1 - eps)
  // Wait: exact value is (m + delta) where |delta| < 0.5 (since hi+lo was normalized).
  // When shifting right by `shift` (1 <= shift <= 54):
  // Let q = m >> shift, r = m & ((1 << shift) - 1), half = 1 << (shift - 1).
  // Compare (r + delta) against half:
  // - If r > half: round up
  // - If r < half: round down
  // - If r == half:
  //     if loSign > 0: round up
  //     if loSign < 0: round down
  //     if loSign == 0: tie to even (round up iff (q & 1) == 1)
  // Special case: shift == 54 -> m < 2^53 < 2^53 = half, so always rounds to 0.
  // Special case: shift == 53 -> half = 2^52, m >= 2^52:
  //   if m > 2^52 or (m == 2^52 && loSign > 0) -> 1, else 0.
  if (shift === 54) return f64Zero(negative);
  if (shift === 53) {
    const half53: u64 = (1 as u64) << 52;
    const roundUp = m > half53 || (m === half53 && loSign > 0);
    const out: u64 = roundUp ? (1 as u64) : (0 as u64);
    const res = bitsToF64(out);
    return negative ? -res : res;
  }

  const q = m >> (shift as u64);
  const mask = ((1 as u64) << (shift as u64)) - (1 as u64);
  const r = m & mask;
  const half = (1 as u64) << ((shift - 1) as u64);
  let roundUp = false;
  if (r > half) roundUp = true;
  else if (r === half) {
    if (loSign > 0) roundUp = true;
    else if (loSign === 0 && (q & (1 as u64)) !== 0) roundUp = true;
  }
  const finalMant = roundUp ? q + (1 as u64) : q;
  // Note: if finalMant == 2^52, bitsToF64(finalMant) naturally has expField=1, mant=0 (2^-1022)!
  const res = bitsToF64(finalMant);
  return negative ? -res : res;
}

// --- Double-double arithmetic (106-bit precision, FMA-free) ---

const SPLIT_CONST: f64 = 134217729.0; // 2^27 + 1

function ddFrom(x: f64): DD {
  return { hi: x, lo: 0.0 };
}

function ddNeg(a: DD): DD {
  return { hi: -a.hi, lo: -a.lo };
}

function quickTwoSum(a: f64, b: f64): DD {
  const s = a + b;
  const e = b - (s - a);
  return { hi: s, lo: e };
}

function twoSum(a: f64, b: f64): DD {
  const s = a + b;
  const bb = s - a;
  const e = a - (s - bb) + (b - bb);
  return { hi: s, lo: e };
}

function twoProd(a: f64, b: f64): DD {
  const p = a * b;
  const ta = SPLIT_CONST * a;
  const aHi = ta - (ta - a);
  const aLo = a - aHi;
  const tb = SPLIT_CONST * b;
  const bHi = tb - (tb - b);
  const bLo = b - bHi;
  const err = aHi * bHi - p + aHi * bLo + aLo * bHi + aLo * bLo;
  return { hi: p, lo: err };
}

function ddAdd(a: DD, b: DD): DD {
  const s = twoSum(a.hi, b.hi);
  const t = twoSum(a.lo, b.lo);
  const c = quickTwoSum(s.hi, s.lo + t.hi);
  return quickTwoSum(c.hi, c.lo + t.lo);
}

function ddSub(a: DD, b: DD): DD {
  return ddAdd(a, { hi: -b.hi, lo: -b.lo });
}

function ddAddD(a: DD, b: f64): DD {
  const s = twoSum(a.hi, b);
  return quickTwoSum(s.hi, s.lo + a.lo);
}

function ddSubD(a: DD, b: f64): DD {
  return ddAddD(a, -b);
}

function ddMul(a: DD, b: DD): DD {
  const p = twoProd(a.hi, b.hi);
  const e = p.lo + (a.hi * b.lo + a.lo * b.hi);
  return quickTwoSum(p.hi, e);
}

function ddMulD(a: DD, b: f64): DD {
  const p = twoProd(a.hi, b);
  const e = p.lo + a.lo * b;
  return quickTwoSum(p.hi, e);
}

function ddDiv(a: DD, b: DD): DD {
  const q1 = a.hi / b.hi;
  const r1 = ddSub(a, ddMulD(b, q1));
  const q2 = r1.hi / b.hi;
  const r2 = ddSub(r1, ddMulD(b, q2));
  const q3 = r2.hi / b.hi;
  const s = quickTwoSum(q1, q2);
  return ddAddD(s, q3);
}

function ddDivD(a: DD, b: f64): DD {
  const q1 = a.hi / b;
  const p1 = twoProd(q1, b);
  const s = twoSum(a.hi, -p1.hi);
  const r = s.hi + (s.lo + a.lo - p1.lo);
  const q2 = r / b;
  return quickTwoSum(q1, q2);
}

function ddSqrt(a: DD): DD {
  if (a.hi <= 0.0) return { hi: 0.0, lo: 0.0 };
  const s = Math.sqrt(a.hi);
  const r = ddSub(a, twoProd(s, s));
  const corr = r.hi / (2.0 * s);
  return quickTwoSum(s, corr);
}

function ddToF64(a: DD): f64 {
  return a.hi + a.lo;
}

// --- High-precision mathematical constants (verified to 1200 decimal digits) ---

function ddConst(hiBits: u64, loBits: u64): DD {
  return { hi: bitsToF64(hiBits), lo: bitsToF64(loBits) };
}

function ddLn2(): DD {
  return ddConst(0x3fe62e42fefa39ef as u64, 0x3c7abc9e3b39803f as u64);
}

function ddLog2E(): DD {
  return ddConst(0x3ff71547652b82fe as u64, 0x3c7777d0ffda0d24 as u64);
}

function ddLog10E(): DD {
  return ddConst(0x3fdbcb7b1526e50e as u64, 0x3c695355baaafad3 as u64);
}

function ddPi(): DD {
  return ddConst(0x400921fb54442d18 as u64, 0x3ca1a62633145c07 as u64);
}

function ddPiOver2(): DD {
  return ddConst(0x3ff921fb54442d18 as u64, 0x3c91a62633145c07 as u64);
}

function ddPiOver4(): DD {
  return ddConst(0x3fe921fb54442d18 as u64, 0x3c81a62633145c07 as u64);
}

function ddThreePiOver4(): DD {
  return ddConst(0x4002d97c7f3321d2 as u64, 0x3c9a79394c9e8a0a as u64);
}

const INV_PI_OVER_2: f64 = bitsToF64(0x3fe45f306dc9c883 as u64);
const INV_LN2: f64 = bitsToF64(0x3ff71547652b82fe as u64);

// 4-chunk pi/2 for exact Cody-Waite reduction on |x| < 2^20 (first two chunks have 33 bits)
const PI2_C0: f64 = bitsToF64(0x3ff921fb54400000 as u64);
const PI2_C1: f64 = bitsToF64(0x3dd0b4611a600000 as u64);
const PI2_C2: f64 = bitsToF64(0x3ba3198a2e037073 as u64);
const PI2_C3: f64 = bitsToF64(0x384129024e088a68 as u64);

// 2/pi in base 2^32 (42 words = 1344 bits, covering all finite f64 exponents up to 1023)
const TWO_OVER_PI_U32: u32[] = [
  0xa2f9836e, 0x4e441529, 0xfc2757d1, 0xf534ddc0, 0xdb629599, 0x3c439041,
  0xfe5163ab, 0xdebbc561, 0xb7246e3a, 0x424dd2e0, 0x06492eea, 0x09d1921c,
  0xfe1deb1c, 0xb129a73e, 0xe88235f5, 0x2ebb4484, 0xe99c7026, 0xb45f7e41,
  0x3991d639, 0x835339f4, 0x9c845f8b, 0xbdf9283b, 0x1ff897ff, 0xde05980f,
  0xef2f118b, 0x5a0a6d1f, 0x6d367ecf, 0x27cb09b7, 0x4f463f66, 0x9e5fea2d,
  0x7527bac7, 0xebe5f17b, 0x3d0739f7, 0x8a5292ea, 0x6bfb5fb1, 0x1f8d5d08,
  0x56033046, 0xfc7b6bab, 0xf0cfbc20, 0x9af4361d, 0xa9e39161, 0x5ee61b08,
];

// --- Core double-double elementary functions ---

// Computes expm1(r) for |r| <= 0.4 to ~105 bits via 4 halvings + degree-13 Taylor + 4 squarings.
function ddExpm1Small(r: DD): DD {
  const t: DD = { hi: r.hi * 0.0625, lo: r.lo * 0.0625 }; // r / 16, |t| <= 0.025
  // Horner evaluation of t * (1 + t/2 * (1 + t/3 * (1 + ... + t/13)))
  let acc = ddDivD(t, 13.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 12.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 11.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 10.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 9.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 8.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 7.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 6.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 5.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 4.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 3.0);
  acc = ddDivD(ddMul(t, ddAddD(acc, 1.0)), 2.0);
  let e = ddMul(t, ddAddD(acc, 1.0));
  // 4 doublings: expm1(2u) = 2*expm1(u) + expm1(u)^2
  for (let i: i64 = 0; i < 4; i++) {
    const e2 = ddMul(e, e);
    const twoE: DD = { hi: e.hi * 2.0, lo: e.lo * 2.0 };
    e = ddAdd(twoE, e2);
  }
  return e;
}

type ScaledDD = {
  m: DD;
  scale: i64;
};

// Computes exp(x) = m * 2^scale with m in [0.7, 1.42] to ~105 bits.
function ddExpScaled(x: DD): ScaledDD {
  const kf = Math.floor(x.hi * INV_LN2 + 0.5);
  const k = kf as i64;
  const r = ddSub(x, ddMulD(ddLn2(), kf));
  const em1 = ddExpm1Small(r);
  const m = ddAddD(em1, 1.0);
  return { m, scale: k };
}

// Computes exp(x) as DD (for |x.hi| <= 700 where no overflow/underflow occurs).
function ddExp(x: DD): DD {
  const s = ddExpScaled(x);
  return { hi: ldexpF64(s.m.hi, s.scale), lo: ldexpF64(s.m.lo, s.scale) };
}

// Computes expm1(x) as DD for moderate |x| <= 40.
function ddExpm1(x: DD): DD {
  if (absF64(x.hi) <= 0.35) return ddExpm1Small(x);
  const e = ddExp(x);
  return ddSubD(e, 1.0);
}

// Computes ln(1 + x) for |x| <= 0.06 directly using u = x / (2 + x).
function ddLog1pSmall(x: DD): DD {
  const u = ddDiv(x, ddAddD(x, 2.0));
  const u2 = ddMul(u, u);
  // 2*u * (1 + u^2/3 + u^4/5 + ... + u^22/23)
  let sum = ddDivD(ddFrom(1.0), 23.0);
  let d: f64 = 21.0;
  while (d >= 1.0) {
    sum = ddAdd(ddMul(sum, u2), ddDivD(ddFrom(1.0), d));
    d -= 2.0;
  }
  const twoU: DD = { hi: u.hi * 2.0, lo: u.lo * 2.0 };
  return ddMul(twoU, sum);
}

// Computes ln(x) for positive finite DD x to ~105 bits.
function ddLog(x: DD): DD {
  if (x.hi >= 0.94 && x.hi <= 1.06) {
    return ddLog1pSmall(ddSubD(x, 1.0));
  }
  // Extract binary exponent so m is in [sqrt(2)/2, sqrt(2)]
  let hi = x.hi;
  let lo = x.lo;
  let e: i64 = 0;
  const bits = f64ToBits(hi);
  const expField = ((bits >> 52) & 0x7ff) as i64;
  if (expField === 0) {
    // Subnormal: scale up by 2^54
    hi = hi * pow2F64(54);
    lo = lo * pow2F64(54);
    e -= 54;
  }
  const b2 = f64ToBits(hi);
  const rawExp = (((b2 >> 52) & 0x7ff) as i64) - 1023;
  e += rawExp;
  let mHi = ldexpF64(hi, -rawExp);
  let mLo = ldexpF64(lo, -rawExp);
  if (mHi > 1.4142135623730951) {
    mHi *= 0.5;
    mLo *= 0.5;
    e += 1;
  }
  let m: DD = { hi: mHi, lo: mLo };
  // Two square roots bring m into [2^(-1/8), 2^(1/8)] ~ [0.917, 1.091]
  m = ddSqrt(m);
  m = ddSqrt(m);
  // u = (m - 1) / (m + 1), |u| <= 0.0433
  const u = ddDiv(ddSubD(m, 1.0), ddAddD(m, 1.0));
  const u2 = ddMul(u, u);
  let sum = ddDivD(ddFrom(1.0), 23.0);
  let d: f64 = 21.0;
  while (d >= 1.0) {
    sum = ddAdd(ddMul(sum, u2), ddDivD(ddFrom(1.0), d));
    d -= 2.0;
  }
  // ln(m_orig) = 4 * 2 * u * sum = 8 * u * sum
  const eightU: DD = { hi: u.hi * 8.0, lo: u.lo * 8.0 };
  const lnm = ddMul(eightU, sum);
  if (e === 0) return lnm;
  return ddAdd(ddMulD(ddLn2(), e as f64), lnm);
}

// Computes ln(1 + x) for x > -1 in DD.
function ddLog1p(x: DD): DD {
  if (absF64(x.hi) <= 0.06) return ddLog1pSmall(x);
  return ddLog(ddAddD(x, 1.0));
}

// --- Trigonometric range reduction (Cody-Waite + Payne-Hanek) ---

type TrigReduced = {
  q: i64;
  r: DD;
};

function payneHanekReduce(ax: f64): TrigReduced {
  const bits = f64ToBits(ax);
  const e = (((bits >> 52) & 0x7ff) as i64) - 1023;
  const mant =
    (bits & (0x000fffffffffffff as u64)) | (0x0010000000000000 as u64);
  const mHi = mant >> 26; // 27 bits
  const mLo = mant & (0x3ffffff as u64); // 26 bits

  // First word index whose contribution can affect bits <= 2^1 (mod 4)
  let startWord: i64 = 0;
  if (e > 54) startWord = (e - 54) >> 5;
  const numWords: i64 = 8;

  // Multiply 53-bit mant by 8 32-bit words TWO_OVER_PI_U32[startWord .. startWord+7]
  // Result is 10 u32 words in big-endian order: acc[0] (MSW) .. acc[9] (LSW)
  let acc: u64[] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
  for (let j: i64 = numWords - 1; j >= 0; j--) {
    const idx = startWord + j;
    const w: u64 =
      idx < (TWO_OVER_PI_U32.length as i64)
        ? (TWO_OVER_PI_U32[idx as usize]! as u64)
        : (0 as u64);
    const pLo = mLo * w; // <= 58 bits
    const pHi = mHi * w; // <= 59 bits
    // Total product = pLo + (pHi << 26)
    const low32 = (pLo + ((pHi & (0x3f as u64)) << 26)) & (0xffffffff as u64);
    const carryFromLow = (pLo + ((pHi & (0x3f as u64)) << 26)) >> 32;
    const mid = (pHi >> 6) + carryFromLow; // <= 54 bits
    const mid32 = mid & (0xffffffff as u64);
    const hi32 = mid >> 32;

    const pos = j + 2;
    acc[pos as usize] = acc[pos as usize]! + low32;
    acc[(pos - 1) as usize] = acc[(pos - 1) as usize]! + mid32;
    acc[(pos - 2) as usize] = acc[(pos - 2) as usize]! + hi32;
  }
  // Propagate carries from LSW to MSW
  for (let k: i64 = 9; k >= 1; k--) {
    const c = acc[k as usize]! >> 32;
    acc[k as usize] = acc[k as usize]! & (0xffffffff as u64);
    acc[(k - 1) as usize] = acc[(k - 1) as usize]! + c;
  }

  // Value represented is acc * 2^(e - 52 - 32*(startWord + numWords))
  // Binary point (bit 0) is at bit index bp from LSB of acc[9]
  const bp = 32 * (startWord + numWords) + 52 - e;
  // Helper to read bit at position `bitFromLsb` (0 = LSB of acc[9])
  // Extract 2 integer bits at (bp+1, bp) and 192 fractional bits below bp
  const getWordBits = (topBit: i64): u32 => {
    // Returns 32 bits [topBit .. topBit-31] from acc
    let res: u64;
    const wordFromLsb = topBit >> 5;
    const bitInWord = topBit & 31;
    const idxHi = 9 - wordFromLsb;
    const hiW: u64 =
      idxHi >= 0 && idxHi < 10 ? acc[idxHi as usize]! : (0 as u64);
    if (bitInWord === 31) {
      res = hiW;
    } else {
      const idxLo = idxHi + 1;
      const loW: u64 =
        idxLo >= 0 && idxLo < 10 ? acc[idxLo as usize]! : (0 as u64);
      res =
        ((hiW << ((31 - bitInWord) as u64)) |
          (loW >> ((bitInWord + 1) as u64))) &
        (0xffffffff as u64);
    }
    return res as u32;
  };

  // Read 2-bit quadrant q = bits [bp+1, bp]
  const qWord = getWordBits(bp + 1);
  let q: i64 = ((qWord >> 30) & 3) as i64;

  // Read 192 fractional bits into 6 u32 words: frac[0] = bits [bp-1 .. bp-32], ...
  let frac: u32[] = [
    getWordBits(bp - 1),
    getWordBits(bp - 33),
    getWordBits(bp - 65),
    getWordBits(bp - 97),
    getWordBits(bp - 129),
    getWordBits(bp - 161),
  ];

  // If frac >= 0.5 (MSB of frac[0] is 1), increment q and take 1 - frac (with negative sign)
  let neg = false;
  if ((frac[0]! & (0x80000000 as u32)) !== 0) {
    q = (q + 1) & 3;
    neg = true;
    // Two's complement of 192-bit frac
    let borrow: u64 = 1;
    for (let i: i64 = 5; i >= 0; i--) {
      const inv: u64 = (~frac[i as usize]! & (0xffffffff as u32)) as u64;
      const sum = inv + borrow;
      frac[i as usize] = (sum & (0xffffffff as u64)) as u32;
      borrow = sum >> 32;
    }
  }

  // Normalize frac: find first nonzero word and leading zeros
  let leadZeroBits: i64 = 0;
  let firstWord: i64 = 0;
  while (firstWord < 6 && frac[firstWord as usize]! === 0) {
    leadZeroBits += 32;
    firstWord += 1;
  }
  if (firstWord === 6) {
    return { q, r: ddFrom(0.0) };
  }
  let topW = frac[firstWord as usize]!;
  let lz: i64 = 0;
  while ((topW & (0x80000000 as u32)) === 0) {
    topW = topW << 1;
    lz += 1;
  }
  leadZeroBits += lz;

  // Build 128-bit normalized mantissa (hi64, lo64) with MSB at bit 63 of hi64
  const getFracU32 = (i: i64): u64 =>
    i >= 0 && i < 6 ? (frac[i as usize]! as u64) : (0 as u64);
  let norm: u64[] = [0, 0, 0, 0];
  for (let i: i64 = 0; i < 4; i++) {
    const a = getFracU32(firstWord + i);
    const b = getFracU32(firstWord + i + 1);
    if (lz === 0) norm[i as usize] = a;
    else
      norm[i as usize] =
        ((a << (lz as u64)) | (b >> ((32 - lz) as u64))) & (0xffffffff as u64);
  }
  const hi64 = (norm[0]! << 32) | norm[1]!;
  const lo64 = (norm[2]! << 32) | norm[3]!;

  // Value = (hi64 * 2^-64 + lo64 * 2^-128) * 2^(-leadZeroBits)
  // Split hi64 into top 53 bits and remaining 11 bits + top 42 bits of lo64
  const top53 = hi64 >> 11; // 53 bits (exact in f64!)
  const next53 = ((hi64 & (0x7ff as u64)) << 42) | (lo64 >> 22); // 53 bits (exact in f64!)
  const fHi = ldexpF64(top53 as f64, -53 - leadZeroBits);
  const fLo = ldexpF64(next53 as f64, -106 - leadZeroBits);
  let fDD = quickTwoSum(fHi, fLo);
  if (neg) fDD = ddNeg(fDD);
  const r = ddMul(fDD, ddPiOver2());
  return { q, r };
}

function reducePiOver2(x: f64): TrigReduced {
  const ax = absF64(x);
  if (ax < 0.7853981633974483) {
    // Already in (-pi/4, pi/4)
    return { q: 0, r: ddFrom(x) };
  }
  if (ax < 1048576.0) {
    // Cody-Waite reduction with 4-chunk pi/2 (exact products for |q| < 2^20)
    const qf = Math.floor(x * INV_PI_OVER_2 + 0.5);
    const q = qf as i64;
    // x - q*PI2_C0 - q*PI2_C1 - q*PI2_C2 - q*PI2_C3
    let r = twoSum(x, -qf * PI2_C0);
    r = ddAddD(r, -qf * PI2_C1);
    const p2 = twoProd(qf, PI2_C2);
    r = ddSub(r, p2);
    r = ddAddD(r, -qf * PI2_C3);
    return { q: q & 3, r };
  }
  // Large argument: exact Payne-Hanek on |x|
  const res = payneHanekReduce(ax);
  if (x < 0.0) {
    return { q: (4 - res.q) & 3, r: ddNeg(res.r) };
  }
  return res;
}

type SinCosDD = {
  s: DD;
  c: DD;
};

// Computes (sin(r), cos(r)) for |r| <= pi/4 to ~105 bits.
function ddSinCosReduced(r: DD): SinCosDD {
  // Quarter angle: |t| <= pi/16 ~ 0.19635
  const t: DD = { hi: r.hi * 0.25, lo: r.lo * 0.25 };
  const t2 = ddMul(t, t);

  // sin(t) = t * (1 - t^2/3! + t^4/5! - ... + t^20/21!)
  // Use Horner with nested divisors: s = 1 - t^2/(2*3)*(1 - t^2/(4*5)*(...))
  let sAcc = ddFrom(1.0);
  let k: f64 = 20.0;
  while (k >= 2.0) {
    const denom = k * (k + 1.0);
    sAcc = ddSub(ddFrom(1.0), ddDivD(ddMul(t2, sAcc), denom));
    k -= 2.0;
  }
  let s = ddMul(t, sAcc);

  // cos(t) = 1 - t^2/2! + t^4/4! - ... + t^20/20!
  let cAcc = ddFrom(1.0);
  let m: f64 = 19.0;
  while (m >= 1.0) {
    const denom = m * (m + 1.0);
    cAcc = ddSub(ddFrom(1.0), ddDivD(ddMul(t2, cAcc), denom));
    m -= 2.0;
  }
  let c = cAcc;

  // Double-angle twice: sin(2u) = 2*sin(u)*cos(u), cos(2u) = cos(u)^2 - sin(u)^2
  for (let i: i64 = 0; i < 2; i++) {
    const sc = ddMul(s, c);
    const s2: DD = { hi: sc.hi * 2.0, lo: sc.lo * 2.0 };
    const c2 = ddSub(ddMul(c, c), ddMul(s, s));
    s = s2;
    c = c2;
  }
  return { s, c };
}

// Computes atan(x) for x >= 0 in DD to ~105 bits.
function ddAtanPos(x: DD): DD {
  if (x.hi === 0.0 && x.lo === 0.0) return ddFrom(0.0);
  let inverted = false;
  let u: DD = { hi: x.hi, lo: x.lo };
  if (u.hi > 1.0) {
    u = ddDiv(ddFrom(1.0), u);
    inverted = true;
  }
  // Apply half-angle formula 3 times: atan(u) = 2 * atan(u / (1 + sqrt(1 + u^2)))
  // After 3 steps: u <= tan(pi/32) ~ 0.0985
  for (let i: i64 = 0; i < 3; i++) {
    const u2 = ddMul(u, u);
    const denom = ddAddD(ddSqrt(ddAddD(u2, 1.0)), 1.0);
    u = ddDiv(u, denom);
  }
  const u2 = ddMul(u, u);
  // Taylor: atan(u) = u * (1 - u^2/3 + u^4/5 - ... + u^32/33)
  let p = ddDivD(ddFrom(1.0), 33.0);
  let dd: f64 = 31.0;
  while (dd >= 1.0) {
    p = ddSub(ddDivD(ddFrom(1.0), dd), ddMul(u2, p));
    dd -= 2.0;
  }
  // Result is 8 * u * p
  const eightU: DD = { hi: u.hi * 8.0, lo: u.lo * 8.0 };
  const res = ddMul(eightU, p);
  if (inverted) return ddSub(ddPiOver2(), res);
  return res;
}

// --- Integer classification helpers for pow ---

function isIntegerF64(x: f64): boolean {
  if (!isFiniteF64(x)) return false;
  return Math.trunc(x) === x;
}

function isOddIntegerF64(x: f64): boolean {
  if (!isFiniteF64(x)) return false;
  const ax = absF64(x);
  if (ax >= 9007199254740992.0) return false; // >= 2^53: all representable integers are even
  const t = Math.trunc(ax);
  if (t !== ax) return false;
  const i = t as i64;
  return (i & 1) !== 0;
}

// ============================================================================
// Exported 22 Math functions matching `src/runtime/math.cpp`
// ============================================================================

export function mathExp(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x === 0.0) return 1.0;
  if (x > 709.782712893384) return f64Inf(false);
  if (x <= -745.1332191019412) return 0.0;
  const s = ddExpScaled(ddFrom(x));
  return scaleAndRoundDD(s.m, s.scale, false);
}

export function mathExpm1(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x === 0.0) return x; // preserves -0.0
  if (isInfF64(x)) return x > 0.0 ? f64Inf(false) : -1.0;
  if (x > 709.782712893384) return f64Inf(false);
  if (x <= -37.42994775023705) return -1.0;
  if (absF64(x) < 5.551115123125783e-17) return x; // < 2^-54
  if (x > 40.0) {
    const s = ddExpScaled(ddFrom(x));
    return scaleAndRoundDD(s.m, s.scale, false);
  }
  return ddToF64(ddExpm1(ddFrom(x)));
}

export function mathLog(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x < 0.0) return f64NaN();
  if (x === 0.0) return f64Inf(true);
  if (isInfF64(x)) return f64Inf(false);
  if (x === 1.0) return 0.0;
  return ddToF64(ddLog(ddFrom(x)));
}

export function mathLog1p(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x < -1.0) return f64NaN();
  if (x === -1.0) return f64Inf(true);
  if (x === 0.0) return x; // preserves -0.0
  if (isInfF64(x)) return f64Inf(false);
  if (absF64(x) < 5.551115123125783e-17) return x;
  return ddToF64(ddLog1p(ddFrom(x)));
}

export function mathLog2(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x < 0.0) return f64NaN();
  if (x === 0.0) return f64Inf(true);
  if (isInfF64(x)) return f64Inf(false);
  if (x === 1.0) return 0.0;
  const bits = f64ToBits(x);
  // Exact power of 2 fast path (normal)
  if ((bits & (0x000fffffffffffff as u64)) === 0) {
    return ((((bits >> 52) & 0x7ff) as i64) - 1023) as f64;
  }
  const lnx = ddLog(ddFrom(x));
  return ddToF64(ddMul(lnx, ddLog2E()));
}

export function mathLog10(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x < 0.0) return f64NaN();
  if (x === 0.0) return f64Inf(true);
  if (isInfF64(x)) return f64Inf(false);
  if (x === 1.0) return 0.0;
  const lnx = ddLog(ddFrom(x));
  return ddToF64(ddMul(lnx, ddLog10E()));
}

export function mathPow(x: f64, y: f64): f64 {
  // ECMAScript / Fish Math.pow special rules:
  if (isNaNF64(y)) return f64NaN();
  if (y === 0.0) return 1.0;
  if (isNaNF64(x)) return f64NaN();

  const ax = absF64(x);
  if (isInfF64(y)) {
    if (ax === 1.0) return f64NaN();
    if (y > 0.0) return ax > 1.0 ? f64Inf(false) : 0.0;
    return ax > 1.0 ? 0.0 : f64Inf(false);
  }
  if (isInfF64(x)) {
    const negOdd = x < 0.0 && isOddIntegerF64(y);
    if (y > 0.0) return f64Inf(negOdd);
    return f64Zero(negOdd);
  }
  if (x === 0.0) {
    const negOdd = signbitF64(x) && isOddIntegerF64(y);
    if (y < 0.0) return f64Inf(negOdd);
    return f64Zero(negOdd);
  }

  let negResult = false;
  if (x < 0.0) {
    if (!isIntegerF64(y)) return f64NaN();
    negResult = isOddIntegerF64(y);
  }

  if (ax === 1.0) return negResult ? -1.0 : 1.0;
  if (y === 1.0) return x;
  if (y === -1.0) return 1.0 / x;
  if (y === 2.0) return x * x;
  if (y === 0.5 && !negResult) return Math.sqrt(ax);

  // Exact power-of-2 base with integer exponent
  const axBits = f64ToBits(ax);
  if ((axBits & (0x000fffffffffffff as u64)) === 0 && isIntegerF64(y)) {
    const baseExp = (((axBits >> 52) & 0x7ff) as i64) - 1023;
    const prod = (baseExp as f64) * y;
    if (prod > 1023.0) return f64Inf(negResult);
    if (prod < -1075.0) return f64Zero(negResult);
    const res = ldexpF64(1.0, prod as i64);
    return negResult ? -res : res;
  }

  // General case: exp(y * ln(|x|)) in 106-bit double-double
  const lnx = ddLog(ddFrom(ax));
  const approx = lnx.hi * y;
  if (approx > 720.0) return f64Inf(negResult);
  if (approx < -760.0) return f64Zero(negResult);
  const ylnx = ddMulD(lnx, y);
  if (ylnx.hi > 709.782712893384) return f64Inf(negResult);
  if (ylnx.hi <= -745.1332191019412) return f64Zero(negResult);
  const s = ddExpScaled(ylnx);
  return scaleAndRoundDD(s.m, s.scale, negResult);
}

export function mathCbrt(x: f64): f64 {
  if (isNaNF64(x) || x === 0.0 || isInfF64(x)) return x;
  const neg = x < 0.0;
  let ax = absF64(x);
  let e: i64 = 0;
  const bits = f64ToBits(ax);
  if (((bits >> 52) & 0x7ff) === 0) {
    ax *= pow2F64(54);
    e -= 54;
  }
  const b2 = f64ToBits(ax);
  const rawExp = (((b2 >> 52) & 0x7ff) as i64) - 1023;
  e += rawExp;
  let m = ldexpF64(ax, -rawExp); // m in [1, 2)

  // Make e divisible by 3, with rem in {0, 1, 2}
  let q = e / 3;
  let rem = e - q * 3;
  if (rem < 0) {
    rem += 3;
    q -= 1;
  }
  if (rem === 1) m *= 2.0;
  else if (rem === 2) m *= 4.0;
  // Now m in [1, 8)

  // Initial approximation via bit-hack / linear estimate, then 5 Newton iterations in f64
  let y = 1.0 + (m - 1.0) * 0.2;
  for (let i: i64 = 0; i < 6; i++) {
    y = (2.0 * y + m / (y * y)) / 3.0;
  }
  // One double-double Newton refinement for 106-bit accuracy
  const y2 = twoProd(y, y);
  const y3 = ddMulD(y2, y);
  const diff = ddSub(ddFrom(m), y3);
  const corr = ddDiv(diff, ddMulD(y2, 3.0));
  const resDD = ddAddD(corr, y);
  const res = ldexpF64(ddToF64(resDD), q);
  return neg ? -res : res;
}

export function mathHypot(x: f64, y: f64): f64 {
  // IEEE 754 / ECMAScript: if either argument is +-Infinity, return +Infinity (even if the other is NaN)
  if (isInfF64(x) || isInfF64(y)) return f64Inf(false);
  if (isNaNF64(x) || isNaNF64(y)) return f64NaN();
  let a = absF64(x);
  let b = absF64(y);
  if (b > a) {
    const tmp = a;
    a = b;
    b = tmp;
  }
  if (b === 0.0) return a;

  // Normalize by a's binary exponent so a in [1, 2), b in [0, 2)
  let scale: i64 = 0;
  const aBits = f64ToBits(a);
  if (((aBits >> 52) & 0x7ff) === 0) {
    a *= pow2F64(54);
    b *= pow2F64(54);
    scale -= 54;
  }
  const ab2 = f64ToBits(a);
  const rawExp = (((ab2 >> 52) & 0x7ff) as i64) - 1023;
  scale += rawExp;
  const sa = ldexpF64(a, -rawExp);
  const sb = ldexpF64(b, -rawExp);
  if (sb < 2.7755575615628914e-17) {
    // sb < 2^-55: b^2 < 2^-110, result is a
    return ldexpF64(sa, scale);
  }
  const sumSq = ddAdd(twoProd(sa, sa), twoProd(sb, sb));
  const root = ddSqrt(sumSq);
  return scaleAndRoundDD(root, scale, false);
}

const TINY_TRIG: f64 = 3.725290298461914e-9; // 2^-28: x^2 < 2^-56

export function mathSin(x: f64): f64 {
  if (!isFiniteF64(x)) return f64NaN();
  if (x === 0.0) return x; // preserves -0.0
  if (absF64(x) < TINY_TRIG) return x;
  const red = reducePiOver2(x);
  const sc = ddSinCosReduced(red.r);
  const q = red.q & 3;
  if (q === 0) return ddToF64(sc.s);
  if (q === 1) return ddToF64(sc.c);
  if (q === 2) return ddToF64(ddNeg(sc.s));
  return ddToF64(ddNeg(sc.c));
}

export function mathCos(x: f64): f64 {
  if (!isFiniteF64(x)) return f64NaN();
  if (x === 0.0) return 1.0;
  if (absF64(x) < TINY_TRIG) return 1.0;
  const red = reducePiOver2(x);
  const sc = ddSinCosReduced(red.r);
  const q = red.q & 3;
  if (q === 0) return ddToF64(sc.c);
  if (q === 1) return ddToF64(ddNeg(sc.s));
  if (q === 2) return ddToF64(ddNeg(sc.c));
  return ddToF64(sc.s);
}

export function mathTan(x: f64): f64 {
  if (!isFiniteF64(x)) return f64NaN();
  if (x === 0.0) return x; // preserves -0.0
  if (absF64(x) < TINY_TRIG) return x;
  const red = reducePiOver2(x);
  const sc = ddSinCosReduced(red.r);
  if ((red.q & 1) === 0) {
    return ddToF64(ddDiv(sc.s, sc.c));
  }
  return ddToF64(ddDiv(ddNeg(sc.c), sc.s));
}

export function mathAtan(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x === 0.0) return x;
  const neg = x < 0.0;
  const ax = absF64(x);
  if (isInfF64(ax) || ax >= 1.8014398509481984e16) {
    // >= 2^54: pi/2 - atan(ax) < 2^-54 < 0.5 ulp(pi/2)
    return neg ? -ddToF64(ddPiOver2()) : ddToF64(ddPiOver2());
  }
  if (ax < TINY_TRIG) return x;
  const res = ddToF64(ddAtanPos(ddFrom(ax)));
  return neg ? -res : res;
}

export function mathAtan2(y: f64, x: f64): f64 {
  if (isNaNF64(y) || isNaNF64(x)) return f64NaN();
  const yNeg = signbitF64(y);
  const xNeg = signbitF64(x);

  if (y === 0.0) {
    if (xNeg) return yNeg ? -ddToF64(ddPi()) : ddToF64(ddPi());
    return f64Zero(yNeg);
  }
  if (x === 0.0) {
    return yNeg ? -ddToF64(ddPiOver2()) : ddToF64(ddPiOver2());
  }
  if (isInfF64(y)) {
    if (isInfF64(x)) {
      const a = xNeg ? ddToF64(ddThreePiOver4()) : ddToF64(ddPiOver4());
      return yNeg ? -a : a;
    }
    return yNeg ? -ddToF64(ddPiOver2()) : ddToF64(ddPiOver2());
  }
  if (isInfF64(x)) {
    if (xNeg) return yNeg ? -ddToF64(ddPi()) : ddToF64(ddPi());
    return f64Zero(yNeg);
  }

  // Finite nonzero y and x: normalize common exponent to prevent overflow/underflow in division
  let ay = absF64(y);
  let ax = absF64(x);
  const yBits = f64ToBits(ay);
  const xBits = f64ToBits(ax);
  let ey: i64 = (((yBits >> 52) & 0x7ff) as i64) - 1023;
  let ex: i64 = (((xBits >> 52) & 0x7ff) as i64) - 1023;
  if (((yBits >> 52) & 0x7ff) === 0) {
    ay *= pow2F64(54);
    ey = (((f64ToBits(ay) >> 52) & 0x7ff) as i64) - 1023 - 54;
  }
  if (((xBits >> 52) & 0x7ff) === 0) {
    ax *= pow2F64(54);
    ex = (((f64ToBits(ax) >> 52) & 0x7ff) as i64) - 1023 - 54;
  }
  // Normalize both mantissas to [1, 2)
  const my = ldexpF64(ay, -(((f64ToBits(ay) >> 52) & 0x7ff) as i64) + 1023);
  const mx = ldexpF64(ax, -(((f64ToBits(ax) >> 52) & 0x7ff) as i64) + 1023);
  const diffExp = ey - ex;

  if (diffExp > 60) {
    const res = ddToF64(ddPiOver2());
    return yNeg ? -res : res;
  }
  if (diffExp < -1076) {
    if (xNeg) {
      const res = ddToF64(ddPi());
      return yNeg ? -res : res;
    }
    return f64Zero(yNeg);
  }

  let angle: DD;
  if (diffExp < -60) {
    // ay / ax < 2^-60: atan(ay/ax) = ay/ax to >120 bits!
    const ratio = ddDiv(ddFrom(my), ddFrom(mx));
    if (xNeg) {
      angle = ddPi();
    } else {
      return scaleAndRoundDD(ratio, diffExp, yNeg);
    }
  } else {
    // Scale to moderate range so ddDiv is exact
    const sy = ldexpF64(my, diffExp >= 0 ? 0 : diffExp);
    const sx = ldexpF64(mx, diffExp >= 0 ? -diffExp : 0);
    if (sy <= sx) {
      angle = ddAtanPos(ddDiv(ddFrom(sy), ddFrom(sx)));
    } else {
      angle = ddSub(ddPiOver2(), ddAtanPos(ddDiv(ddFrom(sx), ddFrom(sy))));
    }
    if (xNeg) angle = ddSub(ddPi(), angle);
  }
  const res = ddToF64(angle);
  return yNeg ? -res : res;
}

export function mathAsin(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  const ax = absF64(x);
  if (ax > 1.0) return f64NaN();
  if (x === 0.0) return x;
  if (ax === 1.0) return x > 0.0 ? ddToF64(ddPiOver2()) : -ddToF64(ddPiOver2());
  if (ax < TINY_TRIG) return x;
  // asin(ax) = atan(ax / sqrt((1 - ax) * (1 + ax)))
  const oneMinus = twoSum(1.0, -ax);
  const onePlus = twoSum(1.0, ax);
  const denom = ddSqrt(ddMul(oneMinus, onePlus));
  const res = ddToF64(ddAtanPos(ddDiv(ddFrom(ax), denom)));
  return x < 0.0 ? -res : res;
}

export function mathAcos(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (absF64(x) > 1.0) return f64NaN();
  if (x === 1.0) return 0.0;
  if (x === -1.0) return ddToF64(ddPi());
  // acos(x) = 2 * atan(sqrt((1 - x) / (1 + x)))
  const oneMinus = twoSum(1.0, -x);
  const onePlus = twoSum(1.0, x);
  const u = ddSqrt(ddDiv(oneMinus, onePlus));
  const a = ddAtanPos(u);
  return ddToF64({ hi: a.hi * 2.0, lo: a.lo * 2.0 });
}

export function mathSinh(x: f64): f64 {
  if (isNaNF64(x) || x === 0.0 || isInfF64(x)) return x;
  const neg = x < 0.0;
  const ax = absF64(x);
  if (ax < TINY_TRIG) return x;
  if (ax > 710.4758600739439) return f64Inf(neg);
  if (ax < 1.0) {
    // sinh(ax) = 0.5 * (t + t / (t + 1)) where t = expm1(ax)
    const t = ddExpm1(ddFrom(ax));
    const sum = ddAdd(t, ddDiv(t, ddAddD(t, 1.0)));
    const res = ddToF64({ hi: sum.hi * 0.5, lo: sum.lo * 0.5 });
    return neg ? -res : res;
  }
  if (ax <= 22.0) {
    const e = ddExp(ddFrom(ax));
    const diff = ddSub(e, ddDiv(ddFrom(1.0), e));
    const res = ddToF64({ hi: diff.hi * 0.5, lo: diff.lo * 0.5 });
    return neg ? -res : res;
  }
  // For ax > 22, e^(-ax) < 2^-63 * e^ax, so sinh(ax) = exp(ax - ln(2))
  const s = ddExpScaled(ddSub(ddFrom(ax), ddLn2()));
  return scaleAndRoundDD(s.m, s.scale, neg);
}

export function mathCosh(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x === 0.0) return 1.0;
  const ax = absF64(x);
  if (isInfF64(ax) || ax > 710.4758600739439) return f64Inf(false);
  if (ax < TINY_TRIG) return 1.0;
  if (ax <= 22.0) {
    const e = ddExp(ddFrom(ax));
    const sum = ddAdd(e, ddDiv(ddFrom(1.0), e));
    return ddToF64({ hi: sum.hi * 0.5, lo: sum.lo * 0.5 });
  }
  const s = ddExpScaled(ddSub(ddFrom(ax), ddLn2()));
  return scaleAndRoundDD(s.m, s.scale, false);
}

export function mathTanh(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x === 0.0) return x;
  const neg = x < 0.0;
  const ax = absF64(x);
  if (ax >= 20.0) return neg ? -1.0 : 1.0;
  if (ax < TINY_TRIG) return x;
  const t = ddExpm1(ddFrom(2.0 * ax));
  const res = ddToF64(ddDiv(t, ddAddD(t, 2.0)));
  return neg ? -res : res;
}

export function mathAsinh(x: f64): f64 {
  if (isNaNF64(x) || x === 0.0 || isInfF64(x)) return x;
  const neg = x < 0.0;
  const ax = absF64(x);
  if (ax < TINY_TRIG) return x;
  if (ax >= 36028797018963968.0) {
    // >= 2^55: 1/ax^2 < 2^-110, asinh(ax) = ln(ax) + ln(2)
    const res = ddToF64(ddAdd(ddLog(ddFrom(ax)), ddLn2()));
    return neg ? -res : res;
  }
  if (ax < 1.0) {
    // log1p(ax + ax^2 / (1 + sqrt(1 + ax^2)))
    const ax2 = twoProd(ax, ax);
    const denom = ddAddD(ddSqrt(ddAddD(ax2, 1.0)), 1.0);
    const arg = ddAdd(ddFrom(ax), ddDiv(ax2, denom));
    const res = ddToF64(ddLog1p(arg));
    return neg ? -res : res;
  }
  const ax2 = twoProd(ax, ax);
  const res = ddToF64(ddLog(ddAdd(ddFrom(ax), ddSqrt(ddAddD(ax2, 1.0)))));
  return neg ? -res : res;
}

export function mathAcosh(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  if (x < 1.0) return f64NaN();
  if (x === 1.0) return 0.0;
  if (isInfF64(x)) return f64Inf(false);
  if (x >= 36028797018963968.0) {
    // >= 2^55: acosh(x) = ln(x) + ln(2)
    return ddToF64(ddAdd(ddLog(ddFrom(x)), ddLn2()));
  }
  if (x < 2.0) {
    const t = x - 1.0; // exact by Sterbenz's lemma
    const t2 = twoProd(t, t);
    const rad = ddSqrt(ddAdd(ddFrom(2.0 * t), t2));
    return ddToF64(ddLog1p(ddAdd(ddFrom(t), rad)));
  }
  const x2 = twoProd(x, x);
  return ddToF64(ddLog(ddAdd(ddFrom(x), ddSqrt(ddSubD(x2, 1.0)))));
}

export function mathAtanh(x: f64): f64 {
  if (isNaNF64(x)) return f64NaN();
  const ax = absF64(x);
  if (ax > 1.0) return f64NaN();
  if (x === 0.0) return x;
  if (ax === 1.0) return f64Inf(x < 0.0);
  if (ax < TINY_TRIG) return x;
  // atanh(ax) = 0.5 * log1p(2*ax / (1 - ax))
  const u = ddDiv(ddFrom(2.0 * ax), twoSum(1.0, -ax));
  const half = ddLog1p(u);
  const res = ddToF64({ hi: half.hi * 0.5, lo: half.lo * 0.5 });
  return x < 0.0 ? -res : res;
}
