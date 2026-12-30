// `fishc compare`: a TypeScript program run under Bun beside its Fish port, given the same
// arguments, stdin and environment, and their stdout, stderr and exit codes compared. With
// `--time`, both run several times and their median wall time and peak memory are reported
// beside the output comparison.
import { spawnSync, which } from "std:child_process";
import { existsSync, readFileSync, rmSync } from "std:fs";
import { join } from "std:path";
import { scratchDir } from "./objectcache.fsh";

// What one run printed and how it ended: an exit code, or the signal that ended it.
export type Outcome = { stdout: string; stderr: string; exit: string };

export type Comparison = { same: boolean; report: string };

export type CompareOptions = {
  time: boolean;
  runs: usize;
  release: boolean;
  json: boolean;
};

export type TimedSample = {
  wallMs: f64;
  peakRssBytes: i64;
};

export type TimingSummary = {
  runs: usize;
  originalWallMs: f64;
  portWallMs: f64;
  originalPeakRssBytes: i64;
  portPeakRssBytes: i64;
  originalSamples: TimedSample[];
  portSamples: TimedSample[];
};

export type CompareResult = {
  code: i64;
  output: string;
  error: string;
  same: boolean;
  timing: TimingSummary | undefined;
};

type CompareJson = {
  same: boolean;
  original: Outcome;
  port: Outcome;
};

type CompareTimedJson = {
  same: boolean;
  original: Outcome;
  port: Outcome;
  timing: {
    runs: usize;
    originalWallMs: f64;
    portWallMs: f64;
    speedup: f64;
    originalPeakRssBytes: i64;
    portPeakRssBytes: i64;
    memoryRatio: f64;
    originalSamples: TimedSample[];
    portSamples: TimedSample[];
  };
};

// The flag that makes this OS's /usr/bin/time report peak memory.
export function timeFlag(platform: string): string {
  return platform === "linux" ? "-v" : "-l";
}

// Peak resident set size in bytes from /usr/bin/time's output, or -1 if absent.
// macOS's `-l` reports bytes; GNU time's `-v` on Linux reports kilobytes.
export function parsePeakRss(platform: string, text: string): i64 {
  if (platform === "linux") {
    const m = /Maximum resident set size \(kbytes\):\s*(\d+)/.exec(text);
    if (m === null) return -1;
    const kb = parseFloat(m![1]!) ?? -1;
    return kb < 0 ? -1 : ((kb * 1024) as i64);
  }
  const m = /(\d+)\s+maximum resident set size/.exec(text);
  if (m === null) return -1;
  const bytes = parseFloat(m![1]!) ?? -1;
  return bytes < 0 ? -1 : (bytes as i64);
}

export function medianF64(values: Ref<f64[]>): f64 {
  if (values.length === 0) return 0;
  let sorted: f64[] = [];
  for (const v of values) sorted.push(v);
  sorted.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  const mid: usize = sorted.length / 2;
  if (sorted.length % 2 === 1) return sorted[mid]!;
  return (sorted[mid - 1]! + sorted[mid]!) / 2;
}

export function medianI64(values: Ref<i64[]>): i64 {
  let valid: i64[] = [];
  for (const v of values) if (v >= 0) valid.push(v);
  if (valid.length === 0) return -1;
  valid.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  const mid: usize = valid.length / 2;
  if (valid.length % 2 === 1) return valid[mid]!;
  return (valid[mid - 1]! + valid[mid]!) / 2;
}

export function formatWallMs(ms: f64): string {
  if (ms >= 1000) return `${(ms / 1000).toFixed(2)} s`;
  return `${ms.toFixed(1)} ms`;
}

