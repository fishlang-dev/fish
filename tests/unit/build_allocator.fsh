// Standalone tests for build allocator resolution, conflict guards, and
// budget.fsh allocator comparison and decision logic.
import {
  DEFAULT_ALLOCATOR_GUARD,
  decideAllocator,
  formatAllocatorJson,
  formatAllocatorTable,
  parseAllocatorBenchArgs,
  type AllocatorSample,
} from "../../scripts/allocator_bench.fsh";
import {
  helpSupportsAllocator,
  parseAllocatorFlag,
  resolveBuildAllocator,
  resolveBuildPlan,
} from "../../scripts/build_allocator.fsh";

type ParsedDecision = {
  chosen: string;
  reason: string;
  incomplete: boolean;
  comparisons: {
    workload: string;
    wallDeltaPct: f64;
    peakDeltaPct: f64;
    wallFaster: boolean;
    wallRegressed: boolean;
    peakSmaller: boolean;
    peakRegressed: boolean;
    incomplete: boolean;
  }[];
};

function same(got: string, want: string): void {
  assert(got === want, `got '${got}', want '${want}'`);
}

function expectThrows(fn: () => void throws Error, needle: string): void {
  let caught = "";
  try {
    fn();
  } catch (e) {
    caught = e.message;
  }
  assert(
    caught !== "" && caught.includes(needle),
    `expected error containing '${needle}', got '${caught}'`,
  );
}

function sample(
  allocator: string,
  workload: string,
  wall: f64,
  peak: i64,
  footprint: i64 = -1,
  size: i64 = -1,
): AllocatorSample {
  return {
    allocator,
    workload,
    wall,
    cpu: wall,
    peak,
    footprint,
    size,
  };
}

