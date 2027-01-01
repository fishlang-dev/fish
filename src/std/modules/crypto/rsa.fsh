// Pure-Fish arbitrary-precision BigUint modular exponentiation and RSA signature verification:
// - RSA PKCS#1 v1.5 verification (RFC 8017 section 8.2.2)
// - RSA-PSS verification (RFC 8017 section 8.1.2 / 9.1.2)

import {
  ctEqBytes,
  fishHash,
  fishHashDigestSize,
  type FishHashAlg,
} from "./hash.fsh";

// ============================================================================
// Arbitrary-precision BigUint (little-endian base 2^32 limbs) + Montgomery modPow
// ============================================================================

function stripLeadingZeros(b: Ref<u8[]>): u8[] {
  let start: usize = 0;
  while (start < b.length && b[start]! === (0 as u8)) start += 1;
  if (start === b.length) return [];
  let out: u8[] = new Array((b.length - start) as i64).fill(0 as u8);
  for (let i: usize = 0; i < out.length; i++) out[i] = b[start + i]!;
  return out;
}

function bitLengthBytes(b: Ref<u8[]>): usize {
  const s = stripLeadingZeros(b);
  if (s.length === 0) return 0;
  let top = s[0]!;
  let topBits: usize = 0;
  while (top > (0 as u8)) {
    top = (top >> (1 as u8)) as u8;
    topBits += 1;
  }
  return (s.length - 1) * 8 + topBits;
}

// Loads big-endian bytes into a fixed-width little-endian u32 limb array of length k.
function bigFromBeBytes(b: Ref<u8[]>, k: usize): u32[] {
  let limbs: u32[] = new Array(k as i64).fill(0 as u32);
  const n = b.length;
  for (let i: usize = 0; i < n; i++) {
    const byteIdx = n - 1 - i;
    const limbIdx = i / 4;
    const shift = ((i % 4) * 8) as u32;
    if (limbIdx < k) {
      limbs[limbIdx] = limbs[limbIdx]! | ((b[byteIdx]! as u32) << shift);
    }
  }
  return limbs;
}

// Serializes little-endian u32 limbs into exact outLen big-endian bytes.
function bigToBeBytes(limbs: Ref<u32[]>, outLen: usize): u8[] {
  let out: u8[] = new Array(outLen as i64).fill(0 as u8);
  for (let i: usize = 0; i < outLen; i++) {
    const limbIdx = i / 4;
    const shift = ((i % 4) * 8) as u32;
    const val: u8 =
      limbIdx < limbs.length
        ? (((limbs[limbIdx]! >> shift) & (0xff as u32)) as u8)
        : (0 as u8);
    out[outLen - 1 - i] = val;
  }
  return out;
}

// Returns -1 if a < b, 0 if a == b, 1 if a > b.
function bigCmp(a: Ref<u32[]>, b: Ref<u32[]>): i64 {
  const k = a.length;
  for (let i: i64 = (k as i64) - 1; i >= 0; i--) {
    const ai = a[i as usize]!;
    const bi = b[i as usize]!;
    if (ai < bi) return -1;
    if (ai > bi) return 1;
  }
  return 0;
}

// Computes (a + b) mod m assuming a, b < m.
function bigModAdd(a: Ref<u32[]>, b: Ref<u32[]>, m: Ref<u32[]>): u32[] {
  const k = m.length;
  let sum: u32[] = new Array(k as i64).fill(0 as u32);
  let carry: u64 = 0;
  for (let i: usize = 0; i < k; i++) {
    const t = (a[i]! as u64) + (b[i]! as u64) + carry;
    sum[i] = (t & (0xffffffff as u64)) as u32;
    carry = t >> (32 as u64);
  }
  if (carry > (0 as u64) || bigCmp(sum, m) >= 0) {
    let borrow: i64 = 0;
    for (let i: usize = 0; i < k; i++) {
      const diff = (sum[i]! as i64) - (m[i]! as i64) - borrow;
      sum[i] = (diff & 0xffffffff) as u32;
      borrow = diff < 0 ? 1 : 0;
    }
  }
  return sum;
}

// Computes -m0^-1 mod 2^32 via Newton's method.
function montInv32(m0: u32): u32 {
  let inv: u32 = 1;
  for (let i: usize = 0; i < 5; i++) {
    inv = inv.wrappingMul((2 as u32).wrappingSub(m0.wrappingMul(inv)));
  }
  return (0 as u32).wrappingSub(inv);
}

