// Pure-Fish constant-time Curve25519 primitives:
// - X25519 (RFC 7748)
// - Ed25519 (RFC 8032)

import { ctEqBytes, fishSha512 } from "./hash.fsh";

const MASK51: u64 = 0x7ffffffffffff as u64;
const MASK51_128: u128 = 0x7ffffffffffff as u128;

// ============================================================================
// Field arithmetic over GF(2^255 - 19) using 5x51-bit limbs
// ============================================================================

function feZero(): u64[] {
  return [0 as u64, 0 as u64, 0 as u64, 0 as u64, 0 as u64];
}

function feOne(): u64[] {
  return [1 as u64, 0 as u64, 0 as u64, 0 as u64, 0 as u64];
}

function c25519ReadLeU64(b: Ref<u8[]>, off: usize): u64 {
  return (
    (b[off]! as u64) |
    ((b[off + 1]! as u64) << (8 as u64)) |
    ((b[off + 2]! as u64) << (16 as u64)) |
    ((b[off + 3]! as u64) << (24 as u64)) |
    ((b[off + 4]! as u64) << (32 as u64)) |
    ((b[off + 5]! as u64) << (40 as u64)) |
    ((b[off + 6]! as u64) << (48 as u64)) |
    ((b[off + 7]! as u64) << (56 as u64))
  );
}

function c25519WriteLeU64(out: Mut<u8[]>, off: usize, v: u64): void {
  out[off] = (v & (0xff as u64)) as u8;
  out[off + 1] = ((v >> (8 as u64)) & (0xff as u64)) as u8;
  out[off + 2] = ((v >> (16 as u64)) & (0xff as u64)) as u8;
  out[off + 3] = ((v >> (24 as u64)) & (0xff as u64)) as u8;
  out[off + 4] = ((v >> (32 as u64)) & (0xff as u64)) as u8;
  out[off + 5] = ((v >> (40 as u64)) & (0xff as u64)) as u8;
  out[off + 6] = ((v >> (48 as u64)) & (0xff as u64)) as u8;
  out[off + 7] = ((v >> (56 as u64)) & (0xff as u64)) as u8;
}

// Loads 32 little-endian bytes, masking bit 255 to 0.
function feFromBytes(b: Ref<u8[]>): u64[] {
  const w0 = c25519ReadLeU64(b, 0);
  const w1 = c25519ReadLeU64(b, 8);
  const w2 = c25519ReadLeU64(b, 16);
  const w3 = c25519ReadLeU64(b, 24) & (0x7fffffffffffffff as u64);
  const l0 = w0 & MASK51;
  const l1 = ((w0 >> (51 as u64)) | (w1 << (13 as u64))) & MASK51;
  const l2 = ((w1 >> (38 as u64)) | (w2 << (26 as u64))) & MASK51;
  const l3 = ((w2 >> (25 as u64)) | (w3 << (39 as u64))) & MASK51;
  const l4 = (w3 >> (12 as u64)) & MASK51;
  return [l0, l1, l2, l3, l4];
}

// Checks whether 32-byte little-endian integer (with bit 255 cleared) is strictly < 2^255 - 19.
function isCanonicalFeBytes(b: Ref<u8[]>): boolean {
  const w0 = c25519ReadLeU64(b, 0);
  const w1 = c25519ReadLeU64(b, 8);
  const w2 = c25519ReadLeU64(b, 16);
  const w3 = c25519ReadLeU64(b, 24) & (0x7fffffffffffffff as u64);
  const u64Max: u64 = 0xffffffffffffffff;
  const p0: u64 = 0xffffffffffffffed;
  if (w3 < (0x7fffffffffffffff as u64)) return true;
  if (w2 < u64Max) return true;
  if (w1 < u64Max) return true;
  return w0 < p0;
}

