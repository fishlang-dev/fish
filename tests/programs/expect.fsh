// std:test's expect with Jest's matchers, which panic when the value doesn't match.
// case: expect_matchers_passing
// expect: all passed
import { expect } from "std:test";
function fails(): void throws Error {
  throw new Error("went boom");
}
function maybe(given: boolean): string | undefined {
  return given ? "x" : undefined;
}
function nothing(given: boolean): i64 | null {
  return given ? 1 : null;
}
function main() {
  expect(1 + 1).toBe(2);
  expect({ a: 1, b: [1, 2] }).toEqual({ a: 1, b: [1, 2] });
  expect([1, 2]).toStrictEqual([1, 2]);
  expect(3).not.toBe(4);
  expect(3).toBeGreaterThan(2);
  expect(3).toBeGreaterThanOrEqual(3);
  expect(2.5).toBeLessThan(3);
  expect(2).toBeLessThanOrEqual(2);
  expect(3).not.toBeGreaterThan(3);
  expect(0.1 + 0.2).toBeCloseTo(0.3);
  expect(0.123).toBeCloseTo(0.12, 1);
  expect(0.2).not.toBeCloseTo(0.3);
  expect([1, 2, 3]).toContain(2);
  expect("hello").toContain("ell");
  expect([1, 2, 3]).not.toContain(4);
  expect([1, 2, 3]).toHaveLength(3);
  expect("abc").toHaveLength(3);
  expect("hello").toMatch(/^h.*o$/);
  expect("hello").toMatch("ll");
  expect("hello").not.toMatch(/z/);
  expect(nothing(false)).toBeNull();
  expect(nothing(true)).not.toBeNull();
  expect(maybe(false)).toBeUndefined();
  expect(maybe(true)).toBeDefined();
  expect(() => fails()).toThrow();
  expect(() => fails()).toThrow("boom");
  expect(() => fails()).toThrow(/bo+m/);
  expect(() => fails()).not.toThrow("other");
  console.log("all passed");
}
// case: expect_to_be_failing
// panic: expect(received).toBe(expected)
// stderr: Expected: 2
// stderr: Received: 1
import { expect } from "std:test";
function main() {
  expect(1).toBe(2);
}
// case: expect_not_failing
// panic: expect(received).not.toEqual(expected)
// stderr: Expected: not [ 1 ]
// stderr: Received: [ 1 ]
import { expect } from "std:test";
function main() {
  expect([1]).not.toEqual([1]);
}
// case: expect_greater_than_failing
// panic: expect(received).toBeGreaterThan(expected)
// stderr: Expected: > 2
// stderr: Received: 1
import { expect } from "std:test";
function main() {
  expect(1).toBeGreaterThan(2);
}
// case: expect_to_contain_failing
// panic: expect(received).toContain(expected)
// stderr: Expected: 4
import { expect } from "std:test";
function main() {
  expect([1, 2, 3]).toContain(4);
}
// case: expect_to_match_failing
// panic: expect(received).toMatch(expected)
// stderr: Expected: /^z/
// stderr: Received: 'hello'
import { expect } from "std:test";
function main() {
  expect("hello").toMatch(/^z/);
}
// case: expect_to_be_null_failing
// panic: expect(received).toBeNull()
// stderr: Expected: null
// stderr: Received: 1
import { expect } from "std:test";
function nothing(given: boolean): i64 | null {
  return given ? 1 : null;
}
function main() {
  expect(nothing(true)).toBeNull();
}
// case: expect_to_throw_failing
// panic: expect(received).toThrow()
// stderr: Received function did not throw
import { expect } from "std:test";
function quiet(): void throws Error {}
function main() {
  expect(() => quiet()).toThrow();
}
// case: expect_not_to_throw_failing
// panic: expect(received).not.toThrow("boom")
// stderr: Received function threw an error matching "boom"
import { expect } from "std:test";
function fails(): void throws Error {
  throw new Error("boom");
}
function main() {
  expect(() => fails()).not.toThrow("boom");
}
// case: expect_not_alone
// panic: 'not' is written before a matcher, as in 'expect(x).not.toBe(y)'
import { expect } from "std:test";
function main() {
  const negated = expect(1).not;
  negated.toBe(1);
}
// case: expect_matcher_arity
// error: expect_matcher_arity.fsh:4:3: error[E0504]: 'toBeGreaterThan' takes the value to compare with
import { expect } from "std:test";
function main() {
  expect(1).toBeGreaterThan();
}
// case: expect_close_to_digits_not_a_literal
// error: 'toBeCloseTo' takes its digits as a whole number literal from 0 to 15
import { expect } from "std:test";
function main() {
  const digits: i64 = 3;
  expect(1.0).toBeCloseTo(1.0, digits);
}
// case: expect_to_throw_message_not_a_literal
// error: 'toThrow' takes a string or regex literal the error's message must match
import { expect } from "std:test";
function fails(): void throws Error {
  throw new Error("boom");
}
function main() {
  const message = "boom";
  expect(() => fails()).toThrow(message);
}
