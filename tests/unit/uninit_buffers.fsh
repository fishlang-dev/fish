// Unit tests for uninitialized<T>(), uninitializedArray<T>(capacity), assumeInitialized(arr, count),
// dataPtr(arr), and mutDataPtr(arr): typechecking, unsafe and POD enforcement, LLVM IR emission
// without zeroing, and native execution including bounds panics.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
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
      file: "uninit_buffers_test.fsh",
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

type RunResult = {
  status: i32;
  out: string;
  err: string;
};

function compileAndRunRaw(src: string, release: boolean): RunResult {
  const ir = emitIr(src, release);
  let res: RunResult = { status: -1, out: "", err: "" };
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-uninit-"));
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
      res = {
        status: run.status ?? -1,
        out: new TextDecoder().decode(run.stdout),
        err: new TextDecoder().decode(run.stderr),
      };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return res;
}

function compileAndRun(src: string, release: boolean): string {
  const res = compileAndRunRaw(src, release);
  assert(res.status === 0, `program exited with ${res.status}:\n${res.err}`);
  assert(res.err === "", `unexpected stderr:\n${res.err}`);
  return res.out;
}

test("uninitialized, uninitializedArray, and assumeInitialized emit expected LLVM IR without zeroing", () => {
  const src = [
    "@c",
    "class Pair {",
    "  a: i32 = 0;",
    "  b: i32 = 0;",
    "}",
    "function fill(n: i64): i64 {",
    "  let p = unsafe { uninitialized<Pair>() };",
    "  p.a = 10;",
    "  p.b = 32;",
    "  let buf = unsafe { uninitializedArray<u8>(64) };",
    "  const ptr = mutDataPtr(buf);",
    "  unsafe {",
    "    ptr.offset(0).write(7);",
    "    assumeInitialized(buf, n);",
    "  }",
    "  return (p.a + p.b) as i64 + (buf[0] as i64);",
    "}",
    "function main() {",
    "  console.log(fill(1));",
    "}",
  ].join("\n");

  const ir = emitIr(src, false);
  assert(ir.includes("undef"), `expected undef in IR:\n${ir}`);
  assert(
    ir.includes("call ptr @fsh_rt_array_alloc(i64"),
    `expected fsh_rt_array_alloc in IR:\n${ir}`,
  );
  assert(
    !ir.includes("@fsh_rt_array_zeroed"),
    `uninitializedArray must not call fsh_rt_array_zeroed:\n${ir}`,
  );
  assert(
    !ir.includes("llvm.memset"),
    `uninitializedArray must not emit llvm.memset:\n${ir}`,
  );
  assert(
    ir.includes("llvm.smul.with.overflow.i64"),
    `expected capacity overflow check in IR:\n${ir}`,
  );
  assert(
    ir.includes("assumeInitialized length out of capacity bounds"),
    `expected assumeInitialized bounds panic in IR:\n${ir}`,
  );
  assert(
    ir.includes("@fsh_rt_array_detach"),
    `expected mutDataPtr on u8[] to emit fsh_rt_array_detach:\n${ir}`,
  );
});

test("uninitialized buffers enforce unsafe, POD element types, and mutability", () => {
  const uninitOutside = checkError(
    "function main() { const _x = uninitialized<i64>(); }",
  );
  assert(uninitOutside !== undefined, "uninitialized outside unsafe must fail");
  assert(
    uninitOutside!.message.includes("unsafe"),
    `expected unsafe error, got: ${uninitOutside!.message}`,
  );

  const arrOutside = checkError(
    "function main() { const _b = uninitializedArray<u8>(8); }",
  );
  assert(
    arrOutside !== undefined,
    "uninitializedArray outside unsafe must fail",
  );
  assert(
    arrOutside!.message.includes("unsafe"),
    `expected unsafe error, got: ${arrOutside!.message}`,
  );

  const assumeOutside = checkError(
    "function main() { let b = unsafe { uninitializedArray<u8>(8) }; assumeInitialized(b, 0); }",
  );
  assert(
    assumeOutside !== undefined,
    "assumeInitialized outside unsafe must fail",
  );
  assert(
    assumeOutside!.message.includes("unsafe"),
    `expected unsafe error, got: ${assumeOutside!.message}`,
  );

  const managedStr = checkError(
    "function main() { const _s = unsafe { uninitialized<string>() }; }",
  );
  assert(managedStr !== undefined, "uninitialized<string>() must fail");
  assert(
    managedStr!.message.includes("plain data"),
    `expected plain data error, got: ${managedStr!.message}`,
  );

  const managedArr = checkError(
    "function main() { const _a = unsafe { uninitialized<i64[]>() }; }",
  );
  assert(managedArr !== undefined, "uninitialized<i64[]>() must fail");

  const managedClass = checkError(
    [
      "class Managed { x: i64 = 0; }",
      "function main() { const _m = unsafe { uninitialized<Managed>() }; }",
    ].join("\n"),
  );
  assert(managedClass !== undefined, "uninitialized<Managed>() must fail");

  const cWithString = checkError(
    [
      "@c",
      "class BadC { s: string = ''; }",
      "function main() { const _c = unsafe { uninitialized<BadC>() }; }",
    ].join("\n"),
  );
  assert(
    cWithString !== undefined,
    "uninitialized on @c class with string field must fail",
  );

  const arrManaged = checkError(
    "function main() { const _b = unsafe { uninitializedArray<string>(4) }; }",
  );
  assert(arrManaged !== undefined, "uninitializedArray<string> must fail");

  const assumeManaged = checkError(
    "function main() { let b: string[] = []; unsafe { assumeInitialized(b, 0); } }",
  );
  assert(
    assumeManaged !== undefined,
    "assumeInitialized on string[] must fail",
  );

  const assumeConst = checkError(
    "function main() { const b = unsafe { uninitializedArray<u8>(4) }; unsafe { assumeInitialized(b, 2); } }",
  );
  assert(
    assumeConst !== undefined,
    "assumeInitialized on const array must fail",
  );

  const assumeRef = checkError(
    [
      "function mark(b: Ref<u8[]>): void {",
      "  unsafe { assumeInitialized(b, 1); }",
      "}",
      "function main() { const b = unsafe { uninitializedArray<u8>(4) }; mark(b); }",
    ].join("\n"),
  );
  assert(assumeRef !== undefined, "assumeInitialized on Ref<u8[]> must fail");

  const mutPtrConst = checkError(
    "function main() { const b = unsafe { uninitializedArray<u8>(4) }; const _p = mutDataPtr(b); }",
  );
  assert(mutPtrConst !== undefined, "mutDataPtr on const array must fail");

  const dataPtrHalf = checkError(
    "function main() { let f = new Float16Array(4); const _p = dataPtr(f); }",
  );
  assert(dataPtrHalf !== undefined, "dataPtr on Float16Array must fail");
  assert(
    dataPtrHalf!.message.includes("Float16Array"),
    `expected Float16Array error, got: ${dataPtrHalf!.message}`,
  );

  const mutDataPtrHalf = checkError(
    "function main() { let f = new Float16Array(4); const _p = mutDataPtr(f); }",
  );
  assert(mutDataPtrHalf !== undefined, "mutDataPtr on Float16Array must fail");
});

