// case: to_precision_values
// expect: 123.5 0.00012 1.2e+5 3 1.4 -1.00
// expect: 0.00 0.0 1.00e+21 1.2e-7 123.456 5.00
// expect: 1.3 1.4 0.1000000015
function main(): void {
  const n = 123456;
  console.log((123.456).toPrecision(4), (0.000123).toPrecision(2), n.toPrecision(2), (2.5).toPrecision(1), (1.45).toPrecision(2), (-1.005).toPrecision(3));
  const five = 5;
  console.log((0.0).toPrecision(3), (-0.0).toPrecision(2), (1e21).toPrecision(3), (1.23e-7).toPrecision(2), (123.456).toPrecision(), five.toPrecision(3));
  const f: f32 = 0.1;
  console.log((1.25).toPrecision(2), (1.35).toPrecision(2), f.toPrecision(10));
}

// case: to_exponential_values
// expect: 1.23e+2 0e+0 1.23456e+2 5e-1 -1.500e-10 5e-324
// expect: 2.6e+2
function main(): void {
  console.log((123.456).toExponential(2), (0.0).toExponential(), (123.456).toExponential(), (0.5).toExponential(0), (-1.5e-10).toExponential(3), (5e-324).toExponential());
  const b: u8 = 255;
  console.log(b.toExponential(1));
}

// case: to_precision_non_finite_ignore_range
// expect: NaN Infinity -Infinity
function main(): void {
  console.log(Number.NaN.toPrecision(200), Number.POSITIVE_INFINITY.toExponential(-1), Number.NEGATIVE_INFINITY.toPrecision(2));
}

// case: to_precision_range
// panic: toPrecision() argument must be between 1 and 100
function main(): void {
  const digits = 0;
  console.log((1.5).toPrecision(digits));
}

// case: to_exponential_range
// panic: toExponential() argument must be between 0 and 100
function main(): void {
  console.log((1.5).toExponential(101));
}

// case: to_precision_digits_type
// error: 'toPrecision' takes its digits as an 'i64', not 'number'
function main(): void {
  console.log((1.5).toPrecision(2.5));
}
