// The self-build budget: a fishc builds src cold, as a dev build and as the -O2 release build, each
// under /usr/bin/time (macOS's -l, or GNU's -v on Linux) with --timings and FISH_USAGE=1 in an empty FISH_CACHE_DIR
// holding only a copy of stage 0. Prints each stage's wall and CPU time and the peaks of fishc and
// clang as it ended, then each build's wall time, CPU time, peak resident (fishc or any clang),
// fishc's peak footprint (macOS only) and the binary's size, against the targets in
// benchmarks/budget.json and this OS's baseline in benchmarks/budget-baseline.json, which keeps one
// per OS since each reads its peak its own way. A target missed is reported; the exit code is 1
// only when a build's totals are worse than the baseline by more than budget.json's noise. A
// stage's own numbers are marked, not gated, since an item may move work from one stage to
// another. `--record` writes this run as the baseline, appends it to this machine's history under
// benchmarks/budget-history/ (or `--history <dir>`), and writes the static HTML report to
// build/budget/index.html (or `--out <dir>`). `--render-only` regenerates the HTML report from the
// recorded history without building. The baseline is one machine's: a run on another says so and
// compares nothing. A fishc that takes --timings-json also gives the files each build's time went
// to, the costliest printed after its table and not gated, since an item may move work from one
// file to another.
//
// With `--suites`, measures the golden programs (`tests/run.fsh --no-cache`) and the unit suite
// (`tests/unit`, `--release`) under /usr/bin/time against the per-OS targets and baselines under
// `suites` in benchmarks/budget.json. This is run before a release rather than gating each item.
// `--update` writes the measured suite baselines for the current OS back into
// benchmarks/budget.json without modifying other OS entries.
//   fishc run scripts/budget.fsh -- [--fishc <path>] [--build dev|release] [--record]
//     [--history <dir>] [--out <dir>] [--machine <name>] [--render-only]
//   fishc run scripts/budget.fsh -- --loop [--fishc <path>] [--update | --record]
//     [--json] [--machine <name>]
//   fishc run scripts/budget.fsh -- --suites [--fishc <path>] [--suite golden|unit] [--update]
//   fishc run scripts/budget.fsh -- --compare-allocators [--system-fishc <path>]
//     [--mimalloc-fishc <path>] [--workload build|check|both] [--build dev|release] [--json]
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { availableParallelism, tmpdir } from "std:os";
import { join, resolve } from "std:path";
import {
  DEFAULT_ALLOCATOR_GUARD,
  decideAllocator,
  formatAllocatorJson,
  formatAllocatorTable,
  parseAllocatorBenchArgs,
  type AllocatorBenchOptions,
  type AllocatorSample,
} from "./allocator_bench.fsh";
import {
  appendHistory,
  readAllHistories,
  renderPage,
  type Build,
  type HistoryEntry,
  type Phase,
} from "./budget-history.fsh";
import {
  applyEditToFile,
  biggerThan,
  compareLoopMetric,
  formatLoopJson,
  LOOP_EDIT,
  parseBudgetArgs as parseLoopArgs,
  restoreEditToFile,
  slowerThan,
  updatedLoopBudget,
  type Budget,
  type BudgetOptions,
  type LoopRun,
  type Noise,
} from "./budget-loop.fsh";
import {
  SUITE_KINDS,
  evaluateSuite,
  formatSuiteReport,
  osSuitesFor,
  parseBudgetArgs as parseSuitesArgs,
  parseBudgetConfig,
  serializeBudgetConfig,
  suiteShellCommand,
  suiteSpecFor,
  updatedSuitesBudget,
  type BudgetConfig,
  type SuiteMeasurement,
} from "./budget-suites.fsh";
import { measuredBy, timeFlag } from "./measure.fsh";
import { cacheDir, hostKey } from "./stage0.fsh";

type FileRow = {
  file: string;
  parse: f64;
  check: f64;
  codegen: f64;
  instances: i64;
};
type Timed = { files: FileRow[] };
type Baseline = {
  os: string;
  machine: string;
  commit: string;
  recorded: string;
  builds: Build[];
};
type Baselines = { baselines: Baseline[] };

const KINDS = ["dev", "release"];

