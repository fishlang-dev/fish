// Math functions over whole numbers:
// - `Math.floor`, `trunc`, `round`, `ceil` of an integer return that integer in its own type
// - `Math.ceil` and `Math.round` straight over integer division are refused with a helpful error
// - `Math.sqrt`, `log`, `pow`, `sin`, `atan2`, `hypot`, `fround` and the rest accept integers as `f64`
// Verifies LLVM IR, LLVM backend execution, native ARM64 backend execution, JS codegen, and diagnostics.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync, which } from "std:child_process";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { build, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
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

function compiledJs(src: string): string {
  try {
    let compilation = newCompilation(cachedSession());
    const ast = parse(src, compilation.ids);
    const checked = check(compilation, ast, false);
    return jsModule(checked, {
      src,
      file: "test.fsh",
      sources: [{ base: 0, file: "test.fsh", src }],
      release: false,
      library: false,
    }).js;
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, "test.fsh", src));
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

function failError(dir: string, name: string, src: string): CompileError {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    compile(cachedSession(), src, file);
  } catch (e) {
    if (e instanceof CompileError) return e;
    assert(false, (e as { message: string }).message);
  }
  assert(false, `${name} unexpectedly compiled`);
  return new CompileError("E0000", "", 0, 0);
}

const PROGRAM = `function readRef(r: Ref<i64>): i64 {
  return Math.floor(r);
}
function sqrtRef(r: Ref<i64>): f64 {
  return Math.sqrt(r);
}
function main() {
  const xs = [10, 20, 30, 40, 50];
  const mid: i64 = xs[Math.floor(xs.length / 2)];
  const midTrunc: i64 = xs[Math.trunc(xs.length / 2)];
  console.log(mid, midTrunc);

  const a64: i64 = -7;
  const a32: i32 = 42;
  const au8: u8 = 200;
  const aus: usize = 9;
  const au64: u64 = 16;

  const r1: i64 = Math.floor(a64);
  const r2: i64 = Math.trunc(a64);
  const r3: i64 = Math.round(a64);
  const r4: i64 = Math.ceil(a64);
  const r5: i32 = Math.floor(a32);
  const r6: u8 = Math.round(au8);
  const r7: usize = Math.ceil(aus);
  const r8: u64 = Math.trunc(au64);
  console.log(r1, r2, r3, r4, r5, r6, r7, r8);

  const d: i64 = Math.floor(a64 / 2);
  const dt: i64 = Math.trunc(a64 / 2);
  console.log(d, dt, readRef(a64));

  const s1: f64 = Math.sqrt(aus);
  const s2: f64 = Math.sqrt(au64);
  const s3: f64 = Math.log(1 as i64);
  const s4: f64 = Math.log2(au64);
  const s5: f64 = Math.pow(2 as i32, 10 as u8);
  const s6: f64 = Math.pow(2 as i64, 0.5);
  const s7: f64 = Math.sin(0 as i32);
  const s8: f64 = Math.cos(0 as u8);
  const s9: f64 = Math.atan2(0 as i64, 1 as i64);
  const s10: f64 = Math.hypot(3 as i32, 4 as u8);
  const s11: f64 = Math.cbrt(27 as i64);
  const s12: f64 = Math.fround(a32);
  const s13: f64 = sqrtRef(aus as i64);
  console.log(s1, s2, s3, s4, s5, s7, s8, s9, s10, s11, s12, s13);
  console.log(s6 > 1.414 && s6 < 1.415);

  const num: i64 = 7;
  const den: i64 = 2;
  console.log(Math.ceil((num as f64) / (den as f64)), Math.round((num as f64) / (den as f64)));

  const f: f64 = 3.7;
  const f32a: f32 = -2.5;
  console.log(Math.floor(f), Math.ceil(f), Math.round(f), Math.trunc(f), Math.abs(a64), Math.min(a64, 3), Math.max(a64, 3), Math.abs(f32a));
}
`;

const EXPECTED = [
  "30 30",
  "-7 -7 -7 -7 42 200 9 16",
  "-3 -3 -7",
  "3 4 0 4 1024 0 1 0 5 3 42 3",
  "true",
  "4 4",
  "3 4 4 3 7 -7 3 2.5",
  "",
].join("\n");

test("integer Math calls emit direct identity for rounding and sitofp/uitofp for float functions", () => {
  const dir = scratch("fish-math-whole-ir-");
  const ir = compiledIr(
    dir,
    "ir",
    `function main() {
  const a: i64 = 9;
  const b: u8 = 4;
  const c: i64 = Math.floor(a);
  const d: u8 = Math.ceil(b);
  const s: f64 = Math.sqrt(a);
  const h: f64 = Math.hypot(a, b);
  console.log(c, d, s, h);
}
`,
  );
  assert(
    !ir.includes("@llvm.floor.f64") && !ir.includes("@llvm.ceil.f64"),
    "expected integer floor/ceil not to call float intrinsics",
  );
  assert(ir.includes("sitofp i64 "), "expected sitofp i64 to double in IR");
  assert(ir.includes("uitofp i8 "), "expected uitofp i8 to double in IR");
  assert(
    ir.includes("call double @llvm.sqrt.f64("),
    "expected @llvm.sqrt.f64 call in IR",
  );
  assert(
    ir.includes("call double @fsh_math_hypot("),
    "expected @fsh_math_hypot call in IR",
  );
  removed(dir);
});

