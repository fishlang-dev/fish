// C-ABI runtime unit for the 22 IEEE 754 binary64 Math functions.
// Exports the exact `fsh_math_*` C-ABI symbols matching `src/runtime/math.cpp`.

import {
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
} from "./math_core.fsh";

export function fsh_math_acos(x: f64): f64 {
  return mathAcos(x);
}

export function fsh_math_asin(x: f64): f64 {
  return mathAsin(x);
}

export function fsh_math_atan(x: f64): f64 {
  return mathAtan(x);
}

export function fsh_math_atan2(y: f64, x: f64): f64 {
  return mathAtan2(y, x);
}

export function fsh_math_cbrt(x: f64): f64 {
  return mathCbrt(x);
}

export function fsh_math_cos(x: f64): f64 {
  return mathCos(x);
}

export function fsh_math_exp(x: f64): f64 {
  return mathExp(x);
}

export function fsh_math_expm1(x: f64): f64 {
  return mathExpm1(x);
}

export function fsh_math_hypot(x: f64, y: f64): f64 {
  return mathHypot(x, y);
}

export function fsh_math_log(x: f64): f64 {
  return mathLog(x);
}

export function fsh_math_log10(x: f64): f64 {
  return mathLog10(x);
}

export function fsh_math_log1p(x: f64): f64 {
  return mathLog1p(x);
}

export function fsh_math_log2(x: f64): f64 {
  return mathLog2(x);
}

export function fsh_math_sin(x: f64): f64 {
  return mathSin(x);
}

export function fsh_math_tan(x: f64): f64 {
  return mathTan(x);
}

export function fsh_math_pow(x: f64, y: f64): f64 {
  return mathPow(x, y);
}

export function fsh_math_acosh(x: f64): f64 {
  return mathAcosh(x);
}

export function fsh_math_asinh(x: f64): f64 {
  return mathAsinh(x);
}

export function fsh_math_atanh(x: f64): f64 {
  return mathAtanh(x);
}

export function fsh_math_cosh(x: f64): f64 {
  return mathCosh(x);
}

export function fsh_math_sinh(x: f64): f64 {
  return mathSinh(x);
}

export function fsh_math_tanh(x: f64): f64 {
  return mathTanh(x);
}
