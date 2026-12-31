// Coverage gate (`--min`, `--since`) and per-line deduplication for generic instantiations.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { flagsOf } from "../../src/commands.fsh";
import {
  changedLinesSince,
  coverageGateError,
  coverageSummary,
  coverageTable,
  linePercent,
  parseDiffLines,
  parseMinCoverage,
} from "../../src/coverage.fsh";
import { fishcPath, read, removed, same, scratch, text } from "./support.fsh";

test("parseMinCoverage accepts 0..100 numbers and rejects invalid values", () => {
  assert(parseMinCoverage("0") === 0, "0");
  assert(parseMinCoverage("80") === 80, "80");
  assert(parseMinCoverage("85.5") === 85.5, "85.5");
  assert(parseMinCoverage("100") === 100, "100");
  assert(parseMinCoverage("100.0") === 100, "100.0");

  assert(parseMinCoverage("-1") === undefined, "negative");
  assert(parseMinCoverage("101") === undefined, "above 100");
  assert(parseMinCoverage("100.1") === undefined, "above 100 float");
  assert(parseMinCoverage("abc") === undefined, "non-numeric");
  assert(parseMinCoverage("NaN") === undefined, "NaN");
  assert(parseMinCoverage("Infinity") === undefined, "Infinity");
  assert(parseMinCoverage("") === undefined, "empty");
  assert(parseMinCoverage("80%") === undefined, "trailing percent");
  assert(parseMinCoverage(" 80") === undefined, "leading space");
});

test("coverageGateError passes at or above min and fails below min", () => {
  assert(
    coverageGateError(4, 5, 80) === undefined,
    "exact boundary 80% >= 80%",
  );
  assert(
    coverageGateError(9, 10, 85.5) === undefined,
    "90% >= 85.5%",
  );
  assert(
    coverageGateError(0, 0, 100) === undefined,
    "0 executable lines counts as 100%",
  );

  const failed = coverageGateError(2, 5, 80);
  assert(failed !== undefined, "40% < 80% must fail");
  assert(
    failed!.includes("40.00%") && failed!.includes("80.00%"),
    failed!,
  );

  const scoped = coverageGateError(1, 2, 75, "HEAD~1");
  assert(scoped !== undefined, "50% < 75% must fail");
  assert(
    scoped!.includes("50.00%") &&
      scoped!.includes("HEAD~1") &&
      scoped!.includes("75.00%"),
    scoped!,
  );
});

test("generic function compiled multiple times is counted once per source line", () => {
  // Duplicate DA lines within one SF record and a second SF record for the same file:
  // line 2 is hit in one instantiation and 0 in another -> covered once;
  // line 3 is 0 in both instantiations -> uncovered once.
  const lcov = [
    "SF:/pkg/src/generic.fsh",
    "FN:1,fsh.pick$i64",
    "FN:1,fsh.pick$string",
    "FNDA:2,fsh.pick$i64",
    "FNDA:0,fsh.pick$string",
    "FNF:2",
    "FNH:1",
    "DA:1,2",
    "DA:2,2",
    "DA:3,0",
    "DA:1,0",
    "DA:2,0",
    "DA:3,0",
    "LF:6",
    "LH:2",
    "end_of_record",
    "SF:/pkg/src/generic.fsh",
    "DA:1,1",
    "DA:2,0",
    "DA:3,0",
    "LF:3",
    "LH:1",
    "end_of_record",
    "",
  ].join("\n");

  const summary = coverageSummary(lcov, "/pkg");
  assert(summary.files.length === 1, "merged into one file");
  assert(summary.lineFound === 3, `expected 3 lines, got ${summary.lineFound}`);
  assert(summary.lineHit === 2, `expected 2 hit lines, got ${summary.lineHit}`);
  same(summary.files[0]!.missed.join(","), "3", "only line 3 missed once");
  assert(
    linePercent(summary.lineHit, summary.lineFound) > 66.6,
    "2/3 = 66.67%",
  );
  const table = coverageTable(lcov, "/pkg");
  assert(table.includes("66.67 |"), table);
  assert(table.includes("| 3\n") || table.includes("| 3"), table);
});

