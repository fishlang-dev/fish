// Pure-Fish constant-time AEAD ciphers:
// - ChaCha20-Poly1305 (RFC 8439)
// - AES-128-GCM and AES-256-GCM (FIPS 197, NIST SP 800-38D)

import { ctEqBytes, ctZeroize } from "./hash.fsh";

export type AeadSealed = {
  ciphertext: u8[];
  tag: u8[];
};

function aeadReadLeU32(b: Ref<u8[]>, off: usize): u32 {
  return (
    (b[off]! as u32) |
    ((b[off + 1]! as u32) << (8 as u32)) |
    ((b[off + 2]! as u32) << (16 as u32)) |
    ((b[off + 3]! as u32) << (24 as u32))
  );
}

function aeadWriteLeU32(out: Mut<u8[]>, off: usize, v: u32): void {
  out[off] = (v & (0xff as u32)) as u8;
  out[off + 1] = ((v >> (8 as u32)) & (0xff as u32)) as u8;
  out[off + 2] = ((v >> (16 as u32)) & (0xff as u32)) as u8;
  out[off + 3] = ((v >> (24 as u32)) & (0xff as u32)) as u8;
}

function aeadWriteLeU64(out: Mut<u8[]>, off: usize, v: u64): void {
  out[off] = (v & (0xff as u64)) as u8;
  out[off + 1] = ((v >> (8 as u64)) & (0xff as u64)) as u8;
  out[off + 2] = ((v >> (16 as u64)) & (0xff as u64)) as u8;
  out[off + 3] = ((v >> (24 as u64)) & (0xff as u64)) as u8;
  out[off + 4] = ((v >> (32 as u64)) & (0xff as u64)) as u8;
  out[off + 5] = ((v >> (40 as u64)) & (0xff as u64)) as u8;
  out[off + 6] = ((v >> (48 as u64)) & (0xff as u64)) as u8;
  out[off + 7] = ((v >> (56 as u64)) & (0xff as u64)) as u8;
}

function aeadReadBeU32(b: Ref<u8[]>, off: usize): u32 {
  return (
    ((b[off]! as u32) << (24 as u32)) |
    ((b[off + 1]! as u32) << (16 as u32)) |
    ((b[off + 2]! as u32) << (8 as u32)) |
    (b[off + 3]! as u32)
  );
}

function aeadWriteBeU32(out: Mut<u8[]>, off: usize, v: u32): void {
  out[off] = ((v >> (24 as u32)) & (0xff as u32)) as u8;
  out[off + 1] = ((v >> (16 as u32)) & (0xff as u32)) as u8;
  out[off + 2] = ((v >> (8 as u32)) & (0xff as u32)) as u8;
  out[off + 3] = (v & (0xff as u32)) as u8;
}

