// case: format_number
// expect: 1,234,567.891
// expect: 1,234,567.89
// expect: -1 234 567
// expect: 1.234,50
// expect: 999
// expect: 1,000
// expect: 1
// expect: -0.00
// expect: 1e+21
// expect: NaN
// expect: 123456
// expect: 9,007,199,254,740,991
import { formatNumber } from "std:math";

function main(): void {
  console.log(formatNumber(1234567.891));
  console.log(formatNumber(1234567.891, { decimals: 2 }));
  console.log(formatNumber(-1234567, { group: " " }));
  console.log(formatNumber(1234.5, { group: ".", point: ",", decimals: 2 }));
  console.log(formatNumber(999));
  console.log(formatNumber(1000));
  console.log(formatNumber(0.5, { decimals: 0 }));
  console.log(formatNumber(-0.004, { decimals: 2 }));
  console.log(formatNumber(1e21));
  console.log(formatNumber(Number.NaN));
  console.log(formatNumber(123456, { group: "" }));
  const big: i64 = 9007199254740991;
  console.log(formatNumber(big as f64));
}
