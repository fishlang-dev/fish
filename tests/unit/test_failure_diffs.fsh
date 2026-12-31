// Test failure diffs in std:test (toEqual, toBe, toMatchObject, toMatchSnapshot),
// source line quoting, ANSI terminal coloring vs plain JSON/JUnit reports, and size limits.
import { spawnSync } from "std:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  colorizeFailureOutput,
  enrichFailureOutput,
  parseFailureLocation,
  quoteFailureLine,
  stripAnsi,
  testReport,
  type TestRecord,
} from "../../src/testreport.fsh";
import { same } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function writeText(path: string, content: string): void {
  try {
    writeFileSync(path, content);
  } catch (e) {
    assert(false, `writeFileSync(${path}): ${e.message}`);
  }
}

function makeTempDir(prefix: string): string {
  try {
    return mkdtempSync(join(tmpdir(), prefix));
  } catch (e) {
    assert(false, `mkdtempSync(${prefix}): ${e.message}`);
    return "";
  }
}

function makeDir(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `mkdirSync(${path}): ${e.message}`);
  }
}

function removeDir(path: string): void {
  if (path === "") return;
  try {
    rmSync(path, { recursive: true, force: true });
  } catch (_e) {}
}

function buildProgram(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  writeText(file, src);
  try {
    build(cachedSession(), file, out);
  } catch (e) {
    if (e instanceof CompileError)
      assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  return out;
}

test("quoteFailureLine quotes the failing source line with caret and handles missing or out-of-range lines", () => {
  const dir = makeTempDir("fish-quote-");
  try {
    const file = join(dir, "sample.fsh");
    writeText(
      file,
      [
        'import { expect } from "std:test";',
        'test("checks", () => {',
        "  const got = { a: 1, b: 2 };",
        "  expect(got).toEqual({ a: 1, b: 3 });",
        "});",
        "",
      ].join("\n"),
    );
    const quoted = quoteFailureLine(file, 4, 3);
    same(
      quoted ?? "<none>",
      "  4 |   expect(got).toEqual({ a: 1, b: 3 });\n    |   ^",
      "quoted line with caret",
    );
    const noCol = quoteFailureLine(file, 4, undefined);
    same(
      noCol ?? "<none>",
      "  4 |   expect(got).toEqual({ a: 1, b: 3 });",
      "quoted line without caret",
    );
    assert(
      quoteFailureLine(file, 0, 1) === undefined,
      "line 0 returns undefined",
    );
    assert(
      quoteFailureLine(file, 99, 1) === undefined,
      "out-of-range line returns undefined",
    );
    assert(
      quoteFailureLine(join(dir, "nope.fsh"), 1, 1) === undefined,
      "missing file returns undefined",
    );
  } finally {
    removeDir(dir);
  }
});

test("enrichFailureOutput resolves std:test panic to test location, quotes source, and colorizeFailureOutput colors only when enabled", () => {
  const dir = makeTempDir("fish-enrich-");
  try {
    makeDir(join(dir, "src"));
    writeText(
      join(dir, "src/spec.fsh"),
      [
        'import { expect } from "std:test";',
        'test("diff", () => {',
        "  expect({ a: 1 }).toEqual({ a: 2 });",
        "});",
        "",
      ].join("\n"),
    );
    const raw = [
      "panicked at std:test:180:5:",
      "expect(received).toEqual(expected)",
      "",
      "- Expected",
      "+ Received",
      "",
      "  {",
      "-   a: 2",
      "+   a: 1",
      "  }",
      "stack backtrace:",
      "   0: Expectation.__comparedDiff at std:test:110:5",
      '   1: test "diff" at src/spec.fsh:3:3',
      "",
    ].join("\n");
    const enriched = enrichFailureOutput(raw, dir);
    assert(
      !enriched.includes("\x1b["),
      "enriched output has no ANSI escape codes",
    );
    assert(
      enriched.includes("panicked at src/spec.fsh:3:3:\n"),
      `rewrote location: ${enriched}`,
    );
    assert(
      enriched.includes("  3 |   expect({ a: 1 }).toEqual({ a: 2 });\n    |   ^"),
      `quoted failing line: ${enriched}`,
    );

    const loc = parseFailureLocation(raw, "fallback.fsh", 1, "failed");
    same(loc.file, "src/spec.fsh", "parseFailureLocation resolves std:test");
    assert(loc.line === 3 && loc.col === 3, "resolved line and col");

    const plain = colorizeFailureOutput(enriched, false);
    same(plain, enriched, "color=false is identity");
    const colored = colorizeFailureOutput(enriched, true);
    assert(
      colored.includes("\x1b[31m-   a: 2\x1b[0m"),
      "removed line colored red",
    );
    assert(
      colored.includes("\x1b[32m+   a: 1\x1b[0m"),
      "added line colored green",
    );
    same(stripAnsi(colored), enriched, "stripping ANSI restores exact text");

    // JSON and JUnit reports carry the exact same plain text without ANSI escapes.
    const records: TestRecord[] = [
      {
        file: "src/spec.fsh",
        name: "diff",
        status: "failed",
        line: 2,
        ms: 5.0,
        output: enriched,
      },
    ];
    const jsonOut = testReport("json", records, 5.0);
    const junitOut = testReport("junit", records, 5.0);
    assert(!jsonOut.includes("\\u001b["), "JSON report has no ANSI escapes");
    assert(!jsonOut.includes("\x1b["), "JSON report has no raw ESC");
    assert(!junitOut.includes("\x1b["), "JUnit report has no ANSI escapes");
    assert(
      jsonOut.includes("panicked at src/spec.fsh:3:3:") &&
        jsonOut.includes("-   a: 2") &&
        jsonOut.includes("+   a: 1") &&
        jsonOut.includes("expect({ a: 1 }).toEqual({ a: 2 });"),
      `JSON report carries diff and source quote: ${jsonOut}`,
    );
    assert(
      junitOut.includes("panicked at src/spec.fsh:3:3:") &&
        junitOut.includes("-   a: 2") &&
        junitOut.includes("+   a: 1") &&
        junitOut.includes("expect({ a: 1 }).toEqual({ a: 2 });"),
      `JUnit report carries diff and source quote: ${junitOut}`,
    );
  } finally {
    removeDir(dir);
  }
});

test(
  "failed toEqual, toBe, toMatchObject, toMatchSnapshot and huge values emit folded plain diffs and passing code has zero leaks",
  () => {
    const dir = makeTempDir("fish-test-diffs-");
    try {
      // 1. Passing program with toEqual, toBe, toMatchObject under FISH_LEAKS=1.
      const passBin = buildProgram(
        dir,
        "passing",
        `import { expect } from "std:test";
function main(): void {
  expect("a\\nb\\nc").toBe("a\\nb\\nc");
  expect({ a: 1, b: [1, 2, 3] }).toEqual({ a: 1, b: [1, 2, 3] });
  const user = { id: 7, name: "Ada", meta: { role: "admin", active: true } };
  expect(user.clone()).toMatchObject({ name: "Ada", meta: { role: "admin" } });
  const subset = { name: "Ada" };
  expect(user).toMatchObject(subset);
  console.log("ok");
}
`,
      );
      const passRun = spawnSync("env", ["FISH_LEAKS=1", passBin]);
      same(decode(passRun.stderr), "", "passing FISH_LEAKS stderr");
      assert(passRun.status === 0, `passing exited ${passRun.status ?? -1}`);
      same(decode(passRun.stdout), "ok\n", "passing stdout");

      // 2. Failed toEqual on multi-element array with unchanged stretches folded.
      const eqBin = buildProgram(
        dir,
        "eq_fail",
        `import { expect } from "std:test";
function main(): void {
  let a: i64[] = [];
  let b: i64[] = [];
  for (let i: i64 = 1; i <= 25; i++) {
    a.push(i);
    b.push(i === 13 ? 999 : i);
  }
  expect(a).toEqual(b);
}
`,
      );
      const eqRun = spawnSync(eqBin, []);
      const eqErr = decode(eqRun.stderr);
      assert(eqRun.status !== 0, "eq_fail must fail");
      assert(!eqErr.includes("\x1b["), "no ANSI in panic output");
      assert(
        eqErr.includes("expect(received).toEqual(expected)") &&
          eqErr.includes("- Expected\n+ Received\n") &&
          eqErr.includes("-   999,") &&
          eqErr.includes("+   13,") &&
          eqErr.includes("unchanged lines ..."),
        `toEqual diff: ${eqErr}`,
      );
      // Printed once: element 1 should be folded away, not dumped twice.
      assert(
        !eqErr.includes("  1,\n"),
        `unchanged stretch folded: ${eqErr}`,
      );

      // 3. Failed toBe on multi-line strings shows actual lines rather than \n escapes.
      const strBin = buildProgram(
        dir,
        "str_fail",
        `import { expect } from "std:test";
function main(): void {
  const expected: string = "header\\nline two\\nline three\\nfooter";
  const received: string = "header\\nline TWO\\nline three\\nfooter";
  expect(received).toBe(expected);
}
`,
      );
      const strRun = spawnSync(strBin, []);
      const strErr = decode(strRun.stderr);
      assert(strRun.status !== 0, "str_fail must fail");
      assert(
        strErr.includes("  header\n- line two\n+ line TWO\n  line three\n  footer"),
        `multi-line string diff: ${strErr}`,
      );
      assert(
        !strErr.includes("\\n"),
        `no escaped \\n in multi-line string diff: ${strErr}`,
      );

      // 4. Failed toMatchObject diffs only expected fields (ignoring extra fields).
      const objBin = buildProgram(
        dir,
        "obj_fail",
        `import { expect } from "std:test";
function main(): void {
  const actual = { id: 42, name: "Ada", role: "admin", extra: "ignored" };
  expect(actual).toMatchObject({ name: "Ada", role: "member" });
}
`,
      );
      const objRun = spawnSync(objBin, []);
      const objErr = decode(objRun.stderr);
      assert(objRun.status !== 0, "obj_fail must fail");
      assert(
        objErr.includes("expect(received).toMatchObject(expected)") &&
          objErr.includes("  name: 'Ada',") &&
          objErr.includes("-   role: 'member'") &&
          objErr.includes("+   role: 'admin'") &&
          !objErr.includes("extra"),
        `toMatchObject diff: ${objErr}`,
      );

      // 5. Failed toMatchSnapshot diffs with unchanged stretches folded.
      const snapDir = join(dir, "snaps");
      makeDir(snapDir);
      let storedLines: string[] = [];
      let actualLines: string[] = [];
      for (let i: i64 = 1; i <= 20; i++) {
        storedLines.push(`row-${i}`);
        actualLines.push(i === 10 ? "row-10-changed" : `row-${i}`);
      }
      writeText(join(snapDir, "1.snap"), storedLines.join("\n"));
      const snapBin = buildProgram(
        dir,
        "snap_fail",
        `import { expect } from "std:test";
function main(): void {
  const text: string = ${JSON.stringify(actualLines.join("\n"))};
  expect(text).toMatchSnapshot();
}
`,
      );
      const snapRun = spawnSync("env", [`FISH_SNAPSHOT_DIR=${snapDir}`, snapBin]);
      const snapErr = decode(snapRun.stderr);
      assert(snapRun.status !== 0, "snap_fail must fail");
      assert(
        snapErr.includes("snapshot 1 doesn't match the one stored") &&
          snapErr.includes("unchanged lines ...") &&
          snapErr.includes("- row-10") &&
          snapErr.includes("+ ") &&
          snapErr.includes("row-10-changed"),
        `snapshot diff: ${snapErr}`,
      );

      // 6. Very large value mismatch is truncated cleanly within size limit.
      const bigBin = buildProgram(
        dir,
        "big_fail",
        `import { expect } from "std:test";
function main(): void {
  let a: string[] = [];
  let b: string[] = [];
  for (let i: i64 = 0; i < 4000; i++) {
    a.push("line-" + String(i) + "-aaaaaaaaaaaaaaaaaaaa");
    b.push("line-" + String(i) + "-bbbbbbbbbbbbbbbbbbbb");
  }
  expect(a.join("\\n")).toBe(b.join("\\n"));
}
`,
      );
      const bigRun = spawnSync(bigBin, []);
      const bigErr = decode(bigRun.stderr);
      assert(bigRun.status !== 0, "big_fail must fail");
      assert(
        bigErr.includes("truncated") || bigErr.includes("omitted"),
        `large value truncated: ${bigErr.slice(0, 400)}`,
      );
      assert(
        bigErr.length < 40_000,
        `large diff output bounded (got ${bigErr.length} bytes)`,
      );

      // 7. Enriched failure output + JSON/JUnit reports carry the exact same diff with zero ANSI.
      const enriched = enrichFailureOutput(eqErr, dir);
      const recs: TestRecord[] = [
        {
          file: "eq_fail.fsh",
          name: "array diff",
          status: "failed",
          line: 1,
          ms: 1.0,
          output: enriched,
        },
      ];
      const jsonReport = testReport("json", recs, 1.0);
      const junitReport = testReport("junit", recs, 1.0);
      assert(!jsonReport.includes("\\u001b["), "JSON has no ANSI");
      assert(!junitReport.includes("\x1b["), "JUnit has no ANSI");
      assert(
        jsonReport.includes("-   999,") && jsonReport.includes("+   13,"),
        "JSON carries diff lines",
      );
      assert(
        junitReport.includes("-   999,") && junitReport.includes("+   13,"),
        "JUnit carries diff lines",
      );
    } finally {
      removeDir(dir);
    }
  },
  { timeout: 120_000 },
);
