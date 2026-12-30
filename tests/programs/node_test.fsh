// Imports from "node:test" resolve to Fish's test runner and std:test.
// case: node_test_runner_forms
// expect: ok
import {
  test,
  it,
  describe,
  suite,
  before,
  after,
  beforeEach,
  afterEach,
} from "node:test";
import assert from "node:assert";
let count: i64 = 0;
describe("math", () => {
  before(() => {
    count = 1;
  });
  beforeEach(() => {
    count += 1;
  });
  afterEach(() => {
    count -= 1;
  });
  after(() => {
    count = 0;
  });
  test("adds", () => {
    assert.strictEqual(1 + 1, 2);
  });
  it("subtracts", () => {
    assert.strictEqual(5 - 2, 3);
  });
});
suite("extra", () => {
  it("multiplies", () => {
    assert.strictEqual(2 * 3, 6);
  });
});
function main() {
  assert.strictEqual(2 + 3, 5);
  console.log("ok");
}
// case: node_test_default_import
// expect: default ok
import test, { describe, before, after } from "node:test";
import assert from "node:assert";
let ready = false;
describe("grouped", () => {
  before(() => {
    ready = true;
  });
  after(() => {
    ready = false;
  });
  test("runs", () => {
    assert.ok(ready);
  });
});
test("top", () => {
  assert.strictEqual(1, 1);
});
function main() {
  console.log("default ok");
}
// case: node_test_aliased_form_refused
// error: error[E0907]: 'test' is a form of Fish's test runner, so import it under its own name, as in 'import { test } from "node:test"'
import { test as t } from "node:test";
function main() {}
// case: node_test_aliased_default_refused
// error: error[E0907]: 'test' is a form of Fish's test runner, so import it under its own name, as in 'import test from "node:test"'
import t from "node:test";
function main() {}
// case: node_test_missing_export
// error: error[E0902]:
import { mock } from "node:test";
function main() {}
