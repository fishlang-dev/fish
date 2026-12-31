// Unit tests for saved benchmarks: baseline persistence, path traversal validation,
// machine and build-mode mismatch refusal, noise-aware comparison, `--fail-above` gating,
// harness record parsing, and shared comparison logic with `fishc bisect --bench`.
import { existsSync } from "std:fs";
import { join } from "std:path";
import {
  BASELINE_SCHEMA_VERSION,
  DEFAULT_BASELINE_NAME,
  HARNESS_RECORD_PREFIX,
  baselinePath,
  checkEnvironmentMatch,
  compareBenchRuns,
  compareDistributions,
  currentBenchEnvironment,
  defaultBenchNoiseRules,
  exceedsFailAbove,
  formatBenchComparison,
  formatBenchLine,
  loadBenchBaseline,
  parseHarnessRecords,
  resolveBaselineName,
  saveBenchBaseline,
  summarizeSamples,
  validateBaselineName,
  type BenchEnvironment,
  type BenchRecord,
  type SavedBenchBaseline,
} from "../../src/bench_compare.fsh";
import {
  compareDistributions as bisectCompareDistributions,
  summarizeSamples as bisectSummarizeSamples,
} from "../../src/bisect.fsh";
import { flagsOf, usageOf } from "../../src/commands.fsh";
import { read, removed, scratch } from "./support.fsh";

function makeRecord(
  name: string,
  samples: Ref<f64[]>,
  iterations: i64 = 1000,
): BenchRecord throws Error {
  return {
    name,
    iterations,
    summary: summarizeSamples(samples, 95.0),
  };
}

function makeEnv(
  os: string,
  arch: string,
  cpuModel: string,
  cores: i64,
  buildMode: "debug" | "release",
): BenchEnvironment {
  return { os, arch, cpuModel, cores, buildMode };
}

test("baseline name validation accepts safe names and rejects path traversal", () => {
  assert(
    resolveBaselineName(undefined) === DEFAULT_BASELINE_NAME,
    "omitted name should default to 'default'",
  );
  assert(
    resolveBaselineName("") === DEFAULT_BASELINE_NAME,
    "empty CLI value should default to 'default'",
  );
  assert(
    resolveBaselineName("main") === "main",
    "simple alphanumeric name should be accepted",
  );
  assert(
    validateBaselineName("release_v1.2-rc3") === "release_v1.2-rc3",
    "dots, underscores, and dashes inside name should be accepted",
  );

  const rejected: string[] = [
    "",
    "..",
    "../escape",
    "foo/../bar",
    "sub/name",
    "sub\\name",
    ".hidden",
    "-flag",
    "has space",
    "semi;colon",
    "star*glob",
  ];
  for (const bad of rejected) {
    let threw = false;
    try {
      validateBaselineName(bad);
    } catch (_e) {
      threw = true;
    }
    assert(threw, `expected baseline name '${bad}' to be rejected`);
  }
});

