// Async and pattern assertions in std:assert, node:assert and node:assert/strict.

// case: assert_fail_default
// panic: assert_fail_default.fsh:5:3:
// panic: Failed
import { fail } from "std:assert";
function main() {
  fail();
}

// case: assert_fail_message
// panic: assert_fail_message.fsh:5:3:
// panic: should not reach here
import assert from "node:assert";
function main() {
  assert.fail("should not reach here");
}

// case: assert_fail_never_type
// expect: 42
import { fail } from "node:assert/strict";
function pick(flag: boolean): i64 {
  if (flag) return 42;
  fail("flag was false");
}
function main() {
  console.log(pick(true));
}

// case: assert_match_pass
// expect: matched
import assert from "std:assert";
import { match, doesNotMatch } from "node:assert";
import { match as strictMatch, doesNotMatch as strictDoesNotMatch } from "node:assert/strict";
function main() {
  const s = "hello 123";
  const digits = /\d+/;
  const made = new RegExp("^hello");
  match(s, /^hello \d+$/);
  assert.match(s, digits);
  strictMatch(s, made, "should start with hello");
  doesNotMatch(s, /xyz/);
  assert.doesNotMatch("world", digits);
  strictDoesNotMatch("world", made, "should not start with hello");
  console.log("matched");
}

// case: assert_match_fails
// panic: assert_match_fails.fsh:5:3:
// panic: The input did not match the regular expression /\d+/.
import { match } from "std:assert";
function main() {
  match("abc", /\d+/);
}

// case: assert_match_fails_message
// panic: assert_match_fails_message.fsh:5:3:
// panic: expected digits
import assert from "node:assert";
function main() {
  assert.match("abc", /\d+/, "expected digits");
}

// case: assert_does_not_match_fails
// panic: assert_does_not_match_fails.fsh:5:3:
// panic: The input was expected to not match the regular expression /abc/.
import { doesNotMatch } from "std:assert";
function main() {
  doesNotMatch("abcdef", /abc/);
}

// case: assert_does_not_match_fails_message
// panic: assert_does_not_match_fails_message.fsh:5:3:
// panic: should not contain digits
import { doesNotMatch } from "node:assert/strict";
function main() {
  doesNotMatch("a1b", /\d+/, "should not contain digits");
}

// case: assert_does_not_throw_pass
// expect: ok 2
import assert from "std:assert";
import { doesNotThrow } from "node:assert";
function parse(s: string): i64 throws string {
  if (s === "") throw "empty";
  return s.length as i64;
}
function main() {
  let count: i64 = 0;
  doesNotThrow(() => parse("fish"));
  assert.doesNotThrow(() => { count = count + 1; });
  doesNotThrow(() => { count = count + 1; }, "pure closure");
  console.log("ok", count);
}

// case: assert_does_not_throw_fails
// panic: assert_does_not_throw_fails.fsh:8:3:
// panic: Got unwanted exception.
import { doesNotThrow } from "std:assert";
function boom(): void throws Error {
  throw new Error("bad");
}
function main() {
  doesNotThrow(() => boom());
}

// case: assert_does_not_throw_fails_message
// panic: assert_does_not_throw_fails_message.fsh:8:3:
// panic: Got unwanted exception: unexpected failure
import assert from "node:assert";
function boom(): void throws string {
  throw "bad";
}
function main() {
  assert.doesNotThrow(() => boom(), "unexpected failure");
}

// case: assert_rejects_pass
// expect: rejected ok
import assert from "std:assert";
import { rejects } from "node:assert";
import { rejects as strictRejects } from "node:assert/strict";
async function failError(msg: string): Promise<i64> throws Error {
  throw new Error(msg);
}
async function failStr(): Promise<void> throws string {
  throw "bad input";
}
async function main(): Promise<void> {
  await rejects(async () => { throw new Error("boom 1"); });
  await assert.rejects(failError("boom 2"));
  const p = failError("boom 3");
  await strictRejects(p);
  await rejects(failError("timeout 42"), /timeout \d+/);
  const pat = /code=\d+/;
  await assert.rejects(failError("code=500"), pat);
  await rejects(failError("exact"), (err) => err.message === "exact");
  await rejects(failError("needle in haystack"), "needle", "must include needle");
  await rejects(failStr, /bad input/);
  await rejects(failStr(), /bad/);
  await rejects(async () => { throw "inferred bad"; }, /inferred bad/);
  await rejects(async () => { throw "inferred sub"; }, "sub", "must match inferred string");
  await rejects(failError("boom"), "custom message ignored on pass");
  console.log("rejected ok");
}

