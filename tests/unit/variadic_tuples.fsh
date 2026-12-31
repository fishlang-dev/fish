// Variadic tuple type parameters (`...xs: T` with `T extends unknown[]`) and `[...T, U]` spreads in tuple types.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-variadic-tuples-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    const err = decode(ran.stderr);
    assert(
      ran.status === 0,
      `${name} exited with ${ran.status ?? -1}:\n${err}`,
    );
    same(err, "", `${name} stderr`);
    return decode(ran.stdout);
  } finally {
    removed(dir);
  }
}

function expectError(name: string, src: string, contains: string): void {
  const dir = scratch(`fish-variadic-tuples-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let got = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      got = e.message;
    }
    assert(
      got !== "",
      `${name}: expected compile error containing ${JSON.stringify(contains)}, but succeeded`,
    );
    assert(
      got.includes(contains),
      `${name}: expected error containing ${JSON.stringify(contains)}, got:\n${got}`,
    );
  } finally {
    removed(dir);
  }
}

test("variadic tuple rest inference: empty, single, heterogeneous, and owned values", () => {
  const out = runProgram(
    "tuple_infer",
    `
function tuple<T extends unknown[]>(...xs: T): T {
  return xs;
}

function tupleReadonly<T extends readonly unknown[]>(...xs: T): T {
  return xs;
}

function tupleSpreadParam<T extends unknown[]>(...xs: [...T]): T {
  return xs;
}

function withLeadingInt<T extends [i64, ...unknown[]]>(...xs: T): T {
  return xs;
}

function main() {
  const empty = tuple();
  console.log(empty.length);

  const single = tuple(42);
  console.log(single[0]);

  const mixed = tuple(1, "hi", true);
  console.log(mixed[0], mixed[1], mixed[2]);

  const owned = tuple("hello" + " world", [10, 20, 30]);
  console.log(owned[0], owned[1].length, owned[1][2]);

  const ro = tupleReadonly("ok", 99);
  console.log(ro[0], ro[1]);

  const sp = tupleSpreadParam(7, "seven");
  console.log(sp[0], sp[1]);

  const led = withLeadingInt(5, "five", false);
  console.log(led[0], led[1], led[2]);
}
`,
  );
  same(
    out,
    "0\n42\n1 hi true\nhello world 3 30\nok 99\n7 seven\n5 five false\n",
    "tuple_infer stdout",
  );
});

test("tuple type spreads: Push, Prepend, Concat, and concrete spreads", () => {
  const out = runProgram(
    "type_spreads",
    `
type Push<T extends unknown[], U> = [...T, U];
type Prepend<U, T extends unknown[]> = [U, ...T];
type Concat<A extends unknown[], B extends unknown[]> = [...A, ...B];
type Concrete = [...[i64, string], boolean];

function main() {
  const a: Push<[i64, string], boolean> = [1, "a", true];
  const b: Prepend<string, [i64, boolean]> = ["head", 2, false];
  const c: Concat<[i64], [string, boolean]> = [3, "c", true];
  const d: Concrete = [4, "d", false];
  const e: Push<[], string> = ["only"];
  const f: Concat<[], []> = [];
  console.log(a[0], a[1], a[2]);
  console.log(b[0], b[1], b[2]);
  console.log(c[0], c[1], c[2]);
  console.log(d[0], d[1], d[2]);
  console.log(e[0], f.length);
}
`,
  );
  same(
    out,
    "1 a true\nhead 2 false\n3 c true\n4 d false\nonly 0\n",
    "type_spreads stdout",
  );
});

test("generic prepend and append with value-level tuple spreads and owned values", () => {
  const out = runProgram(
    "prepend_append",
    `
function prepend<U, T extends unknown[]>(head: U, ...tail: T): [U, ...T] {
  return [head, ...tail];
}

function append<T extends unknown[], U>(xs: T, u: U): [...T, U] {
  return [...xs, u];
}

function main() {
  const p0 = prepend("only");
  console.log(p0[0], p0.length);

  const p1 = prepend("tag", 1, true);
  console.log(p1[0], p1[1], p1[2]);

  const pOwned = prepend("prefix-" + "1", "mid-" + "2", [1, 2]);
  console.log(pOwned[0], pOwned[1], pOwned[2].length);

  const base: [i64, string] = [10, "ten"];
  const a1 = append(base, true);
  console.log(a1[0], a1[1], a1[2]);

  const a2 = append([1, "x"], [9, 8]);
  console.log(a2[0], a2[1], a2[2].length);

  const empty: [] = [];
  const aEmpty = append(empty, "added");
  console.log(aEmpty[0], aEmpty.length);
}
`,
  );
  same(
    out,
    "only 1\ntag 1 true\nprefix-1 mid-2 2\n10 ten true\n1 x 2\nadded 1\n",
    "prepend_append stdout",
  );
});

test("callWith forwarding variadic tuple rest parameters", () => {
  const out = runProgram(
    "call_with",
    `
function callWith<A extends unknown[], R>(fn: (...args: A) => R, ...args: A): R {
  return fn(...args);
}

function add(a: i64, b: i64): i64 {
  return a + b;
}

function joinLabel(label: string, xs: i64[]): string {
  return \`\${label}:\${xs.length}\`;
}

function main() {
  console.log(callWith(add, 10, 32));
  console.log(callWith((a, b) => a * b, 6, 7));
  console.log(callWith(() => 99));
  console.log(callWith(joinLabel, "items", [1, 2, 3, 4]));
  console.log(callWith<[i64, i64], i64>(add, 3, 4));
}
`,
  );
  same(out, "42\n42\n99\nitems:4\n7\n", "call_with stdout");
});