function feReduce(h: Mut<u64[]>): void {
  let c = h[0]! >> (51 as u64);
  h[0] = h[0]! & MASK51;
  h[1] = h[1]! + c;
  c = h[1]! >> (51 as u64);
  h[1] = h[1]! & MASK51;
  h[2] = h[2]! + c;
  c = h[2]! >> (51 as u64);
  h[2] = h[2]! & MASK51;
  h[3] = h[3]! + c;
  c = h[3]! >> (51 as u64);
  h[3] = h[3]! & MASK51;
  h[4] = h[4]! + c;
  c = h[4]! >> (51 as u64);
  h[4] = h[4]! & MASK51;
  h[0] = h[0]! + c * (19 as u64);
  c = h[0]! >> (51 as u64);
  h[0] = h[0]! & MASK51;
  h[1] = h[1]! + c;
}

// Canonical 32-byte little-endian encoding in [0, 2^255 - 19), constant-time.
function feToBytes(f: Ref<u64[]>): u8[] {
  let h = f.clone();
  feReduce(h);
  feReduce(h);

  // Constant-time conditional subtraction of p: compute q = h + 19 - 2^255.
  let q0 = h[0]! + (19 as u64);
  let c = q0 >> (51 as u64);
  q0 = q0 & MASK51;
  let q1 = h[1]! + c;
  c = q1 >> (51 as u64);
  q1 = q1 & MASK51;
  let q2 = h[2]! + c;
  c = q2 >> (51 as u64);
  q2 = q2 & MASK51;
  let q3 = h[3]! + c;
  c = q3 >> (51 as u64);
  q3 = q3 & MASK51;
  let q4 = h[4]! + c;
  const geP = q4 >> (51 as u64);
  q4 = q4 & MASK51;

  const mask = blackBox((0 as u64).wrappingSub(geP));
  const keep = ~mask;
  const r0 = (h[0]! & keep) | (q0 & mask);
  const r1 = (h[1]! & keep) | (q1 & mask);
  const r2 = (h[2]! & keep) | (q2 & mask);
  const r3 = (h[3]! & keep) | (q3 & mask);
  const r4 = (h[4]! & keep) | (q4 & mask);

  const w0 = r0 | (r1 << (51 as u64));
  const w1 = (r1 >> (13 as u64)) | (r2 << (38 as u64));
  const w2 = (r2 >> (26 as u64)) | (r3 << (25 as u64));
  const w3 = (r3 >> (39 as u64)) | (r4 << (12 as u64));

  let out: u8[] = new Array(32).fill(0 as u8);
  c25519WriteLeU64(out, 0, w0);
  c25519WriteLeU64(out, 8, w1);
  c25519WriteLeU64(out, 16, w2);
  c25519WriteLeU64(out, 24, w3);
  return out;
}

function feAdd(a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  let out: u64[] = [
    a[0]! + b[0]!,
    a[1]! + b[1]!,
    a[2]! + b[2]!,
    a[3]! + b[3]!,
    a[4]! + b[4]!,
  ];
  feReduce(out);
  return out;
}

function feSub(a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  // Add 2*p to prevent underflow: 2*p = (2^52 - 38, 2^52 - 2, 2^52 - 2, 2^52 - 2, 2^52 - 2).
  let out: u64[] = [
    a[0]! + (0xfffffffffffda as u64) - b[0]!,
    a[1]! + (0xffffffffffffe as u64) - b[1]!,
    a[2]! + (0xffffffffffffe as u64) - b[2]!,
    a[3]! + (0xffffffffffffe as u64) - b[3]!,
    a[4]! + (0xffffffffffffe as u64) - b[4]!,
  ];
  feReduce(out);
  return out;
}

function feNeg(a: Ref<u64[]>): u64[] {
  return feSub(feZero(), a);
}