test("saveBenchBaseline and loadBenchBaseline persist and reload named and default baselines", () => {
  const dir = scratch("fish-bench-save-");
  try {
    const env = currentBenchEnvironment("release");
    const records: BenchRecord[] = [
      makeRecord("benches.fsh > fib 15", [1000.0, 1002.0, 998.0, 1001.0, 999.0], 4096),
      makeRecord("benches.fsh > sum", [50.0, 51.0, 49.0, 50.5, 49.5], 65536),
    ];

    const defaultPath = saveBenchBaseline(dir, DEFAULT_BASELINE_NAME, env, records);
    assert(
      defaultPath === join(dir, ".fish", "bench", "default.json"),
      `unexpected default path: ${defaultPath}`,
    );
    assert(existsSync(defaultPath), "default baseline file should exist");

    const namedPath = saveBenchBaseline(dir, "main", env, records);
    assert(
      namedPath === baselinePath(dir, "main"),
      `unexpected named path: ${namedPath}`,
    );
    assert(existsSync(namedPath), "named baseline file should exist");

    const raw = read(namedPath);
    assert(raw.includes(`"buildMode":"release"`), `missing buildMode in JSON: ${raw}`);

    const loaded = loadBenchBaseline(dir, "main");
    assert(loaded.version === BASELINE_SCHEMA_VERSION, "schema version mismatch");
    assert(loaded.name === "main", `unexpected name: ${loaded.name}`);
    assert(loaded.env.os === env.os && loaded.env.arch === env.arch, "env mismatch");
    assert(loaded.env.cores === env.cores, "cores mismatch");
    assert(loaded.env.buildMode === "release", "buildMode mismatch");
    assert(loaded.benchmarks.length === 2, "expected 2 benchmarks");
    assert(loaded.benchmarks[0]!.name === "benches.fsh > fib 15", "first bench name mismatch");
    assert(loaded.benchmarks[0]!.iterations === 4096, "iterations mismatch");
    assert(loaded.benchmarks[0]!.summary.median === 1000.0, "median mismatch");

    let missingErr = "";
    try {
      loadBenchBaseline(dir, "does-not-exist");
    } catch (e) {
      missingErr = e.message;
    }
    assert(
      missingErr.includes("no saved benchmark baseline 'does-not-exist'"),
      `expected helpful missing-baseline error, got: ${missingErr}`,
    );
  } finally {
    removed(dir);
  }
});

test("compareBenchRuns refuses baselines from another machine or build mode", () => {
  const baseEnv = makeEnv("darwin", "arm64", "Apple M3 Pro", 12, "release");
  const baseRec = makeRecord("benches.fsh > work", [100.0, 101.0, 99.0, 100.0, 100.0]);
  const baseline: SavedBenchBaseline = {
    version: BASELINE_SCHEMA_VERSION,
    name: "ci-base",
    env: baseEnv.clone(),
    benchmarks: [baseRec.clone()],
  };
  const current: BenchRecord[] = [baseRec.clone()];

  // Different OS
  let osErr = "";
  try {
    compareBenchRuns(
      baseline,
      makeEnv("linux", "arm64", "Apple M3 Pro", 12, "release"),
      current,
    );
  } catch (e) {
    osErr = e.message;
  }
  assert(
    osErr.includes("different machine") && osErr.includes("os (darwin vs linux)"),
    `expected OS mismatch error, got: ${osErr}`,
  );

  // Different arch
  let archErr = "";
  try {
    compareBenchRuns(
      baseline,
      makeEnv("darwin", "x64", "Apple M3 Pro", 12, "release"),
      current,
    );
  } catch (e) {
    archErr = e.message;
  }
  assert(
    archErr.includes("different machine") && archErr.includes("arch (arm64 vs x64)"),
    `expected arch mismatch error, got: ${archErr}`,
  );

  // Different CPU model
  let cpuErr = "";
  try {
    compareBenchRuns(
      baseline,
      makeEnv("darwin", "arm64", "Apple M2 Max", 12, "release"),
      current,
    );
  } catch (e) {
    cpuErr = e.message;
  }
  assert(
    cpuErr.includes("different machine") && cpuErr.includes("cpu (Apple M3 Pro vs Apple M2 Max)"),
    `expected CPU mismatch error, got: ${cpuErr}`,
  );

  // Different core count
  let coreErr = "";
  try {
    compareBenchRuns(
      baseline,
      makeEnv("darwin", "arm64", "Apple M3 Pro", 8, "release"),
      current,
    );
  } catch (e) {
    coreErr = e.message;
  }
  assert(
    coreErr.includes("different machine") && coreErr.includes("cores (12 vs 8)"),
    `expected cores mismatch error, got: ${coreErr}`,
  );

  // Different build mode (release vs debug)
  let modeErr = "";
  try {
    compareBenchRuns(
      baseline,
      makeEnv("darwin", "arm64", "Apple M3 Pro", 12, "debug"),
      current,
    );
  } catch (e) {
    modeErr = e.message;
  }
  assert(
    modeErr.includes("'release' build mode") && modeErr.includes("'debug'"),
    `expected build-mode mismatch error, got: ${modeErr}`,
  );

  // Matching environment succeeds
  checkEnvironmentMatch(baseEnv, baseEnv, "ci-base");
});

