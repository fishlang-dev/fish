// Unit tests for the pure-Fish LLVM 15+ bitcode writer (src/bitcode.fsh):
// bitstream primitives, high-level module/function/debug-info emission,
// IR-to-bitcode conversion, and end-to-end compilation + execution via clang.
import { spawnSync, which } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  abbrevBlob,
  abbrevLit,
  BC_MAGIC_0,
  BC_MAGIC_1,
  BC_MAGIC_2,
  BC_MAGIC_3,
  BitcodeModuleBuilder,
  BitWriter,
  CAST_SITOFP,
  CAST_TRUNC,
  emitBitcodeModule,
  encodeAlign,
  encodeChar6,
  encodeSignedVbr,
  FCMP_OGT,
  ICMP_SLT,
  irToBitcode,
  LINKAGE_EXTERNAL,
  LINKAGE_PRIVATE,
  STRTAB_BLOB,
} from "../../src/bitcode.fsh";
import { fishc, same, write } from "./support.fsh";

function readU32LE(buf: Ref<u8[]>, off: usize): u64 {
  const b0 = buf[off]! as u64;
  const b1 = buf[off + 1]! as u64;
  const b2 = buf[off + 2]! as u64;
  const b3 = buf[off + 3]! as u64;
  return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

function runCmd(
  exe: string,
  args: string[],
): { code: i64; stdout: string; stderr: string } {
  const res = spawnSync(exe, args);
  const err = res.error;
  if (err !== null) assert(false, `failed to spawn ${exe}: ${err.message}`);
  const dec = new TextDecoder();
  return {
    code: res.status ?? -1,
    stdout: dec.decode(res.stdout),
    stderr: dec.decode(res.stderr),
  };
}

function makeTempDir(prefix: string): string {
  try {
    return mkdtempSync(join(tmpdir(), prefix));
  } catch (e) {
    assert(false, `mkdtempSync failed: ${e.message}`);
    return "";
  }
}

function writeBytes(path: string, data: Ref<u8[]>): void {
  try {
    writeFileSync(path, data.slice());
  } catch (e) {
    assert(false, `writeFileSync(${path}) failed: ${e.message}`);
  }
}

function removeDir(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_) {}
}

