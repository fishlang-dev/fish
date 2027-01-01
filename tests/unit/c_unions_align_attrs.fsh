// Unit tests for function attributes (@inline, @noinline, @cold), alignment (@align(n) on
// classes and fields), and @c union types: parsing, typechecking, unsafe enforcement,
// layout/size/alignment, LLVM IR emission, and native execution.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { removed, scratch } from "./support.fsh";

function checkError(src: string): CompileError | undefined {
  const dir = scratch("fish-c-union-check-");
  try {
    const file = join(dir, "prog.fsh");
    try {
      writeFileSync(file, src);
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) return e;
      return new CompileError("internal", e.message, 0, 0);
    }
    return undefined;
  } finally {
    removed(dir);
  }
}

function emitIr(src: string, release: boolean): string {
  const dir = scratch("fish-c-union-ir-");
  try {
    const file = join(dir, "prog.fsh");
    try {
      writeFileSync(file, src);
      const { checked } = analyze(cachedSession(), src, file);
      const done = codegenChecked(checked, {
        src,
        file,
        release,
        panic: "unwind",
        keep: false,
      });
      return done.ir.join("\n");
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `compile failed:\n${formatError(e, file, src)}`);
      }
      assert(false, `compile failed: ${e.message}`);
      return "";
    }
  } finally {
    removed(dir);
  }
}

