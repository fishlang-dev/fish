// Unit tests for bit intrinsics (clz, ctz, popcount, bswap, rotl, rotr) across every integer
// width and branch hints (likely, unlikely, assume): typechecking, error diagnostics, LLVM IR
// emission, comptime evaluation, native execution in debug and release modes, and arm64 lowering.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { Lowering } from "../../src/arm64.fsh";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { Ir } from "../../src/irread.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { parse } from "../../src/parser.fsh";
import { same } from "./support.fsh";

function checkError(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", e.message, 0, 0);
  }
  return undefined;
}

function emitIr(src: string, release: boolean): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "bit_intrinsics_test.fsh",
      release,
      panic: "unwind",
      keep: false,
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
    const dir = mkdtempSync(join(tmpdir(), "fish-bit-intrinsics-"));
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

const ALL_WIDTHS_SRC = `
function main(): void {
  const z8: u8 = 0;
  const one8: u8 = 1;
  const msb8: u8 = 0x80;
  const all8: u8 = 0xff;
  const s8: i8 = -1;
  const s8min: i8 = -128;
  console.log(\`u8:\${clz(z8)},\${ctz(z8)},\${popcount(z8)},\${clz(one8)},\${ctz(msb8)},\${popcount(all8)},\${bswap(msb8)},\${rotl(msb8, 1)},\${rotr(one8, 1)},\${rotl(msb8, 0)},\${rotl(msb8, 8)},\${rotl(msb8, 9)}\`);
  console.log(\`i8:\${s8.clz()},\${s8.ctz()},\${s8.popcount()},\${s8min.clz()},\${s8min.ctz()},\${s8min.bswap()},\${s8min.rotl(1)},\${s8min.rotr(1)}\`);

  const z16: u16 = 0;
  const v16: u16 = 0x1234;
  const s16: i16 = -1;
  console.log(\`u16:\${clz(z16)},\${ctz(z16)},\${popcount(v16)},\${bswap(v16)},\${rotl(v16, 4)},\${rotr(v16, 4)},\${v16.rotl(16)},\${v16.rotr(20)}\`);
  console.log(\`i16:\${s16.clz()},\${s16.ctz()},\${s16.popcount()},\${bswap(s16)}\`);

  const z32: u32 = 0;
  const v32: u32 = 0x12345678;
  const s32: i32 = -1;
  console.log(\`u32:\${clz(z32)},\${ctz(z32)},\${popcount(v32)},\${bswap(v32)},\${rotl(v32, 4)},\${rotr(v32, 4)},\${v32.rotl(32)},\${v32.rotl(36)}\`);
  console.log(\`i32:\${s32.clz()},\${s32.ctz()},\${s32.popcount()},\${bswap(s32)}\`);

  const z64: u64 = 0;
  const one64: u64 = 1;
  const s64: i64 = -1;
  console.log(\`u64:\${clz(z64)},\${ctz(z64)},\${popcount(one64)},\${bswap(one64)},\${rotl(one64, 63)},\${rotr(one64, 1)},\${one64.rotl(64)},\${one64.rotl(65)}\`);
  console.log(\`i64:\${s64.clz()},\${s64.ctz()},\${s64.popcount()},\${bswap(s64)}\`);

  const zi: isize = 0;
  const oi: isize = 1;
  const zu: usize = 0;
  const ou: usize = 1;
  console.log(\`size:\${clz(zi)},\${ctz(zi)},\${oi.bswap()},\${clz(zu)},\${ctz(zu)},\${ou.rotl(1)},\${ou.rotr(1)}\`);
}
`;

const EXPECTED_ALL_WIDTHS = [
  "u8:8,8,0,7,7,8,128,1,128,128,128,1",
  "i8:0,0,8,0,7,-128,1,64",
  "u16:16,16,5,13330,9025,16675,4660,16675",
  "i16:0,0,16,-1",
  "u32:32,32,13,2018915346,591751041,2166572391,305419896,591751041",
  "i32:0,0,32,-1",
  "u64:64,64,1,72057594037927936,9223372036854775808,9223372036854775808,1,2",
  "i64:0,0,64,-1",
  "size:64,64,72057594037927936,64,64,2,9223372036854775808",
  "",
].join("\n");

test("bit intrinsics execute identically in debug and release across all integer widths", () => {
  same(
    compileAndRun(ALL_WIDTHS_SRC, false),
    EXPECTED_ALL_WIDTHS,
    "debug execution",
  );
  same(
    compileAndRun(ALL_WIDTHS_SRC, true),
    EXPECTED_ALL_WIDTHS,
    "release execution",
  );
});

