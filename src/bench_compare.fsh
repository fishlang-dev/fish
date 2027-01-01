// Saved benchmark baselines, environment fingerprinting, and noise-aware statistical
// comparison shared by `fishc bench --save/--compare/--fail-above` and `fishc bisect --bench`.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { arch, availableParallelism, cpus, platform } from "std:os";
import { dirname, join } from "std:path";

export const DEFAULT_BASELINE_NAME = "default";
export const BASELINE_SCHEMA_VERSION: i64 = 1;

export type NoiseRules = {
  thresholdPct: f64;
  absFloorMs: f64;
  confidencePct: f64;
  runs: usize;
  maxRuns: usize;
  warmup: usize;
};

export type SampleSummary = {
  n: usize;
  mean: f64;
  median: f64;
  stddev: f64;
  mad: f64;
  iqr: f64;
  min: f64;
  max: f64;
  ciLow: f64;
  ciHigh: f64;
  confidencePct: f64;
};

export type ComparisonVerdict = "good" | "bad" | "ambiguous";

export type ComparisonResult = {
  verdict: ComparisonVerdict;
  deltaMs: f64;
  deltaPct: f64;
  ciLowPct: f64;
  ciHighPct: f64;
  confidencePct: f64;
  good: SampleSummary;
  candidate: SampleSummary;
};

export type BenchBuildMode = "debug" | "release";

export type BenchEnvironment = {
  os: string;
  arch: string;
  cpuModel: string;
  cores: i64;
  buildMode: BenchBuildMode;
};

export type BenchRecord = {
  name: string;
  iterations: i64;
  summary: SampleSummary;
};

export type SavedBenchBaseline = {
  version: i64;
  name: string;
  env: BenchEnvironment;
  benchmarks: BenchRecord[];
};

export type BenchChangeKind =
  | "regressed"
  | "faster"
  | "within_noise"
  | "new"
  | "removed";

export type BenchDiffEntry = {
  name: string;
  kind: BenchChangeKind;
  baseline: BenchRecord | undefined;
  current: BenchRecord | undefined;
  deltaPct: f64;
  ciLowPct: f64;
  ciHighPct: f64;
  noiseBandPct: f64;
  beyondNoise: boolean;
  comparison: ComparisonResult | undefined;
};

export type BenchCompareReport = {
  baselineName: string;
  entries: BenchDiffEntry[];
  regressedCount: usize;
  fasterCount: usize;
  withinNoiseCount: usize;
  newCount: usize;
  removedCount: usize;
};

// Default rules for saved-benchmark comparisons: 95% confidence bounds with 0% extra
// floor so any statistically significant shift outside the noise band is reported.
export function defaultBenchNoiseRules(): NoiseRules {
  return {
    thresholdPct: 0.0,
    absFloorMs: 0.0,
    confidencePct: 95.0,
    runs: 5,
    maxRuns: 10,
    warmup: 0,
  };
}

// Two-tailed Student's t critical value for `df` degrees of freedom at `confidencePct`.
// Exact table for df 1..30 at 90%, 95%, and 99%; normal z limit for df > 30.
export function tCritical(df: usize, confidencePct: f64): f64 {
  if (df === 0) return 0.0;
  const t90: f64[] = [
    6.314, 2.92, 2.353, 2.132, 2.015, 1.943, 1.895, 1.86, 1.833, 1.812,
    1.796, 1.782, 1.771, 1.761, 1.753, 1.746, 1.74, 1.734, 1.729, 1.725,
    1.721, 1.717, 1.714, 1.711, 1.708, 1.706, 1.703, 1.701, 1.699, 1.697,
  ];
  const t95: f64[] = [
    12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228,
    2.201, 2.179, 2.16, 2.145, 2.131, 2.12, 2.11, 2.101, 2.093, 2.086,
    2.08, 2.074, 2.069, 2.064, 2.06, 2.056, 2.052, 2.048, 2.045, 2.042,
  ];
  const t99: f64[] = [
    63.657, 9.925, 5.841, 4.604, 4.032, 3.707, 3.499, 3.355, 3.25, 3.169,
    3.106, 3.055, 3.012, 2.977, 2.947, 2.921, 2.898, 2.878, 2.861, 2.845,
    2.831, 2.819, 2.807, 2.797, 2.787, 2.779, 2.771, 2.763, 2.756, 2.75,
  ];
  const idx = df <= 30 ? df - 1 : 30;
  if (confidencePct >= 98.5) return idx < 30 ? t99[idx]! : 2.576;
  if (confidencePct <= 92.5) return idx < 30 ? t90[idx]! : 1.645;
  return idx < 30 ? t95[idx]! : 1.96;
}