test("uninitialized buffers execute cleanly in debug and release builds", () => {
  const src = [
    "@c",
    "class Record {",
    "  id: i32 = 0;",
    "  value: i64 = 0;",
    "}",
    "function fillInto(buf: Mut<u8[]>, count: i64): void {",
    "  const p = mutDataPtr(buf);",
    "  unsafe {",
    "    for (let i: i64 = 0; i < count; i++) {",
    "      p.offset(i).write((65 + i) as u8);",
    "    }",
    "    assumeInitialized(buf, count);",
    "  }",
    "}",
    "function main() {",
    "  let buf = unsafe { uninitializedArray<u8>(16) };",
    "  console.log(buf.length);",
    "  fillInto(buf, 4);",
    "  console.log(buf.length, buf[0], buf[1], buf[2], buf[3]);",
    "  const rp = dataPtr(buf);",
    "  console.log(unsafe { rp.offset(2).read() });",
    "  let rec = unsafe { uninitialized<Record>() };",
    "  rec.id = 7;",
    "  rec.value = 99;",
    "  console.log(rec.id, rec.value);",
    "  let fixed = unsafe { uninitialized<FixedArray<u8, 3>>() };",
    "  fixed[0] = 1;",
    "  fixed[1] = 2;",
    "  fixed[2] = 3;",
    "  console.log(fixed[0], fixed[1], fixed[2]);",
    "  let empty = unsafe { uninitializedArray<u8>(0) };",
    "  unsafe { assumeInitialized(empty, 0); }",
    "  console.log(empty.length);",
    "  let lit: u8[] = [10, 20, 30];",
    "  const lp = mutDataPtr(lit);",
    "  unsafe { lp.offset(1).write(99); }",
    "  console.log(lit[0], lit[1], lit[2]);",
    "}",
  ].join("\n");

  const expected = "0\n4 65 66 67 68\n67\n7 99\n1 2 3\n0\n10 99 30\n";
  assert(compileAndRun(src, false) === expected, "debug run output mismatch");
  assert(compileAndRun(src, true) === expected, "release run output mismatch");
});

test("uninitializedArray and assumeInitialized panic on out-of-bounds lengths", () => {
  const negCap = [
    "function main() {",
    "  let n: i64 = -1;",
    "  const _b = unsafe { uninitializedArray<u8>(n) };",
    "}",
  ].join("\n");
  const rNegCap = compileAndRunRaw(negCap, false);
  assert(rNegCap.status !== 0, "negative capacity must panic");
  assert(
    rNegCap.err.includes("invalid uninitializedArray capacity"),
    `unexpected stderr:\n${rNegCap.err}`,
  );

  const negCount = [
    "function main() {",
    "  let b = unsafe { uninitializedArray<u8>(8) };",
    "  let n: i64 = -1;",
    "  unsafe { assumeInitialized(b, n); }",
    "}",
  ].join("\n");
  const rNegCount = compileAndRunRaw(negCount, false);
  assert(rNegCount.status !== 0, "negative assumeInitialized count must panic");
  assert(
    rNegCount.err.includes("assumeInitialized length out of capacity bounds"),
    `unexpected stderr:\n${rNegCount.err}`,
  );

  const overCap = [
    "function main() {",
    "  let b = unsafe { uninitializedArray<u8>(8) };",
    "  let n: i64 = 9;",
    "  unsafe { assumeInitialized(b, n); }",
    "}",
  ].join("\n");
  const rOverCap = compileAndRunRaw(overCap, false);
  assert(rOverCap.status !== 0, "count > capacity must panic");
  assert(
    rOverCap.err.includes("assumeInitialized length out of capacity bounds"),
    `unexpected stderr:\n${rOverCap.err}`,
  );
});
