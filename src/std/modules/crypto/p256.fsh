// Pure-Fish constant-time NIST P-256 (secp256r1):
// - Complete projective point arithmetic (Renes-Costello-Batina, a = -3)
// - Key generation and ECDH
// - ECDSA signing (RFC 6979 deterministic k) and verification (raw 64-byte and strict DER)

import { ctEqBytes, fishHmac, fishSha256 } from "./hash.fsh";

// P-256 field prime p = 2^256 - 2^224 + 2^192 + 2^96 - 1 (4x64-bit little-endian limbs).
const P256_P: u64[] = [
  0xffffffffffffffff,
  0x00000000ffffffff,
  0x0000000000000000,
  0xffffffff00000001,
];

// P-256 curve order n (4x64-bit little-endian limbs).
const P256_N: u64[] = [
  0xf3b9cac2fc632551,
  0xbce6faada7179e84,
  0xffffffffffffffff,
  0xffffffff00000000,
];

// P-256 curve parameter b = 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b.
const P256_B: u64[] = [
  0x3bce3c3e27d2604b,
  0x651d06b0cc53b0f6,
  0xb3ebbd55769886bc,
  0x5ac635d8aa3a93e7,
];

// Base point G = (Gx, Gy).
const P256_GX: u64[] = [
  0xf4a13945d898c296,
  0x77037d812deb33a0,
  0xf8bce6e563a440f2,
  0x6b17d1f2e12c4247,
];

const P256_GY: u64[] = [
  0xcbb6406837bf51f5,
  0x2bce33576b315ece,
  0x8ee7eb4a7c0f9e16,
  0x4fe342e2fe1a7f9b,
];

// (p + 1) / 4 for square root mod p (since p == 3 mod 4).
const P256_SQRT_EXP: u64[] = [
  0x0000000000000000,
  0x0000000040000000,
  0x4000000000000000,
  0x3fffffffc0000000,
];

// p - 2 for Fermat inversion mod p.
const P256_P_MINUS_2: u64[] = [
  0xfffffffffffffffd,
  0x00000000ffffffff,
  0x0000000000000000,
  0xffffffff00000001,
];

// n - 2 for Fermat inversion mod n.
const P256_N_MINUS_2: u64[] = [
  0xf3b9cac2fc63254f,
  0xbce6faada7179e84,
  0xffffffffffffffff,
  0xffffffff00000000,
];

function p256ReadBeU64(b: Ref<u8[]>, off: usize): u64 {
  return (
    ((b[off]! as u64) << (56 as u64)) |
    ((b[off + 1]! as u64) << (48 as u64)) |
    ((b[off + 2]! as u64) << (40 as u64)) |
    ((b[off + 3]! as u64) << (32 as u64)) |
    ((b[off + 4]! as u64) << (24 as u64)) |
    ((b[off + 5]! as u64) << (16 as u64)) |
    ((b[off + 6]! as u64) << (8 as u64)) |
    (b[off + 7]! as u64)
  );
}

function p256WriteBeU64(out: Mut<u8[]>, off: usize, v: u64): void {
  out[off] = ((v >> (56 as u64)) & (0xff as u64)) as u8;
  out[off + 1] = ((v >> (48 as u64)) & (0xff as u64)) as u8;
  out[off + 2] = ((v >> (40 as u64)) & (0xff as u64)) as u8;
  out[off + 3] = ((v >> (32 as u64)) & (0xff as u64)) as u8;
  out[off + 4] = ((v >> (24 as u64)) & (0xff as u64)) as u8;
  out[off + 5] = ((v >> (16 as u64)) & (0xff as u64)) as u8;
  out[off + 6] = ((v >> (8 as u64)) & (0xff as u64)) as u8;
  out[off + 7] = (v & (0xff as u64)) as u8;
}

function u256Zero(): u64[] {
  return [0 as u64, 0 as u64, 0 as u64, 0 as u64];
}

function u256One(): u64[] {
  return [1 as u64, 0 as u64, 0 as u64, 0 as u64];
}

function u256FromBeBytes(b: Ref<u8[]>, off: usize): u64[] {
  return [
    p256ReadBeU64(b, off + 24),
    p256ReadBeU64(b, off + 16),
    p256ReadBeU64(b, off + 8),
    p256ReadBeU64(b, off),
  ];
}