function percentileSorted(sorted: Ref<f64[]>, p: f64): f64 {
  const n = sorted.length;
  if (n === 0) return 0.0;
  if (n === 1) return sorted[0]!;
  const pos = p * ((n - 1) as f64);
  const lo = Math.floor(pos) as usize;
  const hi = Math.ceil(pos) as usize;
  if (lo === hi) return sorted[lo]!;
  const frac = pos - (lo as f64);
  return sorted[lo]! * (1.0 - frac) + sorted[hi]! * frac;
}

// Summarizes a sample vector with mean, median, sample stddev, MAD, IQR, and a two-tailed
// Student's t confidence interval at `confidencePct`.
/** @throws {Error} */
export function summarizeSamples(
  samples: Ref<f64[]>,
  confidencePct: f64,
): SampleSummary {
  if (samples.length === 0)
    throw new Error("cannot summarize an empty set of benchmark samples");
  let sorted: f64[] = [];
  for (const s of samples) sorted.push(s);
  sorted.sort((a, b) => a - b);

  const n = sorted.length;
  let sum = 0.0;
  for (const s of sorted) sum += s;
  const mean = sum / (n as f64);

  let sq = 0.0;
  for (const s of sorted) {
    const d = s - mean;
    sq += d * d;
  }
  const stddev = n > 1 ? Math.sqrt(sq / ((n - 1) as f64)) : 0.0;
  const median = percentileSorted(sorted, 0.5);
  const q25 = percentileSorted(sorted, 0.25);
  const q75 = percentileSorted(sorted, 0.75);
  const iqr = q75 - q25;

  let devs: f64[] = [];
  for (const s of sorted) devs.push(Math.abs(s - median));
  devs.sort((a, b) => a - b);
  const mad = percentileSorted(devs, 0.5);

  const se = n > 1 ? stddev / Math.sqrt(n as f64) : 0.0;
  const margin = n > 1 ? tCritical(n - 1, confidencePct) * se : 0.0;
  return {
    n,
    mean,
    median,
    stddev,
    mad,
    iqr,
    min: sorted[0]!,
    max: sorted[n - 1]!,
    ciLow: mean - margin,
    ciHigh: mean + margin,
    confidencePct,
  };
}