test("LLVM IR emits the expected intrinsics for bit ops and branch hints", () => {
  const src = `
function exercise(a: u8, b: u16, c: u32, d: u64, cond: boolean): u64 {
  unsafe {
    assume(cond);
  }
  const t = likely(cond) && !unlikely(!cond);
  const r0 = clz(a) + ctz(b) + popcount(c) + clz(d);
  const r1 = (bswap(a) as u64) + (bswap(b) as u64) + (bswap(c) as u64) + bswap(d);
  const r2 = (rotl(b, 3) as u64) + (rotr(c, 5) as u64) + rotl(d, 7) + rotr(d, 9);
  return (t ? 1 : 0) + (r0 as u64) + r1 + r2;
}
function main(): void {
  console.log(exercise(1, 2, 3, 4, true));
}
`;
  const ir = emitIr(src, false);
  assert(ir.includes("@llvm.ctlz.i8("), "missing llvm.ctlz.i8");
  assert(ir.includes("@llvm.cttz.i16("), "missing llvm.cttz.i16");
  assert(ir.includes("@llvm.ctpop.i32("), "missing llvm.ctpop.i32");
  assert(ir.includes("@llvm.ctlz.i64("), "missing llvm.ctlz.i64");
  assert(!ir.includes("@llvm.bswap.i8"), "i8 bswap must be identity");
  assert(ir.includes("@llvm.bswap.i16("), "missing llvm.bswap.i16");
  assert(ir.includes("@llvm.bswap.i32("), "missing llvm.bswap.i32");
  assert(ir.includes("@llvm.bswap.i64("), "missing llvm.bswap.i64");
  assert(ir.includes("@llvm.fshl.i16("), "missing llvm.fshl.i16");
  assert(ir.includes("@llvm.fshr.i32("), "missing llvm.fshr.i32");
  assert(ir.includes("@llvm.fshl.i64("), "missing llvm.fshl.i64");
  assert(ir.includes("@llvm.fshr.i64("), "missing llvm.fshr.i64");
  assert(
    ir.includes("call i1 @llvm.expect.i1(") && ir.includes(", i1 true)"),
    "missing llvm.expect.i1 true",
  );
  assert(
    ir.includes("call i1 @llvm.expect.i1(") && ir.includes(", i1 false)"),
    "missing llvm.expect.i1 false",
  );
  assert(ir.includes("call void @llvm.assume(i1 "), "missing llvm.assume");
});

test("branch hints likely, unlikely, and assume run in debug and release", () => {
  const src = `
function branchy(n: i64): i64 {
  unsafe {
    assume(n >= 0);
  }
  if (likely(n > 10)) return n + 1;
  if (unlikely(n === 0)) return 99;
  return n * 2;
}
function main(): void {
  console.log(\`\${branchy(20)} \${branchy(0)} \${branchy(5)}\`);
}
`;
  same(compileAndRun(src, false), "21 99 10\n", "branch hints debug");
  same(compileAndRun(src, true), "21 99 10\n", "branch hints release");
});

test("comptime evaluates bit intrinsics and branch hints", () => {
  const src = `
function calcBits(): u32 {
  return clz(0 as u8) + ctz(0 as u16) + popcount(0x55 as u8);
}
function calcSwap(): u32 {
  return (0x12345678 as u32).bswap();
}
function calcRotl(): u8 {
  return (0x81 as u8).rotl(1);
}
function calcRotr(): u8 {
  return (0x03 as u8).rotr(1);
}
function calcHint(): boolean {
  return likely(true) && !unlikely(false);
}
function main(): void {
  const a: u32 = comptime calcBits();
  const b: u32 = comptime calcSwap();
  const c: u8 = comptime calcRotl();
  const d: u8 = comptime calcRotr();
  const e: boolean = comptime calcHint();
  console.log(\`\${a} \${b} \${c} \${d} \${e}\`);
}
`;
  same(compileAndRun(src, false), "28 2018915346 3 129 true\n", "comptime");
});