function aeadReadBeU64(b: Ref<u8[]>, off: usize): u64 {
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

function aeadWriteBeU64(out: Mut<u8[]>, off: usize, v: u64): void {
  out[off] = ((v >> (56 as u64)) & (0xff as u64)) as u8;
  out[off + 1] = ((v >> (48 as u64)) & (0xff as u64)) as u8;
  out[off + 2] = ((v >> (40 as u64)) & (0xff as u64)) as u8;
  out[off + 3] = ((v >> (32 as u64)) & (0xff as u64)) as u8;
  out[off + 4] = ((v >> (24 as u64)) & (0xff as u64)) as u8;
  out[off + 5] = ((v >> (16 as u64)) & (0xff as u64)) as u8;
  out[off + 6] = ((v >> (8 as u64)) & (0xff as u64)) as u8;
  out[off + 7] = (v & (0xff as u64)) as u8;
}

function aeadRotl32(x: u32, n: u32): u32 {
  return (x << n) | (x >> ((32 as u32) - n));
}

// ============================================================================
// ChaCha20-Poly1305 (RFC 8439)
// ============================================================================

function chachaQuarterRound(
  st: Mut<u32[]>,
  a: usize,
  b: usize,
  c: usize,
  d: usize,
): void {
  st[a] = st[a]!.wrappingAdd(st[b]!);
  st[d] = aeadRotl32(st[d]! ^ st[a]!, 16 as u32);
  st[c] = st[c]!.wrappingAdd(st[d]!);
  st[b] = aeadRotl32(st[b]! ^ st[c]!, 12 as u32);
  st[a] = st[a]!.wrappingAdd(st[b]!);
  st[d] = aeadRotl32(st[d]! ^ st[a]!, 8 as u32);
  st[c] = st[c]!.wrappingAdd(st[d]!);
  st[b] = aeadRotl32(st[b]! ^ st[c]!, 7 as u32);
}

export function chacha20Block(
  key: Ref<u8[]>,
  counter: u32,
  nonce: Ref<u8[]>,
): u8[] {
  assert(key.length === 32, "ChaCha20 key must be 32 bytes");
  assert(nonce.length === 12, "ChaCha20 nonce must be 12 bytes");
  let init: u32[] = [
    0x61707865 as u32,
    0x3320646e as u32,
    0x79622d32 as u32,
    0x6b206574 as u32,
    aeadReadLeU32(key, 0),
    aeadReadLeU32(key, 4),
    aeadReadLeU32(key, 8),
    aeadReadLeU32(key, 12),
    aeadReadLeU32(key, 16),
    aeadReadLeU32(key, 20),
    aeadReadLeU32(key, 24),
    aeadReadLeU32(key, 28),
    counter,
    aeadReadLeU32(nonce, 0),
    aeadReadLeU32(nonce, 4),
    aeadReadLeU32(nonce, 8),
  ];
  let work = init.clone();
  for (let i: usize = 0; i < 10; i++) {
    chachaQuarterRound(work, 0, 4, 8, 12);
    chachaQuarterRound(work, 1, 5, 9, 13);
    chachaQuarterRound(work, 2, 6, 10, 14);
    chachaQuarterRound(work, 3, 7, 11, 15);
    chachaQuarterRound(work, 0, 5, 10, 15);
    chachaQuarterRound(work, 1, 6, 11, 12);
    chachaQuarterRound(work, 2, 7, 8, 13);
    chachaQuarterRound(work, 3, 4, 9, 14);
  }
  let out: u8[] = new Array(64).fill(0 as u8);
  for (let i: usize = 0; i < 16; i++) {
    aeadWriteLeU32(out, i * 4, work[i]!.wrappingAdd(init[i]!));
  }
  return out;
}

export function chacha20Xor(
  key: Ref<u8[]>,
  counter: u32,
  nonce: Ref<u8[]>,
  data: Ref<u8[]>,
): u8[] {
  assert(key.length === 32, "ChaCha20 key must be 32 bytes");
  assert(nonce.length === 12, "ChaCha20 nonce must be 12 bytes");
  let out: u8[] = new Array(data.length as i64).fill(0 as u8);
  let ctr = counter;
  let off: usize = 0;
  while (off < data.length) {
    const block = chacha20Block(key, ctr, nonce);
    const take = data.length - off < 64 ? data.length - off : 64;
    for (let i: usize = 0; i < take; i++) {
      out[off + i] = (data[off + i]! ^ block[i]!) as u8;
    }
    ctr = ctr.wrappingAdd(1 as u32);
    off += take;
  }
  return out;
}

// Constant-time Poly1305 MAC (RFC 8439 section 2.5) using 5x26-bit limbs mod 2^130 - 5.
export function poly1305Mac(key: Ref<u8[]>, msg: Ref<u8[]>): u8[] {
  assert(key.length === 32, "Poly1305 key must be 32 bytes");
  const t0 = aeadReadLeU32(key, 0);
  const t1 = aeadReadLeU32(key, 4);
  const t2 = aeadReadLeU32(key, 8);
  const t3 = aeadReadLeU32(key, 12);

  // Clamp r and split into 5x26-bit limbs.
  const r0: u64 = (t0 & (0x03ffffff as u32)) as u64;
  const r1: u64 = (((t0 >> (26 as u32)) | (t1 << (6 as u32))) &
    (0x03ffff03 as u32)) as u64;
  const r2: u64 = (((t1 >> (20 as u32)) | (t2 << (12 as u32))) &
    (0x03ffc0ff as u32)) as u64;
  const r3: u64 = (((t2 >> (14 as u32)) | (t3 << (18 as u32))) &
    (0x03f03fff as u32)) as u64;
  const r4: u64 = ((t3 >> (8 as u32)) & (0x000fffff as u32)) as u64;

  const s1: u64 = r1 * (5 as u64);
  const s2: u64 = r2 * (5 as u64);
  const s3: u64 = r3 * (5 as u64);
  const s4: u64 = r4 * (5 as u64);

  let h0: u64 = 0;
  let h1: u64 = 0;
  let h2: u64 = 0;
  let h3: u64 = 0;
  let h4: u64 = 0;

  let off: usize = 0;
  while (off < msg.length) {
    const rem = msg.length - off;
    const take = rem < 16 ? rem : 16;
    let blk: u8[] = new Array(17).fill(0 as u8);
    for (let i: usize = 0; i < take; i++) blk[i] = msg[off + i]!;
    blk[take] = 1 as u8;

    const m0 = aeadReadLeU32(blk, 0) as u64;
    const m1 = aeadReadLeU32(blk, 4) as u64;
    const m2 = aeadReadLeU32(blk, 8) as u64;
    const m3 = aeadReadLeU32(blk, 12) as u64;
    const hibit = (blk[16]! as u64) << (24 as u64);

    h0 += m0 & (0x3ffffff as u64);
    h1 += ((m0 >> (26 as u64)) | (m1 << (6 as u64))) & (0x3ffffff as u64);
    h2 += ((m1 >> (20 as u64)) | (m2 << (12 as u64))) & (0x3ffffff as u64);
    h3 += ((m2 >> (14 as u64)) | (m3 << (18 as u64))) & (0x3ffffff as u64);
    h4 += (m3 >> (8 as u64)) | hibit;

    const d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
    const d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2;
    const d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3;
    const d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4;
    const d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0;

    let c = d0 >> (26 as u64);
    h0 = d0 & (0x3ffffff as u64);
    const d1c = d1 + c;
    c = d1c >> (26 as u64);
    h1 = d1c & (0x3ffffff as u64);
    const d2c = d2 + c;
    c = d2c >> (26 as u64);
    h2 = d2c & (0x3ffffff as u64);
    const d3c = d3 + c;
    c = d3c >> (26 as u64);
    h3 = d3c & (0x3ffffff as u64);
    const d4c = d4 + c;
    c = d4c >> (26 as u64);
    h4 = d4c & (0x3ffffff as u64);
    h0 += c * (5 as u64);
    c = h0 >> (26 as u64);
    h0 = h0 & (0x3ffffff as u64);
    h1 += c;

    off += take;
  }

  // Final full carry propagation.
  let c = h1 >> (26 as u64);
  h1 = h1 & (0x3ffffff as u64);
  h2 += c;
  c = h2 >> (26 as u64);
  h2 = h2 & (0x3ffffff as u64);
  h3 += c;
  c = h3 >> (26 as u64);
  h3 = h3 & (0x3ffffff as u64);
  h4 += c;
  c = h4 >> (26 as u64);
  h4 = h4 & (0x3ffffff as u64);
  h0 += c * (5 as u64);
  c = h0 >> (26 as u64);
  h0 = h0 & (0x3ffffff as u64);
  h1 += c;

  // Constant-time conditional subtraction of p = 2^130 - 5: compute h + 5 - 2^130.
  let g0 = h0 + (5 as u64);
  c = g0 >> (26 as u64);
  g0 = g0 & (0x3ffffff as u64);
  let g1 = h1 + c;
  c = g1 >> (26 as u64);
  g1 = g1 & (0x3ffffff as u64);
  let g2 = h2 + c;
  c = g2 >> (26 as u64);
  g2 = g2 & (0x3ffffff as u64);
  let g3 = h3 + c;
  c = g3 >> (26 as u64);
  g3 = g3 & (0x3ffffff as u64);
  let g4 = (h4 + c).wrappingSub((1 as u64) << (26 as u64));

  // If g4 underflowed (bit 63 set), keep h; otherwise select g.
  const keepMask = (g4 >> (63 as u64)).wrappingSub(1 as u64);
  const gMask = blackBox(keepMask);
  const hMask = ~gMask;
  h0 = (h0 & hMask) | (g0 & gMask);
  h1 = (h1 & hMask) | (g1 & gMask);
  h2 = (h2 & hMask) | (g2 & gMask);
  h3 = (h3 & hMask) | (g3 & gMask);
  h4 = (h4 & hMask) | (g4 & gMask);

  // Reassemble 128-bit h and add s = key[16..32] mod 2^128.
  let f0 = (h0 | (h1 << (26 as u64))) & (0xffffffff as u64);
  let f1 = ((h1 >> (6 as u64)) | (h2 << (20 as u64))) & (0xffffffff as u64);
  let f2 = ((h2 >> (12 as u64)) | (h3 << (14 as u64))) & (0xffffffff as u64);
  let f3 = ((h3 >> (18 as u64)) | (h4 << (8 as u64))) & (0xffffffff as u64);

  f0 += aeadReadLeU32(key, 16) as u64;
  f1 += (aeadReadLeU32(key, 20) as u64) + (f0 >> (32 as u64));
  f2 += (aeadReadLeU32(key, 24) as u64) + (f1 >> (32 as u64));
  f3 += (aeadReadLeU32(key, 28) as u64) + (f2 >> (32 as u64));

  let tag: u8[] = new Array(16).fill(0 as u8);
  aeadWriteLeU32(tag, 0, f0 as u32);
  aeadWriteLeU32(tag, 4, f1 as u32);
  aeadWriteLeU32(tag, 8, f2 as u32);
  aeadWriteLeU32(tag, 12, f3 as u32);
  return tag;
}

function buildPoly1305Input(aad: Ref<u8[]>, ciphertext: Ref<u8[]>): u8[] {
  const aadPad: usize = (16 - (aad.length % 16)) % 16;
  const ctPad: usize = (16 - (ciphertext.length % 16)) % 16;
  const total = aad.length + aadPad + ciphertext.length + ctPad + 16;
  let buf: u8[] = new Array(total as i64).fill(0 as u8);
  let pos: usize = 0;
  for (let i: usize = 0; i < aad.length; i++) buf[pos + i] = aad[i]!;
  pos += aad.length + aadPad;
  for (let i: usize = 0; i < ciphertext.length; i++) {
    buf[pos + i] = ciphertext[i]!;
  }
  pos += ciphertext.length + ctPad;
  aeadWriteLeU64(buf, pos, aad.length as u64);
  aeadWriteLeU64(buf, pos + 8, ciphertext.length as u64);
  return buf;
}

const CHACHA20_MAX_LEN: u64 = 274877906880;
const AES_GCM_MAX_LEN: u64 = 68719476704;

export function chacha20Poly1305Seal(
  key: Ref<u8[]>,
  nonce: Ref<u8[]>,
  plaintext: Ref<u8[]>,
  aad: Ref<u8[]>,
): AeadSealed {
  assert(key.length === 32, "ChaCha20-Poly1305 key must be 32 bytes");
  assert(nonce.length === 12, "ChaCha20-Poly1305 nonce must be 12 bytes");
  assert(
    (plaintext.length as u64) <= CHACHA20_MAX_LEN,
    "ChaCha20-Poly1305 plaintext exceeds RFC 8439 limit",
  );
  let otkBlock = chacha20Block(key, 0 as u32, nonce);
  let polyKey: u8[] = new Array(32).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) polyKey[i] = otkBlock[i]!;
  const ciphertext = chacha20Xor(key, 1 as u32, nonce, plaintext);
  const macInput = buildPoly1305Input(aad, ciphertext);
  const tag = poly1305Mac(polyKey, macInput);
  ctZeroize(otkBlock);
  ctZeroize(polyKey);
  return { ciphertext, tag };
}