// CIOS Montgomery multiplication: a * b * R^-1 mod m where R = 2^(32*k) and m is odd.
function bigMontMul(
  a: Ref<u32[]>,
  b: Ref<u32[]>,
  m: Ref<u32[]>,
  mPrime: u32,
): u32[] {
  const k = m.length;
  let t: u32[] = new Array((k + 2) as i64).fill(0 as u32);

  for (let i: usize = 0; i < k; i++) {
    const ai = a[i]! as u64;
    let carry: u64 = 0;
    for (let j: usize = 0; j < k; j++) {
      const prod = (t[j]! as u64) + ai * (b[j]! as u64) + carry;
      t[j] = (prod & (0xffffffff as u64)) as u32;
      carry = prod >> (32 as u64);
    }
    const tk = (t[k]! as u64) + carry;
    t[k] = (tk & (0xffffffff as u64)) as u32;
    t[k + 1] = (tk >> (32 as u64)) as u32;

    const u = t[0]!.wrappingMul(mPrime) as u64;
    let mCarry: u64 = ((t[0]! as u64) + u * (m[0]! as u64)) >> (32 as u64);
    for (let j: usize = 1; j < k; j++) {
      const prod = (t[j]! as u64) + u * (m[j]! as u64) + mCarry;
      t[j - 1] = (prod & (0xffffffff as u64)) as u32;
      mCarry = prod >> (32 as u64);
    }
    const top = (t[k]! as u64) + mCarry;
    t[k - 1] = (top & (0xffffffff as u64)) as u32;
    t[k] = (t[k + 1]!).wrappingAdd((top >> (32 as u64)) as u32);
    t[k + 1] = 0 as u32;
  }

  let res: u32[] = new Array(k as i64).fill(0 as u32);
  for (let i: usize = 0; i < k; i++) res[i] = t[i]!;
  if (t[k]! !== (0 as u32) || bigCmp(res, m) >= 0) {
    let borrow: i64 = 0;
    for (let i: usize = 0; i < k; i++) {
      const diff = (res[i]! as i64) - (m[i]! as i64) - borrow;
      res[i] = (diff & 0xffffffff) as u32;
      borrow = diff < 0 ? 1 : 0;
    }
  }
  return res;
}

// Computes base^exp mod mod for odd modulus mod, assuming base < mod.
export function bigModPow(
  baseBytes: Ref<u8[]>,
  expBytes: Ref<u8[]>,
  modBytes: Ref<u8[]>,
): u8[] {
  const mStrip = stripLeadingZeros(modBytes);
  const kBytes = mStrip.length;
  assert(kBytes > 0, "bigModPow modulus must be positive");
  assert(
    (mStrip[kBytes - 1]! & (1 as u8)) === (1 as u8),
    "bigModPow requires an odd modulus",
  );
  const k: usize = (kBytes + 3) / 4;
  const m = bigFromBeBytes(mStrip, k);
  const base = bigFromBeBytes(baseBytes, k);
  const exp = stripLeadingZeros(expBytes);

  const mPrime = montInv32(m[0]!);
  // Compute R^2 mod m = 2^(64*k) mod m via repeated doubling.
  let r2: u32[] = new Array(k as i64).fill(0 as u32);
  r2[0] = 1 as u32;
  const totalDoublings = 64 * k;
  for (let i: usize = 0; i < totalDoublings; i++) {
    r2 = bigModAdd(r2, r2, m);
  }

  let one: u32[] = new Array(k as i64).fill(0 as u32);
  one[0] = 1 as u32;
  let res = bigMontMul(one, r2, m, mPrime);
  const baseMont = bigMontMul(base, r2, m, mPrime);

  // Left-to-right binary exponentiation over public exponent bits.
  for (let bi: usize = 0; bi < exp.length; bi++) {
    const byteVal = exp[bi]!;
    for (let bit: i64 = 7; bit >= 0; bit--) {
      res = bigMontMul(res, res, m, mPrime);
      if (((byteVal >> (bit as u8)) & (1 as u8)) === (1 as u8)) {
        res = bigMontMul(res, baseMont, m, mPrime);
      }
    }
  }

  const finalVal = bigMontMul(res, one, m, mPrime);
  return bigToBeBytes(finalVal, kBytes);
}

// ============================================================================
// RSA PKCS#1 v1.5 Signature Verification (RFC 8017 section 8.2.2)
// ============================================================================

