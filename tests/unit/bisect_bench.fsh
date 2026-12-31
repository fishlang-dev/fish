// Unit tests for `fishc bisect --bench`: statistical noise rules, confidence bounds,
// binary search over real temporary git repositories, worktree cleanup, and ref validation.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  bisectBench,
  compareDistributions,
  defaultNoiseRules,
  formatBisectJson,
  formatBisectText,
  parseBenchOutputMs,
  summarizeSamples,
  validateGitRef,
  type BisectOptions,
  type BisectReport,
  type NoiseRules,
} from "../../src/bisect.fsh";
import { commandNamed, flagsOf, helpOf } from "../../src/commands.fsh";
import { read, removed, scratch, text, write } from "./support.fsh";

function gitOk(dir: string, args: string[]): string {
  const r = spawnSync("git", args.clone(), { cwd: dir });
  assert(
    r.status === 0,
    `git ${args.join(" ")} failed (${r.status ?? -1}): ${text(r.stderr)}`,
  );
  return text(r.stdout).trim();
}

function makeLinearRepo(
  dir: string,
  entries: Ref<{ subject: string; metric: string }[]>,
): string[] {
  gitOk(dir, ["init", "-q"]);
  gitOk(dir, ["config", "user.name", "Fish Test"]);
  gitOk(dir, ["config", "user.email", "fish@example.com"]);
  let shas: string[] = [];
  for (const e of entries) {
    write(join(dir, "metric.txt"), `${e.metric}\n`);
    gitOk(dir, ["add", "metric.txt"]);
    gitOk(dir, ["commit", "-q", "-m", e.subject]);
    shas.push(gitOk(dir, ["rev-parse", "HEAD"]));
  }
  return shas;
}

test("bisectBench binary-searches 6 commits via --cmd and pinpoints commit #4", () => {
  const dir = scratch("fish-bisect-cmd-");
  try {
    const shas = makeLinearRepo(dir, [
      { subject: "commit 1: baseline", metric: "100.0" },
      { subject: "commit 2: minor refactor", metric: "101.0" },
      { subject: "commit 3: cleanup", metric: "99.5" },
      { subject: "commit 4: slow path", metric: "160.0" },
      { subject: "commit 5: follow-up", metric: "162.0" },
      { subject: "commit 6: head", metric: "161.0" },
    ]);

    let rules = defaultNoiseRules();
    rules.runs = 3;
    rules.maxRuns = 6;
    rules.thresholdPct = 5.0;
    rules.confidencePct = 95.0;

    const opts: BisectOptions = {
      cwd: dir,
      good: shas[0]!,
      bad: shas[5]!,
      cmd: "printf 'FISH_BISECT_METRIC=%s\\n' \"$(cat metric.txt)\"",
      benchName: undefined,
      fishcBin: undefined,
      rules,
    };

    let failed = "";
    let reportOpt: BisectReport | undefined = undefined;
    try {
      reportOpt = bisectBench(opts);
    } catch (e) {
      failed = e.message;
    }
    assert(failed === "", `bisectBench threw: ${failed}`);
    const report = reportOpt!;

    assert(
      report.status === "regressed",
      `expected regressed, got ${report.status}: ${report.note}`,
    );
    assert(report.culprit !== undefined, "expected culprit commit");
    assert(
      report.culprit!.sha === shas[3]!,
      `expected commit #4 (${shas[3]!}), got ${report.culprit!.sha}`,
    );
    assert(
      report.culprit!.subject === "commit 4: slow path",
      `unexpected culprit subject: ${report.culprit!.subject}`,
    );
    assert(
      report.tested.length <= 4,
      `expected binary search to test <= 4 commits, tested ${report.tested.length}`,
    );
    assert(report.regression !== undefined, "expected regression stats");
    const reg = report.regression!.clone();
    assert(
      reg.deltaPct > 55.0 && reg.deltaPct < 65.0,
      `expected ~60% regression, got ${reg.deltaPct}`,
    );
    assert(
      reg.ciLowPct <= reg.deltaPct && reg.deltaPct <= reg.ciHighPct,
      `CI bounds invalid: [${reg.ciLowPct}, ${reg.ciHighPct}] for delta ${reg.deltaPct}`,
    );

    const rendered = formatBisectText(report);
    assert(
      rendered.includes(shas[3]!) && rendered.includes("commit 4: slow path"),
      `text report missing culprit:\n${rendered}`,
    );
    assert(
      rendered.includes("95% CI"),
      `text report missing confidence bounds:\n${rendered}`,
    );

    const jsonText = formatBisectJson(report);
    assert(
      jsonText.includes(`"status":"regressed"`) &&
        jsonText.includes(shas[3]!),
      `json report missing expected fields: ${jsonText}`,
    );

    // Ensure temporary detached worktrees were cleaned up.
    const wtList = gitOk(dir, ["worktree", "list", "--porcelain"]);
    const wtCount = wtList
      .split("\n")
      .filter((l) => l.startsWith("worktree ")).length;
    assert(
      wtCount === 1,
      `expected 1 worktree after cleanup, found ${wtCount}:\n${wtList}`,
    );
  } finally {
    removed(dir);
  }
});