test("parseAllocatorFlag accepts space and equals forms and rejects invalid values", () => {
  try {
    assert(parseAllocatorFlag([]) === undefined, "absent flag is undefined");
    same(parseAllocatorFlag(["--allocator", "system"]) ?? "", "system");
    same(parseAllocatorFlag(["--allocator=mimalloc"]) ?? "", "mimalloc");
    same(
      parseAllocatorFlag(["--allocator=system", "--allocator", "mimalloc"]) ??
        "",
      "mimalloc",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }

  expectThrows(() => {
    parseAllocatorFlag(["--allocator"]);
  }, "--allocator requires a value");
  expectThrows(() => {
    parseAllocatorFlag(["--allocator", "--debug"]);
  }, "--allocator requires a value");
  expectThrows(() => {
    parseAllocatorFlag(["--allocator="]);
  }, "--allocator takes system or mimalloc");
  expectThrows(() => {
    parseAllocatorFlag(["--allocator=jemalloc"]);
  }, "--allocator takes system or mimalloc, not 'jemalloc'");
  expectThrows(() => {
    parseAllocatorFlag(["--allocator", "bogus", "--allocator=system"]);
  }, "--allocator takes system or mimalloc, not 'bogus'");
});

test("resolveBuildAllocator honors CLI > FISHC_ALLOCATOR > mode-aware default", () => {
  try {
    const defRelease = resolveBuildAllocator([], undefined);
    same(defRelease.allocator, "mimalloc");
    same(defRelease.source, "default");
    assert(!defRelease.explicit, "default is not explicit");

    const defDebug = resolveBuildAllocator(["--debug"], undefined);
    same(defDebug.allocator, "system");
    same(defDebug.source, "default");
    assert(!defDebug.explicit, "debug default is not explicit");

    const defLeaks = resolveBuildAllocator(["--leaks"], undefined);
    same(defLeaks.allocator, "system");
    assert(!defLeaks.explicit, "leaks default is not explicit");

    const defSan = resolveBuildAllocator(["--sanitize", "address"], undefined);
    same(defSan.allocator, "system");
    assert(!defSan.explicit, "sanitize default is not explicit");

    const fromEnv = resolveBuildAllocator([], "system");
    same(fromEnv.allocator, "system");
    same(fromEnv.source, "env");
    assert(fromEnv.explicit, "env override is explicit");

    const emptyEnv = resolveBuildAllocator([], "");
    same(emptyEnv.allocator, "mimalloc");
    same(emptyEnv.source, "default");

    const cliOverEnv = resolveBuildAllocator(
      ["--allocator=system"],
      "mimalloc",
    );
    same(cliOverEnv.allocator, "system");
    same(cliOverEnv.source, "flag");

    const cliMimallocOverEnv = resolveBuildAllocator(
      ["--debug", "--allocator", "mimalloc"],
      "system",
    );
    same(cliMimallocOverEnv.allocator, "mimalloc");
    same(cliMimallocOverEnv.source, "flag");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }

  expectThrows(() => {
    resolveBuildAllocator([], "unknown");
  }, "FISHC_ALLOCATOR takes system or mimalloc, not 'unknown'");
});

test("resolveBuildPlan assembles flags, enforces conflict guards, and handles stage 0 fallback", () => {
  try {
    const rel = resolveBuildPlan([], undefined, true);
    same(rel.allocator, "mimalloc");
    assert(rel.useMimalloc, "release uses mimalloc");
    same(rel.flags.join(" "), "--release --allocator=mimalloc");

    const sysRel = resolveBuildPlan(["--allocator=system"], undefined, true);
    same(sysRel.allocator, "system");
    assert(!sysRel.useMimalloc, "system allocator omits --allocator flag");
    same(sysRel.flags.join(" "), "--release");

    const dbgMimalloc = resolveBuildPlan(
      ["--debug", "--allocator=mimalloc"],
      undefined,
      true,
    );
    same(dbgMimalloc.allocator, "mimalloc");
    assert(dbgMimalloc.useMimalloc, "debug + explicit mimalloc allowed");
    same(dbgMimalloc.flags.join(" "), "-g --allocator=mimalloc");

    // CLI --allocator=system overrides FISHC_ALLOCATOR=mimalloc even with --leaks.
    const leaksOverride = resolveBuildPlan(
      ["--leaks", "--allocator=system"],
      "mimalloc",
      true,
    );
    same(leaksOverride.allocator, "system");
    same(leaksOverride.flags.join(" "), "--release --leaks");

    // Stage 0 without --allocator support falls back to system for implicit default.
    const fallback = resolveBuildPlan([], undefined, false);
    same(fallback.allocator, "system");
    same(fallback.allocatorSource, "default (stage 0 fallback)");
    assert(!fallback.useMimalloc, "stage 0 fallback disables mimalloc");
    same(fallback.flags.join(" "), "--release");

    assert(
      helpSupportsAllocator(
        "usage: fishc build [--allocator mimalloc|jemalloc]",
      ),
      "help text with --allocator detected",
    );
    assert(
      !helpSupportsAllocator("usage: fishc build [--release] [-g]"),
      "help text without --allocator detected",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }

  expectThrows(() => {
    resolveBuildPlan(["--leaks", "--allocator=mimalloc"], undefined, true);
  }, "cannot be combined with --leaks");

  expectThrows(() => {
    resolveBuildPlan(["--leaks"], "mimalloc", true);
  }, "cannot be combined with --leaks");

  expectThrows(() => {
    resolveBuildPlan(
      ["--sanitize", "address", "--allocator=mimalloc"],
      undefined,
      true,
    );
  }, "cannot be combined with --sanitize");

  expectThrows(() => {
    resolveBuildPlan(["--sanitize", "thread"], "mimalloc", true);
  }, "cannot be combined with --sanitize");

  expectThrows(() => {
    resolveBuildPlan(["--sanitize", "memory"], undefined, true);
  }, "--sanitize takes address or thread, not 'memory'");

  expectThrows(() => {
    resolveBuildPlan(["--allocator=mimalloc"], undefined, false);
  }, "stage 0 does not support --allocator=mimalloc");

  expectThrows(() => {
    resolveBuildPlan([], "mimalloc", false);
  }, "stage 0 does not support --allocator=mimalloc");
});

test("parseAllocatorBenchArgs parses comparison flags and validates values", () => {
  try {
    const def = parseAllocatorBenchArgs([]);
    assert(!def.compareAllocators, "compareAllocators defaults to false");
    assert(def.allocator === undefined, "allocator defaults to undefined");
    same(def.workload, "both");
    assert(!def.json, "json defaults to false");

    const parsed = parseAllocatorBenchArgs([
      "--compare-allocators",
      "--system-fishc",
      "/tmp/fishc-sys",
      "--mimalloc-fishc=/tmp/fishc-mi",
      "--workload=check",
      "--allocator=mimalloc",
      "--json",
    ]);
    assert(parsed.compareAllocators, "compareAllocators parsed");
    same(parsed.systemFishc ?? "", "/tmp/fishc-sys");
    same(parsed.mimallocFishc ?? "", "/tmp/fishc-mi");
    same(parsed.workload, "check");
    same(parsed.allocator ?? "", "mimalloc");
    assert(parsed.json, "json parsed");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }

  expectThrows(() => {
    parseAllocatorBenchArgs(["--allocator=jemalloc"]);
  }, "--allocator takes system or mimalloc");

  expectThrows(() => {
    parseAllocatorBenchArgs(["--workload=invalid"]);
  }, "--workload takes build, check, or both");

  expectThrows(() => {
    parseAllocatorBenchArgs(["--system-fishc"]);
  }, "--system-fishc requires a value");

  expectThrows(() => {
    parseAllocatorBenchArgs(["--system-fishc="]);
  }, "--system-fishc requires a value");

  expectThrows(() => {
    parseAllocatorBenchArgs(["--mimalloc-fishc="]);
  }, "--mimalloc-fishc requires a value");
});

test("decideAllocator chooses mimalloc when faster or lower peak RSS without regressions", () => {
  const gib: i64 = 1073741824;

  // Both faster and smaller peak RSS.
  const bothWin = decideAllocator(
    [sample("system", "build-release", 100.0, 2 * gib, 2 * gib, 20 * 1048576)],
    [
      sample(
        "mimalloc",
        "build-release",
        90.0,
        1600000000,
        1700000000,
        21 * 1048576,
      ),
    ],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(bothWin.chosen, "mimalloc");
  assert(!bothWin.incomplete, "complete measurements");
  assert(bothWin.comparisons[0]!.wallFaster, "wall is faster");
  assert(bothWin.comparisons[0]!.peakSmaller, "peak RSS is smaller");

  // Faster wall time (-10%), slight peak RSS increase (+2%, within 5% guard).
  const wallWin = decideAllocator(
    [sample("system", "check", 10.0, 1000000000)],
    [sample("mimalloc", "check", 9.0, 1020000000)],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(wallWin.chosen, "mimalloc");
  assert(wallWin.comparisons[0]!.wallFaster, "wall faster");
  assert(
    !wallWin.comparisons[0]!.peakRegressed,
    "peak within regression guard",
  );

  // Lower peak RSS (-15%), slight wall increase (+2%, within 5% guard).
  const peakWin = decideAllocator(
    [sample("system", "build-release", 100.0, 2000000000)],
    [sample("mimalloc", "build-release", 102.0, 1700000000)],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(peakWin.chosen, "mimalloc");
  assert(peakWin.comparisons[0]!.peakSmaller, "peak smaller");
  assert(
    !peakWin.comparisons[0]!.wallRegressed,
    "wall within regression guard",
  );
});

test("decideAllocator keeps system on regressions, noise, or missing data", () => {
  // Lower peak RSS (-15%), but wall time regressed +12% (> 5% guard).
  const wallReg = decideAllocator(
    [sample("system", "build-release", 100.0, 2000000000)],
    [sample("mimalloc", "build-release", 112.0, 1700000000)],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(wallReg.chosen, "system");
  assert(wallReg.comparisons[0]!.wallRegressed, "wall regression flagged");
  assert(wallReg.reason.includes("regressed"), "reason mentions regression");

  // Faster wall time (-10%), but peak RSS regressed +10% (> 5% guard).
  const peakReg = decideAllocator(
    [sample("system", "check", 10.0, 1000000000)],
    [sample("mimalloc", "check", 9.0, 1100000000)],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(peakReg.chosen, "system");
  assert(peakReg.comparisons[0]!.peakRegressed, "peak regression flagged");

  // Multi-workload: check improves, but build regresses -> keep system.
  const mixed = decideAllocator(
    [
      sample("system", "check", 10.0, 1000000000),
      sample("system", "build-release", 100.0, 2000000000),
    ],
    [
      sample("mimalloc", "check", 8.0, 800000000),
      sample("mimalloc", "build-release", 115.0, 1900000000),
    ],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(mixed.chosen, "system");
  assert(
    mixed.reason.includes("build-release wall"),
    "reason names regressing workload",
  );

  // Within noise (< 2% improvement, no regression) -> keep system.
  const neutral = decideAllocator(
    [sample("system", "check", 10.0, 1000000000)],
    [sample("mimalloc", "check", 9.9, 995000000)],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(neutral.chosen, "system");
  assert(!neutral.incomplete, "neutral is complete");

  // Tiny negative delta rounds to 0.0 rather than -0.0 in JSON and table output.
  const tinyNeg = decideAllocator(
    [sample("system", "check", 100.0, 1000000000)],
    [sample("mimalloc", "check", 99.99, 999900000)],
    DEFAULT_ALLOCATOR_GUARD,
  );
  assert(
    !formatAllocatorJson(tinyNeg).includes("-0"),
    "json output does not emit -0",
  );
  assert(
    !formatAllocatorTable(tinyNeg).includes("-0.0%"),
    "table output does not emit -0.0%",
  );

  // Missing sample for one allocator -> incomplete, keep system.
  const missingOne = decideAllocator(
    [sample("system", "check", 10.0, 1000000000)],
    [],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(missingOne.chosen, "system");
  assert(missingOne.incomplete, "missing sample marked incomplete");

  // Invalid/missing peak RSS (-1) -> incomplete, keep system.
  const missingPeak = decideAllocator(
    [sample("system", "check", 10.0, 1000000000)],
    [sample("mimalloc", "check", 8.0, -1)],
    DEFAULT_ALLOCATOR_GUARD,
  );
  same(missingPeak.chosen, "system");
  assert(missingPeak.incomplete, "missing peak RSS marked incomplete");

  // Empty inputs -> incomplete, keep system.
  const empty = decideAllocator([], [], DEFAULT_ALLOCATOR_GUARD);
  same(empty.chosen, "system");
  assert(empty.incomplete, "empty inputs marked incomplete");
});

test("formatAllocatorTable and formatAllocatorJson render readable and parseable output", () => {
  try {
    const decision = decideAllocator(
      [
        sample("system", "check", 10.0, 1073741824, 1200000000, -1),
        sample(
          "system",
          "build-release",
          100.0,
          2147483648,
          2300000000,
          20971520,
        ),
      ],
      [
        sample("mimalloc", "check", 9.0, 900000000, 1000000000, -1),
        sample(
          "mimalloc",
          "build-release",
          95.0,
          1800000000,
          1950000000,
          22020096,
        ),
      ],
      DEFAULT_ALLOCATOR_GUARD,
    );

    const table = formatAllocatorTable(decision);
    assert(
      table.includes("allocator comparison (system vs mimalloc)"),
      "table title",
    );
    assert(table.includes("check"), "check workload section");
    assert(table.includes("build-release"), "build-release workload section");
    assert(table.includes("peak RSS"), "peak RSS row");
    assert(table.includes("footprint"), "footprint row");
    assert(table.includes("binary"), "binary size row");
    assert(table.includes("decision: mimalloc"), "decision summary line");

    const json = formatAllocatorJson(decision);
    const parsed = JSON.parse<ParsedDecision>(json);
    same(parsed.chosen, "mimalloc");
    assert(!parsed.incomplete, "json incomplete is false");
    assert(parsed.comparisons.length === 2, "two workload comparisons in json");
    same(parsed.comparisons[0]!.workload, "check");
    assert(parsed.comparisons[0]!.wallFaster, "json wallFaster preserved");
    assert(parsed.comparisons[1]!.peakSmaller, "json peakSmaller preserved");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});
