// Unit tests for volatileRead(p) and volatileWrite(p, v): typechecking, unsafe enforcement,
// LLVM IR emission (load volatile / store volatile), preservation across LLVM -O2 optimization,
// and native execution.
import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { parse } from "../../src/parser.fsh";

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
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "volatile_rw_test.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    return done.ir.join("\n");
  } catch (e) {
    assert(false, `compile failed: ${e.message}`);
    return "";
  }
}

function compileAndRun(src: string, release: boolean): string {
  const ir = emitIr(src, release);
  let out = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-volatile-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const optFlag = release ? "-O2" : "-O0";
      const ccArgs: string[] = release
        ? [
            optFlag,
            "-Wno-override-module",
            llPath,
            cPath,
            "-o",
            binPath,
            "-lm",
            "-lpthread",
          ]
        : [
            optFlag,
            "-DFSH_LOCK_ORDER",
            "-Wno-override-module",
            llPath,
            cPath,
            "-o",
            binPath,
            "-lm",
            "-lpthread",
          ];
      const cc = spawnSync("clang", ccArgs);
      assert(
        cc.status === 0,
        `clang failed:\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync(binPath, []);
      const errOut = new TextDecoder().decode(run.stderr);
      assert(
        run.status === 0,
        `program exited with ${run.status ?? -1}:\n${errOut}`,
      );
      assert(errOut === "", `unexpected stderr:\n${errOut}`);
      out = new TextDecoder().decode(run.stdout);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return out;
}

test("volatileRead and volatileWrite emit load volatile and store volatile", () => {
  const src = [
    "function bump(p: MutPtr<u32>, r: Ptr<u32>): u32 {",
    "  unsafe {",
    "    volatileWrite(p, 10);",
    "    volatileWrite<u32>(p, 20);",
    "    const a = volatileRead(r);",
    "    const b = volatileRead<u32>(r);",
    "    return a + b;",
    "  }",
    "}",
    "function main() {",
    "  let x: u32 = 0;",
    "  console.log(bump(mutPtrOf(x), ptrOf(x)));",
    "}",
  ].join("\n");

  const ir = emitIr(src, true);
  assert(
    ir.includes("store volatile i32 10, ptr"),
    `expected first store volatile in IR:\n${ir}`,
  );
  assert(
    ir.includes("store volatile i32 20, ptr"),
    `expected second store volatile in IR:\n${ir}`,
  );
  assert(
    ir.includes("= load volatile i32, ptr"),
    `expected load volatile in IR:\n${ir}`,
  );

  // Verify clang -O2 does not merge or eliminate the repeated volatile stores/loads.
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-volatile-opt-"));
    try {
      const llPath = join(dir, "in.ll");
      const optPath = join(dir, "out.ll");
      writeFileSync(llPath, ir);
      const opt = spawnSync("clang", [
        "-S",
        "-emit-llvm",
        "-O2",
        "-Wno-override-module",
        llPath,
        "-o",
        optPath,
      ]);
      assert(
        opt.status === 0,
        `clang -O2 -emit-llvm failed:\n${new TextDecoder().decode(opt.stderr)}`,
      );
      const optIr = readFileSync(optPath, "utf8");
      assert(
        optIr.includes("store volatile i32 10, ptr"),
        `clang -O2 removed first volatile store:\n${optIr}`,
      );
      assert(
        optIr.includes("store volatile i32 20, ptr"),
        `clang -O2 removed second volatile store:\n${optIr}`,
      );
      let loadCount: usize = 0;
      let pos: i64 = 0;
      while (true) {
        const idx = optIr.indexOf("load volatile i32", pos);
        if (idx < 0) break;
        loadCount++;
        pos = idx + 1;
      }
      assert(
        loadCount >= 2,
        `clang -O2 merged volatile loads (found ${loadCount}):\n${optIr}`,
      );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `opt io error: ${e.message}`);
  }
});

test("volatileRead and volatileWrite execute cleanly in debug and release builds", () => {
  const src = [
    "function readThroughRef(p: Ref<Ptr<i64>>): i64 {",
    "  return unsafe { volatileRead(p) };",
    "}",
    "function writeThroughRef(p: Ref<MutPtr<i64>>, v: i64): void {",
    "  unsafe { volatileWrite(p, v); }",
    "}",
    "function main() {",
    "  let n: i64 = 5;",
    "  const mp = mutPtrOf(n);",
    "  const rp = ptrOf(n);",
    "  writeThroughRef(mp, 42);",
    "  console.log(readThroughRef(rp), n);",
    "  let flag = false;",
    "  const fp = mutPtrOf(flag);",
    "  unsafe {",
    "    volatileWrite(fp, true);",
    "    console.log(volatileRead(fp));",
    "  }",
    "  let target: u32 = 77;",
    "  let slot: Ptr<u32> = unsafe { nullPtr<u32>() };",
    "  const sp = mutPtrOf(slot);",
    "  unsafe {",
    "    volatileWrite(sp, ptrOf(target));",
    "    const p = volatileRead(sp);",
    "    console.log(volatileRead<u32>(p));",
    "  }",
    "}",
  ].join("\n");

  const expected = "42 42\ntrue\n77\n";
  assert(compileAndRun(src, false) === expected, "debug run output mismatch");
  assert(compileAndRun(src, true) === expected, "release run output mismatch");
});

test("volatileRead and volatileWrite enforce unsafe, mutability, pointer, and copy checks", () => {
  const readOutside = checkError(
    "function main() { let x: i64 = 1; const p = ptrOf(x); const _v = volatileRead(p); }",
  );
  assert(readOutside !== undefined, "volatileRead outside unsafe must fail");
  assert(
    readOutside!.message.includes("unsafe"),
    `expected unsafe error, got: ${readOutside!.message}`,
  );

  const writeOutside = checkError(
    "function main() { let x: i64 = 1; const p = mutPtrOf(x); volatileWrite(p, 2); }",
  );
  assert(writeOutside !== undefined, "volatileWrite outside unsafe must fail");
  assert(
    writeOutside!.message.includes("unsafe"),
    `expected unsafe error, got: ${writeOutside!.message}`,
  );

  const writeConst = checkError(
    "function main() { let x: i64 = 1; const p = ptrOf(x); unsafe { volatileWrite(p, 2); } }",
  );
  assert(writeConst !== undefined, "volatileWrite on Ptr must fail");
  assert(
    writeConst!.message.includes("MutPtr"),
    `expected MutPtr error, got: ${writeConst!.message}`,
  );

  const nonPtr = checkError(
    "function main() { let x: i64 = 1; unsafe { const _v = volatileRead(x); } }",
  );
  assert(nonPtr !== undefined, "volatileRead on non-pointer must fail");
  assert(
    nonPtr!.message.includes("raw pointer"),
    `expected raw pointer error, got: ${nonPtr!.message}`,
  );

  const mismatch = checkError(
    "function main() { let x: i64 = 1; const p = ptrOf(x); unsafe { const _v = volatileRead<u32>(p); } }",
  );
  assert(mismatch !== undefined, "mismatched explicit type arg must fail");
  assert(
    mismatch!.message.includes("expects a pointer to"),
    `expected type mismatch error, got: ${mismatch!.message}`,
  );

  const nonPlain = checkError(
    'function main() { let s = "hi"; const p = ptrOf(s); unsafe { const _v = volatileRead(p); } }',
  );
  assert(nonPlain !== undefined, "volatileRead on Ptr<string> must fail");
  assert(
    nonPlain!.message.includes("raw"),
    `expected raw read/write error, got: ${nonPlain!.message}`,
  );
});

test("user-defined volatileRead and volatileWrite shadow the builtins", () => {
  const src = [
    "function volatileRead(x: i64): i64 { return x + 1; }",
    "function volatileWrite(x: i64, y: i64): i64 { return x + y; }",
    "function main() {",
    "  console.log(volatileRead(10), volatileWrite(2, 3));",
    "}",
  ].join("\n");
  assert(
    compileAndRun(src, false) === "11 5\n",
    "user-defined function shadowing should work",
  );

  const closureSrc = [
    "function main() {",
    "  const volatileRead = (x: i64): i64 => x * 2;",
    "  const volatileWrite = (x: i64, y: i64): i64 => x - y;",
    "  console.log(volatileRead(15), volatileWrite(10, 4));",
    "}",
  ].join("\n");
  assert(
    compileAndRun(closureSrc, false) === "30 6\n",
    "local closure shadowing with non-pointer args should call the closure",
  );

  const ptrClosureSrc = [
    "function run(p: Ptr<i64>, mp: MutPtr<i64>): i64 {",
    "  const volatileRead = (_q: Ptr<i64>): i64 => 123;",
    "  const volatileWrite = (_q: MutPtr<i64>, v: i64): i64 => v + 1;",
    "  return volatileRead(p) + volatileWrite(mp, 7);",
    "}",
    "function main() {",
    "  let x: i64 = 999;",
    "  console.log(run(ptrOf(x), mutPtrOf(x)), x);",
    "}",
  ].join("\n");
  assert(
    compileAndRun(ptrClosureSrc, false) === "131 999\n",
    "local closure shadowing with pointer args should call the closure, not the intrinsic",
  );
});
