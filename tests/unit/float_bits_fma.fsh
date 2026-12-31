// Float bitcasts (`f64.toBits`, `f64.fromBits`, `f32.toBits`, `f32.fromBits`) and `Math.fma`:
// verifies emitted LLVM IR, LLVM backend execution, native ARM64 backend execution, and
// diagnostics on wrong argument types and arities.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync } from "std:child_process";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function compiledIr(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    return compile(cachedSession(), src, file);
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
    return "";
  }
}

function ran(dir: string, name: string, src: string, backend?: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    let session = cachedSession();
    if (backend !== undefined) session.backend = backend;
    build(session, file, join(dir, name));
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
    return "";
  }
  const run = spawnSync("env", ["FISH_LEAKS=1", join(dir, name)]);
  assert(
    run.status === 0,
    `${name} exited ${run.status ?? -1}: ${text(run.stderr)}`,
  );
  assert(
    !text(run.stderr).includes("fish: leaked"),
    `${name} leaked: ${text(run.stderr)}`,
  );
  return text(run.stdout);
}

function failMessage(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    compile(cachedSession(), src, file);
  } catch (e) {
    if (e instanceof CompileError) return e.message;
    assert(false, (e as { message: string }).message);
  }
  assert(false, `${name} unexpectedly compiled`);
  return "";
}

test("float bitcasts and Math.fma emit LLVM bitcast and @llvm.fma.f64", () => {
  const dir = scratch("fish-float-bits-ir-");
  const ir = compiledIr(
    dir,
    "ir",
    `function main() {
  const x: f64 = 1.5;
  const b64: u64 = f64.toBits(x);
  const y: f64 = f64.fromBits(b64);
  const f: f32 = 1.5;
  const b32: u32 = f32.toBits(f);
  const g: f32 = f32.fromBits(b32);
  const z: f64 = Math.fma(x, y, 2.0);
  console.log(b64, y, b32, g, z);
}
`,
  );
  assert(ir.includes("bitcast double "), "expected bitcast double to i64 in IR");
  assert(ir.includes("bitcast i64 "), "expected bitcast i64 to double in IR");
  assert(ir.includes("bitcast float "), "expected bitcast float to i32 in IR");
  assert(ir.includes("bitcast i32 "), "expected bitcast i32 to float in IR");
  assert(
    ir.includes("declare double @llvm.fma.f64(double, double, double)"),
    "expected @llvm.fma.f64 declaration in IR",
  );
  assert(
    ir.includes("call double @llvm.fma.f64("),
    "expected @llvm.fma.f64 call in IR",
  );
  removed(dir);
});

