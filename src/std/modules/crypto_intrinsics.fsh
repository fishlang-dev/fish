// Hardware-accelerated cryptographic intrinsics (AES, carry-less multiply, SHA-256) and
// constant-time primitives, imported as std:crypto_intrinsics.
//
// On arm64 and x86-64, codegen lowers these calls directly to target LLVM intrinsics
// (@llvm.aarch64.crypto.*, @llvm.aarch64.neon.pmull64, @llvm.x86.aesni.*, @llvm.x86.pclmulqdq,
// @llvm.x86.sha256*) with the required target-features attribute, and lowers ctSelect/ctBarrier
// with an inline-asm value barrier so the optimizer cannot reintroduce secret-dependent branches.
// On other targets, these portable Fish implementations run as fallbacks with identical semantics.

// AES forward S-box (FIPS 197, Figure 7).
const AES_SBOX: u8[] = [
  0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
  0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
  0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
  0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
  0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
  0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
  0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
  0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
  0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
  0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
  0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
  0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
  0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
  0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
  0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
  0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
];

// AES inverse S-box (FIPS 197, Figure 14).
const AES_INV_SBOX: u8[] = [
  0x52, 0x09, 0x6a, 0xd5, 0x30, 0x36, 0xa5, 0x38, 0xbf, 0x40, 0xa3, 0x9e, 0x81, 0xf3, 0xd7, 0xfb,
  0x7c, 0xe3, 0x39, 0x82, 0x9b, 0x2f, 0xff, 0x87, 0x34, 0x8e, 0x43, 0x44, 0xc4, 0xde, 0xe9, 0xcb,
  0x54, 0x7b, 0x94, 0x32, 0xa6, 0xc2, 0x23, 0x3d, 0xee, 0x4c, 0x95, 0x0b, 0x42, 0xfa, 0xc3, 0x4e,
  0x08, 0x2e, 0xa1, 0x66, 0x28, 0xd9, 0x24, 0xb2, 0x76, 0x5b, 0xa2, 0x49, 0x6d, 0x8b, 0xd1, 0x25,
  0x72, 0xf8, 0xf6, 0x64, 0x86, 0x68, 0x98, 0x16, 0xd4, 0xa4, 0x5c, 0xcc, 0x5d, 0x65, 0xb6, 0x92,
  0x6c, 0x70, 0x48, 0x50, 0xfd, 0xed, 0xb9, 0xda, 0x5e, 0x15, 0x46, 0x57, 0xa7, 0x8d, 0x9d, 0x84,
  0x90, 0xd8, 0xab, 0x00, 0x8c, 0xbc, 0xd3, 0x0a, 0xf7, 0xe4, 0x58, 0x05, 0xb8, 0xb3, 0x45, 0x06,
  0xd0, 0x2c, 0x1e, 0x8f, 0xca, 0x3f, 0x0f, 0x02, 0xc1, 0xaf, 0xbd, 0x03, 0x01, 0x13, 0x8a, 0x6b,
  0x3a, 0x91, 0x11, 0x41, 0x4f, 0x67, 0xdc, 0xea, 0x97, 0xf2, 0xcf, 0xce, 0xf0, 0xb4, 0xe6, 0x73,
  0x96, 0xac, 0x74, 0x22, 0xe7, 0xad, 0x35, 0x85, 0xe2, 0xf9, 0x37, 0xe8, 0x1c, 0x75, 0xdf, 0x6e,
  0x47, 0xf1, 0x1a, 0x71, 0x1d, 0x29, 0xc5, 0x89, 0x6f, 0xb7, 0x62, 0x0e, 0xaa, 0x18, 0xbe, 0x1b,
  0xfc, 0x56, 0x3e, 0x4b, 0xc6, 0xd2, 0x79, 0x20, 0x9a, 0xdb, 0xc0, 0xfe, 0x78, 0xcd, 0x5a, 0xf4,
  0x1f, 0xdd, 0xa8, 0x33, 0x88, 0x07, 0xc7, 0x31, 0xb1, 0x12, 0x10, 0x59, 0x27, 0x80, 0xec, 0x5f,
  0x60, 0x51, 0x7f, 0xa9, 0x19, 0xb5, 0x4a, 0x0d, 0x2d, 0xe5, 0x7a, 0x9f, 0x93, 0xc9, 0x9c, 0xef,
  0xa0, 0xe0, 0x3b, 0x4d, 0xae, 0x2a, 0xf5, 0xb0, 0xc8, 0xeb, 0xbb, 0x3c, 0x83, 0x53, 0x99, 0x61,
  0x17, 0x2b, 0x04, 0x7e, 0xba, 0x77, 0xd6, 0x26, 0xe1, 0x69, 0x14, 0x63, 0x55, 0x21, 0x0c, 0x7d,
];