test("bitstream primitives: magic, VBR6, signed VBR, char6, align32, and block backpatching", () => {
  // Magic header
  let w = new BitWriter();
  w.writeMagic();
  const magic = w.finish();
  same(`${magic.length}`, "4", "magic length");
  assert(
    magic[0]! === BC_MAGIC_0 &&
      magic[1]! === BC_MAGIC_1 &&
      magic[2]! === BC_MAGIC_2 &&
      magic[3]! === BC_MAGIC_3,
    "BC\\xc0\\xde magic bytes",
  );

  // VBR6: 0..31 fits in 6 bits (continuation bit 0), 32 needs 12 bits (0b100000 then 0b000001)
  let vw = new BitWriter();
  vw.writeVbr6(31);
  same(`${vw.bitOffset()}`, "6", "vbr6(31) is 6 bits");
  vw.writeVbr6(32);
  same(`${vw.bitOffset()}`, "18", "vbr6(32) adds 12 bits");
  vw.align32();
  same(`${vw.bitOffset()}`, "32", "align32 pads to 32-bit boundary");
  const vbytes = vw.finish();
  same(`${vbytes.length}`, "4", "aligned VBR6 buffer is 4 bytes");
  const word = readU32LE(vbytes, 0);
  // bits 0..5 = 31 (0x1f), bits 6..11 = 0x20 (32 -> low 5 bits 0 + cont bit 1), bits 12..17 = 1
  const expectedWord: u64 = 31 | (0x20 << 6) | (1 << 12);
  same(`${word}`, `${expectedWord}`, "exact VBR6 bit packing");

  // Signed VBR encoding (including i64 minimum without overflow)
  same(`${encodeSignedVbr(0)}`, "0", "svbr(0)");
  same(`${encodeSignedVbr(1)}`, "2", "svbr(1)");
  same(`${encodeSignedVbr(-1)}`, "3", "svbr(-1)");
  same(`${encodeSignedVbr(42)}`, "84", "svbr(42)");
  same(`${encodeSignedVbr(-42)}`, "85", "svbr(-42)");
  const i64Min: i64 = (-9223372036854775807 as i64) - 1;
  same(`${encodeSignedVbr(i64Min)}`, "1", "svbr(INT64_MIN) wraps mag<<1 | 1 without overflow");

  // Char6 alphabet
  same(`${encodeChar6(97)}`, "0", "char6 'a'");
  same(`${encodeChar6(122)}`, "25", "char6 'z'");
  same(`${encodeChar6(65)}`, "26", "char6 'A'");
  same(`${encodeChar6(90)}`, "51", "char6 'Z'");
  same(`${encodeChar6(48)}`, "52", "char6 '0'");
  same(`${encodeChar6(57)}`, "61", "char6 '9'");
  same(`${encodeChar6(46)}`, "62", "char6 '.'");
  same(`${encodeChar6(95)}`, "63", "char6 '_'");
  same(`${encodeChar6(33)}`, "-1", "char6 '!' invalid");

  // Alignment encoding
  same(`${encodeAlign(0)}`, "0", "align 0");
  same(`${encodeAlign(1)}`, "1", "align 1");
  same(`${encodeAlign(4)}`, "3", "align 4");
  same(`${encodeAlign(8)}`, "4", "align 8");
  same(`${encodeAlign(16)}`, "5", "align 16");

  // Nested ENTER_SUBBLOCK / END_BLOCK backpatching + DEFINE_ABBREV + blob
  let bw = new BitWriter();
  bw.writeMagic();
  bw.enterSubblock(8, 3);
  const outerLenOff = bw.blockStack[0]!.lenByteOffset;
  bw.enterSubblock(23, 3);
  const innerLenOff = bw.blockStack[1]!.lenByteOffset;
  bw.defineAbbrev([abbrevLit(STRTAB_BLOB as u64), abbrevBlob()]);
  bw.emitBlobRecord(4, new TextEncoder().encode("hello_world"));
  bw.endBlock();
  const innerWords = readU32LE(bw.bytes, innerLenOff);
  assert(innerWords > 0, "inner block word count backpatched");
  bw.endBlock();
  const outerWords = readU32LE(bw.bytes, outerLenOff);
  assert(outerWords > innerWords, "outer block word count covers inner block");
  const out = bw.finish();
  same(`${out.length % 4}`, "0", "bitstream ends on 32-bit word boundary");
});