test("explicit tuple type arguments", () => {
  const out = runProgram(
    "explicit_type_args",
    `
function tuple<T extends unknown[]>(...xs: T): T {
  return xs;
}

function main() {
  const pair = tuple<[i64, string]>(1, "a");
  console.log(pair[0], pair[1]);
  const empty = tuple<[]>();
  console.log(empty.length);
}
`,
  );
  same(out, "1 a\n0\n", "explicit_type_args stdout");
});

test("compile errors for mismatched explicit args, constraint violations, and invalid spreads", () => {
  expectError(
    "explicit_wrong_type",
    `
function tuple<T extends unknown[]>(...xs: T): T { return xs; }
function main() {
  const x = tuple<[i64, string]>(1, 2);
}
`,
    "string",
  );

  expectError(
    "explicit_wrong_count",
    `
function tuple<T extends unknown[]>(...xs: T): T { return xs; }
function main() {
  const x = tuple<[i64, string]>(1);
}
`,
    "2",
  );

  expectError(
    "explicit_non_tuple",
    `
function tuple<T extends unknown[]>(...xs: T): T { return xs; }
function main() {
  const x = tuple<i64>(1);
}
`,
    "does not satisfy",
  );

  expectError(
    "leading_constraint_fail",
    `
function withInt<T extends [i64, ...unknown[]]>(...xs: T): T { return xs; }
function main() {
  const x = withInt("bad", 1);
}
`,
    "does not satisfy",
  );

  expectError(
    "leading_constraint_empty",
    `
function withInt<T extends [i64, ...unknown[]]>(...xs: T): T { return xs; }
function main() {
  const x = withInt();
}
`,
    "does not satisfy",
  );

  expectError(
    "push_non_tuple",
    `
type Push<T extends unknown[], U> = [...T, U];
function main() {
  const x: Push<i64, string> = [1, "a"];
}
`,
    "array type",
  );

  expectError(
    "call_with_wrong_arity",
    `
function callWith<A extends unknown[], R>(fn: (...args: A) => R, ...args: A): R {
  return fn(...args);
}
function add(a: i64, b: i64): i64 { return a + b; }
function main() {
  callWith(add, 1);
}
`,
    "argument",
  );

  expectError(
    "two_array_rests",
    `
type Concat<A extends unknown[], B extends unknown[]> = [...A, ...B];
function main() {
  const x: Concat<[...i64[]], [...string[]]> = [];
}
`,
    "rest",
  );

  expectError(
    "readonly_array_to_mutable_bound",
    `
function takesMutable<T extends i64[]>(xs: T): i64 {
  return 0;
}
function main() {
  const xs: i64[] = [1, 2];
  takesMutable<readonly i64[]>(xs);
}
`,
    "does not satisfy",
  );

  expectError(
    "heterogeneous_tuple_to_typed_array_bound",
    `
function intsOnly<T extends i64[]>(...xs: T): T { return xs; }
function main() {
  const x = intsOnly(1, "bad");
}
`,
    "does not satisfy",
  );

  expectError(
    "rest_tuple_to_typed_array_bound",
    `
function intsOnly<T extends i64[]>(...xs: T): T { return xs; }
function main() {
  const x = intsOnly<[i64, ...string[]]>(1, "bad");
}
`,
    "does not satisfy",
  );
});

test("concrete arrays satisfy unknown[] and readonly unknown[] bounds", () => {
  const out = runProgram(
    "array_bounds",
    `
type Push<T extends unknown[], U> = [...T, U];

function takeAnyArray<T extends unknown[]>(xs: T): T {
  return xs;
}

function takeReadonlyArray<T extends readonly unknown[]>(xs: T): T {
  return xs;
}

function main() {
  const arr: i64[] = [1, 2, 3];
  const a = takeAnyArray(arr);
  const b = takeReadonlyArray(a);
  const pushed: Push<i64[], string> = [10, 20, "end"];
  console.log(b.length, b[2], pushed.at(-1));
}
`,
  );
  same(out, "3 3 end\n", "array_bounds stdout");
});
