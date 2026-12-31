// `f64.toBits`, `f64.fromBits`, `f32.toBits`, `f32.fromBits`, and `Math.fma`.
// case: float_bits_f64
// expect: 0 9223372036854775808 4607182418800017408 13830554455654793216
// expect: 9218868437227405312 18442240474082181120 1
// expect: true true true true true true true
// expect: true true
function main() {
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
  const nanBits: u64 = 0x7ff8000000001234;
  console.log(
    Number.isNaN(f64.fromBits(nanBits)),
    f64.toBits(f64.fromBits(nanBits)) === nanBits,
  );
}

// case: float_bits_f32
// expect: 0 2147483648 1065353216 3212836864
// expect: 2139095040 4286578688 1
// expect: true true true true true true true
// expect: true true
function main() {
  const posZero: f32 = 0.0;
  const negZero: f32 = -0.0;
  const one: f32 = 1.0;
  const negOne: f32 = -1.0;
  const inf: f32 = 1.0 / posZero;
  const negInf: f32 = -1.0 / posZero;
  const sub: f32 = f32.fromBits(1);
  console.log(
    f32.toBits(posZero),
    f32.toBits(negZero),
    f32.toBits(one),
    f32.toBits(negOne),
  );
  console.log(f32.toBits(inf), f32.toBits(negInf), f32.toBits(sub));
  console.log(
    f32.fromBits(0) === (0.0 as f32) && 1.0 / (f32.fromBits(0) as f64) === Number.POSITIVE_INFINITY,
    1.0 / (f32.fromBits(0x80000000) as f64) === Number.NEGATIVE_INFINITY,
    f32.fromBits(0x3f800000) === one,
    f32.fromBits(0xbf800000) === negOne,
    f32.fromBits(0x7f800000) === inf,
    f32.fromBits(0xff800000) === negInf,
    f32.toBits(f32.fromBits(1)) === (1 as u32),
  );
  const nanBits: u32 = 0x7fc01234;
  const nanVal: f32 = f32.fromBits(nanBits);
  console.log(nanVal !== nanVal, f32.toBits(nanVal) === nanBits);
}

// case: math_fma
// expect: true true true true
// expect: true true true true true
function main() {
  // Single rounding: (1 + 2^-52)^2 - (1 + 2^-51) = 2^-104, whereas unfused a * a + c is 0.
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

// case: float_bits_wrong_type
// error: 'f32.toBits' takes a 'f32', not 'number'
function main() {
  const x: f64 = 1.0;
  console.log(f32.toBits(x));
}

// case: float_from_bits_wrong_type
// error: 'f64.fromBits' takes a 'u64', not 'i64'
function main() {
  const b: i64 = 0;
  console.log(f64.fromBits(b));
}

// case: math_fma_arity
// error: 'Math.fma' takes three numbers
function main() {
  console.log(Math.fma(1, 2));
}