// case: assert_rejects_resolves_fails
// panic: assert_rejects_resolves_fails.fsh:9:9:
// panic: Missing expected rejection.
import { rejects } from "std:assert";
async function maybeFail(bad: boolean): Promise<i64> throws Error {
  if (bad) throw new Error("bad");
  return 1;
}
async function main(): Promise<void> {
  await rejects(maybeFail(false));
}

// case: assert_rejects_resolves_message
// panic: assert_rejects_resolves_message.fsh:9:9:
// panic: Missing expected rejection: should have failed
import assert from "node:assert";
async function maybeFail(bad: boolean): Promise<i64> throws Error {
  if (bad) throw new Error("bad");
  return 1;
}
async function main(): Promise<void> {
  await assert.rejects(maybeFail(false), "should have failed");
}

// case: assert_rejects_pattern_mismatch
// panic: assert_rejects_pattern_mismatch.fsh:8:9:
// panic: The rejection did not match the expected error.
import { rejects } from "std:assert";
async function failError(): Promise<void> throws Error {
  throw new Error("actual error");
}
async function main(): Promise<void> {
  await rejects(failError(), /expected error/);
}

// case: assert_rejects_predicate_mismatch_message
// panic: assert_rejects_predicate_mismatch_message.fsh:8:9:
// panic: wrong error message
import assert from "node:assert";
async function failError(): Promise<void> throws Error {
  throw new Error("actual error");
}
async function main(): Promise<void> {
  await assert.rejects(failError(), (e) => e.message === "other", "wrong error message");
}

// case: assert_rejects_three_arg_resolves
// panic: assert_rejects_three_arg_resolves.fsh:9:9:
// panic: Missing expected rejection: expected boom
import { rejects } from "std:assert";
async function maybeFail(bad: boolean): Promise<i64> throws Error {
  if (bad) throw new Error("boom");
  return 1;
}
async function main(): Promise<void> {
  await rejects(maybeFail(false), /boom/, "expected boom");
}

// case: assert_rejects_substring_mismatch
// panic: assert_rejects_substring_mismatch.fsh:8:9:
// panic: expected needle
import { rejects } from "node:assert";
async function failError(): Promise<void> throws Error {
  throw new Error("haystack only");
}
async function main(): Promise<void> {
  await rejects(failError(), "needle", "expected needle");
}

// case: assert_rejects_cannot_reject
// error: 'rejects' takes an async function or promise that can reject, and this one can't, so the assertion would always fail
import { rejects } from "node:assert";
async function alwaysOk(): Promise<i64> {
  return 5;
}
async function main(): Promise<void> {
  await rejects(alwaysOk());
}

// case: assert_does_not_reject_pass
// expect: did not reject
import assert from "std:assert";
import { doesNotReject } from "node:assert";
import { doesNotReject as strictDoesNotReject } from "node:assert/strict";
async function alwaysOk(): Promise<i64> {
  return 7;
}
async function maybeFail(bad: boolean): Promise<i64> throws Error {
  if (bad) throw new Error("bad");
  return 9;
}
async function main(): Promise<void> {
  await doesNotReject(async () => 1);
  await assert.doesNotReject(alwaysOk);
  await strictDoesNotReject(alwaysOk());
  await doesNotReject(maybeFail(false));
  const p = maybeFail(false);
  await assert.doesNotReject(p, "should succeed");
  console.log("did not reject");
}

// case: assert_does_not_reject_fails
// panic: assert_does_not_reject_fails.fsh:8:9:
// panic: Got unwanted rejection.
import { doesNotReject } from "std:assert";
async function failError(): Promise<void> throws Error {
  throw new Error("boom");
}
async function main(): Promise<void> {
  await doesNotReject(failError());
}

// case: assert_does_not_reject_fails_message
// panic: assert_does_not_reject_fails_message.fsh:8:9:
// panic: Got unwanted rejection: request failed
import assert from "node:assert";
async function failError(): Promise<void> throws Error {
  throw new Error("boom");
}
async function main(): Promise<void> {
  await assert.doesNotReject(async () => { await failError(); }, "request failed");
}
