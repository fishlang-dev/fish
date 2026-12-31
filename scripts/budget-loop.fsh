// Edit-loop budget helpers: CLI parsing, fixed one-file edit apply/restore,
// benchmarks/budget.json loop schema, and target/baseline comparison.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { type Phase } from "./budget-history.fsh";

export type Noise = {
  time: f64;
  seconds: f64;
  memory: f64;
  bytes: i64;
  size: f64;
};

export type LoopTarget = {
  wall: f64[];
  peak: i64[];
};

export type LoopBaseline = {
  wall: f64;
  cpu: f64;
  peak: i64;
  footprint: i64;
};

export type LoopMetricBudget = {
  target: LoopTarget;
  baseline: LoopBaseline;
};

export type LoopBudget = {
  machine: string;
  commit: string;
  recorded: string;
  noise: Noise;
  rebuild: LoopMetricBudget;
  check: LoopMetricBudget;
};

export type Budget = {
  wall: f64[];
  peak: i64[];
  noise: Noise;
  loop: LoopBudget;
};

export type LoopRun = {
  name: string;
  wall: f64;
  cpu: f64;
  peak: i64;
  footprint: i64;
  phases: Phase[];
};

export type FixedEdit = {
  file: string;
  find: string;
  replace: string;
};

export type BudgetOptions = {
  loop: boolean;
  update: boolean;
  record: boolean;
  json: boolean;
  renderOnly: boolean;
  fishc: string | undefined;
  build: string | undefined;
  history: string | undefined;
  out: string | undefined;
  machine: string | undefined;
};

export type LoopComparison = {
  name: string;
  wallTarget: string;
  peakTarget: string;
  worse: string[];
  lines: string[];
};

// Fixed one-file edit applied during `--loop` to time a warm incremental rebuild of `src`.
// Targets a small leaf module imported directly by `src/main.fsh` and inserts a dead-branch
// statement in `zipped` so parsing, checking, codegen, and linking re-run without changing
// runtime behavior.
export const LOOP_EDIT: FixedEdit = {
  file: "src/serverless.fsh",
  find: "  put(out, 0, 2);\n  return out;\n}",
  replace:
    "  put(out, 0, 2);\n  const budgetLoopProbe: u32 = 0;\n  if (budgetLoopProbe === 1) put(out, 0, 1);\n  return out;\n}",
};

function optionValue(args: Ref<string[]>, flag: string): string | undefined {
  for (let i: usize = 0; i + 1 < args.length; i++)
    if (args[i]! === flag) return args[i + 1]!.clone();
  return undefined;
}

export function parseBudgetArgs(args: Ref<string[]>): BudgetOptions {
  return {
    loop: args.includes("--loop"),
    update: args.includes("--update"),
    record: args.includes("--record"),
    json: args.includes("--json"),
    renderOnly: args.includes("--render-only"),
    fishc: optionValue(args, "--fishc"),
    build: optionValue(args, "--build"),
    history: optionValue(args, "--history"),
    out: optionValue(args, "--out"),
    machine: optionValue(args, "--machine"),
  };
}

// Applies `edit` to `content`, requiring `edit.find` to occur exactly once.
export function applyFixedEdit(
  content: string,
  edit: Ref<FixedEdit>,
): string throws Error {
  const first = content.indexOf(edit.find);
  if (first < 0)
    throw new Error(`fixed edit target not found in ${edit.file}`);
  const second = content.indexOf(edit.find, first + 1);
  if (second >= 0)
    throw new Error(`fixed edit target matched more than once in ${edit.file}`);
  return (
    content.slice(0, first) +
    edit.replace +
    content.slice(first + (edit.find.length as i64))
  );
}

// Applies `edit` to the file under `root` and returns the exact original file contents
// so the caller can restore it in a `finally` block.
export function applyEditToFile(
  root: string,
  edit: Ref<FixedEdit>,
): string throws IoError | Error {
  const target = join(root, edit.file);
  const original = readFileSync(target, "utf8");
  const edited = applyFixedEdit(original, edit);
  writeFileSync(target, edited);
  return original;
}

