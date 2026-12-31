// Tests for `fishc test --since <commit>`: git diff + uncommitted working-tree changes,
// transitive import and comptime read dependency selection, global invalidation, omitted test
// counts, and commit ref validation.
import { spawnSync } from "std:child_process";
import { mkdirSync, rmSync, writeFileSync } from "std:fs";
import { basename, join } from "std:path";
import { flagsOf } from "../../src/commands.fsh";
import { keepCompiler, readCompiler } from "../../src/testcache.fsh";
import {
  changedFilesSince,
  globalInvalidationReason,
  selectTestsSince,
  validateSinceCommit,
} from "../../src/testsince.fsh";
import { removed, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function runGit(cwd: string, args: string[]): void {
  const label = args.join(" ");
  const r = spawnSync("git", args, { cwd });
  assert(
    r.status === 0,
    `git ${label} failed:\n${text(r.stdout)}\n${text(r.stderr)}`,
  );
}

// Builds a real git repository with `a.fsh` (imported by `test_a.fsh`), `b.fsh` (imported by
// `test_b.fsh`), `shared.fsh` (imported by both), and `data.txt` (read at compile time by
// `test_a.fsh`).
function setupRepo(): {
  root: string;
  dir: string;
  files: string[];
  testA: string;
  testB: string;
} {
  const root = scratch("fish-test-since-");
  const dir = join(root, "pkg");
  try {
    mkdirSync(dir, { recursive: true });
  } catch (e) {
    assert(false, `can't mkdir ${dir}: ${e.message}`);
  }
  write(
    join(dir, "fish.toml"),
    `[package]\nname = "pkg"\nversion = "0.1.0"\n\n[comptime]\nreads = ["data.txt"]\n`,
  );
  write(join(dir, "data.txt"), "hello-v1\n");
  write(
    join(dir, "shared.fsh"),
    `export function shared(): i64 { return 1; }\n`,
  );
  write(
    join(dir, "a.fsh"),
    `import { shared } from "./shared.fsh";\nexport function fnA(): i64 { return shared() + 10; }\n`,
  );
  write(
    join(dir, "b.fsh"),
    `import { shared } from "./shared.fsh";\nexport function fnB(): i64 { return shared() + 20; }\n`,
  );
  const testA = join(dir, "test_a.fsh");
  const testB = join(dir, "test_b.fsh");
  write(
    testA,
    [
      `import { readText } from "std:comptime";`,
      `import { fnA } from "./a.fsh";`,
      `const DATA = readText("data.txt");`,
      `test("a one", () => { assert(fnA() === 11 && DATA.length > 0); });`,
      `test("a two", () => { assert(fnA() > 0); });`,
      "",
    ].join("\n"),
  );
  write(
    testB,
    [
      `import { fnB } from "./b.fsh";`,
      `test("b one", () => { assert(fnB() === 21); });`,
      "",
    ].join("\n"),
  );
  runGit(dir, ["init"]);
  runGit(dir, ["config", "user.email", "test@example.com"]);
  runGit(dir, ["config", "user.name", "Test"]);
  runGit(dir, ["add", "."]);
  runGit(dir, ["commit", "-m", "initial"]);
  const files = [
    join(dir, "shared.fsh"),
    join(dir, "a.fsh"),
    join(dir, "b.fsh"),
    testA,
    testB,
  ];
  return { root, dir, files, testA, testB };
}

function selectedBaseNames(paths: Ref<string[]>): string[] {
  let out: string[] = [];
  for (const p of paths) out.push(basename(p));
  out.sort();
  return out;
}

test("validateSinceCommit rejects empty, leading-dash, and NUL-containing refs", () => {
  assert(validateSinceCommit("HEAD") === undefined, "HEAD is valid");
  assert(validateSinceCommit("HEAD~1") === undefined, "HEAD~1 is valid");
  assert(validateSinceCommit("main") === undefined, "branch ref is valid");
  assert(validateSinceCommit("") !== undefined, "empty ref rejected");
  assert(
    validateSinceCommit("--output=/tmp/pwn") !== undefined,
    "flag-like ref rejected",
  );
  assert(validateSinceCommit("-n") !== undefined, "short flag rejected");
  assert(validateSinceCommit("HEAD\0--bad") !== undefined, "NUL byte rejected");
});

test("commands.fsh exposes --since on fishc test", () => {
  const flags = flagsOf("test");
  assert(flags.includes("--since"), "missing --since flag");
});

test("unchanged repo selects no tests and counts all tests as omitted", () => {
  const { root, dir, files } = setupRepo();
  const sel = selectTestsSince(dir, files, "HEAD", false, false);
  assert(sel.allReason === undefined, "no global invalidation");
  assert(
    sel.selected.length === 0,
    `expected 0 selected, got ${sel.selected.length}`,
  );
  assert(
    sel.omittedTests === 3,
    `expected 3 omitted tests, got ${sel.omittedTests}`,
  );
  removed(root);
});

test("uncommitted and committed edits to a.fsh select only test_a.fsh and omit test_b.fsh", () => {
  const { root, dir, files } = setupRepo();
  // Uncommitted edit to a.fsh
  write(
    join(dir, "a.fsh"),
    `import { shared } from "./shared.fsh";\nexport function fnA(): i64 { return shared() + 11; }\n`,
  );
  const uncommitted = selectTestsSince(dir, files, "HEAD", false, false);
  assert(uncommitted.allReason === undefined, "no global invalidation");
  const namesUncommitted = selectedBaseNames(uncommitted.selected);
  assert(
    namesUncommitted.includes("test_a.fsh") &&
      !namesUncommitted.includes("test_b.fsh"),
    `expected test_a.fsh only, got ${namesUncommitted.join(", ")}`,
  );
  assert(
    uncommitted.omittedTests === 1,
    `expected 1 omitted test (test_b.fsh), got ${uncommitted.omittedTests}`,
  );

  // Commit the edit to a.fsh and compare against HEAD~1
  runGit(dir, ["add", "a.fsh"]);
  runGit(dir, ["commit", "-m", "update a"]);
  const committed = selectTestsSince(dir, files, "HEAD~1", false, false);
  assert(committed.allReason === undefined, "no global invalidation");
  const namesCommitted = selectedBaseNames(committed.selected);
  assert(
    namesCommitted.includes("test_a.fsh") &&
      !namesCommitted.includes("test_b.fsh"),
    `expected test_a.fsh only after commit, got ${namesCommitted.join(", ")}`,
  );
  assert(
    committed.omittedTests === 1,
    `expected 1 omitted test after commit, got ${committed.omittedTests}`,
  );
  removed(root);
});

test("editing shared.fsh transitively selects both test_a.fsh and test_b.fsh", () => {
  const { root, dir, files } = setupRepo();
  write(
    join(dir, "shared.fsh"),
    `export function shared(): i64 { return 2; }\n`,
  );
  const sel = selectTestsSince(dir, files, "HEAD", false, false);
  assert(sel.allReason === undefined, "no global invalidation");
  const names = selectedBaseNames(sel.selected);
  assert(
    names.includes("test_a.fsh") && names.includes("test_b.fsh"),
    `expected both test files, got ${names.join(", ")}`,
  );
  assert(
    sel.omittedTests === 0,
    `expected 0 omitted tests, got ${sel.omittedTests}`,
  );
  removed(root);
});

test("editing comptime-read data.txt selects only the test reading it", () => {
  const { root, dir, files } = setupRepo();
  write(join(dir, "data.txt"), "hello-v2\n");
  const sel = selectTestsSince(dir, files, "HEAD", false, false);
  assert(sel.allReason === undefined, "no global invalidation");
  const names = selectedBaseNames(sel.selected);
  assert(
    names.includes("test_a.fsh") && !names.includes("test_b.fsh"),
    `expected test_a.fsh only for data.txt edit, got ${names.join(", ")}`,
  );
  assert(
    sel.omittedTests === 1,
    `expected 1 omitted test, got ${sel.omittedTests}`,
  );
  removed(root);
});

test("untracked test file is selected while unchanged test files are omitted", () => {
  const { root, dir, files } = setupRepo();
  const testC = join(dir, "test_c.fsh");
  write(testC, `test("c one", () => { assert(true); });\n`);
  const withNew = [...files, testC];
  const sel = selectTestsSince(dir, withNew, "HEAD", false, false);
  assert(sel.allReason === undefined, "no global invalidation");
  const names = selectedBaseNames(sel.selected);
  assert(
    names.includes("test_c.fsh") &&
      !names.includes("test_a.fsh") &&
      !names.includes("test_b.fsh"),
    `expected test_c.fsh only, got ${names.join(", ")}`,
  );
  assert(
    sel.omittedTests === 3,
    `expected 3 omitted tests, got ${sel.omittedTests}`,
  );
  removed(root);
});

test("editing fish.toml, fish.lock, or a .c/.rs file triggers global invalidation", () => {
  const { root, dir, files } = setupRepo();

  // 1. fish.toml change
  write(
    join(dir, "fish.toml"),
    `[package]\nname = "pkg"\nversion = "0.1.1"\n\n[comptime]\nreads = ["data.txt"]\n`,
  );
  const tomlSel = selectTestsSince(dir, files, "HEAD", false, false);
  assert(
    tomlSel.allReason !== undefined && tomlSel.allReason!.includes("fish.toml"),
    `expected fish.toml invalidation, got ${tomlSel.allReason ?? "none"}`,
  );
  assert(
    tomlSel.selected.length === files.length,
    "all files selected on fish.toml",
  );
  assert(tomlSel.omittedTests === 0, "0 omitted on fish.toml");

  // Restore fish.toml, add fish.lock
  runGit(dir, ["checkout", "--", "fish.toml"]);
  write(join(dir, "fish.lock"), "version = 1\n");
  const lockSel = selectTestsSince(dir, files, "HEAD", false, false);
  assert(
    lockSel.allReason !== undefined && lockSel.allReason!.includes("fish.lock"),
    `expected fish.lock invalidation, got ${lockSel.allReason ?? "none"}`,
  );
  assert(
    lockSel.selected.length === files.length,
    "all files selected on fish.lock",
  );

  // Remove fish.lock, add a .c file
  try {
    rmSync(join(dir, "fish.lock"));
  } catch (_e) {}
  write(join(dir, "helper.c"), "int helper(void) { return 1; }\n");
  const cSel = selectTestsSince(dir, files, "HEAD", false, false);
  assert(
    cSel.allReason !== undefined && cSel.allReason!.includes("helper.c"),
    `expected .c invalidation, got ${cSel.allReason ?? "none"}`,
  );
  assert(cSel.selected.length === files.length, "all files selected on .c");

  // Remove .c, add a .rs file
  try {
    rmSync(join(dir, "helper.c"));
  } catch (_e) {}
  write(join(dir, "lib.rs"), "pub fn f() -> i64 { 1 }\n");
  const rsSel = selectTestsSince(dir, files, "HEAD", false, false);
  assert(
    rsSel.allReason !== undefined && rsSel.allReason!.includes("lib.rs"),
    `expected .rs invalidation, got ${rsSel.allReason ?? "none"}`,
  );
  assert(rsSel.selected.length === files.length, "all files selected on .rs");

  // Compiler digest change triggers global invalidation
  keepCompiler(dir, "old-compiler:1:1");
  assert(
    readCompiler(dir) === "old-compiler:1:1",
    "stored compiler digest read back",
  );
  const compReason = globalInvalidationReason(
    dir,
    [],
    readCompiler(dir),
    "new-compiler:2:2",
  );
  assert(
    compReason === "compiler changed",
    `expected compiler changed, got ${compReason ?? "none"}`,
  );

  removed(root);
});

test("changedFilesSince rejects bad refs and option injection cleanly", () => {
  const { root, dir } = setupRepo();
  let badFlag = false;
  try {
    changedFilesSince(dir, "--stat");
  } catch (e) {
    badFlag = e.message.includes("--since");
  }
  assert(badFlag, "flag-like commit rejected");

  let badRef = false;
  try {
    changedFilesSince(dir, "nonexistent-ref-12345");
  } catch (e) {
    badRef = e.message.includes("--since");
  }
  assert(badRef, "nonexistent commit rejected");

  removed(root);
});
