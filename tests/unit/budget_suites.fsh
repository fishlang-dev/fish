// Suite budget schema, evaluation, per-OS baseline updates, and CLI flag parsing in
// scripts/budget-suites.fsh (used by `scripts/budget.fsh -- --suites`).
import { readFileSync } from "std:fs";
import { join } from "std:path";
import {
  evaluateSuite,
  formatSuiteReport,
  osSuitesFor,
  parseBudgetArgs,
  parseBudgetConfig,
  serializeBudgetConfig,
  suiteShellCommand,
  suiteSpecFor,
  updatedSuitesBudget,
  type BudgetConfig,
  type SuiteMeasurement,
} from "../../scripts/budget-suites.fsh";

function same(got: string, want: string): void {
  assert(got === want, `got '${got}', want '${want}'`);
}

function sampleConfig(): BudgetConfig {
  const gib: i64 = 1073741824;
  return {
    wall: [30, 60],
    peak: [gib, 2 * gib],
    noise: {
      time: 0.1,
      seconds: 5,
      memory: 0.1,
      bytes: 629145600,
      size: 0.01,
    },
    suites: {
      darwin: {
        golden: {
          target: { wall: [60, 120], peak: [gib, 2 * gib] },
          baseline: { wall: 100.0, peak: 1500000000 },
        },
        unit: {
          target: { wall: [900, 1800], peak: [2 * gib, 4 * gib] },
          baseline: { wall: 1600.0, peak: 3500000000 },
        },
      },
      linux: {
        golden: {
          target: { wall: [60, 120], peak: [gib, 2 * gib] },
          baseline: { wall: 110.0, peak: 1600000000 },
        },
        unit: {
          target: { wall: [900, 1800], peak: [2 * gib, 4 * gib] },
          baseline: { wall: 1700.0, peak: 3600000000 },
        },
      },
    },
  };
}

test("benchmarks/budget.json parses per-OS suites schema for darwin and linux", () => {
  try {
    const path = join(import.meta.dir, "..", "..", "benchmarks", "budget.json");
    const cfg = parseBudgetConfig(readFileSync(path, "utf8"));
    assert(cfg.wall.length === 2, "top-level wall target range");
    assert(cfg.peak.length === 2, "top-level peak target range");
    for (const os of ["darwin", "linux"]) {
      const osSuites = osSuitesFor(cfg, os);
      assert(osSuites !== undefined, `missing suites entry for ${os}`);
      for (const suite of ["golden", "unit"]) {
        const spec = suiteSpecFor(osSuites.clone(), suite);
        assert(spec !== undefined, `missing ${suite} spec for ${os}`);
        assert(spec!.target.wall.length === 2, `${os} ${suite} wall target`);
        assert(spec!.target.peak.length === 2, `${os} ${suite} peak target`);
        assert(spec!.baseline !== undefined, `${os} ${suite} baseline`);
        assert(spec!.baseline!.wall > 0, `${os} ${suite} baseline wall > 0`);
        assert(spec!.baseline!.peak > 0, `${os} ${suite} baseline peak > 0`);
      }
    }
  } catch (e) {
    assert(false, `unexpected error reading budget.json: ${e.message}`);
  }
});

test("evaluateSuite reports met targets and no regressions when within budget", () => {
  const cfg = sampleConfig();
  const m: SuiteMeasurement = {
    suite: "golden",
    wall: 102.0,
    cpu: 200.0,
    peak: 1550000000,
    footprint: 1600000000,
  };
  const v = evaluateSuite(m, cfg, "darwin");
  same(v.wallTarget, "met");
  same(v.peakTarget, "met");
  assert(!v.wallRegressed, "wall should not regress");
  assert(!v.peakRegressed, "peak should not regress");
  assert(v.regressions.length === 0, "no regressions expected");
  assert(!v.baselineMissing, "baseline present");
  assert(!v.osMissing, "os present");
});

