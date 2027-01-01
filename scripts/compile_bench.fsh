// Compile-speed benchmark suite for user programs: generates synthetic small, medium, large,
// generic-heavy, and closure-heavy Fish programs plus optional corpus ports, measures `fishc check`
// and `fishc build` wall time, `--timings` check/codegen stage times, and peak RSS via
// `/usr/bin/time`, and compares results against explicit budgets.
//
// Usage:
//   fishc run scripts/compile_bench.fsh -- [--fishc <path>] [--only <name>]
//     [--check] [--json] [--release] [--no-corpus]
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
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
  generateSynthetic,
  parseCompileBenchArgs,
  parseTimingsOutput,
  type BenchmarkSpec,
  type BudgetViolation,
  type CaseMeasurement,
  type CaseResult,
  type GeneratedFile,
  type SuiteReport,
} from "./compile_bench_lib.fsh";
import { measuredBy, timeFlag } from "./measure.fsh";

function fail(message: string): never {
  console.error(`compile_bench: ${message}`);
  return process.exit(2);
}

type RunStats = {
  wallMs: f64;
  peakMb: f64;
  stderr: string;
};

function runTimedCommand(
  fishc: string,
  subArgs: string[],
  cwd: string,
  logPath: string,
): RunStats throws IoError | Error {
  const started = performance.now();
  const cmd = `/usr/bin/time ${timeFlag(process.platform)} "$@" 2> "${logPath}" > /dev/null`;
  let shArgs: string[] = ["-c", cmd, "compile_bench", fishc];
  for (const a of subArgs) shArgs.push(a);
  const r = spawnSync("sh", shArgs, { cwd });
  const elapsedMs = performance.now() - started;
  const err = existsSync(logPath) ? readFileSync(logPath, "utf8") : "";
  if (r.status !== 0) {
    throw new Error(
      `command '${fishc} ${subArgs.join(" ")}' exited with ${r.status ?? -1}:\n${err.slice(-2000)}`,
    );
  }
  const m = measuredBy(process.platform, err);
  const wallMs = m.wall >= 0 ? m.wall * 1000.0 : elapsedMs;
  const peakMb = m.peak >= 0 ? (m.peak as f64) / 1048576.0 : -1.0;
  return { wallMs, peakMb, stderr: err };
}

function materializeFiles(
  baseDir: string,
  files: Ref<GeneratedFile[]>,
): [i64, i64] throws IoError {
  let totalLines: i64 = 0;
  let totalFiles: i64 = 0;
  for (let i: usize = 0; i < files.length; i++) {
    const f: Ref<GeneratedFile> = files[i]!;
    const dest = join(baseDir, f.path);
    mkdirSync(dirname(dest), { recursive: true });
    writeFileSync(dest, f.content);
    totalLines += countLines(f.content);
    totalFiles++;
  }
  return [totalLines, totalFiles];
}

function measureCase(
  fishc: string,
  spec: Ref<BenchmarkSpec>,
  scratchRoot: string,
  release: boolean,
): CaseMeasurement throws IoError | Error {
  const caseDir = join(scratchRoot, spec.name);
  mkdirSync(caseDir, { recursive: true });

  let entryPath = spec.entry.clone();
  let cwd = caseDir;
  let totalLines: i64;
  let totalFiles: i64;

  if (spec.kind === "synthetic") {
    const genFiles = generateSynthetic(spec.name);
    if (genFiles.length === 0) {
      throw new Error(`no synthetic generator for '${spec.name}'`);
    }
    const [lines, files] = materializeFiles(caseDir, genFiles);
    totalLines = lines;
    totalFiles = files;
    entryPath = join(caseDir, spec.entry);
  } else {
    const content = readFileSync(entryPath, "utf8");
    totalLines = countLines(content);
    totalFiles = 1;
    cwd = dirname(entryPath);
  }

  const checkLog = join(caseDir, "check.stderr.txt");
  const checkStats = runTimedCommand(
    fishc,
    ["check", entryPath, "--timings"],
    cwd,
    checkLog,
  );
  const checkTimings = parseTimingsOutput(checkStats.stderr);

  const outBin = join(caseDir, "out.bin");
  let buildArgs: string[] = ["build", entryPath, "--timings", "-o", outBin];
  if (release) buildArgs.push("--release");
  const buildLog = join(caseDir, "build.stderr.txt");
  const buildStats = runTimedCommand(fishc, buildArgs, cwd, buildLog);
  const buildTimings = parseTimingsOutput(buildStats.stderr);

  const peakMb =
    checkStats.peakMb > buildStats.peakMb
      ? checkStats.peakMb
      : buildStats.peakMb;

  return {
    name: spec.name.clone(),
    kind: spec.kind.clone(),
    lines: totalLines,
    files: totalFiles,
    checkWallMs: checkStats.wallMs,
    checkStageMs: checkTimings.checkMs,
    checkPeakMb: checkStats.peakMb,
    buildWallMs: buildStats.wallMs,
    codegenStageMs: buildTimings.codegenMs,
    compileStageMs: buildTimings.compileMs,
    linkStageMs: buildTimings.linkMs,
    buildPeakMb: buildStats.peakMb,
    peakMb,
  };
}