function fail(message: string): never {
  console.error(`budget: ${message}`);
  return process.exit(2);
}

function output(cmd: string, args: string[], cwd: string): string {
  const r = spawnSync(cmd, args, { cwd });
  return r.status === 0 ? new TextDecoder().decode(r.stdout).trim() : "";
}

function machine(): string {
  const cpu =
    process.platform === "linux"
      ? output(
          "sh",
          [
            "-c",
            "sed -n 's/^model name[[:space:]]*: //p' /proc/cpuinfo | head -n 1",
          ],
          ".",
        )
      : output("sysctl", ["-n", "machdep.cpu.brand_string"], ".");
  return `${hostKey()}, ${cpu}, ${availableParallelism()} cores`;
}

// Each `--timings` line's stage and ms, joined with FISH_USAGE's line for the same stage.
function phasesOf(err: string): Phase[] {
  const usage =
    /^(\w+) +(\d+\.\d) ms +([\d.]+|\?)(?: MiB)? +([\d.]+|\?)(?: MiB)?$/;
  let phases: Phase[] = [];
  for (const line of err.split("\n")) {
    const t = /^(\w+) +(\d+\.\d) ms/.exec(line);
    if (t !== null && t![1] !== "total" && !usage.test(line))
      phases.push({
        stage: t![1],
        ms: parseFloat(t![2])!,
        cpu: 0,
        peak: -1,
        children: -1,
      });
  }
  const mib = (s: string) =>
    s === "?" ? -1 : (Math.round(parseFloat(s)! * 1048576) as i64);
  for (const line of err.split("\n")) {
    const u = usage.exec(line);
    if (u === null) continue;
    for (let i: usize = 0; i < phases.length; i++) {
      if (phases[i]!.stage !== u![1]) continue;
      phases[i]!.cpu = parseFloat(u![2])!;
      phases[i]!.peak = mib(u![3]);
      phases[i]!.children = mib(u![4]);
    }
  }
  return phases;
}

// Whether `fishc` takes --timings-json, which a fishc built before it doesn't know.
function writesJson(fishc: string): boolean {
  const r = spawnSync(
    fishc,
    ["check", "none.fsh", "--timings-json", "none.json"],
    { cwd: tmpdir() },
  );
  return !new TextDecoder().decode(r.stderr).includes("--timings-json");
}

// The costliest `shown` files of a build's --timings-json.
function costliest(
  json: string,
  shown: usize,
): void throws IoError | JsonError {
  const files = JSON.parse<Timed>(readFileSync(json, "utf8")).files;
  const s = (ms: f64) => `${(ms / 1000).toFixed(1)} s`;
  console.log(row(["file", "parse", "check", "codegen", "instances"]));
  for (let i: usize = 0; i < files.length && i < shown; i++) {
    const f: Ref<FileRow> = files[i]!;
    console.log(
      row([f.file, s(f.parse), s(f.check), s(f.codegen), `${f.instances}`]),
    );
  }
}

// One cold build of `src` by `fishc`, measured, its costliest files printed when `json`.
function measured(
  fishc: string,
  src: string,
  kind: string,
  json: boolean,
  quiet: boolean = false,
): Build throws IoError | JsonError {
  const cache = mkdtempSync(join(tmpdir(), "fish-budget-"));
  try {
    if (
      spawnSync("cp", ["-R", join(cacheDir(), "stage0"), join(cache, "stage0")])
        .status !== 0
    )
      fail(`can't copy stage 0 from ${cacheDir()}`);
    const log = join(cache, "stderr.txt");
    const out = join(cache, "fishc");
    const release = kind === "release" ? "--release" : "";
    if (!quiet) console.log(`building src cold, ${kind}, with ${fishc}`);
    const started = performance.now();
    const timings = join(cache, "timings.json");
    const asJson = json ? `--timings-json "${timings}"` : "";
    const r = spawnSync(
      "sh",
      [
        "-c",
        `FISH_CACHE_DIR="$2" FISH_USAGE=1 /usr/bin/time ${timeFlag(process.platform)} "$0" build main.fsh ${release} --timings ${asJson} -o "$3" 2> "$1" > /dev/null`,
        fishc,
        log,
        cache,
        out,
      ],
      { cwd: src },
    );
    const err = readFileSync(log, "utf8");
    if (r.status !== 0)
      fail(
        `the ${kind} build exited with ${r.status ?? -1}:\n${err.slice(-4000)}`,
      );
    if (!quiet)
      console.log(
        `  done in ${Math.round((performance.now() - started) / 1000)}s`,
      );
    if (json) costliest(timings, 10);
    const m = measuredBy(process.platform, err);
    return {
      kind,
      wall: m.wall,
      cpu: m.cpu,
      peak: m.peak,
      footprint: m.footprint,
      size: statSync(out).size as i64,
      phases: phasesOf(err),
    };
  } finally {
    rmSync(cache, { recursive: true, force: true });
  }
}

