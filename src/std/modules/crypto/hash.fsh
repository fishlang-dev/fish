// Pure-Fish cryptographic hash functions (SHA-1, SHA-256, SHA-384, SHA-512, SHA3-256, SHA3-512),
// HMAC (RFC 2104), HKDF (RFC 5869), PBKDF2 (RFC 8018), and constant-time primitives.

export type FishHashAlg =
  | "sha1"
  | "sha256"
  | "sha384"
  | "sha512"
  | "sha3-256"
  | "sha3-512";

// Constant-time byte slice equality. Returns false if lengths differ; otherwise inspects every
// byte without short-circuiting.
export function ctEqBytes(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  let diff: u8 = 0;
  for (let i: usize = 0; i < a.length; i++) {
    diff = (diff | (a[i]! ^ b[i]!)) as u8;
  }
  return blackBox(diff) === (0 as u8);
}

// Constant-time select for u8: returns a when mask == 0xff, b when mask == 0x00.
export function ctSelectU8(mask: u8, a: u8, b: u8): u8 {
  const m = blackBox(mask);
  return ((b ^ (m & (a ^ b))) & 0xff) as u8;
}

// Constant-time select for u32: returns a when mask == 0xffffffff, b when mask == 0.
export function ctSelectU32(mask: u32, a: u32, b: u32): u32 {
  const m = blackBox(mask);
  return b ^ (m & (a ^ b));
}

// Constant-time select for u64: returns a when mask == 0xffffffffffffffff, b when mask == 0.
export function ctSelectU64(mask: u64, a: u64, b: u64): u64 {
  const m = blackBox(mask);
  return b ^ (m & (a ^ b));
}

// Returns 0xffffffffffffffff if x === 0, else 0, without branching.
export function ctIsZeroU64(x: u64): u64 {
  const v = blackBox(x);
  const nz = (v | (0 as u64).wrappingSub(v)) >> (63 as u64);
  return (nz ^ (1 as u64)).wrappingSub(1 as u64) ^ 0xffffffffffffffff;
}

// Overwrites sensitive byte buffers with zeros through a compiler barrier.
export function ctZeroize(buf: Mut<u8[]>): void {
  for (let i: usize = 0; i < buf.length; i++) {
    buf[i] = blackBox(0 as u8);
  }
}

function hashRotl32(x: u32, n: u32): u32 {
  return (x << n) | (x >> ((32 as u32) - n));
}

function hashRotr32(x: u32, n: u32): u32 {
  return (x >> n) | (x << ((32 as u32) - n));
}

function hashRotl64(x: u64, n: u64): u64 {
  if (n === (0 as u64)) return x;
  return (x << n) | (x >> ((64 as u64) - n));
}

function hashRotr64(x: u64, n: u64): u64 {
  if (n === (0 as u64)) return x;
  return (x >> n) | (x << ((64 as u64) - n));
}

function hashReadBeU32(b: Ref<u8[]>, off: usize): u32 {
  return (
    ((b[off]! as u32) << (24 as u32)) |
    ((b[off + 1]! as u32) << (16 as u32)) |
    ((b[off + 2]! as u32) << (8 as u32)) |
    (b[off + 3]! as u32)
  );
}

function hashWriteBeU32(out: Mut<u8[]>, off: usize, v: u32): void {
  out[off] = ((v >> (24 as u32)) & (0xff as u32)) as u8;
  out[off + 1] = ((v >> (16 as u32)) & (0xff as u32)) as u8;
  out[off + 2] = ((v >> (8 as u32)) & (0xff as u32)) as u8;
  out[off + 3] = (v & (0xff as u32)) as u8;
}