test("emitBitcodeModule compiles with clang and executes arithmetic, globals, strings, structs, arrays, loops, calls, and debug metadata", () => {
  const bc = emitBitcodeModule((m) => {
    m.setSourceFilename("bc_test.fsh");
    m.enableDebugInfo("bc_test.fsh", "/tmp", "fishc-test");

    const i8 = m.i8Type();
    const i32 = m.i32Type();
    const i64 = m.i64Type();
    const f64t = m.doubleType();
    const ptr = m.ptrType(0);

    // Named struct %Pair = type { i64, double }
    const pairTy = m.namedStructType("Pair", [i64, f64t], false);
    // Global array [4 x i64] = [10, 20, 30, 40]
    const arr4Ty = m.arrayType(4, i64);
    const arrInit = m.constData(arr4Ty, [10, 20, 30, 40]);
    const gArr = m.addGlobal("nums", arr4Ty, true, arrInit, LINKAGE_PRIVATE, 8, 1);

    // Global mutable counter: @counter = global i64 5, align 8
    const gCounterInit = m.constInt(i64, 5);
    const gCounter = m.addGlobal("counter", i64, false, gCounterInit, LINKAGE_EXTERNAL, 8, 0);

    // Format string: "sum=%lld pair=(%lld,%.1f)\n\0"
    const fmtInit = m.constCString("sum=%lld pair=(%lld,%.1f)\n");
    const fmtLen = "sum=%lld pair=(%lld,%.1f)\n".length + 1;
    const fmtTy = m.arrayType(fmtLen as i64, i8);
    const gFmt = m.addGlobal("fmt", fmtTy, true, fmtInit, LINKAGE_PRIVATE, 1, 1);

    // declare i32 @printf(ptr, ...)
    const printfTy = m.funcType(i32, [ptr], true);
    const fnPrintf = m.declareFunction("printf", printfTy, LINKAGE_EXTERNAL);

    // define i64 @sum_arr(i64 %n): loop over @nums[0..n) using PHI nodes (with forward ref!)
    const sumTy = m.funcType(i64, [i64], false);
    const fnSum = m.defineFunction("sum_arr", sumTy, LINKAGE_EXTERNAL);
    const spSum = m.addSubprogram(fnSum, "sum_arr", 10, 10);
    {
      const fIdx = m.funcIndex(fnSum);
      const entry = m.functions[fIdx]!.newBlock("entry");
      const loop = m.functions[fIdx]!.newBlock("loop");
      const body = m.functions[fIdx]!.newBlock("body");
      const done = m.functions[fIdx]!.newBlock("done");

      m.functions[fIdx]!.setDebugLoc(11, 1, spSum);
      const n = m.functions[fIdx]!.param(0);
      const c0 = m.functions[fIdx]!.constInt(i64, 0);
      const c1 = m.functions[fIdx]!.constInt(i64, 1);

      m.functions[fIdx]!.positionAt(entry);
      m.functions[fIdx]!.br(loop);

      m.functions[fIdx]!.positionAt(loop);
      const idxPhi = m.functions[fIdx]!.phi(i64, [c0], [entry]);
      const accPhi = m.functions[fIdx]!.phi(i64, [c0], [entry]);
      const cond = m.functions[fIdx]!.icmp(ICMP_SLT, idxPhi, n);
      m.functions[fIdx]!.condBr(cond, body, done);

      m.functions[fIdx]!.positionAt(body);
      m.functions[fIdx]!.setDebugLoc(14, 3, spSum);
      const elemPtr = m.functions[fIdx]!.gep(arr4Ty, gArr, [c0, idxPhi], true);
      const elem = m.functions[fIdx]!.load(i64, elemPtr, 8, false);
      const nextAcc = m.functions[fIdx]!.add(i64, accPhi, elem);
      const nextIdx = m.functions[fIdx]!.add(i64, idxPhi, c1);
      m.functions[fIdx]!.addPhiIncoming(idxPhi, nextIdx, body);
      m.functions[fIdx]!.addPhiIncoming(accPhi, nextAcc, body);
      m.functions[fIdx]!.br(loop);

      m.functions[fIdx]!.positionAt(done);
      m.functions[fIdx]!.setDebugLoc(18, 1, spSum);
      m.functions[fIdx]!.ret(accPhi);
    }

    // define i32 @main(): calls @sum_arr(4), updates @counter, builds %Pair with float math, calls @printf
    const mainTy = m.funcType(i32, [], false);
    const fnMain = m.defineFunction("main", mainTy, LINKAGE_EXTERNAL);
    const spMain = m.addSubprogram(fnMain, "main", 22, 22);
    {
      const fIdx = m.funcIndex(fnMain);
      const entry = m.functions[fIdx]!.newBlock("entry");
      m.functions[fIdx]!.positionAt(entry);
      m.functions[fIdx]!.setDebugLoc(23, 1, spMain);

      const c0 = m.functions[fIdx]!.constInt(i64, 0);
      const c4 = m.functions[fIdx]!.constInt(i64, 4);
      const c3 = m.functions[fIdx]!.constInt(i64, 3);
      const f25 = m.functions[fIdx]!.constDouble(f64t, 2.5);
      const f0 = m.functions[fIdx]!.constDouble(f64t, 0.0);

      // sum = sum_arr(4) = 100
      const s = m.functions[fIdx]!.call(sumTy, false, fnSum, [c4]);

      // counter = counter + 3 (5 + 3 = 8), stored in stack alloca and reloaded
      const cur = m.functions[fIdx]!.load(i64, gCounter, 8, false);
      const next = m.functions[fIdx]!.add(i64, cur, c3);
      m.functions[fIdx]!.store(next, gCounter, 8, false);
      const slot = m.functions[fIdx]!.alloca(i64, 8);
      const reloadedG = m.functions[fIdx]!.load(i64, gCounter, 8, false);
      m.functions[fIdx]!.store(reloadedG, slot, 8, false);
      const slotVal = m.functions[fIdx]!.load(i64, slot, 8, false);

      // float math: -(-((double)slotVal + 2.5)) = 10.5
      const asDbl = m.functions[fIdx]!.cast(CAST_SITOFP, slotVal, f64t);
      const addedF = m.functions[fIdx]!.fadd(f64t, asDbl, f25);
      const negF = m.functions[fIdx]!.fneg(f64t, addedF);
      const posF = m.functions[fIdx]!.fneg(f64t, negF);
      const isPos = m.functions[fIdx]!.fcmp(FCMP_OGT, posF, f0);
      const chosenF = m.functions[fIdx]!.select(isPos, posF, f0, f64t);

      // struct insertvalue / extractvalue
      const undefPair = m.functions[fIdx]!.constUndef(pairTy);
      const p0 = m.functions[fIdx]!.insertValue(undefPair, slotVal, pairTy, [0]);
      const p1 = m.functions[fIdx]!.insertValue(p0, chosenF, pairTy, [1]);
      const px = m.functions[fIdx]!.extractValue(p1, i64, [0]);
      const py = m.functions[fIdx]!.extractValue(p1, f64t, [1]);

      // printf("sum=%lld pair=(%lld,%.1f)\n", s, px, py)
      const fmtPtr = m.functions[fIdx]!.gep(fmtTy, gFmt, [c0, c0], true);
      m.functions[fIdx]!.call(printfTy, false, fnPrintf, [fmtPtr, s, px, py]);

      // return 0
      const zero32 = m.functions[fIdx]!.cast(CAST_TRUNC, c0, i32);
      m.functions[fIdx]!.ret(zero32);
    }
  });

  // Check magic header
  assert(
    bc.length >= 4 &&
      bc[0]! === BC_MAGIC_0 &&
      bc[1]! === BC_MAGIC_1 &&
      bc[2]! === BC_MAGIC_2 &&
      bc[3]! === BC_MAGIC_3,
    "emitted bitcode has BC\\xc0\\xde magic",
  );

  const dir = makeTempDir("fish-bc-test-");
  try {
    const bcPath = join(dir, "prog.bc");
    const binPath = join(dir, "prog");
    writeBytes(bcPath, bc);

    // 1. Disassemble via clang -S -emit-llvm (and llvm-dis if available)
    const dis = runCmd("clang", ["-S", "-emit-llvm", bcPath, "-o", "-"]);
    assert(dis.code === 0, `clang disassembly failed:\n${dis.stderr}`);
    assert(
      dis.stdout.includes("!DICompileUnit("),
      `missing DICompileUnit in disassembled IR:\n${dis.stdout}`,
    );
    assert(
      dis.stdout.includes("!DISubprogram("),
      `missing DISubprogram in disassembled IR:\n${dis.stdout}`,
    );
    assert(
      dis.stdout.includes("!DILocation("),
      `missing DILocation in disassembled IR:\n${dis.stdout}`,
    );

    const llvmDisPath = which("llvm-dis");
    if (llvmDisPath !== null) {
      const ld = runCmd(llvmDisPath, ["-o", "-", bcPath]);
      assert(ld.code === 0, `llvm-dis failed:\n${ld.stderr}`);
      assert(
        ld.stdout.includes("define i64 @sum_arr"),
        `llvm-dis missing @sum_arr:\n${ld.stdout}`,
      );
    }

    // 2. Compile & link directly with clang and execute native binary!
    const cc = runCmd("clang", [bcPath, "-o", binPath]);
    assert(cc.code === 0, `clang compile+link failed:\n${cc.stderr}`);
    const run = runCmd(binPath, []);
    same(`${run.code}`, "0", "native binary exit code");
    same(run.stdout, "sum=100 pair=(8,10.5)\n", "native binary output");
  } finally {
    removeDir(dir);
  }
});

