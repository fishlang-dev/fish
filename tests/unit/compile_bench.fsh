// Unit tests for the user-program compile-speed benchmark suite:
// CLI argument parsing, deterministic synthetic program generators, `fishc check`
// validation of generated programs, `--timings` parsing, budget evaluation, and JSON output.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join, resolve } from "std:path";
import {
  countLines,
  defaultBenchmarkSpecs,
  evaluateCase,
  formatJsonReport,
  formatTable,
  generateClosureHeavyProgram,
  generateGenericHeavyProgram,
  generateLargeProgram,
  generateMediumProgram,
  generateSmallProgram,
  generateSynthetic,
  parseCompileBenchArgs,
  parseTimingsOutput,
  type CaseBudget,
  type CaseMeasurement,
  type CaseResult,
  type GeneratedFile,
  type SuiteReport,
} from "../../scripts/compile_bench_lib.fsh";

const REPO_ROOT = join(import.meta.dir, "..", "..");

function resolveFishc(): string {
  const fromEnv = process.env["FISHC"];
  if (fromEnv !== undefined && fromEnv! !== "") return resolve(fromEnv!);
  return resolve(join(REPO_ROOT, "build", "fishc"));
}

function totalGeneratedLines(files: Ref<GeneratedFile[]>): i64 {
  let n: i64 = 0;
  for (let i: usize = 0; i < files.length; i++) {
    n += countLines(files[i]!.content);
  }
  return n;
}