function gb(n: i64): string {
  return n < 0 ? "?" : `${((n as f64) / 1073741824).toFixed(2)} GB`;
}

function mb(n: i64): string {
  return n < 0 ? "?" : `${((n as f64) / 1048576).toFixed(1)} MB`;
}

// `now` against `was`, signed, as a percentage of `was`.
function delta(now: f64, was: f64): string {
  if (was <= 0) return "";
  const pct = ((now - was) / was) * 100;
  return `${pct >= 0 ? "+" : ""}${pct.toFixed(1)}%`;
}

function slower(now: f64, was: f64, n: Ref<Noise>): boolean {
  return slowerThan(now, was, n);
}

function bigger(now: i64, was: i64, n: Ref<Noise>): boolean {
  return biggerThan(now, was, n);
}

function row(cells: string[]): string {
  return cells
    .map((c, i) => (i === 0 ? c.padEnd(16) : c.padStart(14)))
    .join(" ");
}

// Prints `b` against `base`, giving the regressions beyond noise.
function compared(
  b: Ref<Build>,
  base: Build | undefined,
  budget: Ref<Budget>,
): string[] {
  const n: Ref<Noise> = budget.noise;
  let worse: string[] = [];
  console.log(`\n${b.kind} build`);
  console.log(
    row([
      "stage",
      "wall",
      "cpu",
      "fishc peak",
      "clang peak",
      "baseline wall",
      "change",
    ]),
  );
  for (const p of b.phases) {
    let was: Phase | undefined = undefined;
    if (base !== undefined)
      for (const q of base!.phases) if (q.stage === p.stage) was = q.clone();
    const change = was === undefined ? "" : delta(p.ms, was!.ms);
    const mark =
      was !== undefined && slower(p.ms / 1000, was!.ms / 1000, n) ? " !" : "";
    console.log(
      row([
        p.stage,
        `${(p.ms / 1000).toFixed(1)} s`,
        `${(p.cpu / 1000).toFixed(1)} s`,
        mb(p.peak),
        mb(p.children),
        was === undefined ? "" : `${(was!.ms / 1000).toFixed(1)} s`,
        `${change}${mark}`,
      ]),
    );
  }
  const missWall =
    b.wall > budget.wall[1]!
      ? `missed, target ${budget.wall[0]!}-${budget.wall[1]!} s`
      : "met";
  const missPeak =
    b.peak > budget.peak[1]!
      ? `missed, target ${gb(budget.peak[0]!)}-${gb(budget.peak[1]!)}`
      : "met";
  console.log(row(["total", "now", "baseline", "change", "target"]));
  const totals: [string, f64, f64, string, string][] = [
    [
      "wall",
      b.wall,
      base === undefined ? -1 : base!.wall,
      `${b.wall.toFixed(1)} s`,
      missWall,
    ],
    [
      "cpu",
      b.cpu,
      base === undefined ? -1 : base!.cpu,
      `${b.cpu.toFixed(1)} s`,
      "",
    ],
  ];
  for (const [name, now, was, shown, target] of totals) {
    const bad = was >= 0 && slower(now, was, n);
    if (bad)
      worse.push(`${b.kind} ${name} ${shown}, baseline ${was.toFixed(1)} s`);
    console.log(
      row([
        name,
        shown,
        was < 0 ? "" : `${was.toFixed(1)} s`,
        `${delta(now, was)}${bad ? " !" : ""}`,
        target,
      ]),
    );
  }
  const sizes: [string, i64, i64, string][] = [
    ["peak", b.peak, base === undefined ? -1 : base!.peak, missPeak],
    ["footprint", b.footprint, base === undefined ? -1 : base!.footprint, ""],
  ];
  for (const [name, now, was, target] of sizes) {
    const bad = was >= 0 && bigger(now, was, n);
    if (bad) worse.push(`${b.kind} ${name} ${gb(now)}, baseline ${gb(was)}`);
    console.log(
      row([
        name,
        gb(now),
        was < 0 ? "" : gb(was),
        `${delta(now as f64, was as f64)}${bad ? " !" : ""}`,
        target,
      ]),
    );
  }
  const was = base === undefined ? -1 : base!.size;
  const grew = was >= 0 && (b.size as f64) > (was as f64) * (1 + n.size);
  if (grew) worse.push(`${b.kind} binary ${mb(b.size)}, baseline ${mb(was)}`);
  console.log(
    row([
      "binary",
      mb(b.size),
      was < 0 ? "" : mb(was),
      `${delta(b.size as f64, was as f64)}${grew ? " !" : ""}`,
      "",
    ]),
  );
  return worse;
}