function u256ToBeBytes(a: Ref<u64[]>): u8[] {
  let out: u8[] = new Array(32).fill(0 as u8);
  p256WriteBeU64(out, 0, a[3]!);
  p256WriteBeU64(out, 8, a[2]!);
  p256WriteBeU64(out, 16, a[1]!);
  p256WriteBeU64(out, 24, a[0]!);
  return out;
}

function u256IsZero(a: Ref<u64[]>): boolean {
  return blackBox(a[0]! | a[1]! | a[2]! | a[3]!) === (0 as u64);
}

function u256Eq(a: Ref<u64[]>, b: Ref<u64[]>): boolean {
  const d =
    (a[0]! ^ b[0]!) | (a[1]! ^ b[1]!) | (a[2]! ^ b[2]!) | (a[3]! ^ b[3]!);
  return blackBox(d) === (0 as u64);
}

// Returns -1 if a < b, 0 if a == b, 1 if a > b.
function u256Cmp(a: Ref<u64[]>, b: Ref<u64[]>): i64 {
  for (let i: i64 = 3; i >= 0; i--) {
    const ai = a[i as usize]!;
    const bi = b[i as usize]!;
    if (ai < bi) return -1;
    if (ai > bi) return 1;
  }
  return 0;
}

function u256CSelect(sel: u64, a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  const mask = blackBox((0 as u64).wrappingSub(sel));
  return [
    b[0]! ^ (mask & (a[0]! ^ b[0]!)),
    b[1]! ^ (mask & (a[1]! ^ b[1]!)),
    b[2]! ^ (mask & (a[2]! ^ b[2]!)),
    b[3]! ^ (mask & (a[3]! ^ b[3]!)),
  ];
}

// Constant-time a + b returning { sum, carry }.
function u256AddRaw(a: Ref<u64[]>, b: Ref<u64[]>): { sum: u64[]; carry: u64 } {
  let sum: u64[] = [0, 0, 0, 0];
  let carry: u128 = 0;
  for (let i: usize = 0; i < 4; i++) {
    const t = (a[i]! as u128) + (b[i]! as u128) + carry;
    sum[i] = t as u64;
    carry = t >> (64 as u128);
  }
  return { sum, carry: carry as u64 };
}

// Constant-time a - b returning { diff, borrow }.
function u256SubRaw(
  a: Ref<u64[]>,
  b: Ref<u64[]>,
): { diff: u64[]; borrow: u64 } {
  let diff: u64[] = [0, 0, 0, 0];
  let borrow: u128 = 0;
  for (let i: usize = 0; i < 4; i++) {
    const ai = a[i]! as u128;
    const bi = (b[i]! as u128) + borrow;
    if (ai >= bi) {
      diff[i] = (ai - bi) as u64;
      borrow = 0;
    } else {
      diff[i] = (((1 as u128) << (64 as u128)) + ai - bi) as u64;
      borrow = 1;
    }
  }
  return { diff, borrow: borrow as u64 };
}

function modAdd(a: Ref<u64[]>, b: Ref<u64[]>, m: Ref<u64[]>): u64[] {
  const r = u256AddRaw(a, b);
  const s = u256SubRaw(r.sum, m);
  // Select s.diff if r.carry == 1 or s.borrow == 0.
  const useSub = r.carry | ((1 as u64) - s.borrow);
  return u256CSelect(useSub, s.diff, r.sum);
}

function modSub(a: Ref<u64[]>, b: Ref<u64[]>, m: Ref<u64[]>): u64[] {
  const r = u256SubRaw(a, b);
  const added = u256AddRaw(r.diff, m);
  return u256CSelect(r.borrow, added.sum, r.diff);
}

// Computes -m0^-1 mod 2^64 via Newton's method.
function montInv64(m0: u64): u64 {
  let inv: u64 = 1;
  for (let i: usize = 0; i < 6; i++) {
    inv = inv.wrappingMul((2 as u64).wrappingSub(m0.wrappingMul(inv)));
  }
  return (0 as u64).wrappingSub(inv);
}