export function chacha20Poly1305Open(
  key: Ref<u8[]>,
  nonce: Ref<u8[]>,
  ciphertext: Ref<u8[]>,
  tag: Ref<u8[]>,
  aad: Ref<u8[]>,
): u8[] | null {
  if (
    key.length !== 32 ||
    nonce.length !== 12 ||
    tag.length !== 16 ||
    (ciphertext.length as u64) > CHACHA20_MAX_LEN
  ) {
    return null;
  }
  let otkBlock = chacha20Block(key, 0 as u32, nonce);
  let polyKey: u8[] = new Array(32).fill(0 as u8);
  for (let i: usize = 0; i < 32; i++) polyKey[i] = otkBlock[i]!;
  const macInput = buildPoly1305Input(aad, ciphertext);
  const expectedTag = poly1305Mac(polyKey, macInput);
  ctZeroize(otkBlock);
  ctZeroize(polyKey);
  if (!ctEqBytes(expectedTag, tag)) {
    return null;
  }
  return chacha20Xor(key, 1 as u32, nonce, ciphertext);
}

// ============================================================================
// Constant-time AES-128 / AES-256 (FIPS 197) + GHASH / GCM (NIST SP 800-38D)
// ============================================================================

// Constant-time GF(2^8) multiplication modulo x^8 + x^4 + x^3 + x + 1 (0x11b).
function aesGfMul(a: u8, b: u8): u8 {
  let p: u8 = 0;
  let aa = a;
  let bb = b;
  for (let i: usize = 0; i < 8; i++) {
    const mask: u8 = (0 as u8).wrappingSub((bb & (1 as u8)) as u8);
    p = (p ^ (aa & mask)) as u8;
    const hi: u8 = (0 as u8).wrappingSub(((aa >> (7 as u8)) & (1 as u8)) as u8);
    aa = (((aa << (1 as u8)) & (0xff as u8)) ^ ((0x1b as u8) & hi)) as u8;
    bb = (bb >> (1 as u8)) as u8;
  }
  return p;
}