test("compareBenchRuns distinguishes regression, speedup, within-noise, new, and removed", () => {
  const env = makeEnv("darwin", "arm64", "Apple M3", 10, "release");
  const baseline: SavedBenchBaseline = {
    version: BASELINE_SCHEMA_VERSION,
    name: "default",
    env: env.clone(),
    benchmarks: [
      makeRecord("b.fsh > regressed", [100.0, 100.5, 99.5, 100.0, 100.2]),
      makeRecord("b.fsh > faster", [200.0, 201.0, 199.0, 200.5, 199.5]),
      makeRecord("b.fsh > noisy", [80.0, 90.0, 100.0, 110.0, 120.0]),
      makeRecord("b.fsh > removed", [50.0, 50.0, 50.0, 50.0, 50.0]),
    ],
  };

  const current: BenchRecord[] = [
    // +15% tight regression -> beyond noise
    makeRecord("b.fsh > regressed", [115.0, 115.5, 114.5, 115.0, 115.2]),
    // -20% tight speedup -> beyond noise
    makeRecord("b.fsh > faster", [160.0, 160.5, 159.5, 160.0, 160.2]),
    // +10% shift with wide variance -> overlapping CIs, within noise
    makeRecord("b.fsh > noisy", [90.0, 100.0, 110.0, 120.0, 130.0]),
    // Brand new benchmark
    makeRecord("b.fsh > added", [40.0, 40.0, 40.0, 40.0, 40.0]),
  ];

  const report = compareBenchRuns(baseline, env, current);
  assert(report.regressedCount === 1, `expected 1 regressed, got ${report.regressedCount}`);
  assert(report.fasterCount === 1, `expected 1 faster, got ${report.fasterCount}`);
  assert(report.withinNoiseCount === 1, `expected 1 within noise, got ${report.withinNoiseCount}`);
  assert(report.newCount === 1, `expected 1 new, got ${report.newCount}`);
  assert(report.removedCount === 1, `expected 1 removed, got ${report.removedCount}`);

  const reg = report.entries[0]!.clone();
  assert(
    reg.kind === "regressed" && reg.beyondNoise && reg.deltaPct > 14.0 && reg.deltaPct < 16.0,
    `unexpected regressed entry: kind=${reg.kind}, delta=${reg.deltaPct}`,
  );

  const fast = report.entries[1]!.clone();
  assert(
    fast.kind === "faster" && fast.beyondNoise && fast.deltaPct < -19.0 && fast.deltaPct > -21.0,
    `unexpected faster entry: kind=${fast.kind}, delta=${fast.deltaPct}`,
  );

  const noisy = report.entries[2]!.clone();
  assert(
    noisy.kind === "within_noise" && !noisy.beyondNoise,
    `expected noisy shift to stay within_noise, got kind=${noisy.kind}`,
  );

  const added = report.entries[3]!.clone();
  assert(added.kind === "new", `expected new, got ${added.kind}`);

  const removedEntry = report.entries[4]!.clone();
  assert(removedEntry.kind === "removed", `expected removed, got ${removedEntry.kind}`);

  // --fail-above gating:
  // 1) Threshold 20% -> passes (15% regression is below 20%)
  assert(
    exceedsFailAbove(report, 20.0).length === 0,
    "15% regression should pass --fail-above 20",
  );
  // 2) Threshold 10% -> fails on `regressed` (+15%), NOT on `noisy` (+10% within noise)
  const failedAt10 = exceedsFailAbove(report, 10.0);
  assert(
    failedAt10.length === 1 && failedAt10[0]!.name === "b.fsh > regressed",
    `expected only 'b.fsh > regressed' to fail at 10%, got ${failedAt10.length}`,
  );
  // 3) Threshold 5% -> still does NOT fail on `noisy` because it is within noise
  const failedAt5 = exceedsFailAbove(report, 5.0);
  assert(
    failedAt5.length === 1 && failedAt5[0]!.name === "b.fsh > regressed",
    `noisy benchmark must not fail --fail-above 5, got ${failedAt5.length} failures`,
  );

  const rendered = formatBenchComparison(report, 10.0);
  assert(rendered.includes("(regressed,"), `missing regressed label:\n${rendered}`);
  assert(rendered.includes("(faster,"), `missing faster label:\n${rendered}`);
  assert(rendered.includes("(within noise,"), `missing within noise label:\n${rendered}`);
  assert(rendered.includes("(new)"), `missing new label:\n${rendered}`);
  assert(rendered.includes("(removed)"), `missing removed label:\n${rendered}`);
  assert(
    rendered.includes("FAIL: 1 benchmark(s) regressed beyond --fail-above 10.0%"),
    `missing FAIL line:\n${rendered}`,
  );
});