export function restoreEditToFile(
  root: string,
  edit: Ref<FixedEdit>,
  original: string,
): void throws IoError {
  writeFileSync(join(root, edit.file), original);
}

export function slowerThan(now: f64, was: f64, n: Ref<Noise>): boolean {
  return now > was * (1 + n.time) && now > was + n.seconds;
}

export function biggerThan(now: i64, was: i64, n: Ref<Noise>): boolean {
  return (now as f64) > (was as f64) * (1.0 + n.memory) && now > was + n.bytes;
}

function fmtGb(n: i64): string {
  return n < 0 ? "?" : `${((n as f64) / 1073741824).toFixed(2)} GB`;
}

function fmtMb(n: i64): string {
  return n < 0 ? "?" : `${((n as f64) / 1048576).toFixed(1)} MB`;
}

function fmtDelta(now: f64, was: f64): string {
  if (was <= 0) return "";
  const pct = ((now - was) / was) * 100;
  return `${pct >= 0 ? "+" : ""}${pct.toFixed(1)}%`;
}

function fmtRow(cells: string[]): string {
  return cells
    .map((c, i) => (i === 0 ? c.padEnd(16) : c.padStart(14)))
    .join(" ");
}

export function compareLoopMetric(
  run: Ref<LoopRun>,
  spec: Ref<LoopMetricBudget>,
  noise: Ref<Noise>,
  useBaseline: boolean,
): LoopComparison {
  let lines: string[] = [];
  let worse: string[] = [];
  lines.push(`\n${run.name}`);
  if (run.phases.length > 0) {
    lines.push(fmtRow(["stage", "wall", "cpu", "fishc peak", "clang peak"]));
    for (const p of run.phases) {
      lines.push(
        fmtRow([
          p.stage,
          `${(p.ms / 1000).toFixed(2)} s`,
          `${(p.cpu / 1000).toFixed(2)} s`,
          fmtMb(p.peak),
          fmtMb(p.children),
        ]),
      );
    }
  }
  const wallTarget =
    run.wall > spec.target.wall[1]!
      ? `missed, target ${spec.target.wall[0]!}-${spec.target.wall[1]!} s`
      : "met";
  const peakTarget =
    run.peak > spec.target.peak[1]!
      ? `missed, target ${fmtGb(spec.target.peak[0]!)}-${fmtGb(spec.target.peak[1]!)}`
      : "met";
  lines.push(fmtRow(["total", "now", "baseline", "change", "target"]));

  const baseWall = useBaseline ? spec.baseline.wall : -1;
  const baseCpu = useBaseline ? spec.baseline.cpu : -1;
  const basePeak = useBaseline ? spec.baseline.peak : -1;
  const baseFoot = useBaseline ? spec.baseline.footprint : -1;

  const timings: [string, f64, f64, string][] = [
    ["wall", run.wall, baseWall, wallTarget],
    ["cpu", run.cpu, baseCpu, ""],
  ];
  for (const [metric, now, was, target] of timings) {
    const shown = `${now.toFixed(2)} s`;
    const bad = was >= 0 && slowerThan(now, was, noise);
    if (bad)
      worse.push(
        `${run.name} ${metric} ${shown}, baseline ${was.toFixed(2)} s`,
      );
    lines.push(
      fmtRow([
        metric,
        shown,
        was < 0 ? "" : `${was.toFixed(2)} s`,
        `${fmtDelta(now, was)}${bad ? " !" : ""}`,
        target,
      ]),
    );
  }

  const mems: [string, i64, i64, string][] = [
    ["peak", run.peak, basePeak, peakTarget],
    ["footprint", run.footprint, baseFoot, ""],
  ];
  for (const [metric, now, was, target] of mems) {
    const bad = was >= 0 && now >= 0 && biggerThan(now, was, noise);
    if (bad)
      worse.push(`${run.name} ${metric} ${fmtGb(now)}, baseline ${fmtGb(was)}`);
    lines.push(
      fmtRow([
        metric,
        fmtGb(now),
        was < 0 ? "" : fmtGb(was),
        `${was < 0 || now < 0 ? "" : fmtDelta(now as f64, was as f64)}${bad ? " !" : ""}`,
        target,
      ]),
    );
  }

  return {
    name: run.name.clone(),
    wallTarget,
    peakTarget,
    worse,
    lines,
  };
}

