// Inferred type predicates for array filter, find, findLast, and every callbacks,
// compiled and executed natively under FISH_LEAKS=1 plus soundness checks.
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
  const dir = scratch(`fish-inferred-pred-${name}-`);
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
  const dir = scratch(`fish-inferred-pred-err-${name}-`);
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

test("filter narrows nullish, typeof, instanceof, discriminated union, and compound predicates with zero leaks", () => {
  const out = runProgram(
    "filter_narrows",
    `
class Dog {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}
class Cat {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}
type Event =
  | { kind: "msg"; body: string }
  | { kind: "num"; value: i64 }
  | { kind: "end" };

function main(): void {
  const nullable: (string | null)[] = ["one", null, "", "two", null];
  const nonNull: string[] = nullable.filter((e) => e !== null);
  const nonUndef: string[] = nullable.filter((e) => e !== undefined);
  const blockForm: string[] = nullable.filter((e) => {
    return e !== null;
  });
  const nonEmpty: string[] = nullable.filter((e) => e !== null && e.length > 0);
  const deMorgan: string[] = nullable.filter(
    (e) => !(e === null || e.length === 0),
  );
  console.log(nonNull.length, nonUndef.length, blockForm.length);
  console.log(nonEmpty.join(","), "|", deMorgan.join(","));

  const mixed: (string | i64 | boolean)[] = ["a", 7, true, "bb", 8];
  const strs: string[] = mixed.filter((e) => typeof e === "string");
  const nums: i64[] = mixed.filter((e) => typeof e === "number");
  const strOrNum: (string | i64)[] = mixed.filter(
    (e) => typeof e === "string" || typeof e === "number",
  );
  console.log(strs.join("-"), nums.length, strOrNum.length);

  const pets: (Dog | Cat | null)[] = [new Dog("rex"), null, new Cat("whiskers"), new Dog("luna")];
  const dogs: Dog[] = pets.filter((e) => e instanceof Dog);
  console.log(dogs.map((d) => d.name).join(","));

  const events: Event[] = [
    { kind: "msg", body: "hello" },
    { kind: "num", value: 42 },
    { kind: "msg", body: "world" },
    { kind: "end" },
  ];
  const msgs = events.filter((e) => e.kind === "msg");
  console.log(msgs.map((m) => m.body).join(" "));
  const notEnd = events.filter((e) => e.kind !== "end");
  console.log(notEnd.length);
}
`,
  );
  same(
    out,
    "3 3 3\none,two | one,two\na-bb 2 4\nrex,luna\nhello world\n3\n",
    "filter_narrows stdout",
  );
});

test("find and findLast narrow element types with zero leaks", () => {
  const out = runProgram(
    "find_narrows",
    `
class Token {
  text: string;
  constructor(text: string) {
    this.text = text;
  }
}
type Node = { kind: "id"; name: string } | { kind: "lit"; n: i64 };

function main(): void {
  const mixed: (string | i64)[] = [1, "alpha", 2, "beta", 3];
  const firstStr: string | null = mixed.find((e) => typeof e === "string");
  const lastStr: string | null = mixed.findLast((e) => typeof e === "string");
  const longStr: string | null = mixed.find(
    (e) => typeof e === "string" && e.length > 4,
  );
  console.log(firstStr ?? "", lastStr ?? "", longStr ?? "");

  const nodes: Node[] = [
    { kind: "lit", n: 10 },
    { kind: "id", name: "x" },
    { kind: "id", name: "y" },
  ];
  const firstId = nodes.find((e) => e.kind === "id");
  const lastId = nodes.findLast((e) => e.kind === "id");
  console.log(firstId !== null ? firstId.name : "", lastId !== null ? lastId.name : "");

  const toks: (Token | null)[] = [null, new Token("t1"), new Token("t2")];
  const firstTok = toks.find((e) => e instanceof Token);
  const lastTok = toks.findLast((e) => e instanceof Token);
  console.log(firstTok !== null ? firstTok.text : "", lastTok !== null ? lastTok.text : "");
}
`,
  );
  same(
    out,
    "alpha beta alpha\nx y\nt1 t2\n",
    "find_narrows stdout",
  );
});