function aesGfSq(a: u8): u8 {
  return aesGfMul(a, a);
}

// Constant-time AES S-box via algebraic GF(2^8) inversion (x^254) + affine transform.
// Uses zero table lookups, eliminating cache-timing side channels.
function aesSboxCt(x: u8): u8 {
  // Compute x^254 = x^(2+4+8+16+32+64+128) = multiplicative inverse (0 -> 0).
  const x2 = aesGfSq(x);
  const x3 = aesGfMul(x2, x);
  const x6 = aesGfSq(x3);
  const x12 = aesGfSq(x6);
  const x14 = aesGfMul(x12, x2);
  const x15 = aesGfMul(x14, x);
  const x30 = aesGfSq(x15);
  const x60 = aesGfSq(x30);
  const x120 = aesGfSq(x60);
  const x240 = aesGfSq(x120);
  const inv = aesGfMul(x240, x14);

  // Affine transformation: b' = b ^ rotl(b,1) ^ rotl(b,2) ^ rotl(b,3) ^ rotl(b,4) ^ 0x63.
  const r1 = ((inv << (1 as u8)) | (inv >> (7 as u8))) as u8;
  const r2 = ((inv << (2 as u8)) | (inv >> (6 as u8))) as u8;
  const r3 = ((inv << (3 as u8)) | (inv >> (5 as u8))) as u8;
  const r4 = ((inv << (4 as u8)) | (inv >> (4 as u8))) as u8;
  return (inv ^ r1 ^ r2 ^ r3 ^ r4 ^ (0x63 as u8)) as u8;
}

