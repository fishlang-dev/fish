// Edit-loop budget tests: CLI flag parsing, fixed one-file edit apply/restore
// idempotency, benchmarks/budget.json loop schema parsing, target/baseline comparison,
// and baseline update serialization.
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import {
  applyEditToFile,
  applyFixedEdit,
  biggerThan,
  compareLoopMetric,
  formatBudgetJson,
  formatLoopJson,
  LOOP_EDIT,
  parseBudgetArgs,
  restoreEditToFile,
  slowerThan,
  updatedLoopBudget,
  type Budget,
  type LoopMetricBudget,
  type LoopRun,
  type Noise,
} from "../../scripts/budget-loop.fsh";

const REPO_ROOT = join(import.meta.dir, "..", "..");

function sampleNoise(): Noise {
  return {
    time: 0.1,
    seconds: 1.0,
    memory: 0.1,
    bytes: 268435456,
    size: 0.01,
  };
}

function sampleRun(
  name: string,
  wall: f64,
  cpu: f64,
  peak: i64,
  footprint: i64,
): LoopRun {
  return {
    name,
    wall,
    cpu,
    peak,
    footprint,
    phases: [
      { stage: "parse", ms: 420.0, cpu: 410.0, peak: 209715200, children: 0 },
      { stage: "check", ms: 1850.0, cpu: 1800.0, peak: 1073741824, children: 0 },
    ],
  };
}

test("parseBudgetArgs parses default and --loop flags cleanly", () => {
  const empty: string[] = [];
  const def = parseBudgetArgs(empty);
  assert(!def.loop, "loop defaults to false");
  assert(!def.update, "update defaults to false");
  assert(!def.record, "record defaults to false");
  assert(!def.json, "json defaults to false");
  assert(!def.renderOnly, "renderOnly defaults to false");
  assert(def.fishc === undefined, "fishc defaults to undefined");

  const loopArgs = [
    "--loop",
    "--update",
    "--json",
    "--fishc",
    "/tmp/fishc",
    "--machine",
    "test-box",
  ];
  const parsed = parseBudgetArgs(loopArgs);
  assert(parsed.loop, "loop flag recognized");
  assert(parsed.update, "update flag recognized");
  assert(!parsed.record, "record remains false when not passed");
  assert(parsed.json, "json flag recognized");
  assert(parsed.fishc === "/tmp/fishc", "fishc path parsed");
  assert(parsed.machine === "test-box", "machine name parsed");
});