// Constant-time CIOS Montgomery multiplication: a * b * R^-1 mod m (R = 2^256).
function montMul(
  a: Ref<u64[]>,
  b: Ref<u64[]>,
  m: Ref<u64[]>,
  mPrime: u64,
): u64[] {
  let t: u64[] = [0, 0, 0, 0, 0];
  for (let i: usize = 0; i < 4; i++) {
    const ai = a[i]! as u128;
    let carry: u128 = 0;
    for (let j: usize = 0; j < 4; j++) {
      const prod = (t[j]! as u128) + ai * (b[j]! as u128) + carry;
      t[j] = prod as u64;
      carry = prod >> (64 as u128);
    }
    const t4 = (t[4]! as u128) + carry;
    t[4] = t4 as u64;
    const t5 = (t4 >> (64 as u128)) as u64;

    const u = t[0]!.wrappingMul(mPrime) as u128;
    let mCarry: u128 = ((t[0]! as u128) + u * (m[0]! as u128)) >> (64 as u128);
    for (let j: usize = 1; j < 4; j++) {
      const prod = (t[j]! as u128) + u * (m[j]! as u128) + mCarry;
      t[j - 1] = prod as u64;
      mCarry = prod >> (64 as u128);
    }
    const top = (t[4]! as u128) + mCarry;
    t[3] = top as u64;
    t[4] = t5 + ((top >> (64 as u128)) as u64);
  }

  let lo: u64[] = [t[0]!, t[1]!, t[2]!, t[3]!];
  const sub = u256SubRaw(lo, m);
  const useSub = (t[4]! !== (0 as u64) ? (1 as u64) : (0 as u64)) |
    ((1 as u64) - sub.borrow);
  return u256CSelect(useSub, sub.diff, lo);
}

// Computes 2^512 mod m by repeated doubling of 1 mod m.
function computeR2Mod(m: Ref<u64[]>): u64[] {
  let r = u256One();
  for (let i: usize = 0; i < 512; i++) {
    r = modAdd(r, r, m);
  }
  return r;
}

function montPow(
  baseMont: Ref<u64[]>,
  exp: Ref<u64[]>,
  m: Ref<u64[]>,
  mPrime: u64,
  oneMont: Ref<u64[]>,
): u64[] {
  let res = oneMont.clone();
  let cur = baseMont.clone();
  for (let limb: usize = 0; limb < 4; limb++) {
    const w = exp[limb]!;
    for (let bit: u64 = 0; bit < 64; bit++) {
      const b = (w >> bit) & (1 as u64);
      const prod = montMul(res, cur, m, mPrime);
      res = u256CSelect(b, prod, res);
      cur = montMul(cur, cur, m, mPrime);
    }
  }
  return res;
}

// ============================================================================
// Field context for P-256 prime p and order n
// ============================================================================

const P_PRIME: u64 = montInv64(P256_P[0]!);
const P_R2: u64[] = computeR2Mod(P256_P);
const P_ONE_MONT: u64[] = montMul(u256One(), P_R2, P256_P, P_PRIME);
const P_B_MONT: u64[] = montMul(P256_B, P_R2, P256_P, P_PRIME);

const N_PRIME: u64 = montInv64(P256_N[0]!);
const N_R2: u64[] = computeR2Mod(P256_N);
const N_ONE_MONT: u64[] = montMul(u256One(), N_R2, P256_N, N_PRIME);

function fpToMont(a: Ref<u64[]>): u64[] {
  return montMul(a, P_R2, P256_P, P_PRIME);
}

function fpFromMont(a: Ref<u64[]>): u64[] {
  return montMul(a, u256One(), P256_P, P_PRIME);
}

function fpAdd(a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  return modAdd(a, b, P256_P);
}

function fpSub(a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  return modSub(a, b, P256_P);
}

function fpMul(a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  return montMul(a, b, P256_P, P_PRIME);
}

function fpSq(a: Ref<u64[]>): u64[] {
  return montMul(a, a, P256_P, P_PRIME);
}

function fpInv(aMont: Ref<u64[]>): u64[] {
  return montPow(aMont, P256_P_MINUS_2, P256_P, P_PRIME, P_ONE_MONT);
}

function fnToMont(a: Ref<u64[]>): u64[] {
  return montMul(a, N_R2, P256_N, N_PRIME);
}

function fnFromMont(a: Ref<u64[]>): u64[] {
  return montMul(a, u256One(), P256_N, N_PRIME);
}

