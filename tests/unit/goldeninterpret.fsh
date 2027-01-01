// Unit tests for golden runner interpret mode (tests/goldeninterpret.fsh).
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  buildInterpretArgs,
  caseArgsOf,
  classifyProgramsForInterpret,
  emptyInterpretStats,
  formatInterpretScanReport,
  formatInterpretSummary,
  interpretCoveragePercent,
  interpretIneligibilityReason,
  isInterpretEligible,
  isRunnableCase,
  scanProgramsDirForInterpret,
  verifyInterpretOutcome,
  type InterpretStats,
} from "../goldeninterpret.fsh";
import type { Outcome, Program } from "../harness.fsh";

function makeCase(name: string, src: string, problem = ""): Program {
  return {
    name,
    label: `${name}.fsh`,
    file: `/tmp/golden/${name}.fsh`,
    src,
    problem,
  };
}

function makeOutcome(
  stdout: string,
  stderr = "",
  exitCode: i64 = 0,
  signal = "",
  timedOut = false,
  failed = false,
  printed = "",
): Outcome {
  return {
    failed,
    printed,
    warnings: [],
    notes: [],
    stdout,
    stderr,
    exitCode,
    signal,
    timedOut,
  };
}

const PLAIN_PROGRAM = `// expect: 42
function main(): void {
  console.log(42);
}
`;

test("isInterpretEligible accepts plain, args, stderr, and non-zero exit cases", () => {
  assert(
    isInterpretEligible(makeCase("plain", PLAIN_PROGRAM)),
    "plain output case is eligible",
  );
  assert(
    isInterpretEligible(
      makeCase(
        "with_args_exit",
        `// args: "hello"\n// args: "--flag"\n// stderr: note line\n// exit: 7\n// spec: 1.1\n// os: darwin\n// timeout: 15\n${PLAIN_PROGRAM}`,
      ),
    ),
    "args, stderr, non-zero exit, spec, os, and timeout remain eligible",
  );
  assert(
    isInterpretEligible(
      makeCase(
        "prose_release_comment",
        `// release, as a debug build keeps extra locks\n${PLAIN_PROGRAM}`,
      ),
    ),
    "prose comment mentioning release does not disqualify a case",
  );
});

test("isInterpretEligible rejects every incompatible directive and reports a reason", () => {
  const cases: { dir: string; expectedReason: string; runnable: boolean }[] = [
    { dir: "// mode: parse", expectedReason: "mode:parse", runnable: false },
    { dir: "// mode: llvm", expectedReason: "mode:llvm", runnable: false },
    { dir: "// mode: check", expectedReason: "mode:check", runnable: false },
    {
      dir: "// mode: release",
      expectedReason: "mode:release",
      runnable: true,
    },
    {
      dir: "// mode: overflow-checks",
      expectedReason: "mode:overflow-checks",
      runnable: true,
    },
    { dir: "// mode: abort", expectedReason: "mode:abort", runnable: true },
    {
      dir: "// mode: all-errors",
      expectedReason: "mode:all-errors",
      runnable: true,
    },
    {
      dir: "// error: type mismatch",
      expectedReason: "error",
      runnable: false,
    },
    { dir: "// errors: 2", expectedReason: "error", runnable: false },
    {
      dir: "// compile-error: bad syntax",
      expectedReason: "compile-error",
      runnable: false,
    },
    { dir: "// ir: define i64", expectedReason: "ir", runnable: false },
    { dir: "// ir-not: malloc", expectedReason: "ir", runnable: false },
    { dir: "// flag: fast", expectedReason: "flag", runnable: true },
    { dir: "// link: m", expectedReason: "link", runnable: true },
    { dir: "// allocs: 0", expectedReason: "allocs", runnable: true },
    { dir: "// release", expectedReason: "release", runnable: true },
    { dir: "// sim", expectedReason: "sim", runnable: true },
    { dir: '// stdin: "input\\n"', expectedReason: "stdin", runnable: true },
    { dir: "// env: FOO=bar", expectedReason: "env", runnable: true },
    { dir: "// panic: boom", expectedReason: "panic", runnable: true },
    { dir: "// fails: uncaught", expectedReason: "fails", runnable: true },
    { dir: "// warning: unused", expectedReason: "warning", runnable: true },
    { dir: "// note: here", expectedReason: "note", runnable: true },
  ];

  for (const c of cases) {
    const p = makeCase("disallowed", `${c.dir}\n${PLAIN_PROGRAM}`);
    assert(
      !isInterpretEligible(p),
      `expected '${c.dir}' to be ineligible for interpret mode`,
    );
    assert(
      interpretIneligibilityReason(p) === c.expectedReason,
      `expected reason '${c.expectedReason}' for '${c.dir}', got '${interpretIneligibilityReason(p)}'`,
    );
    assert(
      isRunnableCase(p) === c.runnable,
      `expected isRunnableCase=${c.runnable} for '${c.dir}'`,
    );
  }

  const broken = makeCase("broken", PLAIN_PROGRAM, "malformed header");
  assert(!isRunnableCase(broken), "case with problem is not runnable");
  assert(!isInterpretEligible(broken), "case with problem is not eligible");
  assert(
    interpretIneligibilityReason(broken) === "problem",
    "case with problem reports 'problem'",
  );
});