function aesSubWord(w: u32): u32 {
  const b0 = aesSboxCt(((w >> (24 as u32)) & (0xff as u32)) as u8) as u32;
  const b1 = aesSboxCt(((w >> (16 as u32)) & (0xff as u32)) as u8) as u32;
  const b2 = aesSboxCt(((w >> (8 as u32)) & (0xff as u32)) as u8) as u32;
  const b3 = aesSboxCt((w & (0xff as u32)) as u8) as u32;
  return (
    (b0 << (24 as u32)) |
    (b1 << (16 as u32)) |
    (b2 << (8 as u32)) |
    b3
  );
}

const AES_RCON: u32[] = [
  0x01000000, 0x02000000, 0x04000000, 0x08000000, 0x10000000,
  0x20000000, 0x40000000, 0x80000000, 0x1b000000, 0x36000000,
];

function aesExpandKey(key: Ref<u8[]>): u32[] {
  const nk: usize = key.length / 4;
  const nr: usize = nk + 6;
  const totalWords: usize = 4 * (nr + 1);
  let w: u32[] = new Array(totalWords as i64).fill(0 as u32);
  for (let i: usize = 0; i < nk; i++) {
    w[i] = aeadReadBeU32(key, i * 4);
  }
  for (let i: usize = nk; i < totalWords; i++) {
    let temp = w[i - 1]!;
    if (i % nk === 0) {
      temp = aesSubWord(aeadRotl32(temp, 8 as u32)) ^ AES_RCON[i / nk - 1]!;
    } else if (nk > 6 && i % nk === 4) {
      temp = aesSubWord(temp);
    }
    w[i] = w[i - nk]! ^ temp;
  }
  return w;
}