test("LOOP_EDIT applies cleanly to real src/serverless.fsh and restores byte-for-byte", () => {
  try {
    const srcPath = join(REPO_ROOT, LOOP_EDIT.file);
    const realOriginal = readFileSync(srcPath, "utf8");
    const edited = applyFixedEdit(realOriginal, LOOP_EDIT);
    assert(edited !== realOriginal, "fixed edit modifies target file");
    assert(
      edited.includes("budgetLoopProbe"),
      "fixed edit inserts deterministic probe",
    );

    // Exercise disk apply/restore in an isolated temp directory, including error path.
    const tmp = mkdtempSync(join(tmpdir(), "fish-budget-loop-test-"));
    try {
      const copied = join(tmp, LOOP_EDIT.file);
      mkdirSync(dirname(copied), { recursive: true });
      writeFileSync(copied, realOriginal);

      const saved = applyEditToFile(tmp, LOOP_EDIT);
      assert(saved === realOriginal, "returned original matches initial file");
      assert(
        readFileSync(copied, "utf8") === edited,
        "disk file reflects applied edit",
      );
      restoreEditToFile(tmp, LOOP_EDIT, saved);
      assert(
        readFileSync(copied, "utf8") === realOriginal,
        "disk file restored byte-for-byte",
      );

      // Applying inside try/finally restores even when the body throws.
      let threw = false;
      const saved2 = applyEditToFile(tmp, LOOP_EDIT);
      try {
        try {
          throw new Error("simulated rebuild failure");
        } finally {
          restoreEditToFile(tmp, LOOP_EDIT, saved2);
        }
      } catch (_e) {
        threw = true;
      }
      assert(threw, "simulated error propagated");
      assert(
        readFileSync(copied, "utf8") === realOriginal,
        "disk file restored after thrown error",
      );
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("applyFixedEdit rejects missing or ambiguous targets", () => {
  const edit = { file: "a.fsh", find: "MARKER", replace: "REPLACED" };
  let missingFailed = false;
  try {
    applyFixedEdit("no match here", edit);
  } catch (_e) {
    missingFailed = true;
  }
  assert(missingFailed, "missing target throws");

  let dupFailed = false;
  try {
    applyFixedEdit("MARKER and MARKER", edit);
  } catch (_e) {
    dupFailed = true;
  }
  assert(dupFailed, "duplicate target throws");
});

test("benchmarks/budget.json parses with top-level and loop schema", () => {
  try {
    const raw = readFileSync(
      join(REPO_ROOT, "benchmarks", "budget.json"),
      "utf8",
    );
    const budget = JSON.parse<Budget>(raw);
    assert(budget.wall.length === 2, "top-level wall target has 2 bounds");
    assert(budget.peak.length === 2, "top-level peak target has 2 bounds");
    assert(budget.noise.time > 0, "top-level noise time positive");
    assert(budget.loop.noise.time > 0, "loop noise time positive");
    assert(budget.loop.noise.seconds > 0, "loop noise seconds positive");
    assert(
      budget.loop.rebuild.target.wall.length === 2,
      "rebuild wall target has 2 bounds",
    );
    assert(
      budget.loop.rebuild.target.peak.length === 2,
      "rebuild peak target has 2 bounds",
    );
    assert(
      budget.loop.check.target.wall.length === 2,
      "check wall target has 2 bounds",
    );
    assert(
      budget.loop.check.target.peak.length === 2,
      "check peak target has 2 bounds",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("compareLoopMetric checks targets and baseline noise rules", () => {
  const noise = sampleNoise();
  const unrecorded: LoopMetricBudget = {
    target: { wall: [2, 10], peak: [1073741824, 2147483648] },
    baseline: { wall: -1, cpu: -1, peak: -1, footprint: -1 },
  };
  const fastRun = sampleRun(
    "warm one-file rebuild",
    5.5,
    6.2,
    1500000000,
    1600000000,
  );
  const cmp1 = compareLoopMetric(fastRun, unrecorded, noise, true);
  assert(cmp1.wallTarget === "met", "wall within target");
  assert(cmp1.peakTarget === "met", "peak within target");
  assert(cmp1.worse.length === 0, "unrecorded baseline reports no regression");

  const slowRun = sampleRun(
    "warm one-file rebuild",
    14.0,
    16.0,
    2500000000,
    2600000000,
  );
  const cmp2 = compareLoopMetric(slowRun, unrecorded, noise, true);
  assert(
    cmp2.wallTarget.includes("missed"),
    "wall above target reported as missed",
  );
  assert(
    cmp2.peakTarget.includes("missed"),
    "peak above target reported as missed",
  );
  assert(cmp2.worse.length === 0, "target miss alone is not a baseline regression");

  // With a recorded baseline: small jitter within noise passes, real regression fails.
  const recorded: LoopMetricBudget = {
    target: { wall: [2, 10], peak: [1073741824, 2147483648] },
    baseline: { wall: 5.0, cpu: 6.0, peak: 1500000000, footprint: 1600000000 },
  };
  const noisyOk = sampleRun(
    "warm one-file rebuild",
    5.8,
    6.8,
    1600000000,
    1700000000,
  );
  const cmp3 = compareLoopMetric(noisyOk, recorded, noise, true);
  assert(cmp3.worse.length === 0, "within noise floor passes");

  const regressed = sampleRun(
    "warm one-file rebuild",
    7.2,
    8.5,
    2000000000,
    2100000000,
  );
  const cmp4 = compareLoopMetric(regressed, recorded, noise, true);
  assert(cmp4.worse.length === 4, "wall, cpu, peak, footprint regressions flagged");

  // Machine mismatch disables baseline gating.
  const cmp5 = compareLoopMetric(regressed, recorded, noise, false);
  assert(cmp5.worse.length === 0, "useBaseline=false skips baseline comparison");

  // Direct noise boundary checks.
  assert(!slowerThan(5.9, 5.0, noise), "below 1.0s floor is not slower");
  assert(slowerThan(6.1, 5.0, noise), "above both 10% and 1.0s is slower");
  assert(!biggerThan(1700000000, 1500000000, noise), "below byte floor is not bigger");
  assert(biggerThan(1800000000, 1500000000, noise), "above 10% and 256MiB is bigger");
});

test("updatedLoopBudget and formatBudgetJson round-trip cleanly", () => {
  try {
    const raw = readFileSync(
      join(REPO_ROOT, "benchmarks", "budget.json"),
      "utf8",
    );
    const orig = JSON.parse<Budget>(raw);
    const rebuild = sampleRun(
      "warm one-file rebuild",
      4.25,
      5.1,
      1200000000,
      1300000000,
    );
    const check = sampleRun(
      "fishc check src/main.fsh",
      3.75,
      4.0,
      1100000000,
      1150000000,
    );
    const next = updatedLoopBudget(
      orig,
      rebuild,
      check,
      "arm64-darwin, Test CPU, 8 cores",
      "abc1234",
      "2026-12-30T23:00:00.000Z",
    );
    const serialized = formatBudgetJson(next);
    const reparsed = JSON.parse<Budget>(serialized);

    assert(
      reparsed.wall[0]! === orig.wall[0]! && reparsed.wall[1]! === orig.wall[1]!,
      "top-level wall preserved",
    );
    assert(
      reparsed.loop.machine === "arm64-darwin, Test CPU, 8 cores",
      "loop machine updated",
    );
    assert(reparsed.loop.commit === "abc1234", "loop commit updated");
    assert(reparsed.loop.rebuild.baseline.wall === 4.25, "rebuild wall updated");
    assert(reparsed.loop.check.baseline.wall === 3.75, "check wall updated");
    assert(
      reparsed.loop.rebuild.target.wall[1]! === orig.loop.rebuild.target.wall[1]!,
      "rebuild target preserved",
    );

    const rebuildCmp = compareLoopMetric(
      rebuild,
      reparsed.loop.rebuild,
      reparsed.loop.noise,
      true,
    );
    const checkCmp = compareLoopMetric(
      check,
      reparsed.loop.check,
      reparsed.loop.noise,
      true,
    );
    const jsonOut = formatLoopJson(rebuild, check, rebuildCmp, checkCmp);
    assert(jsonOut.includes('"rebuild"'), "json output includes rebuild");
    assert(jsonOut.includes('"check"'), "json output includes check");
    assert(
      jsonOut.includes('"wallTarget":"met"'),
      "json output includes target status",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});
