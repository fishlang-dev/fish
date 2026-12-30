// Imports from "bun:test" resolve to Fish's test runner and std:test's expect.
// case: bun_test_expect_and_runner_forms
// expect: ok
import {
  test,
  it,
  describe,
  expect,
  beforeAll,
  beforeEach,
  afterEach,
  afterAll,
} from "bun:test";
describe("math", () => {
  beforeAll(() => {
    expect(1).toBe(1);
  });
  beforeEach(() => {
    expect(true).toBe(true);
  });
  afterEach(() => {
    expect(false).toBe(false);
  });
  afterAll(() => {
    expect(0).toBe(0);
  });
  test("adds", () => {
    expect(1 + 1).toBe(2);
    expect([1, 2]).toEqual([1, 2]);
  });
  it("subtracts", () => {
    expect(5 - 2).not.toBe(4);
  });
});
function main() {
  expect(2 + 3).toBe(5);
  expect([1, 2, 3]).toContain(2);
  console.log("ok");
}
// case: bun_test_aliased_expect
// expect: aliased ok
import { expect as check } from "bun:test";
function main() {
  check(10).toBeGreaterThan(5);
  check("hello").toMatch(/^hel/);
  console.log("aliased ok");
}
// case: bun_test_aliased_form_refused
// error: error[E0907]: 'test' is a form of Fish's test runner, so import it under its own name, as in 'import { test } from "bun:test"'
import { test as t } from "bun:test";
function main() {}
// case: bun_test_missing_export
// error: error[E0902]:
import { mock } from "bun:test";
function main() {}
