// Unit tests for the pure-Fish Math runtime (`src/runtime/fish/math_core.fsh` and
// C-ABI exports in `src/runtime/fish/math.fsh`). Verifies all 22 functions across
// IEEE 754 special values, subnormals, domain boundaries, large trig arguments,
// and bit-exact / <= 1 ULP accuracy against built-in `Math.*`.

import {
  bitsToF64,
  f64ToBits,
  mathAcos,
  mathAcosh,
  mathAsin,
  mathAsinh,
  mathAtan,
  mathAtan2,
  mathAtanh,
  mathCbrt,
  mathCos,
  mathCosh,
  mathExp,
  mathExpm1,
  mathHypot,
  mathLog,
  mathLog10,
  mathLog1p,
  mathLog2,
  mathPow,
  mathSin,
  mathSinh,
  mathTan,
  mathTanh,
} from "../../src/runtime/fish/math_core.fsh";

import {
  fsh_math_acos,
  fsh_math_acosh,
  fsh_math_asin,
  fsh_math_asinh,
  fsh_math_atan,
  fsh_math_atan2,
  fsh_math_atanh,
  fsh_math_cbrt,
  fsh_math_cos,
  fsh_math_cosh,
  fsh_math_exp,
  fsh_math_expm1,
  fsh_math_hypot,
  fsh_math_log,
  fsh_math_log10,
  fsh_math_log1p,
  fsh_math_log2,
  fsh_math_pow,
  fsh_math_sin,
  fsh_math_sinh,
  fsh_math_tan,
  fsh_math_tanh,
} from "../../src/runtime/fish/math.fsh";

import {
  isKnownRuntimeUnit,
  parseRuntimeUnitFlags,
  runtimeUnitSpec,
} from "../../src/runtime_units.fsh";

const NAN: f64 = bitsToF64(0x7ff8000000000000 as u64);
const POS_INF: f64 = bitsToF64(0x7ff0000000000000 as u64);
const NEG_INF: f64 = bitsToF64((0xfff0 as u64) << 48);
const MIN_SUB: f64 = bitsToF64(0x0000000000000001 as u64);
const MAX_SUB: f64 = bitsToF64(0x000fffffffffffff as u64);
const MIN_NORM: f64 = bitsToF64(0x0010000000000000 as u64);
const MAX_FINITE: f64 = bitsToF64(0x7fefffffffffffff as u64);

function isNaNVal(x: f64): boolean {
  const u = f64ToBits(x);
  return (
    ((u >> 52) & 0x7ff) === 0x7ff && (u & (0x000fffffffffffff as u64)) !== 0
  );
}

function assertBitExact(got: f64, expected: f64, label: string): void {
  if (isNaNVal(expected)) {
    assert(isNaNVal(got), `${label}: expected NaN, got ${got}`);
    return;
  }
  const gb = f64ToBits(got);
  const eb = f64ToBits(expected);
  assert(
    gb === eb,
    `${label}: bit mismatch got=${got} (0x${gb.toString(16)}) expected=${expected} (0x${eb.toString(16)})`,
  );
}

function assertWithin1Ulp(got: f64, expected: f64, label: string): void {
  if (isNaNVal(expected)) {
    assert(isNaNVal(got), `${label}: expected NaN, got ${got}`);
    return;
  }
  const gb = f64ToBits(got);
  const eb = f64ToBits(expected);
  if (gb === eb) return;
  assert(
    !(got === 0.0 && expected === 0.0),
    `${label}: zero sign mismatch got=0x${gb.toString(16)} expected=0x${eb.toString(16)}`,
  );
  const diff = gb >= eb ? gb - eb : eb - gb;
  assert(
    diff <= 1,
    `${label}: ULP diff ${diff} > 1 (got=${got} 0x${gb.toString(16)} expected=${expected} 0x${eb.toString(16)})`,
  );
}

