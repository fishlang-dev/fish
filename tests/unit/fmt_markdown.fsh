// Formatting fenced Fish examples in Markdown files and `/** ... */` doc comments.
import {
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import {
  formatDocComments,
  formatMarkdown,
  formatPaths,
  unifiedDiff,
} from "../../src/fmt.fsh";
import { format } from "../../src/printer.fsh";
import { read, same } from "./support.fsh";

function fresh(): string {
  try {
    return realpathSync(mkdtempSync(join(tmpdir(), "fish-fmt-md-")));
  } catch (e) {
    assert(false, `can't make a directory: ${e.message}`);
    return "";
  }
}

function done(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function writeFiles(
  top: string,
  name: string,
  all: Ref<[string, string][]>,
): string {
  const at = join(top, name);
  try {
    mkdirSync(at, { recursive: true });
    for (const [path, text] of all) {
      mkdirSync(dirname(join(at, path)), { recursive: true });
      writeFileSync(join(at, path), text);
    }
  } catch (e) {
    assert(false, `can't write ${name}: ${e.message}`);
  }
  return at;
}

test("formatMarkdown formats fish and fsh blocks and leaves prose, skipped, non-Fish, and broken blocks untouched", () => {
  const input = [
    "# Guide",
    "",
    "Introductory prose  with  exact spacing.",
    "",
    "```fish",
    "const   a=1",
    "function   add(x:i64,y:i64):i64{return x+y}",
    "```",
    "",
    "Middle prose untouched.",
    "",
    "```fsh",
    "let   items=[1,2,3]",
    "console.log(items)",
    "```",
    "",
    "```fish no_run",
    "const   untouched=1",
    "```",
    "",
    "```fsh ignore",
    "const   ignored=2",
    "```",
    "",
    "```fish compile_fail",
    "const   fail=3",
    "```",
    "",
    "```ts",
    "const   tsCode=4",
    "```",
    "",
    "```json",
    '{"a":1,   "b":2}',
    "```",
    "",
    "```fish",
    "const broken = ((",
    "```",
    "",
    "Closing prose.",
    "",
  ].join("\n");

  const expected = [
    "# Guide",
    "",
    "Introductory prose  with  exact spacing.",
    "",
    "```fish",
    "const a = 1;",
    "function add(x: i64, y: i64): i64 {",
    "  return x + y;",
    "}",
    "```",
    "",
    "Middle prose untouched.",
    "",
    "```fsh",
    "let items = [1, 2, 3];",
    "console.log(items);",
    "```",
    "",
    "```fish no_run",
    "const   untouched=1",
    "```",
    "",
    "```fsh ignore",
    "const   ignored=2",
    "```",
    "",
    "```fish compile_fail",
    "const   fail=3",
    "```",
    "",
    "```ts",
    "const   tsCode=4",
    "```",
    "",
    "```json",
    '{"a":1,   "b":2}',
    "```",
    "",
    "```fish",
    "const broken = ((",
    "```",
    "",
    "Closing prose.",
    "",
  ].join("\n");

  const once = formatMarkdown(input);
  same(once, expected, "first formatMarkdown pass");
  const twice = formatMarkdown(once);
  same(twice, expected, "second formatMarkdown pass is idempotent");
});

test("formatMarkdown handles tilde fences, indentation, and nested markdown fences", () => {
  const input = [
    "- Item:",
    "",
    "  ```fish",
    "  const   x=1",
    "",
    "  const   y=2",
    "  ```",
    "",
    "~~~fsh",
    "let   z=3",
    "~~~~",
    "",
    "````md",
    "```fish",
    "const   nested=4",
    "```",
    "````",
    "",
  ].join("\n");

  const expected = [
    "- Item:",
    "",
    "  ```fish",
    "  const x = 1;",
    "",
    "  const y = 2;",
    "  ```",
    "",
    "~~~fsh",
    "let z = 3;",
    "~~~~",
    "",
    "````md",
    "```fish",
    "const   nested=4",
    "```",
    "````",
    "",
  ].join("\n");

  const once = formatMarkdown(input);
  same(once, expected, "tilde, indent, nested");
  same(formatMarkdown(once), expected, "idempotent");
});

test("formatDocComments formats fenced Fish examples inside doc comments and preserves prefixes and prose", () => {
  const input = [
    "/**",
    " * Adds two numbers.",
    " *",
    " * ```fish",
    " * const   x=add(1,2)",
    " *",
    " * console.log(x)",
    " * ```",
    " *",
    " * Skipped example:",
    " * ```fsh no_run",
    " * const   skip=1",
    " * ```",
    " *",
    " * Unparseable example:",
    " * ```fish",
    " * const bad = ((",
    " * ```",
    " */",
    "export function add(a: i64, b: i64): i64 {",
    "  return a + b;",
    "}",
    "",
    "export class Calc {",
    "  /**",
    "   * Doubles a number.",
    "   * ```fsh",
    "   * const   c=new Calc()",
    "   * ```",
    "   */",
    "  double(n: i64): i64 {",
    "    return n * 2;",
    "  }",
    "}",
    "",
  ].join("\n");

  const expected = [
    "/**",
    " * Adds two numbers.",
    " *",
    " * ```fish",
    " * const x = add(1, 2);",
    " *",
    " * console.log(x);",
    " * ```",
    " *",
    " * Skipped example:",
    " * ```fsh no_run",
    " * const   skip=1",
    " * ```",
    " *",
    " * Unparseable example:",
    " * ```fish",
    " * const bad = ((",
    " * ```",
    " */",
    "export function add(a: i64, b: i64): i64 {",
    "  return a + b;",
    "}",
    "",
    "export class Calc {",
    "  /**",
    "   * Doubles a number.",
    "   * ```fsh",
    "   * const c = new Calc();",
    "   * ```",
    "   */",
    "  double(n: i64): i64 {",
    "    return n * 2;",
    "  }",
    "}",
    "",
  ].join("\n");

  try {
    const once = formatDocComments(format(input));
    same(once, expected, "first doc comment format pass");
    const twice = formatDocComments(format(once));
    same(twice, expected, "second doc comment format pass is idempotent");
  } catch (e) {
    assert(false, e.message);
  }
});

test("formatPaths handles --check, --diff, and in-place formatting for .md and .fsh doc comments", () => {
  const top = fresh();
  try {
    const mdBefore = "# Title\n\n```fish\nconst   a=1\n```\n";
    const mdAfter = "# Title\n\n```fish\nconst a = 1;\n```\n";
    const fshBefore =
      "/**\n * ```fish\n * const   b=2\n * ```\n */\nexport const x: i64 = 1;\n";
    const fshAfter =
      "/**\n * ```fish\n * const b = 2;\n * ```\n */\nexport const x: i64 = 1;\n";

    const dir = writeFiles(top, "cli", [
      ["guide.md", mdBefore],
      ["lib.fsh", fshBefore],
    ]);
    const mdPath = join(dir, "guide.md");
    const fshPath = join(dir, "lib.fsh");

    // --check fails on unformatted .md and .fsh doc comment without modifying files
    same(
      String(formatPaths([mdPath], true)),
      "1",
      "--check on unformatted .md",
    );
    same(read(mdPath), mdBefore, ".md untouched by --check");
    same(
      String(formatPaths([fshPath], true)),
      "1",
      "--check on unformatted .fsh doc comment",
    );
    same(read(fshPath), fshBefore, ".fsh untouched by --check");

    // unifiedDiff reports the exact changes for .md and .fsh doc comments
    const mdDiff = unifiedDiff(mdBefore, formatMarkdown(mdBefore), "guide.md");
    assert(
      mdDiff.includes("--- a/guide.md") &&
        mdDiff.includes("-const   a=1") &&
        mdDiff.includes("+const a = 1;"),
      `unexpected md diff:\n${mdDiff}`,
    );
    const fshDiff = unifiedDiff(
      fshBefore,
      formatDocComments(format(fshBefore)),
      "lib.fsh",
    );
    assert(
      fshDiff.includes("--- a/lib.fsh") &&
        fshDiff.includes("- * const   b=2") &&
        fshDiff.includes("+ * const b = 2;"),
      `unexpected fsh diff:\n${fshDiff}`,
    );

    // --diff returns 1 and leaves files untouched
    same(
      String(
        formatPaths([mdPath, fshPath], false, { dir: "", globs: [] }, 80, true),
      ),
      "1",
      "--diff on unformatted files",
    );
    same(read(mdPath), mdBefore, ".md untouched by --diff");
    same(read(fshPath), fshBefore, ".fsh untouched by --diff");

    // Formatting the directory rewrites both .md and .fsh
    same(String(formatPaths([dir], false)), "0", "format directory");
    same(read(mdPath), mdAfter, ".md formatted");
    same(read(fshPath), fshAfter, ".fsh doc comment formatted");

    // --check passes after formatting
    same(
      String(formatPaths([dir], true)),
      "0",
      "--check passes after formatting",
    );
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});