function gfXtime(x: u8): u8 {
  const hi: u8 = (x >> 7) & 1;
  return (((x << 1) & 0xff) ^ (hi * 0x1b)) as u8;
}

function gfMul(a: u8, b: u8): u8 {
  let p: u8 = 0;
  let aa = a;
  let bb = b;
  for (let i: usize = 0; i < 8; i++) {
    if ((bb & 1) !== 0) p = (p ^ aa) as u8;
    aa = gfXtime(aa);
    bb = (bb >> 1) as u8;
  }
  return p;
}

function aesSubShift(state: u8x16): u8[] {
  const s = state.toArray();
  return [
    AES_SBOX[s[0]! as usize]!,
    AES_SBOX[s[5]! as usize]!,
    AES_SBOX[s[10]! as usize]!,
    AES_SBOX[s[15]! as usize]!,
    AES_SBOX[s[4]! as usize]!,
    AES_SBOX[s[9]! as usize]!,
    AES_SBOX[s[14]! as usize]!,
    AES_SBOX[s[3]! as usize]!,
    AES_SBOX[s[8]! as usize]!,
    AES_SBOX[s[13]! as usize]!,
    AES_SBOX[s[2]! as usize]!,
    AES_SBOX[s[7]! as usize]!,
    AES_SBOX[s[12]! as usize]!,
    AES_SBOX[s[1]! as usize]!,
    AES_SBOX[s[6]! as usize]!,
    AES_SBOX[s[11]! as usize]!,
  ];
}

function aesInvSubShift(state: u8x16): u8[] {
  const s = state.toArray();
  return [
    AES_INV_SBOX[s[0]! as usize]!,
    AES_INV_SBOX[s[13]! as usize]!,
    AES_INV_SBOX[s[10]! as usize]!,
    AES_INV_SBOX[s[7]! as usize]!,
    AES_INV_SBOX[s[4]! as usize]!,
    AES_INV_SBOX[s[1]! as usize]!,
    AES_INV_SBOX[s[14]! as usize]!,
    AES_INV_SBOX[s[11]! as usize]!,
    AES_INV_SBOX[s[8]! as usize]!,
    AES_INV_SBOX[s[5]! as usize]!,
    AES_INV_SBOX[s[2]! as usize]!,
    AES_INV_SBOX[s[15]! as usize]!,
    AES_INV_SBOX[s[12]! as usize]!,
    AES_INV_SBOX[s[9]! as usize]!,
    AES_INV_SBOX[s[6]! as usize]!,
    AES_INV_SBOX[s[3]! as usize]!,
  ];
}

function aesMixBytes(b: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (let c: usize = 0; c < 4; c++) {
    const i = c * 4;
    const s0 = b[i]!;
    const s1 = b[i + 1]!;
    const s2 = b[i + 2]!;
    const s3 = b[i + 3]!;
    out.push((gfMul(s0, 2) ^ gfMul(s1, 3) ^ s2 ^ s3) as u8);
    out.push((s0 ^ gfMul(s1, 2) ^ gfMul(s2, 3) ^ s3) as u8);
    out.push((s0 ^ s1 ^ gfMul(s2, 2) ^ gfMul(s3, 3)) as u8);
    out.push((gfMul(s0, 3) ^ s1 ^ s2 ^ gfMul(s3, 2)) as u8);
  }
  return out;
}

