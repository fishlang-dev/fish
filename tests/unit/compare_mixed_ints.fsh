import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function buildAndRun(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-mixed-ints-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const run = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(run.stderr), "", `${name} stderr`);
    assert(run.status === 0, `${name} exit code was ${run.status ?? -1}`);
    stdout = text(run.stdout);
  } catch (e) {
    assert(false, e.message);
  } finally {
    try {
      if (dir !== "") rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
  return stdout;
}

function expectError(name: string, src: string, expectedCode: string): void {
  let code = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) code = e.code;
    else assert(false, `${name}: unexpected non-CompileError: ${e.message}`);
  }
  same(code, expectedCode, `${name} error code`);
}

test(
  "mixed integer comparisons across all signs, widths, and operators",
  () => {
    const out = buildAndRun(
      "all_pairs",
      `
function main(): void {
  // xs.length (usize) vs i64 count
  const xs: i64[] = [10, 20, 30];
  const count: i64 = 3;
  const neg: i64 = -1;
  const big: i64 = 5;
  assert(xs.length === count, "usize === i64 equal");
  assert(!(xs.length !== count), "usize !== i64 equal");
  assert(!(xs.length < count), "usize < i64 equal");
  assert(xs.length <= count, "usize <= i64 equal");
  assert(!(xs.length > count), "usize > i64 equal");
  assert(xs.length >= count, "usize >= i64 equal");
  assert(count === xs.length, "i64 === usize equal");
  assert(xs.length < big, "usize < i64 larger");
  assert(count <= xs.length, "i64 <= usize equal");
  assert(neg < xs.length, "neg i64 < usize");
  assert(neg <= xs.length, "neg i64 <= usize");
  assert(!(neg > xs.length), "neg i64 > usize");
  assert(!(neg >= xs.length), "neg i64 >= usize");
  assert(xs.length > neg, "usize > neg i64");
  assert(xs.length >= neg, "usize >= neg i64");
  assert(!(xs.length < neg), "usize < neg i64");
  assert(!(xs.length <= neg), "usize <= neg i64");
  assert(xs.length !== neg, "usize !== neg i64");
  assert(!(xs.length === neg), "usize === neg i64");

  // Same-signedness different widths (signed)
  const s8min: i8 = -128 as i8;
  const s8neg: i8 = -1 as i8;
  const s8max: i8 = 127 as i8;
  const s16: i16 = -128 as i16;
  const s32: i32 = -1 as i32;
  const s64: i64 = 127;
  const sisize: isize = -1 as isize;
  const s128: i128 = -128 as i128;
  assert(s8min === s16, "i8 === i16");
  assert(s8min === s128, "i8 === i128");
  assert(s8neg === s32, "i8 === i32");
  assert(s8neg === sisize, "i8 === isize");
  assert(s8max === s64, "i8 === i64");
  assert(s8min < s8neg, "i8 < i8");
  assert(s8min < s32, "i8 < i32");
  assert(s32 > s8min, "i32 > i8");
  assert(s128 <= s16, "i128 <= i16");
  assert(s64 >= s32, "i64 >= i32");

  // Same-signedness different widths (unsigned)
  const u8max: u8 = 255 as u8;
  const u16max: u16 = 65535 as u16;
  const u32max: u32 = 4294967295 as u32;
  const u64val: u64 = 255 as u64;
  const usizeval: usize = 65535 as usize;
  const u128val: u128 = 4294967295 as u128;
  assert(u8max === u64val, "u8 === u64");
  assert(u16max === usizeval, "u16 === usize");
  assert(u32max === u128val, "u32 === u128");
  assert(u8max < u16max, "u8 < u16");
  assert(u16max < u32max, "u16 < u32");
  assert(u32max > u8max, "u32 > u8");
  assert(u128val >= u8max, "u128 >= u8");
  assert(u8max <= u128val, "u8 <= u128");

  // Mixed signed/unsigned where signed is strictly wider (i64 vs u32, i128 vs u64)
  const i64neg: i64 = -1;
  const i64pos: i64 = 4294967295;
  assert(i64neg < u32max, "i64(-1) < u32.MAX");
  assert(u32max > i64neg, "u32.MAX > i64(-1)");
  assert(i64pos === u32max, "i64 === u32.MAX");
  assert(u32max === i64pos, "u32.MAX === i64");
  const u64max: u64 = 18446744073709551615;
  const i128max: i128 = 170141183460469231731687303715884105727;
  const i128min: i128 = -170141183460469231731687303715884105728;
  const i128neg: i128 = -1;
  assert(i128max > u64max, "i128.MAX > u64.MAX");
  assert(u64max < i128max, "u64.MAX < i128.MAX");
  assert(i128neg < u64max, "i128(-1) < u64.MAX");
  assert(u64max > i128neg, "u64.MAX > i128(-1)");
  assert(i128min < u64max, "i128.MIN < u64.MAX");

  // Critical signed vs unsigned edge cases: width(S) <= width(U)
  // -1i64 vs 0u64 and u64.MAX (same bit pattern as -1i64!)
  const u64zero: u64 = 0 as u64;
  const i64max: i64 = 9223372036854775807;
  const i64min: i64 = -9223372036854775808;
  const i64zero: i64 = 0;

  // s op u: -1i64 vs 0u64
  assert(!(i64neg === u64zero), "-1i64 === 0u64");
  assert(i64neg !== u64zero, "-1i64 !== 0u64");
  assert(i64neg < u64zero, "-1i64 < 0u64");
  assert(i64neg <= u64zero, "-1i64 <= 0u64");
  assert(!(i64neg > u64zero), "-1i64 > 0u64");
  assert(!(i64neg >= u64zero), "-1i64 >= 0u64");

  // u op s: 0u64 vs -1i64
  assert(!(u64zero === i64neg), "0u64 === -1i64");
  assert(u64zero !== i64neg, "0u64 !== -1i64");
  assert(!(u64zero < i64neg), "0u64 < -1i64");
  assert(!(u64zero <= i64neg), "0u64 <= -1i64");
  assert(u64zero > i64neg, "0u64 > -1i64");
  assert(u64zero >= i64neg, "0u64 >= -1i64");

  // s op u: -1i64 vs u64.MAX (identical 64-bit pattern!)
  assert(!(i64neg === u64max), "-1i64 === u64.MAX");
  assert(i64neg !== u64max, "-1i64 !== u64.MAX");
  assert(i64neg < u64max, "-1i64 < u64.MAX");
  assert(i64neg <= u64max, "-1i64 <= u64.MAX");
  assert(!(i64neg > u64max), "-1i64 > u64.MAX");
  assert(!(i64neg >= u64max), "-1i64 >= u64.MAX");

  // u op s: u64.MAX vs -1i64
  assert(!(u64max === i64neg), "u64.MAX === -1i64");
  assert(u64max !== i64neg, "u64.MAX !== -1i64");
  assert(!(u64max < i64neg), "u64.MAX < -1i64");
  assert(!(u64max <= i64neg), "u64.MAX <= -1i64");
  assert(u64max > i64neg, "u64.MAX > -1i64");
  assert(u64max >= i64neg, "u64.MAX >= -1i64");

  // i64.MAX vs u64.MAX and i64.MAX as u64
  const u64AtI64Max: u64 = 9223372036854775807 as u64;
  assert(i64max === u64AtI64Max, "i64.MAX === u64(i64.MAX)");
  assert(u64AtI64Max === i64max, "u64(i64.MAX) === i64.MAX");
  assert(i64max < u64max, "i64.MAX < u64.MAX");
  assert(i64max <= u64max, "i64.MAX <= u64.MAX");
  assert(!(i64max > u64max), "i64.MAX > u64.MAX");
  assert(!(i64max >= u64max), "i64.MAX >= u64.MAX");
  assert(u64max > i64max, "u64.MAX > i64.MAX");
  assert(u64max >= i64max, "u64.MAX >= i64.MAX");
  assert(!(u64max < i64max), "u64.MAX < i64.MAX");
  assert(!(u64max <= i64max), "u64.MAX <= i64.MAX");
  assert(i64min < u64zero, "i64.MIN < 0u64");
  assert(u64zero > i64min, "0u64 > i64.MIN");
  assert(i64zero === u64zero, "0i64 === 0u64");
  assert(i64zero <= u64zero, "0i64 <= 0u64");
  assert(i64zero >= u64zero, "0i64 >= 0u64");

  // i8 vs u8 edge cases
  assert(!(s8neg === u8max), "-1i8 === 255u8");
  assert(s8neg !== u8max, "-1i8 !== 255u8");
  assert(s8neg < u8max, "-1i8 < 255u8");
  assert(s8neg <= u8max, "-1i8 <= 255u8");
  assert(!(s8neg > u8max), "-1i8 > 255u8");
  assert(!(s8neg >= u8max), "-1i8 >= 255u8");
  assert(u8max > s8min, "255u8 > -128i8");
  assert(s8min < u8max, "-128i8 < 255u8");

  // i128 vs u128 edge cases (both orders, all 6 operators)
  const u128zero: u128 = 0;
  const u128max: u128 = 340282366920938463463374607431768211455;
  const u128AtI128Max: u128 = 170141183460469231731687303715884105727;

  assert(!(i128neg === u128max), "-1i128 === u128.MAX");
  assert(i128neg !== u128max, "-1i128 !== u128.MAX");
  assert(i128neg < u128max, "-1i128 < u128.MAX");
  assert(i128neg <= u128max, "-1i128 <= u128.MAX");
  assert(!(i128neg > u128max), "-1i128 > u128.MAX");
  assert(!(i128neg >= u128max), "-1i128 >= u128.MAX");

  assert(!(u128max === i128neg), "u128.MAX === -1i128");
  assert(u128max !== i128neg, "u128.MAX !== -1i128");
  assert(!(u128max < i128neg), "u128.MAX < -1i128");
  assert(!(u128max <= i128neg), "u128.MAX <= -1i128");
  assert(u128max > i128neg, "u128.MAX > -1i128");
  assert(u128max >= i128neg, "u128.MAX >= -1i128");

  assert(i128min < u128zero, "i128.MIN < 0u128");
  assert(u128zero > i128min, "0u128 > i128.MIN");
  assert(i128max === u128AtI128Max, "i128.MAX === u128(i128.MAX)");
  assert(i128max < u128max, "i128.MAX < u128.MAX");
  assert(u128max > i128max, "u128.MAX > i128.MAX");
  assert(s8neg < u128max, "-1i8 < u128.MAX");
  assert(u128max > s8neg, "u128.MAX > -1i8");

  // Unions and narrowing with mixed integer equality
  const maybeCount: i64 | null = 3;
  assert(maybeCount === xs.length, "i64 | null === usize");
  const maybeU64: u64 | null = 3 as u64;
  assert(maybeU64 === count, "u64 | null === i64");
  if (count === xs.length) {
    assert(count + 1 === 4, "count stays i64 after mixed equality");
  }

  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "all mixed integer comparisons passed");
  },
  { timeout: 60_000 },
);

test(
  "comptime evaluates mixed integer comparisons by exact value",
  () => {
    const out = buildAndRun(
      "comptime_mixed",
      `
function check1(): boolean {
  const a: i64 = -1;
  const b: u64 = 18446744073709551615;
  return a < b && a <= b && !(a === b) && a !== b && !(a > b) && !(a >= b) && b > a && b >= a;
}
function check2(): boolean {
  const a: i128 = -1;
  const b: u128 = 340282366920938463463374607431768211455;
  return a < b && b > a && a !== b && !(a === b);
}
function check3(): boolean {
  const xs: i64[] = [1, 2, 3, 4];
  const n: i64 = 4;
  return xs.length === n && n <= xs.length;
}
const C1 = comptime check1();
const C2 = comptime check2();
const C3 = comptime check3();

function main(): void {
  assert(C1, "comptime i64 vs u64");
  assert(C2, "comptime i128 vs u128");
  assert(C3, "comptime usize vs i64");
  console.log("comptime-ok");
}
`,
    );
    same(out.trim(), "comptime-ok", "comptime mixed integer comparisons");
  },
  { timeout: 60_000 },
);

test("arithmetic, assignment, and int-vs-float comparisons remain refused", () => {
  expectError(
    "add_i64_usize",
    `function main(): void { const x = (1 as i64) + (1 as usize); console.log(x); }`,
    "E0111",
  );
  expectError(
    "sub_u8_i32",
    `function main(): void { const x = (1 as u8) - (1 as i32); console.log(x); }`,
    "E0111",
  );
  expectError(
    "bitand_i64_u64",
    `function main(): void { const x = (1 as i64) & (1 as u64); console.log(x); }`,
    "E0111",
  );
  expectError(
    "assign_i64_usize",
    `function main(): void { let x: i64 = 1; x = (2 as usize); console.log(x); }`,
    "E0101",
  );
  expectError(
    "eq_i64_f64",
    `function main(): void { const a: i64 = 1; const b: f64 = 1.0; console.log(a === b); }`,
    "E0112",
  );
  expectError(
    "lt_i64_f64",
    `function main(): void { const a: i64 = 1; const b: f64 = 1.0; console.log(a < b); }`,
    "E0111",
  );
  expectError(
    "eq_i64_f32",
    `function main(): void { const a: i64 = 1; const b: f32 = 1.0 as f32; console.log(a === b); }`,
    "E0112",
  );
});

test("JS backend compares mixed integer types (number vs BigInt) by exact value", () => {
  const src = `
function matchUnionNull(x: i32 | null): string {
  const five: u64 = 5;
  switch (x) {
    case null:
      return "null";
    case five:
      return "five";
    default:
      return "other";
  }
}

function matchMixedUnion(x: i32 | u64): string {
  const five32: i32 = 5 as i32;
  const six64: u64 = 6;
  switch (x) {
    case five32:
      return "five";
    case six64:
      return "six";
    default:
      return "other";
  }
}

function main(): void {
  const a: i64 = 5;
  const b: u64 = 5 as u64;
  const neg: i64 = -1;
  const umax: u64 = 18446744073709551615;
  const opt: u64 | null = 5 as u64;
  const u1: i32 | u64 = 5 as i32;
  const u2: i32 | u64 = 5 as u64;
  const r1 = a === b && b === a && !(a !== b);
  const r2 = !(neg === umax) && neg !== umax && neg < umax && umax > neg;
  const r3 = opt === a && a === opt;
  const r4 = u1 === b && b === u1 && u1 === u2 && u2 === u1;
  const r5 =
    matchUnionNull(5 as i32) === "five" &&
    matchUnionNull(null) === "null" &&
    matchMixedUnion(5 as u64) === "five" &&
    matchMixedUnion(6 as i32) === "six";
  console.log(r1, r2, r3, r4, r5);
}
`;
  let js = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    js = jsModule(checked, {
      src,
      file: "mixed_ints_js.fsh",
      sources: [],
      release: false,
      library: false,
    }).js;
  } catch (e) {
    assert(false, `jsModule failed: ${e.message}`);
  }
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-mixed-ints-js-"));
    const script = join(dir, "test.mjs");
    writeFileSync(script, js);
    const run = spawnSync("node", [script]);
    same(text(run.stderr), "", "js stderr");
    assert(run.status === 0, `node exited with ${run.status ?? -1}`);
    same(text(run.stdout).trim(), "true true true true true", "js output");
  } catch (e) {
    assert(false, e.message);
  } finally {
    try {
      if (dir !== "") rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});