test("irToBitcode converts LLVM IR text into runnable bitcode via clang", () => {
  const ir = [
    "@greeting = private constant [13 x i8] c\"hello bc!\\0A\\00\\00\\00\"",
    "",
    "declare i32 @puts(ptr)",
    "",
    "define i64 @fib(i64 %n) {",
    "entry:",
    "  %base = icmp sle i64 %n, 1",
    "  br i1 %base, label %ret_n, label %rec",
    "ret_n:",
    "  ret i64 %n",
    "rec:",
    "  %n1 = sub i64 %n, 1",
    "  %f1 = call i64 @fib(i64 %n1)",
    "  %n2 = sub i64 %n, 2",
    "  %f2 = call i64 @fib(i64 %n2)",
    "  %sum = add i64 %f1, %f2",
    "  ret i64 %sum",
    "}",
    "",
    "define i32 @main() {",
    "entry:",
    "  %p = getelementptr inbounds [13 x i8], ptr @greeting, i64 0, i64 0",
    "  %rc = call i32 @puts(ptr %p)",
    "  %f10 = call i64 @fib(i64 10)",
    "  %res = trunc i64 %f10 to i32",
    "  ret i32 %res",
    "}",
    "",
  ].join("\n");

  let bc: u8[] = [];
  try {
    bc = irToBitcode(ir);
  } catch (e) {
    assert(false, `irToBitcode failed: ${e.message}`);
  }
  assert(
    bc.length >= 4 &&
      bc[0]! === BC_MAGIC_0 &&
      bc[1]! === BC_MAGIC_1 &&
      bc[2]! === BC_MAGIC_2 &&
      bc[3]! === BC_MAGIC_3,
    "irToBitcode magic",
  );

  const dir = makeTempDir("fish-ir2bc-");
  try {
    const bcPath = join(dir, "fib.bc");
    const binPath = join(dir, "fib");
    writeBytes(bcPath, bc);

    const cc = runCmd("clang", [bcPath, "-o", binPath]);
    assert(cc.code === 0, `clang compile fib.bc failed:\n${cc.stderr}`);
    const run = runCmd(binPath, []);
    // fib(10) = 55
    same(`${run.code}`, "55", "fib(10) exit code");
    assert(run.stdout.startsWith("hello bc!"), `unexpected stdout: ${run.stdout}`);
  } finally {
    removeDir(dir);
  }
});