function aesInvMixBytes(b: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (let c: usize = 0; c < 4; c++) {
    const i = c * 4;
    const s0 = b[i]!;
    const s1 = b[i + 1]!;
    const s2 = b[i + 2]!;
    const s3 = b[i + 3]!;
    out.push((gfMul(s0, 14) ^ gfMul(s1, 11) ^ gfMul(s2, 13) ^ gfMul(s3, 9)) as u8);
    out.push((gfMul(s0, 9) ^ gfMul(s1, 14) ^ gfMul(s2, 11) ^ gfMul(s3, 13)) as u8);
    out.push((gfMul(s0, 13) ^ gfMul(s1, 9) ^ gfMul(s2, 14) ^ gfMul(s3, 11)) as u8);
    out.push((gfMul(s0, 11) ^ gfMul(s1, 13) ^ gfMul(s2, 9) ^ gfMul(s3, 14)) as u8);
  }
  return out;
}

// One full AES encryption round: MixColumns(ShiftRows(SubBytes(state))) ^ roundKey.
export function aesEnc(state: u8x16, roundKey: u8x16): u8x16 {
  const mixed = aesMixBytes(aesSubShift(state));
  return u8x16.load(mixed, 0) ^ roundKey;
}

// Final AES encryption round: ShiftRows(SubBytes(state)) ^ roundKey.
export function aesEncLast(state: u8x16, roundKey: u8x16): u8x16 {
  const shifted = aesSubShift(state);
  return u8x16.load(shifted, 0) ^ roundKey;
}

// One full AES decryption round (Equivalent Inverse Cipher):
// InvMixColumns(InvShiftRows(InvSubBytes(state))) ^ roundKey.
export function aesDec(state: u8x16, roundKey: u8x16): u8x16 {
  const mixed = aesInvMixBytes(aesInvSubShift(state));
  return u8x16.load(mixed, 0) ^ roundKey;
}

// Final AES decryption round: InvShiftRows(InvSubBytes(state)) ^ roundKey.
export function aesDecLast(state: u8x16, roundKey: u8x16): u8x16 {
  const shifted = aesInvSubShift(state);
  return u8x16.load(shifted, 0) ^ roundKey;
}

// AES InvMixColumns on a 16-byte state or round key.
export function aesImc(state: u8x16): u8x16 {
  const s = state.toArray();
  let bytes: u8[] = [];
  for (let i: usize = 0; i < 16; i++) bytes.push(s[i]!);
  const mixed = aesInvMixBytes(bytes);
  return u8x16.load(mixed, 0);
}

// 64x64 -> 128-bit carry-less multiplication over GF(2)[x].
// Lane 0 holds the low 64 bits and lane 1 holds the high 64 bits.
export function clmul64(a: u64, b: u64): u64x2 {
  let lo: u64 = 0;
  let hi: u64 = 0;
  for (let i: u64 = 0; i < 64; i++) {
    const bit = (b >> i) & 1;
    const mask: u64 = (0 as u64).wrappingSub(bit);
    const shiftedLo = a << i;
    const shiftedHi = i === 0 ? (0 as u64) : a >> (64 - i);
    lo = lo ^ (shiftedLo & mask);
    hi = hi ^ (shiftedHi & mask);
  }
  return u64x2.make(lo, hi);
}

function rotr32(x: u32, n: u32): u32 {
  return (x >> n) | (x << (32 - n));
}

