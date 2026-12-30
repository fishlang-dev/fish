// node:perf_hooks: performance, PerformanceObserver, createHistogram and monitorEventLoopDelay,
// compiled with this tree's compiler and C runtime and run with FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-perf-hooks-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), file, out))
      warnings.push(formatError(w, file, src, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  if (warnings.length > 0) {
    removed(dir);
    same(warnings.join("\n"), "", `${name} build warnings`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

test(
  "node:perf_hooks performance marks, measures, entries and timerify",
  () => {
    const out = runProgram(
      "performance",
      `import { performance as perfNode, PerformanceEntry } from "node:perf_hooks";
import { performance as perfBare } from "perf_hooks";
import { performance as perfStd } from "std:perf_hooks";

function main(): void {
  assert(perfNode.now() >= 0.0, "now >= 0");
  assert(perfNode.timeOrigin > 1.7e12, "timeOrigin is unix ms");

  const m1: PerformanceEntry = perfNode.mark("start", { startTime: 10.0 });
  const m2 = perfBare.mark("end", { startTime: 35.0 });
  assert(m1.name === "start" && m1.entryType === "mark" && m1.startTime === 10.0 && m1.duration === 0.0, "m1");
  assert(m2.name === "end" && m2.startTime === 35.0, "m2");

  const meas = perfStd.measure("span", "start", "end");
  assert(meas.name === "span" && meas.entryType === "measure", "meas meta");
  assert(meas.startTime === 10.0 && meas.duration === 25.0, "meas duration");

  // Shared with global performance
  assert(performance.getEntriesByType("mark").length === 2, "global sees marks");
  assert(perfNode.getEntriesByName("span", "measure").length === 1, "by name and type");
  assert(perfNode.getEntriesByName("span", "mark").length === 0, "wrong type empty");

  const wrapped = perfNode.timerify((): i64 => {
    let s: i64 = 0;
    for (let i: i64 = 0; i < 1000; i++) s += i;
    return s;
  }, "sum1000");
  const res = wrapped();
  assert(res === 499500, "timerify return value");
  const fns = perfNode.getEntriesByType("function");
  assert(fns.length === 1 && fns[0].name === "sum1000" && fns[0].duration >= 0.0, "function entry");

  perfNode.clearMarks("start");
  assert(perfNode.getEntriesByType("mark").length === 1, "clearMarks by name");
  perfNode.clearMarks();
  assert(perfNode.getEntriesByType("mark").length === 0, "clearMarks all");
  perfNode.clearMeasures();
  assert(perfNode.getEntriesByType("measure").length === 0, "clearMeasures all");
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "performance stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:perf_hooks PerformanceObserver live, buffered, takeRecords and disconnect",
  () => {
    const out = runProgram(
      "observer",
      `import {
  performance,
  PerformanceObserver,
  type PerformanceObserverEntryList,
} from "node:perf_hooks";

function main(): void {
  performance.mark("pre1", { startTime: 1.0 });
  performance.mark("pre2", { startTime: 2.0 });

  const bufferedNames = shared({ items: new Lock<string[]>([]) });
  const bufSink = bufferedNames.clone();
  const bufObs = new PerformanceObserver(
    move (list: PerformanceObserverEntryList) => {
      bufSink.items.update((arr) => {
        for (const e of list.getEntriesByType("mark")) {
          arr.push(e.name);
        }
      });
    },
  );
  bufObs.observe({ type: "mark", buffered: true });
  const bufGot = bufferedNames.items.update((arr): string => arr.join(","));
  assert(bufGot === "pre1,pre2", "buffered delivery: " + bufGot);

  const liveNames = shared({ items: new Lock<string[]>([]) });
  const liveSink = liveNames.clone();
  const drainedNames = shared({ items: new Lock<string[]>([]) });
  const drainSink = drainedNames.clone();
  const liveObs = new PerformanceObserver(
    move (list, obs) => {
      let shouldStop = false;
      let shouldTriggerNested = false;
      liveSink.items.update((arr) => {
        for (const e of list.getEntries()) {
          arr.push(e.entryType + ":" + e.name);
          if (e.name === "a") shouldTriggerNested = true;
          if (e.name === "stop") shouldStop = true;
        }
      });
      if (shouldTriggerNested) {
        performance.mark("nested", { startTime: 6.0 });
        const pending = obs.takeRecords();
        drainSink.items.update((arr) => {
          for (const e of pending) arr.push(e.name);
        });
      }
      if (shouldStop) obs.disconnect();
    },
  );
  liveObs.observe({ entryTypes: ["mark", "measure"] });

  performance.mark("a", { startTime: 5.0 });
  performance.measure("m", { start: 5.0, end: 15.0 });
  // Already-delivered entries are not retained in takeRecords()
  assert(liveObs.takeRecords().length === 0, "takeRecords empty after delivery");
  const drainedGot = drainedNames.items.update((arr): string => arr.join(","));
  assert(drainedGot === "nested", "takeRecords drained pending nested mark: " + drainedGot);

  // Trigger self-disconnect inside callback
  performance.mark("stop", { startTime: 20.0 });
  performance.mark("after_stop", { startTime: 25.0 });
  const liveGot = liveNames.items.update((arr): string => arr.join(","));
  assert(
    liveGot === "mark:a,measure:m,mark:stop",
    "live names after self-disconnect: " + liveGot,
  );

  // Re-observing after disconnect works cleanly (callback restored, no leak)
  liveObs.observe({ type: "mark" });
  performance.mark("resumed", { startTime: 26.0 });
  liveObs.disconnect();
  const resumedGot = liveNames.items.update((arr): string => arr.join(","));
  assert(
    resumedGot === "mark:a,measure:m,mark:stop,mark:resumed",
    "re-observe after disconnect: " + resumedGot,
  );

  // Buffered observer also received live marks until disconnected
  bufObs.disconnect();
  const countBefore = bufferedNames.items.update((arr): usize => arr.length);
  performance.mark("ignored", { startTime: 30.0 });
  const countAfter = bufferedNames.items.update((arr): usize => arr.length);
  assert(countAfter === countBefore, "disconnected observer stops receiving");

  // Observing timerify function entries
  const fnSeen = shared({ items: new Lock<string[]>([]) });
  const fnSink = fnSeen.clone();
  const fnObs = new PerformanceObserver(
    move (list) => {
      fnSink.items.update((arr) => {
        for (const e of list.getEntriesByName("myJob", "function"))
          arr.push(e.name);
      });
    },
  );
  fnObs.observe({ type: "function" });
  const job = performance.timerify(() => 42, "myJob");
  assert(job() === 42, "job result");
  const fnGot = fnSeen.items.update((arr): string => arr.join(","));
  assert(fnGot === "myJob", "function observer saw myJob");
  fnObs.disconnect();

  console.log("ok");
}
`,
    );
    same(out, "ok\n", "observer stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:perf_hooks createHistogram stats, percentiles, add, reset and bounds",
  () => {
    const out = runProgram(
      "histogram",
      `import { createHistogram } from "node:perf_hooks";

function main(): void throws RangeError {
  const h = createHistogram({ lowest: 1, highest: 100000000, figures: 3 });
  assert(h.count === 0, "empty count");
  assert(h.exceeds === 0, "empty exceeds");
  assert(h.min === 9223372036854775807, "empty min");
  assert(h.max === 0, "empty max");
  assert(Number.isNaN(h.mean), "empty mean is NaN");
  assert(Number.isNaN(h.stddev), "empty stddev is NaN");
  assert(h.percentile(50.0) === 0, "empty percentile");

  for (let i: i64 = 1; i <= 100; i++) h.record(i);
  assert(h.count === 100, "count 100");
  assert(h.min === 1, "min 1");
  assert(h.max === 100, "max 100");
  assert(Math.abs(h.mean - 50.5) < 1e-9, "mean 50.5");
  assert(Math.abs(h.stddev - 28.86607004772212) < 1e-6, "stddev");
  assert(h.percentile(50.0) === 50, "p50");
  assert(h.percentile(90.0) === 90, "p90");
  assert(h.percentile(99.0) === 99, "p99");
  assert(h.percentile(100.0) === 100, "p100");

  const pcts = h.percentiles;
  assert(pcts.get(0.0) === 1, "percentiles 0");
  assert(pcts.get(100.0) === 100, "percentiles 100");

  // Exceeds highest
  h.record(200000000);
  assert(h.exceeds === 1 && h.count === 100, "exceeds counted without incrementing count");

  // Large values across buckets (HDR 3-sig-fig accuracy)
  const big = createHistogram({ lowest: 1, highest: 1000000000, figures: 3 });
  big.record(10000000);
  big.record(20000000);
  big.record(30000000);
  const p50Big = big.percentile(50.0);
  assert(Math.abs((p50Big - 20000000) as f64) <= 20000.0, "HDR 3-fig accuracy on 20M");

  // add() combining two histograms
  const h1 = createHistogram({ lowest: 1, highest: 1000, figures: 3 });
  const h2 = createHistogram({ lowest: 1, highest: 5000, figures: 3 });
  h1.record(10);
  h1.record(20);
  h2.record(30);
  h2.record(40);
  h2.record(2000);
  const discarded = h1.add(h2);
  assert(discarded === 1.0, "discarded value above h1.highest");
  assert(h1.count === 4, "merged count");
  assert(h1.exceeds === 1, "merged exceeds");
  assert(h1.min === 10 && h1.max === 40, "merged min/max");
  assert(Math.abs(h1.mean - 25.0) < 1e-6, "merged mean");

  // recordDelta()
  const dh = createHistogram();
  const d0 = dh.recordDelta();
  assert(d0 === 0 && dh.count === 0, "first recordDelta sets baseline");
  let spin: i64 = 0;
  for (let i: i64 = 0; i < 10000; i++) spin += i;
  const d1 = dh.recordDelta();
  assert(d1 >= 1 && dh.count === 1 && spin > 0, "second recordDelta records positive ns");

  // reset()
  h.reset();
  assert(h.count === 0 && h.exceeds === 0 && h.max === 0 && Number.isNaN(h.mean), "reset clears");

  // Invalid arguments throw RangeError
  let threw = 0;
  try { createHistogram({ lowest: 0 }); } catch (e) { if (e instanceof RangeError) threw++; }
  try { createHistogram({ lowest: 10, highest: 15 }); } catch (e) { if (e instanceof RangeError) threw++; }
  try { createHistogram({ lowest: 4611686018427387904, highest: 9223372036854775807 }); } catch (e) { if (e instanceof RangeError) threw++; }
  try { createHistogram({ figures: 0 }); } catch (e) { if (e instanceof RangeError) threw++; }
  try { createHistogram({ figures: 6 }); } catch (e) { if (e instanceof RangeError) threw++; }
  try { h.record(0); } catch (e) { if (e instanceof RangeError) threw++; }
  try { h.record(-5); } catch (e) { if (e instanceof RangeError) threw++; }
  try { h.percentile(0.0); } catch (e) { if (e instanceof RangeError) threw++; }
  try { h.percentile(101.0); } catch (e) { if (e instanceof RangeError) threw++; }
  try { h.percentile(0.0 / 0.0); } catch (e) { if (e instanceof RangeError) threw++; }
  assert(threw === 10, "all 10 RangeErrors thrown, got " + String(threw));

  console.log("ok");
}
`,
    );
    same(out, "ok\n", "histogram stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:perf_hooks monitorEventLoopDelay measures per-worker scheduler delay",
  () => {
    const out = runProgram(
      "event_loop_delay",
      `import { monitorEventLoopDelay, performance } from "node:perf_hooks";

function busySpin(ms: f64): void {
  const end = performance.now() + ms;
  while (performance.now() < end) {}
}

async function main(): Promise<void> throws RangeError {
  let threw = 0;
  try {
    monitorEventLoopDelay({ resolution: 0 });
  } catch (e) {
    if (e instanceof RangeError) threw++;
  }
  try {
    monitorEventLoopDelay({ resolution: 2147483648 });
  } catch (e) {
    if (e instanceof RangeError) threw++;
  }
  assert(threw === 2, "invalid resolution throws RangeError");

  const h = monitorEventLoopDelay({ resolution: 10 });
  assert(h.disable() === false, "disable when already disabled returns false");
  assert(h.enable() === true, "enable transitions to enabled");
  assert(h.enable() === false, "enable when already enabled returns false");

  // Block the current worker synchronously for ~25ms, then yield via sleep so the worker
  // completes the poll and publishes the delay sample.
  busySpin(25.0);
  await sleep(15);

  assert(h.count >= 1, "recorded at least one scheduler delay sample, got " + String(h.count));
  assert(h.min >= 1, "min >= 1ns");
  assert(h.max >= 15000000, "max reflects ~25ms stall (>= 15ms), got " + String(h.max));
  assert(h.mean > 0.0, "mean > 0");
  assert(h.percentile(99.0) >= h.min, "p99 >= min");

  assert(h.disable() === true, "disable transitions to disabled");
  assert(h.disable() === false, "second disable returns false");

  const countAfterDisable = h.count;
  busySpin(15.0);
  await sleep(10);
  assert(h.count === countAfterDisable, "disabled monitor records no new samples");

  h.reset();
  assert(h.count === 0 && h.max === 0 && Number.isNaN(h.mean), "reset clears monitor histogram");

  console.log("ok");
}
`,
    );
    same(out, "ok\n", "event_loop_delay stdout");
  },
  { timeout: 120_000 },
);
