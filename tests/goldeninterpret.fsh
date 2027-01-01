// Eligibility, command construction, outcome verification, and coverage reporting for
// `tests/run.fsh --interpret` and `--interpret-stats`.
import { existsSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import {
  directive,
  programsOf,
  type Outcome,
  type Program,
} from "./harness.fsh";

// Coverage counts for interpreter execution or scanning over runnable golden cases.
export type InterpretStats = {
  interpretedCount: i64;
  nativeFallbackCount: i64;
  ineligibleCount: i64;
  totalRunnable: i64;
};

// Result of scanning a set of golden cases for interpreter eligibility.
export type InterpretScanReport = {
  totalCases: i64;
  nonRunnableCount: i64;
  stats: InterpretStats;
  reasonCounts: Map<string, i64>;
};

export function emptyInterpretStats(): InterpretStats {
  return {
    interpretedCount: 0,
    nativeFallbackCount: 0,
    ineligibleCount: 0,
    totalRunnable: 0,
  };
}

// Whether a source contains a standalone line directive such as `// release` or `// sim`.
function hasStandaloneDirective(src: string, name: string): boolean {
  const bare = `// ${name}`;
  const withColon = `// ${name}:`;
  for (const line of src.split("\n")) {
    const trimmed = line.trim();
    if (trimmed === bare || trimmed.startsWith(withColon)) return true;
  }
  return false;
}

// Whether a golden case compiles and executes a program (rather than checking parse, IR,
// compile errors, or malformed case headers).
export function isRunnableCase(p: Ref<Program>): boolean {
  if (p.problem !== "") return false;
  const src = p.src;
  if (directive(src, "error").length > 0) return false;
  if (directive(src, "errors").length > 0) return false;
  if (directive(src, "compile-error").length > 0) return false;
  if (directive(src, "ir").length > 0) return false;
  if (directive(src, "ir-not").length > 0) return false;
  for (const m of directive(src, "mode")) {
    const mode = m.trim();
    if (mode === "parse" || mode === "llvm" || mode === "check") return false;
  }
  return true;
}

// Returns "" when a golden case is eligible for `fishc run --interpret`, or a short reason
// naming the directive or condition that keeps it on the native path.
export function interpretIneligibilityReason(p: Ref<Program>): string {
  if (p.problem !== "") return "problem";
  const src = p.src;
  if (directive(src, "error").length > 0 || directive(src, "errors").length > 0)
    return "error";
  if (directive(src, "compile-error").length > 0) return "compile-error";
  if (directive(src, "ir").length > 0 || directive(src, "ir-not").length > 0)
    return "ir";
  const modes = directive(src, "mode");
  if (modes.length > 0) return `mode:${modes[0]!.trim()}`;
  if (hasStandaloneDirective(src, "release")) return "release";
  if (hasStandaloneDirective(src, "sim")) return "sim";
  if (directive(src, "warning").length > 0) return "warning";
  if (directive(src, "note").length > 0) return "note";
  if (directive(src, "flag").length > 0) return "flag";
  if (directive(src, "link").length > 0) return "link";
  if (directive(src, "allocs").length > 0) return "allocs";
  if (directive(src, "stdin").length > 0) return "stdin";
  if (directive(src, "env").length > 0) return "env";
  if (directive(src, "panic").length > 0) return "panic";
  if (directive(src, "fails").length > 0) return "fails";
  return "";
}

// Whether a golden case is eligible to run via `fishc run --interpret`.
export function isInterpretEligible(p: Ref<Program>): boolean {
  return interpretIneligibilityReason(p) === "";
}

// Parses `// args:` JSON string directives from a golden case source in order.
export function caseArgsOf(src: string): string[] throws JsonError {
  let out: string[] = [];
  for (const raw of directive(src, "args")) {
    out.push(JSON.parse<string>(raw));
  }
  return out;
}

// Builds the exact command-line invocation for `fishc run --interpret`.
export function buildInterpretArgs(
  fishc: string,
  filePath: string,
  caseArgs: Ref<string[]>,
): string[] {
  let cmd = [fishc, "run", "--interpret", filePath];
  if (caseArgs.length > 0) {
    cmd.push("--");
    for (const a of caseArgs) cmd.push(a.clone());
  }
  return cmd;
}

// Verifies the stdout, stderr, leak check, timeout, and exit status of an interpreted golden run.
export function verifyInterpretOutcome(
  p: Ref<Program>,
  run: Ref<Outcome>,
  spec: boolean,
  timeoutMs: i64,
): string {
  const src = p.src;
  if (run.failed) return run.printed;
  if (run.timedOut) {
    const fromDir =
      directive(src, "timeout").length > 0 ? ", its '// timeout:'," : "";
    return `it ran past ${timeoutMs / 1000} seconds${fromDir} and was killed`;
  }
  let expected = "";
  for (const line of directive(src, "expect")) expected += line + "\n";
  if (run.stdout !== expected) {
    return `stdout differs:\n--- expected\n${expected}--- got\n${run.stdout}--- stderr\n${run.stderr}`;
  }
  if (!spec) {
    const lines = directive(src, "stderr");
    if (
      lines.length > 0 &&
      !`\n${run.stderr.replaceAll(dirname(p.file) + "/", "")}`.includes(
        `\n${lines.join("\n")}\n`,
      )
    ) {
      return `expected stderr lines:\n${lines.join("\n")}\ngot:\n${run.stderr}`;
    }
    if (run.stderr.includes("fish: leaked")) {
      return `it leaked:\n${run.stderr}`;
    }
  }
  const exitDir = directive(src, "exit");
  const want = exitDir.length > 0 ? (parseInt(exitDir[0]!.trim()) ?? 0) : 0;
  if (run.signal !== "") {
    return `expected exit ${want}, got ${run.signal}:\n${run.stderr}`;
  }
  if (run.exitCode !== want) {
    return `expected exit ${want}, got ${run.exitCode}:\n${run.stderr}`;
  }
  return "";
}

// Whole-number percentage of runnable cases handled by the interpreter, guarding against zero.
export function interpretCoveragePercent(stats: Ref<InterpretStats>): i64 {
  if (stats.totalRunnable <= 0) return 0;
  return (
    (stats.interpretedCount * 100 + stats.totalRunnable / 2) /
    stats.totalRunnable
  );
}

// Formats a concise one-line interpreter coverage summary.
export function formatInterpretSummary(stats: Ref<InterpretStats>): string {
  const pct = interpretCoveragePercent(stats);
  const nativeCount = stats.nativeFallbackCount + stats.ineligibleCount;
  return `interpret: ${stats.interpretedCount}/${stats.totalRunnable} runnable cases eligible (${pct}% interpreted, ${nativeCount} native)`;
}

// Classifies a list of golden programs into interpreter-eligible, ineligible runnable, and
// non-runnable counts, along with per-reason counts for ineligible runnable cases.
export function classifyProgramsForInterpret(
  programs: Ref<Program[]>,
): InterpretScanReport {
  let stats = emptyInterpretStats();
  let nonRunnableCount: i64 = 0;
  let reasonCounts = new Map<string, i64>();
  for (const p of programs) {
    if (!isRunnableCase(p)) {
      nonRunnableCount++;
      continue;
    }
    stats.totalRunnable++;
    const reason = interpretIneligibilityReason(p);
    if (reason === "") {
      stats.interpretedCount++;
    } else {
      stats.ineligibleCount++;
      const prev = reasonCounts.get(reason) ?? 0;
      reasonCounts.set(reason, prev + 1);
    }
  }
  return {
    totalCases: programs.length as i64,
    nonRunnableCount,
    stats,
    reasonCounts,
  };
}

// Scans a golden programs directory (optionally filtered by substring pattern) and reports
// interpreter eligibility across all discovered cases.
export function scanProgramsDirForInterpret(
  programsDir: string,
  tmpDir: string,
  pattern = "",
): InterpretScanReport throws IoError {
  let entries = readdirSync(programsDir).filter(
    (f) => f.endsWith(".fsh") || existsSync(join(programsDir, f, "main.fsh")),
  );
  entries.sort();
  let programs: Program[] = [];
  for (const entry of entries) {
    for (const p of programsOf(programsDir, tmpDir, entry)) {
      if (pattern === "" || p.name.includes(pattern)) {
        programs.push(p.clone());
      }
    }
  }
  return classifyProgramsForInterpret(programs);
}

// Formats a scan report for `--interpret-stats`.
export function formatInterpretScanReport(
  report: Ref<InterpretScanReport>,
): string {
  let lines: string[] = [];
  lines.push(formatInterpretSummary(report.stats));
  lines.push(
    `total cases: ${report.totalCases} (${report.stats.totalRunnable} runnable, ${report.nonRunnableCount} non-runnable)`,
  );
  if (report.reasonCounts.size > 0) {
    let entries: { reason: string; count: i64 }[] = [];
    for (const [reason, count] of report.reasonCounts) {
      entries.push({ reason: reason.clone(), count });
    }
    entries.sort((a, b) =>
      b.count !== a.count
        ? b.count - a.count
        : a.reason < b.reason
          ? -1
          : a.reason > b.reason
            ? 1
            : 0,
    );
    let parts: string[] = [];
    for (const e of entries) parts.push(`${e.reason}=${e.count}`);
    lines.push(`ineligible breakdown: ${parts.join(", ")}`);
  }
  return lines.join("\n");
}
