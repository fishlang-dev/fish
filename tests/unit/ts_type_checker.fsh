import {
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { usageOf } from "../../src/commands.fsh";
import {
  checkTsProject,
  checkTsSource,
  defaultTsCheckOptions,
  formatTsCheckHuman,
  formatTsCheckJson,
  isAutoTsCheckTarget,
  type TsCheckDiagnostic,
} from "../../src/ts_check.fsh";
import { same } from "./support.fsh";

function codesOf(diags: Ref<TsCheckDiagnostic[]>): string {
  return diags.map((d) => d.code).join(",");
}

function freshDir(): string {
  try {
    return realpathSync(mkdtempSync(join(tmpdir(), "fish-ts-check-")));
  } catch (e) {
    assert(false, `can't create temp dir: ${e.message}`);
    return "";
  }
}

function cleanup(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function writeFiles(root: string, files: Ref<[string, string][]>): void {
  try {
    for (const [rel, content] of files) {
      const full = join(root, rel);
      mkdirSync(dirname(full), { recursive: true });
      writeFileSync(full, content);
    }
  } catch (e) {
    assert(false, `can't write test files: ${e.message}`);
  }
}

test("check usage includes --ts and auto-detection distinguishes TS projects from Fish packages", () => {
  const usage = usageOf("check");
  assert(
    usage.includes("fishc check --ts"),
    `check usage should include --ts:\n${usage}`,
  );

  const dir = freshDir();
  try {
    writeFiles(dir, [
      ["ts-only/tsconfig.json", '{ "compilerOptions": { "strict": true } }'],
      ["ts-only/index.ts", "export const x: number = 1;\n"],
      ["fish-pkg/tsconfig.json", '{ "compilerOptions": { "strict": true } }'],
      ["fish-pkg/fish.toml", 'name = "pkg"\nversion = "0.1.0"\n'],
      ["plain/file.ts", "const n: number = 1;\n"],
      ["plain/file.fsh", "const n: i64 = 1;\n"],
    ]);
    assert(
      isAutoTsCheckTarget(join(dir, "plain/file.ts"), dir),
      ".ts file should auto-detect TS mode",
    );
    assert(
      !isAutoTsCheckTarget(join(dir, "plain/file.fsh"), dir),
      ".fsh file should not auto-detect TS mode",
    );
    assert(
      isAutoTsCheckTarget(join(dir, "ts-only"), dir),
      "dir with tsconfig.json and no fish.toml should auto-detect TS mode",
    );
    assert(
      !isAutoTsCheckTarget(join(dir, "fish-pkg"), dir),
      "dir with fish.toml should not auto-detect TS mode",
    );
    assert(
      isAutoTsCheckTarget(undefined, join(dir, "ts-only")),
      "cwd with tsconfig.json and no fish.toml should auto-detect TS mode",
    );
    assert(
      !isAutoTsCheckTarget(undefined, join(dir, "fish-pkg")),
      "cwd with fish.toml should not auto-detect TS mode",
    );
  } finally {
    cleanup(dir);
  }
});

test("any type is assignable to and from anything, allows property access/calls, and respects noImplicitAny", () => {
  const src = `
function useAny(x: any): number {
  const a: string = x;
  const b: number = x.foo.bar(1, "two");
  const c: any = { nested: [1, 2, 3] };
  return a.length + b + c.anything();
}
function implicitParam(x) {
  return x + 1;
}
`;
  let relaxed = defaultTsCheckOptions();
  relaxed.noImplicitAny = false;
  const ok = checkTsSource(src, "any.ts", relaxed);
  same(codesOf(ok), "", "noImplicitAny=false should report no errors");

  let strict = defaultTsCheckOptions();
  strict.noImplicitAny = true;
  const errs = checkTsSource(src, "any.ts", strict);
  same(codesOf(errs), "TS7006", "noImplicitAny=true should flag implicit any param");
  assert(
    errs[0].message.includes("'x'"),
    `expected parameter name in TS7006: ${errs[0].message}`,
  );
});

test("truthiness in conditions and control-flow narrowing (null, undefined, typeof, in, instanceof, early return)", () => {
  const valid = `
class Dog {
  bark(): string {
    return "woof";
  }
}
class Cat {
  meow(): string {
    return "meow";
  }
}
interface Circle {
  kind: "circle";
  radius: number;
}
interface Square {
  kind: "square";
  side: number;
}
type Shape = Circle | Square;

function demo(
  s: string | null | undefined,
  n: number,
  v: string | number | boolean,
  pet: Dog | Cat,
  shape: Shape,
): number {
  if (s) {
    const len: number = s.length;
    if (len && n) {
      const ok: boolean = !s || Boolean(n);
      const pick: string = s ? s.toUpperCase() : "empty";
      if (ok && pick) {}
    }
  }
  if (s !== null && s !== undefined) {
    const upper: string = s.toUpperCase();
    if (upper) {}
  }
  if (typeof v === "string") {
    const t: string = v.trim();
    if (t) {}
  } else if (typeof v === "number") {
    const f: string = v.toFixed(2);
    if (f) {}
  }
  if ("bark" in pet) {
    const b: string = pet.bark();
    if (b) {}
  }
  if (pet instanceof Dog) {
    const b2: string = pet.bark();
    if (b2) {}
  }
  if (shape.kind === "circle") {
    return shape.radius * shape.radius;
  }
  return shape.side * shape.side;
}

function earlyReturn(x: string | null): number {
  if (!x) return 0;
  return x.length;
}
`;
  const errs = checkTsSource(valid, "narrow.ts");
  same(codesOf(errs), "", "valid truthiness and narrowing should have 0 errors");

  const invalid = `
function bad(s: string | null, v: string | number): number {
  const a: number = s.length;
  if (typeof v === "string") {
    return v.toFixed(1).length;
  }
  return a;
}
`;
  const badErrs = checkTsSource(invalid, "narrow_bad.ts");
  same(
    codesOf(badErrs),
    "TS2531,TS2339",
    "un-narrowed null access and wrong method after typeof narrowing should fail",
  );
});

test("interface and namespace declaration merging combine fields, methods, values, and types", () => {
  const src = `
interface User {
  id: number;
  name: string;
}
interface User {
  email: string;
  greet(): string;
}

namespace Validation {
  export interface Rule {
    pattern: string;
  }
  export function isEmail(s: string): boolean {
    return s.includes("@");
  }
}
namespace Validation {
  export interface Rule {
    required: boolean;
  }
  export const version: number = 2;
}

const u: User = {
  id: 1,
  name: "Ada",
  email: "ada@example.com",
  greet(): string {
    return "hi";
  },
};
const ok: boolean = Validation.isEmail(u.email);
const ver: number = Validation.version;
const rule: Validation.Rule = { pattern: ".*", required: true };
if (ok && ver && rule.required) {}
`;
  const errs = checkTsSource(src, "merge.ts");
  same(codesOf(errs), "", "merged interface and namespace should type-check cleanly");

  const bad = `
interface Box { a: number; }
interface Box { b: string; }
const missing: Box = { a: 1 };
`;
  const badErrs = checkTsSource(bad, "merge_bad.ts");
  same(codesOf(badErrs), "TS2322", "missing merged interface property should fail");
});

test("structural types, readonly, tuples, enums, keyof, generics, and utility types", () => {
  const valid = `
enum Status {
  Pending = "pending",
  Active = "active",
  Done = "done",
}

interface Config {
  readonly host: string;
  port: number;
  debug?: boolean;
}

type PartialConfig = Partial<Config>;
type RequiredConfig = Required<Config>;
type ReadonlyConfig = Readonly<Config>;
type HostOnly = Pick<Config, "host">;
type WithoutDebug = Omit<Config, "debug">;
type Flags = Record<"a" | "b", boolean>;
type ConfigKey = keyof Config;

function identity<T>(x: T): T {
  return x;
}

const p: PartialConfig = { port: 8080 };
const r: RequiredConfig = { host: "localhost", port: 8080, debug: true };
const ro: ReadonlyConfig = { host: "localhost", port: 8080 };
const h: HostOnly = { host: "localhost" };
const wd: WithoutDebug = { host: "localhost", port: 8080 };
const fl: Flags = { a: true, b: false };
const k: ConfigKey = "host";
const st: Status = Status.Active;
const pair: [string, number] = ["age", 42];
const n: number = identity(123);
const s: string = identity<string>("ok");
const nums: number[] = [1, 2, 3];
const doubled: number[] = nums.map((x) => x * 2);
if (p && r && ro && h && wd && fl && k && st && pair && n && s && doubled) {}
`;
  const errs = checkTsSource(valid, "structural.ts");
  same(codesOf(errs), "", "valid structural and utility types should pass");

  const invalid = `
interface Config {
  readonly host: string;
  port: number;
}
function bad(c: Config, arr: readonly number[]) {
  c.host = "other";
  arr[0] = 1;
  const x: Pick<Config, "host"> = { port: 80 };
  const y: Omit<Config, "port"> = { host: "a", port: 80 };
  const z: Record<"a" | "b", number> = { a: 1 };
  if (x && y && z) {}
}
`;
  const badErrs = checkTsSource(invalid, "structural_bad.ts");
  same(
    codesOf(badErrs),
    "TS2540,TS2542,TS2322,TS2353,TS2322",
    "readonly writes, wrong Pick, excess Omit prop, and missing Record key should fail",
  );
});

test("no ownership or move errors on aliased mutations in TypeScript mode", () => {
  const src = `
function mutateAliased(items: number[], obj: { count: number }): number {
  const alias = items;
  alias.push(1);
  items.push(2);
  const objAlias = obj;
  objAlias.count = 10;
  return items.length + alias.length + obj.count;
}
`;
  const errs = checkTsSource(src, "aliasing.ts");
  same(codesOf(errs), "", "aliased mutations must not produce ownership/move errors");
});

test("tsconfig.json loading, paths aliases, include/exclude, strictNullChecks, and multi-file checking", () => {
  const dir = freshDir();
  try {
    writeFiles(dir, [
      [
        "tsconfig.json",
        `{
  // project config with comments and trailing commas
  "compilerOptions": {
    "strict": true,
    "baseUrl": ".",
    "paths": {
      "@lib/*": ["src/lib/*"],
    },
  },
  "include": ["src/**/*"],
  "exclude": ["src/ignored/**"],
}`,
      ],
      [
        "src/lib/math.ts",
        `export interface Point {
  x: number;
  y: number;
}
export function add(a: number, b: number): number {
  return a + b;
}
`,
      ],
      [
        "src/app.ts",
        `import { add, type Point } from "@lib/math";

const p: Point = { x: 1, y: 2 };
const ok: number = add(p.x, p.y);
const wrongType: string = add(1, 2);
const wrongArg: number = add("1", 2);
const wrongCount: number = add(1);
const missingProp: number = p.z;
const nullable: string | null = null;
const badNull: number = nullable.length;
if (ok && wrongType && wrongArg && wrongCount && missingProp && badNull) {}
`,
      ],
      [
        "src/ignored/broken.ts",
        `const shouldBeExcluded: number = "not a number";\n`,
      ],
    ]);

    const res = checkTsProject(dir);
    assert(res.problems.length === 0, "no project loading problems");
    assert(
      res.files.length === 2,
      `only src/lib/math.ts and src/app.ts should be checked, got ${res.files.length}`,
    );
    same(
      codesOf(res.diagnostics),
      "TS2322,TS2345,TS2554,TS2339,TS2531",
      "multi-file check should catch return mismatch, wrong arg type, wrong arg count, missing prop, and nullability",
    );

    const human = formatTsCheckHuman(res, (p) => p);
    assert(human.includes("TS2322"), "human output should include TS2322");
    assert(human.includes("TS2554"), "human output should include TS2554");

    const jsonText = formatTsCheckJson(res, (p) => p);
    try {
      const parsed = JSON.parse<{
        mode: string;
        files: usize;
        errors: usize;
        diagnostics: { code: string; line: usize; column: usize }[];
      }>(jsonText);
      same(parsed.mode, "typescript", "json mode");
      assert(parsed.files === 2, `json file count should be 2, got ${parsed.files}`);
      assert(parsed.errors === 5, `json error count should be 5, got ${parsed.errors}`);
      assert(parsed.diagnostics[0].line > 0, "json diagnostic line should be 1-based");
      assert(parsed.diagnostics[0].column > 0, "json diagnostic column should be 1-based");
    } catch (e) {
      assert(false, `invalid json output: ${e.message}`);
    }
  } finally {
    cleanup(dir);
  }
});

test("tsconfig.json with strictNullChecks: false permits nullable assignments and property reads", () => {
  const dir = freshDir();
  try {
    writeFiles(dir, [
      [
        "tsconfig.json",
        `{
  "compilerOptions": {
    "strict": false,
    "strictNullChecks": false
  }
}`,
      ],
      [
        "index.ts",
        `const s: string = null;
const maybe: string | null = null;
const n: number = maybe.length;
if (s && n) {}
`,
      ],
    ]);
    const res = checkTsProject(dir);
    assert(res.problems.length === 0, "no problems");
    same(
      codesOf(res.diagnostics),
      "",
      "strictNullChecks=false should allow null assignment and member access",
    );
  } finally {
    cleanup(dir);
  }
});

test("union branch backtracking does not poison seen cache across failed branches", () => {
  const src = `
type Target = { p: { a: number }; q: string } | { p: { a: number }; q: number };
function check(x: { a: string }) {
  const bad: Target = { p: x, q: 1 };
  if (bad) {}
}
`;
  const errs = checkTsSource(src, "union_backtrack.ts");
  same(
    codesOf(errs),
    "TS2322",
    "failed check on union branch 1 must not be cached as true for branch 2",
  );
});

test("recursive and forward-referenced interfaces resolve their full bodies without stack overflow", () => {
  const valid = `
interface A {
  b: B;
}
interface B {
  x: number;
}
interface Node {
  value: number;
  next?: Node;
}
interface GenericNode<T> {
  value: T;
  next?: GenericNode<T>;
}

function walk(a: A, n: Node, gn: GenericNode<string>): number {
  const bx: number = a.b.x;
  let sum = bx + n.value;
  if (n.next) {
    sum = sum + n.next.value;
    if (n.next.next) {
      sum = sum + n.next.next.value;
    }
  }
  const s: string = gn.value;
  return sum + s.length;
}
`;
  const ok = checkTsSource(valid, "recursive_ok.ts");
  same(codesOf(ok), "", "valid recursive and forward-referenced interfaces should pass");

  const invalid = `
interface A {
  b: B;
}
interface B {
  x: number;
}
interface Node {
  value: number;
  next?: Node;
}
function bad(a: A, n: Node) {
  const s: string = a.b.x;
  if (n.next) {
    const t: string = n.next.value;
    if (s && t) {}
  }
}
`;
  const errs = checkTsSource(invalid, "recursive_bad.ts");
  same(
    codesOf(errs),
    "TS2322,TS2322",
    "wrong types through forward-referenced and recursive interfaces should fail",
  );
});

test("unknown and void are rejected when assigned to {} under strictNullChecks", () => {
  const src = `
function f(u: unknown, v: void) {
  const a: {} = u;
  const b: {} = v;
  const c: {} = 42;
  if (a && b && c) {}
}
`;
  const errs = checkTsSource(src, "empty_obj.ts");
  same(
    codesOf(errs),
    "TS2322,TS2322",
    "unknown and void must not be assignable to {}",
  );
});

test("pathological tsconfig globs finish quickly and **/ respects path-segment boundaries", () => {
  const dir = freshDir();
  try {
    writeFiles(dir, [
      [
        "tsconfig.json",
        `{
  "compilerOptions": { "strict": true },
  "include": ["src/**/foo.ts"],
  "exclude": ["**/**/**/**/**/**/**/**/*.ignored.ts"]
}`,
      ],
      ["src/a/foo.ts", "export const ok: number = 1;\n"],
      ["src/a/barfoo.ts", 'export const excluded: number = "should not match";\n'],
      [
        "src/a/b/c/d/e/f/g/h/i/j/k/l/m/n/o/p/not-ignored.ts",
        'export const untouched: number = "not included";\n',
      ],
    ]);
    assert(
      !isAutoTsCheckTarget(join(dir, "my-tsconfig.json"), dir),
      "my-tsconfig.json must not match tsconfig.json basename check",
    );
    const res = checkTsProject(dir);
    assert(res.problems.length === 0, "no problems");
    assert(
      res.files.length === 1,
      `only src/a/foo.ts should match src/**/foo.ts, got ${res.files.length}`,
    );
    same(codesOf(res.diagnostics), "", "barfoo.ts must not match src/**/foo.ts");
  } finally {
    cleanup(dir);
  }
});

test("circular module imports terminate cleanly with zero spurious TS2305", () => {
  const dir = freshDir();
  try {
    writeFiles(dir, [
      ["tsconfig.json", '{ "compilerOptions": { "strict": true } }'],
      [
        "a.ts",
        `import { bVal } from "./b";
export const aVal: number = 1;
export function useB(): number {
  return bVal + aVal;
}
`,
      ],
      [
        "b.ts",
        `import { aVal } from "./a";
export const bVal: number = 2;
export function useA(): number {
  return aVal + bVal;
}
`,
      ],
    ]);
    const res = checkTsProject(dir);
    assert(res.problems.length === 0, "no problems");
    same(
      codesOf(res.diagnostics),
      "",
      "circular imports must not emit spurious TS2305",
    );
  } finally {
    cleanup(dir);
  }
});

test("primitive type aliases preserve canonical primitive IDs including forward references", () => {
  const valid = `
interface A {
  id: UserId;
}
type UserId = number;
type Str = string;

const id: UserId = 42;
const s: Str = "hi";
const n: number = s.length;
const a: A = { id: 7 };
if (id && n && a.id) {}
`;
  const ok = checkTsSource(valid, "prim_alias_ok.ts");
  same(codesOf(ok), "", "primitive type aliases and forward refs should pass");

  const invalid = `
type UserId = number;
const bad: UserId = "nope";
if (bad) {}
`;
  const errs = checkTsSource(invalid, "prim_alias_bad.ts");
  same(codesOf(errs), "TS2322", "string must not be assignable to number alias");
});


