// Dev-mode unit test runner support: `{ release: true }` test option parsing, file release
// classification, release-test partitioning, suite command defaults, and dev-vs-release execution.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { suiteShellCommand } from "../../scripts/budget-suites.fsh";
import { CompileError } from "../../src/diag.fsh";
import { parse, type Stmt } from "../../src/parser.fsh";
import {
  partitionReleaseTests,
  testOf,
  testReleasesIn,
  type Test,
} from "../../src/tests.fsh";

function fishcPath(): string {
  return process.env["FISHC"] ?? "fishc";
}

function makeTempDir(prefix: string): string throws Error {
  try {
    return mkdtempSync(join(tmpdir(), prefix));
  } catch (e) {
    throw new Error(e.message);
  }
}

function writeText(path: string, content: string): void throws Error {
  try {
    writeFileSync(path, content);
  } catch (e) {
    throw new Error(e.message);
  }
}

function parseFirst(src: string): Stmt throws Error {
  try {
    let stmts = parse(src, { last: 0 });
    return stmts.shift()!;
  } catch (e) {
    throw new Error(e.message);
  }
}

function removeDir(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

test("testOf parses { release: true } and { release: false } across test forms", () => {
  try {
    const plain = parseFirst('test("plain", () => {});\n');
    const plainFound = testOf(plain);
    assert(plainFound !== undefined, "plain test parsed");
    assert(!plainFound!.release, "plain test defaults to release: false");

    const rel = parseFirst('test("rel", () => {}, { release: true });\n');
    const relFound = testOf(rel);
    assert(relFound !== undefined, "release test parsed");
    assert(relFound!.release, "release: true recorded");
    assert(relFound!.leaks, "leaks still defaults to true");
    assert(
      relFound!.timeout === undefined,
      "timeout still defaults to undefined",
    );

    const combined = parseFirst(
      'test("combo", () => {}, { timeout: 5000, leaks: false, release: true });\n',
    );
    const comboFound = testOf(combined);
    assert(comboFound !== undefined, "combined options parsed");
    assert(comboFound!.release, "combined release: true");
    assert(!comboFound!.leaks, "combined leaks: false");
    assert(comboFound!.timeout === 5000, "combined timeout: 5000");

    const explicitFalse = parseFirst(
      'test("dev", () => {}, { release: false });\n',
    );
    const falseFound = testOf(explicitFalse);
    assert(falseFound !== undefined, "explicit release: false parsed");
    assert(!falseFound!.release, "explicit release: false recorded");

    const eachStmt = parseFirst(
      'test.each([1, 2])("case %d", (n: i64) => { assert(n > 0); }, { release: true });\n',
    );
    const eachFound = testOf(eachStmt);
    assert(eachFound !== undefined, "test.each parsed");
    assert(eachFound!.release, "test.each release: true recorded");
    assert(eachFound!.names.length === 2, "test.each has 2 cases");

    const propStmt = parseFirst(
      'property("prop", (x: i64) => { assert(x === x); }, { release: true });\n',
    );
    const propFound = testOf(propStmt);
    assert(propFound !== undefined, "property parsed");
    assert(propFound!.release, "property release: true recorded");
  } catch (e) {
    throw new Error(e.message);
  }
});

test("testOf rejects non-boolean or duplicate release options", () => {
  const bad = parseFirst('test("bad", () => {}, { release: "yes" });\n');
  let sawBad = false;
  try {
    testOf(bad);
  } catch (e) {
    if (e instanceof CompileError) {
      sawBad = e.code === "E1106" && e.message.includes("release: true");
    }
  }
  assert(sawBad, "non-boolean release option rejected with E1106");

  const dup = parseFirst(
    'test("dup", () => {}, { release: true, release: false });\n',
  );
  let sawDup = false;
  try {
    testOf(dup);
  } catch (e) {
    if (e instanceof CompileError) sawDup = e.code === "E1106";
  }
  assert(sawDup, "duplicate release option rejected with E1106");
});

test("testReleasesIn classifies dev-only, release-only, and mixed files", () => {
  const dir = makeTempDir("fish-dev-mode-");
  try {
    const devFile = join(dir, "dev.fsh");
    writeText(
      devFile,
      'test("a", () => {});\ntest.skip("b", () => {}, { release: true });\n',
    );
    const devInfo = testReleasesIn(devFile);
    assert(devInfo !== undefined, "dev file parsed");
    assert(devInfo!.hasDev, "dev file has dev test");
    assert(!devInfo!.hasRelease, "skipped release test does not mark file");

    const relFile = join(dir, "rel.fsh");
    writeText(
      relFile,
      'describe("grp", () => {\n  test("r", () => {}, { release: true });\n});\n',
    );
    const relInfo = testReleasesIn(relFile);
    assert(relInfo !== undefined, "release file parsed");
    assert(!relInfo!.hasDev, "release-only file has no dev test");
    assert(relInfo!.hasRelease, "release-only file has release test");

    const mixedFile = join(dir, "mixed.fsh");
    writeText(
      mixedFile,
      'test("d", () => {});\ntest("r", () => {}, { release: true });\n',
    );
    const mixedInfo = testReleasesIn(mixedFile);
    assert(mixedInfo !== undefined, "mixed file parsed");
    assert(mixedInfo!.hasDev, "mixed file has dev test");
    assert(mixedInfo!.hasRelease, "mixed file has release test");
  } finally {
    removeDir(dir);
  }
});

test("partitionReleaseTests separates dev and release tests and deduplicates files", () => {
  const tests: Test[] = [
    {
      name: "dev one",
      module: { file: "a.fsh", path: "/tmp/a.fsh" },
      index: 0,
      async: false,
      timeout: undefined,
      leaks: true,
      release: false,
    },
    {
      name: "rel one",
      module: { file: "b.fsh", path: "/tmp/b.fsh" },
      index: 1,
      async: false,
      timeout: undefined,
      leaks: true,
      release: true,
    },
    {
      name: "rel two",
      module: { file: "b.fsh", path: "/tmp/b.fsh" },
      index: 2,
      async: false,
      timeout: undefined,
      leaks: true,
      release: true,
    },
    {
      name: "rel skipped",
      module: { file: "c.fsh", path: "/tmp/c.fsh" },
      index: 3,
      async: false,
      timeout: undefined,
      leaks: true,
      release: true,
      mark: "skip",
    },
  ];

  const devPart = partitionReleaseTests(tests, false);
  assert(
    devPart.devTests.length === 1 && devPart.devTests[0] === 0,
    "dev mode keeps index 0 in devTests",
  );
  assert(
    devPart.releaseTests.length === 2 &&
      devPart.releaseTests[0] === 1 &&
      devPart.releaseTests[1] === 2,
    "dev mode puts runnable release tests in releaseTests",
  );
  assert(
    devPart.releaseFiles.length === 1 &&
      devPart.releaseFiles[0] === "/tmp/b.fsh",
    "releaseFiles deduplicated and skipped file excluded",
  );

  const forcedPart = partitionReleaseTests(tests, true);
  assert(forcedPart.devTests.length === 0, "forced release has no devTests");
  assert(
    forcedPart.releaseTests.length === 3,
    "forced release runs all 3 runnable tests together",
  );
  assert(
    forcedPart.releaseFiles.length === 0,
    "forced release needs no secondary releaseFiles build",
  );
});

test("unit suite shell command runs in dev mode without --release", () => {
  const darwinCmd = suiteShellCommand("unit", "darwin");
  assert(darwinCmd.includes('"$0" test '), "darwin unit suite runs fishc test");
  assert(!darwinCmd.includes("--release"), "darwin unit suite omits --release");

  const linuxCmd = suiteShellCommand("unit", "linux");
  assert(linuxCmd.includes('"$0" test '), "linux unit suite runs fishc test");
  assert(!linuxCmd.includes("--release"), "linux unit suite omits --release");
});

test(
  "dev and release test runs execute cleanly and preserve mode-specific semantics",
  () => {
    const dir = makeTempDir("fish-dev-exec-");
    try {
      writeText(
        join(dir, "fish.toml"),
        '[package]\nname = "dev-exec-check"\nversion = "0.1.0"\n',
      );
      writeText(
        join(dir, "main.fsh"),
        [
          "function add(a: i64, b: i64): i64 { return a + b; }",
          "function main() {}",
          'test("arithmetic succeeds in both modes", () => {',
          "  assert(add(20, 22) === 42);",
          "});",
          "",
        ].join("\n"),
      );

      const devRun = spawnSync(fishcPath(), ["test"], {
        cwd: dir,
        encoding: "utf8",
      });
      const devOut = String(devRun.stdout);
      const devErr = String(devRun.stderr);
      assert(devRun.status === 0, `dev test run failed: ${devOut}${devErr}`);
      assert(
        devOut.includes("1 passed, 0 failed"),
        `unexpected dev output: ${devOut}`,
      );

      const relRun = spawnSync(fishcPath(), ["test", "--release"], {
        cwd: dir,
        encoding: "utf8",
      });
      const relOut = String(relRun.stdout);
      const relErr = String(relRun.stderr);
      assert(
        relRun.status === 0,
        `release test run failed: ${relOut}${relErr}`,
      );
      assert(
        relOut.includes("1 passed, 0 failed"),
        `unexpected release output: ${relOut}`,
      );
    } finally {
      removeDir(dir);
    }
  },
  { timeout: 60_000 },
);