test("irToBitcode handles ptrtoint/inttoptr casts and 0-extra-arg variadic calls", () => {
  const ir = [
    "@msg = private constant [7 x i8] c\"va_ok\\0A\\00\"",
    "",
    "declare i32 @printf(ptr, ...)",
    "",
    "define i64 @roundtrip(ptr %p) {",
    "entry:",
    "  %as_int = ptrtoint ptr %p to i64",
    "  %back = inttoptr i64 %as_int to ptr",
    "  %final = ptrtoint ptr %back to i64",
    "  %diff = sub i64 %final, %as_int",
    "  ret i64 %diff",
    "}",
    "",
    "define i32 @main() {",
    "entry:",
    "  %p = getelementptr inbounds [7 x i8], ptr @msg, i64 0, i64 0",
    "  %rc = call i32 (ptr, ...) @printf(ptr %p)",
    "  %d = call i64 @roundtrip(ptr %p)",
    "  %r = trunc i64 %d to i32",
    "  ret i32 %r",
    "}",
    "",
  ].join("\n");

  let bc: u8[] = [];
  try {
    bc = irToBitcode(ir);
  } catch (e) {
    assert(false, `irToBitcode failed: ${e.message}`);
  }

  const dir = makeTempDir("fish-ir2bc-cast-va-");
  try {
    const bcPath = join(dir, "va.bc");
    const binPath = join(dir, "va");
    writeBytes(bcPath, bc);

    const dis = runCmd("clang", ["-S", "-emit-llvm", bcPath, "-o", "-"]);
    assert(dis.code === 0, `clang disassembly failed:\n${dis.stderr}`);
    assert(dis.stdout.includes("ptrtoint"), `expected ptrtoint in IR:\n${dis.stdout}`);
    assert(dis.stdout.includes("inttoptr"), `expected inttoptr in IR:\n${dis.stdout}`);
    assert(
      dis.stdout.includes("declare i32 @printf(ptr, ...)"),
      `expected variadic printf declaration in IR:\n${dis.stdout}`,
    );

    const cc = runCmd("clang", [bcPath, "-o", binPath]);
    assert(cc.code === 0, `clang compile va.bc failed:\n${cc.stderr}`);
    const run = runCmd(binPath, []);
    same(`${run.code}`, "0", "roundtrip exit code");
    same(run.stdout, "va_ok\n", "0-extra-arg printf output");
  } finally {
    removeDir(dir);
  }
});