function hashReadBeU64(b: Ref<u8[]>, off: usize): u64 {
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

function hashWriteBeU64(out: Mut<u8[]>, off: usize, v: u64): void {
  out[off] = ((v >> (56 as u64)) & (0xff as u64)) as u8;
  out[off + 1] = ((v >> (48 as u64)) & (0xff as u64)) as u8;
  out[off + 2] = ((v >> (40 as u64)) & (0xff as u64)) as u8;
  out[off + 3] = ((v >> (32 as u64)) & (0xff as u64)) as u8;
  out[off + 4] = ((v >> (24 as u64)) & (0xff as u64)) as u8;
  out[off + 5] = ((v >> (16 as u64)) & (0xff as u64)) as u8;
  out[off + 6] = ((v >> (8 as u64)) & (0xff as u64)) as u8;
  out[off + 7] = (v & (0xff as u64)) as u8;
}

function hashReadLeU64(b: Ref<u8[]>, off: usize): u64 {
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

function hashWriteLeU64(out: Mut<u8[]>, off: usize, v: u64): void {
  out[off] = (v & (0xff as u64)) as u8;
  out[off + 1] = ((v >> (8 as u64)) & (0xff as u64)) as u8;
  out[off + 2] = ((v >> (16 as u64)) & (0xff as u64)) as u8;
  out[off + 3] = ((v >> (24 as u64)) & (0xff as u64)) as u8;
  out[off + 4] = ((v >> (32 as u64)) & (0xff as u64)) as u8;
  out[off + 5] = ((v >> (40 as u64)) & (0xff as u64)) as u8;
  out[off + 6] = ((v >> (48 as u64)) & (0xff as u64)) as u8;
  out[off + 7] = ((v >> (56 as u64)) & (0xff as u64)) as u8;
}

// ============================================================================
// SHA-1 (FIPS 180-4)
// ============================================================================

function sha1Compress(h: Mut<u32[]>, block: Ref<u8[]>, off: usize): void {
  let w: u32[] = new Array(80).fill(0 as u32);
  for (let i: usize = 0; i < 16; i++) {
    w[i] = hashReadBeU32(block, off + i * 4);
  }
  for (let i: usize = 16; i < 80; i++) {
    w[i] = hashRotl32(w[i - 3]! ^ w[i - 8]! ^ w[i - 14]! ^ w[i - 16]!, 1 as u32);
  }
  let a = h[0]!;
  let b = h[1]!;
  let c = h[2]!;
  let d = h[3]!;
  let e = h[4]!;
  for (let i: usize = 0; i < 80; i++) {
    let f: u32 = 0;
    let k: u32 = 0;
    if (i < 20) {
      f = (b & c) | (~b & d);
      k = 0x5a827999 as u32;
    } else if (i < 40) {
      f = b ^ c ^ d;
      k = 0x6ed9eba1 as u32;
    } else if (i < 60) {
      f = (b & c) | (b & d) | (c & d);
      k = 0x8f1bbcdc as u32;
    } else {
      f = b ^ c ^ d;
      k = 0xca62c1d6 as u32;
    }
    const temp = hashRotl32(a, 5 as u32)
      .wrappingAdd(f)
      .wrappingAdd(e)
      .wrappingAdd(k)
      .wrappingAdd(w[i]!);
    e = d;
    d = c;
    c = hashRotl32(b, 30 as u32);
    b = a;
    a = temp;
  }
  h[0] = h[0]!.wrappingAdd(a);
  h[1] = h[1]!.wrappingAdd(b);
  h[2] = h[2]!.wrappingAdd(c);
  h[3] = h[3]!.wrappingAdd(d);
  h[4] = h[4]!.wrappingAdd(e);
}

export class Sha1State {
  h: u32[];
  buf: u8[];
  bufLen: usize;
  totalLen: u64;

  constructor() {
    this.h = [
      0x67452301 as u32,
      0xefcdab89 as u32,
      0x98badcfe as u32,
      0x10325476 as u32,
      0xc3d2e1f0 as u32,
    ];
    this.buf = new Array(64).fill(0 as u8);
    this.bufLen = 0;
    this.totalLen = 0 as u64;
  }

  update(this: Mut<this>, data: Ref<u8[]>): void {
    let off: usize = 0;
    const n = data.length;
    this.totalLen = this.totalLen.wrappingAdd(n as u64);
    if (this.bufLen > 0) {
      while (off < n && this.bufLen < 64) {
        this.buf[this.bufLen] = data[off]!;
        this.bufLen += 1;
        off += 1;
      }
      if (this.bufLen === 64) {
        sha1Compress(this.h, this.buf, 0);
        this.bufLen = 0;
      }
    }
    while (off + 64 <= n) {
      sha1Compress(this.h, data, off);
      off += 64;
    }
    while (off < n) {
      this.buf[this.bufLen] = data[off]!;
      this.bufLen += 1;
      off += 1;
    }
  }

  digest(): u8[] {
    let hCopy = this.h.clone();
    let pad: u8[] = new Array(128).fill(0 as u8);
    for (let i: usize = 0; i < this.bufLen; i++) pad[i] = this.buf[i]!;
    pad[this.bufLen] = 0x80 as u8;
    const padBlocks: usize = this.bufLen < 56 ? 64 : 128;
    const bitLen = this.totalLen << (3 as u64);
    hashWriteBeU64(pad, padBlocks - 8, bitLen);
    sha1Compress(hCopy, pad, 0);
    if (padBlocks === 128) sha1Compress(hCopy, pad, 64);
    let out: u8[] = new Array(20).fill(0 as u8);
    for (let i: usize = 0; i < 5; i++) hashWriteBeU32(out, i * 4, hCopy[i]!);
    return out;
  }

  clone(): Sha1State {
    let c = new Sha1State();
    c.h = this.h.clone();
    c.buf = this.buf.clone();
    c.bufLen = this.bufLen;
    c.totalLen = this.totalLen;
    return c;
  }
}

export function fishSha1(data: Ref<u8[]>): u8[] {
  let st = new Sha1State();
  st.update(data);
  return st.digest();
}

// ============================================================================
// SHA-256 (FIPS 180-4)
// ============================================================================

const SHA256_K: u32[] = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
  0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
  0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

function sha256Compress(h: Mut<u32[]>, block: Ref<u8[]>, off: usize): void {
  let w: u32[] = new Array(64).fill(0 as u32);
  for (let i: usize = 0; i < 16; i++) {
    w[i] = hashReadBeU32(block, off + i * 4);
  }
  for (let i: usize = 16; i < 64; i++) {
    const x0 = w[i - 15]!;
    const s0 = hashRotr32(x0, 7 as u32) ^ hashRotr32(x0, 18 as u32) ^ (x0 >> (3 as u32));
    const x1 = w[i - 2]!;
    const s1 =
      hashRotr32(x1, 17 as u32) ^ hashRotr32(x1, 19 as u32) ^ (x1 >> (10 as u32));
    w[i] = w[i - 16]!
      .wrappingAdd(s0)
      .wrappingAdd(w[i - 7]!)
      .wrappingAdd(s1);
  }
  let a = h[0]!;
  let b = h[1]!;
  let c = h[2]!;
  let d = h[3]!;
  let e = h[4]!;
  let f = h[5]!;
  let g = h[6]!;
  let hh = h[7]!;
  for (let i: usize = 0; i < 64; i++) {
    const s1 = hashRotr32(e, 6 as u32) ^ hashRotr32(e, 11 as u32) ^ hashRotr32(e, 25 as u32);
    const ch = (e & f) ^ (~e & g);
    const t1 = hh
      .wrappingAdd(s1)
      .wrappingAdd(ch)
      .wrappingAdd(SHA256_K[i]!)
      .wrappingAdd(w[i]!);
    const s0 = hashRotr32(a, 2 as u32) ^ hashRotr32(a, 13 as u32) ^ hashRotr32(a, 22 as u32);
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
  h[0] = h[0]!.wrappingAdd(a);
  h[1] = h[1]!.wrappingAdd(b);
  h[2] = h[2]!.wrappingAdd(c);
  h[3] = h[3]!.wrappingAdd(d);
  h[4] = h[4]!.wrappingAdd(e);
  h[5] = h[5]!.wrappingAdd(f);
  h[6] = h[6]!.wrappingAdd(g);
  h[7] = h[7]!.wrappingAdd(hh);
}

export class Sha256State {
  h: u32[];
  buf: u8[];
  bufLen: usize;
  totalLen: u64;

  constructor() {
    this.h = [
      0x6a09e667 as u32,
      0xbb67ae85 as u32,
      0x3c6ef372 as u32,
      0xa54ff53a as u32,
      0x510e527f as u32,
      0x9b05688c as u32,
      0x1f83d9ab as u32,
      0x5be0cd19 as u32,
    ];
    this.buf = new Array(64).fill(0 as u8);
    this.bufLen = 0;
    this.totalLen = 0 as u64;
  }

  update(this: Mut<this>, data: Ref<u8[]>): void {
    let off: usize = 0;
    const n = data.length;
    this.totalLen = this.totalLen.wrappingAdd(n as u64);
    if (this.bufLen > 0) {
      while (off < n && this.bufLen < 64) {
        this.buf[this.bufLen] = data[off]!;
        this.bufLen += 1;
        off += 1;
      }
      if (this.bufLen === 64) {
        sha256Compress(this.h, this.buf, 0);
        this.bufLen = 0;
      }
    }
    while (off + 64 <= n) {
      sha256Compress(this.h, data, off);
      off += 64;
    }
    while (off < n) {
      this.buf[this.bufLen] = data[off]!;
      this.bufLen += 1;
      off += 1;
    }
  }

  digest(): u8[] {
    let hCopy = this.h.clone();
    let pad: u8[] = new Array(128).fill(0 as u8);
    for (let i: usize = 0; i < this.bufLen; i++) pad[i] = this.buf[i]!;
    pad[this.bufLen] = 0x80 as u8;
    const padBlocks: usize = this.bufLen < 56 ? 64 : 128;
    const bitLen = this.totalLen << (3 as u64);
    hashWriteBeU64(pad, padBlocks - 8, bitLen);
    sha256Compress(hCopy, pad, 0);
    if (padBlocks === 128) sha256Compress(hCopy, pad, 64);
    let out: u8[] = new Array(32).fill(0 as u8);
    for (let i: usize = 0; i < 8; i++) hashWriteBeU32(out, i * 4, hCopy[i]!);
    return out;
  }

  clone(): Sha256State {
    let c = new Sha256State();
    c.h = this.h.clone();
    c.buf = this.buf.clone();
    c.bufLen = this.bufLen;
    c.totalLen = this.totalLen;
    return c;
  }
}

export function fishSha256(data: Ref<u8[]>): u8[] {
  let st = new Sha256State();
  st.update(data);
  return st.digest();
}

// ============================================================================
// SHA-384 and SHA-512 (FIPS 180-4)
// ============================================================================

const SHA512_K: u64[] = [
  0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f,
  0xe9b5dba58189dbbc, 0x3956c25bf348b538, 0x59f111f1b605d019,
  0x923f82a4af194f9b, 0xab1c5ed5da6d8118, 0xd807aa98a3030242,
  0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
  0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235,
  0xc19bf174cf692694, 0xe49b69c19ef14ad2, 0xefbe4786384f25e3,
  0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65, 0x2de92c6f592b0275,
  0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
  0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f,
  0xbf597fc7beef0ee4, 0xc6e00bf33da88fc2, 0xd5a79147930aa725,
  0x06ca6351e003826f, 0x142929670a0e6e70, 0x27b70a8546d22ffc,
  0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
  0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6,
  0x92722c851482353b, 0xa2bfe8a14cf10364, 0xa81a664bbc423001,
  0xc24b8b70d0f89791, 0xc76c51a30654be30, 0xd192e819d6ef5218,
  0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
  0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99,
  0x34b0bcb5e19b48a8, 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb,
  0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3, 0x748f82ee5defb2fc,
  0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
  0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915,
  0xc67178f2e372532b, 0xca273eceea26619c, 0xd186b8c721c0c207,
  0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178, 0x06f067aa72176fba,
  0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
  0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc,
  0x431d67c49c100d4c, 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a,
  0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
];

function sha512Compress(h: Mut<u64[]>, block: Ref<u8[]>, off: usize): void {
  let w: u64[] = new Array(80).fill(0 as u64);
  for (let i: usize = 0; i < 16; i++) {
    w[i] = hashReadBeU64(block, off + i * 8);
  }
  for (let i: usize = 16; i < 80; i++) {
    const x0 = w[i - 15]!;
    const s0 =
      hashRotr64(x0, 1 as u64) ^ hashRotr64(x0, 8 as u64) ^ (x0 >> (7 as u64));
    const x1 = w[i - 2]!;
    const s1 =
      hashRotr64(x1, 19 as u64) ^ hashRotr64(x1, 61 as u64) ^ (x1 >> (6 as u64));
    w[i] = w[i - 16]!
      .wrappingAdd(s0)
      .wrappingAdd(w[i - 7]!)
      .wrappingAdd(s1);
  }
  let a = h[0]!;
  let b = h[1]!;
  let c = h[2]!;
  let d = h[3]!;
  let e = h[4]!;
  let f = h[5]!;
  let g = h[6]!;
  let hh = h[7]!;
  for (let i: usize = 0; i < 80; i++) {
    const s1 =
      hashRotr64(e, 14 as u64) ^ hashRotr64(e, 18 as u64) ^ hashRotr64(e, 41 as u64);
    const ch = (e & f) ^ (~e & g);
    const t1 = hh
      .wrappingAdd(s1)
      .wrappingAdd(ch)
      .wrappingAdd(SHA512_K[i]!)
      .wrappingAdd(w[i]!);
    const s0 =
      hashRotr64(a, 28 as u64) ^ hashRotr64(a, 34 as u64) ^ hashRotr64(a, 39 as u64);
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
  h[0] = h[0]!.wrappingAdd(a);
  h[1] = h[1]!.wrappingAdd(b);
  h[2] = h[2]!.wrappingAdd(c);
  h[3] = h[3]!.wrappingAdd(d);
  h[4] = h[4]!.wrappingAdd(e);
  h[5] = h[5]!.wrappingAdd(f);
  h[6] = h[6]!.wrappingAdd(g);
  h[7] = h[7]!.wrappingAdd(hh);
}

export class Sha512State {
  h: u64[];
  buf: u8[];
  bufLen: usize;
  totalLen: u64;
  outLen: usize;

  constructor(is384: boolean) {
    const h384: u64[] = [
      0xcbbb9d5dc1059ed8,
      0x629a292a367cd507,
      0x9159015a3070dd17,
      0x152fecd8f70e5939,
      0x67332667ffc00b31,
      0x8eb44a8768581511,
      0xdb0c2e0d64f98fa7,
      0x47b5481dbefa4fa4,
    ];
    const h512: u64[] = [
      0x6a09e667f3bcc908,
      0xbb67ae8584caa73b,
      0x3c6ef372fe94f82b,
      0xa54ff53a5f1d36f1,
      0x510e527fade682d1,
      0x9b05688c2b3e6c1f,
      0x1f83d9abfb41bd6b,
      0x5be0cd19137e2179,
    ];
    this.h = is384 ? h384 : h512;
    this.buf = new Array(128).fill(0 as u8);
    this.bufLen = 0;
    this.totalLen = 0 as u64;
    this.outLen = is384 ? 48 : 64;
  }

  update(this: Mut<this>, data: Ref<u8[]>): void {
    let off: usize = 0;
    const n = data.length;
    this.totalLen = this.totalLen.wrappingAdd(n as u64);
    if (this.bufLen > 0) {
      while (off < n && this.bufLen < 128) {
        this.buf[this.bufLen] = data[off]!;
        this.bufLen += 1;
        off += 1;
      }
      if (this.bufLen === 128) {
        sha512Compress(this.h, this.buf, 0);
        this.bufLen = 0;
      }
    }
    while (off + 128 <= n) {
      sha512Compress(this.h, data, off);
      off += 128;
    }
    while (off < n) {
      this.buf[this.bufLen] = data[off]!;
      this.bufLen += 1;
      off += 1;
    }
  }

  digest(): u8[] {
    let hCopy = this.h.clone();
    let pad: u8[] = new Array(256).fill(0 as u8);
    for (let i: usize = 0; i < this.bufLen; i++) pad[i] = this.buf[i]!;
    pad[this.bufLen] = 0x80 as u8;
    const padBlocks: usize = this.bufLen < 112 ? 128 : 256;
    const bitHi = this.totalLen >> (61 as u64);
    const bitLo = this.totalLen << (3 as u64);
    hashWriteBeU64(pad, padBlocks - 16, bitHi);
    hashWriteBeU64(pad, padBlocks - 8, bitLo);
    sha512Compress(hCopy, pad, 0);
    if (padBlocks === 256) sha512Compress(hCopy, pad, 128);
    let out: u8[] = new Array(this.outLen as i64).fill(0 as u8);
    const words = this.outLen / 8;
    for (let i: usize = 0; i < words; i++) hashWriteBeU64(out, i * 8, hCopy[i]!);
    return out;
  }

  clone(): Sha512State {
    let c = new Sha512State(this.outLen === 48);
    c.h = this.h.clone();
    c.buf = this.buf.clone();
    c.bufLen = this.bufLen;
    c.totalLen = this.totalLen;
    return c;
  }
}

export function fishSha384(data: Ref<u8[]>): u8[] {
  let st = new Sha512State(true);
  st.update(data);
  return st.digest();
}

export function fishSha512(data: Ref<u8[]>): u8[] {
  let st = new Sha512State(false);
  st.update(data);
  return st.digest();
}

// ============================================================================
// SHA-3 (FIPS 202, Keccak-f[1600]): SHA3-256 and SHA3-512
// ============================================================================

const KECCAK_RC: u64[] = [
  0x0000000000000001, 0x0000000000008082, 0x800000000000808a,
  0x8000000080008000, 0x000000000000808b, 0x0000000080000001,
  0x8000000080008081, 0x8000000000008009, 0x000000000000008a,
  0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
  0x000000008000808b, 0x800000000000008b, 0x8000000000008089,
  0x8000000000008003, 0x8000000000008002, 0x8000000000000080,
  0x000000000000800a, 0x800000008000000a, 0x8000000080008081,
  0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
];

const KECCAK_ROTC: u64[] = [
  1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14, 27, 41, 56, 8, 25, 43, 62, 18,
  39, 61, 20, 44,
];

const KECCAK_PILN: usize[] = [
  10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4, 15, 23, 19, 13, 12, 2, 20, 14, 22,
  9, 6, 1,
];

function keccakF1600(st: Mut<u64[]>): void {
  let bc: u64[] = [0, 0, 0, 0, 0];
  for (let r: usize = 0; r < 24; r++) {
    // Theta
    for (let i: usize = 0; i < 5; i++) {
      bc[i] =
        st[i]! ^ st[i + 5]! ^ st[i + 10]! ^ st[i + 15]! ^ st[i + 20]!;
    }
    for (let i: usize = 0; i < 5; i++) {
      const t = bc[(i + 4) % 5]! ^ hashRotl64(bc[(i + 1) % 5]!, 1 as u64);
      for (let j: usize = 0; j < 25; j += 5) {
        st[j + i] = st[j + i]! ^ t;
      }
    }
    // Rho and Pi
    let t = st[1]!;
    for (let i: usize = 0; i < 24; i++) {
      const j = KECCAK_PILN[i]!;
      bc[0] = st[j]!;
      st[j] = hashRotl64(t, KECCAK_ROTC[i]!);
      t = bc[0]!;
    }
    // Chi
    for (let j: usize = 0; j < 25; j += 5) {
      for (let i: usize = 0; i < 5; i++) bc[i] = st[j + i]!;
      for (let i: usize = 0; i < 5; i++) {
        st[j + i] = bc[i]! ^ (~bc[(i + 1) % 5]! & bc[(i + 2) % 5]!);
      }
    }
    // Iota
    st[0] = st[0]! ^ KECCAK_RC[r]!;
  }
}

function keccakAbsorbBlock(
  st: Mut<u64[]>,
  rate: usize,
  block: Ref<u8[]>,
  off: usize,
): void {
  const words = rate / 8;
  for (let i: usize = 0; i < words; i++) {
    st[i] = st[i]! ^ hashReadLeU64(block, off + i * 8);
  }
  keccakF1600(st);
}

export class KeccakState {
  st: u64[];
  buf: u8[];
  bufLen: usize;
  rate: usize;
  outLen: usize;

  constructor(rate: usize, outLen: usize) {
    this.st = new Array(25).fill(0 as u64);
    this.buf = new Array(200).fill(0 as u8);
    this.bufLen = 0;
    this.rate = rate;
    this.outLen = outLen;
  }

  update(this: Mut<this>, data: Ref<u8[]>): void {
    let off: usize = 0;
    const n = data.length;
    if (this.bufLen > 0) {
      while (off < n && this.bufLen < this.rate) {
        this.buf[this.bufLen] = data[off]!;
        this.bufLen += 1;
        off += 1;
      }
      if (this.bufLen === this.rate) {
        keccakAbsorbBlock(this.st, this.rate, this.buf, 0);
        this.bufLen = 0;
      }
    }
    while (off + this.rate <= n) {
      keccakAbsorbBlock(this.st, this.rate, data, off);
      off += this.rate;
    }
    while (off < n) {
      this.buf[this.bufLen] = data[off]!;
      this.bufLen += 1;
      off += 1;
    }
  }

  digest(): u8[] {
    let stCopy = this.st.clone();
    let block: u8[] = new Array(this.rate as i64).fill(0 as u8);
    for (let i: usize = 0; i < this.bufLen; i++) block[i] = this.buf[i]!;
    // SHA-3 domain separator 0x06 and pad10*1 final bit 0x80.
    block[this.bufLen] = (block[this.bufLen]! ^ (0x06 as u8)) as u8;
    block[this.rate - 1] = (block[this.rate - 1]! ^ (0x80 as u8)) as u8;
    const words = this.rate / 8;
    for (let i: usize = 0; i < words; i++) {
      stCopy[i] = stCopy[i]! ^ hashReadLeU64(block, i * 8);
    }
    keccakF1600(stCopy);
    let out: u8[] = new Array(this.outLen as i64).fill(0 as u8);
    const outWords = this.outLen / 8;
    for (let i: usize = 0; i < outWords; i++) {
      hashWriteLeU64(out, i * 8, stCopy[i]!);
    }
    return out;
  }

  clone(): KeccakState {
    let c = new KeccakState(this.rate, this.outLen);
    c.st = this.st.clone();
    c.buf = this.buf.clone();
    c.bufLen = this.bufLen;
    return c;
  }
}

export function fishSha3_256(data: Ref<u8[]>): u8[] {
  let st = new KeccakState(136, 32);
  st.update(data);
  return st.digest();
}

export function fishSha3_512(data: Ref<u8[]>): u8[] {
  let st = new KeccakState(72, 64);
  st.update(data);
  return st.digest();
}

// ============================================================================
// Unified hash dispatch, HMAC (RFC 2104), HKDF (RFC 5869), PBKDF2 (RFC 8018)
// ============================================================================

export function fishHashDigestSize(alg: FishHashAlg): usize {
  if (alg === "sha1") return 20;
  if (alg === "sha256" || alg === "sha3-256") return 32;
  if (alg === "sha384") return 48;
  return 64;
}

export function fishHashBlockSize(alg: FishHashAlg): usize {
  if (alg === "sha1" || alg === "sha256") return 64;
  if (alg === "sha384" || alg === "sha512") return 128;
  if (alg === "sha3-256") return 136;
  return 72;
}

export function fishHash(alg: FishHashAlg, data: Ref<u8[]>): u8[] {
  if (alg === "sha1") return fishSha1(data);
  if (alg === "sha256") return fishSha256(data);
  if (alg === "sha384") return fishSha384(data);
  if (alg === "sha512") return fishSha512(data);
  if (alg === "sha3-256") return fishSha3_256(data);
  return fishSha3_512(data);
}

export function fishHmac(
  alg: FishHashAlg,
  key: Ref<u8[]>,
  data: Ref<u8[]>,
): u8[] {
  const bsize = fishHashBlockSize(alg);
  let k: u8[] = new Array(bsize as i64).fill(0 as u8);
  if (key.length > bsize) {
    const kh = fishHash(alg, key);
    for (let i: usize = 0; i < kh.length; i++) k[i] = kh[i]!;
  } else {
    for (let i: usize = 0; i < key.length; i++) k[i] = key[i]!;
  }
  let inner: u8[] = new Array((bsize + data.length) as i64).fill(0 as u8);
  for (let i: usize = 0; i < bsize; i++) inner[i] = (k[i]! ^ (0x36 as u8)) as u8;
  for (let i: usize = 0; i < data.length; i++) inner[bsize + i] = data[i]!;
  const innerHash = fishHash(alg, inner);

  let outer: u8[] = new Array((bsize + innerHash.length) as i64).fill(0 as u8);
  for (let i: usize = 0; i < bsize; i++) outer[i] = (k[i]! ^ (0x5c as u8)) as u8;
  for (let i: usize = 0; i < innerHash.length; i++) {
    outer[bsize + i] = innerHash[i]!;
  }
  const tag = fishHash(alg, outer);
  ctZeroize(k);
  ctZeroize(inner);
  ctZeroize(outer);
  return tag;
}

// RFC 5869 HKDF-Extract(salt, IKM) -> PRK.
export function fishHkdfExtract(
  alg: FishHashAlg,
  salt: Ref<u8[]>,
  ikm: Ref<u8[]>,
): u8[] {
  if (salt.length === 0) {
    const zeroSalt: u8[] = new Array(fishHashDigestSize(alg) as i64).fill(
      0 as u8,
    );
    return fishHmac(alg, zeroSalt, ikm);
  }
  return fishHmac(alg, salt, ikm);
}

// RFC 5869 HKDF-Expand(PRK, info, L) -> OKM.
export function fishHkdfExpand(
  alg: FishHashAlg,
  prk: Ref<u8[]>,
  info: Ref<u8[]>,
  length: usize,
): u8[] {
  const hashLen = fishHashDigestSize(alg);
  assert(
    length <= 255 * hashLen,
    "HKDF output length exceeds 255 * HashLen",
  );
  if (length === 0) return [];
  const n = (length + hashLen - 1) / hashLen;
  let okm: u8[] = [];
  okm.reserve(length as i64);
  let prev: u8[] = [];
  for (let i: usize = 1; i <= n; i++) {
    let msg: u8[] = [];
    msg.reserve((prev.length + info.length + 1) as i64);
    for (let j: usize = 0; j < prev.length; j++) msg.push(prev[j]!);
    for (let j: usize = 0; j < info.length; j++) msg.push(info[j]!);
    msg.push(i as u8);
    prev = fishHmac(alg, prk, msg);
    for (let j: usize = 0; j < prev.length && okm.length < length; j++) {
      okm.push(prev[j]!);
    }
  }
  return okm;
}

// RFC 5869 HKDF(alg, IKM, salt, info, L).
export function fishHkdf(
  alg: FishHashAlg,
  ikm: Ref<u8[]>,
  salt: Ref<u8[]>,
  info: Ref<u8[]>,
  length: usize,
): u8[] {
  const prk = fishHkdfExtract(alg, salt, ikm);
  return fishHkdfExpand(alg, prk, info, length);
}

// RFC 8018 PBKDF2-HMAC(alg, password, salt, iterations, keylen).
export function fishPbkdf2(
  alg: FishHashAlg,
  password: Ref<u8[]>,
  salt: Ref<u8[]>,
  iterations: usize,
  keylen: usize,
): u8[] {
  assert(iterations >= 1, "PBKDF2 iterations must be at least 1");
  if (keylen === 0) return [];
  const hashLen = fishHashDigestSize(alg);
  const blocks = (keylen + hashLen - 1) / hashLen;
  let out: u8[] = [];
  out.reserve(keylen as i64);
  for (let block: usize = 1; block <= blocks; block++) {
    let saltInt: u8[] = new Array((salt.length + 4) as i64).fill(0 as u8);
    for (let j: usize = 0; j < salt.length; j++) saltInt[j] = salt[j]!;
    hashWriteBeU32(saltInt, salt.length, block as u32);
    let u = fishHmac(alg, password, saltInt);
    let t = u.clone();
    for (let iter: usize = 1; iter < iterations; iter++) {
      u = fishHmac(alg, password, u);
      for (let j: usize = 0; j < hashLen; j++) {
        t[j] = (t[j]! ^ u[j]!) as u8;
      }
    }
    for (let j: usize = 0; j < hashLen && out.length < keylen; j++) {
      out.push(t[j]!);
    }
  }
  return out;
}