function fnMul(a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  return fnFromMont(montMul(fnToMont(a), fnToMont(b), P256_N, N_PRIME));
}

function fnInv(a: Ref<u64[]>): u64[] {
  return fnFromMont(
    montPow(fnToMont(a), P256_N_MINUS_2, P256_N, N_PRIME, N_ONE_MONT),
  );
}

// ============================================================================
// Complete projective point arithmetic (Renes-Costello-Batina, a = -3)
// Coordinates are stored in Montgomery form mod p.
// ============================================================================

type P256Point = {
  x: u64[];
  y: u64[];
  z: u64[];
};

function p256Identity(): P256Point {
  return { x: u256Zero(), y: P_ONE_MONT.clone(), z: u256Zero() };
}

function p256Generator(): P256Point {
  return {
    x: fpToMont(P256_GX),
    y: fpToMont(P256_GY),
    z: P_ONE_MONT.clone(),
  };
}

// Complete addition for short Weierstrass curves with a = -3 (ePrint 2015/1060, Algorithm 4).
function p256Add(p: Ref<P256Point>, q: Ref<P256Point>): P256Point {
  let t0 = fpMul(p.x, q.x);
  let t1 = fpMul(p.y, q.y);
  let t2 = fpMul(p.z, q.z);
  let t3 = fpAdd(p.x, p.y);
  let t4 = fpAdd(q.x, q.y);
  t3 = fpMul(t3, t4);
  t4 = fpAdd(t0, t1);
  t3 = fpSub(t3, t4);
  t4 = fpAdd(p.y, p.z);
  let x3 = fpAdd(q.y, q.z);
  t4 = fpMul(t4, x3);
  x3 = fpAdd(t1, t2);
  t4 = fpSub(t4, x3);
  x3 = fpAdd(p.x, p.z);
  let y3 = fpAdd(q.x, q.z);
  x3 = fpMul(x3, y3);
  y3 = fpAdd(t0, t2);
  y3 = fpSub(x3, y3);
  let z3 = fpMul(P_B_MONT, t2);
  x3 = fpSub(y3, z3);
  z3 = fpAdd(x3, x3);
  x3 = fpAdd(x3, z3);
  z3 = fpSub(t1, x3);
  x3 = fpAdd(t1, x3);
  y3 = fpMul(P_B_MONT, y3);
  t1 = fpAdd(t2, t2);
  t2 = fpAdd(t1, t2);
  y3 = fpSub(y3, t2);
  y3 = fpSub(y3, t0);
  t1 = fpAdd(y3, y3);
  y3 = fpAdd(t1, y3);
  t1 = fpAdd(t0, t0);
  t0 = fpAdd(t1, t0);
  t0 = fpSub(t0, t2);
  t1 = fpMul(t4, y3);
  t2 = fpMul(t0, y3);
  y3 = fpMul(x3, z3);
  y3 = fpAdd(y3, t2);
  x3 = fpMul(t3, x3);
  x3 = fpSub(x3, t1);
  z3 = fpMul(t4, z3);
  t1 = fpMul(t3, t0);
  z3 = fpAdd(z3, t1);

  return { x: x3, y: y3, z: z3 };
}

function p256Double(p: Ref<P256Point>): P256Point {
  return p256Add(p, p);
}

function p256CSelect(
  sel: u64,
  a: Ref<P256Point>,
  b: Ref<P256Point>,
): P256Point {
  return {
    x: u256CSelect(sel, a.x, b.x),
    y: u256CSelect(sel, a.y, b.y),
    z: u256CSelect(sel, a.z, b.z),
  };
}

// Constant-time scalar multiplication [k]P.
function p256ScalarMul(p: Ref<P256Point>, k: Ref<u64[]>): P256Point {
  let r0 = p256Identity();
  let r1 = { x: p.x.clone(), y: p.y.clone(), z: p.z.clone() };
  for (let limb: i64 = 3; limb >= 0; limb--) {
    const w = k[limb as usize]!;
    for (let bit: i64 = 63; bit >= 0; bit--) {
      const b = (w >> (bit as u64)) & (1 as u64);
      const sum = p256Add(r0, r1);
      const dbl0 = p256Double(r0);
      const dbl1 = p256Double(r1);
      r0 = p256CSelect(b, sum, dbl0);
      r1 = p256CSelect(b, dbl1, sum);
    }
  }
  return r0;
}