test("parseDiffLines parses unified -U0 hunks and ignores deletions", () => {
  const diff = [
    "diff --git a/src/math.fsh b/src/math.fsh",
    "index 1111111..2222222 100644",
    "--- a/src/math.fsh",
    "+++ b/src/math.fsh",
    "@@ -5,0 +6,3 @@",
    "+a",
    "+b",
    "+c",
    "@@ -12 +15 @@",
    "-old",
    "+new",
    "@@ -20,2 +22,0 @@",
    "-gone 1",
    "-gone 2",
    "diff --git a/src/deleted.fsh b/src/deleted.fsh",
    "deleted file mode 100644",
    "--- a/src/deleted.fsh",
    "+++ /dev/null",
    "@@ -1,2 +0,0 @@",
    "-x",
    "-y",
    "diff --git a/src/other.fsh b/src/other.fsh",
    "--- a/src/other.fsh",
    "+++ b/src/other.fsh",
    "@@ -1 +1,2 @@",
    "-old",
    "+new1",
    "+new2",
    "",
  ].join("\n");

  const changed = parseDiffLines(diff);
  assert(changed.size === 2, `expected 2 files, got ${changed.size}`);
  const math = changed.get("src/math.fsh");
  assert(math !== undefined, "src/math.fsh present");
  assert(
    math!.size === 4 &&
      math!.has(6) &&
      math!.has(7) &&
      math!.has(8) &&
      math!.has(15) &&
      !math!.has(22),
    "math changed lines are 6,7,8,15",
  );
  const other = changed.get("src/other.fsh");
  assert(
    other !== undefined && other!.size === 2 && other!.has(1) && other!.has(2),
    "other changed lines are 1,2",
  );
  assert(
    changed.get("src/deleted.fsh") === undefined,
    "deleted file ignored",
  );
});

test("coverageSummary and coverageTable filter to changed lines only", () => {
  const lcov = [
    "SF:/pkg/src/math.fsh",
    "FN:1,fsh.oldUnused",
    "FN:10,fsh.added",
    "FNDA:0,fsh.oldUnused",
    "FNDA:1,fsh.added",
    "FNF:2",
    "FNH:1",
    "DA:1,0",
    "DA:2,0",
    "DA:10,1",
    "DA:11,1",
    "DA:12,0",
    "LF:5",
    "LH:2",
    "end_of_record",
    "",
  ].join("\n");

  let changed = new Map<string, Set<usize>>();
  let mathLines = new Set<usize>();
  mathLines.add(10);
  mathLines.add(11);
  changed.set("src/math.fsh", mathLines);

  const summary = coverageSummary(lcov, "/pkg", changed);
  assert(summary.lineFound === 2, `expected 2 changed lines, got ${summary.lineFound}`);
  assert(summary.lineHit === 2, `expected 2 hit lines, got ${summary.lineHit}`);
  assert(
    coverageGateError(summary.lineHit, summary.lineFound, 100, "HEAD~1") ===
      undefined,
    "100% of changed lines covered",
  );

  // When changed lines contain no executable lines, report cleanly as 100% with no gate failure.
  let commentsOnly1 = new Map<string, Set<usize>>();
  let noneExec1 = new Set<usize>();
  noneExec1.add(99);
  commentsOnly1.set("src/math.fsh", noneExec1);
  const emptySummary = coverageSummary(lcov, "/pkg", commentsOnly1);
  assert(emptySummary.lineFound === 0, "0 executable changed lines");
  assert(
    coverageGateError(emptySummary.lineHit, emptySummary.lineFound, 100, "HEAD~1") ===
      undefined,
    "0 executable changed lines passes gate",
  );
  let commentsOnly2 = new Map<string, Set<usize>>();
  let noneExec2 = new Set<usize>();
  noneExec2.add(99);
  commentsOnly2.set("src/math.fsh", noneExec2);
  const emptyTable = coverageTable(lcov, "/pkg", commentsOnly2, "HEAD~1");
  assert(
    emptyTable.includes("no executable lines changed since HEAD~1"),
    emptyTable,
  );
});

test("changedLinesSince rejects empty and flag-like commit refs", () => {
  const root = scratch("fish-cov-ref-");
  let rejectedEmpty = false;
  try {
    changedLinesSince(root, "");
  } catch (e) {
    rejectedEmpty = e.message.includes("--since");
  }
  assert(rejectedEmpty, "empty ref rejected");

  let rejectedFlag = false;
  try {
    changedLinesSince(root, "--output=/tmp/pwn");
  } catch (e) {
    rejectedFlag = e.message.includes("--since");
  }
  assert(rejectedFlag, "flag-like ref rejected");
  removed(root);
});

test("commands.fsh exposes --min and --since on fishc test", () => {
  const flags = flagsOf("test");
  assert(flags.includes("--min"), "missing --min flag");
  assert(flags.includes("--since"), "missing --since flag");
});

function runGit(cwd: string, args: string[]) {
  const label = args.join(" ");
  const r = spawnSync("git", args, { cwd });
  assert(
    r.status === 0,
    `git ${label} failed:\n${text(r.stdout)}\n${text(r.stderr)}`,
  );
}