// Compares `candidate` against `good` using non-overlapping confidence bounds and the
// noise floor (`thresholdPct` and `absFloorMs`), plus a Welch t-interval for relative delta %.
export function compareDistributions(
  good: Ref<SampleSummary>,
  candidate: Ref<SampleSummary>,
  rules: Ref<NoiseRules>,
): ComparisonResult {
  const deltaMs = candidate.median - good.median;
  const base =
    good.median > 0.0
      ? good.median
      : good.mean > 0.0
        ? good.mean
        : 1.0;
  const deltaPct =
    good.median > 0.0
      ? ((candidate.median - good.median) / good.median) * 100.0
      : candidate.median > 0.0
        ? 100.0
        : 0.0;

  // Welch two-sample confidence interval for (candidate.mean - good.mean) as % of baseline.
  const vGood =
    good.n > 1 ? (good.stddev * good.stddev) / (good.n as f64) : 0.0;
  const vCand =
    candidate.n > 1
      ? (candidate.stddev * candidate.stddev) / (candidate.n as f64)
      : 0.0;
  const seDiff = Math.sqrt(vGood + vCand);
  const diffMean = candidate.mean - good.mean;
  let marginDiff = 0.0;
  if (seDiff > 0.0) {
    let df: usize = 1;
    const denom =
      (good.n > 1 ? (vGood * vGood) / ((good.n - 1) as f64) : 0.0) +
      (candidate.n > 1 ? (vCand * vCand) / ((candidate.n - 1) as f64) : 0.0);
    if (denom > 0.0) {
      const rawDf = ((vGood + vCand) * (vGood + vCand)) / denom;
      df = rawDf >= 1.0 ? (Math.floor(rawDf) as usize) : 1;
    }
    marginDiff = tCritical(df, rules.confidencePct) * seDiff;
  }
  const ciLowPct = ((diffMean - marginDiff) / base) * 100.0;
  const ciHighPct = ((diffMean + marginDiff) / base) * 100.0;

  const thresholdFactor = 1.0 + rules.thresholdPct / 100.0;
  const exceedsRel = candidate.ciLow > good.ciHigh * thresholdFactor;
  const exceedsAbs =
    rules.absFloorMs <= 0.0 ||
    candidate.ciLow - good.ciHigh > rules.absFloorMs;
  const withinRel = candidate.ciHigh <= good.ciHigh * thresholdFactor;
  const withinAbs =
    rules.absFloorMs > 0.0 &&
    candidate.ciHigh - good.ciLow <= rules.absFloorMs;

  let verdict: ComparisonVerdict = "ambiguous";
  if (exceedsRel && exceedsAbs) verdict = "bad";
  else if (withinRel || withinAbs) verdict = "good";

  return {
    verdict,
    deltaMs,
    deltaPct,
    ciLowPct,
    ciHighPct,
    confidencePct: rules.confidencePct,
    good: good.clone(),
    candidate: candidate.clone(),
  };
}

// Validates a saved baseline name against path traversal and unsafe characters.
// Only ASCII letters, digits, '.', '_', and '-' are allowed; names cannot be empty,
// exceed 128 characters, start with '.' or '-', or contain '..'.
/** @throws {Error} */
export function validateBaselineName(name: string): string {
  if (name === "" || name.length > 128)
    throw new Error(
      `invalid benchmark baseline name '${name}': must be 1 to 128 characters`,
    );
  if (
    name.includes("/") ||
    name.includes("\\") ||
    name.includes("..") ||
    name.startsWith(".") ||
    name.startsWith("-") ||
    !/^[A-Za-z0-9._-]+$/.test(name)
  )
    throw new Error(
      `invalid benchmark baseline name '${name}': use only letters, digits, '.', '_', or '-' (no path separators, leading '.'/'-', or '..')`,
    );
  return name;
}

// Resolves an optional CLI baseline name, defaulting omitted or empty values to "default".
/** @throws {Error} */
export function resolveBaselineName(raw: string | undefined): string {
  if (raw === undefined || raw === "") return DEFAULT_BASELINE_NAME;
  return validateBaselineName(raw!);
}

// Captures the current machine fingerprint and build mode for baseline provenance.
export function currentBenchEnvironment(
  buildMode: BenchBuildMode,
): BenchEnvironment {
  const cpuList = cpus();
  const cpuModel = cpuList.length > 0 ? cpuList[0]!.model.trim() : "";
  return {
    os: platform(),
    arch: arch(),
    cpuModel,
    cores: availableParallelism(),
    buildMode,
  };
}

// Refuses comparison when a saved baseline comes from a different machine or build mode.
/** @throws {Error} */
export function checkEnvironmentMatch(
  saved: Ref<BenchEnvironment>,
  current: Ref<BenchEnvironment>,
  baselineName: string,
): void {
  let diffs: string[] = [];
  if (saved.os !== current.os)
    diffs.push(`os (${saved.os} vs ${current.os})`);
  if (saved.arch !== current.arch)
    diffs.push(`arch (${saved.arch} vs ${current.arch})`);
  if (saved.cpuModel !== current.cpuModel)
    diffs.push(`cpu (${saved.cpuModel} vs ${current.cpuModel})`);
  if (saved.cores !== current.cores)
    diffs.push(`cores (${saved.cores} vs ${current.cores})`);
  if (diffs.length > 0)
    throw new Error(
      `saved benchmark baseline '${baselineName}' was recorded on a different machine: ${diffs.join(", ")}`,
    );
  if (saved.buildMode !== current.buildMode)
    throw new Error(
      `saved benchmark baseline '${baselineName}' was recorded in '${saved.buildMode}' build mode, but the current run is '${current.buildMode}'`,
    );
}

