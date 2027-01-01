// Allocator comparison helpers for scripts/budget.fsh: CLI flag parsing for
// --compare-allocators / --allocator, wall-time and peak-RSS comparison between
// system and mimalloc builds, deterministic selection with regression guards,
// and formatted table and JSON output.
import { BUILD_ALLOCATORS, validateAllocatorName } from "./build_allocator.fsh";

export const ALLOCATOR_WORKLOADS = ["build", "check", "both"];

export type AllocatorBenchOptions = {
  compareAllocators: boolean;
  allocator: string | undefined;
  systemFishc: string | undefined;
  mimallocFishc: string | undefined;
  workload: string;
  json: boolean;
};

export type AllocatorSample = {
  allocator: string;
  workload: string;
  wall: f64;
  cpu: f64;
  peak: i64;
  footprint: i64;
  size: i64;
};

export type AllocatorGuard = {
  maxWallRegression: f64;
  maxPeakRegression: f64;
  minWallImprovement: f64;
  minPeakImprovement: f64;
};

export type WorkloadComparison = {
  workload: string;
  systemWall: f64;
  mimallocWall: f64;
  wallDeltaPct: f64;
  systemPeak: i64;
  mimallocPeak: i64;
  peakDeltaPct: f64;
  systemFootprint: i64;
  mimallocFootprint: i64;
  systemSize: i64;
  mimallocSize: i64;
  wallFaster: boolean;
  wallRegressed: boolean;
  peakSmaller: boolean;
  peakRegressed: boolean;
  incomplete: boolean;
  notes: string[];
};

export type AllocatorDecision = {
  chosen: string;
  reason: string;
  comparisons: WorkloadComparison[];
  incomplete: boolean;
};

export const DEFAULT_ALLOCATOR_GUARD: AllocatorGuard = {
  maxWallRegression: 0.05,
  maxPeakRegression: 0.05,
  minWallImprovement: 0.02,
  minPeakImprovement: 0.02,
};

function parseStringFlag(
  args: Ref<string[]>,
  flag: string,
): string | undefined throws Error {
  const prefix = `${flag}=`;
  let found: string | undefined = undefined;
  for (let i: usize = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === flag) {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("-"))
        throw new Error(`${flag} requires a value`);
      found = args[i + 1]!.clone();
      i++;
    } else if (arg.startsWith(prefix)) {
      const value = arg.slice(prefix.length as i64);
      if (value === "") throw new Error(`${flag} requires a value`);
      found = value;
    }
  }
  return found;
}

export function parseAllocatorBenchArgs(
  args: Ref<string[]>,
): AllocatorBenchOptions throws Error {
  const compareAllocators = args.includes("--compare-allocators");
  const rawAllocator = parseStringFlag(args, "--allocator");
  const allocator =
    rawAllocator === undefined
      ? undefined
      : validateAllocatorName(rawAllocator!, "--allocator");
  const systemFishc = parseStringFlag(args, "--system-fishc");
  const mimallocFishc = parseStringFlag(args, "--mimalloc-fishc");
  const rawWorkload = parseStringFlag(args, "--workload") ?? "both";
  if (!ALLOCATOR_WORKLOADS.includes(rawWorkload))
    throw new Error(
      `--workload takes build, check, or both, not '${rawWorkload}'`,
    );
  return {
    compareAllocators,
    allocator,
    systemFishc,
    mimallocFishc,
    workload: rawWorkload,
    json: args.includes("--json"),
  };
}

function pctChange(now: f64, base: f64): f64 {
  if (base <= 0 || now <= 0) return 0.0;
  return ((now - base) / base) * 100.0;
}

function round1(v: f64): f64 {
  const r = Math.round(v * 10.0) / 10.0;
  return r === 0 ? 0.0 : r;
}

function findSample(
  samples: Ref<AllocatorSample[]>,
  workload: string,
): AllocatorSample | undefined {
  for (const s of samples) {
    if (s.workload === workload) return s.clone();
  }
  return undefined;
}