test("bisect and bench_compare share the exact same distribution comparison", () => {
  const goodSamples: f64[] = [100.0, 101.0, 99.0, 100.5, 99.5];
  const badSamples: f64[] = [125.0, 126.0, 124.0, 125.5, 124.5];
  const rules = defaultBenchNoiseRules();

  const aGood = summarizeSamples(goodSamples, 95.0);
  const aBad = summarizeSamples(badSamples, 95.0);
  const aCmp = compareDistributions(aGood, aBad, rules);

  const bGood = bisectSummarizeSamples(goodSamples, 95.0);
  const bBad = bisectSummarizeSamples(badSamples, 95.0);
  const bCmp = bisectCompareDistributions(bGood, bBad, rules);

  assert(aCmp.verdict === bCmp.verdict && aCmp.verdict === "bad", "verdict mismatch");
  assert(aCmp.deltaPct === bCmp.deltaPct, "deltaPct mismatch");
  assert(aCmp.ciLowPct === bCmp.ciLowPct && aCmp.ciHighPct === bCmp.ciHighPct, "CI mismatch");
});

test("parseHarnessRecords decodes raw benchmark records and preserves passthrough output", () => {
  const raw = [
    "user log line",
    `${HARNESS_RECORD_PREFIX}1024\t100.0,101.0,99.0,100.0,100.0\tbenches.fsh > alpha`,
    `${HARNESS_RECORD_PREFIX}512\t2500.0,2510.0,2490.0,2500.0,2500.0\tbenches.fsh > beta`,
  ].join("\n");
  const parsed = parseHarnessRecords(raw);
  assert(parsed.passthrough.length === 1 && parsed.passthrough[0]! === "user log line", "passthrough mismatch");
  assert(parsed.records.length === 2, `expected 2 records, got ${parsed.records.length}`);
  assert(parsed.records[0]!.name === "benches.fsh > alpha", "first name mismatch");
  assert(parsed.records[0]!.iterations === 1024, "first iterations mismatch");
  assert(parsed.records[0]!.summary.median === 100.0, "first median mismatch");
  const line = formatBenchLine(parsed.records[1]!);
  assert(
    line.startsWith("benches.fsh > beta: 2.50 µs/iter") && line.includes("5 samples of 512"),
    `unexpected formatted line: ${line}`,
  );
});

test("commands.fsh advertises --save, --compare, --fail-above, and --debug on fishc bench", () => {
  const flags = flagsOf("bench");
  assert(flags.includes("--save"), `bench flags missing --save: ${flags.join(", ")}`);
  assert(flags.includes("--compare"), `bench flags missing --compare: ${flags.join(", ")}`);
  assert(flags.includes("--fail-above"), `bench flags missing --fail-above: ${flags.join(", ")}`);
  assert(flags.includes("--debug"), `bench flags missing --debug: ${flags.join(", ")}`);
  const usage = usageOf("bench");
  assert(
    usage.includes("--save") && usage.includes("--compare") && usage.includes("--fail-above"),
    `bench usage missing flags: ${usage}`,
  );
});
