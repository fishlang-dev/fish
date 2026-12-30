// `fishc compare --time`: median math, `/usr/bin/time` peak RSS parsing, table formatting,
// CLI flag exposure, and end-to-end timed comparison of a real TS/Fish pair under Bun and Fish.
import { which } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { flagsOf, usageOf } from "../../src/commands.fsh";
import {
  executeCompare,
  formatMemory,
  formatMemoryRatio,
  formatSpeedup,
  formatWallMs,
  medianF64,
  medianI64,
  parsePeakRss,
  summarizeTiming,
  timeFlag,
  timingReport,
  type TimedSample,
} from "../../src/compare.fsh";
import { fishcPath, removed, same, scratch } from "./support.fsh";

test("medianF64 and medianI64 handle odd, even, unsorted, and missing values", () => {
  const emptyF: f64[] = [];
  const emptyI: i64[] = [];
  assert(medianF64(emptyF) === 0, "empty f64 median is 0");
  assert(medianF64([42.5]) === 42.5, "single f64");
  assert(medianF64([30.0, 10.0, 20.0]) === 20.0, "odd unsorted f64");
  assert(medianF64([40.0, 10.0, 30.0, 20.0]) === 25.0, "even unsorted f64");

  assert(medianI64(emptyI) === -1, "empty i64 median is -1");
  assert(medianI64([-1, -1]) === -1, "all missing i64 median is -1");
  assert(medianI64([300, 100, 200]) === 200, "odd unsorted i64");
  assert(medianI64([400, 100, 300, 200]) === 250, "even unsorted i64");
  assert(
    medianI64([-1, 500, 100, -1, 300]) === 300,
    "missing RSS entries are ignored",
  );
});

test("parsePeakRss parses macOS -l bytes and Linux -v kbytes", () => {
  same(timeFlag("darwin"), "-l", "macOS time flag");
  same(timeFlag("linux"), "-v", "Linux time flag");

  const macOutput =
    "        0.04 real         0.02 user         0.01 sys\n" +
    "            39845888  maximum resident set size\n" +
    "                   0  average shared memory size\n" +
    "            15568400  peak memory footprint\n";
  assert(
    parsePeakRss("darwin", macOutput) === 39845888,
    "macOS peak RSS in bytes",
  );

  const linuxOutput =
    '\tCommand being timed: "bun run prog.ts"\n' +
    "\tUser time (seconds): 0.02\n" +
    "\tSystem time (seconds): 0.01\n" +
    "\tElapsed (wall clock) time (h:mm:ss or m:ss): 0:00.04\n" +
    "\tMaximum resident set size (kbytes): 38912\n";
  assert(
    parsePeakRss("linux", linuxOutput) === 38912 * 1024,
    "Linux peak RSS converted from kbytes to bytes",
  );

  assert(parsePeakRss("darwin", "no metrics here") === -1, "missing macOS RSS");
  assert(parsePeakRss("linux", "no metrics here") === -1, "missing Linux RSS");
});

test("wall time, memory, ratio, and timing table formatting", () => {
  same(formatWallMs(42.34), "42.3 ms", "sub-second wall time");
  same(formatWallMs(1250.0), "1.25 s", "second-scale wall time");

  same(formatMemory(-1), "n/a", "missing memory");
  same(formatMemory(512), "512 B", "bytes memory");
  same(formatMemory(2048), "2.0 KB", "kilobytes memory");
  same(formatMemory(39845888), "38.0 MB", "megabytes memory");

  same(formatSpeedup(40.0, 10.0), "4.00x faster", "faster speedup");
  same(formatSpeedup(10.0, 25.0), "2.50x slower", "slower speedup");
  same(formatSpeedup(0.0, 10.0), "n/a", "zero speedup");

  same(
    formatMemoryRatio(40 * 1048576, 2 * 1048576),
    "20.00x less",
    "less memory",
  );
  same(
    formatMemoryRatio(2 * 1048576, 5 * 1048576),
    "2.50x more",
    "more memory",
  );
  same(formatMemoryRatio(-1, 2048), "n/a", "unavailable memory ratio");

  const origSamples: TimedSample[] = [
    { wallMs: 40.0, peakRssBytes: 40 * 1048576 },
    { wallMs: 50.0, peakRssBytes: 42 * 1048576 },
    { wallMs: 30.0, peakRssBytes: 38 * 1048576 },
  ];
  const portSamples: TimedSample[] = [
    { wallMs: 5.0, peakRssBytes: 2 * 1048576 },
    { wallMs: 3.0, peakRssBytes: 2 * 1048576 },
    { wallMs: 4.0, peakRssBytes: 2 * 1048576 },
  ];
  const summary = summarizeTiming(origSamples, portSamples);
  assert(summary.runs === 3, "run count");
  assert(summary.originalWallMs === 40.0, "original median wall time");
  assert(summary.portWallMs === 4.0, "port median wall time");
  assert(
    summary.originalPeakRssBytes === 40 * 1048576,
    "original median peak RSS",
  );
  assert(summary.portPeakRssBytes === 2 * 1048576, "port median peak RSS");

  const table = timingReport(summary);
  same(
    table,
    "timing (median of 3 runs):\n" +
      "  metric        original (Bun)     port (Fish)  comparison\n" +
      "  wall time            40.0 ms          4.0 ms  10.00x faster\n" +
      "  peak memory          40.0 MB          2.0 MB  20.00x less\n",
    "formatted timing table",
  );
});