// Returns `.fish/bench/<name>.json` under `dir` after validating `name`.
/** @throws {Error} */
export function baselinePath(dir: string, name: string): string {
  const clean = validateBaselineName(name);
  return join(dir, ".fish", "bench", `${clean}.json`);
}

// Writes a saved benchmark baseline JSON file under `<dir>/.fish/bench/<name>.json`.
/** @throws {Error} */
export function saveBenchBaseline(
  dir: string,
  name: string,
  env: Ref<BenchEnvironment>,
  benchmarks: Ref<BenchRecord[]>,
): string {
  const clean = validateBaselineName(name);
  const path = baselinePath(dir, clean);
  let copied: BenchRecord[] = [];
  for (const b of benchmarks) copied.push(b.clone());
  const payload: SavedBenchBaseline = {
    version: BASELINE_SCHEMA_VERSION,
    name: clean,
    env: env.clone(),
    benchmarks: copied,
  };
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, `${JSON.stringify(payload)}\n`);
  } catch (e) {
    throw new Error(
      `failed to write benchmark baseline '${clean}' to ${path}: ${e.message}`,
    );
  }
  return path;
}

// Loads and validates a saved benchmark baseline JSON file from `<dir>/.fish/bench/<name>.json`.
/** @throws {Error} */
export function loadBenchBaseline(
  dir: string,
  name: string,
): SavedBenchBaseline {
  const clean = validateBaselineName(name);
  const path = baselinePath(dir, clean);
  if (!existsSync(path)) {
    const hint =
      clean === DEFAULT_BASELINE_NAME
        ? "fishc bench --save"
        : `fishc bench --save ${clean}`;
    throw new Error(
      `no saved benchmark baseline '${clean}' found at ${path}; save one first with '${hint}'`,
    );
  }
  let raw: string;
  try {
    raw = readFileSync(path, "utf8");
  } catch (e) {
    throw new Error(
      `failed to read benchmark baseline '${clean}' at ${path}: ${e.message}`,
    );
  }
  let parsed: SavedBenchBaseline;
  try {
    parsed = JSON.parse<SavedBenchBaseline>(raw);
  } catch (e) {
    throw new Error(
      `benchmark baseline '${clean}' at ${path} is not valid JSON: ${e.message}`,
    );
  }
  if (parsed.version !== BASELINE_SCHEMA_VERSION)
    throw new Error(
      `benchmark baseline '${clean}' has unsupported version ${parsed.version} (expected ${BASELINE_SCHEMA_VERSION})`,
    );
  if (parsed.env.buildMode !== "debug" && parsed.env.buildMode !== "release")
    throw new Error(
      `benchmark baseline '${clean}' has invalid build mode '${parsed.env.buildMode}'`,
    );
  return parsed;
}

// Compares a single benchmark record against its saved baseline using the shared
// `compareDistributions` statistical test in both directions (regression and speedup).
export function compareBenchRecord(
  baseline: Ref<BenchRecord>,
  current: Ref<BenchRecord>,
  rules: Ref<NoiseRules>,
): BenchDiffEntry {
  const cmp = compareDistributions(baseline.summary, current.summary, rules);
  const rev = compareDistributions(current.summary, baseline.summary, rules);
  const noiseBandPct = Math.abs(cmp.ciHighPct - cmp.ciLowPct) / 2.0;

  let kind: BenchChangeKind = "within_noise";
  let beyondNoise = false;
  if (cmp.verdict === "bad" && cmp.deltaPct > 0.0) {
    kind = "regressed";
    beyondNoise = true;
  } else if (rev.verdict === "bad" && cmp.deltaPct < 0.0) {
    kind = "faster";
    beyondNoise = true;
  }

  return {
    name: current.name.clone(),
    kind,
    baseline: baseline.clone(),
    current: current.clone(),
    deltaPct: cmp.deltaPct,
    ciLowPct: cmp.ciLowPct,
    ciHighPct: cmp.ciHighPct,
    noiseBandPct,
    beyondNoise,
    comparison: cmp,
  };
}

