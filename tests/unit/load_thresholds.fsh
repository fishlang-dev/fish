// Load test thresholds: parsing, evaluation across latency percentiles, error rates and check
// pass shares, summary formatting, JSON output, and nonzero exit on missed or invalid thresholds.
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { loadProgram } from "../../src/load.fsh";
import {
  countError,
  evaluateThresholds,
  parseThreshold,
  report,
  run,
  summaryJson,
  thresholdsPassed,
  type Options,
  type Summary,
} from "../../src/std/modules/load.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

function parseErr(expr: string): string {
  try {
    const _t = parseThreshold(expr);
    return "ok";
  } catch (e) {
    return e.message;
  }
}

test("parseThreshold parses k6-style latency, rate, and count expressions", () => {
  try {
    const p95 = parseThreshold("p(95)<200");
    same(p95.stat, "p", "p(95) stat");
    assert(p95.percentile === 95.0, "p(95) percentile");
    same(p95.op, "<", "p(95) op");
    assert(p95.limit === 200.0, "p(95) limit");

    const p999 = parseThreshold("  p( 99.9 ) <= 500.5  ");
    same(p999.stat, "p", "p(99.9) stat");
    assert(p999.percentile === 99.9, "p(99.9) percentile");
    same(p999.op, "<=", "p(99.9) op");
    assert(p999.limit === 500.5, "p(99.9) limit");

    const avg = parseThreshold("avg<100");
    same(avg.stat, "avg", "avg stat");
    same(avg.op, "<", "avg op");
    assert(avg.limit === 100.0, "avg limit");

    const med = parseThreshold("med<=50");
    same(med.stat, "med", "med stat");
    same(med.op, "<=", "med op");

    const min = parseThreshold("min<10");
    same(min.stat, "min", "min stat");

    const max = parseThreshold("max<1000");
    same(max.stat, "max", "max stat");

    const errRate = parseThreshold("rate<0.01");
    same(errRate.stat, "rate", "rate stat");
    same(errRate.op, "<", "rate op");
    assert(errRate.limit === 0.01, "rate limit");

    const chkRate = parseThreshold("rate>0.99");
    same(chkRate.stat, "rate", "chk rate stat");
    same(chkRate.op, ">", "chk rate op");
    assert(chkRate.limit === 0.99, "chk rate limit");

    const cnt = parseThreshold("count>=10");
    same(cnt.stat, "count", "count stat");
    same(cnt.op, ">=", "count op");
    assert(cnt.limit === 10.0, "count limit");

    const eq = parseThreshold("fails==0");
    same(eq.stat, "fails", "fails stat");
    same(eq.op, "==", "fails op");
    assert(eq.limit === 0.0, "fails limit");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("parseThreshold rejects invalid expressions with clear errors", () => {
  assert(parseErr("").includes("invalid threshold"), "empty");
  assert(parseErr("p(101)<200").includes("between 0 and 100"), "p > 100");
  assert(parseErr("p(-1)<200").includes("between 0 and 100"), "p < 0");
  assert(parseErr("p()<200").includes("invalid threshold"), "empty p()");
  assert(parseErr("p(abc)<200").includes("invalid threshold"), "non-numeric p");
  assert(
    parseErr("stdev<10").includes("unknown aggregation"),
    "unknown stat",
  );
  assert(parseErr("p(95)<fast").includes("invalid threshold"), "non-numeric limit");
  assert(parseErr("p(95)<200ms").includes("invalid threshold"), "unit suffix");
  assert(parseErr("p(95) 200").includes("invalid threshold"), "missing op");
  assert(parseErr("p(95)===200").includes("invalid threshold"), "bad op");
});

function sampleSummary(): Summary {
  return {
    durations: [10.0, 20.0, 30.0, 40.0, 100.0],
    seconds: 2.0,
    vusMax: 3,
    checks: [
      { name: "status is 200", passes: 9, fails: 1 },
      { name: "body ok", passes: 10, fails: 0 },
    ],
    errors: [{ message: "timeout", count: 1 }],
  };
}

test("evaluateThresholds evaluates latency percentiles, error rate, and check pass share", () => {
  try {
    const s = sampleSummary();
    // durations = [10, 20, 30, 40, 100]: avg=40, min=10, med=30, max=100, p(95)=88, p(99)=97.6
    // errors = 1 / 5 = 0.20
    // checks = 19 / 20 = 0.95
    const thresholds: Record<string, string[]> = {
      http_req_duration: [
        "p(50)<=30",
        "p(95)<100",
        "p(99)<90",
        "avg==40",
        "med<35",
        "min<15",
        "max<=100",
      ],
      http_req_failed: ["rate<0.25", "rate<0.10", "count==1"],
      checks: ["rate>=0.95", "rate>0.99", "passes>=19", "fails<=1"],
      iterations: ["count>4", "rate>=2.5"],
    };
    const results = evaluateThresholds(s, thresholds);

    same(`${results.length}`, "16", "result count");
    // Latency
    assert(results[0]!.passed, "p(50)<=30");
    assert(results[1]!.passed, "p(95)<100");
    assert(!results[2]!.passed, "p(99)<90 should fail (actual 97.6)");
    assert(results[3]!.passed, "avg==40");
    assert(results[4]!.passed, "med<35");
    assert(results[5]!.passed, "min<15");
    assert(results[6]!.passed, "max<=100");
    // Errors
    assert(results[7]!.passed, "error rate<0.25");
    assert(!results[8]!.passed, "error rate<0.10 should fail (actual 0.2)");
    assert(results[9]!.passed, "error count==1");
    // Checks
    assert(results[10]!.passed, "checks rate>=0.95");
    assert(!results[11]!.passed, "checks rate>0.99 should fail (actual 0.95)");
    assert(results[12]!.passed, "checks passes>=19");
    assert(results[13]!.passed, "checks fails<=1");
    // Iterations
    assert(results[14]!.passed, "iterations count>4");
    assert(results[15]!.passed, "iterations rate>=2.5");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("evaluateThresholds rejects unknown metrics and incompatible stats", () => {
  const s = sampleSummary();
  const errFor = (thresholds: Record<string, string[]>): string => {
    try {
      const _r = evaluateThresholds(s, thresholds);
      return "ok";
    } catch (e) {
      return e.message;
    }
  };
  assert(
    errFor({ mystery_metric: ["rate<0.1"] }).includes("unknown threshold metric"),
    "unknown metric",
  );
  assert(
    errFor({ http_req_duration: ["rate<0.1"] }).includes("latency metrics support"),
    "rate on latency",
  );
  assert(
    errFor({ errors: ["p(95)<10"] }).includes("error metrics support"),
    "percentile on errors",
  );
  assert(
    errFor({ checks: ["avg<1"] }).includes("checks support"),
    "avg on checks",
  );
});

test("evaluateThresholds handles empty checks and panic-only errors safely", () => {
  try {
    const emptyChecks: Summary = {
      durations: [5.0, 6.0],
      seconds: 1.0,
      vusMax: 1,
      checks: [],
      errors: [],
    };
    const t1: Record<string, string[]> = {
      checks: ["rate>0.99"],
      errors: ["rate<0.01"],
    };
    const r1 = evaluateThresholds(emptyChecks, t1);
    assert(!r1[0]!.passed, "0 checks should fail rate>0.99");
    assert(r1[1]!.passed, "0 errors should pass rate<0.01");

    const panicOnly: Summary = {
      durations: [],
      seconds: 1.0,
      vusMax: 2,
      checks: [],
      errors: [{ message: "boom", count: 2 }],
    };
    const t2: Record<string, string[]> = {
      errors: ["rate<0.01", "count==2"],
    };
    const r2 = evaluateThresholds(panicOnly, t2);
    assert(!r2[0]!.passed, "panic-only errors have rate 1.0");
    assert(r2[1]!.passed, "panic-only count is 2");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("report and summaryJson include threshold pass/fail details", () => {
  try {
    let s = sampleSummary();
    // Without thresholds, report has no thresholds section.
    const without = report(s);
    assert(!without.includes("thresholds"), without);
    assert(thresholdsPassed(s), "no thresholds means passed");

    const tReport: Record<string, string[]> = {
      iteration_duration: ["p(95)<100"],
      errors: ["rate<0.01"],
      checks: ["rate>=0.95"],
    };
    s.thresholds = evaluateThresholds(s, tReport);
    assert(!thresholdsPassed(s), "one missed threshold means failed");

    const text = report(s);
    assert(text.includes("thresholds..............: 2 met, 1 missed"), text);
    assert(text.includes("ok iteration_duration: p(95)<100"), text);
    assert(text.includes("FAIL errors: rate<0.01"), text);
    assert(text.includes("ok checks: rate>=0.95"), text);

    const raw = summaryJson(s);
    type ParsedJson = {
      passed: boolean;
      vus_max: i64;
      iterations: { count: i64; rate: f64 };
      iteration_duration: {
        avg: f64;
        min: f64;
        med: f64;
        max: f64;
        p90: f64;
        p95: f64;
        p99: f64;
      };
      checks: { passes: i64; fails: i64; rate: f64 };
      errors: { count: i64; rate: f64 };
      thresholds: {
        metric: string;
        expression: string;
        passed: boolean;
        actual: f64;
        limit: f64;
      }[];
    };
    const parsed = JSON.parse<ParsedJson>(raw);
    assert(!parsed.passed, "json passed is false");
    same(`${parsed.vus_max}`, "3", "json vus_max");
    same(`${parsed.iterations.count}`, "5", "json iterations count");
    assert(parsed.iteration_duration.avg === 40.0, "json avg");
    assert(parsed.iteration_duration.med === 30.0, "json med");
    same(`${parsed.checks.passes}`, "19", "json check passes");
    same(`${parsed.checks.fails}`, "1", "json check fails");
    same(`${parsed.errors.count}`, "1", "json error count");
    same(`${parsed.thresholds.length}`, "3", "json threshold count");
    assert(parsed.thresholds[0]!.passed, "json threshold 0 passed");
    assert(!parsed.thresholds[1]!.passed, "json threshold 1 missed");
    same(parsed.thresholds[1]!.metric, "errors", "json threshold 1 metric");
    same(
      parsed.thresholds[1]!.expression,
      "rate<0.01",
      "json threshold 1 expression",
    );
    assert(parsed.thresholds[2]!.passed, "json threshold 2 passed");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("run evaluates options.thresholds and rejects invalid thresholds up front", async () => {
  try {
    const passThresholds: Record<string, string[]> = {
      iteration_duration: ["p(95)<5000"],
      errors: ["rate<0.01"],
    };
    const passOpts: Options = { vus: 2, thresholds: passThresholds };
    const passedSummary = await run(passOpts, async () => {
      await sleep(1);
    });
    assert(thresholdsPassed(passedSummary), "run passing thresholds");
    assert(
      passedSummary.thresholds !== undefined &&
        passedSummary.thresholds!.length === 2,
      "two threshold results",
    );

    const failThresholds: Record<string, string[]> = {
      errors: ["rate<0.01"],
    };
    const failOpts: Options = { vus: 2, thresholds: failThresholds };
    const failedSummary = await run(failOpts, async () => {
      countError("boom");
    });
    assert(!thresholdsPassed(failedSummary), "run failing thresholds");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }

  const ran = shared({ n: new Atomic(0) });
  const seen = ran.clone();
  let errMsg = "";
  try {
    const badThresholds: Record<string, string[]> = {
      http_req_duration: ["bad_expr"],
    };
    const badOpts: Options = { vus: 1, thresholds: badThresholds };
    const _s = await run(badOpts, async () => {
      seen.n.add(1);
    });
  } catch (e) {
    errMsg = e.message;
  }
  assert(ran.n.load() === 0, "invalid threshold must fail before running iterations");
  assert(errMsg.includes("invalid threshold"), errMsg);
});

test("loadProgram writes JSON output when given a path and exits nonzero on missed thresholds", () => {
  const program = loadProgram("./s.fsh", {
    options: true,
    setup: undefined,
    iteration: { async: true, params: 0, throws: false },
  });
  assert(program.includes("summaryJson"), program);
  assert(program.includes("thresholdsPassed"), program);
  assert(program.includes("writeFileSync(outPath, summaryJson(summary)"), program);
  assert(program.includes("if (!thresholdsPassed(summary)) process.exit(1);"), program);
});

test(
  "driver exits nonzero on missed threshold and still writes JSON artifact",
  () => {
    const dir = scratch("fish-load-thresh-");
    const modPath = join(process.cwd(), "../../src/std/modules/load.fsh");
    const driver = `import { mkdirSync, writeFileSync } from "std:fs";
import { dirname } from "std:path";
import { countError, report, run, summaryJson, thresholdsPassed, type Options } from "./load_mod.fsh";

async function main(): Promise<void> {
  try {
    const args = process.argv.slice(2);
    const mode = args.length > 0 ? args[0]! : "pass";
    const jsonOut = args.length > 1 ? args[1]! : "";
    let thresholds: Record<string, string[]> = {
      errors: ["rate<0.01"],
      iteration_duration: ["p(95)<5000"],
    };
    if (mode === "bad") thresholds = { http_req_duration: ["p(200)<10"] };
    const opts: Options = { vus: 2, thresholds: thresholds };
    const summary = await run(opts, async () => {
      if (mode === "fail") countError("downstream 503");
    });
    console.log(report(summary));
    if (jsonOut.length > 0) {
      const d = dirname(jsonOut);
      if (d.length > 0 && d !== ".") mkdirSync(d, { recursive: true });
      writeFileSync(jsonOut, summaryJson(summary) + "\\n");
    }
    if (!thresholdsPassed(summary)) process.exit(1);
  } catch (e) {
    console.error("fishc load: " + e.message);
    process.exit(1);
  }
}
`;
    try {
      writeFileSync(join(dir, "load_mod.fsh"), readFileSync(modPath, "utf8"));
      writeFileSync(join(dir, "driver.fsh"), driver);
    } catch (e) {
      assert(false, `can't write driver: ${e.message}`);
    }

    const passJson = join(dir, "out", "pass.json");
    const ok = fishc(dir, ["run", "driver.fsh", "--", "pass", passJson]);
    assert(ok.code === 0, `pass exit ${ok.code}\n${ok.out}\n${ok.err}`);
    assert(ok.out.includes("thresholds..............: 2 met, 0 missed"), ok.out);
    assert(existsSync(passJson), "pass.json should exist");
    try {
      const passContent = readFileSync(passJson, "utf8");
      assert(passContent.includes(`"passed":true`), passContent);
    } catch (e) {
      assert(false, `can't read pass.json: ${e.message}`);
    }

    const failJson = join(dir, "out", "fail.json");
    const missed = fishc(dir, ["run", "driver.fsh", "--", "fail", failJson]);
    assert(missed.code !== 0, `expected nonzero exit, got ${missed.code}\n${missed.out}`);
    assert(missed.out.includes("1 met, 1 missed"), missed.out);
    assert(missed.out.includes("FAIL errors: rate<0.01"), missed.out);
    assert(existsSync(failJson), "fail.json should still be written on missed threshold");
    try {
      const failContent = readFileSync(failJson, "utf8");
      assert(failContent.includes(`"passed":false`), failContent);
      assert(failContent.includes(`"expression":"rate<0.01"`), failContent);
    } catch (e) {
      assert(false, `can't read fail.json: ${e.message}`);
    }

    const bad = fishc(dir, ["run", "driver.fsh", "--", "bad"]);
    assert(bad.code !== 0, `expected nonzero exit on bad threshold, got ${bad.code}`);
    assert(bad.err.includes("fishc load: invalid threshold"), bad.err);

    removed(dir);
  },
  { timeout: 300_000 },
);