test("math runtime unit is registered in runtime_units.fsh", () => {
  assert(isKnownRuntimeUnit("math"), "math unit should be registered");
  const spec = runtimeUnitSpec("math");
  assert(spec !== undefined, "math spec should exist");
  assert(
    spec!.cSource === "src/runtime/math.cpp",
    "cSource should be math.cpp",
  );
  assert(
    spec!.fishSource === "src/runtime/fish/math.fsh",
    "fishSource should be math.fsh",
  );
  assert(spec!.defaultBackend === "c", "default backend should stay c");
  const parsed = parseRuntimeUnitFlags(["math=fish"], {
    availableFishPorts: new Set<string>(["math"]),
  });
  assert(parsed.ok, "math=fish should parse cleanly");
});

test("exponential and logarithmic special values and accuracy", () => {
  // exp
  assertBitExact(mathExp(NAN), NAN, "exp(NaN)");
  assertBitExact(mathExp(0.0), 1.0, "exp(0)");
  assertBitExact(mathExp(-0.0), 1.0, "exp(-0)");
  assertBitExact(mathExp(POS_INF), POS_INF, "exp(+Inf)");
  assertBitExact(mathExp(NEG_INF), 0.0, "exp(-Inf)");
  assertBitExact(mathExp(710.0), POS_INF, "exp(710)");
  assertBitExact(
    mathExp(709.782712893384),
    Math.exp(709.782712893384),
    "exp(709.782712893384)",
  );
  assertBitExact(mathExp(-746.0), 0.0, "exp(-746)");
  for (const x of [
    -745.0, -720.5, -708.5, -10.0, -1.0, -0.5, 0.5, 1.0, 10.0, 709.0,
  ]) {
    assertWithin1Ulp(mathExp(x), Math.exp(x), `exp(${x})`);
  }

  // expm1
  assertBitExact(mathExpm1(NAN), NAN, "expm1(NaN)");
  assertBitExact(mathExpm1(0.0), 0.0, "expm1(+0)");
  assertBitExact(mathExpm1(-0.0), -0.0, "expm1(-0)");
  assertBitExact(mathExpm1(POS_INF), POS_INF, "expm1(+Inf)");
  assertBitExact(mathExpm1(NEG_INF), -1.0, "expm1(-Inf)");
  assertBitExact(
    mathExpm1(709.782712893384),
    Math.expm1(709.782712893384),
    "expm1(709.782712893384)",
  );
  for (const x of [-100.0, -1.0, -1e-12, 1e-15, 0.25, 1.0, 20.0]) {
    assertWithin1Ulp(mathExpm1(x), Math.expm1(x), `expm1(${x})`);
  }

  // log, log1p, log2, log10
  assertBitExact(mathLog(NAN), NAN, "log(NaN)");
  assertBitExact(mathLog(-1.0), NAN, "log(-1)");
  assertBitExact(mathLog(0.0), NEG_INF, "log(0)");
  assertBitExact(mathLog(-0.0), NEG_INF, "log(-0)");
  assertBitExact(mathLog(1.0), 0.0, "log(1)");
  assertBitExact(mathLog(POS_INF), POS_INF, "log(+Inf)");
  for (const x of [
    MIN_SUB,
    MAX_SUB,
    MIN_NORM,
    0.1,
    0.75,
    1.5,
    2.0,
    10.0,
    1e100,
    MAX_FINITE,
  ]) {
    assertWithin1Ulp(mathLog(x), Math.log(x), `log(${x})`);
    assertWithin1Ulp(mathLog2(x), Math.log2(x), `log2(${x})`);
    assertWithin1Ulp(mathLog10(x), Math.log10(x), `log10(${x})`);
  }
  assertBitExact(mathLog2(1024.0), 10.0, "log2(1024)");
  assertBitExact(mathLog10(1000.0), 3.0, "log10(1000)");
  assertBitExact(mathLog10(1e15), 15.0, "log10(1e15)");

  assertBitExact(mathLog1p(NAN), NAN, "log1p(NaN)");
  assertBitExact(mathLog1p(-2.0), NAN, "log1p(-2)");
  assertBitExact(mathLog1p(-1.0), NEG_INF, "log1p(-1)");
  assertBitExact(mathLog1p(0.0), 0.0, "log1p(+0)");
  assertBitExact(mathLog1p(-0.0), -0.0, "log1p(-0)");
  assertBitExact(mathLog1p(POS_INF), POS_INF, "log1p(+Inf)");
  for (const x of [-0.9999, -0.5, -1e-12, 1e-15, 0.05, 1.0, 1e20]) {
    assertWithin1Ulp(mathLog1p(x), Math.log1p(x), `log1p(${x})`);
  }
});