test("buildInterpretArgs constructs exact command line with and without case args", () => {
  const withoutArgs = buildInterpretArgs(
    "/bin/fishc",
    "/tmp/golden/arith.fsh",
    [],
  );
  assert(withoutArgs.length === 4, "no-args invocation has 4 entries");
  assert(withoutArgs[0]! === "/bin/fishc", "fishc binary first");
  assert(withoutArgs[1]! === "run", "subcommand is run");
  assert(withoutArgs[2]! === "--interpret", "interpret flag is passed");
  assert(withoutArgs[3]! === "/tmp/golden/arith.fsh", "file path follows flag");

  try {
    const parsed = caseArgsOf(
      '// args: "alpha"\n// args: "--count=3"\n// expect: ok\n',
    );
    const withArgs = buildInterpretArgs(
      "/bin/fishc",
      "/tmp/golden/cli.fsh",
      parsed,
    );
    assert(
      withArgs.length === 7,
      "with-args invocation includes separator and args",
    );
    assert(withArgs[4]! === "--", "separator precedes program args");
    assert(withArgs[5]! === "alpha", "first program arg preserved");
    assert(withArgs[6]! === "--count=3", "second program arg preserved");
  } catch (e) {
    assert(false, `unexpected JsonError: ${e.message}`);
  }
});

test("verifyInterpretOutcome validates stdout, stderr, leaks, timeout, and exit code", () => {
  const p = makeCase("ok", "// expect: hi\n// exit: 3\n// stderr: warn\n");
  assert(
    verifyInterpretOutcome(
      p,
      makeOutcome("hi\n", "warn\n", 3),
      false,
      10000,
    ) === "",
    "matching stdout, stderr, and exit code passes",
  );
  assert(
    verifyInterpretOutcome(
      p,
      makeOutcome("bye\n", "warn\n", 3),
      false,
      10000,
    ).includes("stdout differs"),
    "stdout mismatch fails",
  );
  assert(
    verifyInterpretOutcome(
      p,
      makeOutcome("hi\n", "other\n", 3),
      false,
      10000,
    ).includes("expected stderr lines"),
    "stderr mismatch fails",
  );
  assert(
    verifyInterpretOutcome(
      p,
      makeOutcome("hi\n", "warn\n", 0),
      false,
      10000,
    ).includes("expected exit 3, got 0"),
    "exit code mismatch fails",
  );
  assert(
    verifyInterpretOutcome(
      p,
      makeOutcome("hi\n", "warn\nfish: leaked 16 bytes\n", 3),
      false,
      10000,
    ).includes("it leaked"),
    "native fallback leak report fails",
  );
  assert(
    verifyInterpretOutcome(
      p,
      makeOutcome("", "", 0, "", true),
      false,
      10000,
    ).includes("ran past 10 seconds"),
    "timeout reports elapsed seconds",
  );
});

test("coverage stats and summary formatting handle zero and non-zero counts safely", () => {
  const zero = emptyInterpretStats();
  assert(
    interpretCoveragePercent(zero) === 0,
    "zero runnable cases yields 0% without divide-by-zero",
  );
  assert(
    formatInterpretSummary(zero) ===
      "interpret: 0/0 runnable cases eligible (0% interpreted, 0 native)",
    "zero summary formats cleanly",
  );

  const mixed: InterpretStats = {
    interpretedCount: 75,
    nativeFallbackCount: 5,
    ineligibleCount: 20,
    totalRunnable: 100,
  };
  assert(interpretCoveragePercent(mixed) === 75, "75/100 yields 75%");
  assert(
    formatInterpretSummary(mixed) ===
      "interpret: 75/100 runnable cases eligible (75% interpreted, 25 native)",
    "mixed summary includes fallback and ineligible in native count",
  );

  const classified = classifyProgramsForInterpret([
    makeCase("a", PLAIN_PROGRAM),
    makeCase("b", `// panic: fail\n${PLAIN_PROGRAM}`),
    makeCase("c", `// error: nope\n${PLAIN_PROGRAM}`),
  ]);
  assert(classified.totalCases === 3, "counts all 3 cases");
  assert(classified.nonRunnableCount === 1, "counts 1 non-runnable case");
  assert(classified.stats.totalRunnable === 2, "counts 2 runnable cases");
  assert(classified.stats.interpretedCount === 1, "counts 1 eligible case");
  assert(classified.stats.ineligibleCount === 1, "counts 1 ineligible case");
  assert(
    (classified.reasonCounts.get("panic") ?? 0) === 1,
    "tracks panic ineligibility reason",
  );
  const reportText = formatInterpretScanReport(classified);
  assert(
    reportText.includes(
      "interpret: 1/2 runnable cases eligible (50% interpreted, 1 native)",
    ),
    "scan report starts with coverage summary",
  );
  assert(reportText.includes("panic=1"), "scan report includes breakdown");
});

test("scanProgramsDirForInterpret accurately classifies real tests/programs subset", () => {
  const programsDir = join(import.meta.dir, "..", "programs");
  try {
    const tmp = mkdtempSync(join(tmpdir(), "fish-interpret-scan-"));
    try {
      const arithReport = scanProgramsDirForInterpret(
        programsDir,
        tmp,
        "arithmetic.fsh",
      );
      assert(
        arithReport.totalCases >= 1,
        "found arithmetic.fsh in tests/programs",
      );
      assert(
        arithReport.stats.interpretedCount >= 1,
        "arithmetic.fsh is classified as interpreter-eligible",
      );

      const allocsReport = scanProgramsDirForInterpret(
        programsDir,
        tmp,
        "allocs.fsh",
      );
      assert(
        allocsReport.totalCases >= 1,
        "found allocs.fsh in tests/programs",
      );
      assert(
        allocsReport.stats.ineligibleCount >= 1,
        "allocs.fsh is classified as native-only",
      );
      assert(
        (allocsReport.reasonCounts.get("allocs") ?? 0) >= 1,
        "allocs.fsh records allocs as ineligibility reason",
      );
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  }
});
