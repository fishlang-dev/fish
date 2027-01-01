// `fishc test --reporter`: a run's results as JUnit XML, JSON, or GitHub Actions annotations, for CI.
import { appendFileSync, readFileSync } from "std:fs";
import { isAbsolute, join } from "std:path";

export type ReportFormat = "junit" | "json" | "github";

export type TestStatus = "passed" | "failed" | "flaky" | "skipped" | "todo";

// One reported test. `line` is the 1-based line declaring the test, used as a fallback location
// when a failure has no inner panic site; `ms` is how long it ran natively, summed over
// `--repeat`'s runs; `seed` the simulation seed it ran with; `output` what a failed or flaky test
// printed; `reason` why it skipped, or how many runs a flaky one failed.
export type TestRecord = {
  file: string;
  name: string;
  status: TestStatus;
  line?: usize;
  ms?: f64;
  seed?: u64;
  output?: string;
  reason?: string;
};

// The report of `records`, a run that took `ms` milliseconds.
export function testReport(
  format: ReportFormat,
  records: Ref<TestRecord[]>,
  ms: f64,
): string {
  if (format === "junit") return junit(records, ms);
  if (format === "json") return json(records, ms);
  return github(records, ms);
}

function count(records: Ref<TestRecord[]>, status: TestStatus): usize {
  let n: usize = 0;
  for (const r of records) if (r.status === status) n++;
  return n;
}

function seconds(ms: f64): string {
  return (ms / 1000).toFixed(3);
}