function checkGeneratedFiles(
  name: string,
  files: Ref<GeneratedFile[]>,
): void throws IoError {
  const fishc = resolveFishc();
  assert(existsSync(fishc), `fishc binary exists at ${fishc}`);
  const dir = mkdtempSync(join(tmpdir(), `fish-compile-bench-test-${name}-`));
  try {
    for (let i: usize = 0; i < files.length; i++) {
      const f: Ref<GeneratedFile> = files[i]!;
      const dest = join(dir, f.path);
      mkdirSync(dirname(dest), { recursive: true });
      writeFileSync(dest, f.content);
    }
    const entry = join(dir, "main.fsh");
    const r = spawnSync(fishc, ["check", entry], { cwd: dir });
    const err = new TextDecoder().decode(r.stderr);
    assert(
      r.status === 0,
      `generated '${name}' failed fishc check (status ${r.status ?? -1}): ${err}`,
    );
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test("parseCompileBenchArgs handles defaults and explicit flags", () => {
  try {
    const empty: string[] = [];
    const def = parseCompileBenchArgs(empty);
    assert(def.fishc === undefined, "fishc defaults to undefined");
    assert(def.only === undefined, "only defaults to undefined");
    assert(!def.check, "check defaults to false");
    assert(!def.json, "json defaults to false");
    assert(!def.release, "release defaults to false");
    assert(!def.noCorpus, "noCorpus defaults to false");

    const args = [
      "--fishc",
      "/tmp/fishc",
      "--only",
      "small",
      "--check",
      "--json",
      "--release",
      "--no-corpus",
    ];
    const parsed = parseCompileBenchArgs(args);
    assert(parsed.fishc === "/tmp/fishc", "fishc flag parsed");
    assert(parsed.only === "small", "only flag parsed");
    assert(parsed.check, "check flag parsed");
    assert(parsed.json, "json flag parsed");
    assert(parsed.release, "release flag parsed");
    assert(parsed.noCorpus, "noCorpus flag parsed");
  } catch (e) {
    assert(false, `unexpected parse error: ${e.message}`);
  }
});

test("parseCompileBenchArgs rejects unknown flags and missing values", () => {
  const badCases: string[][] = [
    ["--chekc"],
    ["unexpected"],
    ["--only"],
    ["--fishc"],
    ["--only", "--check"],
    ["--fishc", "--json"],
  ];
  for (let i: usize = 0; i < badCases.length; i++) {
    let threw = false;
    try {
      parseCompileBenchArgs(badCases[i]!);
    } catch (_e) {
      threw = true;
    }
    assert(threw, `expected error for args '${badCases[i]!.join(" ")}'`);
  }
});

test("all 5 synthetic generators are deterministic and sized appropriately", () => {
  const names = ["small", "medium", "large", "generic-heavy", "closure-heavy"];
  for (const name of names) {
    const first = generateSynthetic(name);
    const second = generateSynthetic(name);
    assert(first.length > 0, `${name} emits at least one file`);
    assert(
      first.length === second.length,
      `${name} file count is deterministic`,
    );
    for (let i: usize = 0; i < first.length; i++) {
      assert(
        first[i]!.path === second[i]!.path,
        `${name} file path deterministic`,
      );
      assert(
        first[i]!.content === second[i]!.content,
        `${name} file content deterministic`,
      );
    }
  }

  const small = generateSmallProgram();
  const smallLines = totalGeneratedLines(small);
  assert(small.length === 1, "small has 1 file");
  assert(
    smallLines >= 80 && smallLines <= 150,
    `small line count ~100, got ${smallLines}`,
  );

  const medium = generateMediumProgram();
  const mediumLines = totalGeneratedLines(medium);
  assert(medium.length >= 4, "medium is multi-file");
  assert(
    mediumLines >= 700 && mediumLines <= 1500,
    `medium line count ~1000, got ${mediumLines}`,
  );

  const large = generateLargeProgram();
  const largeLines = totalGeneratedLines(large);
  assert(large.length >= 15, "large is multi-module");
  assert(
    largeLines >= 4000 && largeLines <= 7000,
    `large line count ~5000, got ${largeLines}`,
  );

  const genericHeavy = generateGenericHeavyProgram();
  assert(genericHeavy.length === 1, "generic-heavy has 1 file");
  assert(
    genericHeavy[0]!.content.includes("makeTriple<"),
    "generic-heavy instantiates generic functions",
  );

  const closureHeavy = generateClosureHeavyProgram();
  assert(closureHeavy.length === 1, "closure-heavy has 1 file");
  assert(
    closureHeavy[0]!.content.includes(".map(") &&
      closureHeavy[0]!.content.includes(".filter(") &&
      closureHeavy[0]!.content.includes(".reduce(") &&
      closureHeavy[0]!.content.includes("async ("),
    "closure-heavy contains map/filter/reduce and async lambdas",
  );
});

test("generated small, generic-heavy, and closure-heavy programs pass fishc check", () => {
  try {
    checkGeneratedFiles("small", generateSmallProgram());
    checkGeneratedFiles("generic-heavy", generateGenericHeavyProgram());
    checkGeneratedFiles("closure-heavy", generateClosureHeavyProgram());
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("parseTimingsOutput extracts stage timings from fishc --timings stderr", () => {
  const sample = [
    "parse          1.4 ms",
    "macros         0.1 ms",
    "check         57.2 ms (cache miss)",
    "moves          4.7 ms",
    "comptime       0.0 ms",
    "codegen       12.6 ms",
    "compile       31.5 ms",
    "link          28.3 ms",
    "total        227.6 ms",
  ].join("\n");
  const t = parseTimingsOutput(sample);
  assert(t.parseMs === 1.4, "parseMs parsed");
  assert(t.checkMs === 57.2, "checkMs parsed");
  assert(t.movesMs === 4.7, "movesMs parsed");
  assert(t.codegenMs === 12.6, "codegenMs parsed");
  assert(t.compileMs === 31.5, "compileMs parsed");
  assert(t.linkMs === 28.3, "linkMs parsed");
  assert(t.totalMs === 227.6, "totalMs parsed");
});

test("evaluateCase detects budget passes and per-metric violations", () => {
  const budget: CaseBudget = {
    checkMs: 500,
    codegenMs: 200,
    buildMs: 1500,
    peakMb: 256,
  };
  const ok: CaseMeasurement = {
    name: "small",
    kind: "synthetic",
    lines: 100,
    files: 1,
    checkWallMs: 140,
    checkStageMs: 60,
    checkPeakMb: 100,
    buildWallMs: 320,
    codegenStageMs: 15,
    compileStageMs: 80,
    linkStageMs: 40,
    buildPeakMb: 112,
    peakMb: 112,
  };
  const evalOk = evaluateCase(ok, budget);
  assert(evalOk.passed, "measurement within budget passes");
  assert(evalOk.violations.length === 0, "no violations when within budget");

  const over: CaseMeasurement = {
    name: "small",
    kind: "synthetic",
    lines: 100,
    files: 1,
    checkWallMs: 750,
    checkStageMs: 300,
    checkPeakMb: 310,
    buildWallMs: 2100,
    codegenStageMs: 350,
    compileStageMs: 500,
    linkStageMs: 120,
    buildPeakMb: 400,
    peakMb: 400,
  };
  const evalOver = evaluateCase(over, budget);
  assert(!evalOver.passed, "measurement over budget fails");
  assert(
    evalOver.violations.length === 4,
    `expected 4 violations, got ${evalOver.violations.length}`,
  );
  assert(
    evalOver.violations[0]!.metric === "check",
    "check violation reported",
  );
  assert(
    evalOver.violations[1]!.metric === "codegen",
    "codegen violation reported",
  );
  assert(
    evalOver.violations[2]!.metric === "build",
    "build violation reported",
  );
  assert(evalOver.violations[3]!.metric === "peak", "peak violation reported");
});

test("formatTable and formatJsonReport produce valid output", () => {
  try {
    const specs = defaultBenchmarkSpecs(REPO_ROOT, true);
    assert(specs.length >= 5, "includes all 5 synthetic specs");
    const budget: CaseBudget = {
      checkMs: 1500,
      codegenMs: 500,
      buildMs: 4000,
      peakMb: 300,
    };
    const m: CaseMeasurement = {
      name: "small",
      kind: "synthetic",
      lines: 98,
      files: 1,
      checkWallMs: 130.5,
      checkStageMs: 55.2,
      checkPeakMb: 101.0,
      buildWallMs: 245.0,
      codegenStageMs: 11.4,
      compileStageMs: 40.0,
      linkStageMs: 30.0,
      buildPeakMb: 108.5,
      peakMb: 108.5,
    };
    const evaluation = evaluateCase(m, budget);
    const results: CaseResult[] = [{ measurement: m, budget, evaluation }];
    const table = formatTable(results);
    assert(table.includes("benchmark"), "table includes header");
    assert(table.includes("small"), "table includes case name");
    assert(table.includes("ok"), "table includes pass status");

    const report: SuiteReport = {
      fishc: "/tmp/fishc",
      platform: "darwin",
      release: false,
      passed: true,
      results,
    };
    const json = formatJsonReport(report);
    const parsed = JSON.parse<SuiteReport>(json);
    assert(parsed.passed, "json round-trips passed flag");
    assert(parsed.results.length === 1, "json round-trips results array");
    assert(
      parsed.results[0]!.measurement.name === "small",
      "json round-trips measurement name",
    );
    assert(
      parsed.results[0]!.measurement.codegenStageMs === 11.4,
      "json round-trips codegenStageMs",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});