function aesXtime(x: u8): u8 {
  const hi: u8 = (0 as u8).wrappingSub(((x >> (7 as u8)) & (1 as u8)) as u8);
  return (((x << (1 as u8)) & (0xff as u8)) ^ ((0x1b as u8) & hi)) as u8;
}

function aesEncryptBlockWithSchedule(
  roundKeys: Ref<u32[]>,
  nr: usize,
  block: Ref<u8[]>,
): u8[] {
  let s: u8[] = new Array(16).fill(0 as u8);
  for (let i: usize = 0; i < 16; i++) s[i] = block[i]!;

  // Initial AddRoundKey
  for (let c: usize = 0; c < 4; c++) {
    const rk = roundKeys[c]!;
    s[c * 4] = (s[c * 4]! ^ (((rk >> (24 as u32)) & (0xff as u32)) as u8)) as u8;
    s[c * 4 + 1] =
      (s[c * 4 + 1]! ^ (((rk >> (16 as u32)) & (0xff as u32)) as u8)) as u8;
    s[c * 4 + 2] =
      (s[c * 4 + 2]! ^ (((rk >> (8 as u32)) & (0xff as u32)) as u8)) as u8;
    s[c * 4 + 3] = (s[c * 4 + 3]! ^ ((rk & (0xff as u32)) as u8)) as u8;
  }

  for (let round: usize = 1; round <= nr; round++) {
    // SubBytes + ShiftRows
    let t: u8[] = [
      aesSboxCt(s[0]!),
      aesSboxCt(s[5]!),
      aesSboxCt(s[10]!),
      aesSboxCt(s[15]!),
      aesSboxCt(s[4]!),
      aesSboxCt(s[9]!),
      aesSboxCt(s[14]!),
      aesSboxCt(s[3]!),
      aesSboxCt(s[8]!),
      aesSboxCt(s[13]!),
      aesSboxCt(s[2]!),
      aesSboxCt(s[7]!),
      aesSboxCt(s[12]!),
      aesSboxCt(s[1]!),
      aesSboxCt(s[6]!),
      aesSboxCt(s[11]!),
    ];
    if (round < nr) {
      // MixColumns
      for (let c: usize = 0; c < 4; c++) {
        const i = c * 4;
        const a0 = t[i]!;
        const a1 = t[i + 1]!;
        const a2 = t[i + 2]!;
        const a3 = t[i + 3]!;
        const xr = (a0 ^ a1 ^ a2 ^ a3) as u8;
        s[i] = (a0 ^ xr ^ aesXtime((a0 ^ a1) as u8)) as u8;
        s[i + 1] = (a1 ^ xr ^ aesXtime((a1 ^ a2) as u8)) as u8;
        s[i + 2] = (a2 ^ xr ^ aesXtime((a2 ^ a3) as u8)) as u8;
        s[i + 3] = (a3 ^ xr ^ aesXtime((a3 ^ a0) as u8)) as u8;
      }
    } else {
      for (let i: usize = 0; i < 16; i++) s[i] = t[i]!;
    }
    // AddRoundKey
    for (let c: usize = 0; c < 4; c++) {
      const rk = roundKeys[round * 4 + c]!;
      s[c * 4] =
        (s[c * 4]! ^ (((rk >> (24 as u32)) & (0xff as u32)) as u8)) as u8;
      s[c * 4 + 1] =
        (s[c * 4 + 1]! ^ (((rk >> (16 as u32)) & (0xff as u32)) as u8)) as u8;
      s[c * 4 + 2] =
        (s[c * 4 + 2]! ^ (((rk >> (8 as u32)) & (0xff as u32)) as u8)) as u8;
      s[c * 4 + 3] = (s[c * 4 + 3]! ^ ((rk & (0xff as u32)) as u8)) as u8;
    }
  }
  return s;
}