function p256ToAffine(p: Ref<P256Point>): { x: u64[]; y: u64[] } | null {
  if (u256IsZero(p.z)) return null;
  const zInv = fpInv(p.z);
  const x = fpFromMont(fpMul(p.x, zInv));
  const y = fpFromMont(fpMul(p.y, zInv));
  return { x, y };
}

function p256IsOnCurve(x: Ref<u64[]>, y: Ref<u64[]>): boolean {
  if (u256Cmp(x, P256_P) >= 0 || u256Cmp(y, P256_P) >= 0) return false;
  const xm = fpToMont(x);
  const ym = fpToMont(y);
  const lhs = fpSq(ym);
  const x2 = fpSq(xm);
  const x3 = fpMul(x2, xm);
  const threeX = fpAdd(fpAdd(xm, xm), xm);
  const rhs = fpAdd(fpSub(x3, threeX), P_B_MONT);
  return u256Eq(lhs, rhs);
}

// Decodes uncompressed (65 bytes, 0x04) or compressed (33 bytes, 0x02/0x03) P-256 point.
function p256DecodePoint(bytes: Ref<u8[]>): P256Point | null {
  if (bytes.length === 65 && bytes[0]! === (0x04 as u8)) {
    const x = u256FromBeBytes(bytes, 1);
    const y = u256FromBeBytes(bytes, 33);
    if (!p256IsOnCurve(x, y)) return null;
    return { x: fpToMont(x), y: fpToMont(y), z: P_ONE_MONT.clone() };
  }
  if (
    bytes.length === 33 &&
    (bytes[0]! === (0x02 as u8) || bytes[0]! === (0x03 as u8))
  ) {
    const x = u256FromBeBytes(bytes, 1);
    if (u256Cmp(x, P256_P) >= 0) return null;
    const xm = fpToMont(x);
    const x3 = fpMul(fpSq(xm), xm);
    const threeX = fpAdd(fpAdd(xm, xm), xm);
    const rhs = fpAdd(fpSub(x3, threeX), P_B_MONT);
    const ymCand = montPow(rhs, P256_SQRT_EXP, P256_P, P_PRIME, P_ONE_MONT);
    if (!u256Eq(fpSq(ymCand), rhs)) return null;
    let y = fpFromMont(ymCand);
    const wantOdd = bytes[0]! === (0x03 as u8);
    const isOdd = (y[0]! & (1 as u64)) === (1 as u64);
    if (isOdd !== wantOdd) {
      y = modSub(u256Zero(), y, P256_P);
    }
    return { x: xm, y: fpToMont(y), z: P_ONE_MONT.clone() };
  }
  return null;
}

function p256ValidScalar(k: Ref<u64[]>): boolean {
  return !u256IsZero(k) && u256Cmp(k, P256_N) < 0;
}

// ============================================================================
// Public P-256 API: keygen, ECDH, ECDSA (RFC 6979 sign + raw/DER verify)
// ============================================================================

// Returns 65-byte uncompressed public key 0x04 || X || Y, or null if privateKey is out of [1, n-1].
export function p256PublicKey(privateKey: Ref<u8[]>): u8[] | null {
  if (privateKey.length !== 32) return null;
  const d = u256FromBeBytes(privateKey, 0);
  if (!p256ValidScalar(d)) return null;
  const pub = p256ToAffine(p256ScalarMul(p256Generator(), d));
  if (pub === null) return null;
  let out: u8[] = new Array(65).fill(0 as u8);
  out[0] = 0x04 as u8;
  const xb = u256ToBeBytes(pub.x);
  const yb = u256ToBeBytes(pub.y);
  for (let i: usize = 0; i < 32; i++) {
    out[1 + i] = xb[i]!;
    out[33 + i] = yb[i]!;
  }
  return out;
}

// P-256 ECDH: returns 32-byte shared x-coordinate, or null if privateKey or peerPublicKey is invalid.
export function p256Ecdh(
  privateKey: Ref<u8[]>,
  peerPublicKey: Ref<u8[]>,
): u8[] | null {
  if (privateKey.length !== 32) return null;
  const d = u256FromBeBytes(privateKey, 0);
  if (!p256ValidScalar(d)) return null;
  const peer = p256DecodePoint(peerPublicKey);
  if (peer === null) return null;
  const shared = p256ToAffine(p256ScalarMul(peer, d));
  if (shared === null) return null;
  return u256ToBeBytes(shared.x);
}

