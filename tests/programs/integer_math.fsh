// case: integer_math_gcd_lcm
// expect: 6 6 0 5 1
// expect: 12 12 0 42
import { gcd, lcm } from "std:math";

function main(): void {
  console.log(`${gcd(12, 18)} ${gcd(-12, 18)} ${gcd(0, 0)} ${gcd(0, -5)} ${gcd(17, 5)}`);
  console.log(`${lcm(4, 6)} ${lcm(-4, 6)} ${lcm(0, 6)} ${lcm(21, 6)}`);
}

// case: integer_math_isqrt
// expect: 0 1 3 4 3037000499
import { isqrt } from "std:math";

function main(): void {
  console.log(`${isqrt(0)} ${isqrt(1)} ${isqrt(15)} ${isqrt(16)} ${isqrt(9223372036854775807)}`);
}

// case: integer_math_pow_mod
// expect: 24 2 0 136318165 576
import { powMod } from "std:math";

function main(): void {
  console.log(`${powMod(2, 10, 1000)} ${powMod(-2, 3, 5)} ${powMod(5, 0, 1)} ${powMod(3, 200, 1000000007)} ${powMod(9223372036854775807, 2, 9223372036854775783)}`);
}

// case: integer_math_checked_pow
// expect: 4611686018427387904 -9223372036854775808 -1 1 1000000000000000000
// expect: overflows
import { checkedPow } from "std:math";

function main(): void {
  console.log(`${checkedPow(2, 62) ?? 0} ${checkedPow(-2, 63) ?? 0} ${checkedPow(-1, 1000000000001) ?? 0} ${checkedPow(0, 0) ?? 0} ${checkedPow(10, 18) ?? 0}`);
  if (checkedPow(2, 63) === null) console.log("overflows");
}

// case: integer_math_gcd_overflow
// panic: attempt to calculate gcd with overflow
import { gcd } from "std:math";

function main(): void {
  const least: i64 = -9223372036854775807 - 1;
  console.log(gcd(least, 0));
}

// case: integer_math_isqrt_negative
// panic: argument of integer square root cannot be negative
import { isqrt } from "std:math";

function main(): void {
  console.log(isqrt(-1));
}