export function aesEncryptBlock(key: Ref<u8[]>, block: Ref<u8[]>): u8[] {
  assert(
    key.length === 16 || key.length === 32,
    "AES key must be 16 or 32 bytes",
  );
  assert(block.length === 16, "AES block must be 16 bytes");
  const rk = aesExpandKey(key);
  const nr: usize = key.length === 16 ? 10 : 14;
  return aesEncryptBlockWithSchedule(rk, nr, block);
}

// Constant-time GF(2^128) multiplication for GHASH (NIST SP 800-38D Algorithm 1).
// X and Y are 128-bit values split into (hi, lo) big-endian u64 halves.
function ghashMul(
  xHi: u64,
  xLo: u64,
  yHi: u64,
  yLo: u64,
): { hi: u64; lo: u64 } {
  let zHi: u64 = 0;
  let zLo: u64 = 0;
  let vHi = yHi;
  let vLo = yLo;

  for (let i: u64 = 0; i < 128; i++) {
    const bit: u64 =
      i < (64 as u64)
        ? (xHi >> ((63 as u64) - i)) & (1 as u64)
        : (xLo >> ((127 as u64) - i)) & (1 as u64);
    const mask = blackBox((0 as u64).wrappingSub(bit));
    zHi = zHi ^ (vHi & mask);
    zLo = zLo ^ (vLo & mask);

    const lsb = vLo & (1 as u64);
    const rMask = blackBox((0 as u64).wrappingSub(lsb));
    const nextLo = (vLo >> (1 as u64)) | ((vHi & (1 as u64)) << (63 as u64));
    const ghashR: u64 = 0xe100000000000000;
    const nextHi = (vHi >> (1 as u64)) ^ (ghashR & rMask);
    vHi = nextHi;
    vLo = nextLo;
  }
  return { hi: zHi, lo: zLo };
}

function ghashUpdate(
  hHi: u64,
  hLo: u64,
  yHiIn: u64,
  yLoIn: u64,
  data: Ref<u8[]>,
): { hi: u64; lo: u64 } {
  let yHi = yHiIn;
  let yLo = yLoIn;
  let off: usize = 0;
  while (off + 16 <= data.length) {
    const bHi = aeadReadBeU64(data, off);
    const bLo = aeadReadBeU64(data, off + 8);
    const next = ghashMul(yHi ^ bHi, yLo ^ bLo, hHi, hLo);
    yHi = next.hi;
    yLo = next.lo;
    off += 16;
  }
  if (off < data.length) {
    let tail: u8[] = new Array(16).fill(0 as u8);
    for (let i: usize = 0; i < data.length - off; i++) {
      tail[i] = data[off + i]!;
    }
    const bHi = aeadReadBeU64(tail, 0);
    const bLo = aeadReadBeU64(tail, 8);
    const next = ghashMul(yHi ^ bHi, yLo ^ bLo, hHi, hLo);
    yHi = next.hi;
    yLo = next.lo;
  }
  return { hi: yHi, lo: yLo };
}

function gcmInc32(counter: Mut<u8[]>): void {
  const c = aeadReadBeU32(counter, 12).wrappingAdd(1 as u32);
  aeadWriteBeU32(counter, 12, c);
}

function gcmComputeJ0(hHi: u64, hLo: u64, nonce: Ref<u8[]>): u8[] {
  let j0: u8[] = new Array(16).fill(0 as u8);
  if (nonce.length === 12) {
    for (let i: usize = 0; i < 12; i++) j0[i] = nonce[i]!;
    j0[15] = 1 as u8;
    return j0;
  }
  const st = ghashUpdate(hHi, hLo, 0 as u64, 0 as u64, nonce);
  let lenBlock: u8[] = new Array(16).fill(0 as u8);
  aeadWriteBeU64(lenBlock, 8, (nonce.length as u64) << (3 as u64));
  const fin = ghashMul(
    st.hi ^ aeadReadBeU64(lenBlock, 0),
    st.lo ^ aeadReadBeU64(lenBlock, 8),
    hHi,
    hLo,
  );
  aeadWriteBeU64(j0, 0, fin.hi);
  aeadWriteBeU64(j0, 8, fin.lo);
  return j0;
}