test("pow, cbrt, and hypot special values and accuracy", () => {
  // ECMAScript pow rules
  assertBitExact(mathPow(1.0, NAN), NAN, "pow(1, NaN)");
  assertBitExact(mathPow(1.0, POS_INF), NAN, "pow(1, +Inf)");
  assertBitExact(mathPow(-1.0, POS_INF), NAN, "pow(-1, +Inf)");
  assertBitExact(mathPow(1.0, NEG_INF), NAN, "pow(1, -Inf)");
  assertBitExact(mathPow(-1.0, NEG_INF), NAN, "pow(-1, -Inf)");
  assertBitExact(mathPow(NAN, 0.0), 1.0, "pow(NaN, 0)");
  assertBitExact(mathPow(NAN, -0.0), 1.0, "pow(NaN, -0)");
  assertBitExact(mathPow(-0.0, 3.0), -0.0, "pow(-0, 3)");
  assertBitExact(mathPow(-0.0, 2.0), 0.0, "pow(-0, 2)");
  assertBitExact(mathPow(-0.0, -3.0), NEG_INF, "pow(-0, -3)");
  assertBitExact(mathPow(-0.0, -2.0), POS_INF, "pow(-0, -2)");
  assertBitExact(mathPow(-2.0, 0.5), NAN, "pow(-2, 0.5)");
  assertBitExact(mathPow(-2.0, 3.0), -8.0, "pow(-2, 3)");
  assertBitExact(mathPow(2.0, 10.0), 1024.0, "pow(2, 10)");
  assertWithin1Ulp(mathPow(3.5, 4.25), Math.pow(3.5, 4.25), "pow(3.5, 4.25)");
  assertWithin1Ulp(
    mathPow(1.0001, 10000.0),
    Math.pow(1.0001, 10000.0),
    "pow(1.0001, 10000)",
  );
  assertBitExact(mathPow(1.5, 1e305), POS_INF, "pow(1.5, 1e305)");
  assertBitExact(mathPow(1.5, -1e305), 0.0, "pow(1.5, -1e305)");
  assertBitExact(mathPow(3.0, MAX_FINITE), POS_INF, "pow(3.0, MAX_FINITE)");

  // cbrt
  assertBitExact(mathCbrt(NAN), NAN, "cbrt(NaN)");
  assertBitExact(mathCbrt(0.0), 0.0, "cbrt(+0)");
  assertBitExact(mathCbrt(-0.0), -0.0, "cbrt(-0)");
  assertBitExact(mathCbrt(POS_INF), POS_INF, "cbrt(+Inf)");
  assertBitExact(mathCbrt(NEG_INF), NEG_INF, "cbrt(-Inf)");
  for (const x of [
    MIN_SUB,
    -MIN_SUB,
    -27.0,
    -1.0,
    0.125,
    8.0,
    27.0,
    1e100,
    -1e-100,
  ]) {
    assertWithin1Ulp(mathCbrt(x), Math.cbrt(x), `cbrt(${x})`);
  }

  // hypot
  assertBitExact(mathHypot(POS_INF, NAN), POS_INF, "hypot(+Inf, NaN)");
  assertBitExact(mathHypot(NAN, NEG_INF), POS_INF, "hypot(NaN, -Inf)");
  assertBitExact(mathHypot(NAN, 1.0), NAN, "hypot(NaN, 1)");
  assertBitExact(mathHypot(0.0, -0.0), 0.0, "hypot(0, -0)");
  assertBitExact(mathHypot(3.0, 4.0), 5.0, "hypot(3, 4)");
  assertWithin1Ulp(
    mathHypot(1e300, 1e300),
    Math.hypot(1e300, 1e300),
    "hypot(1e300, 1e300)",
  );
  assertWithin1Ulp(
    mathHypot(1e-300, 1e-300),
    Math.hypot(1e-300, 1e-300),
    "hypot(1e-300, 1e-300)",
  );
  assertWithin1Ulp(
    mathHypot(MIN_SUB, MIN_SUB),
    Math.hypot(MIN_SUB, MIN_SUB),
    "hypot(MIN_SUB, MIN_SUB)",
  );
});

