// Unit tests for hardware crypto intrinsics (AES, carry-less multiply, SHA-256) and
// `@constantTime` secret-taint enforcement and branchless lowering.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { flatten, load, MEMORY } from "../../src/modules.fsh";
import { NATIVE } from "../../src/native.fsh";
import { fishcPath, same } from "./support.fsh";

function checkError(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "ct_test.fsh", src);
    const program = flatten(compilation, loaded, false);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", e.message, 0, 0);
  }
  return undefined;
}

function emitIr(src: string, release: boolean, target?: string): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "crypto_test.fsh", src);
    const program = flatten(compilation, loaded, false);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: MEMORY + "crypto_test.fsh",
      release,
      panic: "unwind",
      keep: false,
      target,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `compile failed: ${e.message}`);
  }
  return ir;
}

function compileAndRun(src: string, release: boolean): string {
  const ir = emitIr(src, release);
  let out = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-crypto-ct-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const cc = spawnSync("clang", [
        release ? "-O2" : "-O0",
        "-DFSH_LOCK_ORDER",
        "-Wno-override-module",
        llPath,
        cPath,
        "-o",
        binPath,
        "-lm",
        "-lpthread",
      ]);
      assert(
        cc.status === 0,
        `clang failed (${release ? "release" : "debug"}):\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync("env", ["FISH_LEAKS=1", binPath]);
      const errOut = new TextDecoder().decode(run.stderr);
      assert(
        run.status === 0,
        `program exited with ${run.status ?? -1}:\n${errOut}`,
      );
      assert(errOut === "", `unexpected stderr / leak report:\n${errOut}`);
      out = new TextDecoder().decode(run.stdout);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return out;
}

const AES_AND_CLMUL_AND_SHA_SRC = `
import {
  aesEnc,
  aesEncLast,
  aesDec,
  aesDecLast,
  aesImc,
  clmul64,
  sha256Hash,
  sha256Hash2,
  sha256Schedule0,
  sha256Schedule1,
  ctSelect,
  ctBarrier,
  declassify,
} from "std:crypto_intrinsics";

function hexBytes(v: Ref<u8x16>): string {
  let buf: u8[] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
  v.store(buf, 0);
  const digits = "0123456789abcdef";
  let out = "";
  for (let i: usize = 0; i < 16; i++) {
    const b = buf[i]! as usize;
    out += digits[(b >> 4) & 15]! + digits[b & 15]!;
  }
  return out;
}

function hexU32(x: u32): string {
  const digits = "0123456789abcdef";
  let out = "";
  for (let shift: i64 = 28; shift >= 0; shift -= 4) {
    const nib = ((x >> (shift as u32)) & 15) as usize;
    out += digits[nib]!;
  }
  return out;
}

function hexU64(x: u64): string {
  const digits = "0123456789abcdef";
  let out = "";
  for (let shift: i64 = 60; shift >= 0; shift -= 4) {
    const nib = ((x >> (shift as u64)) & 15) as usize;
    out += digits[nib]!;
  }
  return out;
}

@constantTime
function ctEqual(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  let diff: u8 = 0;
  for (let i: usize = 0; i < a.length; i++) {
    diff = (diff | (a[i]! ^ b[i]!)) as u8;
  }
  return ctBarrier(diff) === 0;
}

@constantTime
function ctLookup(table: Ref<u8[]>, secretIdx: usize): u8 {
  let acc: u8 = 0;
  for (let i: usize = 0; i < table.length; i++) {
    acc = ctSelect(i === secretIdx, table[i]!, acc);
  }
  return acc;
}

@constantTime
function ctPrefixSum(buf: Ref<u8[]>, pubLen: usize): u64 {
  const n = declassify(pubLen);
  let sum: u64 = 0;
  for (let i: usize = 0; i < n; i++) {
    sum = sum.wrappingAdd(buf[i]! as u64);
  }
  return sum;
}

function main(): void {
  // NIST FIPS 197 Appendix B AES-128 round keys for key 2b7e151628aed2a6abf7158809cf4f3c.
  const rk0 = u8x16.make(0x2b, 0x7e, 0x15, 0x16, 0x28, 0xae, 0xd2, 0xa6, 0xab, 0xf7, 0x15, 0x88, 0x09, 0xcf, 0x4f, 0x3c);
  const rk1 = u8x16.make(0xa0, 0xfa, 0xfe, 0x17, 0x88, 0x54, 0x2c, 0xb1, 0x23, 0xa3, 0x39, 0x39, 0x2a, 0x6c, 0x76, 0x05);
  const rk2 = u8x16.make(0xf2, 0xc2, 0x95, 0xf2, 0x7a, 0x96, 0xb9, 0x43, 0x59, 0x35, 0x80, 0x7a, 0x73, 0x59, 0xf6, 0x7f);
  const rk3 = u8x16.make(0x3d, 0x80, 0x47, 0x7d, 0x47, 0x16, 0xfe, 0x3e, 0x1e, 0x23, 0x7e, 0x44, 0x6d, 0x7a, 0x88, 0x3b);
  const rk4 = u8x16.make(0xef, 0x44, 0xa5, 0x41, 0xa8, 0x52, 0x5b, 0x7f, 0xb6, 0x71, 0x25, 0x3b, 0xdb, 0x0b, 0xad, 0x00);
  const rk5 = u8x16.make(0xd4, 0xd1, 0xc6, 0xf8, 0x7c, 0x83, 0x9d, 0x87, 0xca, 0xf2, 0xb8, 0xbc, 0x11, 0xf9, 0x15, 0xbc);
  const rk6 = u8x16.make(0x6d, 0x88, 0xa3, 0x7a, 0x11, 0x0b, 0x3e, 0xfd, 0xdb, 0xf9, 0x86, 0x41, 0xca, 0x00, 0x93, 0xfd);
  const rk7 = u8x16.make(0x4e, 0x54, 0xf7, 0x0e, 0x5f, 0x5f, 0xc9, 0xf3, 0x84, 0xa6, 0x4f, 0xb2, 0x4e, 0xa6, 0xdc, 0x4f);
  const rk8 = u8x16.make(0xea, 0xd2, 0x73, 0x21, 0xb5, 0x8d, 0xba, 0xd2, 0x31, 0x2b, 0xf5, 0x60, 0x7f, 0x8d, 0x29, 0x2f);
  const rk9 = u8x16.make(0xac, 0x77, 0x66, 0xf3, 0x19, 0xfa, 0xdc, 0x21, 0x28, 0xd1, 0x29, 0x41, 0x57, 0x5c, 0x00, 0x6e);
  const rk10 = u8x16.make(0xd0, 0x14, 0xf9, 0xa8, 0xc9, 0xee, 0x25, 0x89, 0xe1, 0x3f, 0x0c, 0xc8, 0xb6, 0x63, 0x0c, 0xa6);

  const pt = u8x16.make(0x32, 0x43, 0xf6, 0xa8, 0x88, 0x5a, 0x30, 0x8d, 0x31, 0x31, 0x98, 0xa2, 0xe0, 0x37, 0x07, 0x34);
  let s = pt ^ rk0;
  s = aesEnc(s, rk1);
  s = aesEnc(s, rk2);
  s = aesEnc(s, rk3);
  s = aesEnc(s, rk4);
  s = aesEnc(s, rk5);
  s = aesEnc(s, rk6);
  s = aesEnc(s, rk7);
  s = aesEnc(s, rk8);
  s = aesEnc(s, rk9);
  const ct = aesEncLast(s, rk10);
  console.log("aes_enc:" + hexBytes(ct));

  // Equivalent Inverse Cipher decryption using aesImc on round keys 1..9.
  let d = ct ^ rk10;
  d = aesDec(d, aesImc(rk9));
  d = aesDec(d, aesImc(rk8));
  d = aesDec(d, aesImc(rk7));
  d = aesDec(d, aesImc(rk6));
  d = aesDec(d, aesImc(rk5));
  d = aesDec(d, aesImc(rk4));
  d = aesDec(d, aesImc(rk3));
  d = aesDec(d, aesImc(rk2));
  d = aesDec(d, aesImc(rk1));
  const recovered = aesDecLast(d, rk0);
  console.log("aes_dec:" + hexBytes(recovered));

  // Carry-less multiplication test vectors.
  const c0 = clmul64(0, 0x123456789abcdef0).toArray();
  const c1 = clmul64(1, 0x123456789abcdef0).toArray();
  const c2 = clmul64(0x8000000000000000, 0x8000000000000000).toArray();
  const c3 = clmul64(0x0000000000000005, 0x0000000000000003).toArray();
  const c4 = clmul64(0x0123456789abcdef, 0xfedcba9876543210).toArray();
  console.log("clmul0:" + hexU64(c0[0]!) + ":" + hexU64(c0[1]!));
  console.log("clmul1:" + hexU64(c1[0]!) + ":" + hexU64(c1[1]!));
  console.log("clmul2:" + hexU64(c2[0]!) + ":" + hexU64(c2[1]!));
  console.log("clmul3:" + hexU64(c3[0]!) + ":" + hexU64(c3[1]!));
  console.log("clmul4:" + hexU64(c4[0]!) + ":" + hexU64(c4[1]!));

  // SHA-256 single-block compression of "abc".
  const K: u32[] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];
  const iv0 = u32x4.make(0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a);
  const iv1 = u32x4.make(0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19);
  let abcd = iv0;
  let efgh = iv1;
  let w0 = u32x4.make(0x61626380, 0, 0, 0);
  let w1 = u32x4.make(0, 0, 0, 0);
  let w2 = u32x4.make(0, 0, 0, 0);
  let w3 = u32x4.make(0, 0, 0, 0x00000018);

  for (let round: usize = 0; round < 16; round++) {
    const kv = u32x4.load(K, round * 4);
    const wk = w0 + kv;
    const nextAbcd = sha256Hash(abcd, efgh, wk);
    const nextEfgh = sha256Hash2(efgh, abcd, wk);
    abcd = nextAbcd;
    efgh = nextEfgh;
    if (round < 12) {
      const nextW = sha256Schedule1(sha256Schedule0(w0, w1), w2, w3);
      w0 = w1;
      w1 = w2;
      w2 = w3;
      w3 = nextW;
    } else {
      w0 = w1;
      w1 = w2;
      w2 = w3;
    }
  }
  const h0 = (abcd + iv0).toArray();
  const h1 = (efgh + iv1).toArray();
  console.log(
    "sha256:" +
      hexU32(h0[0]!) + hexU32(h0[1]!) + hexU32(h0[2]!) + hexU32(h0[3]!) +
      hexU32(h1[0]!) + hexU32(h1[1]!) + hexU32(h1[2]!) + hexU32(h1[3]!),
  );

  // Constant-time helpers.
  const b1: u8[] = [10, 20, 30, 40];
  const b2: u8[] = [10, 20, 30, 40];
  const b3: u8[] = [10, 20, 31, 40];
  console.log(\`ct:\${ctEqual(b1, b2)},\${ctEqual(b1, b3)},\${ctLookup(b1, 2)},\${ctPrefixSum(b1, 3)},\${ctSelect(true, 42 as u64, 99 as u64)},\${ctSelect(false, 42 as u64, 99 as u64)}\`);
}
`;

const EXPECTED_CRYPTO_OUT = [
  "aes_enc:3925841d02dc09fbdc118597196a0b32",
  "aes_dec:3243f6a8885a308d313198a2e0370734",
  "clmul0:0000000000000000:0000000000000000",
  "clmul1:123456789abcdef0:0000000000000000",
  "clmul2:0000000000000000:4000000000000000",
  "clmul3:000000000000000f:0000000000000000",
  "clmul4:40a0789828c810f0:00e038d8688850b0",
  "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  "ct:true,false,30,60,42,99",
  "",
].join("\n");

test("AES-128, clmul64, SHA-256 intrinsics and constant-time helpers execute natively in debug and release", () => {
  same(
    compileAndRun(AES_AND_CLMUL_AND_SHA_SRC, false),
    EXPECTED_CRYPTO_OUT,
    "debug execution",
  );
  same(
    compileAndRun(AES_AND_CLMUL_AND_SHA_SRC, true),
    EXPECTED_CRYPTO_OUT,
    "release execution",
  );
});

const IR_EXERCISE_SRC = `
import {
  aesEnc,
  aesEncLast,
  aesDec,
  aesDecLast,
  aesImc,
  clmul64,
  sha256Hash,
  sha256Hash2,
  sha256Schedule0,
  sha256Schedule1,
  ctSelect,
} from "std:crypto_intrinsics";

export function exercise(
  s: u8x16,
  k: u8x16,
  a: u64,
  b: u64,
  h: u32x4,
  h2: u32x4,
  wk: u32x4,
  cond: boolean,
): u64 {
  const e1 = aesEnc(s, k);
  const e2 = aesEncLast(e1, k);
  const d1 = aesDec(e2, aesImc(k));
  const d2 = aesDecLast(d1, k);
  const p = clmul64(a, b);
  const sh1 = sha256Hash(h, h2, wk);
  const sh2 = sha256Hash2(h2, h, wk);
  const su0 = sha256Schedule0(sh1, sh2);
  const su1 = sha256Schedule1(su0, sh1, sh2);
  const sel = ctSelect(cond, a, b);
  return sel ^ (d2.toArray()[0]! as u64) ^ p.toArray()[0]! ^ (su1.toArray()[0]! as u64);
}

function main(): void {
  const r = exercise(
    u8x16.splat(1),
    u8x16.splat(2),
    3,
    4,
    u32x4.splat(5),
    u32x4.splat(6),
    u32x4.splat(7),
    true,
  );
  console.log(r);
}
`;

test("LLVM IR emits arm64 crypto intrinsics, target-features, and ctSelect value barrier", () => {
  const ir = emitIr(IR_EXERCISE_SRC, true, "aarch64-apple-darwin");
  assert(ir.includes("@llvm.aarch64.crypto.aese"), "expected aese intrinsic");
  assert(ir.includes("@llvm.aarch64.crypto.aesmc"), "expected aesmc intrinsic");
  assert(ir.includes("@llvm.aarch64.crypto.aesd"), "expected aesd intrinsic");
  assert(ir.includes("@llvm.aarch64.crypto.aesimc"), "expected aesimc intrinsic");
  assert(ir.includes("@llvm.aarch64.neon.pmull64"), "expected pmull64 intrinsic");
  assert(ir.includes("@llvm.aarch64.crypto.sha256h("), "expected sha256h intrinsic");
  assert(ir.includes("@llvm.aarch64.crypto.sha256h2("), "expected sha256h2 intrinsic");
  assert(ir.includes("@llvm.aarch64.crypto.sha256su0("), "expected sha256su0 intrinsic");
  assert(ir.includes("@llvm.aarch64.crypto.sha256su1("), "expected sha256su1 intrinsic");
  assert(
    ir.includes('"target-features"="+aes,+sha2"'),
    "expected arm64 target-features attribute",
  );
  assert(
    ir.includes('call i64 asm "", "=r,0"'),
    "expected inline-asm value barrier in ctSelect",
  );
});

test("LLVM IR emits x86-64 crypto intrinsics and target-features when targeting x86_64", () => {
  const ir = emitIr(IR_EXERCISE_SRC, true, "x86_64-unknown-linux-gnu");
  assert(ir.includes("@llvm.x86.aesni.aesenc("), "expected aesenc intrinsic");
  assert(ir.includes("@llvm.x86.aesni.aesenclast("), "expected aesenclast intrinsic");
  assert(ir.includes("@llvm.x86.aesni.aesdec("), "expected aesdec intrinsic");
  assert(ir.includes("@llvm.x86.aesni.aesdeclast("), "expected aesdeclast intrinsic");
  assert(ir.includes("@llvm.x86.aesni.aesimc("), "expected aesimc intrinsic");
  assert(ir.includes("@llvm.x86.pclmulqdq("), "expected pclmulqdq intrinsic");
  assert(ir.includes("@llvm.x86.sha256rnds2("), "expected sha256rnds2 intrinsic");
  assert(ir.includes("@llvm.x86.sha256msg1("), "expected sha256msg1 intrinsic");
  assert(ir.includes("@llvm.x86.sha256msg2("), "expected sha256msg2 intrinsic");
  assert(
    ir.includes('"target-features"="+aes,+pclmul,+sha,+sse4.1"'),
    "expected x86-64 target-features attribute",
  );
});

test("arm64 native IR reader cleanly refuses crypto intrinsics so dev builds fall back to clang", () => {
  const ir = emitIr(IR_EXERCISE_SRC, false, "aarch64-apple-darwin");
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-crypto-refuse-"));
    try {
      const run = spawnSync(
        fishcPath(),
        ["native-object", "-o", join(dir, "unit.o")],
        { input: ir },
      );
      assert(
        run.status === 3,
        `expected native-object refusal status 3, got ${run.status ?? -1}`,
      );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `io error: ${e.message}`);
  }
});

test("@constantTime rejects secret-dependent branches, loops, switches, matches, short-circuits, indexing, division, and non-ct calls", () => {
  const badIf = checkError(`
@constantTime
function f(secret: u64, other: u64): u64 {
  if (secret === 0) return other;
  return secret;
}
function main(): void { f(1, 2); }
`);
  assert(badIf !== undefined && badIf!.code === "E0610", "expected E0610 for secret if");

  const badTernary = checkError(`
@constantTime
function f(secret: u64): u64 {
  return secret > 0 ? 1 : 2;
}
function main(): void { f(1); }
`);
  assert(badTernary !== undefined && badTernary!.code === "E0610", "expected E0610 for secret ternary");

  const badWhile = checkError(`
@constantTime
function f(secret: u64): u64 {
  let x = secret;
  while (x > 0) { x = x - 1; }
  return x;
}
function main(): void { f(1); }
`);
  assert(badWhile !== undefined && badWhile!.code === "E0610", "expected E0610 for secret while");

  const badFor = checkError(`
@constantTime
function f(secret: usize): usize {
  let s: usize = 0;
  for (let i: usize = 0; i < secret; i++) { s = s + i; }
  return s;
}
function main(): void { f(4); }
`);
  assert(badFor !== undefined && badFor!.code === "E0610", "expected E0610 for secret for");

  const badSwitch = checkError(`
@constantTime
function f(secret: u32): u32 {
  switch (secret) {
    case 0: return 1;
    default: return 2;
  }
}
function main(): void { f(0); }
`);
  assert(badSwitch !== undefined && badSwitch!.code === "E0610", "expected E0610 for secret switch");

  const badShortCircuit = checkError(`
@constantTime
function f(a: u64, b: u64): boolean {
  return a === 0 && b === 0;
}
function main(): void { f(0, 0); }
`);
  assert(badShortCircuit !== undefined && badShortCircuit!.code === "E0610", "expected E0610 for secret &&");

  const badIndex = checkError(`
@constantTime
function f(table: Ref<u8[]>, secretIdx: usize): u8 {
  return table[secretIdx]!;
}
function main(): void {
  const t: u8[] = [1, 2, 3, 4];
  f(t, 2);
}
`);
  assert(badIndex !== undefined && badIndex!.code === "E0610", "expected E0610 for secret index");

  const badDiv = checkError(`
@constantTime
function f(secret: u64): u64 {
  return secret / 3;
}
function main(): void { f(9); }
`);
  assert(badDiv !== undefined && badDiv!.code === "E0610", "expected E0610 for secret division");

  const badMod = checkError(`
@constantTime
function f(secret: u64): u64 {
  return secret % 5;
}
function main(): void { f(9); }
`);
  assert(badMod !== undefined && badMod!.code === "E0610", "expected E0610 for secret modulo");

  const badCall = checkError(`
function leak(x: u64): u64 {
  if (x === 0) return 1;
  return 2;
}
@constantTime
function f(secret: u64): u64 {
  return leak(secret);
}
function main(): void { f(1); }
`);
  assert(badCall !== undefined && badCall!.code === "E0610", "expected E0610 for calling non-ct function with secret");

  const badArg = checkError(`
@constantTime("yes")
function f(x: u64): u64 { return x; }
function main(): void { f(1); }
`);
  assert(badArg !== undefined && badArg!.code === "E1104", "expected E1104 for @constantTime with args");
});

test("@constantTime accepts branchless code, ct helpers, crypto intrinsics, and class methods", () => {
  const ok = checkError(`
import { aesEnc, ctSelect, declassify } from "std:crypto_intrinsics";

@constantTime
function helper(a: u64, b: u64): u64 {
  return ctSelect(a === b, a ^ b, a.wrappingAdd(b));
}

class Cipher {
  key: u8x16;
  constructor(k: u8x16) {
    this.key = k;
  }
  @constantTime
  round(block: u8x16): u8x16 {
    return aesEnc(block, this.key);
  }
}

@constantTime
function run(a: Ref<u8[]>, b: Ref<u8[]>, pubLen: usize): u64 {
  const n = declassify(pubLen);
  let acc: u64 = 0;
  for (let i: usize = 0; i < n; i++) {
    acc = helper(acc, (a[i]! ^ b[i]!) as u64);
  }
  return acc;
}

function main(): void {
  const x: u8[] = [1, 2, 3];
  const y: u8[] = [1, 2, 4];
  run(x, y, 3);
  const c = new Cipher(u8x16.splat(0));
  c.round(u8x16.splat(1));
}
`);
  assert(ok === undefined, `expected clean check, got: ${ok?.message ?? ""}`);
});

test("ctSelect lowers i128/u128 and integer SIMD vectors branchlessly and executes natively", () => {
  const src = `
import { ctSelect } from "std:crypto_intrinsics";

@constantTime
function pickVec(cond: boolean, a: u32x4, b: u32x4): u32x4 {
  return ctSelect(cond, a, b);
}

@constantTime
function pickWide(cond: boolean, a: u128, b: u128): u128 {
  return ctSelect(cond, a, b);
}

function main(): void {
  const v1 = u32x4.make(1, 2, 3, 4);
  const v2 = u32x4.make(10, 20, 30, 40);
  const rt = pickVec(true, v1, v2).toArray();
  const rf = pickVec(false, v1, v2).toArray();
  const w1: u128 = ((0x1111222233334444 as u128) << (64 as u128)) | (0x5555666677778888 as u128);
  const w2: u128 = ((0x2222333344445555 as u128) << (64 as u128)) | (0x6666777711112222 as u128);
  const wt = pickWide(true, w1, w2);
  const wf = pickWide(false, w1, w2);
  console.log(\`vec:\${rt[0]!},\${rt[3]!},\${rf[0]!},\${rf[3]!}\`);
  console.log(\`wide:\${wt === w1},\${wf === w2}\`);
}
`;
  const expected = "vec:1,4,10,40\nwide:true,true\n";
  same(compileAndRun(src, false), expected, "debug SIMD/u128 ctSelect");
  same(compileAndRun(src, true), expected, "release SIMD/u128 ctSelect");
  const ir = emitIr(src, true, "aarch64-apple-darwin");
  assert(
    ir.includes("shufflevector <4 x i32>") && ir.includes('call i32 asm "", "=r,0"'),
    "expected barriered SIMD mask splat for u32x4 ctSelect",
  );
  assert(
    ir.includes("sext i64") && ir.includes("to i128"),
    "expected barriered i128 mask for u128 ctSelect",
  );
});

test("@constantTime rejects non-scalar ctSelect, secret-capturing closures, Mut out-param leaks, and struct .length", () => {
  const badSelect = checkError(`
import { ctSelect } from "std:crypto_intrinsics";
class Box {
  x: u64;
  constructor(x: u64) { this.x = x; }
}
@constantTime
function f(secret: boolean, a: Box, b: Box): Box {
  return ctSelect(secret, a, b);
}
function main(): void { f(true, new Box(1), new Box(2)); }
`);
  assert(
    badSelect !== undefined && badSelect!.code === "E0610",
    `expected E0610 for ctSelect on struct with secret condition, got ${badSelect?.code ?? "none"}: ${badSelect?.message ?? ""}`,
  );

  const badClosure = checkError(`
@constantTime
function f(secret: u64): u64 {
  const leak = () => {
    if (secret === 0) return 1 as u64;
    return 2 as u64;
  };
  return leak();
}
function main(): void { f(1); }
`);
  assert(
    badClosure !== undefined && badClosure!.code === "E0610",
    "expected E0610 for closure capturing secret inside @constantTime",
  );

  const badOutParam = checkError(`
@constantTime
function writeSecret(out: Mut<u8[]>, secret: u8): void {
  out[0] = secret;
}
@constantTime
function f(secret: u8): u8 {
  let buf: u8[] = [0];
  writeSecret(buf, secret);
  if (buf[0]! === 0) return 1;
  return 2;
}
function main(): void { f(5); }
`);
  assert(
    badOutParam !== undefined && badOutParam!.code === "E0610",
    "expected E0610 for branching on Mut<u8[]> out-param tainted by @constantTime helper",
  );

  const badStructLength = checkError(`
type SecretSpan = { length: usize };
@constantTime
function f(s: SecretSpan): usize {
  if (s.length > 0) return 1;
  return 0;
}
function main(): void { f({ length: 1 }); }
`);
  assert(
    badStructLength !== undefined && badStructLength!.code === "E0610",
    "expected E0610 for branching on secret struct .length field",
  );
});

