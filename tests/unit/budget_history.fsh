// Self-build budget history in scripts/budget-history.fsh: per-machine JSONL recording,
// parsing with corrupt/blank line recovery, and self-contained HTML + inline SVG rendering.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  appendHistory,
  escaped,
  formatEntry,
  historyPath,
  machineKey,
  parseHistory,
  readAllHistories,
  readHistoryFile,
  renderPage,
  type Build,
  type HistoryEntry,
} from "../../scripts/budget-history.fsh";

function sampleBuild(
  kind: string,
  wall: f64,
  peakMb: i64,
  parseMs: f64,
  checkMs: f64,
  codegenMs: f64,
  clangMs: f64,
): Build {
  const mib: i64 = 1048576;
  return {
    kind,
    wall,
    cpu: wall * 1.5,
    peak: peakMb * mib,
    footprint: (peakMb + 50) * mib,
    size: 40 * mib,
    phases: [
      { stage: "parse", ms: parseMs, cpu: parseMs, peak: 200 * mib, children: 0 },
      { stage: "macros", ms: 2.0, cpu: 2.0, peak: 210 * mib, children: 0 },
      { stage: "check", ms: checkMs, cpu: checkMs, peak: 1200 * mib, children: 0 },
      { stage: "moves", ms: 5000.0, cpu: 5000.0, peak: 1250 * mib, children: 0 },
      { stage: "comptime", ms: 40.0, cpu: 40.0, peak: 1260 * mib, children: 0 },
      { stage: "codegen", ms: codegenMs, cpu: codegenMs, peak: 1500 * mib, children: 0 },
      { stage: "clang", ms: clangMs, cpu: clangMs * 2.0, peak: peakMb * mib, children: 800 * mib },
    ],
  };
}

function sampleEntry(
  recorded: string,
  commit: string,
  branch: string,
  message: string,
  machine: string,
  wall: f64,
  peakMb: i64,
): HistoryEntry {
  return {
    recorded,
    commit,
    branch,
    message,
    machine,
    os: "darwin",
    builds: [
      sampleBuild("dev", wall, peakMb, 1500.0, 90000.0, 20000.0, 12000.0),
      sampleBuild("release", wall + 40.0, peakMb + 200, 1400.0, 88000.0, 18000.0, 60000.0),
    ],
  };
}

test("machineKey sanitizes machine names into safe filename slugs", () => {
  assert(
    machineKey("arm64-darwin, Apple M4 Max, 14 cores") ===
      "arm64-darwin-apple-m4-max-14-cores",
    "normal macOS machine string",
  );
  assert(
    machineKey("  Linux/x86_64 <AMD> EPYC 9654!  ") ===
      "linux-x86-64-amd-epyc-9654",
    "strips punctuation, spaces, and angle brackets",
  );
  assert(machineKey("///---...") === "unknown", "punctuation-only falls back to unknown");
  assert(machineKey("") === "unknown", "empty string falls back to unknown");
});

test("appendHistory and readAllHistories keep separate per-machine JSONL files", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-budget-hist-"));
    try {
      const mac = "arm64-darwin, Apple M4 Max, 14 cores";
      const linux = "x86_64-linux, AMD EPYC, 32 cores";
      const e1 = sampleEntry(
        "2026-11-27T07:00:00.000Z",
        "11111111",
        "main",
        "first run",
        mac,
        200.0,
        3000,
      );
      const e2 = sampleEntry(
        "2026-11-28T07:00:00.000Z",
        "22222222",
        "main",
        "second run",
        mac,
        180.0,
        2800,
      );
      const e3 = sampleEntry(
        "2026-11-28T08:00:00.000Z",
        "22222222",
        "main",
        "linux run",
        linux,
        150.0,
        2600,
      );

      const p1 = appendHistory(dir, e1);
      const p2 = appendHistory(dir, e2);
      const p3 = appendHistory(dir, e3);

      assert(p1 === p2, "same machine appends to the same file");
      assert(p1 !== p3, "different machines use distinct files");
      assert(p1 === historyPath(dir, mac), "path matches historyPath");

      const macEntries = readHistoryFile(p1);
      assert(macEntries.length === 2, "mac history has 2 entries");
      assert(macEntries[0]!.commit === "11111111", "first commit preserved");
      assert(macEntries[1]!.commit === "22222222", "second commit preserved");

      const all = readAllHistories(dir);
      assert(all.length === 2, "two machines loaded");
      assert(all[0]!.key === machineKey(mac), "sorted by machine key (arm64 before x86_64)");
      assert(all[0]!.entries.length === 2, "mac has 2 entries");
      assert(all[1]!.key === machineKey(linux), "second machine is linux");
      assert(all[1]!.entries.length === 1, "linux has 1 entry");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  }
});