test("integer Math functions execute identically under LLVM backend", () => {
  const dir = scratch("fish-math-whole-llvm-");
  const out = ran(dir, "llvm_run", PROGRAM, "llvm");
  same(out, EXPECTED, "LLVM backend output");
  removed(dir);
});

test("integer Math functions execute identically under native ARM64 backend", () => {
  const dir = scratch("fish-math-whole-native-");
  const out = ran(dir, "native_run", PROGRAM, "native");
  same(out, EXPECTED, "native backend output");
  removed(dir);
});

test("JS backend handles integer rounding and BigInt-held integer Math arguments", () => {
  const js = compiledJs(PROGRAM);
  assert(
    !js.includes("Math.trunc(au64)"),
    "expected integer Math.trunc(au64) to be lowered without calling Math.trunc on BigInt",
  );
  assert(
    js.includes("Math.sqrt(Number(au64))"),
    "expected Math.sqrt(au64) to convert BigInt via Number()",
  );
  assert(
    js.includes("Math.log2(Number(au64))"),
    "expected Math.log2(au64) to convert BigInt via Number()",
  );
  if (which("node") !== null) {
    const dir = scratch("fish-math-whole-js-");
    const file = join(dir, "main.mjs");
    try {
      writeFileSync(file, js);
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }
    const run = spawnSync("node", [file], { cwd: dir });
    assert(
      run.status === 0,
      `node exited ${run.status ?? -1}: ${text(run.stderr)}`,
    );
    same(text(run.stdout), EXPECTED, "JS backend output");
    removed(dir);
  }
});

test("Math.ceil and Math.round over integer division are refused with helpful diagnostics", () => {
  const dir = scratch("fish-math-whole-err-");

  const ceilDiv = failError(
    dir,
    "ceil_div",
    `function main() { const a = 7; const b = 2; console.log(Math.ceil(a / b)); }\n`,
  );
  same(ceilDiv.code, "E0111", "Math.ceil(a / b) error code");
  assert(
    ceilDiv.message.includes("already dropped the decimals") &&
      ceilDiv.message.includes("Math.ceil((a as f64) / (b as f64))"),
    `expected integer division guidance for Math.ceil, got: ${ceilDiv.message}`,
  );

  const roundDiv = failError(
    dir,
    "round_div",
    `function main() { const xs = [1, 2, 3]; console.log(Math.round(xs.length / 2)); }\n`,
  );
  same(roundDiv.code, "E0111", "Math.round(xs.length / 2) error code");
  assert(
    roundDiv.message.includes("already dropped the decimals") &&
      roundDiv.message.includes("Math.round((a as f64) / (b as f64))"),
    `expected integer division guidance for Math.round, got: ${roundDiv.message}`,
  );

  const parenCeil = failError(
    dir,
    "paren_ceil",
    `function main() { const a = 7; const b = 2; console.log(Math.ceil((a / b))); }\n`,
  );
  same(parenCeil.code, "E0111", "Math.ceil((a / b)) error code");
  assert(
    parenCeil.message.includes("already dropped the decimals"),
    `expected integer division guidance for parenthesized Math.ceil, got: ${parenCeil.message}`,
  );

  const negRound = failError(
    dir,
    "neg_round",
    `function main() { const a = 7; const b = 2; console.log(Math.round(-(a / b))); }\n`,
  );
  same(negRound.code, "E0111", "Math.round(-(a / b)) error code");
  assert(
    negRound.message.includes("already dropped the decimals"),
    `expected integer division guidance for negated Math.round, got: ${negRound.message}`,
  );

  const f32Sqrt = failError(
    dir,
    "f32_sqrt",
    `function main() { const f: f32 = 4.0; console.log(Math.sqrt(f)); }\n`,
  );
  same(f32Sqrt.code, "E0111", "Math.sqrt(f32) error code");
  assert(
    f32Sqrt.message.includes("'Math.sqrt' takes a 'number', an f64, not 'f32'"),
    `expected f32 error, got: ${f32Sqrt.message}`,
  );

  const strFloor = failError(
    dir,
    "str_floor",
    `function main() { console.log(Math.floor("hi")); }\n`,
  );
  same(strFloor.code, "E0111", "Math.floor(string) error code");
  assert(
    strFloor.message.includes("'Math.floor' takes a number"),
    `expected non-number error, got: ${strFloor.message}`,
  );

  removed(dir);
});
