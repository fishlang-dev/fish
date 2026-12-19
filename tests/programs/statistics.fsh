// case: statistics_basic
// expect: 5 4.5 2 2 9
// expect: 2 4 7.6 9
// expect: 2
import { mean, median, percentile, stddev, min, max } from "std:math";

function main(): void {
  const xs: f64[] = [2, 4, 4, 4, 5, 5, 7, 9];
  console.log(`${mean(xs)} ${median(xs)} ${stddev(xs)} ${min(xs)} ${max(xs)}`);
  console.log(`${percentile(xs, 0)} ${percentile(xs, 25)} ${percentile(xs, 90)} ${percentile(xs, 100)}`);
  console.log(median([3, 1, 2]));
}

// case: statistics_empty_and_nan
// expect: NaN NaN NaN Infinity -Infinity
// expect: NaN NaN NaN NaN
import { mean, median, stddev, min, max } from "std:math";

function main(): void {
  const none: f64[] = [];
  console.log(`${mean(none)} ${median(none)} ${stddev(none)} ${min(none)} ${max(none)}`);
  console.log(`${mean([1, Number.NaN])} ${median([1, Number.NaN])} ${min([1, Number.NaN])} ${max([Number.NaN, 1])}`);
}

// case: statistics_signed_zero_and_compensation
// expect: -Infinity Infinity
// expect: 0.3333333333333333
import { mean, min, max } from "std:math";

function main(): void {
  console.log(`${1 / min([0, -0])} ${1 / max([-0, 0])}`);
  console.log(mean([1e100, 1.0, -1e100]));
}

// case: statistics_percentile_range
// panic: percentile: p must be from 0 to 100, not 101
import { percentile } from "std:math";

function main(): void {
  console.log(percentile([1, 2], 101));
}