function feMul(a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  const a0 = a[0]! as u128;
  const a1 = a[1]! as u128;
  const a2 = a[2]! as u128;
  const a3 = a[3]! as u128;
  const a4 = a[4]! as u128;

  const b0 = b[0]! as u128;
  const b1 = b[1]! as u128;
  const b2 = b[2]! as u128;
  const b3 = b[3]! as u128;
  const b4 = b[4]! as u128;

  const b1_19 = b1 * (19 as u128);
  const b2_19 = b2 * (19 as u128);
  const b3_19 = b3 * (19 as u128);
  const b4_19 = b4 * (19 as u128);

  let t0 = a0 * b0 + a1 * b4_19 + a2 * b3_19 + a3 * b2_19 + a4 * b1_19;
  let t1 = a0 * b1 + a1 * b0 + a2 * b4_19 + a3 * b3_19 + a4 * b2_19;
  let t2 = a0 * b2 + a1 * b1 + a2 * b0 + a3 * b4_19 + a4 * b3_19;
  let t3 = a0 * b3 + a1 * b2 + a2 * b1 + a3 * b0 + a4 * b4_19;
  let t4 = a0 * b4 + a1 * b3 + a2 * b2 + a3 * b1 + a4 * b0;

  let c = t0 >> (51 as u128);
  t0 = t0 & MASK51_128;
  t1 += c;
  c = t1 >> (51 as u128);
  t1 = t1 & MASK51_128;
  t2 += c;
  c = t2 >> (51 as u128);
  t2 = t2 & MASK51_128;
  t3 += c;
  c = t3 >> (51 as u128);
  t3 = t3 & MASK51_128;
  t4 += c;
  c = t4 >> (51 as u128);
  t4 = t4 & MASK51_128;
  t0 += c * (19 as u128);
  c = t0 >> (51 as u128);
  t0 = t0 & MASK51_128;
  t1 += c;

  return [t0 as u64, t1 as u64, t2 as u64, t3 as u64, t4 as u64];
}

function feSq(a: Ref<u64[]>): u64[] {
  return feMul(a, a);
}

function feSqN(a: Ref<u64[]>, n: usize): u64[] {
  let r = a.clone();
  for (let i: usize = 0; i < n; i++) r = feSq(r);
  return r;
}

function feMulSmall(a: Ref<u64[]>, s: u64): u64[] {
  const sv = s as u128;
  let t0 = (a[0]! as u128) * sv;
  let t1 = (a[1]! as u128) * sv;
  let t2 = (a[2]! as u128) * sv;
  let t3 = (a[3]! as u128) * sv;
  let t4 = (a[4]! as u128) * sv;

  let c = t0 >> (51 as u128);
  t0 = t0 & MASK51_128;
  t1 += c;
  c = t1 >> (51 as u128);
  t1 = t1 & MASK51_128;
  t2 += c;
  c = t2 >> (51 as u128);
  t2 = t2 & MASK51_128;
  t3 += c;
  c = t3 >> (51 as u128);
  t3 = t3 & MASK51_128;
  t4 += c;
  c = t4 >> (51 as u128);
  t4 = t4 & MASK51_128;
  t0 += c * (19 as u128);
  c = t0 >> (51 as u128);
  t0 = t0 & MASK51_128;
  t1 += c;
  return [t0 as u64, t1 as u64, t2 as u64, t3 as u64, t4 as u64];
}

// Computes z^(2^255 - 21) = z^-1 mod p.
function feInvert(z: Ref<u64[]>): u64[] {
  const z2 = feSq(z);
  const z9 = feMul(feSqN(z2, 2), z);
  const z11 = feMul(z9, z2);
  const t0 = feMul(feSq(z11), z9);
  const t1 = feMul(feSqN(t0, 5), t0);
  const t2 = feMul(feSqN(t1, 10), t1);
  const t3 = feMul(feSqN(t2, 20), t2);
  const t4 = feMul(feSqN(t3, 10), t1);
  const t5 = feMul(feSqN(t4, 50), t4);
  const t6 = feMul(feSqN(t5, 100), t5);
  const t7 = feMul(feSqN(t6, 50), t4);
  return feMul(feSqN(t7, 5), z11);
}