test("end-to-end: generic deduplication and --since HEAD~1 gate in a git repo", () => {
  const root = scratch("fish-cov-gate-e2e-");
  const dir = join(root, "pkg");
  try {
    mkdirSync(dir);
    writeFileSync(
      join(dir, "fish.toml"),
      `[package]\nname = "pkg"\nversion = "0.1.0"\n`,
    );
    // Commit 1: legacy uncovered function + generic function instantiated twice.
    writeFileSync(
      join(dir, "main.fsh"),
      [
        "export function legacyUnused(x: i64): i64 {",
        "  const a = x + 1;",
        "  const b = a * 2;",
        "  return b;",
        "}",
        "",
        "export function id<T>(x: T): T {",
        "  return x;",
        "}",
        "",
        'test("id generic", () => {',
        "  assert(id<i64>(42) === 42);",
        '  assert(id<string>("ok") === "ok");',
        "});",
        "",
      ].join("\n"),
    );
  } catch (e) {
    assert(false, `can't write repo: ${e.message}`);
  }

  runGit(dir, ["init"]);
  runGit(dir, ["config", "user.email", "test@example.com"]);
  runGit(dir, ["config", "user.name", "Test"]);
  runGit(dir, ["add", "."]);
  runGit(dir, ["commit", "-m", "initial"]);

  // Commit 2: add a covered helper and a test for it (legacyUnused remains uncovered).
  try {
    writeFileSync(
      join(dir, "main.fsh"),
      [
        "export function legacyUnused(x: i64): i64 {",
        "  const a = x + 1;",
        "  const b = a * 2;",
        "  return b;",
        "}",
        "",
        "export function id<T>(x: T): T {",
        "  return x;",
        "}",
        "",
        "export function addedHelper(x: i64): i64 {",
        "  return x + 10;",
        "}",
        "",
        'test("id generic", () => {',
        "  assert(id<i64>(42) === 42);",
        '  assert(id<string>("ok") === "ok");',
        "  assert(addedHelper(5) === 15);",
        "});",
        "",
      ].join("\n"),
    );
  } catch (e) {
    assert(false, `can't update repo: ${e.message}`);
  }
  runGit(dir, ["add", "."]);
  runGit(dir, ["commit", "-m", "add helper"]);

  const run = spawnSync(
    fishcPath(),
    ["test", "--coverage", "--coverage-reporter", "lcov"],
    { cwd: dir },
  );
  assert(
    run.status === 0,
    `fishc test --coverage failed:\n${text(run.stdout)}\n${text(run.stderr)}`,
  );
  const lcovPath = join(dir, "coverage", "lcov.info");
  assert(existsSync(lcovPath), "lcov.info generated");
  const lcov = read(lcovPath);

  // Full package coverage is < 70% because legacyUnused is uncovered.
  const full = coverageSummary(lcov, dir);
  assert(
    full.lineFound > 0 && full.lineHit < full.lineFound,
    `expected partial full coverage, got ${full.lineHit}/${full.lineFound}`,
  );
  // Generic `id<T>` instantiated for i64 and string is counted once per source line with summed hits.
  assert(
    full.files.length === 1 &&
      full.files[0]!.lines.get(8) === (2 as u64),
    "generic body line 8 counted once with 2 hits",
  );
  assert(
    coverageGateError(full.lineHit, full.lineFound, 70) !== undefined,
    "full package fails --min 70",
  );

  // Changed lines since HEAD~1 exclude legacyUnused: passes --min 70, fails --min 80.
  const changed = changedLinesSince(dir, "HEAD~1");
  const sinceSummary = coverageSummary(lcov, dir, changed);
  assert(
    sinceSummary.lineFound > 0 && sinceSummary.lineFound < full.lineFound,
    `expected filtered line count < ${full.lineFound}, got ${sinceSummary.lineFound}`,
  );
  assert(
    coverageGateError(
      sinceSummary.lineHit,
      sinceSummary.lineFound,
      70,
      "HEAD~1",
    ) === undefined,
    `changed lines (${sinceSummary.lineHit}/${sinceSummary.lineFound}) should pass --min 70`,
  );
  assert(
    coverageGateError(
      sinceSummary.lineHit,
      sinceSummary.lineFound,
      80,
      "HEAD~1",
    ) !== undefined,
    `changed lines (${sinceSummary.lineHit}/${sinceSummary.lineFound}) should fail --min 80`,
  );

  // Commit 3: comment-only change -> 0 executable changed lines since HEAD~1 -> passes gate.
  try {
    writeFileSync(
      join(dir, "main.fsh"),
      `${read(join(dir, "main.fsh"))}// trailing comment only\n`,
    );
  } catch (e) {
    assert(false, `can't append comment: ${e.message}`);
  }
  runGit(dir, ["add", "."]);
  runGit(dir, ["commit", "-m", "comment only"]);
  const commentChanged = changedLinesSince(dir, "HEAD~1");
  const commentSummary = coverageSummary(lcov, dir, commentChanged);
  assert(commentSummary.lineFound === 0, "comment-only commit has 0 exec lines");
  assert(
    coverageGateError(
      commentSummary.lineHit,
      commentSummary.lineFound,
      100,
      "HEAD~1",
    ) === undefined,
    "comment-only commit passes --min 100",
  );

  removed(root);
});