test("trigonometric and inverse trigonometric functions including Payne-Hanek", () => {
  assertBitExact(mathSin(NAN), NAN, "sin(NaN)");
  assertBitExact(mathSin(POS_INF), NAN, "sin(+Inf)");
  assertBitExact(mathSin(0.0), 0.0, "sin(+0)");
  assertBitExact(mathSin(-0.0), -0.0, "sin(-0)");
  assertBitExact(mathCos(NAN), NAN, "cos(NaN)");
  assertBitExact(mathCos(POS_INF), NAN, "cos(+Inf)");
  assertBitExact(mathCos(0.0), 1.0, "cos(0)");
  assertBitExact(mathTan(NAN), NAN, "tan(NaN)");
  assertBitExact(mathTan(0.0), 0.0, "tan(+0)");
  assertBitExact(mathTan(-0.0), -0.0, "tan(-0)");

  for (const x of [
    -1e300, -1e100, -1e10, -100.0, -3.141592653589793, -1.0, -0.1, 0.1, 1.0,
    3.141592653589793, 1e10, 1e50, 1e100, 1e300,
  ]) {
    assertWithin1Ulp(mathSin(x), Math.sin(x), `sin(${x})`);
    assertWithin1Ulp(mathCos(x), Math.cos(x), `cos(${x})`);
    assertWithin1Ulp(mathTan(x), Math.tan(x), `tan(${x})`);
  }

  // asin, acos, atan, atan2
  assertBitExact(mathAsin(NAN), NAN, "asin(NaN)");
  assertBitExact(mathAsin(1.1), NAN, "asin(1.1)");
  assertBitExact(mathAsin(-1.1), NAN, "asin(-1.1)");
  assertBitExact(mathAsin(-0.0), -0.0, "asin(-0)");
  assertBitExact(mathAcos(NAN), NAN, "acos(NaN)");
  assertBitExact(mathAcos(1.1), NAN, "acos(1.1)");
  assertBitExact(mathAcos(1.0), 0.0, "acos(1)");
  for (const x of [-1.0, -0.999999, -0.5, -1e-10, 0.0, 0.5, 0.999999, 1.0]) {
    assertWithin1Ulp(mathAsin(x), Math.asin(x), `asin(${x})`);
    assertWithin1Ulp(mathAcos(x), Math.acos(x), `acos(${x})`);
  }

  assertBitExact(mathAtan(NAN), NAN, "atan(NaN)");
  assertBitExact(mathAtan(-0.0), -0.0, "atan(-0)");
  assertBitExact(mathAtan(POS_INF), Math.atan(POS_INF), "atan(+Inf)");
  assertBitExact(mathAtan(NEG_INF), Math.atan(NEG_INF), "atan(-Inf)");
  for (const x of [-1e20, -10.0, -1.0, -0.25, 0.25, 1.0, 10.0, 1e20]) {
    assertWithin1Ulp(mathAtan(x), Math.atan(x), `atan(${x})`);
  }

  // atan2 quadrants and signed zeros
  assertBitExact(mathAtan2(0.0, 0.0), Math.atan2(0.0, 0.0), "atan2(+0, +0)");
  assertBitExact(mathAtan2(-0.0, 0.0), Math.atan2(-0.0, 0.0), "atan2(-0, +0)");
  assertBitExact(mathAtan2(0.0, -0.0), Math.atan2(0.0, -0.0), "atan2(+0, -0)");
  assertBitExact(
    mathAtan2(-0.0, -0.0),
    Math.atan2(-0.0, -0.0),
    "atan2(-0, -0)",
  );
  assertBitExact(
    mathAtan2(POS_INF, POS_INF),
    Math.atan2(POS_INF, POS_INF),
    "atan2(+Inf, +Inf)",
  );
  assertBitExact(
    mathAtan2(NEG_INF, NEG_INF),
    Math.atan2(NEG_INF, NEG_INF),
    "atan2(-Inf, -Inf)",
  );
  assertWithin1Ulp(mathAtan2(1.0, 2.0), Math.atan2(1.0, 2.0), "atan2(1, 2)");
  assertWithin1Ulp(
    mathAtan2(-3.0, -4.0),
    Math.atan2(-3.0, -4.0),
    "atan2(-3, -4)",
  );
  assertWithin1Ulp(
    mathAtan2(1e-300, 1e-299),
    Math.atan2(1e-300, 1e-299),
    "atan2(1e-300, 1e-299)",
  );
});