test("bisectBench reports no_regression when all commits stay within noise floor", () => {
  const dir = scratch("fish-bisect-noreg-");
  try {
    const shas = makeLinearRepo(dir, [
      { subject: "commit 1: base", metric: "100.0" },
      { subject: "commit 2: tweak", metric: "101.0" },
      { subject: "commit 3: tweak", metric: "102.0" },
      { subject: "commit 4: head", metric: "101.5" },
    ]);

    let rules = defaultNoiseRules();
    rules.runs = 4;
    rules.thresholdPct = 5.0;

    const report = bisectBench(
      {
        cwd: dir,
        good: shas[0]!,
        bad: shas[3]!,
        cmd: undefined,
        benchName: undefined,
        fishcBin: undefined,
        rules,
      },
      (worktreeDir, _commit, runIdx) => {
        const base = parseFloat(
          read(join(worktreeDir, "metric.txt")).trim(),
        )!;
        return base + ((runIdx % 2 === 0 ? -0.3 : 0.3) as f64);
      },
    );

    assert(
      report.status === "no_regression",
      `expected no_regression, got ${report.status}`,
    );
    assert(report.culprit === undefined, "expected no culprit");
    assert(
      report.tested.length === 2,
      `expected only endpoints tested, got ${report.tested.length}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("summarizeSamples and compareDistributions distinguish real regression from noise", () => {
  let rules: NoiseRules = defaultNoiseRules();
  rules.thresholdPct = 5.0;
  rules.confidencePct = 95.0;

  try {
    const good = summarizeSamples([99.0, 100.0, 101.0, 100.5, 99.5], 95.0);
    assert(good.n === 5, "expected n=5");
    assert(
      Math.abs(good.median - 100.0) < 0.01,
      `unexpected median ${good.median}`,
    );
    assert(
      good.ciLow < good.mean && good.mean < good.ciHigh,
      `invalid CI [${good.ciLow}, ${good.ciHigh}] around ${good.mean}`,
    );
    assert(good.mad > 0.0 && good.iqr > 0.0, "expected positive MAD and IQR");

    // 1. Clear regression (+30%) -> bad
    const bad = summarizeSamples([129.0, 130.0, 131.0, 130.5, 129.5], 95.0);
    const badCmp = compareDistributions(good, bad, rules);
    assert(badCmp.verdict === "bad", `expected bad, got ${badCmp.verdict}`);
    assert(
      badCmp.ciLowPct > 25.0 && badCmp.ciHighPct < 35.0,
      `unexpected regression CI [${badCmp.ciLowPct}, ${badCmp.ciHighPct}]`,
    );

    // 2. Small drift within 5% noise floor -> good
    const ok = summarizeSamples([101.0, 102.0, 101.5, 102.5, 101.8], 95.0);
    const okCmp = compareDistributions(good, ok, rules);
    assert(okCmp.verdict === "good", `expected good, got ${okCmp.verdict}`);

    // 3. High variance overlapping CI -> ambiguous
    const noisy = summarizeSamples([85.0, 135.0, 92.0, 128.0, 110.0], 95.0);
    const noisyCmp = compareDistributions(good, noisy, rules);
    assert(
      noisyCmp.verdict === "ambiguous",
      `expected ambiguous, got ${noisyCmp.verdict}`,
    );
    assert(
      noisyCmp.ciLowPct < noisyCmp.ciHighPct,
      "expected valid noisy CI bounds",
    );

    // 4. Budget absolute floor rule (10% relative + 5000ms absolute)
    let budgetRules = defaultNoiseRules();
    budgetRules.thresholdPct = 10.0;
    budgetRules.absFloorMs = 5000.0;
    const smallSlow = compareDistributions(good, bad, budgetRules);
    assert(
      smallSlow.verdict === "good",
      `expected +30ms to stay under 5000ms abs floor, got ${smallSlow.verdict}`,
    );
    const bigBase = summarizeSamples(
      [10000.0, 10050.0, 9950.0, 10020.0, 9980.0],
      95.0,
    );
    const bigReg = summarizeSamples(
      [18000.0, 18050.0, 17950.0, 18020.0, 17980.0],
      95.0,
    );
    const bigSlow = compareDistributions(bigBase, bigReg, budgetRules);
    assert(
      bigSlow.verdict === "bad",
      `expected +8000ms (+80%) to exceed budget floor, got ${bigSlow.verdict}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("bisectBench extends sampling up to maxRuns when initial runs are noisy", () => {
  const dir = scratch("fish-bisect-noisy-");
  try {
    const shas = makeLinearRepo(dir, [
      { subject: "commit 1: base", metric: "100.0" },
      { subject: "commit 2: regressed", metric: "125.0" },
    ]);

    let rules = defaultNoiseRules();
    rules.runs = 3;
    rules.maxRuns = 8;
    rules.thresholdPct = 5.0;
    rules.confidencePct = 95.0;

    // First 3 samples on commit 2 have wide spread (ambiguous at n=3),
    // then additional tight samples settle around 125ms so CI clears 5%.
    const noisySeq: f64[] = [95.0, 145.0, 125.0, 125.0, 125.0, 125.0, 125.0, 125.0];
    const report = bisectBench(
      {
        cwd: dir,
        good: shas[0]!,
        bad: shas[1]!,
        cmd: undefined,
        benchName: undefined,
        fishcBin: undefined,
        rules,
      },
      (_worktreeDir, commit, runIdx) => {
        if (commit.sha === shas[0]!) return 100.0 + ((runIdx % 2 === 0 ? -0.2 : 0.2) as f64);
        return noisySeq[runIdx < noisySeq.length ? runIdx : noisySeq.length - 1]!;
      },
    );

    assert(
      report.status === "regressed",
      `expected extended sampling to resolve regression, got ${report.status}: ${report.note}`,
    );
    assert(
      report.badSummary !== undefined && report.badSummary!.n > 3,
      `expected >3 samples taken for noisy commit, got ${report.badSummary === undefined ? 0 : report.badSummary!.n}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("validateGitRef rejects leading-dash refs and control characters", () => {
  const badRefs = [
    "--upload-pack=evil",
    "-c",
    "-",
    "",
    "   ",
    "HEAD\n--flag",
    "main branch",
  ];
  for (const ref of badRefs) {
    let threw = false;
    try {
      validateGitRef(ref);
    } catch (_e) {
      threw = true;
    }
    assert(threw, `expected validateGitRef to reject '${ref}'`);
  }

  let ok = "";
  try {
    ok = validateGitRef("HEAD~3");
  } catch (e) {
    assert(false, `HEAD~3 should be valid: ${e.message}`);
  }
  assert(ok === "HEAD~3", "expected HEAD~3 returned unchanged");

  // Also verify bisectBench rejects leading-dash refs before invoking git.
  let bisectThrew = false;
  try {
    bisectBench({
      cwd: ".",
      good: "--upload-pack=evil",
      bad: "HEAD",
      cmd: "true",
      benchName: undefined,
      fishcBin: undefined,
      rules: defaultNoiseRules(),
    });
  } catch (e) {
    bisectThrew = e.message.includes("must not start with '-'");
  }
  assert(bisectThrew, "bisectBench must reject leading-dash git refs");
});

test("parseBenchOutputMs converts ns, us, ms and s benchmark lines", () => {
  const out = [
    "benches.fsh > fast: 500.00 ns/iter (mean 510.00 ns ± 5.00 ns, min 490.00 ns, max 520.00 ns, 50 samples of 1000)",
    "benches.fsh > mid: 25.00 µs/iter (mean 25.50 µs ± 0.50 µs, min 24.00 µs, max 27.00 µs, 50 samples of 100)",
    "benches.fsh > slow: 12.50 ms/iter (mean 12.60 ms ± 0.10 ms, min 12.40 ms, max 12.80 ms, 10 samples of 1)",
    "benches.fsh > huge: 1.50 s/iter (mean 1.51 s ± 0.01 s, min 1.49 s, max 1.52 s, 5 samples of 1)",
  ].join("\n");

  const fast = parseBenchOutputMs(out, "fast");
  const mid = parseBenchOutputMs(out, "mid");
  const slow = parseBenchOutputMs(out, "slow");
  const huge = parseBenchOutputMs(out, "huge");
  assert(fast !== undefined && Math.abs(fast! - 0.0005) < 0.00001, "fast ns");
  assert(mid !== undefined && Math.abs(mid! - 0.025) < 0.0001, "mid us");
  assert(slow !== undefined && Math.abs(slow! - 12.5) < 0.001, "slow ms");
  assert(huge !== undefined && Math.abs(huge! - 1500.0) < 0.01, "huge s");
});

test("helpOf('bisect') documents fishc bisect --bench and its flags", () => {
  assert(commandNamed("bisect") !== undefined, "bisect command registered");
  const help = helpOf("bisect") ?? "";
  assert(
    help.includes("fishc bisect --bench"),
    `missing bisect --bench in help:\n${help}`,
  );
  const flags = flagsOf("bisect");
  for (const flag of [
    "--bench",
    "--good",
    "--bad",
    "--cmd",
    "--bench-name",
    "--runs",
    "--threshold",
    "--confidence",
    "--json",
  ]) {
    assert(flags.includes(flag), `missing flag ${flag} in flagsOf('bisect')`);
  }
});