function compileAndRun(src: string, release: boolean): string {
  const ir = emitIr(src, release);
  const dir = scratch("fish-c-union-run-");
  try {
    const llPath = join(dir, "prog.ll");
    const cPath = join(dir, "rt.c");
    const binPath = join(dir, "prog");
    try {
      writeFileSync(llPath, ir);
      writeFileSync(
        cPath,
        `${NATIVE}\nint32_t fsh_rt_lock_new(const char *m) { (void)m; return 0; }\nvoid *fsh_rt_lock_at(int32_t i) { (void)i; return 0; }\n`,
      );
    } catch (e) {
      assert(false, `write temp files failed: ${e.message}`);
    }
    const ccArgs: string[] = [
      release ? "-O2" : "-O0",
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
    return new TextDecoder().decode(run.stdout);
  } finally {
    removed(dir);
  }
}

test("@inline, @noinline and @cold emit LLVM attributes on functions and methods", () => {
  const src = [
    "@inline",
    "function hotAdd(a: i64, b: i64): i64 { return a + b; }",
    '@inline("always")',
    "function forceAdd(a: i64, b: i64): i64 { return a + b; }",
    "@noinline",
    "function slowPath(x: i64): i64 { return x * 2; }",
    "@cold",
    "function errorPath(x: i64): i64 { return x - 1; }",
    "@noinline",
    "@cold",
    "function coldNoinline(x: i64): i64 { return x + 3; }",
    "class Worker {",
    "  base: i64 = 10;",
    "  @inline",
    "  fast(x: i64): i64 { return this.base + x; }",
    "  @noinline",
    "  @cold",
    "  slow(x: i64): i64 { return this.base - x; }",
    "}",
    "function main() {",
    "  const w = new Worker();",
    "  console.log(hotAdd(1, 2), forceAdd(3, 4), slowPath(5), errorPath(6), coldNoinline(7), w.fast(8), w.slow(9));",
    "}",
  ].join("\n");

  const ir = emitIr(src, false);
  assert(
    ir.includes("inlinehint") && ir.includes("hotAdd"),
    `expected inlinehint on hotAdd:\n${ir}`,
  );
  assert(
    ir.includes("alwaysinline") && ir.includes("forceAdd"),
    `expected alwaysinline on forceAdd:\n${ir}`,
  );
  assert(
    ir.includes("noinline") && ir.includes("slowPath"),
    `expected noinline on slowPath:\n${ir}`,
  );
  assert(
    ir.includes("cold") && ir.includes("errorPath"),
    `expected cold on errorPath:\n${ir}`,
  );
  const lines = ir.split("\n");
  const fastLine = lines.find(
    (l) => l.startsWith("define ") && l.includes("Worker.fast"),
  );
  assert(
    fastLine !== undefined && fastLine.includes("inlinehint"),
    `expected inlinehint on Worker.fast:\n${fastLine ?? "(missing)"}`,
  );
  const slowLine = lines.find(
    (l) => l.startsWith("define ") && l.includes("Worker.slow"),
  );
  assert(
    slowLine !== undefined &&
      slowLine.includes("noinline") &&
      slowLine.includes("cold"),
    `expected noinline and cold on Worker.slow:\n${slowLine ?? "(missing)"}`,
  );
  const out = compileAndRun(src, false);
  assert(out.trim() === "3 7 10 5 10 18 1", `unexpected output: ${out}`);
});

test("conflicting or misplaced function attributes are rejected", () => {
  const conflictFn = checkError(
    "@inline\n@noinline\nfunction f(): i64 { return 1; }\nfunction main() { f(); }\n",
  );
  assert(
    conflictFn !== undefined && conflictFn.code === "E1104",
    `expected E1104 for @inline + @noinline, got ${conflictFn?.code ?? "none"}`,
  );

  const conflictMethod = checkError(
    "class C {\n  @inline\n  @noinline\n  m(): i64 { return 1; }\n}\nfunction main() {}\n",
  );
  assert(
    conflictMethod !== undefined && conflictMethod.code === "E1104",
    `expected E1104 for method @inline + @noinline, got ${conflictMethod?.code ?? "none"}`,
  );

  const noinlineArg = checkError(
    "@noinline(1)\nfunction f(): i64 { return 1; }\nfunction main() {}\n",
  );
  assert(
    noinlineArg !== undefined && noinlineArg.code === "E1104",
    `expected E1104 for @noinline(1), got ${noinlineArg?.code ?? "none"}`,
  );

  const onClass = checkError(
    "@cold\nclass C { x: i64 = 0; }\nfunction main() {}\n",
  );
  assert(
    onClass !== undefined && onClass.code === "E1104",
    `expected E1104 for @cold on class, got ${onClass?.code ?? "none"}`,
  );

  const onField = checkError(
    "class C {\n  @inline\n  x: i64 = 0;\n}\nfunction main() {}\n",
  );
  assert(
    onField !== undefined && onField.code === "E1104",
    `expected E1104 for @inline on field, got ${onField?.code ?? "none"}`,
  );
});

test("@align(n) on structs and fields computes exact size, alignment, offsets and runtime pointer alignment", () => {
  const src = [
    "@c",
    "@align(16)",
    "class Aligned16 {",
    "  a: u8 = 0;",
    "  b: u32 = 0;",
    "}",
    "@c",
    "class FieldAligned {",
    "  a: u8 = 1;",
    "  @align(16)",
    "  b: u32 = 2;",
    "  c: u8 = 3;",
    "}",
    "@align(32)",
    "class PlainAligned {",
    "  x: i64 = 7;",
    "}",
    "@c",
    "class Outer {",
    "  tag: u8 = 0;",
    "  inner: Aligned16 = new Aligned16();",
    "}",
    "function main() {",
    "  let a = new Aligned16();",
    "  a.a = 11;",
    "  a.b = 22;",
    "  let f = new FieldAligned();",
    "  f.a = 4;",
    "  f.b = 99;",
    "  f.c = 5;",
    "  let p = new PlainAligned();",
    "  let o = new Outer();",
    "  o.tag = 7;",
    "  o.inner.b = 123;",
    "  let aPtr: usize = 0;",
    "  let fPtr: usize = 0;",
    "  let fBPtr: usize = 0;",
    "  let fCPtr: usize = 0;",
    "  let pPtr: usize = 0;",
    "  let oPtr: usize = 0;",
    "  let oInnerPtr: usize = 0;",
    "  unsafe {",
    "    aPtr = ptrOf(a) as usize;",
    "    fPtr = ptrOf(f) as usize;",
    "    fBPtr = ptrOf(f.b) as usize;",
    "    fCPtr = ptrOf(f.c) as usize;",
    "    pPtr = ptrOf(p) as usize;",
    "    oPtr = ptrOf(o) as usize;",
    "    oInnerPtr = ptrOf(o.inner) as usize;",
    "  }",
    "  console.log(",
    "    sizeOf<Aligned16>(),",
    "    alignOf<Aligned16>(),",
    "    sizeOf<FieldAligned>(),",
    "    alignOf<FieldAligned>(),",
    "    sizeOf<PlainAligned>(),",
    "    alignOf<PlainAligned>(),",
    "    sizeOf<Outer>(),",
    "    alignOf<Outer>(),",
    "    aPtr % 16,",
    "    fPtr % 16,",
    "    fBPtr - fPtr,",
    "    fCPtr - fPtr,",
    "    pPtr % 32,",
    "    oPtr % 16,",
    "    oInnerPtr - oPtr,",
    "    a.a, a.b, f.a, f.b, f.c, p.x, o.tag, o.inner.b",
    "  );",
    "}",
  ].join("\n");

  const ir = emitIr(src, false);
  assert(
    ir.includes("align 16") && ir.includes("align 32"),
    `expected align 16 and align 32 in LLVM IR:\n${ir}`,
  );
  const out = compileAndRun(src, false);
  assert(
    out.trim() === "16 16 32 16 32 32 32 16 0 0 16 20 0 0 16 11 22 4 99 5 7 7 123",
    `unexpected aligned output: ${out}`,
  );
});

test("invalid @align arguments and targets are rejected", () => {
  const cases = [
    "@align(0)\nclass A { x: i32 = 0; }\nfunction main() {}\n",
    "@align(3)\nclass A { x: i32 = 0; }\nfunction main() {}\n",
    "@align(-4)\nclass A { x: i32 = 0; }\nfunction main() {}\n",
    '@align("16")\nclass A { x: i32 = 0; }\nfunction main() {}\n',
    "@align\nclass A { x: i32 = 0; }\nfunction main() {}\n",
    "@align(1073741824)\nclass A { x: i32 = 0; }\nfunction main() {}\n",
    "@align(8)\n@align(16)\nclass A { x: i32 = 0; }\nfunction main() {}\n",
    "@align(16)\nfunction f() {}\nfunction main() {}\n",
    "class A {\n  @align(16)\n  m() {}\n}\nfunction main() {}\n",
  ];
  for (const src of cases) {
    const err = checkError(src);
    assert(
      err !== undefined && err.code === "E1104",
      `expected E1104 for invalid @align case:\n${src}\ngot: ${err?.code ?? "none"}`,
    );
  }
});

test("@c union layout, bit reinterpretation, sockaddr-style nesting, and rvalue reads", () => {
  const src = [
    "@c",
    "union FloatBits {",
    "  f: f32;",
    "  u: u32;",
    "}",
    "@c",
    "@align(16)",
    "union SigVal {",
    "  sigInt: i32;",
    "  sigPtr: Ptr<u8>;",
    "}",
    "@c",
    "class SockAddrIn {",
    "  family: u16 = 0;",
    "  port: u16 = 0;",
    "  addr: u32 = 0;",
    "}",
    "@c",
    "union SockAddr {",
    "  family: u16;",
    "  v4: SockAddrIn;",
    "  raw: FixedArray<u8, 16>;",
    "}",
    "function makeBits(x: f32): FloatBits {",
    "  let b = new FloatBits();",
    "  b.f = x;",
    "  return b;",
    "}",
    "function main() {",
    "  let b = new FloatBits();",
    "  b.f = 1.0 as f32;",
    "  let bits1: u32 = 0;",
    "  let bits2: u32 = 0;",
    "  let sv = new SigVal();",
    "  sv.sigInt = 42;",
    "  let svInt: i32 = 0;",
    "  let sa = new SockAddr();",
    "  let v4 = new SockAddrIn();",
    "  v4.family = 2;",
    "  v4.port = 8080;",
    "  v4.addr = 0x7f000001;",
    "  sa.v4 = v4;",
    "  let fam: u16 = 0;",
    "  let b0: u8 = 0;",
    "  let svPtr: usize = 0;",
    "  unsafe {",
    "    bits1 = b.u;",
    "    bits2 = makeBits(-2.0 as f32).u;",
    "    svInt = sv.sigInt;",
    "    fam = sa.family;",
    "    b0 = sa.raw[0]!;",
    "    svPtr = ptrOf(sv) as usize;",
    "  }",
    "  console.log(",
    "    sizeOf<FloatBits>(),",
    "    alignOf<FloatBits>(),",
    "    sizeOf<SigVal>(),",
    "    alignOf<SigVal>(),",
    "    sizeOf<SockAddr>(),",
    "    alignOf<SockAddr>(),",
    "    bits1,",
    "    bits2,",
    "    svInt,",
    "    svPtr % 16,",
    "    fam,",
    "    b0",
    "  );",
    "}",
  ].join("\n");

  const out = compileAndRun(src, false);
  // 1.0f32 = 0x3f800000 = 1065353216; -2.0f32 = 0xc0000000 = 3221225472
  assert(
    out.trim() === "4 4 16 16 16 4 1065353216 3221225472 42 0 2 2",
    `unexpected @c union output: ${out}`,
  );
});

test("@c union enforces unsafe on field reads and rejects non-C fields and methods", () => {
  const readOutsideUnsafe = checkError(
    [
      "@c",
      "union Bits { f: f32; u: u32; }",
      "function main() {",
      "  let b = new Bits();",
      "  b.f = 1.0 as f32;",
      "  const x = b.u;",
      "  console.log(x);",
      "}",
    ].join("\n"),
  );
  assert(
    readOutsideUnsafe !== undefined && readOutsideUnsafe.code === "E1001",
    `expected E1001 reading @c union field outside unsafe, got ${readOutsideUnsafe?.code ?? "none"}`,
  );

  const compoundOutsideUnsafe = checkError(
    [
      "@c",
      "union Bits { f: f32; u: u32; }",
      "function main() {",
      "  let b = new Bits();",
      "  b.u = 1;",
      "  b.u += 2;",
      "}",
    ].join("\n"),
  );
  assert(
    compoundOutsideUnsafe !== undefined && compoundOutsideUnsafe.code === "E1001",
    `expected E1001 on compound assignment to @c union field outside unsafe, got ${compoundOutsideUnsafe?.code ?? "none"}`,
  );

  const managedField = checkError(
    [
      "@c",
      "union Bad { s: string; u: u32; }",
      "function main() {}",
    ].join("\n"),
  );
  assert(
    managedField !== undefined && managedField.code === "E1007",
    `expected E1007 for managed string field in @c union, got ${managedField?.code ?? "none"}`,
  );

  const withMethod = checkError(
    [
      "@c",
      "union Bad { u: u32; foo(): u32 { return 0; } }",
      "function main() {}",
    ].join("\n"),
  );
  assert(
    withMethod !== undefined && withMethod.code === "E1007",
    `expected E1007 for method in @c union, got ${withMethod?.code ?? "none"}`,
  );

  const withoutC = checkError(
    [
      "union Bad { u: u32; f: f32; }",
      "function main() {}",
    ].join("\n"),
  );
  assert(
    withoutC !== undefined && withoutC.code === "E1104",
    `expected E1104 for union without @c, got ${withoutC?.code ?? "none"}`,
  );
});