export function compareWorkload(
  sys: AllocatorSample | undefined,
  mi: AllocatorSample | undefined,
  workload: string,
  guard: Ref<AllocatorGuard>,
): WorkloadComparison {
  let notes: string[] = [];
  if (sys === undefined) notes.push("missing system sample");
  if (mi === undefined) notes.push("missing mimalloc sample");
  const sysWall = sys === undefined ? -1.0 : sys!.wall;
  const miWall = mi === undefined ? -1.0 : mi!.wall;
  const sysPeak = sys === undefined ? (-1 as i64) : sys!.peak;
  const miPeak = mi === undefined ? (-1 as i64) : mi!.peak;
  const sysFoot = sys === undefined ? (-1 as i64) : sys!.footprint;
  const miFoot = mi === undefined ? (-1 as i64) : mi!.footprint;
  const sysSize = sys === undefined ? (-1 as i64) : sys!.size;
  const miSize = mi === undefined ? (-1 as i64) : mi!.size;

  if (sys !== undefined && sysWall <= 0) notes.push("missing system wall time");
  if (mi !== undefined && miWall <= 0) notes.push("missing mimalloc wall time");
  if (sys !== undefined && sysPeak <= 0) notes.push("missing system peak RSS");
  if (mi !== undefined && miPeak <= 0) notes.push("missing mimalloc peak RSS");

  const incomplete = notes.length > 0;
  if (incomplete) {
    return {
      workload,
      systemWall: sysWall,
      mimallocWall: miWall,
      wallDeltaPct: 0.0,
      systemPeak: sysPeak,
      mimallocPeak: miPeak,
      peakDeltaPct: 0.0,
      systemFootprint: sysFoot,
      mimallocFootprint: miFoot,
      systemSize: sysSize,
      mimallocSize: miSize,
      wallFaster: false,
      wallRegressed: false,
      peakSmaller: false,
      peakRegressed: false,
      incomplete: true,
      notes,
    };
  }

  const wallDeltaPct = round1(pctChange(miWall, sysWall));
  const peakDeltaPct = round1(pctChange(miPeak as f64, sysPeak as f64));
  const wallFaster = miWall <= sysWall * (1.0 - guard.minWallImprovement);
  const wallRegressed = miWall > sysWall * (1.0 + guard.maxWallRegression);
  const peakSmaller =
    (miPeak as f64) <= (sysPeak as f64) * (1.0 - guard.minPeakImprovement);
  const peakRegressed =
    (miPeak as f64) > (sysPeak as f64) * (1.0 + guard.maxPeakRegression);

  if (wallFaster) notes.push(`wall faster (${wallDeltaPct.toFixed(1)}%)`);
  if (wallRegressed)
    notes.push(`wall regressed (+${wallDeltaPct.toFixed(1)}%)`);
  if (peakSmaller) notes.push(`peak RSS smaller (${peakDeltaPct.toFixed(1)}%)`);
  if (peakRegressed)
    notes.push(`peak RSS regressed (+${peakDeltaPct.toFixed(1)}%)`);

  return {
    workload,
    systemWall: sysWall,
    mimallocWall: miWall,
    wallDeltaPct,
    systemPeak: sysPeak,
    mimallocPeak: miPeak,
    peakDeltaPct,
    systemFootprint: sysFoot,
    mimallocFootprint: miFoot,
    systemSize: sysSize,
    mimallocSize: miSize,
    wallFaster,
    wallRegressed,
    peakSmaller,
    peakRegressed,
    incomplete: false,
    notes,
  };
}

// Decides between `mimalloc` and `system` from paired workload measurements.
// Picks `mimalloc` if at least one workload is meaningfully faster or uses lower peak RSS
// and no workload regresses in wall time or peak RSS beyond `guard`.
// Falls back to `system` when data is missing/incomplete, a regression occurs, or
// differences are within noise.
export function decideAllocator(
  systemSamples: Ref<AllocatorSample[]>,
  mimallocSamples: Ref<AllocatorSample[]>,
  guard: Ref<AllocatorGuard>,
): AllocatorDecision {
  let workloads: string[] = [];
  for (const s of systemSamples) {
    if (!workloads.includes(s.workload)) workloads.push(s.workload.clone());
  }
  for (const m of mimallocSamples) {
    if (!workloads.includes(m.workload)) workloads.push(m.workload.clone());
  }

  let comparisons: WorkloadComparison[] = [];
  let anyIncomplete = workloads.length === 0;
  let regressions: string[] = [];
  let wins: string[] = [];

  for (const w of workloads) {
    const cmp = compareWorkload(
      findSample(systemSamples, w),
      findSample(mimallocSamples, w),
      w,
      guard,
    );
    if (cmp.incomplete) anyIncomplete = true;
    if (cmp.wallRegressed)
      regressions.push(`${w} wall (+${cmp.wallDeltaPct.toFixed(1)}%)`);
    if (cmp.peakRegressed)
      regressions.push(`${w} peak RSS (+${cmp.peakDeltaPct.toFixed(1)}%)`);
    if (cmp.wallFaster)
      wins.push(`${w} wall (${cmp.wallDeltaPct.toFixed(1)}%)`);
    if (cmp.peakSmaller)
      wins.push(`${w} peak RSS (${cmp.peakDeltaPct.toFixed(1)}%)`);
    comparisons.push(cmp);
  }

  if (anyIncomplete) {
    return {
      chosen: BUILD_ALLOCATORS[0]!,
      reason:
        workloads.length === 0
          ? "no workload measurements provided; keeping system allocator"
          : "incomplete measurements; keeping system allocator",
      comparisons,
      incomplete: true,
    };
  }

  if (regressions.length > 0) {
    return {
      chosen: BUILD_ALLOCATORS[0]!,
      reason: `mimalloc regressed beyond guard (${regressions.join(", ")}); keeping system allocator`,
      comparisons,
      incomplete: false,
    };
  }

  if (wins.length > 0) {
    return {
      chosen: BUILD_ALLOCATORS[1]!,
      reason: `mimalloc improved without regressions (${wins.join(", ")})`,
      comparisons,
      incomplete: false,
    };
  }

  return {
    chosen: BUILD_ALLOCATORS[0]!,
    reason:
      "no meaningful wall-time or peak-RSS improvement over system allocator",
    comparisons,
    incomplete: false,
  };
}

