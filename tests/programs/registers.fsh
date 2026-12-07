// case: registers_live_across_calls
// expect: 78
// expect: 12 1
function bump(x: i64): i64 {
  return x + 1;
}
function main() {
  const a = bump(0);
  const b = bump(1);
  const c = bump(2);
  const d = bump(3);
  const e = bump(4);
  const f = bump(5);
  const g = bump(6);
  const h = bump(7);
  const i = bump(8);
  const j = bump(9);
  const k = bump(10);
  const l = bump(11);
  console.log(a + b + c + d + e + f + g + h + i + j + k + l);
  console.log(l, a);
}
// case: registers_loop_phis
// expect: 832040 1346269
// expect: 55
function main() {
  let a: i64 = 0;
  let b: i64 = 1;
  for (let n = 0; n < 30; n++) {
    const t = a + b;
    a = b;
    b = t;
  }
  console.log(a, b);
  let sum: i64 = 0;
  let i: i64 = 10;
  while (i > 0) {
    sum += i;
    i--;
  }
  console.log(sum);
}
// case: registers_floats_across_calls
// expect: 9
// expect: 2.25 0.5
function half(x: f64): f64 {
  return x / 2;
}
function main() {
  const p = half(3.0);
  const q = half(1.0);
  const r = half(9.0);
  const s = half(5.0);
  console.log(p + q + r + s);
  console.log(p * p, q);
}
// case: registers_many_parameters
// expect: 55 16.5
// expect: 3628800
function spread(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64, h: i64, i: i64, j: i64, x: f64, y: f64): string {
  const ints = a + b + c + d + e + f + g + h + i + j;
  return `${ints} ${x + y}`;
}
function factorial(n: i64): i64 {
  if (n <= 1) return 1;
  return n * factorial(n - 1);
}
function main() {
  console.log(spread(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 6.5, 10.0));
  console.log(factorial(10));
}
// case: registers_narrow_integers
// expect: 100 200 65535
// expect: -1
function main() {
  const a: u8 = 200;
  const b: u8 = 100;
  const sum = a - b;
  const c: u16 = 65535;
  const d: i32 = -1;
  console.log(sum, a, c);
  console.log(d);
}