// Computes z^(2^252 - 3) mod p.
function fePow22523(z: Ref<u64[]>): u64[] {
  const z2 = feSq(z);
  const z9 = feMul(feSqN(z2, 2), z);
  const z11 = feMul(z9, z2);
  const t0 = feMul(feSq(z11), z9);
  const t1 = feMul(feSqN(t0, 5), t0);
  const t2 = feMul(feSqN(t1, 10), t1);
  const t3 = feMul(feSqN(t2, 20), t2);
  const t4 = feMul(feSqN(t3, 10), t1);
  const t5 = feMul(feSqN(t4, 50), t4);
  const t6 = feMul(feSqN(t5, 100), t5);
  const t7 = feMul(feSqN(t6, 50), t4);
  return feMul(feSqN(t7, 2), z);
}

function feEq(a: Ref<u64[]>, b: Ref<u64[]>): boolean {
  return ctEqBytes(feToBytes(a), feToBytes(b));
}

function feIsZero(a: Ref<u64[]>): boolean {
  const bytes = feToBytes(a);
  let acc: u8 = 0;
  for (let i: usize = 0; i < 32; i++) acc = (acc | bytes[i]!) as u8;
  return blackBox(acc) === (0 as u8);
}

function feCSwap(swap: u64, a: Mut<u64[]>, b: Mut<u64[]>): void {
  const mask = blackBox((0 as u64).wrappingSub(swap));
  for (let i: usize = 0; i < 5; i++) {
    const diff = mask & (a[i]! ^ b[i]!);
    a[i] = a[i]! ^ diff;
    b[i] = b[i]! ^ diff;
  }
}

function feCSelect(sel: u64, a: Ref<u64[]>, b: Ref<u64[]>): u64[] {
  const mask = blackBox((0 as u64).wrappingSub(sel));
  return [
    b[0]! ^ (mask & (a[0]! ^ b[0]!)),
    b[1]! ^ (mask & (a[1]! ^ b[1]!)),
    b[2]! ^ (mask & (a[2]! ^ b[2]!)),
    b[3]! ^ (mask & (a[3]! ^ b[3]!)),
    b[4]! ^ (mask & (a[4]! ^ b[4]!)),
  ];
}

// ============================================================================
// X25519 (RFC 7748)
// ============================================================================

export function x25519(scalar: Ref<u8[]>, uCoord: Ref<u8[]>): u8[] {
  assert(scalar.length === 32, "X25519 scalar must be 32 bytes");
  assert(uCoord.length === 32, "X25519 u-coordinate must be 32 bytes");

  let k = scalar.clone();
  k[0] = (k[0]! & (248 as u8)) as u8;
  k[31] = ((k[31]! & (127 as u8)) | (64 as u8)) as u8;

  const x1 = feFromBytes(uCoord);
  let x2 = feOne();
  let z2 = feZero();
  let x3 = x1.clone();
  let z3 = feOne();
  let swap: u64 = 0;

  for (let t: i64 = 254; t >= 0; t--) {
    const kt: u64 = ((k[(t >> 3) as usize]! >> ((t & 7) as u8)) &
      (1 as u8)) as u64;
    swap = swap ^ kt;
    feCSwap(swap, x2, x3);
    feCSwap(swap, z2, z3);
    swap = kt;

    const a = feAdd(x2, z2);
    const aa = feSq(a);
    const b = feSub(x2, z2);
    const bb = feSq(b);
    const e = feSub(aa, bb);
    const c = feAdd(x3, z3);
    const d = feSub(x3, z3);
    const da = feMul(d, a);
    const cb = feMul(c, b);
    x3 = feSq(feAdd(da, cb));
    z3 = feMul(x1, feSq(feSub(da, cb)));
    x2 = feMul(aa, bb);
    z2 = feMul(e, feAdd(aa, feMulSmall(e, 121665 as u64)));
  }

  feCSwap(swap, x2, x3);
  feCSwap(swap, z2, z3);

  return feToBytes(feMul(x2, feInvert(z2)));
}