test("diagnostics: assume requires unsafe, hints require boolean, bit ops require integer", () => {
  const eAssume = checkError("function main(): void { assume(true); }\n");
  assert(eAssume !== undefined, "assume outside unsafe must fail");
  same(eAssume!.code, "E1001", "assume outside unsafe error code");

  const eLikely = checkError(
    "function main(): void { const x = likely(1); console.log(x); }\n",
  );
  assert(eLikely !== undefined, "likely(1) must fail");
  same(eLikely!.code, "E0111", "likely non-boolean error code");

  const eUnlikely = checkError(
    "function main(): void { const x = unlikely(\"yes\"); console.log(x); }\n",
  );
  assert(eUnlikely !== undefined, "unlikely(string) must fail");
  same(eUnlikely!.code, "E0111", "unlikely non-boolean error code");

  const eBitFloat = checkError(
    "function main(): void { const x: f64 = 1.0; console.log(clz(x)); }\n",
  );
  assert(eBitFloat !== undefined, "clz(f64) must fail");
  same(eBitFloat!.code, "E0111", "clz float error code");

  const eRotArity = checkError(
    "function main(): void { const x: u32 = 1; console.log(rotl(x)); }\n",
  );
  assert(eRotArity !== undefined, "rotl(x) missing amount must fail");
  same(eRotArity!.code, "E0504", "rotl arity error code");

  // Local declarations shadow global builtins cleanly.
  const eShadow = checkError(
    "function assume(x: i64): i64 { return x + 1; }\nfunction main(): void { console.log(assume(41)); }\n",
  );
  assert(
    eShadow === undefined,
    `shadowing assume should succeed, got: ${eShadow?.message ?? ""}`,
  );
});

test("arm64 native backend lowers ctlz, cttz, ctpop, bswap, fshl, fshr, expect, and assume", () => {
  const ir = [
    "define i64 @bits(i8 %a, i16 %b, i32 %c, i64 %d, i1 %cond) {",
    "entry:",
    "  call void @llvm.assume(i1 %cond)",
    "  %h1 = call i1 @llvm.expect.i1(i1 %cond, i1 true)",
    "  %h2 = call i1 @llvm.expect.i1(i1 %h1, i1 false)",
    "  %z8 = call i8 @llvm.ctlz.i8(i8 %a, i1 false)",
    "  %t16 = call i16 @llvm.cttz.i16(i16 %b, i1 false)",
    "  %p32 = call i32 @llvm.ctpop.i32(i32 %c)",
    "  %s64 = call i64 @llvm.bswap.i64(i64 %d)",
    "  %rl8 = call i8 @llvm.fshl.i8(i8 %a, i8 %a, i8 1)",
    "  %rr16 = call i16 @llvm.fshr.i16(i16 %b, i16 %b, i16 3)",
    "  %rl32 = call i32 @llvm.fshl.i32(i32 %c, i32 %c, i32 5)",
    "  %rr64 = call i64 @llvm.fshr.i64(i64 %d, i64 %d, i64 7)",
    "  %rl64 = call i64 @llvm.fshl.i64(i64 %d, i64 %d, i64 9)",
    "  %x1 = zext i8 %z8 to i64",
    "  %x2 = zext i16 %t16 to i64",
    "  %x3 = zext i32 %p32 to i64",
    "  %x4 = zext i8 %rl8 to i64",
    "  %x5 = zext i16 %rr16 to i64",
    "  %x6 = zext i32 %rl32 to i64",
    "  %x7 = zext i1 %h2 to i64",
    "  %sum0 = add i64 %x1, %x2",
    "  %sum1 = add i64 %sum0, %x3",
    "  %sum2 = add i64 %sum1, %s64",
    "  %sum3 = add i64 %sum2, %x4",
    "  %sum4 = add i64 %sum3, %x5",
    "  %sum5 = add i64 %sum4, %x6",
    "  %sum6 = add i64 %sum5, %rr64",
    "  %sum7 = add i64 %sum6, %rl64",
    "  %sum8 = add i64 %sum7, %x7",
    "  ret i64 %sum8",
    "}",
    "declare void @llvm.assume(i1)",
    "declare i1 @llvm.expect.i1(i1, i1)",
    "declare i8 @llvm.ctlz.i8(i8, i1)",
    "declare i16 @llvm.cttz.i16(i16, i1)",
    "declare i32 @llvm.ctpop.i32(i32)",
    "declare i64 @llvm.bswap.i64(i64)",
    "declare i8 @llvm.fshl.i8(i8, i8, i8)",
    "declare i16 @llvm.fshr.i16(i16, i16, i16)",
    "declare i32 @llvm.fshl.i32(i32, i32, i32)",
    "declare i64 @llvm.fshr.i64(i64, i64, i64)",
    "declare i64 @llvm.fshl.i64(i64, i64, i64)",
    "",
  ].join("\n");
  let read = new Ir(new TextEncoder().encode(ir));
  const lines = read.scan();
  let low = new Lowering(read);
  low.unit(lines.defines);
  assert(low.code.words.length > 0, "expected lowered arm64 instructions");
});