test("evaluateSuite reports missed targets without failing when within baseline", () => {
  const cfg = sampleConfig();
  const m: SuiteMeasurement = {
    suite: "golden",
    wall: 125.0,
    cpu: 220.0,
    peak: 2200000000,
    footprint: -1,
  };
  // Use a config whose baseline is close to m so target is missed but baseline is not regressed.
  const cfg2 = updatedSuitesBudget(cfg, "darwin", [
    { suite: "golden", wall: 122.0, cpu: 200.0, peak: 2150000000, footprint: -1 },
  ]);
  const v = evaluateSuite(m, cfg2, "darwin");
  assert(v.wallTarget.startsWith("missed, target"), `wall target missed: ${v.wallTarget}`);
  assert(v.peakTarget.startsWith("missed, target"), `peak target missed: ${v.peakTarget}`);
  assert(!v.wallRegressed, "wall within noise of baseline");
  assert(!v.peakRegressed, "peak within noise of baseline");
  assert(v.regressions.length === 0, "no regressions");
});

test("evaluateSuite detects regressions beyond both percentage and absolute noise floors", () => {
  const cfg = sampleConfig();
  // Baseline darwin golden: wall 100s (+10% = 110s, +5s = 105s), peak 1.5e9 (+10% = 1.65e9, +629MB = 2.129e9)
  const regressed: SuiteMeasurement = {
    suite: "golden",
    wall: 115.0,
    cpu: 250.0,
    peak: 2300000000,
    footprint: -1,
  };
  const v = evaluateSuite(regressed, cfg, "darwin");
  assert(v.wallRegressed, "wall should regress beyond 10% and 5s");
  assert(v.peakRegressed, "peak should regress beyond 10% and 600 MiB");
  assert(v.regressions.length === 2, "two regressions expected");

  const report = formatSuiteReport(
    regressed,
    suiteSpecFor(osSuitesFor(cfg, "darwin"), "golden"),
    v,
  );
  assert(report.includes("golden suite"), "report header");
  assert(report.includes(" !"), "regression marker in report");

  // Exceeds 10% on peak (1.7e9 > 1.65e9) but NOT the 600 MiB absolute floor (1.7e9 < 2.129e9).
  const noisy: SuiteMeasurement = {
    suite: "golden",
    wall: 109.0,
    cpu: 200.0,
    peak: 1700000000,
    footprint: -1,
  };
  const vNoisy = evaluateSuite(noisy, cfg, "darwin");
  assert(!vNoisy.wallRegressed, "wall within 10% noise");
  assert(!vNoisy.peakRegressed, "peak within 600 MiB noise floor");
  assert(vNoisy.regressions.length === 0, "noisy run should not regress");
});

test("evaluateSuite handles missing OS entry and missing baseline gracefully", () => {
  const cfg = sampleConfig();
  const m: SuiteMeasurement = {
    suite: "unit",
    wall: 2500.0,
    cpu: 5000.0,
    peak: 5000000000,
    footprint: -1,
  };
  const vOs = evaluateSuite(m, cfg, "freebsd");
  assert(vOs.osMissing, "freebsd should be marked osMissing");
  assert(vOs.baselineMissing, "missing OS implies missing baseline");
  same(vOs.wallTarget, "no target");
  same(vOs.peakTarget, "no target");
  assert(vOs.regressions.length === 0, "missing OS should not fail as regression");

  const noSuitesCfg: BudgetConfig = {
    wall: [30, 60],
    peak: [1073741824, 2147483648],
    noise: cfg.noise.clone(),
  };
  const vNone = evaluateSuite(m, noSuitesCfg, "darwin");
  assert(vNone.osMissing, "absent suites section treated as osMissing");
  assert(vNone.regressions.length === 0, "absent suites section has no regressions");

  const gib: i64 = 1073741824;
  const noBaseCfg: BudgetConfig = {
    wall: [30, 60],
    peak: [gib, 2 * gib],
    noise: cfg.noise.clone(),
    suites: {
      linux: {
        unit: {
          target: { wall: [900, 1800], peak: [2 * gib, 4 * gib] },
        },
      },
    },
  };
  const vNoBase = evaluateSuite(m, noBaseCfg, "linux");
  assert(!vNoBase.osMissing, "linux entry exists");
  assert(vNoBase.baselineMissing, "unit baseline missing");
  assert(vNoBase.wallTarget.startsWith("missed, target"), "target still evaluated without baseline");
  assert(vNoBase.regressions.length === 0, "no regression without baseline");
});