function written(all: Ref<Baseline[]>): string {
  const one = (b: Ref<Baseline>): string => {
    const builds = b.builds
      .map((x) => `        ${JSON.stringify(x)}`)
      .join(",\n");
    return `    {\n      "os": ${JSON.stringify(b.os)},\n      "machine": ${JSON.stringify(b.machine)},\n      "commit": ${JSON.stringify(b.commit)},\n      "recorded": ${JSON.stringify(b.recorded)},\n      "builds": [\n${builds}\n      ]\n    }`;
  };
  return `{\n  "baselines": [\n${all.map((b) => one(b)).join(",\n")}\n  ]\n}\n`;
}

function writeReport(historyDir: string, outDir: string): void throws IoError {
  const histories = readAllHistories(historyDir);
  mkdirSync(outDir, { recursive: true });
  const htmlPath = join(outDir, "index.html");
  writeFileSync(htmlPath, renderPage(histories));
  console.log(
    `wrote the budget history page for ${histories.length} machine${histories.length === 1 ? "" : "s"} to ${htmlPath}`,
  );
}

// Measures `fishc check src/main.fsh` under /usr/bin/time with --timings and FISH_USAGE=1.
function measuredCheck(
  fishc: string,
  src: string,
  quiet: boolean,
): LoopRun throws IoError | Error {
  const tmp = mkdtempSync(join(tmpdir(), "fish-budget-check-"));
  try {
    const log = join(tmp, "stderr.txt");
    if (!quiet) console.log(`checking src/main.fsh with ${fishc}`);
    const started = performance.now();
    const r = spawnSync(
      "sh",
      [
        "-c",
        `FISH_USAGE=1 /usr/bin/time ${timeFlag(process.platform)} "$0" check main.fsh --timings 2> "$1" > /dev/null`,
        fishc,
        log,
      ],
      { cwd: src },
    );
    const err = readFileSync(log, "utf8");
    if (r.status !== 0)
      throw new Error(
        `fishc check exited with ${r.status ?? -1}:\n${err.slice(-4000)}`,
      );
    if (!quiet)
      console.log(
        `  done in ${((performance.now() - started) / 1000).toFixed(2)}s`,
      );
    const m = measuredBy(process.platform, err);
    return {
      name: "fishc check src/main.fsh",
      wall: m.wall,
      cpu: m.cpu,
      peak: m.peak,
      footprint: m.footprint,
      phases: phasesOf(err),
    };
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
}

// Measures a warm one-file rebuild of `src` by warming a fresh cache, applying LOOP_EDIT,
// timing the rebuild, and always restoring the edited file in `finally`.
function measuredWarmRebuild(
  fishc: string,
  root: string,
  src: string,
  quiet: boolean,
): LoopRun throws IoError | Error {
  const cache = mkdtempSync(join(tmpdir(), "fish-budget-loop-"));
  try {
    const stage0 = join(cacheDir(), "stage0");
    if (existsSync(stage0)) {
      if (spawnSync("cp", ["-R", stage0, join(cache, "stage0")]).status !== 0)
        throw new Error(`can't copy stage 0 from ${cacheDir()}`);
    }
    const warmLog = join(cache, "warm.txt");
    const log = join(cache, "stderr.txt");
    const out = join(cache, "fishc");
    if (!quiet) console.log(`warming build cache for src with ${fishc}`);
    const warm = spawnSync(
      "sh",
      [
        "-c",
        `FISH_CACHE_DIR="$2" "$0" build main.fsh -o "$3" 2> "$1" > /dev/null`,
        fishc,
        warmLog,
        cache,
        out,
      ],
      { cwd: src },
    );
    if (warm.status !== 0) {
      const warmErr = readFileSync(warmLog, "utf8");
      throw new Error(
        `the warm-up build exited with ${warm.status ?? -1}:\n${warmErr.slice(-4000)}`,
      );
    }
    const original = applyEditToFile(root, LOOP_EDIT);
    try {
      if (!quiet)
        console.log(
          `rebuilding src warm after fixed edit to ${LOOP_EDIT.file}`,
        );
      const started = performance.now();
      const r = spawnSync(
        "sh",
        [
          "-c",
          `FISH_CACHE_DIR="$2" FISH_USAGE=1 /usr/bin/time ${timeFlag(process.platform)} "$0" build main.fsh --timings -o "$3" 2> "$1" > /dev/null`,
          fishc,
          log,
          cache,
          out,
        ],
        { cwd: src },
      );
      const err = readFileSync(log, "utf8");
      if (r.status !== 0)
        throw new Error(
          `the warm rebuild exited with ${r.status ?? -1}:\n${err.slice(-4000)}`,
        );
      if (!quiet)
        console.log(
          `  done in ${((performance.now() - started) / 1000).toFixed(2)}s`,
        );
      const m = measuredBy(process.platform, err);
      return {
        name: "warm one-file rebuild",
        wall: m.wall,
        cpu: m.cpu,
        peak: m.peak,
        footprint: m.footprint,
        phases: phasesOf(err),
      };
    } finally {
      restoreEditToFile(root, LOOP_EDIT, original);
    }
  } finally {
    rmSync(cache, { recursive: true, force: true });
  }
}

function measureLoopRuns(
  fishc: string,
  root: string,
  src: string,
  quiet: boolean,
): [LoopRun, LoopRun] {
  try {
    const check = measuredCheck(fishc, src, quiet);
    const rebuild = measuredWarmRebuild(fishc, root, src, quiet);
    return [check, rebuild];
  } catch (e) {
    return fail(e.message);
  }
}

function runLoop(
  opts: Ref<BudgetOptions>,
  root: string,
  fishc: string,
  here: string,
): void throws IoError | Error | JsonError {
  const budgetFile = join(root, "benchmarks", "budget.json");
  const fullConfig = parseBudgetConfig(readFileSync(budgetFile, "utf8"));
  const budget = JSON.parse<Budget>(readFileSync(budgetFile, "utf8"));
  const src = join(root, "src");
  const [check, rebuild] = measureLoopRuns(fishc, root, src, opts.json);

  const recordedMachine = budget.loop.machine;
  let useBaseline = true;
  if (recordedMachine !== "" && recordedMachine !== here) {
    useBaseline = false;
    if (!opts.json)
      console.log(
        `the loop baseline is ${recordedMachine}'s and this is ${here}: nothing is compared`,
      );
  } else if (
    budget.loop.rebuild.baseline.wall < 0 &&
    budget.loop.check.baseline.wall < 0 &&
    !opts.json
  ) {
    console.log(
      "no loop baseline recorded yet: record one with --loop --update",
    );
  }

  const rebuildCmp = compareLoopMetric(
    rebuild,
    budget.loop.rebuild,
    budget.loop.noise,
    useBaseline,
  );
  const checkCmp = compareLoopMetric(
    check,
    budget.loop.check,
    budget.loop.noise,
    useBaseline,
  );

  if (opts.json) {
    console.log(formatLoopJson(rebuild, check, rebuildCmp, checkCmp));
  } else {
    for (const line of rebuildCmp.lines) console.log(line);
    for (const line of checkCmp.lines) console.log(line);
  }

  if (opts.update || opts.record) {
    const commit = output("git", ["rev-parse", "--short", "HEAD"], root);
    const recorded = new Date().toISOString();
    const nextLoop = updatedLoopBudget(
      budget,
      rebuild,
      check,
      here,
      commit,
      recorded,
    );
    const nextFull: BudgetConfig = {
      wall: nextLoop.wall,
      peak: nextLoop.peak,
      noise: nextLoop.noise,
      loop: nextLoop.loop,
      suites:
        fullConfig.suites === undefined
          ? undefined
          : fullConfig.suites!.clone(),
    };
    writeFileSync(budgetFile, serializeBudgetConfig(nextFull));
    if (!opts.json)
      console.log(`\nrecorded the loop baseline in ${budgetFile}`);
    return;
  }

  let worse: string[] = [];
  for (const w of rebuildCmp.worse) worse.push(w);
  for (const w of checkCmp.worse) worse.push(w);
  if (worse.length === 0) return;
  console.error(
    `\nbudget: worse than the loop baseline beyond noise:\n${worse.map((w) => `  ${w}`).join("\n")}`,
  );
  process.exit(1);
}

function measuredSuite(
  fishc: string,
  root: string,
  suite: string,
): SuiteMeasurement throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-budget-suite-"));
  let failMsg: string | undefined = undefined;
  let result: SuiteMeasurement = {
    suite,
    wall: -1,
    cpu: -1,
    peak: -1,
    footprint: -1,
  };
  try {
    const stderrLog = join(dir, "stderr.txt");
    const stdoutLog = join(dir, "stdout.txt");
    const cwd = suite === "unit" ? join(root, "tests", "unit") : root;
    console.log(`running ${suite} suite with ${fishc}`);
    const started = performance.now();
    const r = spawnSync(
      "sh",
      [
        "-c",
        suiteShellCommand(suite, process.platform),
        fishc,
        stderrLog,
        stdoutLog,
      ],
      { cwd },
    );
    const err = existsSync(stderrLog) ? readFileSync(stderrLog, "utf8") : "";
    if (r.status !== 0) {
      const out = existsSync(stdoutLog) ? readFileSync(stdoutLog, "utf8") : "";
      const detail = `${out}\n${err}`.slice(-4000);
      failMsg = `the ${suite} suite exited with ${r.status ?? -1}:\n${detail}`;
    } else {
      console.log(
        `  done in ${Math.round((performance.now() - started) / 1000)}s`,
      );
      const m = measuredBy(process.platform, err);
      result = {
        suite,
        wall: m.wall,
        cpu: m.cpu,
        peak: m.peak,
        footprint: m.footprint,
      };
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  if (failMsg !== undefined) fail(failMsg!);
  return result;
}

function runSuites(
  fishc: string,
  root: string,
  os: string,
  budgetFile: string,
  onlySuite: string | undefined,
  update: boolean,
): void throws IoError | JsonError {
  if (onlySuite !== undefined && !SUITE_KINDS.includes(onlySuite!))
    fail(`--suite takes golden or unit, not '${onlySuite!}'`);
  console.log(
    `measuring suites (${os}); run before a release rather than gating each item`,
  );
  const budget = parseBudgetConfig(readFileSync(budgetFile, "utf8"));
  const osSuites = osSuitesFor(budget, os);
  if (osSuites === undefined)
    console.log(
      `no ${os} suites baseline recorded yet: record one with --suites --update`,
    );
  let measurements: SuiteMeasurement[] = [];
  for (const suite of SUITE_KINDS)
    if (onlySuite === undefined || onlySuite! === suite)
      measurements.push(measuredSuite(fishc, root, suite));
  let worse: string[] = [];
  for (const m of measurements) {
    const verdict = evaluateSuite(m, budget, os);
    const spec = suiteSpecFor(osSuitesFor(budget, os), m.suite);
    console.log(formatSuiteReport(m, spec, verdict));
    for (const w of verdict.regressions) worse.push(w);
  }
  if (update) {
    const next = updatedSuitesBudget(budget, os, measurements);
    writeFileSync(budgetFile, serializeBudgetConfig(next));
    console.log(`\nupdated the ${os} suites baseline in ${budgetFile}`);
    return;
  }
  if (worse.length === 0) return;
  console.error(
    `\nbudget: suites worse than the ${os} baseline beyond noise:\n${worse.map((w) => `  ${w}`).join("\n")}`,
  );
  process.exit(1);
}

function runCompareAllocators(
  allocOpts: Ref<AllocatorBenchOptions>,
  opts: Ref<BudgetOptions>,
  root: string,
): void throws IoError | Error | JsonError {
  const systemFishc = resolve(
    allocOpts.systemFishc ?? join(root, "build", "fishc-system"),
  );
  const mimallocFishc = resolve(
    allocOpts.mimallocFishc ?? join(root, "build", "fishc-mimalloc"),
  );
  if (!existsSync(systemFishc))
    fail(
      `no system-allocator fishc at ${systemFishc}; build it with 'fishc run scripts/build.fsh -- --allocator=system -o ${systemFishc}' or pass --system-fishc <path>`,
    );
  if (!existsSync(mimallocFishc))
    fail(
      `no mimalloc fishc at ${mimallocFishc}; build it with 'fishc run scripts/build.fsh -- --allocator=mimalloc -o ${mimallocFishc}' or pass --mimalloc-fishc <path>`,
    );
  const buildKind = opts.build ?? "release";
  if (!KINDS.includes(buildKind))
    fail(`--build takes dev or release, not '${buildKind}'`);
  const src = join(root, "src");
  let systemSamples: AllocatorSample[] = [];
  let mimallocSamples: AllocatorSample[] = [];

  if (allocOpts.workload === "check" || allocOpts.workload === "both") {
    const sysCheck = measuredCheck(systemFishc, src, allocOpts.json);
    systemSamples.push({
      allocator: "system",
      workload: "check",
      wall: sysCheck.wall,
      cpu: sysCheck.cpu,
      peak: sysCheck.peak,
      footprint: sysCheck.footprint,
      size: -1,
    });
    const miCheck = measuredCheck(mimallocFishc, src, allocOpts.json);
    mimallocSamples.push({
      allocator: "mimalloc",
      workload: "check",
      wall: miCheck.wall,
      cpu: miCheck.cpu,
      peak: miCheck.peak,
      footprint: miCheck.footprint,
      size: -1,
    });
  }

  if (allocOpts.workload === "build" || allocOpts.workload === "both") {
    const sysBuild = measured(
      systemFishc,
      src,
      buildKind,
      false,
      allocOpts.json,
    );
    systemSamples.push({
      allocator: "system",
      workload: `build-${buildKind}`,
      wall: sysBuild.wall,
      cpu: sysBuild.cpu,
      peak: sysBuild.peak,
      footprint: sysBuild.footprint,
      size: sysBuild.size,
    });
    const miBuild = measured(
      mimallocFishc,
      src,
      buildKind,
      false,
      allocOpts.json,
    );
    mimallocSamples.push({
      allocator: "mimalloc",
      workload: `build-${buildKind}`,
      wall: miBuild.wall,
      cpu: miBuild.cpu,
      peak: miBuild.peak,
      footprint: miBuild.footprint,
      size: miBuild.size,
    });
  }

  const decision = decideAllocator(
    systemSamples,
    mimallocSamples,
    DEFAULT_ALLOCATOR_GUARD,
  );
  if (allocOpts.json) {
    console.log(formatAllocatorJson(decision));
  } else {
    console.log(formatAllocatorTable(decision));
  }
}

function main(): void throws IoError | Error | JsonError {
  const args = process.argv.slice(2);
  let allocOpts: AllocatorBenchOptions = {
    compareAllocators: false,
    allocator: undefined,
    systemFishc: undefined,
    mimallocFishc: undefined,
    workload: "both",
    json: false,
  };
  try {
    allocOpts = parseAllocatorBenchArgs(args);
  } catch (e) {
    fail(e.message);
  }
  const opts = parseLoopArgs(args);
  const suiteOpts = parseSuitesArgs(args);
  const root = join(import.meta.dir, "..");
  const historyDir = resolve(
    opts.history ?? join(root, "benchmarks", "budget-history"),
  );
  const outDir = resolve(opts.out ?? join(root, "build", "budget"));
  if (opts.renderOnly) {
    writeReport(historyDir, outDir);
    return;
  }
  const os = process.platform;
  if (os !== "darwin" && os !== "linux")
    fail(`the budget reads macOS's or GNU's /usr/bin/time, and this is ${os}`);
  if (os === "linux" && spawnSync("/usr/bin/time", ["-v", "true"]).status !== 0)
    fail(
      "the budget reads GNU time's -v report, and /usr/bin/time isn't GNU time; install it, as in 'sudo apt install time'",
    );
  if (allocOpts.compareAllocators) {
    runCompareAllocators(allocOpts, opts, root);
    return;
  }
  if (allocOpts.allocator !== undefined && !opts.json) {
    console.log(`allocator: ${allocOpts.allocator!}`);
  }
  const fishc = resolve(opts.fishc ?? join(root, "build", "fishc"));
  if (!existsSync(fishc))
    fail(
      `no fishc at ${fishc}; build one with 'fishc run scripts/build.fsh', or give --fishc <path>`,
    );
  const here = opts.machine ?? machine();
  const budgetFile = join(root, "benchmarks", "budget.json");
  if (opts.loop) {
    runLoop(opts, root, fishc, here);
    return;
  }
  if (suiteOpts.suites) {
    runSuites(fishc, root, os, budgetFile, suiteOpts.suite, suiteOpts.update);
    return;
  }
  const only = opts.build;
  if (only !== undefined && !KINDS.includes(only!))
    fail(`--build takes dev or release, not '${only!}'`);
  const budget = JSON.parse<Budget>(readFileSync(budgetFile, "utf8"));
  const baselineFile = join(root, "benchmarks", "budget-baseline.json");
  const all: Baseline[] = existsSync(baselineFile)
    ? JSON.parse<Baselines>(readFileSync(baselineFile, "utf8")).baselines
    : [];
  let base: Baseline | undefined = undefined;
  for (const b of all) {
    if (b.os !== os) continue;
    if (b.machine === here) base = b.clone();
    else
      console.log(
        `the ${os} baseline is ${b.machine}'s and this is ${here}: nothing is compared`,
      );
  }
  if (!all.some((b) => b.os === os))
    console.log(`no ${os} baseline recorded yet: record one with --record`);
  let builds: Build[] = [];
  const json = writesJson(fishc);
  for (const kind of KINDS)
    if (only === undefined || only! === kind)
      builds.push(measured(fishc, join(root, "src"), kind, json));
  let worse: string[] = [];
  for (const b of builds) {
    let was: Build | undefined = undefined;
    if (base !== undefined)
      for (const x of base!.builds) if (x.kind === b.kind) was = x.clone();
    for (const w of compared(b, was, budget)) worse.push(w);
  }
  if (opts.record) {
    let kept: Build[] = [];
    if (base !== undefined)
      for (const x of base!.builds)
        if (!builds.some((b) => b.kind === x.kind)) kept.push(x.clone());
    for (const b of builds) kept.push(b.clone());
    const commit = output("git", ["rev-parse", "--short", "HEAD"], root);
    const branch = output("git", ["rev-parse", "--abbrev-ref", "HEAD"], root);
    const message = output("git", ["log", "-1", "--format=%s"], root);
    const recorded = new Date().toISOString();
    let others: Baseline[] = all.filter((b) => b.os !== os);
    others.push({
      os,
      machine: here,
      commit,
      recorded,
      builds: kept,
    });
    writeFileSync(baselineFile, written(others));
    console.log(`\nrecorded the baseline in ${baselineFile}`);
    const entry: HistoryEntry = {
      recorded,
      commit: commit === "" ? "unknown" : commit,
      branch: branch === "" ? "HEAD" : branch,
      message,
      machine: here,
      os,
      builds,
    };
    const histFile = appendHistory(historyDir, entry);
    console.log(`appended run to ${histFile}`);
    writeReport(historyDir, outDir);
    return;
  }
  if (worse.length === 0) return;
  console.error(
    `\nbudget: worse than the baseline beyond noise:\n${worse.map((w) => `  ${w}`).join("\n")}`,
  );
  process.exit(1);
}