export function x25519PublicKey(privateKey: Ref<u8[]>): u8[] {
  let base: u8[] = new Array(32).fill(0 as u8);
  base[0] = 9 as u8;
  return x25519(privateKey, base);
}

// X25519 Diffie-Hellman returning null on all-zero shared secret (low-order peer public key).
export function x25519SharedSecret(
  privateKey: Ref<u8[]>,
  peerPublicKey: Ref<u8[]>,
): u8[] | null {
  if (privateKey.length !== 32 || peerPublicKey.length !== 32) return null;
  const shared = x25519(privateKey, peerPublicKey);
  let acc: u8 = 0;
  for (let i: usize = 0; i < 32; i++) acc = (acc | shared[i]!) as u8;
  if (blackBox(acc) === (0 as u8)) return null;
  return shared;
}

// ============================================================================
// Ed25519 (RFC 8032)
// ============================================================================

// d = -121665 / 121666 mod p
const ED_D_BYTES: u8[] = [
  0xa3, 0x78, 0x59, 0x13, 0xca, 0x4d, 0xeb, 0x75,
  0xab, 0xd8, 0x41, 0x41, 0x4d, 0x0a, 0x70, 0x00,
  0x98, 0xe8, 0x79, 0x77, 0x79, 0x40, 0xc7, 0x8c,
  0x73, 0xfe, 0x6f, 0x2b, 0xee, 0x6c, 0x03, 0x52,
];

// sqrt(-1) = 2^((p-1)/4) mod p
const ED_SQRT_M1_BYTES: u8[] = [
  0xb0, 0xa0, 0x0e, 0x4a, 0x27, 0x1b, 0xee, 0xc4,
  0x78, 0xe4, 0x2f, 0xad, 0x06, 0x18, 0x43, 0x2f,
  0xa7, 0xd7, 0xfb, 0x3d, 0x99, 0x00, 0x4d, 0x2b,
  0x0b, 0xdf, 0xc1, 0x4f, 0x80, 0x24, 0x83, 0x2b,
];

// Base point B = (Bx, By)
const ED_BX_BYTES: u8[] = [
  0x1a, 0xd5, 0x25, 0x8f, 0x60, 0x2d, 0x56, 0xc9,
  0xb2, 0xa7, 0x25, 0x95, 0x60, 0xc7, 0x2c, 0x69,
  0x5c, 0xdc, 0xd6, 0xfd, 0x31, 0xe2, 0xa4, 0xc0,
  0xfe, 0x53, 0x6e, 0xcd, 0xd3, 0x36, 0x69, 0x21,
];

const ED_BY_BYTES: u8[] = [
  0x58, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66,
  0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66,
  0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66,
  0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66,
];

// Group order L = 2^252 + 27742317777372353535851937790883648493 (little-endian 32 bytes)
const ED_L_BYTES: u8[] = [
  0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
  0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
];

type EdPoint = {
  x: u64[];
  y: u64[];
  z: u64[];
  t: u64[];
};

function edIdentity(): EdPoint {
  return { x: feZero(), y: feOne(), z: feOne(), t: feZero() };
}

function edBasePoint(): EdPoint {
  const bx = feFromBytes(ED_BX_BYTES);
  const by = feFromBytes(ED_BY_BYTES);
  const bt = feMul(bx, by);
  return { x: bx, y: by, z: feOne(), t: bt };
}

