// Top-level test blocks, which a build leaves out, and assert.
// case: tests_left_out
// expect: 3
function add(a: i64, b: i64): i64 {
  return a + b;
}
test("adds", () => {
  const n: i64 = true;
  assert(add(1, 2) === 4);
});
test("adds later", async () => {
  missing();
});
test("with a function", function () {
  throw new Error("never built");
});
function main() {
  console.log(add(1, 2));
}
// case: tests_left_out_of_release
// mode: release
// expect: ran
test("x", () => {
  const n: i64 = "no";
});
function main() {
  console.log("ran");
}
// case: test_without_a_name
// error: test_without_a_name.fsh:2:1: error[E1106]: a test is written as 'test("name", () => { ... })' at the top level of a file, its name a string literal
test(1);
function main() {}
// case: test_without_a_body
// error: test_without_a_body.fsh:5:1: error[E1106]: a test is written as 'test("name", () => { ... })'
// error:  5 | test("a", 2);
// error:    | ^^^^^^^^^^^^
function main() {}
test("a", 2);
// case: test_name_with_a_line_break
// error: test_name_with_a_line_break.fsh:2:6: error[E1106]: a test's name is one line, so it can't hold a line break
test("two\nlines", () => {});
function main() {}
// case: test_taking_parameters
// error: a test is written as
test("a", (n: i64) => {});
function main() {}
// case: test_each_left_out
// expect: 3
test.each([[1, 2, 3], [2, 2, 4]])("%i + %i is %i", (a: i64, b: i64, sum: i64) => {
  const n: i64 = "never built";
});
test.each([{ x: 1 }, { x: 2 }])("x is $x", ({ x }) => {
  missing(x);
});
function main() {
  console.log(1 + 2);
}
// case: test_each_cases_not_a_literal
// error: test_each_cases_not_a_literal.fsh:3:1: error[E1106]: a parameterized test is written as 'test.each([...cases])("name", (a, b) => { ... })'
const cases: i64[][] = [[1]];
test.each(cases)("%i", (n: i64) => {});
function main() {}
// case: test_each_same_names
// error: test_each_same_names.fsh:2:29: error[E1106]: two cases of this test are both named 'adds'; put a placeholder such as '%s' or '%#' in the name
test.each([[1, 2], [3, 4]])("adds", (a: i64, b: i64) => {});
function main() {}
// case: test_each_name_shows_a_non_literal
// error: a parameterized test's name can show only literal values
const one: i64 = 1;
test.each([[one], [2]])("n is %i", (n: i64) => {});
function main() {}
// case: test_each_too_few_values
// error: test_each_too_few_values.fsh:2:20: error[E1106]: this case gives 1 value but the test takes 2; give each parameter a value, or a default
test.each([[1, 2], [3]])("%#", (a: i64, b: i64) => {});
function main() {}
// case: test_each_rest_parameter
// error: a parameterized test's parameter can't be a rest parameter
test.each([[1, 2]])("%#", (...ns: i64[]) => {});
function main() {}
// case: test_marks_left_out
// expect: 3
test.skip("never built", () => {
  const n: i64 = "no";
});
test.only("focused", async () => {
  missing();
});
test.todo("still to write");
function main() {
  console.log(1 + 2);
}
// case: test_todo_with_a_body
// error: test_todo_with_a_body.fsh:2:1: error[E1106]: a test still to write is 'test.todo("name")', its name a string literal and nothing else
test.todo("later", () => {});
function main() {}
// case: test_skip_without_a_body
// error: test_skip_without_a_body.fsh:2:1: error[E1106]: a test is written as 'test("name", () => { ... })'
test.skip("a");
function main() {}
// case: hooks_left_out
// expect: 3
beforeAll(() => {
  const n: i64 = "never built";
});
beforeEach(async () => {
  missing();
});
afterEach(function () {
  throw new Error("never built");
});
afterAll(() => {});
test("adds", () => {
  assert(1 + 2 === 3);
});
function main() {
  console.log(1 + 2);
}
// case: hook_taking_a_parameter
// error: hook_taking_a_parameter.fsh:2:1: error[E1106]: a hook is written as 'beforeEach(() => { ... })' at the top level of a test file
beforeEach((n: i64) => {});
function main() {}
// case: hook_with_a_timeout
// error: a hook is written as
afterAll(() => {}, 5000);
function main() {}
// case: fixture_through_using
// expect: open db
// expect: query 1 on db
// expect: close db
class Db {
  name: string;
  constructor(name: string) {
    this.name = name;
    console.log(`open ${name}`);
  }
  query(n: i64): void {
    console.log(`query ${n} on ${this.name}`);
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log(`close ${this.name}`);
  }
}
function fixture(): Db {
  return new Db("db");
}
test("queries", () => {
  using db = fixture();
  db.query(2);
});
function main() {
  using db = fixture();
  db.query(1);
}
// case: groups_left_out
// expect: 3
describe("math", () => {
  beforeEach(() => {
    const n: i64 = "never built";
  });
  it("adds", () => {
    missing();
  });
  describe("deep", () => {
    test("nests", () => {
      const s: string = 1;
    });
    it.each([[1], [2]])("case %i", (n: i64) => {
      missing(n);
    });
  });
});
it("stands alone", () => {
  missing();
});
function main() {
  console.log(1 + 2);
}
// case: group_without_a_name
// error: group_without_a_name.fsh:2:1: error[E1106]: a group is written as 'describe("name", () => { ... })' at the top level of a test file or inside another group
describe(() => {});
function main() {}
// case: group_async
// error: a group is written as 'describe("name", () => { ... })'
describe("later", async () => {});
function main() {}
// case: group_holding_a_statement
// error: group_holding_a_statement.fsh:3:3: error[E1106]: a group holds only tests, hooks and other groups; set up what its tests share in a 'beforeEach' hook
describe("math", () => {
  const n: i64 = 1;
  it("adds", () => {});
});
function main() {}
// case: group_holding_a_malformed_test
// error: a test is written as
describe("math", () => {
  it("adds", 2);
});
function main() {}
// case: test_as_a_local_name
// expect: 4
function main() {
  const test = (n: i64): i64 => n * 2;
  console.log(test(2));
}
// case: assert_passing
// expect: done
function main() {
  assert(true);
  assert(1 < 2, "one is less than two");
  console.log("done");
}
// case: assert_message_only_on_failure
// expect: made
// panic: from a call
function message(): string {
  console.log("made");
  return "from a call";
}
function main() {
  assert(true, message());
  assert(1 < 2, message());
  assert(1 > 2, message());
}
// case: assert_message
// panic: assert_message.fsh:5:3:
// panic: boom
function main() {
  const message = "bo" + "om";
  assert(1 > 2, message);
}
// case: assert_without_message
// panic: assert_without_message.fsh:4:3:
// panic: assertion failed: false
function main() {
  assert(false);
}
// case: assert_condition_as_written
// panic: assertion failed: xs.length === 3 || "%s".length === 0
function main() {
  const xs = [1, 2];
  assert(xs.length === 3 || "%s".length === 0);
}
// case: assert_shows_values
// panic: assert_shows_values.fsh:10:3:
// stderr: assertion failed: a + b === c
// stderr:                   | | | |   |
// stderr:                   | | | |   4
// stderr:                   | | | false
// stderr:                   | | 2
// stderr:                   | 3
// stderr:                   1
function check(a: i64, b: i64, c: i64) {
  assert(a + b === c);
}
function main() {
  check(1, 2, 4);
}
// case: assert_shows_array
// stderr: assertion failed: xs.length === 3
// stderr:                   |  |      |
// stderr:                   |  |      false
// stderr:                   |  2
// stderr:                   [ 1, 2 ]
// panic: assertion failed
function main() {
  const xs = [1, 2];
  assert(xs.length === 3);
}
// case: assert_shows_field
// stderr: assertion failed: user.name === "bob"
// stderr:                        |    |
// stderr:                        |    false
// stderr:                        'alice'
// panic: assertion failed
class User {
  constructor(public name: string) {}
}
function check(user: User) {
  assert(user.name === "bob");
}
function main() {
  check(new User("alice"));
}
// case: assert_shows_what_ran
// stderr: assertion failed: n > 5 && m > 0
// stderr:                   | |   |
// stderr:                   | |   false
// stderr:                   | false
// stderr:                   3
// panic: assertion failed
function check(n: i64, m: i64) {
  assert(n > 5 && m > 0);
}
function main() {
  check(3, 1);
}
// case: assert_in_release
// mode: release
// panic: assert_in_release.fsh:6:3:
// panic: n is small
function main() {
  const n = 3;
  assert(n < 2, "n is small");
}
// case: assert_condition
// error: condition must be a boolean, not 'i64'
function main() {
  assert(1);
}
// case: assert_message_type
// error: an assertion's message is a string, not 'i64'
function main() {
  assert(true, 3);
}
// case: assert_arguments
// error: 'assert' takes a condition and an optional message
function main() {
  assert();
}
// case: assert_narrows
// expect: 4
// expect: 3
type Shape = { kind: "circle"; r: i64 } | { kind: "square"; side: i64 };
function side(s: Shape): i64 {
  assert(s.kind === "square", "a square");
  return s.side;
}
function main() {
  const x: i64 | null = 3;
  assert(x !== null);
  console.log(x + 1);
  console.log(side({ kind: "square", side: 3 }));
}
// case: assert_narrows_only_after_it
// error: operator '+' can't use the Option 'i64 | null' until it is checked
function main() {
  const x: i64 | null = 3;
  console.log(x + 1);
  assert(x !== null);
}
// case: assert_node_default
// panic: assert_node_default.fsh:7:3:
// panic: from the default export
import assert from "node:assert";
function main() {
  assert(1 < 2);
  assert.ok(true, "fine");
  assert(1 > 2, "from the default export");
}
// case: assert_node_namespace
// panic: assert_node_namespace.fsh:5:3:
// panic: assertion failed: 1 > 2
import * as check from "assert";
function main() {
  check.ok(1 > 2);
}
// case: assert_node_ok
// expect: 3
// panic: assert_node_ok.fsh:9:3:
// panic: big
import { ok, ok as sure } from "node:assert";
function main() {
  const x: i64 | null = 2;
  ok(x !== null);
  console.log(x + 1);
  sure(x > 5, "big");
}
// case: assert_node_other_names
// error: 'std:assert' has no export named 'notStrictEqual'
import { notStrictEqual } from "node:assert";
function main() {
  notStrictEqual(1, 2);
}
// case: assert_node_comparisons_pass
// expect: done 3
import assert from "node:assert";
import { equal, notEqual, strictEqual, deepStrictEqual } from "node:assert";
@derive(Eq)
class Point {
  constructor(public x: i64, public y: i64) {}
}
function main() {
  const xs = [1, 2, 3];
  const [a, b]: [string, string] = ["a", "b"];
  equal(1 + 1, 2);
  notEqual(a, b);
  strictEqual(0.0 / 0.0, 0.0 / 0.0);
  deepStrictEqual(xs, [1, 2, 3]);
  deepStrictEqual({ a: 1, b: "x" }, { a: 1, b: "x" });
  assert.deepStrictEqual(new Point(1, 2), new Point(1, 2), "points");
  assert.strictEqual(xs.length, 3);
  console.log("done", xs.length);
}
// case: assert_node_strict_equal_fails
// panic: assert_node_strict_equal_fails.fsh:6:3:
// panic: assertion failed: n * 2 === 5
import { strictEqual } from "node:assert";
function main() {
  const n = 2;
  strictEqual(n * 2, 5);
}
// case: assert_node_deep_equal_message
// panic: assert_node_deep_equal_message.fsh:5:3:
// panic: lists differ
import assert from "node:assert";
function main() {
  assert.deepStrictEqual([1, 2], [1, 3], "lists differ");
}
// case: assert_node_not_equal_fails
// panic: assertion failed: name !== "fish"
import * as check from "assert";
function main() {
  const name = "fish";
  check.notEqual(name, "fish");
}
// case: assert_node_equal_types
// error: have no overlap
import { equal } from "node:assert";
function main() {
  const n: i64 = 1;
  equal(n, "1");
}
// case: assert_node_equal_arguments
// error: 'strictEqual' takes the actual value, the expected one and an optional message
import { strictEqual } from "node:assert";
function main() {
  strictEqual(1);
}
// case: assert_node_throws_pass
// expect: threw
import assert from "node:assert";
class ParseError {
  constructor(public at: i64) {}
}
function parse(s: string): i64 throws ParseError {
  if (s === "") throw new ParseError(0);
  return s.length as i64;
}
function main() {
  assert.throws(() => parse(""));
  assert.throws((): void throws string => { throw "no"; }, "strings too");
  console.log("threw");
}
// case: assert_node_throws_fails
// panic: assert_node_throws_fails.fsh:9:3:
// panic: Missing expected exception.
import { throws } from "node:assert";
function parse(s: string): i64 throws string {
  if (s === "") throw "empty";
  return s.length as i64;
}
function main() {
  throws(() => parse("fish"));
}
// case: assert_node_throws_message
// panic: Missing expected exception: parse accepts it
import { throws } from "node:assert";
function main() {
  throws((): void throws string => { if (1 > 2) throw "no"; }, "parse accepts it");
}
// case: assert_node_throws_cannot_throw
// error: 'throws' takes a function that can throw, and this one can't, so the assertion would always fail
import { throws } from "node:assert";
function main() {
  throws(() => 5);
}
// case: skip_own_function
// expect: skipped 3
function skip(n: i64): string {
  return `skipped ${n}`;
}
function main() {
  console.log(skip(3));
}
// case: skip_reason_type
// error: is not assignable to parameter of type 'string'
function main() {
  skip(5);
}
// case: snapshot_outside_a_test_run
// panic: toMatchSnapshot compares with the snapshots 'fishc test' keeps, so it runs in a test that 'fishc test' runs
import { expect } from "std:test";
function main() {
  expect({ a: 1 }).toMatchSnapshot();
}