// Compares a full benchmark run against a saved baseline, refusing machine or build-mode
// mismatches and classifying each benchmark as regressed, faster, within_noise, new, or removed.
/** @throws {Error} */
export function compareBenchRuns(
  baseline: Ref<SavedBenchBaseline>,
  currentEnv: Ref<BenchEnvironment>,
  current: Ref<BenchRecord[]>,
  rules?: NoiseRules,
): BenchCompareReport {
  checkEnvironmentMatch(baseline.env, currentEnv, baseline.name);
  const activeRules =
    rules !== undefined ? rules! : defaultBenchNoiseRules();

  let byName = new Map<string, usize>();
  for (let i: usize = 0; i < baseline.benchmarks.length; i++)
    byName.set(baseline.benchmarks[i]!.name.clone(), i);

  let seen = new Set<string>();
  let entries: BenchDiffEntry[] = [];
  let regressedCount: usize = 0;
  let fasterCount: usize = 0;
  let withinNoiseCount: usize = 0;
  let newCount: usize = 0;
  let removedCount: usize = 0;

  for (const cur of current) {
    seen.add(cur.name.clone());
    const idx = byName.get(cur.name);
    if (idx === undefined) {
      entries.push({
        name: cur.name.clone(),
        kind: "new",
        baseline: undefined,
        current: cur.clone(),
        deltaPct: 0.0,
        ciLowPct: 0.0,
        ciHighPct: 0.0,
        noiseBandPct: 0.0,
        beyondNoise: false,
        comparison: undefined,
      });
      newCount++;
      continue;
    }
    const base: Ref<BenchRecord> = baseline.benchmarks[idx!]!;
    const entry = compareBenchRecord(base, cur, activeRules);
    if (entry.kind === "regressed") regressedCount++;
    else if (entry.kind === "faster") fasterCount++;
    else withinNoiseCount++;
    entries.push(entry);
  }

  for (const base of baseline.benchmarks) {
    if (seen.has(base.name)) continue;
    entries.push({
      name: base.name.clone(),
      kind: "removed",
      baseline: base.clone(),
      current: undefined,
      deltaPct: 0.0,
      ciLowPct: 0.0,
      ciHighPct: 0.0,
      noiseBandPct: 0.0,
      beyondNoise: false,
      comparison: undefined,
    });
    removedCount++;
  }

  return {
    baselineName: baseline.name.clone(),
    entries,
    regressedCount,
    fasterCount,
    withinNoiseCount,
    newCount,
    removedCount,
  };
}

// Returns every benchmark in `report` that regressed beyond noise by more than `failAbovePct`%.
export function exceedsFailAbove(
  report: Ref<BenchCompareReport>,
  failAbovePct: f64,
): BenchDiffEntry[] {
  let failed: BenchDiffEntry[] = [];
  for (const e of report.entries) {
    if (e.kind === "regressed" && e.beyondNoise && e.deltaPct > failAbovePct)
      failed.push(e.clone());
  }
  return failed;
}

export function formatBenchTime(ns: f64): string {
  if (ns < 1000.0) return `${ns.toFixed(2)} ns`;
  if (ns < 1000000.0) return `${(ns / 1000.0).toFixed(2)} µs`;
  if (ns < 1000000000.0) return `${(ns / 1000000.0).toFixed(2)} ms`;
  return `${(ns / 1000000000.0).toFixed(2)} s`;
}

export function formatBenchLine(r: Ref<BenchRecord>): string {
  const s: Ref<SampleSummary> = r.summary;
  return `${r.name}: ${formatBenchTime(s.median)}/iter (mean ${formatBenchTime(s.mean)} ± ${formatBenchTime(s.stddev)}, min ${formatBenchTime(s.min)}, max ${formatBenchTime(s.max)}, ${s.n} samples of ${r.iterations})`;
}

function fmtSignedPct(v: f64): string {
  return `${v >= 0.0 ? "+" : ""}${v.toFixed(1)}%`;
}