test("updatedSuitesBudget updates only current OS baselines and preserves other OS entries", () => {
  try {
    const cfg = sampleConfig();
    const darwinRun: SuiteMeasurement[] = [
      { suite: "golden", wall: 91.234, cpu: 180.0, peak: 1400000000, footprint: 1450000000 },
      { suite: "unit", wall: 1420.567, cpu: 3000.0, peak: 3200000000, footprint: 3300000000 },
    ];
    const updated = updatedSuitesBudget(cfg, "darwin", darwinRun);
    const json = serializeBudgetConfig(updated);
    const parsed = parseBudgetConfig(json);

    // Darwin baselines updated (rounded to 2 decimal places for wall).
    assert(parsed.suites!.darwin!.golden!.baseline!.wall === 91.23, "darwin golden wall updated");
    assert(parsed.suites!.darwin!.golden!.baseline!.peak === 1400000000, "darwin golden peak updated");
    assert(parsed.suites!.darwin!.unit!.baseline!.wall === 1420.57, "darwin unit wall updated");
    assert(parsed.suites!.darwin!.unit!.baseline!.peak === 3200000000, "darwin unit peak updated");

    // Darwin targets preserved.
    assert(parsed.suites!.darwin!.golden!.target.wall[1] === 120, "darwin golden target preserved");
    assert(parsed.suites!.darwin!.unit!.target.wall[1] === 1800, "darwin unit target preserved");

    // Linux baselines and targets untouched.
    assert(parsed.suites!.linux!.golden!.baseline!.wall === 110.0, "linux golden wall preserved");
    assert(parsed.suites!.linux!.golden!.baseline!.peak === 1600000000, "linux golden peak preserved");
    assert(parsed.suites!.linux!.unit!.baseline!.wall === 1700.0, "linux unit wall preserved");
    assert(parsed.suites!.linux!.unit!.baseline!.peak === 3600000000, "linux unit peak preserved");

    // Partial update on linux (only golden) preserves linux unit and darwin.
    const linuxPartial: SuiteMeasurement[] = [
      { suite: "golden", wall: 88.5, cpu: 150.0, peak: 1300000000, footprint: -1 },
    ];
    const updated2 = updatedSuitesBudget(parsed, "linux", linuxPartial);
    const parsed2 = parseBudgetConfig(serializeBudgetConfig(updated2));
    assert(parsed2.suites!.linux!.golden!.baseline!.wall === 88.5, "linux golden updated");
    assert(parsed2.suites!.linux!.unit!.baseline!.wall === 1700.0, "linux unit preserved");
    assert(parsed2.suites!.darwin!.golden!.baseline!.wall === 91.23, "darwin golden preserved");
  } catch (e) {
    assert(false, `unexpected error in round-trip: ${e.message}`);
  }
});

test("parseBudgetArgs and suiteShellCommand handle --suites flags and OS time flags", () => {
  const defaultOpts = parseBudgetArgs(["--fishc", "/tmp/fishc", "--build", "dev"]);
  assert(!defaultOpts.suites, "default mode does not enable suites");
  assert(!defaultOpts.update, "default mode does not enable update");
  same(defaultOpts.fishc ?? "", "/tmp/fishc");
  same(defaultOpts.build ?? "", "dev");

  const suiteOpts = parseBudgetArgs([
    "--suites",
    "--update",
    "--suite",
    "golden",
    "--fishc",
    "/opt/fishc",
  ]);
  assert(suiteOpts.suites, "--suites parsed");
  assert(suiteOpts.update, "--update parsed");
  same(suiteOpts.suite ?? "", "golden");
  same(suiteOpts.fishc ?? "", "/opt/fishc");

  const recordAlias = parseBudgetArgs(["--suites", "--record"]);
  assert(recordAlias.suites, "--suites parsed");
  assert(recordAlias.update, "--record acts as update in --suites mode");

  const goldenDarwin = suiteShellCommand("golden", "darwin");
  assert(goldenDarwin.includes("/usr/bin/time -l"), "darwin uses -l");
  assert(goldenDarwin.includes("run tests/run.fsh -- --fishc"), "golden runs tests/run.fsh");
  assert(goldenDarwin.includes("--no-cache"), "golden runs cold with --no-cache");

  const unitLinux = suiteShellCommand("unit", "linux");
  assert(unitLinux.includes("/usr/bin/time -v"), "linux uses -v");
  assert(unitLinux.includes('FISHC="$0"'), "unit sets FISHC");
  assert(unitLinux.includes('"$0" test '), "unit runs test in dev mode");
  assert(!unitLinux.includes("--release"), "unit omits --release");
});