// Complete unified twisted Edwards point addition (a = -1).
function edAdd(p: Ref<EdPoint>, q: Ref<EdPoint>): EdPoint {
  const d = feFromBytes(ED_D_BYTES);
  const d2 = feAdd(d, d);
  const a = feMul(feSub(p.y, p.x), feSub(q.y, q.x));
  const b = feMul(feAdd(p.y, p.x), feAdd(q.y, q.x));
  const c = feMul(feMul(p.t, d2), q.t);
  const dd = feMul(feAdd(p.z, p.z), q.z);
  const e = feSub(b, a);
  const f = feSub(dd, c);
  const g = feAdd(dd, c);
  const h = feAdd(b, a);
  return {
    x: feMul(e, f),
    y: feMul(g, h),
    z: feMul(f, g),
    t: feMul(e, h),
  };
}

function edDouble(p: Ref<EdPoint>): EdPoint {
  return edAdd(p, p);
}

function edCSelect(sel: u64, a: Ref<EdPoint>, b: Ref<EdPoint>): EdPoint {
  return {
    x: feCSelect(sel, a.x, b.x),
    y: feCSelect(sel, a.y, b.y),
    z: feCSelect(sel, a.z, b.z),
    t: feCSelect(sel, a.t, b.t),
  };
}

// Constant-time scalar multiplication [scalar]P (256-bit little-endian scalar).
function edScalarMul(p: Ref<EdPoint>, scalar: Ref<u8[]>): EdPoint {
  let r0 = edIdentity();
  let r1 = {
    x: p.x.clone(),
    y: p.y.clone(),
    z: p.z.clone(),
    t: p.t.clone(),
  };
  for (let i: i64 = 255; i >= 0; i--) {
    const bit: u64 = ((scalar[(i >> 3) as usize]! >> ((i & 7) as u8)) &
      (1 as u8)) as u64;
    const sum = edAdd(r0, r1);
    const dbl0 = edDouble(r0);
    const dbl1 = edDouble(r1);
    r0 = edCSelect(bit, sum, dbl0);
    r1 = edCSelect(bit, dbl1, sum);
  }
  return r0;
}

function edPointEq(p: Ref<EdPoint>, q: Ref<EdPoint>): boolean {
  const xOk = feEq(feMul(p.x, q.z), feMul(q.x, p.z));
  const yOk = feEq(feMul(p.y, q.z), feMul(q.y, p.z));
  return xOk && yOk;
}

function edIsIdentity(p: Ref<EdPoint>): boolean {
  return feIsZero(p.x) && feEq(p.y, p.z);
}

function edPointEncode(p: Ref<EdPoint>): u8[] {
  const zInv = feInvert(p.z);
  const x = feMul(p.x, zInv);
  const y = feMul(p.y, zInv);
  const xBytes = feToBytes(x);
  let yBytes = feToBytes(y);
  const sign = (xBytes[0]! & (1 as u8)) << (7 as u8);
  yBytes[31] = (yBytes[31]! | sign) as u8;
  return yBytes;
}

// Strict RFC 8032 point decompression: rejects non-canonical y >= p and negative zero.
function edPointDecode(bytes: Ref<u8[]>): EdPoint | null {
  if (bytes.length !== 32) return null;
  if (!isCanonicalFeBytes(bytes)) return null;
  const signBit = (bytes[31]! >> (7 as u8)) & (1 as u8);
  const y = feFromBytes(bytes);
  const d = feFromBytes(ED_D_BYTES);

  const y2 = feSq(y);
  const u = feSub(y2, feOne());
  const v = feAdd(feMul(d, y2), feOne());

  // Compute candidate x = u * v^3 * (u * v^7)^((p - 5) / 8).
  const v3 = feMul(feSq(v), v);
  const v7 = feMul(feSq(v3), v);
  const uv3 = feMul(u, v3);
  const uv7 = feMul(u, v7);
  let x = feMul(uv3, fePow22523(uv7));

  const vx2 = feMul(v, feSq(x));
  if (!feEq(vx2, u)) {
    if (feEq(vx2, feNeg(u))) {
      x = feMul(x, feFromBytes(ED_SQRT_M1_BYTES));
    } else {
      return null;
    }
  }

  const xBytes = feToBytes(x);
  // Reject non-canonical negative zero (x == 0 with sign bit 1).
  if (feIsZero(x) && signBit === (1 as u8)) return null;

  if ((xBytes[0]! & (1 as u8)) !== signBit) {
    x = feNeg(x);
  }

  const t = feMul(x, y);
  return { x, y, z: feOne(), t };
}