// Reduces a 32-byte big-endian hash to [0, n - 1].
function p256ReduceHash(digest: Ref<u8[]>): u64[] {
  let z = u256FromBeBytes(digest, 0);
  if (u256Cmp(z, P256_N) >= 0) {
    z = u256SubRaw(z, P256_N).diff;
  }
  return z;
}

// RFC 6979 deterministic k generation with SHA-256 for P-256.
function rfc6979GenerateK(
  privBytes: Ref<u8[]>,
  digestReducedBytes: Ref<u8[]>,
): u64[] {
  let v: u8[] = new Array(32).fill(0x01 as u8);
  let k: u8[] = new Array(32).fill(0x00 as u8);

  let m0: u8[] = [];
  for (let i: usize = 0; i < 32; i++) m0.push(v[i]!);
  m0.push(0x00 as u8);
  for (let i: usize = 0; i < 32; i++) m0.push(privBytes[i]!);
  for (let i: usize = 0; i < 32; i++) m0.push(digestReducedBytes[i]!);
  k = fishHmac("sha256", k, m0);
  v = fishHmac("sha256", k, v);

  let m1: u8[] = [];
  for (let i: usize = 0; i < 32; i++) m1.push(v[i]!);
  m1.push(0x01 as u8);
  for (let i: usize = 0; i < 32; i++) m1.push(privBytes[i]!);
  for (let i: usize = 0; i < 32; i++) m1.push(digestReducedBytes[i]!);
  k = fishHmac("sha256", k, m1);
  v = fishHmac("sha256", k, v);

  for (let attempt: usize = 0; attempt < 1000; attempt++) {
    v = fishHmac("sha256", k, v);
    const cand = u256FromBeBytes(v, 0);
    if (p256ValidScalar(cand)) return cand;
    let m2: u8[] = [];
    for (let i: usize = 0; i < 32; i++) m2.push(v[i]!);
    m2.push(0x00 as u8);
    k = fishHmac("sha256", k, m2);
    v = fishHmac("sha256", k, v);
  }
  assert(false, "RFC 6979 failed to find valid nonce");
  return u256One();
}

// Signs a 32-byte digest with P-256 ECDSA (RFC 6979), returning 64-byte raw r || s.
export function p256SignDigest(
  privateKey: Ref<u8[]>,
  digest: Ref<u8[]>,
): u8[] | null {
  if (privateKey.length !== 32 || digest.length !== 32) return null;
  const d = u256FromBeBytes(privateKey, 0);
  if (!p256ValidScalar(d)) return null;

  const z = p256ReduceHash(digest);
  const zBytes = u256ToBeBytes(z);
  const k = rfc6979GenerateK(privateKey, zBytes);

  const rPoint = p256ToAffine(p256ScalarMul(p256Generator(), k));
  if (rPoint === null) return null;
  let r = rPoint.x;
  if (u256Cmp(r, P256_N) >= 0) r = u256SubRaw(r, P256_N).diff;
  if (u256IsZero(r)) return null;

  const kInv = fnInv(k);
  const rd = fnMul(r, d);
  const zPlusRd = modAdd(z, rd, P256_N);
  const s = fnMul(kInv, zPlusRd);
  if (u256IsZero(s)) return null;

  const rBytes = u256ToBeBytes(r);
  const sBytes = u256ToBeBytes(s);
  let sig: u8[] = new Array(64).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) {
    sig[i] = rBytes[i]!;
    sig[32 + i] = sBytes[i]!;
  }
  return sig;
}

// Signs a message with P-256 ECDSA-SHA256 (RFC 6979), returning 64-byte raw r || s.
export function p256Sign(
  privateKey: Ref<u8[]>,
  message: Ref<u8[]>,
): u8[] | null {
  const digest = fishSha256(message);
  return p256SignDigest(privateKey, digest);
}

