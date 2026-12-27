// case: random_splitmix64
// expect: 16294208416658607535 7960286522194355700 487617019471545679
// expect: 0.386768045983934
// SplitMix64's reference outputs for seed 0, the same on every platform and build.
import { Random } from "std:random";
function main() {
  let r = new Random(0);
  console.log(r.next(), r.next(), r.next());
  console.log(new Random(5).random());
}
// case: random_repeatable
// expect: true true
// The same seed gives the same sequence; another seed gives another.
import { Random } from "std:random";
function main() {
  let a = new Random(42);
  let b = new Random(42);
  let c = new Random(-42);
  let same = true;
  let differs = false;
  for (let i = 0; i < 1000; i++) {
    const x = a.next();
    if (x !== b.next()) same = false;
    if (x !== c.next()) differs = true;
  }
  console.log(same, differs);
}
// case: random_ranges
// expect: true
// random() stays in [0, 1) and randomInt(min, max) in [min, max), the whole i64 range included.
import { Random } from "std:random";
function main() {
  let r = new Random(-7);
  let ok = true;
  for (let i = 0; i < 10000; i++) {
    const f = r.random();
    if (f < 0.0 || f >= 1.0) ok = false;
    const n = r.randomInt(-3, 4);
    if (n < -3 || n >= 4) ok = false;
    if (r.randomInt(-9223372036854775807 - 1, 9223372036854775807) === 9223372036854775807) ok = false;
  }
  console.log(ok);
}
// case: random_shuffle
// expect: 1,2,4,3,5,6
// expect: c,a,d,b
// expect: true
// Shuffling moves elements, so arrays of owned strings shuffle too, and keeps every element.
import { Random } from "std:random";
function main() {
  let xs = [1, 2, 3, 4, 5, 6];
  new Random(1).shuffle(xs);
  console.log(xs.join(","));
  let names = ["a", "b", "c", "d"];
  new Random(1).shuffle(names);
  console.log(names.join(","));
  let many: i64[] = [];
  for (let i = 0; i < 100; i++) many.push(i);
  new Random(9).shuffle(many);
  many.sort((x, y) => x - y);
  let kept = true;
  for (let i = 0; i < 100; i++) if (many[i as usize] !== i as i64) kept = false;
  console.log(kept);
}
// case: random_empty_range
// panic: randomInt: max (3) must be greater than min (3)
import { Random } from "std:random";
function main() {
  new Random(1).randomInt(3, 3);
}
// case: random_shuffle_null_elements
// expect: 5 3
import { Random } from "std:random";
function main() {
  let xs: (string | null)[] = [null, "a", null, "b", null];
  new Random(7).shuffle(xs);
  let nulls = 0;
  for (const x of xs) if (x === null) nulls++;
  console.log(xs.length, nulls);
}
