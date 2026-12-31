import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string, expectedStdout: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-prim-inter-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name}: warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name}: stderr`);
    same(text(ran.stdout), expectedStdout, `${name}: stdout`);
  } catch (e) {
    assert(false, `${name}: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function expectCheckError(
  name: string,
  src: string,
  substrings: string[],
): void {
  let dir = "";
  let caught = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-prim-inter-err-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    try {
      checkProgram(cachedSession(), program);
    } catch (e) {
      if (e instanceof CompileError) caught = e.message;
      else caught = e.message;
    }
  } catch (e) {
    assert(false, `${name}: setup failed: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  assert(caught !== "", `${name}: expected compile error, but check succeeded`);
  for (const sub of substrings) {
    assert(
      caught.includes(sub),
      `${name}: expected error containing '${sub}', got: ${caught}`,
    );
  }
}

test("primitive & {} idiom for autocomplete unions and non-nullish primitives", () => {
  runProgram(
    "empty_object_idiom",
    `
type Color = "red" | "blue" | (string & {});
type Loose<T extends string> = T | (string & {});
type FlipString = {} & string;
type Num = 1 | 2 | (i64 & {});
type FloatVal = f64 & {};
type Flag = true | (boolean & {});
type NonNull<T> = T & {};

function describeColor(c: Color): string {
  return "color:" + c;
}

function main() {
  const c1: Color = "red";
  const c2: Color = "blue";
  const c3: Color = "green";
  const l: Loose<"sm" | "lg"> = "xl";
  const fs: FlipString = "flipped";
  const n1: Num = 1;
  const n2: Num = 42;
  const fl: FloatVal = 3.5;
  const b1: Flag = true;
  const b2: Flag = false;
  const nn: NonNull<string | null> = "present";
  console.log(describeColor(c1), describeColor(c2), describeColor(c3));
  console.log(l, fs, n1, n2, fl, b1, b2, nn);
}
`,
    "color:red color:blue color:green\nxl flipped 1 42 3.5 true false present\n",
  );
});

test("string & K in key-remapping mapped types", () => {
  runProgram(
    "mapped_key_remapping",
    `
type User = { name: string; age: i64 };
type StringKeysOnly<T> = { [K in keyof T as string & K]: T[K] };
type Prefixed<T> = { [K in keyof T as \`get_\${string & K}\`]: T[K] };
type Suffixed<T> = { [K in keyof T as \`\${string & K}_id\`]: i64 };
type FilteredRecord = { [K in string & ("alpha" | "beta" | 1 | 2)]: i64 };

function main() {
  const u: StringKeysOnly<User> = { name: "Ada", age: 36 };
  const p: Prefixed<User> = { get_name: "Grace", get_age: 85 };
  const s: Suffixed<User> = { name_id: 10, age_id: 20 };
  const r: FilteredRecord = { alpha: 1, beta: 2 };
  console.log(u.name, u.age, p.get_name, p.get_age, s.name_id, s.age_id, r.alpha, r.beta);
}
`,
    "Ada 36 Grace 85 10 20 1 2\n",
  );
});

test("primitive intersections narrow literals, unions, unknown, and generics", () => {
  runProgram(
    "narrowing_unions",
    `
type OnlyStr = string & ("a" | "b" | 1 | true);
type OnlyInt = i64 & (1 | 2 | "x");
type ExactStr = string & "only";
type SamePrim = string & string;
type WithUnknown = string & unknown;
type UnknownLeft = unknown & i64;
type MixedUnion = string & ("keep" | { x: i64 } | 99);
type Overlap = ("a" | "b") & ("b" | "c");
type FilterStrings<T> = string & T;

function echoNarrow<K>(v: string & K): string {
  return v;
}

function main() {
  const a: OnlyStr = "a";
  const b: OnlyStr = "b";
  const n1: OnlyInt = 1;
  const n2: OnlyInt = 2;
  const ex: ExactStr = "only";
  const sp: SamePrim = "plain";
  const wu: WithUnknown = "from-unknown";
  const ul: UnknownLeft = 7;
  const mu: MixedUnion = "keep";
  const ov: Overlap = "b";
  const fs: FilterStrings<"x" | 5 | "y"> = "y";
  const gn = echoNarrow<"hello" | 42>("hello");
  console.log(a, b, n1, n2, ex, sp, wu, ul, mu, ov, fs, gn);
}
`,
    "a b 1 2 only plain from-unknown 7 keep b y hello\n",
  );
});

test("brand types keep their distinct meaning", () => {
  runProgram(
    "brands_preserved",
    `
type UserId = string & { readonly __brand: "UserId" };
type Count = i64 & { readonly __brand: "Count" };
type StillUserId = string & UserId;
type UserIdNonNull = UserId & {};

function greet(id: UserId): string {
  const raw: string = id;
  return "user:" + raw;
}

function showCount(c: Count): i64 {
  const n: i64 = c;
  return n + 1;
}

function main() {
  const id = "u42" as UserId;
  const same: StillUserId = id;
  const nonNull: UserIdNonNull = same;
  const cnt = 9 as Count;
  console.log(greet(nonNull), showCount(cnt));
}
`,
    "user:u42 10\n",
  );
});

test("narrowed unions, never intersections, brands, and non-brand objects reject invalid values", () => {
  expectCheckError(
    "color_rejects_int",
    `
type Color = "red" | "blue" | (string & {});
function main() {
  const c: Color = 42;
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "narrowed_string_rejects_other_string",
    `
type OnlyStr = string & ("a" | "b" | 1 | true);
function main() {
  const s: OnlyStr = "c";
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "narrowed_int_rejects_string",
    `
type OnlyInt = i64 & (1 | 2 | "x");
function main() {
  const n: OnlyInt = "x";
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "disjoint_primitives_yield_never",
    `
type Impossible = string & i64;
function main() {
  const x: Impossible = "nope";
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "string_and_int_literal_yields_never",
    `
type Impossible = string & 42;
function main() {
  const x: Impossible = "nope";
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "string_and_never_yields_never",
    `
type Impossible = string & never;
function main() {
  const x: Impossible = "nope";
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "brand_rejects_plain_string",
    `
type UserId = string & { readonly __brand: "UserId" };
function main() {
  const id: UserId = "u42";
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "brand_rejects_other_brand",
    `
type UserId = string & { readonly __brand: "UserId" };
type OrderId = string & { readonly __brand: "OrderId" };
function main() {
  const o = "o1" as OrderId;
  const u: UserId = o;
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "string_intersect_brand_still_rejects_plain_string",
    `
type UserId = string & { readonly __brand: "UserId" };
type StillUserId = string & UserId;
function main() {
  const id: StillUserId = "u42";
}
`,
    ["is not assignable"],
  );

  expectCheckError(
    "non_brand_object_intersection_still_refused",
    `
type Bad = i64 & { a: i64 };
function main() {}
`,
    ["intersections with primitive types are not supported yet"],
  );
});
