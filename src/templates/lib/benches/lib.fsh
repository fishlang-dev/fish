import { gcd, sumTo } from "../src/lib.fsh";

bench("gcd 1071 and 462", () => {
  blackBox(gcd(blackBox(1071), blackBox(462)));
});

bench("sumTo 1000", () => {
  blackBox(sumTo(blackBox(1000)));
});
