// `fishc bisect --bench`: bisect a benchmark or budget regression across git commits
// using repeated measurements, budget noise rules, and confidence bounds.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";

export type CommitInfo = {
  sha: string;
  shortSha: string;
  subject: string;
};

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

export type TestedCommit = {
  commit: CommitInfo;
  samples: f64[];
  summary: SampleSummary;
  verdict: ComparisonVerdict;
  deltaPct: f64;
  ciLowPct: f64;
  ciHighPct: f64;
};

export type BisectStatus = "regressed" | "no_regression" | "inconclusive";

export type BisectOptions = {
  cwd: string;
  good: string;
  bad: string;
  cmd: string | undefined;
  benchName: string | undefined;
  fishcBin: string | undefined;
  rules: NoiseRules;
};

export type BisectReport = {
  status: BisectStatus;
  good: CommitInfo;
  bad: CommitInfo;
  culprit: CommitInfo | undefined;
  goodSummary: SampleSummary | undefined;
  badSummary: SampleSummary | undefined;
  culpritSummary: SampleSummary | undefined;
  regression: ComparisonResult | undefined;
  tested: TestedCommit[];
  totalCommits: usize;
  rules: NoiseRules;
  note: string;
};

export type MeasureFn = (
  worktreeDir: string,
  commit: Ref<CommitInfo>,
  runIndex: usize,
) => f64 throws Error;

type BudgetFile = {
  noise: {
    time: f64;
    seconds: f64;
  };
};

// Default noise rules: 5 runs (extended up to 10 when ambiguous), 5% noise floor, 95% CI.
export function defaultNoiseRules(): NoiseRules {
  return {
    thresholdPct: 5.0,
    absFloorMs: 0.0,
    confidencePct: 95.0,
    runs: 5,
    maxRuns: 10,
    warmup: 0,
  };
}

// Reads `benchmarks/budget.json` when present to adopt its relative time noise and absolute
// seconds floor (converted to milliseconds).
export function loadBudgetNoise(
  repoDir: string,
): { thresholdPct: f64; absFloorMs: f64 } | undefined {
  const path = join(repoDir, "benchmarks", "budget.json");
  if (!existsSync(path)) return undefined;
  try {
    const raw = readFileSync(path, "utf8");
    const parsed = JSON.parse<BudgetFile>(raw);
    return {
      thresholdPct: parsed.noise.time * 100.0,
      absFloorMs: parsed.noise.seconds * 1000.0,
    };
  } catch (_e) {
    return undefined;
  }
}

// Validates a git revision argument before passing it to `git`. Rejects empty strings,
// leading dashes (option injection), whitespace, and ASCII control characters.
/** @throws {Error} */
export function validateGitRef(rev: string): string {
  const trimmed = rev.trim();
  if (trimmed === "" || trimmed !== rev)
    throw new Error(`invalid git revision '${rev}': must be non-empty without surrounding whitespace`);
  if (rev.startsWith("-"))
    throw new Error(
      `invalid git revision '${rev}': revision must not start with '-'`,
    );
  for (let i: usize = 0; i < rev.length; i++) {
    const code = rev.charCodeAt(i);
    if (code <= 32 || code === 127)
      throw new Error(
        `invalid git revision '${rev}': contains whitespace or control characters`,
      );
  }
  return rev;
}

