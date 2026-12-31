// Suite budget configuration, comparison, reporting, and per-OS baseline updates for
// `scripts/budget.fsh -- --suites`. Measures the golden programs and unit suite against
// per-OS targets and baselines in benchmarks/budget.json; intended to be run before a release
// rather than gating each work item.
import { formatLoopBlock, type LoopBudget } from "./budget-loop.fsh";
import { timeFlag } from "./measure.fsh";

export type Noise = {
  time: f64;
  seconds: f64;
  memory: f64;
  bytes: i64;
  size: f64;
};

export type SuiteTarget = {
  wall: f64[];
  peak: i64[];
};

export type SuiteBaseline = {
  wall: f64;
  peak: i64;
};

export type SuiteSpec = {
  target: SuiteTarget;
  baseline?: SuiteBaseline;
};

export type OsSuites = {
  golden?: SuiteSpec;
  unit?: SuiteSpec;
};

export type SuitesBudget = {
  darwin?: OsSuites;
  linux?: OsSuites;
};

export type BudgetConfig = {
  wall: f64[];
  peak: i64[];
  noise: Noise;
  loop?: LoopBudget;
  suites?: SuitesBudget;
};

export type SuiteMeasurement = {
  suite: string;
  wall: f64;
  cpu: f64;
  peak: i64;
  footprint: i64;
};

export type SuiteVerdict = {
  suite: string;
  wallTarget: string;
  peakTarget: string;
  wallRegressed: boolean;
  peakRegressed: boolean;
  regressions: string[];
  baselineMissing: boolean;
  osMissing: boolean;
};

export type BudgetCliOptions = {
  suites: boolean;
  update: boolean;
  record: boolean;
  renderOnly: boolean;
  fishc?: string;
  build?: string;
  suite?: string;
  history?: string;
  out?: string;
  machine?: string;
};

export const SUITE_KINDS = ["golden", "unit"];

function flagValue(args: Ref<string[]>, flag: string): string | undefined {
  for (let i: usize = 0; i + 1 < args.length; i++)
    if (args[i]! === flag) return args[i + 1]!.clone();
  return undefined;
}

export function parseBudgetArgs(args: Ref<string[]>): BudgetCliOptions {
  const suites = args.includes("--suites");
  const record = args.includes("--record");
  const update = args.includes("--update") || (suites && record);
  return {
    suites,
    update,
    record,
    renderOnly: args.includes("--render-only"),
    fishc: flagValue(args, "--fishc"),
    build: flagValue(args, "--build"),
    suite: flagValue(args, "--suite"),
    history: flagValue(args, "--history"),
    out: flagValue(args, "--out"),
    machine: flagValue(args, "--machine"),
  };
}

export function parseBudgetConfig(raw: string): BudgetConfig throws JsonError {
  return JSON.parse<BudgetConfig>(raw);
}

export function osSuitesFor(
  budget: Ref<BudgetConfig>,
  os: string,
): OsSuites | undefined {
  if (budget.suites === undefined) return undefined;
  if (os === "darwin")
    return budget.suites!.darwin === undefined
      ? undefined
      : budget.suites!.darwin!.clone();
  if (os === "linux")
    return budget.suites!.linux === undefined
      ? undefined
      : budget.suites!.linux!.clone();
  return undefined;
}

export function suiteSpecFor(
  osSuites: OsSuites | undefined,
  suite: string,
): SuiteSpec | undefined {
  if (osSuites === undefined) return undefined;
  if (suite === "golden")
    return osSuites!.golden === undefined
      ? undefined
      : osSuites!.golden!.clone();
  if (suite === "unit")
    return osSuites!.unit === undefined ? undefined : osSuites!.unit!.clone();
  return undefined;
}

export function slowerThan(now: f64, was: f64, n: Ref<Noise>): boolean {
  return now > was * (1 + n.time) && now > was + n.seconds;
}

export function biggerThan(now: i64, was: i64, n: Ref<Noise>): boolean {
  return (now as f64) > (was as f64) * (1.0 + n.memory) && now > was + n.bytes;
}

export function formatGb(n: i64): string {
  return n < 0 ? "?" : `${((n as f64) / 1073741824).toFixed(2)} GB`;
}

export function formatDelta(now: f64, was: f64): string {
  if (was <= 0 || now < 0) return "";
  const pct = ((now - was) / was) * 100;
  return `${pct >= 0 ? "+" : ""}${pct.toFixed(1)}%`;
}

function formatRow(cells: string[]): string {
  return cells
    .map((c, i) => (i === 0 ? c.padEnd(16) : c.padStart(14)))
    .join(" ");
}