// Formats a comparison report for terminal output, including any `--fail-above` failure line.
export function formatBenchComparison(
  report: Ref<BenchCompareReport>,
  failAbovePct?: f64,
): string {
  let lines: string[] = [];
  lines.push(`comparison against baseline '${report.baselineName}':`);
  for (const e of report.entries) {
    if (e.kind === "new") {
      lines.push(
        `  ${e.name}: ${formatBenchTime(e.current!.summary.median)}/iter  (new)`,
      );
      continue;
    }
    if (e.kind === "removed") {
      lines.push(
        `  ${e.name}: ${formatBenchTime(e.baseline!.summary.median)}/iter  (removed)`,
      );
      continue;
    }
    const before = formatBenchTime(e.baseline!.summary.median);
    const after = formatBenchTime(e.current!.summary.median);
    if (e.kind === "regressed") {
      lines.push(
        `  ${e.name}: ${before}/iter -> ${after}/iter  ${fmtSignedPct(e.deltaPct)} (regressed, ±${e.noiseBandPct.toFixed(1)}% noise)`,
      );
    } else if (e.kind === "faster") {
      lines.push(
        `  ${e.name}: ${before}/iter -> ${after}/iter  ${fmtSignedPct(e.deltaPct)} (faster, ±${e.noiseBandPct.toFixed(1)}% noise)`,
      );
    } else {
      lines.push(
        `  ${e.name}: ${before}/iter -> ${after}/iter  ${fmtSignedPct(e.deltaPct)} (within noise, ±${e.noiseBandPct.toFixed(1)}%)`,
      );
    }
  }
  lines.push(
    `summary: ${report.regressedCount} regressed, ${report.fasterCount} faster, ${report.withinNoiseCount} within noise, ${report.newCount} new, ${report.removedCount} removed`,
  );
  if (failAbovePct !== undefined) {
    const failed = exceedsFailAbove(report, failAbovePct!);
    if (failed.length > 0) {
      let names: string[] = [];
      for (const f of failed)
        names.push(`${f.name} (${fmtSignedPct(f.deltaPct)})`);
      lines.push(
        `FAIL: ${failed.length} benchmark(s) regressed beyond --fail-above ${failAbovePct!.toFixed(1)}%: ${names.join(", ")}`,
      );
    }
  }
  return lines.join("\n");
}

export const HARNESS_RECORD_PREFIX = "__FISH_BENCH_RECORD__\t";

// Parses structured lines emitted by the benchmark harness when invoked with `--raw`.
// Any non-record stdout lines from benchmark bodies are preserved in `passthrough`.
/** @throws {Error} */
export function parseHarnessRecords(stdout: string): {
  records: BenchRecord[];
  passthrough: string[];
} {
  let records: BenchRecord[] = [];
  let passthrough: string[] = [];
  for (const line of stdout.split("\n")) {
    if (!line.startsWith(HARNESS_RECORD_PREFIX)) {
      if (line !== "") passthrough.push(line);
      continue;
    }
    const rest = line.slice(HARNESS_RECORD_PREFIX.length as i64);
    const tab1 = rest.indexOf("\t");
    if (tab1 < 0)
      throw new Error(`malformed benchmark harness record: ${line}`);
    const iterRaw = rest.slice(0, tab1);
    const afterIter = rest.slice(tab1 + 1);
    const tab2 = afterIter.indexOf("\t");
    if (tab2 < 0)
      throw new Error(`malformed benchmark harness record: ${line}`);
    const samplesRaw = afterIter.slice(0, tab2);
    const name = afterIter.slice(tab2 + 1);
    const iterations = parseInt(iterRaw);
    if (iterations === null || iterations! < 1)
      throw new Error(
        `invalid iteration count '${iterRaw}' for benchmark '${name}'`,
      );
    let samples: f64[] = [];
    for (const part of samplesRaw.split(",")) {
      if (part === "") continue;
      const v = parseFloat(part);
      if (v === null)
        throw new Error(
          `invalid sample value '${part}' for benchmark '${name}'`,
        );
      samples.push(v!);
    }
    if (samples.length === 0)
      throw new Error(`no samples recorded for benchmark '${name}'`);
    records.push({
      name,
      iterations: iterations! as i64,
      summary: summarizeSamples(samples, 95.0),
    });
  }
  return { records, passthrough };
}
