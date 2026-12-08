// case: decimal_parse_print
// expect: 0.3 1.50 -0.05 12 0.5 5 0.00 123.45
// Parsing is exact and keeps trailing zeros as scale; 0.1 + 0.2 is 0.3.
import { Decimal, DecimalError } from "std:decimal";
function main(): void throws DecimalError {
  const a = Decimal.parse("0.1").add(Decimal.parse("0.2"));
  console.log(`${a}`, String(Decimal.parse("1.50")), Decimal.parse("-0.05").toString(), Decimal.parse("+12").toString(), Decimal.parse(".5").toString(), Decimal.parse("5.").toString(), Decimal.parse("-0.00").toString(), new Decimal(12345, 2).toString());
}
// case: decimal_parse_errors
// expect: DecimalError '' isn't a decimal number
// expect: DecimalError '-' isn't a decimal number
// expect: DecimalError '1.2.3' isn't a decimal number
// expect: DecimalError '1e5' isn't a decimal number
// expect: DecimalError ' 1' isn't a decimal number
// expect: DecimalError '0.12345678901234567890123456789' has more than 28 digits after the point
// expect: DecimalError '170141183460469231731687303715884105728' is too large for a decimal
// expect: 170141183460469231731687303715884105727
import { Decimal } from "std:decimal";
function main() {
  for (const bad of ["", "-", "1.2.3", "1e5", " 1", "0.12345678901234567890123456789", "170141183460469231731687303715884105728", "170141183460469231731687303715884105727"]) {
    try {
      console.log(Decimal.parse(bad).toString());
    } catch (e) {
      console.log(e.name, e.message);
    }
  }
}
// case: decimal_arithmetic
// expect: 9.99 -3.375 0.3333333333333333333333333333 2.5 3 3333.3333333333333333333333333333
// expect: 1.0000000000000000000000000000 0.9999999999999999999999999999 121932631356500531.347203169112635269
// expect: 1.25 -1.25
// Products keep every digit that fits, up to 28 after the point; quotients round half to even at
// 28 and drop trailing zeros.
import { Decimal } from "std:decimal";
function d(s: string): Decimal {
  try { return Decimal.parse(s); } catch (e) { return new Decimal(0); }
}
function main() {
  console.log(d("10").sub(d("0.01")).toString(), d("1.5").mul(d("-2.25")).toString(), d("1").div(d("3")).toString(), d("10").div(d("4")).toString(), d("6.00").div(d("2")).toString(), d("1").div(d("0.0003")).toString());
  const one = d("1.0000000000000000000000000000");
  console.log(one.mul(one).toString(), d("0.3333333333333333333333333333").mul(d("3")).toString(), d("123456789.123456789").mul(d("987654321.987654321")).toString());
  console.log(d("-1.25").abs().toString(), d("1.25").neg().toString());
}
// case: decimal_rounding
// expect: 2 4 -3 2.35 2.35 -2.35 -2.34 2.34
// expect: 1.23 1.2000 -0.01 7
// expect: 33.33 33.34 12345000 -4 -4
// expect: 0.0000000000000000000000000002 0.0000000000000000000000000002
import { Decimal } from "std:decimal";
function d(s: string): Decimal {
  try { return Decimal.parse(s); } catch (e) { return new Decimal(0); }
}
function main() {
  console.log(d("2.5").round(0).toString(), d("3.5").round(0).toString(), d("-2.5").round(0, "halfUp").toString(), d("2.345").round(2, "halfUp").toString(), d("2.341").round(2, "up").toString(), d("-2.341").round(2, "floor").toString(), d("-2.349").round(2, "ceiling").toString(), d("2.345").round(2, "halfDown").toString());
  console.log(d("1.234").toFixed(2), d("1.2").toFixed(4), d("-0.005").toFixed(2, "halfUp"), d("7").toFixed(0));
  console.log(d("100").div(d("3"), 2).toString(), d("100").div(d("3"), 2, "up").toString(), d("12345").div(d("0.001"), 0).toString(), d("-7").div(d("2"), 0).toString(), d("-7").div(d("2"), 0, "floor").toString());
  console.log(new Decimal(25, 1).mul(new Decimal(1, 28)).toString(), new Decimal(15, 0).mul(new Decimal(1, 28)).mul(new Decimal(1, 1)).toString());
}
// case: decimal_compare
// expect: true false 1 -1 1 0
// expect: {"price":"9.99"}
// Equality and comparison are by value, whatever the scales.
import { Decimal } from "std:decimal";
function d(s: string): Decimal {
  try { return Decimal.parse(s); } catch (e) { return new Decimal(0); }
}
function main() {
  console.log(d("1.50") === d("1.5"), d("1.50") === d("1.51"), d("1.5").compare(d("1.49")), d("-3").compare(d("2")), d("170141183460469231731687303715884105727").compare(d("1.5")), d("2").compare(d("2.000")));
  console.log(JSON.stringify({ price: d("9.99").toJSON() }));
}
// case: decimal_add_overflow
// panic: attempt to add decimals with overflow
import { Decimal } from "std:decimal";
function main() {
  console.log(new Decimal(170141183460469231731687303715884105727).add(new Decimal(1)).toString());
}
// case: decimal_mul_overflow
// panic: attempt to multiply decimals with overflow
import { Decimal } from "std:decimal";
function main() {
  const big = new Decimal(10000000000000000000000);
  console.log(big.mul(big).toString());
}
// case: decimal_divide_by_zero
// panic: attempt to divide a decimal by zero
import { Decimal } from "std:decimal";
function main() {
  console.log(new Decimal(1).div(new Decimal(0)).toString());
}
// case: decimal_bad_scale
// panic: a decimal's scale is 0 to 28, not 29
import { Decimal } from "std:decimal";
function main() {
  console.log(new Decimal(1, 29).toString());
}