export function evaluateSuite(
  m: Ref<SuiteMeasurement>,
  budget: Ref<BudgetConfig>,
  os: string,
): SuiteVerdict {
  const osSuites = osSuitesFor(budget, os);
  if (osSuites === undefined) {
    return {
      suite: m.suite.clone(),
      wallTarget: "no target",
      peakTarget: "no target",
      wallRegressed: false,
      peakRegressed: false,
      regressions: [],
      baselineMissing: true,
      osMissing: true,
    };
  }
  const spec = suiteSpecFor(osSuites, m.suite);
  if (spec === undefined) {
    return {
      suite: m.suite.clone(),
      wallTarget: "no target",
      peakTarget: "no target",
      wallRegressed: false,
      peakRegressed: false,
      regressions: [],
      baselineMissing: true,
      osMissing: false,
    };
  }
  const target: Ref<SuiteTarget> = spec!.target;
  const wallTarget =
    target.wall.length >= 2
      ? m.wall > target.wall[1]!
        ? `missed, target ${target.wall[0]!}-${target.wall[1]!} s`
        : "met"
      : "no target";
  const peakTarget =
    target.peak.length >= 2
      ? m.peak > target.peak[1]!
        ? `missed, target ${formatGb(target.peak[0]!)}-${formatGb(target.peak[1]!)}`
        : "met"
      : "no target";

  let regressions: string[] = [];
  let wallRegressed = false;
  let peakRegressed = false;
  const baselineMissing = spec!.baseline === undefined;
  if (!baselineMissing) {
    const base: Ref<SuiteBaseline> = spec!.baseline!;
    if (m.wall >= 0 && base.wall >= 0 && slowerThan(m.wall, base.wall, budget.noise)) {
      wallRegressed = true;
      regressions.push(
        `${m.suite} wall ${m.wall.toFixed(1)} s, baseline ${base.wall.toFixed(1)} s`,
      );
    }
    if (m.peak >= 0 && base.peak >= 0 && biggerThan(m.peak, base.peak, budget.noise)) {
      peakRegressed = true;
      regressions.push(
        `${m.suite} peak ${formatGb(m.peak)}, baseline ${formatGb(base.peak)}`,
      );
    }
  }
  return {
    suite: m.suite.clone(),
    wallTarget,
    peakTarget,
    wallRegressed,
    peakRegressed,
    regressions,
    baselineMissing,
    osMissing: false,
  };
}

export function formatSuiteReport(
  m: Ref<SuiteMeasurement>,
  spec: SuiteSpec | undefined,
  verdict: Ref<SuiteVerdict>,
): string {
  const baseWall =
    spec === undefined || spec!.baseline === undefined
      ? -1.0
      : spec!.baseline!.wall;
  const basePeak =
    spec === undefined || spec!.baseline === undefined
      ? (-1 as i64)
      : spec!.baseline!.peak;
  let lines: string[] = [];
  lines.push(`\n${m.suite} suite`);
  lines.push(formatRow(["metric", "now", "baseline", "change", "target"]));
  lines.push(
    formatRow([
      "wall",
      m.wall < 0 ? "?" : `${m.wall.toFixed(1)} s`,
      baseWall < 0 ? "" : `${baseWall.toFixed(1)} s`,
      `${formatDelta(m.wall, baseWall)}${verdict.wallRegressed ? " !" : ""}`,
      verdict.wallTarget.clone(),
    ]),
  );
  lines.push(
    formatRow([
      "cpu",
      m.cpu < 0 ? "?" : `${m.cpu.toFixed(1)} s`,
      "",
      "",
      "",
    ]),
  );
  lines.push(
    formatRow([
      "peak",
      formatGb(m.peak),
      basePeak < 0 ? "" : formatGb(basePeak),
      `${formatDelta(m.peak as f64, basePeak as f64)}${verdict.peakRegressed ? " !" : ""}`,
      verdict.peakTarget.clone(),
    ]),
  );
  lines.push(formatRow(["footprint", formatGb(m.footprint), "", "", ""]));
  return lines.join("\n");
}

function round2(v: f64): f64 {
  return Math.round(v * 100.0) / 100.0;
}

function defaultTarget(suite: string): SuiteTarget {
  if (suite === "golden") {
    return { wall: [60, 120], peak: [1073741824, 2147483648] };
  }
  return { wall: [900, 1800], peak: [2147483648, 4294967296] };
}