test("every narrows receiver array in truthy branch and preserves ownership with zero leaks", () => {
  const out = runProgram(
    "every_narrows",
    `
type Row = { kind: "ok"; text: string } | { kind: "err"; code: i64 };

function sumLengths(xs: Ref<string[]>): usize {
  let total: usize = 0;
  for (const s of xs) total += s.length;
  return total;
}

function formatAll(xs: (string | null)[]): string {
  if (!xs.every((e) => e !== null)) return "missing";
  return xs.map((s) => s.toUpperCase()).join("+");
}

function main(): void {
  const xs: (string | null)[] = ["fish", "lang", "rocks"];
  if (xs.every((e) => e !== null)) {
    const owned: string[] = xs;
    console.log(owned[0], sumLengths(xs), xs.map((s) => s.length).join(","));
  }
  console.log(xs.length);

  const rows: Row[] = [
    { kind: "ok", text: "a" },
    { kind: "ok", text: "bb" },
  ];
  if (rows.every((r) => r.kind === "ok")) {
    let joined = "";
    for (const r of rows) joined += r.text;
    console.log(joined);
  }

  const withNull: (string | null)[] = ["hi", null];
  if (withNull.every((e) => e !== null)) {
    console.log("unreachable");
  } else {
    console.log("else", withNull.length);
  }

  console.log(formatAll(["x", "y"]));
  console.log(formatAll(["x", null]));
}
`,
  );
  same(
    out,
    "fish 13 4,4,5\n3\nabb\nelse 2\nX+Y\nmissing\n",
    "every_narrows stdout",
  );
});

test("unsound and non-narrowing callbacks do not narrow", () => {
  expectError(
    "or_non_narrowing",
    `
function main(): void {
  const xs: (string | null)[] = ["a", null];
  const flag = true;
  const bad: string[] = xs.filter((e) => e !== null || flag);
  console.log(bad.length);
}
`,
    "is not assignable to type 'string[]'",
  );

  expectError(
    "every_else_not_narrowed",
    `
function main(): void {
  const xs: (string | null)[] = ["a", null];
  if (xs.every((e) => e !== null)) {
    console.log(xs.length);
  } else {
    const bad: string[] = xs;
    console.log(bad.length);
  }
}
`,
    "is not assignable to type 'string[]'",
  );

  expectError(
    "non_narrowing_predicate",
    `
function main(): void {
  const xs: (string | i64)[] = ["a", 1];
  const bad: string[] = xs.filter((e) => e === e);
  console.log(bad.length);
}
`,
    "is not assignable to type 'string[]'",
  );

  expectError(
    "mutated_param_not_narrowed",
    `
function main(): void {
  const xs: (i64 | null)[] = [1, null];
  const bad: i64[] = xs.filter((e) => {
    return (e = 1) !== null;
  });
  console.log(bad.length);
}
`,
    "is not assignable to type 'i64[]'",
  );

  expectError(
    "negated_inexact_predicate_not_narrowed",
    `
function main(): void {
  const xs: (string | null)[] = ["", null, "a"];
  const bad: null[] = xs.filter((e) => !(e !== null && e.length > 0));
  console.log(bad.length);
}
`,
    "is not assignable to type 'null[]'",
  );

  expectError(
    "or_inexact_predicate_not_narrowed",
    `
function main(): void {
  const xs: (string | null)[] = ["", null, "a"];
  const bad: null[] = xs.filter((e) => e === null || e.length === 0);
  console.log(bad.length);
}
`,
    "is not assignable to type 'null[]'",
  );

  expectError(
    "every_narrowed_push_rejected",
    `
function main(): void {
  let xs: (string | null)[] = ["a", "b"];
  if (xs.every((e) => e !== null)) {
    xs.push("c");
  }
}
`,
    "changes its array",
  );

  expectError(
    "every_narrowed_index_assign_rejected",
    `
function main(): void {
  let xs: (string | null)[] = ["a", "b"];
  if (xs.every((e) => e !== null)) {
    xs[0] = "z";
  }
}
`,
    "assign",
  );

  expectError(
    "every_narrowed_sort_rejected",
    `
function main(): void {
  let xs: (string | null)[] = ["b", "a"];
  if (xs.every((e) => e !== null)) {
    xs.sort();
  }
}
`,
    "changes its array",
  );

  expectError(
    "every_narrowed_reverse_rejected",
    `
function main(): void {
  let xs: (string | null)[] = ["b", "a"];
  if (xs.every((e) => e !== null)) {
    xs.reverse();
  }
}
`,
    "changes its array",
  );
});

test("union of arrays preserves distinct array members across branch joins", () => {
  const out = runProgram(
    "union_of_arrays_join",
    `
function isStrArr(x: Ref<string[] | i64[] | boolean[]>): x is string[] {
  return match (x) {
    case _: string[] => true,
    case _ => false,
  };
}
function isNumArr(x: Ref<string[] | i64[] | boolean[]>): x is i64[] {
  return match (x) {
    case _: i64[] => true,
    case _ => false,
  };
}
function describe(x: string[] | i64[] | boolean[]): usize {
  if (isStrArr(x) || isNumArr(x)) {
    const joined: string[] | i64[] = x;
    return match (joined) {
      case s: string[] => s.length,
      case n: i64[] => n.length,
    };
  }
  return x.length;
}
function main(): void {
  console.log(describe(["a", "b"]), describe([1, 2, 3]), describe([true]));
}
`,
  );
  same(out, "2 3 1\n", "union_of_arrays_join stdout");
});