// Parses a strictly canonical ASN.1 DER INTEGER into 32 big-endian bytes.
function parseDerInt32(
  der: Ref<u8[]>,
  off: usize,
): { value: u8[]; next: usize } | null {
  if (off + 2 > der.length || der[off]! !== (0x02 as u8)) return null;
  const lenByte = der[off + 1]!;
  // For P-256, integer length is at most 33 bytes (short-form DER length only).
  if (lenByte === (0 as u8) || lenByte > (33 as u8)) return null;
  const len: usize = lenByte as usize;
  const start = off + 2;
  if (start + len > der.length) return null;
  const first = der[start]!;
  // Negative integer (MSB set) is invalid.
  if ((first & (0x80 as u8)) !== (0 as u8)) return null;
  // Leading zero byte is only allowed when the next byte has MSB set.
  if (len > 1 && first === (0 as u8) && (der[start + 1]! & (0x80 as u8)) === (0 as u8)) {
    return null;
  }
  const bodyStart: usize = first === (0 as u8) && len > 1 ? start + 1 : start;
  const bodyLen: usize = start + len - bodyStart;
  if (bodyLen > 32) return null;
  let out: u8[] = new Array(32).fill(0 as u8);
  const pad = 32 - bodyLen;
  for (let i: usize = 0; i < bodyLen; i++) {
    out[pad + i] = der[bodyStart + i]!;
  }
  return { value: out, next: start + len };
}

// Parses a strict ASN.1 DER ECDSA signature SEQUENCE { INTEGER r, INTEGER s }.
function parseDerEcdsaSig(der: Ref<u8[]>): { r: u8[]; s: u8[] } | null {
  if (der.length < 8 || der[0]! !== (0x30 as u8)) return null;
  const seqLenByte = der[1]!;
  // Reject indefinite or long-form length for P-256 (max DER length is 70 bytes).
  if ((seqLenByte & (0x80 as u8)) !== (0 as u8)) return null;
  const seqLen: usize = seqLenByte as usize;
  if (2 + seqLen !== der.length) return null;
  const rPart = parseDerInt32(der, 2);
  if (rPart === null) return null;
  const sPart = parseDerInt32(der, rPart.next);
  if (sPart === null) return null;
  if (sPart.next !== der.length) return null;
  return { r: rPart.value, s: sPart.value };
}

// Verifies a P-256 ECDSA signature (r32, s32) against a 32-byte digest.
export function p256VerifyDigest(
  publicKey: Ref<u8[]>,
  digest: Ref<u8[]>,
  rBytes: Ref<u8[]>,
  sBytes: Ref<u8[]>,
): boolean {
  if (digest.length !== 32 || rBytes.length !== 32 || sBytes.length !== 32) {
    return false;
  }
  const qPoint = p256DecodePoint(publicKey);
  if (qPoint === null) return false;

  const r = u256FromBeBytes(rBytes, 0);
  const s = u256FromBeBytes(sBytes, 0);
  if (!p256ValidScalar(r) || !p256ValidScalar(s)) return false;

  const z = p256ReduceHash(digest);
  const w = fnInv(s);
  const u1 = fnMul(z, w);
  const u2 = fnMul(r, w);

  const p1 = p256ScalarMul(p256Generator(), u1);
  const p2 = p256ScalarMul(qPoint, u2);
  const sum = p256ToAffine(p256Add(p1, p2));
  if (sum === null) return false;

  let v = sum.x;
  if (u256Cmp(v, P256_N) >= 0) v = u256SubRaw(v, P256_N).diff;
  return ctEqBytes(u256ToBeBytes(v), u256ToBeBytes(r));
}

// Verifies a P-256 ECDSA-SHA256 signature (either 64-byte raw r || s or strict ASN.1 DER).
export function p256Verify(
  publicKey: Ref<u8[]>,
  message: Ref<u8[]>,
  signature: Ref<u8[]>,
): boolean {
  const digest = fishSha256(message);
  if (signature.length === 64) {
    let r: u8[] = new Array(32).fill(0 as u8);
    let s: u8[] = new Array(32).fill(0 as u8);
    for (let i: usize = 0; i < 32; i++) {
      r[i] = signature[i]!;
      s[i] = signature[32 + i]!;
    }
    return p256VerifyDigest(publicKey, digest, r, s);
  }
  const der = parseDerEcdsaSig(signature);
  if (der === null) return false;
  return p256VerifyDigest(publicKey, digest, der.r, der.s);
}