function updatedOsSuites(
  existing: OsSuites | undefined,
  measurements: Ref<SuiteMeasurement[]>,
): OsSuites {
  let golden: SuiteSpec | undefined =
    existing === undefined || existing!.golden === undefined
      ? undefined
      : existing!.golden!.clone();
  let unit: SuiteSpec | undefined =
    existing === undefined || existing!.unit === undefined
      ? undefined
      : existing!.unit!.clone();
  for (const m of measurements) {
    const nextBaseline: SuiteBaseline = {
      wall: round2(m.wall),
      peak: m.peak,
    };
    if (m.suite === "golden") {
      const target =
        golden === undefined ? defaultTarget("golden") : golden!.target.clone();
      golden = { target, baseline: nextBaseline };
    } else if (m.suite === "unit") {
      const target =
        unit === undefined ? defaultTarget("unit") : unit!.target.clone();
      unit = { target, baseline: nextBaseline };
    }
  }
  return { golden, unit };
}

export function updatedSuitesBudget(
  budget: Ref<BudgetConfig>,
  os: string,
  measurements: Ref<SuiteMeasurement[]>,
): BudgetConfig {
  const existingDarwin: OsSuites | undefined =
    budget.suites === undefined || budget.suites!.darwin === undefined
      ? undefined
      : budget.suites!.darwin!.clone();
  const existingLinux: OsSuites | undefined =
    budget.suites === undefined || budget.suites!.linux === undefined
      ? undefined
      : budget.suites!.linux!.clone();
  const nextDarwin =
    os === "darwin" ? updatedOsSuites(existingDarwin, measurements) : existingDarwin;
  const nextLinux =
    os === "linux" ? updatedOsSuites(existingLinux, measurements) : existingLinux;
  return {
    wall: budget.wall.clone(),
    peak: budget.peak.clone(),
    noise: budget.noise.clone(),
    loop: budget.loop === undefined ? undefined : budget.loop!.clone(),
    suites: { darwin: nextDarwin, linux: nextLinux },
  };
}

function formatSuiteSpecJson(name: string, spec: Ref<SuiteSpec>): string {
  const targetLine = `        "target": { "wall": [${spec.target.wall.join(", ")}], "peak": [${spec.target.peak.join(", ")}] }`;
  if (spec.baseline === undefined) {
    return `      ${JSON.stringify(name)}: {\n${targetLine}\n      }`;
  }
  const baseLine = `        "baseline": { "wall": ${spec.baseline!.wall}, "peak": ${spec.baseline!.peak} }`;
  return `      ${JSON.stringify(name)}: {\n${targetLine},\n${baseLine}\n      }`;
}

function formatOsSuitesJson(os: string, osSuites: Ref<OsSuites>): string {
  let parts: string[] = [];
  if (osSuites.golden !== undefined)
    parts.push(formatSuiteSpecJson("golden", osSuites.golden!));
  if (osSuites.unit !== undefined)
    parts.push(formatSuiteSpecJson("unit", osSuites.unit!));
  return `    ${JSON.stringify(os)}: {\n${parts.join(",\n")}\n    }`;
}

export function serializeBudgetConfig(budget: Ref<BudgetConfig>): string {
  const n: Ref<Noise> = budget.noise;
  const noiseJson = `{ "time": ${n.time}, "seconds": ${n.seconds}, "memory": ${n.memory}, "bytes": ${n.bytes}, "size": ${n.size} }`;
  let fields: string[] = [
    `  "wall": [${budget.wall.join(", ")}]`,
    `  "peak": [${budget.peak.join(", ")}]`,
    `  "noise": ${noiseJson}`,
  ];
  if (budget.loop !== undefined) {
    fields.push(formatLoopBlock(budget.loop!));
  }
  if (budget.suites !== undefined) {
    let osParts: string[] = [];
    if (budget.suites!.darwin !== undefined)
      osParts.push(formatOsSuitesJson("darwin", budget.suites!.darwin!));
    if (budget.suites!.linux !== undefined)
      osParts.push(formatOsSuitesJson("linux", budget.suites!.linux!));
    if (osParts.length > 0) {
      fields.push(`  "suites": {\n${osParts.join(",\n")}\n  }`);
    }
  }
  return `{\n${fields.join(",\n")}\n}\n`;
}

// Shell command run under `sh -c <cmd> <fishc> <stderrLog> <stdoutLog>` to measure a suite.
export function suiteShellCommand(suite: string, platform: string): string {
  const flag = timeFlag(platform);
  if (suite === "golden") {
    return `/usr/bin/time ${flag} "$0" run tests/run.fsh -- --fishc "$0" --no-cache 2> "$1" > "$2"`;
  }
  return `FISHC="$0" /usr/bin/time ${flag} "$0" test --release 2> "$1" > "$2"`;
}