function pkcs1DigestInfoPrefix(alg: FishHashAlg): u8[] {
  if (alg === "sha1") {
    return [
      0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2b, 0x0e,
      0x03, 0x02, 0x1a, 0x05, 0x00, 0x04, 0x14,
    ];
  }
  if (alg === "sha256") {
    return [
      0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
      0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05,
      0x00, 0x04, 0x20,
    ];
  }
  if (alg === "sha384") {
    return [
      0x30, 0x41, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
      0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02, 0x05,
      0x00, 0x04, 0x30,
    ];
  }
  if (alg === "sha512") {
    return [
      0x30, 0x51, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
      0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03, 0x05,
      0x00, 0x04, 0x40,
    ];
  }
  if (alg === "sha3-256") {
    return [
      0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
      0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x08, 0x05,
      0x00, 0x04, 0x20,
    ];
  }
  // sha3-512
  return [
    0x30, 0x51, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
    0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x0a, 0x05,
    0x00, 0x04, 0x40,
  ];
}

function validateRsaKeyAndSig(
  nBytes: Ref<u8[]>,
  eBytes: Ref<u8[]>,
  signature: Ref<u8[]>,
): { n: u8[]; e: u8[]; kBytes: usize } | null {
  const n = stripLeadingZeros(nBytes);
  const e = stripLeadingZeros(eBytes);
  if (n.length === 0 || n.length > 2048 || e.length === 0) return null;
  // Modulus must be odd.
  if ((n[n.length - 1]! & (1 as u8)) === (0 as u8)) return null;
  // Public exponent must be odd, >= 3, and strictly less than n.
  if ((e[e.length - 1]! & (1 as u8)) === (0 as u8)) return null;
  if (e.length === 1 && e[0]! < (3 as u8)) return null;
  if (e.length > n.length) return null;
  const k = (n.length + 3) / 4;
  const nLimbs = bigFromBeBytes(n, k);
  if (e.length === n.length && bigCmp(bigFromBeBytes(e, k), nLimbs) >= 0) {
    return null;
  }
  // Signature length must equal modulus length kBytes.
  if (signature.length !== n.length) return null;
  // Reject signature integer s >= n.
  if (bigCmp(bigFromBeBytes(signature, k), nLimbs) >= 0) {
    return null;
  }
  const kBytes = n.length;
  return { n, e, kBytes };
}

// Strict RSA PKCS#1 v1.5 signature verification.
// Constructs the exact canonical EMSA-PKCS1-v1_5 block and compares in constant time,
// rejecting Bleichenbacher short-padding, missing NULL parameters, wrong OIDs, and trailing bytes.
export function rsaVerifyPkcs1v15(
  nBytes: Ref<u8[]>,
  eBytes: Ref<u8[]>,
  alg: FishHashAlg,
  message: Ref<u8[]>,
  signature: Ref<u8[]>,
): boolean {
  const key = validateRsaKeyAndSig(nBytes, eBytes, signature);
  if (key === null) return false;

  const prefix = pkcs1DigestInfoPrefix(alg);
  const digest = fishHash(alg, message);
  const tLen = prefix.length + digest.length;
  // Require at least 8 bytes of 0xff padding: 0x00 || 0x01 || PS (>=8) || 0x00 || T.
  if (key.kBytes < tLen + 11) return false;

  const em = bigModPow(signature, key.e, key.n);

  let expected: u8[] = new Array(key.kBytes as i64).fill(0xff as u8);
  expected[0] = 0x00 as u8;
  expected[1] = 0x01 as u8;
  const sepIdx = key.kBytes - tLen - 1;
  expected[sepIdx] = 0x00 as u8;
  for (let i: usize = 0; i < prefix.length; i++) {
    expected[sepIdx + 1 + i] = prefix[i]!;
  }
  for (let i: usize = 0; i < digest.length; i++) {
    expected[sepIdx + 1 + prefix.length + i] = digest[i]!;
  }

  return ctEqBytes(em, expected);
}

// ============================================================================
// RSA-PSS Signature Verification (RFC 8017 section 8.1.2 / 9.1.2)
// ============================================================================

function mgf1(alg: FishHashAlg, seed: Ref<u8[]>, maskLen: usize): u8[] {
  const hLen = fishHashDigestSize(alg);
  const count = (maskLen + hLen - 1) / hLen;
  let out: u8[] = [];
  out.reserve(maskLen as i64);
  for (let counter: usize = 0; counter < count; counter++) {
    let input: u8[] = new Array((seed.length + 4) as i64).fill(0 as u8);
    for (let i: usize = 0; i < seed.length; i++) input[i] = seed[i]!;
    const c = counter as u32;
    input[seed.length] = ((c >> (24 as u32)) & (0xff as u32)) as u8;
    input[seed.length + 1] = ((c >> (16 as u32)) & (0xff as u32)) as u8;
    input[seed.length + 2] = ((c >> (8 as u32)) & (0xff as u32)) as u8;
    input[seed.length + 3] = (c & (0xff as u32)) as u8;
    const h = fishHash(alg, input);
    for (let i: usize = 0; i < h.length && out.length < maskLen; i++) {
      out.push(h[i]!);
    }
  }
  return out;
}