function decodeUtf8(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function firstLine(text: string): string {
  const trimmed = text.trim();
  const nl = trimmed.indexOf("\n");
  return nl < 0 ? trimmed : trimmed.slice(0, nl);
}

function runGit(
  cwd: string,
  args: string[],
): { status: i64; stdout: string; stderr: string } throws Error {
  const r = spawnSync("git", args, { cwd });
  if (r.error !== null)
    throw new Error(`failed to run git: ${r.error!.message}`);
  return {
    status: r.status ?? -1,
    stdout: decodeUtf8(r.stdout),
    stderr: decodeUtf8(r.stderr),
  };
}

/** @throws {Error} */
export function repoRoot(cwd: string): string {
  const r = runGit(cwd, ["rev-parse", "--show-toplevel"]);
  if (r.status !== 0)
    throw new Error(
      `not a git repository at '${cwd}': ${firstLine(r.stderr)}`,
    );
  try {
    return realpathSync(r.stdout.trim());
  } catch (e) {
    throw new Error(`failed to resolve git root: ${e.message}`);
  }
}

/** @throws {Error} */
export function resolveCommit(root: string, rev: string): CommitInfo {
  const clean = validateGitRef(rev);
  const verified = runGit(root, [
    "rev-parse",
    "--verify",
    "--quiet",
    `${clean}^{commit}`,
  ]);
  if (verified.status !== 0)
    throw new Error(`unknown git commit '${clean}': ${firstLine(verified.stderr)}`);
  const sha = verified.stdout.trim();
  const shortSha = sha.length > 12 ? sha.slice(0, 12) : sha.clone();
  const meta = runGit(root, ["log", "-1", "--format=%s", sha]);
  const subject = meta.status === 0 ? firstLine(meta.stdout) : "";
  return { sha, shortSha, subject };
}

/** @throws {Error} */
export function listCommitRange(
  root: string,
  goodSha: string,
  badSha: string,
): CommitInfo[] {
  const g = validateGitRef(goodSha);
  const b = validateGitRef(badSha);
  const listed = runGit(root, [
    "rev-list",
    "--first-parent",
    "--reverse",
    `${g}..${b}`,
  ]);
  if (listed.status !== 0)
    throw new Error(
      `failed to list commits between '${g}' and '${b}': ${firstLine(listed.stderr)}`,
    );
  let commits: CommitInfo[] = [];
  for (const raw of listed.stdout.split("\n")) {
    const sha = raw.trim();
    if (sha === "") continue;
    const shortSha = sha.length > 12 ? sha.slice(0, 12) : sha.clone();
    const meta = runGit(root, ["log", "-1", "--format=%s", sha]);
    const subject = meta.status === 0 ? firstLine(meta.stdout) : "";
    commits.push({ sha, shortSha, subject });
  }
  return commits;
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

// Parses a `fishc bench` output line for `benchName` (or the first benchmark line if empty)
// and returns its median time per iteration in milliseconds.
export function parseBenchOutputMs(
  stdout: string,
  benchName: string | undefined,
): f64 | undefined {
  const re =
    /^(.+?):\s+([0-9]+(?:\.[0-9]+)?)\s+(ns|µs|us|ms|s)\/iter\b/;
  for (const line of stdout.split("\n")) {
    const m = re.exec(line.trim());
    if (m === null) continue;
    const label = m![1]!;
    if (
      benchName !== undefined &&
      benchName! !== "" &&
      !label.includes(benchName!)
    )
      continue;
    const value = parseFloat(m![2]!);
    if (value === null) continue;
    const unit = m![3]!;
    if (unit === "ns") return value! / 1000000.0;
    if (unit === "µs" || unit === "us") return value! / 1000.0;
    if (unit === "ms") return value!;
    if (unit === "s") return value! * 1000.0;
  }
  return undefined;
}

// Parses an optional `FISH_BISECT_METRIC=<ms>` line from a command's stdout.
export function parseCommandMetricMs(stdout: string): f64 | undefined {
  const re = /^FISH_BISECT_METRIC=([0-9]+(?:\.[0-9]+)?)\s*$/;
  for (const line of stdout.split("\n")) {
    const m = re.exec(line.trim());
    if (m === null) continue;
    const value = parseFloat(m![1]!);
    if (value !== null) return value!;
  }
  return undefined;
}

function defaultMeasure(
  options: Ref<BisectOptions>,
  worktreeDir: string,
): f64 throws Error {
  if (options.cmd !== undefined) {
    const started = performance.now();
    const r = spawnSync("sh", ["-c", options.cmd!], { cwd: worktreeDir });
    const elapsed = performance.now() - started;
    if (r.error !== null)
      throw new Error(`measurement command failed to start: ${r.error!.message}`);
    if ((r.status ?? -1) !== 0)
      throw new Error(
        `measurement command exited with ${r.status ?? -1}: ${firstLine(decodeUtf8(r.stderr))}`,
      );
    const explicit = parseCommandMetricMs(decodeUtf8(r.stdout));
    return explicit !== undefined ? explicit! : elapsed;
  }
  const fishcBin = options.fishcBin ?? "fishc";
  let args: string[] = ["bench"];
  if (options.benchName !== undefined && options.benchName! !== "")
    args.push(options.benchName!.clone());
  const r = spawnSync(fishcBin, args, { cwd: worktreeDir });
  if (r.error !== null)
    throw new Error(`failed to run '${fishcBin} bench': ${r.error!.message}`);
  if ((r.status ?? -1) !== 0)
    throw new Error(
      `'${fishcBin} bench' exited with ${r.status ?? -1}: ${firstLine(decodeUtf8(r.stderr))}`,
    );
  const parsed = parseBenchOutputMs(decodeUtf8(r.stdout), options.benchName);
  if (parsed === undefined)
    throw new Error(
      `could not parse benchmark timing from '${fishcBin} bench' output`,
    );
  return parsed!;
}

// Measures `commit` in a temporary detached git worktree, always removing the worktree in
// `finally`. When `baseline` is provided and the initial classification is ambiguous, takes
// additional samples up to `rules.maxRuns` before deciding.
function measureCommitInWorktree(
  root: string,
  commit: Ref<CommitInfo>,
  options: Ref<BisectOptions>,
  baseline: SampleSummary | undefined,
  measure: Ref<MeasureFn | undefined>,
): {
  samples: f64[];
  summary: SampleSummary;
  comparison: ComparisonResult | undefined;
} throws Error {
  let worktreeDir = "";
  try {
    worktreeDir = mkdtempSync(join(tmpdir(), "fishc-bisect-"));
  } catch (e) {
    throw new Error(`failed to create temporary worktree directory: ${e.message}`);
  }
  let added = false;
  try {
    const add = runGit(root, [
      "worktree",
      "add",
      "--detach",
      "--quiet",
      worktreeDir,
      `${commit.sha}^{commit}`,
    ]);
    if (add.status !== 0)
      throw new Error(
        `failed to check out commit '${commit.shortSha}': ${firstLine(add.stderr)}`,
      );
    added = true;

    const rules: Ref<NoiseRules> = options.rules;
    for (let w: usize = 0; w < rules.warmup; w++) {
      if (measure !== undefined) measure!(worktreeDir, commit, w);
      else defaultMeasure(options, worktreeDir);
    }

    let samples: f64[] = [];
    for (let i: usize = 0; i < rules.runs; i++) {
      const v =
        measure !== undefined
          ? measure!(worktreeDir, commit, i)
          : defaultMeasure(options, worktreeDir);
      samples.push(v);
    }

    let summary = summarizeSamples(samples, rules.confidencePct);
    let comparison: ComparisonResult | undefined =
      baseline === undefined
        ? undefined
        : compareDistributions(baseline!, summary, rules);

    // Automatically extend sampling up to maxRuns when confidence bounds overlap.
    while (
      comparison !== undefined &&
      comparison!.verdict === "ambiguous" &&
      samples.length < rules.maxRuns
    ) {
      const idx = samples.length;
      const v =
        measure !== undefined
          ? measure!(worktreeDir, commit, idx)
          : defaultMeasure(options, worktreeDir);
      samples.push(v);
      summary = summarizeSamples(samples, rules.confidencePct);
      comparison = compareDistributions(baseline!, summary, rules);
    }

    return { samples, summary, comparison };
  } finally {
    if (added) {
      try {
        runGit(root, ["worktree", "remove", "--force", worktreeDir]);
      } catch (_e) {}
    }
    try {
      rmSync(worktreeDir, { recursive: true, force: true });
    } catch (_e) {}
  }
}

// Runs a statistical binary search between `options.good` and `options.bad`, naming the
// first commit that regressed beyond the configured noise rules and confidence bounds.
/** @throws {Error} */
export function bisectBench(
  options: BisectOptions,
  measure?: MeasureFn,
): BisectReport {
  if (options.rules.runs < 1)
    throw new Error("--runs must be at least 1");
  if (options.rules.confidencePct <= 0.0 || options.rules.confidencePct >= 100.0)
    throw new Error("--confidence must be between 0 and 100");
  if (options.rules.thresholdPct < 0.0)
    throw new Error("--threshold must be non-negative");

  const root = repoRoot(options.cwd);
  const goodCommit = resolveCommit(root, options.good);
  const badCommit = resolveCommit(root, options.bad);

  if (goodCommit.sha === badCommit.sha) {
    return {
      status: "no_regression",
      good: goodCommit,
      bad: badCommit,
      culprit: undefined,
      goodSummary: undefined,
      badSummary: undefined,
      culpritSummary: undefined,
      regression: undefined,
      tested: [],
      totalCommits: 1,
      rules: options.rules.clone(),
      note: "good and bad refer to the same commit",
    };
  }

  const anc = runGit(root, [
    "merge-base",
    "--is-ancestor",
    goodCommit.sha,
    badCommit.sha,
  ]);
  if (anc.status !== 0)
    throw new Error(
      `commit '${goodCommit.shortSha}' is not an ancestor of '${badCommit.shortSha}'`,
    );

  const range = listCommitRange(root, goodCommit.sha, badCommit.sha);
  let commits: CommitInfo[] = [goodCommit.clone()];
  for (const c of range) commits.push(c.clone());

  let tested: TestedCommit[] = [];

  // 1. Measure `good` baseline endpoint.
  const goodMeas = measureCommitInWorktree(
    root,
    commits[0]!,
    options,
    undefined,
    measure,
  );
  const goodSummary = goodMeas.summary;
  tested.push({
    commit: commits[0]!.clone(),
    samples: goodMeas.samples,
    summary: goodSummary.clone(),
    verdict: "good",
    deltaPct: 0.0,
    ciLowPct: 0.0,
    ciHighPct: 0.0,
  });

  // 2. Measure `bad` endpoint and verify a real regression exists.
  const badIdx = commits.length - 1;
  const badMeas = measureCommitInWorktree(
    root,
    commits[badIdx]!,
    options,
    goodSummary.clone(),
    measure,
  );
  const badSummary = badMeas.summary;
  const badCmp = badMeas.comparison!;
  tested.push({
    commit: commits[badIdx]!.clone(),
    samples: badMeas.samples,
    summary: badSummary.clone(),
    verdict: badCmp.verdict,
    deltaPct: badCmp.deltaPct,
    ciLowPct: badCmp.ciLowPct,
    ciHighPct: badCmp.ciHighPct,
  });

  if (badCmp.verdict === "good") {
    return {
      status: "no_regression",
      good: goodCommit,
      bad: badCommit,
      culprit: undefined,
      goodSummary: goodSummary.clone(),
      badSummary: badSummary.clone(),
      culpritSummary: undefined,
      regression: badCmp,
      tested,
      totalCommits: commits.length,
      rules: options.rules.clone(),
      note: "no statistically significant regression detected between good and bad commits",
    };
  }

  if (badCmp.verdict === "ambiguous") {
    const note = `measurements at bad commit '${badCommit.shortSha}' remained noisy after ${badSummary.n} runs`;
    return {
      status: "inconclusive",
      good: goodCommit,
      bad: badCommit,
      culprit: undefined,
      goodSummary: goodSummary.clone(),
      badSummary: badSummary.clone(),
      culpritSummary: undefined,
      regression: badCmp,
      tested,
      totalCommits: commits.length,
      rules: options.rules.clone(),
      note,
    };
  }

  // 3. Binary search over [lo, hi] where commits[lo] is good and commits[hi] is bad.
  let lo: usize = 0;
  let hi: usize = badIdx;
  let hiCmp = badCmp;
  let hiSummary = badSummary.clone();

  while (hi - lo > 1) {
    const mid = lo + (hi - lo) / 2;
    const midMeas = measureCommitInWorktree(
      root,
      commits[mid]!,
      options,
      goodSummary.clone(),
      measure,
    );
    const midCmp = midMeas.comparison!;
    tested.push({
      commit: commits[mid]!.clone(),
      samples: midMeas.samples,
      summary: midMeas.summary.clone(),
      verdict: midCmp.verdict,
      deltaPct: midCmp.deltaPct,
      ciLowPct: midCmp.ciLowPct,
      ciHighPct: midCmp.ciHighPct,
    });

    if (midCmp.verdict === "bad") {
      hi = mid;
      hiSummary = midMeas.summary;
      hiCmp = midCmp;
    } else if (midCmp.verdict === "good") {
      lo = mid;
    } else {
      return {
        status: "inconclusive",
        good: goodCommit,
        bad: badCommit,
        culprit: undefined,
        goodSummary: goodSummary.clone(),
        badSummary: badSummary.clone(),
        culpritSummary: undefined,
        regression: midCmp,
        tested,
        totalCommits: commits.length,
        rules: options.rules.clone(),
        note: `ambiguous measurement at commit '${commits[mid]!.shortSha}' after ${midMeas.summary.n} runs; narrowed to ${commits[lo]!.shortSha}..${commits[hi]!.shortSha}`,
      };
    }
  }

  const culprit = commits[hi]!.clone();
  return {
    status: "regressed",
    good: goodCommit,
    bad: badCommit,
    culprit: culprit.clone(),
    goodSummary: goodSummary.clone(),
    badSummary: badSummary.clone(),
    culpritSummary: hiSummary,
    regression: hiCmp,
    tested,
    totalCommits: commits.length,
    rules: options.rules.clone(),
    note: `first regressed commit: ${culprit.shortSha} ${culprit.subject}`,
  };
}

function fmtSignedPct(v: f64): string {
  return `${v >= 0.0 ? "+" : ""}${v.toFixed(2)}%`;
}

function fmtSummaryLine(
  label: string,
  shortSha: string,
  s: Ref<SampleSummary>,
): string {
  return `${label.padEnd(8)} ${shortSha}  median ${s.median.toFixed(2)} ms  mean ${s.mean.toFixed(2)} ms  stddev ${s.stddev.toFixed(2)} ms  ${s.confidencePct.toFixed(0)}% CI [${s.ciLow.toFixed(2)}, ${s.ciHigh.toFixed(2)}] ms  (n=${s.n})`;
}

export function formatBisectText(report: Ref<BisectReport>): string {
  let lines: string[] = [];
  lines.push(`bisect --bench: ${report.status}`);
  if (report.status === "regressed" && report.culprit !== undefined) {
    lines.push(
      `first bad commit: ${report.culprit!.sha} ${report.culprit!.subject}`,
    );
  } else {
    lines.push(report.note.clone());
  }
  if (report.goodSummary !== undefined)
    lines.push(fmtSummaryLine("good", report.good.shortSha, report.goodSummary!));
  if (report.culprit !== undefined && report.culpritSummary !== undefined)
    lines.push(
      fmtSummaryLine(
        "culprit",
        report.culprit!.shortSha,
        report.culpritSummary!,
      ),
    );
  if (report.badSummary !== undefined)
    lines.push(fmtSummaryLine("bad", report.bad.shortSha, report.badSummary!));
  if (report.regression !== undefined) {
    const reg: Ref<ComparisonResult> = report.regression!;
    lines.push(
      `delta:   ${fmtSignedPct(reg.deltaPct)} (${reg.confidencePct.toFixed(0)}% CI [${fmtSignedPct(reg.ciLowPct)}, ${fmtSignedPct(reg.ciHighPct)}])`,
    );
  }
  lines.push(
    `tested ${report.tested.length} of ${report.totalCommits} commits (runs=${report.rules.runs}, threshold=${report.rules.thresholdPct.toFixed(1)}%, confidence=${report.rules.confidencePct.toFixed(0)}%)`,
  );
  return lines.join("\n");
}

export function formatBisectJson(report: Ref<BisectReport>): string {
  return JSON.stringify(report);
}