function gcmGctr(
  rk: Ref<u32[]>,
  nr: usize,
  icb: Ref<u8[]>,
  input: Ref<u8[]>,
): u8[] {
  let out: u8[] = new Array(input.length as i64).fill(0 as u8);
  let cb = icb.clone();
  let off: usize = 0;
  while (off < input.length) {
    const ks = aesEncryptBlockWithSchedule(rk, nr, cb);
    const take = input.length - off < 16 ? input.length - off : 16;
    for (let i: usize = 0; i < take; i++) {
      out[off + i] = (input[off + i]! ^ ks[i]!) as u8;
    }
    gcmInc32(cb);
    off += take;
  }
  return out;
}

function gcmComputeTag(
  rk: Ref<u32[]>,
  nr: usize,
  hHi: u64,
  hLo: u64,
  j0: Ref<u8[]>,
  aad: Ref<u8[]>,
  ciphertext: Ref<u8[]>,
): u8[] {
  const s1 = ghashUpdate(hHi, hLo, 0 as u64, 0 as u64, aad);
  const s2 = ghashUpdate(hHi, hLo, s1.hi, s1.lo, ciphertext);
  const aadBits = (aad.length as u64) << (3 as u64);
  const ctBits = (ciphertext.length as u64) << (3 as u64);
  const s3 = ghashMul(s2.hi ^ aadBits, s2.lo ^ ctBits, hHi, hLo);
  let sBytes: u8[] = new Array(16).fill(0 as u8);
  aeadWriteBeU64(sBytes, 0, s3.hi);
  aeadWriteBeU64(sBytes, 8, s3.lo);
  const mask = aesEncryptBlockWithSchedule(rk, nr, j0);
  let tag: u8[] = new Array(16).fill(0 as u8);
  for (let i: usize = 0; i < 16; i++) tag[i] = (sBytes[i]! ^ mask[i]!) as u8;
  return tag;
}

export function aesGcmSeal(
  key: Ref<u8[]>,
  nonce: Ref<u8[]>,
  plaintext: Ref<u8[]>,
  aad: Ref<u8[]>,
): AeadSealed {
  assert(
    key.length === 16 || key.length === 32,
    "AES-GCM key must be 16 (AES-128) or 32 (AES-256) bytes",
  );
  assert(nonce.length > 0, "AES-GCM nonce must not be empty");
  assert(
    (plaintext.length as u64) <= AES_GCM_MAX_LEN,
    "AES-GCM plaintext exceeds NIST SP 800-38D limit",
  );
  const rk = aesExpandKey(key);
  const nr: usize = key.length === 16 ? 10 : 14;
  const zeroBlock: u8[] = new Array(16).fill(0 as u8);
  const hBytes = aesEncryptBlockWithSchedule(rk, nr, zeroBlock);
  const hHi = aeadReadBeU64(hBytes, 0);
  const hLo = aeadReadBeU64(hBytes, 8);
  const j0 = gcmComputeJ0(hHi, hLo, nonce);
  let icb = j0.clone();
  gcmInc32(icb);
  const ciphertext = gcmGctr(rk, nr, icb, plaintext);
  const tag = gcmComputeTag(rk, nr, hHi, hLo, j0, aad, ciphertext);
  return { ciphertext, tag };
}

export function aesGcmOpen(
  key: Ref<u8[]>,
  nonce: Ref<u8[]>,
  ciphertext: Ref<u8[]>,
  tag: Ref<u8[]>,
  aad: Ref<u8[]>,
): u8[] | null {
  if (
    (key.length !== 16 && key.length !== 32) ||
    nonce.length === 0 ||
    tag.length !== 16 ||
    (ciphertext.length as u64) > AES_GCM_MAX_LEN
  ) {
    return null;
  }
  const rk = aesExpandKey(key);
  const nr: usize = key.length === 16 ? 10 : 14;
  const zeroBlock: u8[] = new Array(16).fill(0 as u8);
  const hBytes = aesEncryptBlockWithSchedule(rk, nr, zeroBlock);
  const hHi = aeadReadBeU64(hBytes, 0);
  const hLo = aeadReadBeU64(hBytes, 8);
  const j0 = gcmComputeJ0(hHi, hLo, nonce);
  const expectedTag = gcmComputeTag(rk, nr, hHi, hLo, j0, aad, ciphertext);
  if (!ctEqBytes(expectedTag, tag)) {
    return null;
  }
  let icb = j0.clone();
  gcmInc32(icb);
  return gcmGctr(rk, nr, icb, ciphertext);
}