// Returns true iff 32-byte little-endian scalar s is strictly less than L.
function scIsCanonical(s: Ref<u8[]>): boolean {
  if (s.length !== 32) return false;
  for (let i: i64 = 31; i >= 0; i--) {
    const a = s[i as usize]!;
    const b = ED_L_BYTES[i as usize]!;
    if (a < b) return true;
    if (a > b) return false;
  }
  return false;
}

// Exact reduction of a little-endian byte array (up to 64 bytes) modulo L -> 32-byte little-endian.
function scReduce(bytes: Ref<u8[]>): u8[] {
  // Represent as 64-byte little-endian accumulator and subtract shifted L from bit 260 down to 0.
  let acc: u8[] = new Array(65).fill(0 as u8);
  for (let i: usize = 0; i < bytes.length && i < 64; i++) acc[i] = bytes[i]!;

  // Compute shifted L at each bit position s from 259 down to 0.
  for (let shift: i64 = 259; shift >= 0; shift--) {
    const byteShift: usize = (shift >> 3) as usize;
    const bitShift: u8 = (shift & 7) as u8;
    let shifted: u8[] = new Array(65).fill(0 as u8);
    let carry: u16 = 0;
    for (let i: usize = 0; i < 32; i++) {
      const v = ((ED_L_BYTES[i]! as u16) << (bitShift as u16)) | carry;
      shifted[byteShift + i] = (v & (0xff as u16)) as u8;
      carry = v >> (8 as u16);
    }
    if (byteShift + 32 < 65) shifted[byteShift + 32] = carry as u8;

    // Constant-time trial subtraction: sub = acc - shifted.
    let sub: u8[] = new Array(65).fill(0 as u8);
    let borrow: i64 = 0;
    for (let i: usize = 0; i < 65; i++) {
      const diff = (acc[i]! as i64) - (shifted[i]! as i64) - borrow;
      sub[i] = (diff & 0xff) as u8;
      borrow = diff < 0 ? 1 : 0;
    }
    // If borrow == 0 (acc >= shifted), keep sub; else keep acc.
    const mask: u8 = blackBox(borrow === 0 ? (0xff as u8) : (0 as u8));
    for (let i: usize = 0; i < 65; i++) {
      acc[i] = (acc[i]! ^ (mask & (sub[i]! ^ acc[i]!))) as u8;
    }
  }

  let out: u8[] = new Array(32).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) out[i] = acc[i]!;
  return out;
}

// Computes (a * b + c) mod L where a, b, c are 32-byte little-endian scalars.
function scMulAdd(a: Ref<u8[]>, b: Ref<u8[]>, c: Ref<u8[]>): u8[] {
  let prod: u64[] = new Array(64).fill(0 as u64);
  for (let i: usize = 0; i < 32; i++) {
    prod[i] = c[i]! as u64;
  }
  for (let i: usize = 0; i < 32; i++) {
    let carry: u64 = 0;
    for (let j: usize = 0; j < 32; j++) {
      const v =
        prod[i + j]! + (a[i]! as u64) * (b[j]! as u64) + carry;
      prod[i + j] = v & (0xff as u64);
      carry = v >> (8 as u64);
    }
    let k: usize = i + 32;
    while (carry > (0 as u64) && k < 64) {
      const v = prod[k]! + carry;
      prod[k] = v & (0xff as u64);
      carry = v >> (8 as u64);
      k += 1;
    }
  }
  let bytes: u8[] = new Array(64).fill(0 as u8);
  for (let i: usize = 0; i < 64; i++) bytes[i] = prod[i]! as u8;
  return scReduce(bytes);
}