test("compare command documents --time, --runs, --release, and --json", () => {
  const flags = flagsOf("compare");
  assert(flags.includes("--time"), "compare has --time");
  assert(flags.includes("--runs"), "compare has --runs");
  assert(flags.includes("--release"), "compare has --release");
  assert(flags.includes("--json"), "compare has --json");
  assert(usageOf("compare").includes("--time"), "usage mentions --time");
});

test(
  "executeCompare --time runs a real TS and Fish pair under Bun and Fish",
  () => {
    if (which("bun") === null) return;
    const dir = scratch("fish-compare-time-");
    const orig = join(dir, "sum.ts");
    const port = join(dir, "sum.fsh");
    const bad = join(dir, "bad.fsh");
    try {
      writeFileSync(
        orig,
        "const n = Number(process.argv[2] ?? '1000');\nlet s = 0;\nfor (let i = 1; i <= n; i++) s += i;\nconsole.log(s);\n",
      );
      writeFileSync(
        port,
        'function main(): void {\n  const arg = process.argv.length > 2 ? process.argv[2]! : "1000";\n  const n: i64 = (parseFloat(arg) ?? 1000) as i64;\n  let s: i64 = 0;\n  for (let i: i64 = 1; i <= n; i++) s += i;\n  console.log(`${s}`);\n}\n',
      );
      writeFileSync(
        bad,
        'function main(): void {\n  console.log("wrong");\n}\n',
      );
      const noInput: u8[] = [];
      const res = executeCompare(
        orig,
        port,
        ["5000"],
        { time: true, runs: 3, release: true, json: false },
        fishcPath(),
        noInput.clone(),
      );
      assert(res.code === 0, `expected exit 0, got ${res.code}: ${res.error}`);
      assert(res.same, "outputs should match");
      assert(
        res.output.includes("the port matches the original"),
        `missing match verdict:\n${res.output}`,
      );
      assert(
        res.output.includes("timing (median of 3 runs):"),
        `missing timing header:\n${res.output}`,
      );
      assert(
        res.output.includes("wall time") && res.output.includes("peak memory"),
        `missing metric rows:\n${res.output}`,
      );
      assert(res.timing !== undefined, "timing summary returned");
      const t = res.timing!;
      assert(t.runs === 3, "3 runs recorded");
      assert(t.originalWallMs > 0, "positive original wall time");
      assert(t.portWallMs > 0, "positive port wall time");
      if (process.platform === "darwin" || process.platform === "linux") {
        assert(
          t.originalPeakRssBytes > 0,
          `expected positive original peak RSS, got ${t.originalPeakRssBytes}`,
        );
        assert(
          t.portPeakRssBytes > 0,
          `expected positive port peak RSS, got ${t.portPeakRssBytes}`,
        );
      }

      const jsonRes = executeCompare(
        orig,
        port,
        ["5000"],
        { time: true, runs: 2, release: true, json: true },
        fishcPath(),
        noInput.clone(),
      );
      assert(jsonRes.code === 0, `json exit 0, got ${jsonRes.code}`);
      assert(
        jsonRes.output.includes('"same":true') &&
          jsonRes.output.includes('"runs":2') &&
          jsonRes.output.includes('"originalWallMs":') &&
          jsonRes.output.includes('"originalPeakRssBytes":'),
        `unexpected JSON output:\n${jsonRes.output}`,
      );

      const diffRes = executeCompare(
        orig,
        bad,
        ["5000"],
        { time: true, runs: 2, release: false, json: false },
        fishcPath(),
        noInput,
      );
      assert(
        diffRes.code === 1,
        `differing pair must exit 1, got ${diffRes.code}`,
      );
      assert(!diffRes.same, "differing pair must report same=false");
      assert(
        diffRes.output.includes("the port differs from the original in stdout"),
        `missing diff verdict:\n${diffRes.output}`,
      );
      assert(
        diffRes.output.includes("timing (median of 2 runs):"),
        `differing pair should still print timing table:\n${diffRes.output}`,
      );
    } catch (e) {
      assert(false, `executeCompare threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
