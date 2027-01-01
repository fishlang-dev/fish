// case: arith32_helpers
// expect: -2147483648 2147483648 -1 4294967295
// expect: -2147483648 1 -32
// expect: -2147483648 2147483647
// expect: -3 4294967293 0 1661992960
// expect: -1331125385 2963841911
import {
  add32,
  floatToInt32,
  floatToUint32,
  shl32,
  sub32,
  toInt32,
  toUint32,
} from "std:math";

function main(): void {
  console.log(
    `${toInt32(2147483648)} ${toUint32(2147483648)} ${toInt32(4294967295)} ${toUint32(-1)}`,
  );
  console.log(`${shl32(1, 31)} ${shl32(1, 32)} ${shl32(0x7fffffff, 5)}`);
  console.log(`${add32(2147483647, 1)} ${sub32(-2147483648, 1)}`);
  console.log(
    `${floatToInt32(-3.7)} ${floatToUint32(-3.7)} ${floatToInt32(Number.NaN)} ${floatToInt32(1e20)}`,
  );
  const s = "The quick brown fox jumps over the lazy dog 0123456789!@#$%^&*()";
  let h: i64 = 5381;
  for (let i: usize = 0; i < s.length; i++) {
    h = toInt32(shl32(h, 5) + h + (s.charCodeAt(i) as i64));
  }
  console.log(`${h} ${toUint32(h)}`);
}