// `text` as XML 1.0 character data or attribute value: markup escaped, and a terminal's colour
// escapes and the other control characters XML forbids dropped, since a parser rejects them.
export function xmlText(text: string): string {
  const plain = text
    .replace(/\x1b\[[0-?]*[ -\/]*[@-~]/g, "")
    .replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "");
  return plain
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

// A test case's element: a failure holding the output for a failed or flaky test, `skipped` for a
// skipped or todo one.
function testcase(r: Ref<TestRecord>): string {
  const name = r.seed === undefined ? r.name : `${r.name} (seed ${r.seed!})`;
  const open = `    <testcase name="${xmlText(name)}" classname="${xmlText(r.file)}" time="${seconds(r.ms ?? 0)}"`;
  if (r.status === "passed") return `${open}/>\n`;
  if (r.status === "skipped" || r.status === "todo") {
    const why = r.status === "todo" ? "todo" : (r.reason ?? "");
    return `${open}>\n      <skipped${why === "" ? "" : ` message="${xmlText(why)}"`}/>\n    </testcase>\n`;
  }
  const message = r.status === "flaky" ? (r.reason ?? "flaky") : "failed";
  return `${open}>\n      <failure message="${xmlText(message)}">${xmlText(r.output ?? "")}</failure>\n    </testcase>\n`;
}

// A `<testsuite>` per file, in the order each file's first test was reported.
function junit(records: Ref<TestRecord[]>, ms: f64): string {
  let files: string[] = [];
  let seen = new Set<string>();
  for (const r of records) {
    if (seen.has(r.file)) continue;
    seen.add(r.file);
    files.push(r.file);
  }
  const failures = count(records, "failed") + count(records, "flaky");
  const skips = count(records, "skipped") + count(records, "todo");
  let out = `<?xml version="1.0" encoding="UTF-8"?>\n<testsuites name="fishc test" tests="${records.length}" failures="${failures}" errors="0" skipped="${skips}" time="${seconds(ms)}">\n`;
  for (const file of files) {
    const mine = records.filter((r) => r.file === file);
    let took: f64 = 0;
    for (const r of mine) took += r.ms ?? 0;
    const failed = count(mine, "failed") + count(mine, "flaky");
    const skipped = count(mine, "skipped") + count(mine, "todo");
    out += `  <testsuite name="${xmlText(file)}" tests="${mine.length}" failures="${failed}" errors="0" skipped="${skipped}" time="${seconds(took)}">\n`;
    for (const r of mine) out += testcase(r);
    out += "  </testsuite>\n";
  }
  return `${out}</testsuites>\n`;
}

function jsonRecord(r: Ref<TestRecord>): string {
  let out = `{"file":${JSON.stringify(r.file)},"name":${JSON.stringify(r.name)},"status":"${r.status}"`;
  if (r.ms !== undefined) out += `,"durationMs":${Math.round(r.ms!) as i64}`;
  if (r.seed !== undefined) out += `,"seed":"${r.seed!}"`;
  if (r.output !== undefined && r.output! !== "")
    out += `,"output":${JSON.stringify(r.output!)}`;
  if (r.reason !== undefined && r.reason! !== "")
    out += `,"reason":${JSON.stringify(r.reason!)}`;
  return `${out}}`;
}

function json(records: Ref<TestRecord[]>, ms: f64): string {
  const counts = `"passed":${count(records, "passed")},"failed":${count(records, "failed")},"flaky":${count(records, "flaky")},"skipped":${count(records, "skipped")},"todo":${count(records, "todo")}`;
  return `{"version":1,${counts},"durationMs":${Math.round(ms) as i64},"tests":[${records.map((r) => jsonRecord(r)).join(",")}]}\n`;
}

// Removes ANSI terminal escape sequences from `text`.
export function stripAnsi(text: string): string {
  return text.replace(/\x1b\[[0-?]*[ -\/]*[@-~]/g, "");
}

// GitHub Actions escaping for workflow command message data, matching `fishc build --error-format github`.
export function githubEscapeData(text: string): string {
  return stripAnsi(text)
    .replaceAll("%", "%25")
    .replaceAll("\r", "%0D")
    .replaceAll("\n", "%0A");
}

// GitHub Actions escaping for workflow command property values (`file`, `title`, etc.).
export function githubEscapeProperty(text: string): string {
  return githubEscapeData(text)
    .replaceAll(":", "%3A")
    .replaceAll(",", "%2C");
}

export type FailureLocation = {
  file: string;
  line?: usize;
  col?: usize;
  message: string;
};

type SourceSite = {
  file: string;
  line: usize;
  col?: usize;
};

function parseSite(place: string): SourceSite | undefined {
  const withCol = /^(.+):([0-9]+):([0-9]+)$/.exec(place);
  if (withCol !== null) {
    const file = withCol[1]!;
    const l = parseInt(withCol[2]!, 10);
    const c = parseInt(withCol[3]!, 10);
    if (l !== undefined && l > 0) {
      let site: SourceSite = { file, line: l as usize };
      if (c !== undefined && c > 0) site.col = c as usize;
      return site;
    }
  }
  const withLine = /^(.+):([0-9]+)$/.exec(place);
  if (withLine !== null) {
    const file = withLine[1]!;
    const l = parseInt(withLine[2]!, 10);
    if (l !== undefined && l > 0) return { file, line: l as usize };
  }
  return undefined;
}

// Finds the first non-std frame in a `stack backtrace:` section, so panics raised inside `std:test`
// resolve back to the failing line in the user's test file.
function findBacktraceSite(lines: Ref<string[]>): SourceSite | undefined {
  let btAt: i64 = -1;
  for (let i: usize = 0; i < lines.length; i++) {
    if (lines[i]!.trim() === "stack backtrace:") {
      btAt = i as i64;
      break;
    }
  }
  if (btAt < 0) return undefined;
  for (let i = (btAt + 1) as usize; i < lines.length; i++) {
    const line = lines[i]!;
    const idx = line.lastIndexOf(" at ");
    if (idx < 0) continue;
    const place = line.slice(idx + 4).trim();
    const site = parseSite(place);
    if (site === undefined) continue;
    if (site.file.startsWith("std:") || site.file.startsWith("<")) continue;
    return site;
  }
  return undefined;
}

const MAX_QUOTED_LINE: usize = 300;

// Reads `filePath` and formats its 1-based `line` (and optional 1-based `col` caret) as a source
// snippet; returns undefined if the file cannot be read or `line` is out of bounds.
export function quoteFailureLine(
  filePath: string,
  line: usize,
  col: usize | undefined,
): string | undefined {
  if (line === 0) return undefined;
  let content: string;
  try {
    content = new TextDecoder().decode(readFileSync(filePath));
  } catch {
    return undefined;
  }
  const lines = content.split("\n");
  if (line > lines.length) return undefined;
  let src = lines[line - 1]!;
  if (src.endsWith("\r")) src = src.slice(0, -1);
  if (src.length > MAX_QUOTED_LINE)
    src = `${src.slice(0, MAX_QUOTED_LINE as i64)}...`;
  const num = String(line);
  const pad = " ".repeat(num.length);
  let out = `  ${num} | ${src}`;
  if (col !== undefined && col! > 0) {
    const offset = col! - 1 <= src.length ? col! - 1 : src.length;
    out += `\n  ${pad} | ${" ".repeat(offset)}^`;
  }
  return out;
}

// Rewrites panics originating in `std:` (such as `std:test` matchers) to point at the failing
// test's own `file:line[:col]` from the backtrace and quotes that source line underneath.
// Emits plain text with no ANSI color escapes so JSON, JUnit and GitHub reports stay clean.
export function enrichFailureOutput(output: string, cwd: string): string {
  if (output === "" || !output.includes("panicked at ")) return output;
  const lines = output.split("\n");
  let panicAt: i64 = -1;
  for (let i: usize = 0; i < lines.length; i++) {
    if (lines[i]!.startsWith("panicked at ")) {
      panicAt = i as i64;
      break;
    }
  }
  if (panicAt < 0) return output;
  let place = lines[panicAt as usize]!.slice("panicked at ".length as i64);
  if (place.endsWith(":")) place = place.slice(0, -1);
  const direct = parseSite(place);
  if (direct === undefined || !direct.file.startsWith("std:")) return output;
  const userSite = findBacktraceSite(lines);
  if (userSite === undefined) return output;
  const where =
    userSite.col === undefined
      ? `${userSite.file}:${userSite.line}`
      : `${userSite.file}:${userSite.line}:${userSite.col!}`;
  const fullPath = isAbsolute(userSite.file)
    ? userSite.file
    : join(cwd, userSite.file);
  const quoted = quoteFailureLine(fullPath, userSite.line, userSite.col);
  let out: string[] = [];
  for (let i: usize = 0; i < lines.length; i++) {
    if (i === (panicAt as usize)) {
      out.push(`panicked at ${where}:`);
      if (quoted !== undefined) out.push(quoted!);
    } else {
      out.push(lines[i]!);
    }
  }
  return out.join("\n");
}

// Whether terminal output should include ANSI color escapes (honoring FORCE_COLOR and NO_COLOR).
export function shouldColorOutput(): boolean {
  const force = process.env.FORCE_COLOR;
  if (force !== undefined && force !== "") return force !== "0";
  if ((process.env.NO_COLOR ?? "") !== "") return false;
  return process.stdout.isTTY === true;
}

// Applies ANSI colors to diff lines, folded stretches, locations and source quotes for terminal
// output; returns `output` unchanged when `color` is false.
export function colorizeFailureOutput(output: string, color: boolean): string {
  if (!color || output === "") return output;
  const lines = output.split("\n");
  let out: string[] = [];
  for (const line of lines) {
    if (line.startsWith("- ")) {
      out.push(`\x1b[31m${line}\x1b[0m`);
    } else if (line.startsWith("+ ")) {
      out.push(`\x1b[32m${line}\x1b[0m`);
    } else if (line.startsWith("  ... ") && line.endsWith(" ...")) {
      out.push(`\x1b[2m${line}\x1b[0m`);
    } else if (line.startsWith("panicked at ")) {
      out.push(`\x1b[1m${line}\x1b[0m`);
    } else if (/^  +\| +\^$/.test(line) || /^  +\|\s*\^$/.test(line)) {
      out.push(`\x1b[1;31m${line}\x1b[0m`);
    } else {
      const m = /^(  [0-9]+ \| )(.*)$/.exec(line);
      if (m !== null) out.push(`\x1b[2m${m[1]!}\x1b[0m${m[2]!}`);
      else out.push(line);
    }
  }
  return out.join("\n");
}

// Extracts the inner assertion or panic file, line, column and message from a failing test's
// output, falling back to the test's own file and line when no `panicked at <file>:<line>[:<col>]:`
// site is present.
export function parseFailureLocation(
  output: string | undefined,
  fallbackFile: string,
  fallbackLine: usize | undefined,
  fallbackMessage: string,
): FailureLocation {
  const plain = stripAnsi(output ?? "")
    .replaceAll("\r\n", "\n")
    .replaceAll("\r", "\n");
  const lines = plain.split("\n");
  let panicAt: i64 = -1;
  for (let i: usize = 0; i < lines.length; i++) {
    if (lines[i]!.startsWith("panicked at ")) {
      panicAt = i as i64;
      break;
    }
  }
  if (panicAt >= 0) {
    let place = lines[panicAt as usize]!.slice("panicked at ".length as i64);
    if (place.endsWith(":")) place = place.slice(0, -1);
    let file = fallbackFile;
    let line = fallbackLine;
    let col: usize | undefined = undefined;
    const direct = parseSite(place);
    if (direct !== undefined) {
      if (direct.file.startsWith("std:")) {
        const userSite = findBacktraceSite(lines);
        if (userSite !== undefined) {
          file = userSite.file;
          line = userSite.line;
          col = userSite.col;
        } else {
          file = direct.file;
          line = direct.line;
          col = direct.col;
        }
      } else {
        file = direct.file;
        line = direct.line;
        col = direct.col;
      }
    }
    let reasonLines: string[] = [];
    for (let i = (panicAt + 1) as usize; i < lines.length; i++) {
      if (lines[i]! === "stack backtrace:") break;
      reasonLines.push(lines[i]!);
    }
    const reason = reasonLines.join("\n").trim();
    const message =
      reason !== ""
        ? reason
        : plain.trim() !== ""
          ? plain.trim()
          : fallbackMessage;
    return { file, line, col, message };
  }
  const trimmed = plain.trim();
  return {
    file: fallbackFile,
    line: fallbackLine,
    col: undefined,
    message: trimmed !== "" ? trimmed : fallbackMessage,
  };
}

function recordTitle(r: Ref<TestRecord>): string {
  const base = r.seed === undefined ? r.name : `${r.name} (seed ${r.seed!})`;
  if (r.status === "flaky" && r.reason !== undefined && r.reason! !== "")
    return `${base} (${r.reason!})`;
  return base;
}

function githubAnnotation(r: Ref<TestRecord>): string {
  const fallbackMsg =
    r.status === "flaky" ? (r.reason ?? "flaky") : "test failed";
  const loc = parseFailureLocation(r.output, r.file, r.line, fallbackMsg);
  let props = `file=${githubEscapeProperty(loc.file)}`;
  if (loc.line !== undefined) props += `,line=${loc.line!}`;
  if (loc.col !== undefined) props += `,col=${loc.col!}`;
  props += `,title=${githubEscapeProperty(recordTitle(r))}`;
  return `::error ${props}::${githubEscapeData(loc.message)}`;
}

function github(records: Ref<TestRecord[]>, ms: f64): string {
  let out: string[] = [];
  for (const r of records) {
    if (r.status !== "failed" && r.status !== "flaky") continue;
    out.push(githubAnnotation(r));
  }
  const passed = count(records, "passed");
  const failed = count(records, "failed");
  const flaky = count(records, "flaky");
  const skipped = count(records, "skipped");
  const todo = count(records, "todo");
  out.push(
    `${passed} passed, ${failed} failed${flaky > 0 ? `, ${flaky} flaky` : ""}${skipped > 0 ? `, ${skipped} skipped` : ""}${todo > 0 ? `, ${todo} todo` : ""} in ${seconds(ms)}s`,
  );
  return `${out.join("\n")}\n`;
}

// Escapes text for a GitHub-Flavored Markdown table cell, preventing raw HTML injection and
// table breakage while preserving line breaks.
export function markdownCell(text: string): string {
  return stripAnsi(text)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll("|", "\\|")
    .replaceAll("`", "\\`")
    .replaceAll("\r\n", "\n")
    .replaceAll("\r", "\n")
    .replaceAll("\n", "<br>");
}

// Markdown summary for `GITHUB_STEP_SUMMARY`, listing totals and every failing or flaky test so
// failures past GitHub's annotation limit remain visible.
export function githubStepSummary(
  records: Ref<TestRecord[]>,
  ms: f64,
): string {
  const passed = count(records, "passed");
  const failed = count(records, "failed");
  const flaky = count(records, "flaky");
  const skipped = count(records, "skipped");
  const todo = count(records, "todo");
  let out = "## fishc test summary\n\n";
  out += "| Passed | Failed | Flaky | Skipped | Todo | Duration |\n";
  out += "| --- | --- | --- | --- | --- | --- |\n";
  out += `| ${passed} | ${failed} | ${flaky} | ${skipped} | ${todo} | ${seconds(ms)}s |\n`;
  let failures: string[] = [];
  for (const r of records) {
    if (r.status !== "failed" && r.status !== "flaky") continue;
    const fallbackMsg =
      r.status === "flaky" ? (r.reason ?? "flaky") : "test failed";
    const loc = parseFailureLocation(r.output, r.file, r.line, fallbackMsg);
    const where =
      loc.line === undefined
        ? loc.file
        : loc.col === undefined
          ? `${loc.file}:${loc.line!}`
          : `${loc.file}:${loc.line!}:${loc.col!}`;
    failures.push(
      `| ${markdownCell(recordTitle(r))} | ${markdownCell(where)} | ${markdownCell(loc.message)} |`,
    );
  }
  if (failures.length > 0) {
    out += `\n### Failures (${failures.length})\n\n`;
    out += "| Test | Location | Message |\n";
    out += "| --- | --- | --- |\n";
    out += `${failures.join("\n")}\n`;
  } else if (records.length === 0) {
    out += "\nNo tests ran.\n";
  } else {
    out += `\nAll ${passed} ${passed === 1 ? "test" : "tests"} passed.\n`;
  }
  return out;
}

// Markdown summary for `GITHUB_STEP_SUMMARY` when test compilation fails.
export function githubCompileSummary(annotations: string): string {
  let out = "## fishc test summary\n\n";
  out += "Tests failed to compile.\n\n";
  const lines = stripAnsi(annotations)
    .replaceAll("\r\n", "\n")
    .replaceAll("\r", "\n")
    .split("\n")
    .filter((l) => l !== "");
  if (lines.length > 0) {
    out += "| Error |\n| --- |\n";
    for (const l of lines) out += `| ${markdownCell(l)} |\n`;
  }
  return out;
}

// Appends `markdown` to the file named by `GITHUB_STEP_SUMMARY` when that variable is set and
// non-empty.
export function writeGithubStepSummary(markdown: string): void {
  const path = process.env.GITHUB_STEP_SUMMARY;
  if (path === undefined || path === "") return;
  try {
    appendFileSync(path, markdown);
  } catch (e) {
    console.error(
      `fishc test: couldn't write GITHUB_STEP_SUMMARY at '${path}': ${e.message}`,
    );
  }
}