export function updatedLoopBudget(
  budget: Ref<Budget>,
  rebuild: Ref<LoopRun>,
  check: Ref<LoopRun>,
  machine: string,
  commit: string,
  recorded: string,
): Budget {
  return {
    wall: budget.wall.clone(),
    peak: budget.peak.clone(),
    noise: budget.noise.clone(),
    loop: {
      machine,
      commit,
      recorded,
      noise: budget.loop.noise.clone(),
      rebuild: {
        target: budget.loop.rebuild.target.clone(),
        baseline: {
          wall: rebuild.wall,
          cpu: rebuild.cpu,
          peak: rebuild.peak,
          footprint: rebuild.footprint,
        },
      },
      check: {
        target: budget.loop.check.target.clone(),
        baseline: {
          wall: check.wall,
          cpu: check.cpu,
          peak: check.peak,
          footprint: check.footprint,
        },
      },
    },
  };
}

function fmtNoise(n: Ref<Noise>): string {
  return `{ "time": ${n.time}, "seconds": ${n.seconds}, "memory": ${n.memory}, "bytes": ${n.bytes}, "size": ${n.size} }`;
}

function fmtTarget(t: Ref<LoopTarget>): string {
  return `{ "wall": [${t.wall[0]!}, ${t.wall[1]!}], "peak": [${t.peak[0]!}, ${t.peak[1]!}] }`;
}

function fmtBaseline(b: Ref<LoopBaseline>): string {
  return `{ "wall": ${b.wall}, "cpu": ${b.cpu}, "peak": ${b.peak}, "footprint": ${b.footprint} }`;
}

export function formatLoopBlock(loop: Ref<LoopBudget>): string {
  return [
    `  "loop": {`,
    `    "machine": ${JSON.stringify(loop.machine)},`,
    `    "commit": ${JSON.stringify(loop.commit)},`,
    `    "recorded": ${JSON.stringify(loop.recorded)},`,
    `    "noise": ${fmtNoise(loop.noise)},`,
    `    "rebuild": {`,
    `      "target": ${fmtTarget(loop.rebuild.target)},`,
    `      "baseline": ${fmtBaseline(loop.rebuild.baseline)}`,
    `    },`,
    `    "check": {`,
    `      "target": ${fmtTarget(loop.check.target)},`,
    `      "baseline": ${fmtBaseline(loop.check.baseline)}`,
    `    }`,
    `  }`,
  ].join("\n");
}

export function formatBudgetJson(b: Ref<Budget>): string {
  return [
    "{",
    `  "wall": [${b.wall[0]!}, ${b.wall[1]!}],`,
    `  "peak": [${b.peak[0]!}, ${b.peak[1]!}],`,
    `  "noise": ${fmtNoise(b.noise)},`,
    formatLoopBlock(b.loop),
    "}",
    "",
  ].join("\n");
}

export function formatLoopJson(
  rebuild: Ref<LoopRun>,
  check: Ref<LoopRun>,
  rebuildCmp: Ref<LoopComparison>,
  checkCmp: Ref<LoopComparison>,
): string {
  const one = (run: Ref<LoopRun>, cmp: Ref<LoopComparison>): string =>
    JSON.stringify({
      name: run.name.clone(),
      wall: run.wall,
      cpu: run.cpu,
      peak: run.peak,
      footprint: run.footprint,
      wallTarget: cmp.wallTarget.clone(),
      peakTarget: cmp.peakTarget.clone(),
      worse: cmp.worse.clone(),
    });
  return `{\n  "rebuild": ${one(rebuild, rebuildCmp)},\n  "check": ${one(check, checkCmp)}\n}\n`;
}