export function ed25519PublicKey(seed: Ref<u8[]>): u8[] {
  assert(seed.length === 32, "Ed25519 seed must be 32 bytes");
  const h = fishSha512(seed);
  let a: u8[] = new Array(32).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) a[i] = h[i]!;
  a[0] = (a[0]! & (248 as u8)) as u8;
  a[31] = ((a[31]! & (127 as u8)) | (64 as u8)) as u8;
  const pub = edScalarMul(edBasePoint(), a);
  return edPointEncode(pub);
}

export function ed25519Sign(seed: Ref<u8[]>, message: Ref<u8[]>): u8[] {
  assert(seed.length === 32, "Ed25519 seed must be 32 bytes");
  const h = fishSha512(seed);
  let a: u8[] = new Array(32).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) a[i] = h[i]!;
  a[0] = (a[0]! & (248 as u8)) as u8;
  a[31] = ((a[31]! & (127 as u8)) | (64 as u8)) as u8;

  const pubPoint = edScalarMul(edBasePoint(), a);
  const pubBytes = edPointEncode(pubPoint);

  // r = SHA-512(h[32..64] || message) mod L
  let rInput: u8[] = new Array((32 + message.length) as i64).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) rInput[i] = h[32 + i]!;
  for (let i: usize = 0; i < message.length; i++) rInput[32 + i] = message[i]!;
  const r = scReduce(fishSha512(rInput));

  const rPoint = edScalarMul(edBasePoint(), r);
  const rBytes = edPointEncode(rPoint);

  // k = SHA-512(R || A || message) mod L
  let kInput: u8[] = new Array((64 + message.length) as i64).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) kInput[i] = rBytes[i]!;
  for (let i: usize = 0; i < 32; i++) kInput[32 + i] = pubBytes[i]!;
  for (let i: usize = 0; i < message.length; i++) kInput[64 + i] = message[i]!;
  const k = scReduce(fishSha512(kInput));

  // S = (r + k * a) mod L
  const s = scMulAdd(k, a, r);

  let sig: u8[] = new Array(64).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) {
    sig[i] = rBytes[i]!;
    sig[32 + i] = s[i]!;
  }
  return sig;
}

// Strict RFC 8032 Ed25519 verification rejecting non-canonical S >= L, non-canonical point
// encodings, and small-order public keys.
export function ed25519Verify(
  publicKey: Ref<u8[]>,
  message: Ref<u8[]>,
  signature: Ref<u8[]>,
): boolean {
  if (publicKey.length !== 32 || signature.length !== 64) return false;

  let rBytes: u8[] = new Array(32).fill(0 as u8);
  let sBytes: u8[] = new Array(32).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) {
    rBytes[i] = signature[i]!;
    sBytes[i] = signature[32 + i]!;
  }

  // Reject non-canonical S >= L.
  if (!scIsCanonical(sBytes)) return false;

  const aPoint = edPointDecode(publicKey);
  if (aPoint === null) return false;

  // Reject small-order public keys (order divides cofactor 8).
  const a8 = edDouble(edDouble(edDouble(aPoint)));
  if (edIsIdentity(a8)) return false;

  const rPoint = edPointDecode(rBytes);
  if (rPoint === null) return false;

  // k = SHA-512(R || A || message) mod L
  let kInput: u8[] = new Array((64 + message.length) as i64).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) kInput[i] = rBytes[i]!;
  for (let i: usize = 0; i < 32; i++) kInput[32 + i] = publicKey[i]!;
  for (let i: usize = 0; i < message.length; i++) kInput[64 + i] = message[i]!;
  const k = scReduce(fishSha512(kInput));

  // Verify [S]B == R + [k]A.
  const lhs = edScalarMul(edBasePoint(), sBytes);
  const rhs = edAdd(rPoint, edScalarMul(aPoint, k));
  return edPointEq(lhs, rhs);
}
