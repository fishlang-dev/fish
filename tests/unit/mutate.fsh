// `fishc test --mutate`: the mutants found in a file's code, and a package's tests run against them
// through the native fishc.
import { spawnSync } from "std:child_process";
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { mutantsIn, mutated } from "../../src/mutate.fsh";
import { fishcPath, removed, same, scratch, text } from "./support.fsh";

function edits(src: string): string[] {
  return mutantsIn(src).map((m) => `${m.what} => ${mutated(src, m)}`);
}

test("mutantsIn swaps operators and negates conditions, in source order", () => {
  const src =
    "function f(a: i64, b: i64): boolean {\n  if (a < b) return a + b > 0;\n  return !(a === b) && a % 2 !== 0;\n}\n";
  const found = edits(src);
  same(String(found.length), "9", found.join("\n"));
  assert(
    found[0]!.startsWith("condition 'a < b' negated => ") &&
      found[0]!.includes("if (!(a < b))"),
    found[0]!,
  );
  assert(
    found[1]!.startsWith("'<' replaced with '<='") &&
      found[1]!.includes("if (a <= b)"),
    found[1]!,
  );
  assert(found[2]!.includes("return a - b > 0"), found[2]!);
  assert(found[3]!.includes("return a + b >= 0"), found[3]!);
  assert(
    found[4]!.startsWith("'!' removed") &&
      found[4]!.includes("return (a === b) &&"),
    found[4]!,
  );
  assert(found[5]!.includes("!(a !== b)"), found[5]!);
  assert(found[6]!.includes(") || a % 2"), found[6]!);
  assert(found[7]!.includes("a * 2 !== 0"), found[7]!);
  assert(found[8]!.includes("a % 2 === 0"), found[8]!);
});

test("mutantsIn leaves test blocks, hooks and groups alone", () => {
  const src =
    'export const two = 1 + 1;\ntest("t", () => {\n  assert(1 + 1 === 2);\n});\ndescribe("g", () => {\n  test("u", () => assert(2 > 1));\n});\nbeforeEach(() => {\n  if (two > 1) {}\n});\n';
  const found = edits(src);
  same(String(found.length), "1", found.join("\n"));
  assert(found[0]!.includes("export const two = 1 - 1;"), found[0]!);
});

test("mutantsIn skips an operator with a comment beside it, and a file that doesn't parse", () => {
  same(
    String(mutantsIn("const x = 1 /* sum */ + 2;\n").length),
    "0",
    "commented",
  );
  same(String(mutantsIn("const x = (1 +;\n").length), "0", "unparsed");
});

function counted(): string {
  return `export function bigger(a: i64, b: i64): i64 {
  if (a > b) {
    return a;
  }
  return b;
}

test("bigger", () => {
  assert(bigger(3, 1) === 3);
  assert(bigger(1, 3) === 3);
});
`;
}

test("--mutate names the mutant the tests let through and exits 1", () => {
  const root = scratch("fish-mutate-");
  const dir = join(root, "pkg");
  try {
    mkdirSync(dir);
    writeFileSync(
      join(dir, "fish.toml"),
      `[package]\nname = "pkg"\nversion = "0.1.0"\n`,
    );
    writeFileSync(join(dir, "main.fsh"), counted());
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  const run = spawnSync(fishcPath(), ["test", "--mutate"], { cwd: dir });
  const out = text(run.stdout);
  const code = run.status ?? -1;
  // No test compares two equal values, so `>` to `>=` changes nothing they see.
  assert(code === 1, `exit ${code}\n${out}\n${text(run.stderr)}`);
  assert(out.includes("survived main.fsh:2:9: '>' replaced with '>='"), out);
  assert(out.includes("1 killed, 1 survived; 50% caught"), out);
  removed(root);
});

test("--mutate is refused with --coverage", () => {
  const dir = scratch("fish-mutate-flags-");
  const run = spawnSync(fishcPath(), ["test", "--mutate", "--coverage"], {
    cwd: dir,
  });
  assert(
    (run.status ?? -1) !== 0 &&
      text(run.stderr).includes("--mutate runs the tests against each mutant"),
    text(run.stderr),
  );
  removed(dir);
});
