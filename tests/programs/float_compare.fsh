// case: float_total_cmp
// expect: -1 1 0 -1 1
// expect: 1 -1 0
// expect: -Infinity -1 0 0 2.5 3 NaN
import { Float } from "std:math";

function main(): void {
  console.log(`${Float.totalCmp(1, 2)} ${Float.totalCmp(2, 1)} ${Float.totalCmp(1, 1)} ${Float.totalCmp(-0, 0)} ${Float.totalCmp(0, -0)}`);
  console.log(`${Float.totalCmp(Number.NaN, Number.POSITIVE_INFINITY)} ${Float.totalCmp(-Number.NaN, Number.NEGATIVE_INFINITY)} ${Float.totalCmp(Number.NaN, Number.NaN)}`);
  const xs: f64[] = [3, Number.NaN, -1, 0, -0, Number.NEGATIVE_INFINITY, 2.5];
  console.log(xs.toSorted((a, b) => Float.totalCmp(a, b)).join(" "));
}

// case: float_approx_equal
// expect: true false false true
import { approxEqual } from "std:math";

function main(): void {
  console.log(`${approxEqual(0.1 + 0.2, 0.3, 1e-9)} ${approxEqual(1, 1.1, 0.01)} ${approxEqual(Number.NaN, Number.NaN, 1)} ${approxEqual(Number.POSITIVE_INFINITY, Number.POSITIVE_INFINITY, 0)}`);
}
