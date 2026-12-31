// `fishc test --reporter github`: GitHub Actions `::error` annotations and `GITHUB_STEP_SUMMARY`.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { usageOf } from "../../src/commands.fsh";
import {
  githubCompileSummary,
  githubEscapeData,
  githubEscapeProperty,
  githubStepSummary,
  markdownCell,
  parseFailureLocation,
  stripAnsi,
  testReport,
  writeGithubStepSummary,
  type TestRecord,
} from "../../src/testreport.fsh";
import {
  runDefaults,
  runTestsCapturing,
  stopTests,
  type Outcome,
  type Test,
} from "../../src/tests.fsh";
import { fishcPath, read, removed, same, scratch, text } from "./support.fsh";

function writeFile(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function buildTestBinary(
  dir: string,
  binary: string,
  file: string,
): { tests: Test[]; err: string; code: i64 } {
  const run = spawnSync(fishcPath(), ["test", "-g", "-o", binary], {
    cwd: dir,
  });
  const out = text(run.stdout);
  const err = text(run.stderr);
  const code = run.status ?? -1;
  let tests: Test[] = [];
  if (code !== 0) return { tests, err, code };
  for (const line of out.split("\n")) {
    const trimmed = line.trim();
    if (trimmed === "") continue;
    const m = /^([0-9]+)\s+(.+)$/.exec(trimmed);
    if (m === null) continue;
    const index = (parseInt(m[1]!, 10) ?? 0) as usize;
    const name = m[2]!;
    tests.push({
      name,
      module: { file, path: join(dir, file) },
      index,
      line: 1,
      async: false,
      timeout: undefined,
      leaks: false,
    });
  }
  return { tests, err, code };
}

test("github escaping handles percent, newlines, carriage returns, colons, commas and ANSI codes", () => {
  same(stripAnsi("\x1b[1;31merror\x1b[0m plain"), "error plain", "stripAnsi");
  same(
    githubEscapeData("100% failed\r\nline 2\x1b[31m!\x1b[0m"),
    "100%25 failed%0D%0Aline 2!",
    "escape data",
  );
  same(
    githubEscapeProperty("dir/a,b:c%d\n\x1b[33me\x1b[0m"),
    "dir/a%2Cb%3Ac%25d%0Ae",
    "escape property",
  );
});

test("github reporter formats ::error annotations with inner panic site, fallback site and escaping", () => {
  const records: TestRecord[] = [
    { file: "src/a.fsh", name: "passes", status: "passed", line: 2, ms: 4.0 },
    {
      file: "src/a,b:100%.fsh",
      name: "assert: 100%, fail\nnow",
      status: "failed",
      line: 10,
      ms: 2.0,
      output:
        "noise before\npanicked at \x1b[31msrc/a,b:100%.fsh\x1b[0m:12:5:\nexpected 100%\r\ngot 50%\x1b[0m\nstack backtrace:\n   0: test at src/a.fsh:12:5\n",
    },
    {
      file: "src/c.fsh",
      name: "times out",
      status: "failed",
      line: 24,
      ms: 100.0,
      output: "timed out after 100ms\n",
    },
    {
      file: "src/c.fsh",
      name: "sometimes",
      status: "flaky",
      line: 30,
      ms: 5.0,
      output: "panicked at src/c.fsh:31:\nflaky boom\n",
      reason: "failed 1 of 3 runs",
    },
    {
      file: "src/c.fsh",
      name: "skipped one",
      status: "skipped",
      reason: "no tool",
    },
  ];
  const got = testReport("github", records, 111);
  const want = [
    "::error file=src/a%2Cb%3A100%25.fsh,line=12,col=5,title=assert%3A 100%25%2C fail%0Anow::expected 100%25%0Agot 50%25",
    "::error file=src/c.fsh,line=24,title=times out::timed out after 100ms",
    "::error file=src/c.fsh,line=31,title=sometimes (failed 1 of 3 runs)::flaky boom",
    "1 passed, 2 failed, 1 flaky, 1 skipped in 0.111s",
    "",
  ].join("\n");
  same(got, want, "github report");
});

test("parseFailureLocation falls back to test file and line when panic has no file:line", () => {
  const loc = parseFailureLocation(
    "panicked at a place not known:\nsomething broke\n",
    "src/fallback.fsh",
    42,
    "test failed",
  );
  same(loc.file, "src/fallback.fsh", "fallback file");
  assert(loc.line === 42, "fallback line");
  assert(loc.col === undefined, "no col");
  same(loc.message, "something broke", "panic reason preserved");
});

test("githubStepSummary escapes HTML and Markdown and lists all failures past GitHub's 10-annotation limit", () => {
  let records: TestRecord[] = [
    { file: "src/ok.fsh", name: "passes", status: "passed", line: 1, ms: 1.0 },
  ];
  for (let i: usize = 1; i <= 15; i++) {
    records.push({
      file: "src/many.fsh",
      name: `fail #${i} <script> | \`code\``,
      status: "failed",
      line: i * 10,
      ms: 1.0,
      output: `panicked at src/many.fsh:${i * 10 + 1}:3:\n<bad> & a | b\nline 2\n`,
    });
  }
  const md = githubStepSummary(records, 50);
  assert(md.includes("## fishc test summary"), "heading");
  assert(md.includes("| 1 | 15 | 0 | 0 | 0 | 0.050s |"), "totals row");
  assert(md.includes("### Failures (15)"), "all 15 failures heading");
  assert(!md.includes("<script>"), "raw HTML script tag escaped");
  assert(md.includes("&lt;script&gt;"), "escaped script tag");
  assert(md.includes("\\|"), "escaped pipe");
  assert(md.includes("\\`code\\`"), "escaped backticks");
  assert(md.includes("&lt;bad&gt; &amp; a \\| b<br>line 2"), "escaped cell");
  for (let i: usize = 1; i <= 15; i++) {
    assert(
      md.includes(`fail #${i} `),
      `failure #${i} present in step summary`,
    );
  }
  same(
    markdownCell("\x1b[31m<a> & b | `c`\r\nd\x1b[0m"),
    "&lt;a&gt; &amp; b \\| \\`c\\`<br>d",
    "markdownCell",
  );
  const compileMd = githubCompileSummary(
    "::error file=src/x.fsh,line=1::type <T> | mismatch\n",
  );
  assert(
    compileMd.includes("Tests failed to compile.") &&
      compileMd.includes("&lt;T&gt; \\| mismatch"),
    "compile summary",
  );
});

test("commands help documents --reporter github", () => {
  assert(
    usageOf("test").includes("--reporter junit|json|github"),
    `usage: ${usageOf("test")}`,
  );
});

test(
  "end-to-end --reporter github emits ::error at assertion and panic sites and writes GITHUB_STEP_SUMMARY",
  async () => {
    const root = scratch("fish-gh-reporter-");
    const pkg = join(root, "mixed");
    writeFile(
      join(pkg, "fish.toml"),
      `[package]\nname = "mixed"\nversion = "0.1.0"\n`,
    );
    writeFile(
      join(pkg, "src/main.fsh"),
      [
        "function main() {}",
        'test("passes", () => {',
        "  assert(1 + 1 === 2);",
        "});",
        'test("asserts", () => {',
        '  assert(2 > 3, "two is not greater than three");',
        "});",
        'test("panics", () => {',
        "  const xs: i64[] = [];",
        "  console.log(xs[3]);",
        "});",
        "",
      ].join("\n"),
    );
    const binary = join(root, "mixed-tests");
    const built = buildTestBinary(pkg, binary, "src/main.fsh");
    assert(built.code === 0, `buildTests failed: ${built.err}`);
    assert(built.tests.length === 3, `expected 3 tests, got ${built.tests.length}`);

    const summaryPath = join(root, "step-summary.md");
    writeFile(summaryPath, "prior step\n\n");
    const prevSummary = process.env.GITHUB_STEP_SUMMARY;
    process.env.GITHUB_STEP_SUMMARY = summaryPath;

    let options = runDefaults();
    options.reporter = "github";
    options.jobs = 1;
    let running = new Set<i32>();
    let known = new Map<usize, Outcome>();
    let times = new Map<string, f64>();
    let failing = new Set<usize>();
    let savedSeeds = new Map<usize, u64>();
    let failingSeeds = new Map<usize, u64>();
    let captured: string[] = [];
    const order: usize[] = [0, 1, 2];

    const code = await runTestsCapturing(
      running,
      binary,
      built.tests,
      order,
      pkg,
      options,
      known,
      times,
      failing,
      savedSeeds,
      failingSeeds,
      captured,
    );
    stopTests(running);

    if (prevSummary === undefined) delete process.env.GITHUB_STEP_SUMMARY;
    else process.env.GITHUB_STEP_SUMMARY = prevSummary;

    assert(code === 1, `expected exit code 1 on failures, got ${code}`);
    assert(captured.length === 1, "one report captured");
    const report = captured[0]!;
    assert(
      report.includes(
        "::error file=src/main.fsh,line=6,col=3,title=asserts::two is not greater than three",
      ),
      `missing assertion annotation:\n${report}`,
    );
    assert(
      report.includes("::error file=src/main.fsh,line=10,col=15,title=panics::") &&
        report.includes("index out of bounds"),
      `missing panic annotation:\n${report}`,
    );
    assert(
      report.includes("1 passed, 2 failed in "),
      `missing summary line:\n${report}`,
    );

    const summary = read(summaryPath);
    assert(
      summary.startsWith("prior step\n\n## fishc test summary\n"),
      `summary should append to existing file:\n${summary}`,
    );
    assert(
      summary.includes("| 1 | 2 | 0 | 0 | 0 |"),
      `missing totals in summary:\n${summary}`,
    );
    assert(
      summary.includes("| asserts | src/main.fsh:6:3 | two is not greater than three |"),
      `missing asserts row in summary:\n${summary}`,
    );
    assert(
      summary.includes("| panics | src/main.fsh:10:15 |") &&
        summary.includes("index out of bounds"),
      `missing panics row in summary:\n${summary}`,
    );

    // All-passing package returns 0 and writes clean summary.
    const okPkg = join(root, "passing");
    writeFile(
      join(okPkg, "fish.toml"),
      `[package]\nname = "passing"\nversion = "0.1.0"\n`,
    );
    writeFile(
      join(okPkg, "src/main.fsh"),
      [
        "function main() {}",
        'test("first", () => { assert(true); });',
        'test("second", () => { assert(2 + 2 === 4); });',
        "",
      ].join("\n"),
    );
    const okBin = join(root, "passing-tests");
    const okBuilt = buildTestBinary(okPkg, okBin, "src/main.fsh");
    assert(okBuilt.code === 0, `ok build failed: ${okBuilt.err}`);

    const okSummaryPath = join(root, "ok-summary.md");
    process.env.GITHUB_STEP_SUMMARY = okSummaryPath;
    let okRunning = new Set<i32>();
    let okTimes = new Map<string, f64>();
    let okFailing = new Set<usize>();
    let okCaptured: string[] = [];
    const okOrder: usize[] = [0, 1];
    const okCode = await runTestsCapturing(
      okRunning,
      okBin,
      okBuilt.tests,
      okOrder,
      okPkg,
      options,
      known,
      okTimes,
      okFailing,
      savedSeeds,
      failingSeeds,
      okCaptured,
    );
    stopTests(okRunning);

    assert(okCode === 0, `expected exit code 0 on all-pass, got ${okCode}`);
    assert(!okCaptured[0]!.includes("::error"), `no error lines:\n${okCaptured[0]!}`);
    assert(
      okCaptured[0]!.includes("2 passed, 0 failed in "),
      `all-pass summary line:\n${okCaptured[0]!}`,
    );
    const okSummary = read(okSummaryPath);
    assert(
      okSummary.includes("| 2 | 0 | 0 | 0 | 0 |") &&
        okSummary.includes("All 2 tests passed."),
      `all-pass step summary:\n${okSummary}`,
    );

    // Unset and empty GITHUB_STEP_SUMMARY work cleanly without writing or crashing.
    delete process.env.GITHUB_STEP_SUMMARY;
    let unsetRunning = new Set<i32>();
    let unsetCaptured: string[] = [];
    const unsetCode = await runTestsCapturing(
      unsetRunning,
      okBin,
      okBuilt.tests,
      okOrder,
      okPkg,
      options,
      known,
      okTimes,
      okFailing,
      savedSeeds,
      failingSeeds,
      unsetCaptured,
    );
    stopTests(unsetRunning);
    assert(unsetCode === 0, `unset GITHUB_STEP_SUMMARY exited with ${unsetCode}`);

    process.env.GITHUB_STEP_SUMMARY = "";
    writeGithubStepSummary("ignored\n");
    const untouched = join(root, "never-created.md");
    assert(!existsSync(untouched), "no stray summary file");

    if (prevSummary === undefined) delete process.env.GITHUB_STEP_SUMMARY;
    else process.env.GITHUB_STEP_SUMMARY = prevSummary;

    removed(root);
  },
  { timeout: 60_000 },
);