function main(): void throws IoError | Error {
  const args = process.argv.slice(2);
  const opts = parseCompileBenchArgs(args);
  const root = join(import.meta.dir, "..");

  const os = process.platform;
  if (os !== "darwin" && os !== "linux") {
    fail(
      `compile_bench reads macOS's or GNU's /usr/bin/time, and this is ${os}`,
    );
  }
  if (
    os === "linux" &&
    spawnSync("/usr/bin/time", ["-v", "true"]).status !== 0
  ) {
    fail(
      "compile_bench reads GNU time's -v report, and /usr/bin/time is not GNU time",
    );
  }

  const fishc = resolve(opts.fishc ?? join(root, "build", "fishc"));
  if (!existsSync(fishc)) {
    fail(
      `no fishc at ${fishc}; build one with 'fishc run scripts/build.fsh', or pass --fishc <path>`,
    );
  }

  const allSpecs = defaultBenchmarkSpecs(root, !opts.noCorpus);
  let selected: BenchmarkSpec[] = [];
  for (let i: usize = 0; i < allSpecs.length; i++) {
    const s: Ref<BenchmarkSpec> = allSpecs[i]!;
    if (opts.only === undefined || opts.only! === s.name) {
      selected.push(s.clone());
    }
  }
  if (selected.length === 0) {
    const names = allSpecs.map((s) => s.name).join(", ");
    fail(`unknown benchmark '${opts.only ?? ""}'; available: ${names}`);
  }

  const scratch = mkdtempSync(join(tmpdir(), "fish-compile-bench-"));
  let results: CaseResult[] = [];
  let allPassed = true;
  try {
    for (let i: usize = 0; i < selected.length; i++) {
      const spec: Ref<BenchmarkSpec> = selected[i]!;
      const measurement = measureCase(fishc, spec, scratch, opts.release);
      const evaluation = evaluateCase(measurement, spec.budget);
      if (!evaluation.passed) allPassed = false;
      results.push({
        measurement,
        budget: spec.budget.clone(),
        evaluation,
      });
    }
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }

  const report: SuiteReport = {
    fishc,
    platform: os,
    release: opts.release,
    passed: allPassed,
    results,
  };

  if (opts.json) {
    console.log(formatJsonReport(report));
  } else {
    console.log(formatTable(report.results));
    if (!allPassed) {
      console.error("\nBudget violations:");
      for (let i: usize = 0; i < report.results.length; i++) {
        const res: Ref<CaseResult> = report.results[i]!;
        for (let j: usize = 0; j < res.evaluation.violations.length; j++) {
          const v: Ref<BudgetViolation> = res.evaluation.violations[j]!;
          console.error(
            `  ${v.name} ${v.metric}: ${v.actual.toFixed(1)} ${v.unit} > budget ${v.budget.toFixed(1)} ${v.unit}`,
          );
        }
      }
    }
  }

  if (opts.check && !allPassed) {
    process.exit(1);
  }
}