test("irToBitcode rejects unsupported opcodes, atomic load/store, relocated globals, and unresolved operands", () => {
  const expectErr = (name: string, ir: string, needle: string): void => {
    let msg = "";
    try {
      irToBitcode(ir);
    } catch (e) {
      msg = e.message;
    }
    assert(
      msg.includes(needle),
      `${name}: expected error containing '${needle}', got '${msg}'`,
    );
  };

  // Unsupported opcode (fence)
  expectErr(
    "unsupported opcode fence",
    [
      "define void @f() {",
      "entry:",
      "  fence seq_cst",
      "  ret void",
      "}",
      "",
    ].join("\n"),
    "unsupported IR opcode",
  );

  // Atomic load
  expectErr(
    "atomic load",
    [
      "define i64 @f(ptr %p) {",
      "entry:",
      "  %v = load atomic i64, ptr %p monotonic, align 8",
      "  ret i64 %v",
      "}",
      "",
    ].join("\n"),
    "atomic load is not supported",
  );

  // Atomic store
  expectErr(
    "atomic store",
    [
      "define void @f(ptr %p) {",
      "entry:",
      "  store atomic i64 1, ptr %p monotonic, align 8",
      "  ret void",
      "}",
      "",
    ].join("\n"),
    "atomic store is not supported",
  );

  // Global with pointer relocation
  expectErr(
    "relocated global",
    [
      "@target = global i64 7, align 8",
      "@ptr_g = global ptr @target, align 8",
      "define void @f() {",
      "entry:",
      "  ret void",
      "}",
      "",
    ].join("\n"),
    "pointer relocations is not supported",
  );

  // Thread-local global
  expectErr(
    "thread-local global",
    [
      "@tls_g = thread_local global i64 0, align 8",
      "define void @f() {",
      "entry:",
      "  ret void",
      "}",
      "",
    ].join("\n"),
    "thread-local global",
  );

  // Unresolved symbol operand
  expectErr(
    "unresolved symbol",
    [
      "define ptr @f() {",
      "entry:",
      "  ret ptr @missing_sym",
      "}",
      "",
    ].join("\n"),
    "unresolved symbol @missing_sym",
  );
});

test("fishc build --emit-bc rejects incompatible flags such as --emit-llvm", () => {
  const dir = makeTempDir("fish-emit-bc-cli-");
  try {
    const srcPath = join(dir, "tiny.fsh");
    write(srcPath, "function main() { console.log(1); }\n");
    const r = fishc(dir, ["build", "--emit-bc", "--emit-llvm", srcPath]);
    assert(r.code !== 0, "expected non-zero exit for --emit-bc --emit-llvm");
    assert(
      r.err.includes("--emit-bc") || r.err.includes("usage:") || r.err.includes("fishc build"),
      `unexpected stderr: ${r.err}`,
    );
  } finally {
    removeDir(dir);
  }
});