function fmtSeconds(s: f64): string {
  return s < 0 ? "?" : `${s.toFixed(2)} s`;
}

function fmtGb(bytes: i64): string {
  return bytes < 0 ? "?" : `${((bytes as f64) / 1073741824.0).toFixed(2)} GB`;
}

function fmtMb(bytes: i64): string {
  return bytes < 0 ? "?" : `${((bytes as f64) / 1048576.0).toFixed(1)} MB`;
}

function fmtSignedPct(pct: f64, valid: boolean): string {
  if (!valid) return "";
  return `${pct >= 0 ? "+" : ""}${pct.toFixed(1)}%`;
}

function fmtRow(cells: string[]): string {
  return cells
    .map((c, i) => (i === 0 ? c.padEnd(16) : c.padStart(14)))
    .join(" ");
}

export function formatAllocatorTable(decision: Ref<AllocatorDecision>): string {
  let lines: string[] = [];
  lines.push("allocator comparison (system vs mimalloc)");
  for (const c of decision.comparisons) {
    lines.push(`\n${c.workload}`);
    lines.push(fmtRow(["metric", "system", "mimalloc", "change", "status"]));
    const wallStatus = c.incomplete
      ? "incomplete"
      : c.wallRegressed
        ? "regressed !"
        : c.wallFaster
          ? "faster"
          : "neutral";
    lines.push(
      fmtRow([
        "wall",
        fmtSeconds(c.systemWall),
        fmtSeconds(c.mimallocWall),
        fmtSignedPct(c.wallDeltaPct, !c.incomplete),
        wallStatus,
      ]),
    );
    const peakStatus = c.incomplete
      ? "incomplete"
      : c.peakRegressed
        ? "regressed !"
        : c.peakSmaller
          ? "smaller"
          : "neutral";
    lines.push(
      fmtRow([
        "peak RSS",
        fmtGb(c.systemPeak),
        fmtGb(c.mimallocPeak),
        fmtSignedPct(c.peakDeltaPct, !c.incomplete),
        peakStatus,
      ]),
    );
    if (c.systemFootprint >= 0 || c.mimallocFootprint >= 0) {
      const footValid = c.systemFootprint > 0 && c.mimallocFootprint > 0;
      const footPct = footValid
        ? round1(
            pctChange(c.mimallocFootprint as f64, c.systemFootprint as f64),
          )
        : 0.0;
      lines.push(
        fmtRow([
          "footprint",
          fmtGb(c.systemFootprint),
          fmtGb(c.mimallocFootprint),
          fmtSignedPct(footPct, footValid),
          "",
        ]),
      );
    }
    if (c.systemSize >= 0 || c.mimallocSize >= 0) {
      const sizeValid = c.systemSize > 0 && c.mimallocSize > 0;
      const sizePct = sizeValid
        ? round1(pctChange(c.mimallocSize as f64, c.systemSize as f64))
        : 0.0;
      lines.push(
        fmtRow([
          "binary",
          fmtMb(c.systemSize),
          fmtMb(c.mimallocSize),
          fmtSignedPct(sizePct, sizeValid),
          "",
        ]),
      );
    }
  }
  lines.push(`\ndecision: ${decision.chosen} (${decision.reason})`);
  return lines.join("\n");
}

export function formatAllocatorJson(decision: Ref<AllocatorDecision>): string {
  const rows = decision.comparisons.map((c) => {
    const notesJson = c.notes.map((n) => JSON.stringify(n)).join(", ");
    return [
      "    {",
      `      "workload": ${JSON.stringify(c.workload)},`,
      `      "system": { "wall": ${c.systemWall}, "peak": ${c.systemPeak}, "footprint": ${c.systemFootprint}, "size": ${c.systemSize} },`,
      `      "mimalloc": { "wall": ${c.mimallocWall}, "peak": ${c.mimallocPeak}, "footprint": ${c.mimallocFootprint}, "size": ${c.mimallocSize} },`,
      `      "wallDeltaPct": ${c.wallDeltaPct},`,
      `      "peakDeltaPct": ${c.peakDeltaPct},`,
      `      "wallFaster": ${c.wallFaster ? "true" : "false"},`,
      `      "wallRegressed": ${c.wallRegressed ? "true" : "false"},`,
      `      "peakSmaller": ${c.peakSmaller ? "true" : "false"},`,
      `      "peakRegressed": ${c.peakRegressed ? "true" : "false"},`,
      `      "incomplete": ${c.incomplete ? "true" : "false"},`,
      `      "notes": [${notesJson}]`,
      "    }",
    ].join("\n");
  });
  return [
    "{",
    `  "chosen": ${JSON.stringify(decision.chosen)},`,
    `  "reason": ${JSON.stringify(decision.reason)},`,
    `  "incomplete": ${decision.incomplete ? "true" : "false"},`,
    `  "comparisons": [`,
    rows.join(",\n"),
    "  ]",
    "}",
    "",
  ].join("\n");
}