test("hyperbolic functions special values and accuracy", () => {
  assertBitExact(mathSinh(NAN), NAN, "sinh(NaN)");
  assertBitExact(mathSinh(-0.0), -0.0, "sinh(-0)");
  assertBitExact(mathSinh(POS_INF), POS_INF, "sinh(+Inf)");
  assertBitExact(mathSinh(NEG_INF), NEG_INF, "sinh(-Inf)");

  assertBitExact(mathCosh(NAN), NAN, "cosh(NaN)");
  assertBitExact(mathCosh(0.0), 1.0, "cosh(0)");
  assertBitExact(mathCosh(NEG_INF), POS_INF, "cosh(-Inf)");

  assertBitExact(mathTanh(NAN), NAN, "tanh(NaN)");
  assertBitExact(mathTanh(-0.0), -0.0, "tanh(-0)");
  assertBitExact(mathTanh(POS_INF), 1.0, "tanh(+Inf)");
  assertBitExact(mathTanh(NEG_INF), -1.0, "tanh(-Inf)");

  for (const x of [
    -710.0, -25.0, -2.0, -0.5, -1e-10, 1e-10, 0.5, 2.0, 25.0, 710.0,
  ]) {
    assertWithin1Ulp(mathSinh(x), Math.sinh(x), `sinh(${x})`);
    assertWithin1Ulp(mathCosh(x), Math.cosh(x), `cosh(${x})`);
    assertWithin1Ulp(mathTanh(x), Math.tanh(x), `tanh(${x})`);
  }

  assertBitExact(mathAsinh(NAN), NAN, "asinh(NaN)");
  assertBitExact(mathAsinh(-0.0), -0.0, "asinh(-0)");
  assertBitExact(mathAsinh(POS_INF), POS_INF, "asinh(+Inf)");
  assertBitExact(mathAsinh(NEG_INF), NEG_INF, "asinh(-Inf)");
  for (const x of [-1e100, -10.0, -0.5, -1e-10, 1e-10, 0.5, 10.0, 1e100]) {
    assertWithin1Ulp(mathAsinh(x), Math.asinh(x), `asinh(${x})`);
  }

  assertBitExact(mathAcosh(NAN), NAN, "acosh(NaN)");
  assertBitExact(mathAcosh(0.5), NAN, "acosh(0.5)");
  assertBitExact(mathAcosh(1.0), 0.0, "acosh(1)");
  assertBitExact(mathAcosh(POS_INF), POS_INF, "acosh(+Inf)");
  for (const x of [1.0000001, 1.5, 2.0, 10.0, 1e10, 1e100]) {
    assertWithin1Ulp(mathAcosh(x), Math.acosh(x), `acosh(${x})`);
  }

  assertBitExact(mathAtanh(NAN), NAN, "atanh(NaN)");
  assertBitExact(mathAtanh(1.5), NAN, "atanh(1.5)");
  assertBitExact(mathAtanh(-1.5), NAN, "atanh(-1.5)");
  assertBitExact(mathAtanh(1.0), POS_INF, "atanh(1)");
  assertBitExact(mathAtanh(-1.0), NEG_INF, "atanh(-1)");
  assertBitExact(mathAtanh(-0.0), -0.0, "atanh(-0)");
  for (const x of [-0.999999, -0.5, -1e-10, 1e-10, 0.5, 0.999999]) {
    assertWithin1Ulp(mathAtanh(x), Math.atanh(x), `atanh(${x})`);
  }
});