// Strict RSA-PSS signature verification.
// Pass saltLen >= 0 to enforce an exact salt length, or saltLen = -1 to auto-detect from DB.
export function rsaVerifyPss(
  nBytes: Ref<u8[]>,
  eBytes: Ref<u8[]>,
  alg: FishHashAlg,
  message: Ref<u8[]>,
  signature: Ref<u8[]>,
  saltLen: i64 = -1,
): boolean {
  const key = validateRsaKeyAndSig(nBytes, eBytes, signature);
  if (key === null) return false;

  const modBits = bitLengthBytes(key.n);
  if (modBits < 2) return false;
  const emBits = modBits - 1;
  const emLen = (emBits + 7) / 8;
  const hLen = fishHashDigestSize(alg);

  if (saltLen >= 0) {
    if (emLen < hLen + (saltLen as usize) + 2) return false;
  } else {
    if (emLen < hLen + 2) return false;
  }

  const rawEm = bigModPow(signature, key.e, key.n);
  // If rawEm is 1 byte longer than emLen (when modBits == 1 mod 8), the leading byte must be 0.
  let em: u8[] = new Array(emLen as i64).fill(0 as u8);
  if (rawEm.length > emLen) {
    const diff = rawEm.length - emLen;
    for (let i: usize = 0; i < diff; i++) {
      if (rawEm[i]! !== (0 as u8)) return false;
    }
    for (let i: usize = 0; i < emLen; i++) em[i] = rawEm[diff + i]!;
  } else {
    const pad = emLen - rawEm.length;
    for (let i: usize = 0; i < rawEm.length; i++) em[pad + i] = rawEm[i]!;
  }

  // Trailer byte must be 0xbc.
  if (em[emLen - 1]! !== (0xbc as u8)) return false;

  // Leftmost (8 * emLen - emBits) bits of EM[0] must be zero.
  const unusedBits = 8 * emLen - emBits;
  const topMask: u8 =
    unusedBits === 0
      ? (0xff as u8)
      : ((0xff as u8) >> (unusedBits as u8));
  if ((em[0]! & (~topMask as u8)) !== (0 as u8)) return false;

  const dbLen = emLen - hLen - 1;
  let maskedDb: u8[] = new Array(dbLen as i64).fill(0 as u8);
  for (let i: usize = 0; i < dbLen; i++) maskedDb[i] = em[i]!;
  let h: u8[] = new Array(hLen as i64).fill(0 as u8);
  for (let i: usize = 0; i < hLen; i++) h[i] = em[dbLen + i]!;

  const dbMask = mgf1(alg, h, dbLen);
  let db: u8[] = new Array(dbLen as i64).fill(0 as u8);
  for (let i: usize = 0; i < dbLen; i++) {
    db[i] = (maskedDb[i]! ^ dbMask[i]!) as u8;
  }
  db[0] = (db[0]! & topMask) as u8;

  let saltStart: usize = 0;
  if (saltLen >= 0) {
    const sLen = saltLen as usize;
    const psLen = dbLen - sLen - 1;
    for (let i: usize = 0; i < psLen; i++) {
      if (db[i]! !== (0 as u8)) return false;
    }
    if (db[psLen]! !== (0x01 as u8)) return false;
    saltStart = psLen + 1;
  } else {
    let idx: usize = 0;
    while (idx < dbLen && db[idx]! === (0 as u8)) idx += 1;
    if (idx >= dbLen || db[idx]! !== (0x01 as u8)) return false;
    saltStart = idx + 1;
  }

  const mHash = fishHash(alg, message);
  const actualSaltLen = dbLen - saltStart;
  let mPrime: u8[] = new Array((8 + hLen + actualSaltLen) as i64).fill(0 as u8);
  for (let i: usize = 0; i < hLen; i++) mPrime[8 + i] = mHash[i]!;
  for (let i: usize = 0; i < actualSaltLen; i++) {
    mPrime[8 + hLen + i] = db[saltStart + i]!;
  }
  const hPrime = fishHash(alg, mPrime);
  return ctEqBytes(h, hPrime);
}