export function formatMemory(bytes: i64): string {
  if (bytes < 0) return "n/a";
  if (bytes >= 1048576) return `${((bytes as f64) / 1048576).toFixed(1)} MB`;
  if (bytes >= 1024) return `${((bytes as f64) / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

export function formatSpeedup(originalMs: f64, portMs: f64): string {
  if (originalMs <= 0 || portMs <= 0) return "n/a";
  const ratio = originalMs / portMs;
  if (ratio >= 1.0) return `${ratio.toFixed(2)}x faster`;
  return `${(1.0 / ratio).toFixed(2)}x slower`;
}

export function formatMemoryRatio(originalBytes: i64, portBytes: i64): string {
  if (originalBytes <= 0 || portBytes <= 0) return "n/a";
  const ratio = (originalBytes as f64) / (portBytes as f64);
  if (ratio >= 1.0) return `${ratio.toFixed(2)}x less`;
  return `${(1.0 / ratio).toFixed(2)}x more`;
}

export function summarizeTiming(
  originalSamples: TimedSample[],
  portSamples: TimedSample[],
): TimingSummary {
  let origWall: f64[] = [];
  let portWall: f64[] = [];
  let origRss: i64[] = [];
  let portRss: i64[] = [];
  for (const s of originalSamples) {
    origWall.push(s.wallMs);
    origRss.push(s.peakRssBytes);
  }
  for (const s of portSamples) {
    portWall.push(s.wallMs);
    portRss.push(s.peakRssBytes);
  }
  return {
    runs: originalSamples.length,
    originalWallMs: medianF64(origWall),
    portWallMs: medianF64(portWall),
    originalPeakRssBytes: medianI64(origRss),
    portPeakRssBytes: medianI64(portRss),
    originalSamples,
    portSamples,
  };
}

export function timingReport(summary: Ref<TimingSummary>): string {
  const runsLabel = summary.runs === 1 ? "1 run" : `${summary.runs} runs`;
  const origWall = formatWallMs(summary.originalWallMs);
  const portWall = formatWallMs(summary.portWallMs);
  const speedup = formatSpeedup(summary.originalWallMs, summary.portWallMs);
  const origMem = formatMemory(summary.originalPeakRssBytes);
  const portMem = formatMemory(summary.portPeakRssBytes);
  const memRatio = formatMemoryRatio(
    summary.originalPeakRssBytes,
    summary.portPeakRssBytes,
  );
  const row = (a: string, b: string, c: string, d: string): string =>
    `  ${a.padEnd(13)} ${b.padStart(14)}  ${c.padStart(14)}  ${d}\n`;
  return (
    `timing (median of ${runsLabel}):\n` +
    row("metric", "original (Bun)", "port (Fish)", "comparison") +
    row("wall time", origWall, portWall, speedup) +
    row("peak memory", origMem, portMem, memRatio)
  );
}

// The report's lines for one stream: `same`, or the first line the two disagree on, numbered
// from 1 and quoted so whitespace shows.
function streamReport(name: string, original: string, port: string): string {
  if (original === port) return `${name}: same\n`;
  const a = original.split("\n");
  const b = port.split("\n");
  let i: usize = 0;
  while (i < a.length && i < b.length && a[i]! === b[i]!) i++;
  const shown = (lines: Ref<string[]>): string =>
    i < lines.length ? JSON.stringify(lines[i]!) : "<nothing>";
  return `${name}: differs at line ${i + 1}\n  original: ${shown(a)}\n  port:     ${shown(b)}\n`;
}

export function comparison(
  original: Ref<Outcome>,
  port: Ref<Outcome>,
): Comparison {
  let report =
    streamReport("stdout", original.stdout, port.stdout) +
    streamReport("stderr", original.stderr, port.stderr);
  let differing: string[] = [];
  if (original.stdout !== port.stdout) differing.push("stdout");
  if (original.stderr !== port.stderr) differing.push("stderr");
  if (original.exit === port.exit)
    report += `exit code: same (${original.exit})\n`;
  else {
    report += `exit code: differs\n  original: ${original.exit}\n  port:     ${port.exit}\n`;
    differing.push("exit code");
  }
  report +=
    differing.length === 0
      ? "the port matches the original\n"
      : `the port differs from the original in ${differing.join(", ")}\n`;
  return { same: differing.length === 0, report };
}

/** @throws {IoError} */
export function outcomeOf(command: string[], input: u8[]): Outcome {
  const run = spawnSync(command[0]!, command.slice(1), { input });
  const failed = run.error;
  if (failed !== null) throw failed;
  const decoder = new TextDecoder();
  const exit =
    run.signal !== null ? `signal ${run.signal!}` : `${run.status ?? 1}`;
  return {
    stdout: decoder.decode(run.stdout),
    stderr: decoder.decode(run.stderr),
    exit,
  };
}

/** @throws {IoError} */
function canMeasureRss(platform: string, dir: string): boolean {
  if (platform !== "darwin" && platform !== "linux") return false;
  if (!existsSync("/usr/bin/time")) return false;
  const probe = join(dir, "time-probe.txt");
  const run = spawnSync("/usr/bin/time", [
    timeFlag(platform),
    "-o",
    probe,
    "true",
  ]);
  const ok = run.status === 0 && existsSync(probe);
  rmSync(probe, { force: true });
  return ok;
}

/** @throws {IoError} */
function timedOutcomeOf(
  command: string[],
  input: u8[],
  useTime: boolean,
  timeFile: string,
): { outcome: Outcome; sample: TimedSample } {
  if (useTime) rmSync(timeFile, { force: true });
  const started = performance.now();
  const run = useTime
    ? spawnSync(
        "/usr/bin/time",
        [timeFlag(process.platform), "-o", timeFile, ...command],
        { input },
      )
    : spawnSync(command[0]!, command.slice(1), { input });
  const elapsed = performance.now() - started;
  const failed = run.error;
  if (failed !== null) throw failed;
  const decoder = new TextDecoder();
  const exit =
    run.signal !== null ? `signal ${run.signal!}` : `${run.status ?? 1}`;
  const peakRssBytes: i64 =
    useTime && existsSync(timeFile)
      ? parsePeakRss(process.platform, readFileSync(timeFile, "utf8"))
      : -1;
  return {
    outcome: {
      stdout: decoder.decode(run.stdout),
      stderr: decoder.decode(run.stderr),
      exit,
    },
    sample: { wallMs: elapsed, peakRssBytes },
  };
}

// Builds the port with `compiler`, runs both, and returns the exit code, output and timing.
/** @throws {IoError} */
export function executeCompare(
  original: string,
  port: string,
  args: string[],
  options: CompareOptions,
  compiler: string,
  input: u8[],
): CompareResult {
  const bun = which("bun");
  if (bun === null) {
    return {
      code: 2,
      output: "",
      error:
        "fishc compare: running the original needs Bun; install it so 'bun' is on PATH\n",
      same: false,
      timing: undefined,
    };
  }
  for (const file of [original, port]) {
    if (!existsSync(file)) {
      return {
        code: 2,
        output: "",
        error: `fishc compare: can't find '${file}'\n`,
        same: false,
        timing: undefined,
      };
    }
  }
  const dir = scratchDir("fishc-compare-");
  try {
    const binary = join(dir, "port");
    let buildArgs: string[] = ["build", port];
    if (options.release) buildArgs.push("--release");
    buildArgs.push("-o");
    buildArgs.push(binary);
    const built = spawnSync(compiler, buildArgs, { stdio: "inherit" });
    if (built.status !== 0) {
      return {
        code: 2,
        output: "",
        error: `fishc compare: the port '${port}' didn't build\n`,
        same: false,
        timing: undefined,
      };
    }
    const origCmd: string[] = [bun!, "run", original, ...args];
    const portCmd: string[] = [binary, ...args];
    if (!options.time) {
      const a = outcomeOf(origCmd, input.clone());
      const b = outcomeOf(portCmd, input);
      const result = comparison(a, b);
      const output = options.json
        ? `${JSON.stringify({ same: result.same, original: a, port: b } as CompareJson)}\n`
        : result.report;
      return {
        code: result.same ? 0 : 1,
        output,
        error: "",
        same: result.same,
        timing: undefined,
      };
    }
    const runs: usize = options.runs > 0 ? options.runs : 1;
    const useTime = canMeasureRss(process.platform, dir);
    const timeFile = join(dir, "time.txt");
    let origSamples: TimedSample[] = [];
    let portSamples: TimedSample[] = [];
    let shownOrig: Outcome = { stdout: "", stderr: "", exit: "0" };
    let shownPort: Outcome = { stdout: "", stderr: "", exit: "0" };
    let verdict: Comparison = { same: true, report: "" };
    for (let i: usize = 0; i < runs; i++) {
      const a = timedOutcomeOf(
        origCmd.clone(),
        input.clone(),
        useTime,
        timeFile,
      );
      const b = timedOutcomeOf(
        portCmd.clone(),
        input.clone(),
        useTime,
        timeFile,
      );
      origSamples.push(a.sample);
      portSamples.push(b.sample);
      const c = comparison(a.outcome, b.outcome);
      if (i === 0 || (verdict.same && !c.same)) {
        shownOrig = a.outcome;
        shownPort = b.outcome;
        verdict = c;
      }
    }
    const summary = summarizeTiming(origSamples, portSamples);
    const speedup =
      summary.originalWallMs > 0 && summary.portWallMs > 0
        ? summary.originalWallMs / summary.portWallMs
        : 0;
    const memoryRatio =
      summary.originalPeakRssBytes > 0 && summary.portPeakRssBytes > 0
        ? (summary.originalPeakRssBytes as f64) /
          (summary.portPeakRssBytes as f64)
        : 0;
    const output = options.json
      ? `${JSON.stringify({
          same: verdict.same,
          original: shownOrig,
          port: shownPort,
          timing: {
            runs: summary.runs,
            originalWallMs: summary.originalWallMs,
            portWallMs: summary.portWallMs,
            speedup,
            originalPeakRssBytes: summary.originalPeakRssBytes,
            portPeakRssBytes: summary.portPeakRssBytes,
            memoryRatio,
            originalSamples: summary.originalSamples.clone(),
            portSamples: summary.portSamples.clone(),
          },
        } as CompareTimedJson)}\n`
      : `${verdict.report}\n${timingReport(summary)}`;
    return {
      code: verdict.same ? 0 : 1,
      output,
      error: "",
      same: verdict.same,
      timing: summary,
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// Builds the port with this fishc, runs both, prints the comparison and gives fishc's exit code:
// 0 when they match, 1 when they differ, 2 when either can't be run.
/** @throws {IoError} */
export function compareRuns(
  original: string,
  port: string,
  args: string[],
  options: CompareOptions = {
    time: false,
    runs: 5,
    release: false,
    json: false,
  },
): i64 {
  // A terminal's input can't be given to both, so neither gets any.
  const terminal =
    spawnSync("sh", ["-c", "test -t 0"], { stdio: "inherit" }).status === 0;
  const input: u8[] = terminal ? [] : readFileSync(0);
  const res = executeCompare(
    original,
    port,
    args,
    options,
    process.execPath,
    input,
  );
  if (res.error !== "") process.stderr.write(res.error);
  if (res.output !== "") process.stdout.write(res.output);
  return res.code;
}