test("C-ABI fsh_math_* exports in math.fsh match Math.*", () => {
  assertWithin1Ulp(fsh_math_acos(0.5), Math.acos(0.5), "fsh_math_acos");
  assertWithin1Ulp(fsh_math_acosh(2.5), Math.acosh(2.5), "fsh_math_acosh");
  assertWithin1Ulp(fsh_math_asin(0.5), Math.asin(0.5), "fsh_math_asin");
  assertWithin1Ulp(fsh_math_asinh(1.5), Math.asinh(1.5), "fsh_math_asinh");
  assertWithin1Ulp(fsh_math_atan(1.5), Math.atan(1.5), "fsh_math_atan");
  assertWithin1Ulp(
    fsh_math_atan2(1.5, -2.5),
    Math.atan2(1.5, -2.5),
    "fsh_math_atan2",
  );
  assertWithin1Ulp(fsh_math_atanh(0.5), Math.atanh(0.5), "fsh_math_atanh");
  assertWithin1Ulp(fsh_math_cbrt(27.0), Math.cbrt(27.0), "fsh_math_cbrt");
  assertWithin1Ulp(fsh_math_cos(1.23), Math.cos(1.23), "fsh_math_cos");
  assertWithin1Ulp(fsh_math_cosh(1.23), Math.cosh(1.23), "fsh_math_cosh");
  assertWithin1Ulp(fsh_math_exp(1.23), Math.exp(1.23), "fsh_math_exp");
  assertWithin1Ulp(fsh_math_expm1(0.01), Math.expm1(0.01), "fsh_math_expm1");
  assertWithin1Ulp(
    fsh_math_hypot(3.0, 4.0),
    Math.hypot(3.0, 4.0),
    "fsh_math_hypot",
  );
  assertWithin1Ulp(fsh_math_log(2.5), Math.log(2.5), "fsh_math_log");
  assertWithin1Ulp(fsh_math_log10(250.0), Math.log10(250.0), "fsh_math_log10");
  assertWithin1Ulp(fsh_math_log1p(0.01), Math.log1p(0.01), "fsh_math_log1p");
  assertWithin1Ulp(fsh_math_log2(12.0), Math.log2(12.0), "fsh_math_log2");
  assertWithin1Ulp(fsh_math_pow(2.5, 3.5), Math.pow(2.5, 3.5), "fsh_math_pow");
  assertWithin1Ulp(fsh_math_sin(1.23), Math.sin(1.23), "fsh_math_sin");
  assertWithin1Ulp(fsh_math_sinh(1.23), Math.sinh(1.23), "fsh_math_sinh");
  assertWithin1Ulp(fsh_math_tan(1.23), Math.tan(1.23), "fsh_math_tan");
  assertWithin1Ulp(fsh_math_tanh(1.23), Math.tanh(1.23), "fsh_math_tanh");
});