const PROGRAM = `function main() {
  const negZero: f64 = -0.0;
  const n: number = 1.0;
  console.log(
    f64.toBits(0.0),
    f64.toBits(negZero),
    f64.toBits(n),
    f64.toBits(-1.0),
  );
  console.log(
    f64.toBits(Number.POSITIVE_INFINITY),
    f64.toBits(Number.NEGATIVE_INFINITY),
    f64.toBits(Number.MIN_VALUE),
  );
  console.log(
    f64.fromBits(0) === 0.0 && 1.0 / f64.fromBits(0) === Number.POSITIVE_INFINITY,
    1.0 / f64.fromBits(0x8000000000000000) === Number.NEGATIVE_INFINITY,
    f64.fromBits(0x3ff0000000000000) === 1.0,
    f64.fromBits(0xbff0000000000000) === -1.0,
    f64.fromBits(0x7ff0000000000000) === Number.POSITIVE_INFINITY,
    f64.fromBits(0xfff0000000000000) === Number.NEGATIVE_INFINITY,
    f64.fromBits(1) === Number.MIN_VALUE,
  );
  const nan64: u64 = 0x7ff8000000001234;
  console.log(
    Number.isNaN(f64.fromBits(nan64)),
    f64.toBits(f64.fromBits(nan64)) === nan64,
  );

  const fz: f32 = 0.0;
  const fnz: f32 = -0.0;
  const f1: f32 = 1.0;
  const fm1: f32 = -1.0;
  const finf: f32 = 1.0 / fz;
  const fninf: f32 = -1.0 / fz;
  console.log(f32.toBits(fz), f32.toBits(fnz), f32.toBits(f1), f32.toBits(fm1));
  console.log(f32.toBits(finf), f32.toBits(fninf), f32.toBits(f32.fromBits(1)));
  const nan32: u32 = 0x7fc01234;
  const nan32Val: f32 = f32.fromBits(nan32);
  console.log(
    1.0 / (f32.fromBits(0x80000000) as f64) === Number.NEGATIVE_INFINITY,
    f32.fromBits(0x3f800000) === f1,
    f32.fromBits(0xbf800000) === fm1,
    nan32Val !== nan32Val,
    f32.toBits(nan32Val) === nan32,
  );

  const a = f64.fromBits(0x3ff0000000000001);
  const c = f64.fromBits(0xbff0000000000002);
  const exact = Math.pow(2, -104);
  const x = 1.0 + Math.pow(2, -27);
  console.log(
    Math.fma(a, a, c) === exact,
    a * a + c === 0.0,
    Math.fma(x, x, -(x * x)) === Math.pow(2, -54),
    Math.fma(1e308, 2.0, -1e308) === 1e308,
  );
  console.log(
    Number.isNaN(Math.fma(Number.NaN, 1, 2)),
    Number.isNaN(Math.fma(0, Number.POSITIVE_INFINITY, 1)),
    Math.fma(2, Number.POSITIVE_INFINITY, -1) === Number.POSITIVE_INFINITY,
    1.0 / Math.fma(-0.0, 0.0, -0.0) === Number.NEGATIVE_INFINITY,
    1.0 / Math.fma(0.0, 0.0, -0.0) === Number.POSITIVE_INFINITY,
  );
}
`;

const EXPECTED = [
  "0 9223372036854775808 4607182418800017408 13830554455654793216",
  "9218868437227405312 18442240474082181120 1",
  "true true true true true true true",
  "true true",
  "0 2147483648 1065353216 3212836864",
  "2139095040 4286578688 1",
  "true true true true true",
  "true true true true",
  "true true true true true",
  "",
].join("\n");

test("float bitcasts and Math.fma execute identically under LLVM backend", () => {
  const dir = scratch("fish-float-bits-llvm-");
  const out = ran(dir, "llvm_run", PROGRAM, "llvm");
  same(out, EXPECTED, "LLVM backend output");
  removed(dir);
});

test("float bitcasts and Math.fma execute identically under native ARM64 backend", () => {
  const dir = scratch("fish-float-bits-native-");
  const out = ran(dir, "native_run", PROGRAM, "native");
  same(out, EXPECTED, "native backend output");
  removed(dir);
});

test("float bitcasts and Math.fma reject wrong types and arity", () => {
  const dir = scratch("fish-float-bits-err-");
  const badF32 = failMessage(
    dir,
    "bad_f32",
    `function main() { const x: f64 = 1.0; console.log(f32.toBits(x)); }\n`,
  );
  assert(
    badF32.includes("'f32.toBits' takes a 'f32', not 'number'"),
    `expected f32.toBits type error, got: ${badF32}`,
  );
  const badU64 = failMessage(
    dir,
    "bad_u64",
    `function main() { const b: i64 = 0; console.log(f64.fromBits(b)); }\n`,
  );
  assert(
    badU64.includes("'f64.fromBits' takes a 'u64', not 'i64'"),
    `expected f64.fromBits type error, got: ${badU64}`,
  );
  const badFma = failMessage(
    dir,
    "bad_fma",
    `function main() { console.log(Math.fma(1, 2)); }\n`,
  );
  assert(
    badFma.includes("'Math.fma' takes three numbers"),
    `expected Math.fma arity error, got: ${badFma}`,
  );
  removed(dir);
});