test("appendHistory handles existing file without trailing newline", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-budget-hist-nl-"));
    try {
      const mac = "test-host-darwin-arm64";
      const e1 = sampleEntry(
        "2026-11-27T07:00:00.000Z",
        "aaaa1111",
        "main",
        "no newline",
        mac,
        100.0,
        2000,
      );
      const e2 = sampleEntry(
        "2026-11-28T07:00:00.000Z",
        "bbbb2222",
        "main",
        "after append",
        mac,
        95.0,
        1900,
      );
      const path = historyPath(dir, mac);
      writeFileSync(path, formatEntry(e1));
      appendHistory(dir, e2);

      const raw = readFileSync(path, "utf8");
      assert(raw.endsWith("\n"), "file ends with newline");
      const parsed = readHistoryFile(path);
      assert(parsed.length === 2, "both entries parse cleanly");
      assert(parsed[1]!.commit === "bbbb2222", "appended entry present");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  }
});

test("parseHistory skips blank, corrupt, and incomplete lines and sorts chronologically", () => {
  const mac = "arm64-darwin";
  const newer = sampleEntry(
    "2026-11-29T10:00:00.000Z",
    "cccc3333",
    "main",
    "newer",
    mac,
    170.0,
    2700,
  );
  const older = sampleEntry(
    "2026-11-27T10:00:00.000Z",
    "aaaa1111",
    "main",
    "older",
    mac,
    210.0,
    3100,
  );
  const text = [
    "",
    "   ",
    "{not valid json",
    formatEntry(newer),
    '{"recorded":"","commit":"bad","branch":"main","machine":"m","os":"darwin","builds":[]}',
    "truncated line",
    formatEntry(older),
    "",
  ].join("\n");

  const entries = parseHistory(text);
  assert(entries.length === 2, "only the 2 valid entries kept");
  assert(entries[0]!.commit === "aaaa1111", "older entry sorted first");
  assert(entries[1]!.commit === "cccc3333", "newer entry sorted second");
});

test("renderPage produces self-contained HTML with inline SVG charts, deltas, and escaping", () => {
  const emptyHtml = renderPage([]);
  assert(emptyHtml.startsWith("<!DOCTYPE html>"), "empty page is valid HTML");
  assert(
    emptyHtml.includes("No budget runs have been recorded yet."),
    "empty state message present",
  );

  const unsafeMachine = 'host-<script>alert("x")</script> & co';
  const e1 = sampleEntry(
    "2026-11-27T07:00:00.000Z",
    "1111aaaa2222",
    "feature/<bad>",
    'fix "quotes" & <tags>',
    unsafeMachine,
    200.0,
    3000,
  );
  const e2 = sampleEntry(
    "2026-11-28T07:00:00.000Z",
    "3333bbbb4444",
    "main",
    "faster check & codegen",
    unsafeMachine,
    180.0,
    2700,
  );

  const html = renderPage([
    {
      key: machineKey(unsafeMachine),
      machine: unsafeMachine,
      entries: [e1, e2],
    },
  ]);

  assert(html.startsWith("<!DOCTYPE html>"), "starts with doctype");
  assert(html.includes("<style>"), "has inline stylesheet");
  assert(!html.includes("http://") && !html.includes("https://"), "zero external CDN links");
  assert(html.includes('<svg viewBox="0 0 780 280"'), "contains inline SVG chart");
  assert(html.includes("<polyline "), "plots series polylines for multiple commits");
  assert(html.includes("<circle "), "plots data point circles");
  assert(html.includes("dev build: stage time across commits"), "stage time chart title");
  assert(html.includes("dev build: peak memory across commits"), "peak memory chart title");
  assert(html.includes("release build: stage time across commits"), "release build charted");
  assert(html.includes("overall peak"), "overall peak legend included");
  assert(html.includes("parse"), "parse stage included");
  assert(html.includes("codegen"), "codegen stage included");
  assert(html.includes("clang"), "clang stage included");
  assert(html.includes("-10.0%"), "wall delta calculated");
  assert(html.includes("1111aaaa"), "short commit hash shown");
  assert(html.includes("3333bbbb"), "second short commit hash shown");

  // Security: dynamic strings are escaped everywhere.
  assert(!html.includes("<script>"), "raw script tag never appears in HTML");
  assert(
    html.includes(escaped(unsafeMachine)),
    "escaped machine name appears",
  );
  assert(
    html.includes("feature/&lt;bad&gt;"),
    "branch name is escaped",
  );
  assert(
    html.includes("fix &quot;quotes&quot; &amp; &lt;tags&gt;"),
    "commit message is escaped",
  );
});
