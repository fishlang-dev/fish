import { clamp, gcd, sumTo } from "../src/lib.fsh";

test("clamp bounds values to the inclusive range", () => {
  assert(clamp(5, 0, 10) === 5);
  assert(clamp(-3, 0, 10) === 0);
  assert(clamp(42, 0, 10) === 10);
});

test("gcd computes greatest common divisors", () => {
  assert(gcd(48, 18) === 6);
  assert(gcd(17, 13) === 1);
  assert(gcd(-24, 36) === 12);
});

test("sumTo sums 1..n", () => {
  assert(sumTo(0) === 0);
  assert(sumTo(10) === 55);
  assert(sumTo(100) === 5050);
});