function sha256Step4(
  h: u32x4,
  h2: u32x4,
  wk: u32x4,
): { abcd: u32x4; efgh: u32x4 } {
  const ha = h.toArray();
  const hb = h2.toArray();
  const w = wk.toArray();
  let a = ha[0]!;
  let b = ha[1]!;
  let c = ha[2]!;
  let d = ha[3]!;
  let e = hb[0]!;
  let f = hb[1]!;
  let g = hb[2]!;
  let hh = hb[3]!;
  for (let i: usize = 0; i < 4; i++) {
    const s1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
    const ch = (e & f) ^ (~e & g);
    const t1 = hh.wrappingAdd(s1).wrappingAdd(ch).wrappingAdd(w[i]!);
    const s0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
    const maj = (a & b) ^ (a & c) ^ (b & c);
    const t2 = s0.wrappingAdd(maj);
    hh = g;
    g = f;
    f = e;
    e = d.wrappingAdd(t1);
    d = c;
    c = b;
    b = a;
    a = t1.wrappingAdd(t2);
  }
  return {
    abcd: u32x4.make(a, b, c, d),
    efgh: u32x4.make(e, f, g, hh),
  };
}

// 4 rounds of SHA-256 compression returning updated (a, b, c, d).
export function sha256Hash(h: u32x4, h2: u32x4, wk: u32x4): u32x4 {
  return sha256Step4(h, h2, wk).abcd;
}

// 4 rounds of SHA-256 compression returning updated (e, f, g, h).
export function sha256Hash2(h2: u32x4, h: u32x4, wk: u32x4): u32x4 {
  return sha256Step4(h, h2, wk).efgh;
}

// SHA-256 message schedule update 0: w0 + sigma0(w[1..4]).
export function sha256Schedule0(w0: u32x4, w1: u32x4): u32x4 {
  const a = w0.toArray();
  const b = w1.toArray();
  const w: u32[] = [a[0]!, a[1]!, a[2]!, a[3]!, b[0]!];
  let out: u32[] = [];
  for (let i: usize = 0; i < 4; i++) {
    const x = w[i + 1]!;
    const s0 = rotr32(x, 7) ^ rotr32(x, 18) ^ (x >> 3);
    out.push(w[i]!.wrappingAdd(s0));
  }
  return u32x4.make(out[0]!, out[1]!, out[2]!, out[3]!);
}

// SHA-256 message schedule update 1: adds w[9..12] and sigma1(w[14..17]).
export function sha256Schedule1(w0: u32x4, w2: u32x4, w3: u32x4): u32x4 {
  const t = w0.toArray();
  const u = w2.toArray();
  const v = w3.toArray();
  const w9: u32[] = [u[1]!, u[2]!, u[3]!, v[0]!];
  const s1_0 = rotr32(v[2]!, 17) ^ rotr32(v[2]!, 19) ^ (v[2]! >> 10);
  const r0 = t[0]!.wrappingAdd(w9[0]!).wrappingAdd(s1_0);
  const s1_1 = rotr32(v[3]!, 17) ^ rotr32(v[3]!, 19) ^ (v[3]! >> 10);
  const r1 = t[1]!.wrappingAdd(w9[1]!).wrappingAdd(s1_1);
  const s1_2 = rotr32(r0, 17) ^ rotr32(r0, 19) ^ (r0 >> 10);
  const r2 = t[2]!.wrappingAdd(w9[2]!).wrappingAdd(s1_2);
  const s1_3 = rotr32(r1, 17) ^ rotr32(r1, 19) ^ (r1 >> 10);
  const r3 = t[3]!.wrappingAdd(w9[3]!).wrappingAdd(s1_3);
  return u32x4.make(r0, r1, r2, r3);
}

// Constant-time select: returns `a` when `cond` is true, `b` when `cond` is false,
// lowered to a branchless masked select with an optimizer value barrier for integers and booleans.
export function ctSelect<T>(cond: boolean, a: T, b: T): T {
  return cond ? a : b;
}

// Marks a secret-tainted value as public inside a `@constantTime` function. Zero runtime cost.
export function declassify<T>(value: T): T {
  return value;
}

// Optimization barrier preventing the compiler from folding or short-circuiting secret arithmetic.
export function ctBarrier<T>(value: T): T {
  return blackBox(value);
}
