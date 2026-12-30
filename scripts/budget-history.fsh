// Self-build budget history: per-machine JSONL storage and a static HTML page with inline SVG
// charts plotting each stage's wall time and peak memory across commits.
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";

export type Phase = {
  stage: string;
  ms: f64;
  cpu: f64;
  peak: i64;
  children: i64;
};

export type Build = {
  kind: string;
  wall: f64;
  cpu: f64;
  peak: i64;
  footprint: i64;
  size: i64;
  phases: Phase[];
};

export type HistoryEntry = {
  recorded: string;
  commit: string;
  branch: string;
  message?: string;
  machine: string;
  os: string;
  builds: Build[];
};

export type MachineHistory = {
  key: string;
  machine: string;
  entries: HistoryEntry[];
};

const STAGE_ORDER = [
  "parse",
  "macros",
  "check",
  "moves",
  "comptime",
  "codegen",
  "instrument",
  "split",
  "runtime",
  "compile",
  "clang",
  "link",
];

const PALETTE = [
  "#1d4ed8",
  "#dc2626",
  "#059669",
  "#d97706",
  "#7c3aed",
  "#0891b2",
  "#db2777",
  "#4f46e5",
  "#65a30d",
  "#ea580c",
  "#0d9488",
  "#9333ea",
];

// Sanitize a machine description into a safe filename key.
export function machineKey(name: string): string {
  const lower = name.toLowerCase();
  let out = "";
  let dashed = false;
  for (let i: usize = 0; i < lower.length; i++) {
    const ch = lower.slice(i as i64, (i + 1) as i64);
    const isAlnum =
      (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9");
    if (isAlnum) {
      out += ch;
      dashed = false;
    } else if (out.length > 0 && !dashed) {
      out += "-";
      dashed = true;
    }
  }
  while (out.endsWith("-")) out = out.slice(0, (out.length - 1) as i64);
  return out.length === 0 ? "unknown" : out;
}

export function historyPath(dir: string, machine: string): string {
  return join(dir, `${machineKey(machine)}.jsonl`);
}

export function formatEntry(entry: Ref<HistoryEntry>): string {
  return JSON.stringify(entry);
}

// Parse JSONL history text, skipping blank or malformed lines.
export function parseHistory(text: string): HistoryEntry[] {
  let out: HistoryEntry[] = [];
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (line === "") continue;
    try {
      const entry = JSON.parse<HistoryEntry>(line);
      if (
        entry.recorded === "" ||
        entry.commit === "" ||
        entry.machine === ""
      )
        continue;
      out.push(entry);
    } catch (_e) {
      // Skip corrupt or truncated lines so one bad record does not break the log.
    }
  }
  out.sort((a, b) =>
    a.recorded < b.recorded ? -1 : a.recorded > b.recorded ? 1 : 0,
  );
  return out;
}

// Append one entry to this machine's JSONL history file, creating the directory if needed.
export function appendHistory(
  dir: string,
  entry: Ref<HistoryEntry>,
): string throws IoError {
  mkdirSync(dir, { recursive: true });
  const path = historyPath(dir, entry.machine);
  const existing = existsSync(path) ? readFileSync(path, "utf8") : "";
  const prefix =
    existing.length === 0 || existing.endsWith("\n")
      ? existing
      : `${existing}\n`;
  writeFileSync(path, `${prefix}${formatEntry(entry)}\n`);
  return path;
}

export function readHistoryFile(path: string): HistoryEntry[] throws IoError {
  if (!existsSync(path)) return [];
  return parseHistory(readFileSync(path, "utf8"));
}

// Read every machine's JSONL history from `dir`, sorted by machine key.
export function readAllHistories(dir: string): MachineHistory[] throws IoError {
  if (!existsSync(dir)) return [];
  let names = readdirSync(dir).filter((n) => n.endsWith(".jsonl"));
  names.sort();
  let out: MachineHistory[] = [];
  for (const name of names) {
    const entries = readHistoryFile(join(dir, name));
    if (entries.length === 0) continue;
    const key = name.slice(0, (name.length - 6) as i64);
    const machine = entries[entries.length - 1]!.machine.clone();
    out.push({ key, machine, entries });
  }
  return out;
}

export function escaped(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function bytesToMb(n: i64): f64 {
  return n < 0 ? -1.0 : (n as f64) / 1048576.0;
}

function formatMb(n: i64): string {
  return n < 0 ? "-" : `${bytesToMb(n).toFixed(1)} MB`;
}

function formatSec(sec: f64): string {
  return sec < 0 ? "-" : `${sec.toFixed(1)} s`;
}

function deltaText(now: f64, prev: f64): string {
  if (prev <= 0 || now < 0) return "-";
  const pct = ((now - prev) / prev) * 100.0;
  return `${pct >= 0 ? "+" : ""}${pct.toFixed(1)}%`;
}

function deltaClass(now: f64, prev: f64): string {
  if (prev <= 0 || now < 0) return "";
  const pct = ((now - prev) / prev) * 100.0;
  if (pct > 5.0) return ' class="worse"';
  if (pct < -5.0) return ' class="better"';
  return "";
}

function shortCommit(commit: string): string {
  return commit.length > 8 ? commit.slice(0, 8) : commit;
}

function shortDate(iso: string): string {
  return iso.length >= 16 ? iso.slice(0, 16).replace("T", " ") : iso;
}

function buildOf(entry: Ref<HistoryEntry>, kind: string): Build | undefined {
  for (const b of entry.builds) {
    if (b.kind === kind) return b.clone();
  }
  return undefined;
}

function phaseOf(build: Ref<Build>, stage: string): Phase | undefined {
  for (const p of build.phases) {
    if (p.stage === stage) return p.clone();
  }
  return undefined;
}

// Collect all build kinds present in `entries`, with dev and release first.
function buildKinds(entries: Ref<HistoryEntry[]>): string[] {
  let seen = new Set<string>();
  for (const e of entries) {
    for (const b of e.builds) seen.add(b.kind);
  }
  let out: string[] = [];
  for (const k of ["dev", "release"]) {
    if (seen.has(k)) out.push(k);
  }
  let rest: string[] = [];
  for (const k of seen) {
    if (k !== "dev" && k !== "release") rest.push(k);
  }
  rest.sort();
  for (const k of rest) out.push(k);
  return out;
}

// Collect all stage names present across builds of `kind`, in canonical pipeline order.
function stageNames(entries: Ref<HistoryEntry[]>, kind: string): string[] {
  let seen = new Set<string>();
  for (const e of entries) {
    const b = buildOf(e, kind);
    if (b === undefined) continue;
    for (const p of b!.phases) seen.add(p.stage);
  }
  let out: string[] = [];
  for (const s of STAGE_ORDER) {
    if (seen.has(s)) out.push(s);
  }
  let rest: string[] = [];
  for (const s of seen) {
    if (!STAGE_ORDER.includes(s)) rest.push(s);
  }
  rest.sort();
  for (const s of rest) out.push(s);
  return out;
}

type Series = {
  label: string;
  color: string;
  dashed: boolean;
  values: f64[];
};

function renderChart(
  title: string,
  unit: string,
  commits: Ref<string[]>,
  series: Ref<Series[]>,
): string {
  const width: f64 = 780.0;
  const height: f64 = 280.0;
  const padL: f64 = 64.0;
  const padR: f64 = 20.0;
  const padT: f64 = 20.0;
  const padB: f64 = 46.0;
  const plotW = width - padL - padR;
  const plotH = height - padT - padB;

  let maxVal: f64 = 0.0;
  for (const s of series) {
    for (const v of s.values) {
      if (v > maxVal) maxVal = v;
    }
  }
  if (maxVal <= 0.0) maxVal = 1.0;
  const yMax = maxVal * 1.1;

  const n = commits.length;
  const xAt = (idx: usize): f64 =>
    n <= 1
      ? padL + plotW / 2.0
      : padL + ((idx as f64) / ((n - 1) as f64)) * plotW;
  const yAt = (val: f64): f64 => padT + plotH - (val / yMax) * plotH;

  let out: string[] = [
    `<figure class="chart">`,
    `<figcaption>${escaped(title)}</figcaption>`,
    `<svg viewBox="0 0 ${width.toFixed(0)} ${height.toFixed(0)}" role="img" aria-label="${escaped(title)}">`,
  ];

  // Horizontal grid lines and Y-axis ticks.
  const ticks: usize = 4;
  for (let t: usize = 0; t <= ticks; t++) {
    const val = (yMax * (t as f64)) / (ticks as f64);
    const y = yAt(val);
    out.push(
      `<line x1="${padL.toFixed(1)}" y1="${y.toFixed(1)}" x2="${(width - padR).toFixed(1)}" y2="${y.toFixed(1)}" stroke="#e5e7eb" stroke-width="1"/>`,
    );
    out.push(
      `<text x="${(padL - 8.0).toFixed(1)}" y="${(y + 4.0).toFixed(1)}" text-anchor="end" font-size="11" fill="#6b7280">${val.toFixed(1)} ${escaped(unit)}</text>`,
    );
  }

  // Axes.
  out.push(
    `<line x1="${padL.toFixed(1)}" y1="${padT.toFixed(1)}" x2="${padL.toFixed(1)}" y2="${(padT + plotH).toFixed(1)}" stroke="#9ca3af" stroke-width="1"/>`,
  );
  out.push(
    `<line x1="${padL.toFixed(1)}" y1="${(padT + plotH).toFixed(1)}" x2="${(width - padR).toFixed(1)}" y2="${(padT + plotH).toFixed(1)}" stroke="#9ca3af" stroke-width="1"/>`,
  );

  // X-axis commit labels (thin out if there are many commits).
  const step: usize = n > 12 ? (n / 10) : 1;
  for (let i: usize = 0; i < n; i++) {
    if (i !== 0 && i !== n - 1 && i % step !== 0) continue;
    const x = xAt(i);
    const label = shortCommit(commits[i]!);
    out.push(
      `<text x="${x.toFixed(1)}" y="${(height - 14.0).toFixed(1)}" text-anchor="middle" font-size="10" fill="#6b7280">${escaped(label)}</text>`,
    );
  }

  // Data series polylines and point markers.
  for (const s of series) {
    let pts: string[] = [];
    for (let i: usize = 0; i < s.values.length; i++) {
      const v = s.values[i]!;
      if (v < 0.0) continue;
      pts.push(`${xAt(i).toFixed(1)},${yAt(v).toFixed(1)}`);
    }
    if (pts.length >= 2) {
      const dash = s.dashed ? ' stroke-dasharray="5,3"' : "";
      out.push(
        `<polyline fill="none" stroke="${s.color}" stroke-width="${s.dashed ? "2" : "1.8"}"${dash} points="${pts.join(" ")}"/>`,
      );
    }
    for (let i: usize = 0; i < s.values.length; i++) {
      const v = s.values[i]!;
      if (v < 0.0) continue;
      const tip = `${shortCommit(commits[i]!)} | ${s.label}: ${v.toFixed(1)} ${unit}`;
      out.push(
        `<circle cx="${xAt(i).toFixed(1)}" cy="${yAt(v).toFixed(1)}" r="3.2" fill="${s.color}"><title>${escaped(tip)}</title></circle>`,
      );
    }
  }

  out.push("</svg>");

  // Legend below the chart.
  out.push('<div class="legend">');
  for (const s of series) {
    let latest = "-";
    for (let i = s.values.length; i > 0; i--) {
      if (s.values[i - 1]! >= 0.0) {
        latest = `${s.values[i - 1]!.toFixed(1)} ${unit}`;
        break;
      }
    }
    out.push(
      `<span class="legend-item"><span class="swatch" style="background:${s.color}"></span>${escaped(s.label)} (${escaped(latest)})</span>`,
    );
  }
  out.push("</div>");
  out.push("</figure>");
  return out.join("\n");
}

function renderKindSection(
  entries: Ref<HistoryEntry[]>,
  kind: string,
): string[] {
  // Filter to entries that include this build kind.
  let filtered: HistoryEntry[] = [];
  for (const e of entries) {
    if (buildOf(e, kind) !== undefined) filtered.push(e.clone());
  }
  if (filtered.length === 0) return [];

  let commits: string[] = [];
  for (const e of filtered) commits.push(e.commit.clone());

  const stages = stageNames(filtered, kind);

  // Build time series (in seconds): total wall + each stage.
  let timeSeries: Series[] = [];
  let totalWall: f64[] = [];
  for (const e of filtered) {
    const b = buildOf(e, kind)!;
    totalWall.push(b.wall);
  }
  timeSeries.push({
    label: "total",
    color: "#111827",
    dashed: true,
    values: totalWall,
  });

  for (let si: usize = 0; si < stages.length; si++) {
    const stage = stages[si]!;
    let vals: f64[] = [];
    let anyPositive = false;
    for (const e of filtered) {
      const b = buildOf(e, kind)!;
      const p = phaseOf(b, stage);
      if (p === undefined || p!.ms < 0) {
        vals.push(-1.0);
      } else {
        const sec = p!.ms / 1000.0;
        if (sec > 0.0) anyPositive = true;
        vals.push(sec);
      }
    }
    if (anyPositive) {
      timeSeries.push({
        label: stage,
        color: PALETTE[si % PALETTE.length]!,
        dashed: false,
        values: vals,
      });
    }
  }

  // Build peak memory series (in MB): overall peak + each stage peak.
  let memSeries: Series[] = [];
  let totalPeak: f64[] = [];
  for (const e of filtered) {
    const b = buildOf(e, kind)!;
    totalPeak.push(bytesToMb(b.peak));
  }
  memSeries.push({
    label: "overall peak",
    color: "#111827",
    dashed: true,
    values: totalPeak,
  });

  for (let si: usize = 0; si < stages.length; si++) {
    const stage = stages[si]!;
    let vals: f64[] = [];
    let anyValid = false;
    for (const e of filtered) {
      const b = buildOf(e, kind)!;
      const p = phaseOf(b, stage);
      if (p === undefined || p!.peak < 0) {
        vals.push(-1.0);
      } else {
        anyValid = true;
        vals.push(bytesToMb(p!.peak));
      }
    }
    if (anyValid) {
      memSeries.push({
        label: stage,
        color: PALETTE[si % PALETTE.length]!,
        dashed: false,
        values: vals,
      });
    }
  }

  let out: string[] = [`<h3>${escaped(kind)} build</h3>`];
  out.push('<div class="charts">');
  out.push(
    renderChart(`${kind} build: stage time across commits`, "s", commits, timeSeries),
  );
  out.push(
    renderChart(`${kind} build: peak memory across commits`, "MB", commits, memSeries),
  );
  out.push("</div>");

  // Summary table of runs, newest first.
  out.push("<table>");
  out.push(
    "<tr><th>commit</th><th>branch</th><th>message</th><th>recorded</th><th>wall</th><th>wall delta</th><th>peak</th><th>peak delta</th><th>binary</th></tr>",
  );
  for (let i = filtered.length; i > 0; i--) {
    const cur: Ref<HistoryEntry> = filtered[i - 1]!;
    const b = buildOf(cur, kind)!;
    const prevBuild: Build | undefined =
      i >= 2 ? buildOf(filtered[i - 2]!, kind) : undefined;
    const prevWall = prevBuild === undefined ? -1.0 : prevBuild!.wall;
    const prevPeak =
      prevBuild === undefined ? -1.0 : bytesToMb(prevBuild!.peak);
    const curPeak = bytesToMb(b.peak);
    const msg = cur.message ?? "";
    out.push(
      `<tr><td><code>${escaped(shortCommit(cur.commit))}</code></td><td>${escaped(cur.branch)}</td><td>${escaped(msg)}</td><td>${escaped(shortDate(cur.recorded))}</td><td>${escaped(formatSec(b.wall))}</td><td${deltaClass(b.wall, prevWall)}>${escaped(deltaText(b.wall, prevWall))}</td><td>${escaped(formatMb(b.peak))}</td><td${deltaClass(curPeak, prevPeak)}>${escaped(deltaText(curPeak, prevPeak))}</td><td>${escaped(formatMb(b.size))}</td></tr>`,
    );
  }
  out.push("</table>");
  return out;
}

const STYLE =
  "body{font-family:system-ui,sans-serif;max-width:68rem;margin:2rem auto;padding:0 1rem;line-height:1.5;color:#111827}" +
  "h1,h2,h3{margin-top:1.5rem}nav.machines{display:flex;flex-wrap:wrap;gap:.5rem;margin:1rem 0}" +
  "nav.machines a{border:1px solid #d1d5db;border-radius:4px;padding:.25rem .6rem;text-decoration:none;color:#1d4ed8;font-size:.9rem}" +
  ".charts{display:grid;grid-template-columns:1fr;gap:1.5rem;margin:1rem 0}" +
  "figure.chart{margin:0;border:1px solid #e5e7eb;border-radius:6px;padding:1rem;background:#fff}" +
  "figure.chart figcaption{font-weight:600;margin-bottom:.5rem}" +
  "figure.chart svg{width:100%;height:auto;display:block}" +
  ".legend{display:flex;flex-wrap:wrap;gap:.75rem;margin-top:.75rem;font-size:.82rem;color:#374151}" +
  ".legend-item{display:inline-flex;align-items:center;gap:.35rem}" +
  ".swatch{width:10px;height:10px;border-radius:2px;display:inline-block}" +
  "table{border-collapse:collapse;width:100%;margin:1rem 0;font-size:.9rem}" +
  "th,td{border:1px solid #d1d5db;padding:.35rem .55rem;text-align:left}" +
  "th{background:#f9fafb}.worse{color:#b91c1c;font-weight:600}.better{color:#047857;font-weight:600}";

// Render the complete self-contained HTML page for all recorded machines.
export function renderPage(histories: Ref<MachineHistory[]>): string {
  let out: string[] = [
    "<!DOCTYPE html>",
    '<html lang="en">',
    "<head>",
    '<meta charset="utf-8">',
    "<title>Fish self-build budget history</title>",
    `<style>${STYLE}</style>`,
    "</head>",
    "<body>",
    "<h1>Fish self-build budget history</h1>",
    "<p>Cold self-build wall time per stage and peak resident memory across commits, recorded per machine by <code>scripts/budget.fsh --record</code>.</p>",
  ];

  if (histories.length === 0) {
    out.push("<p>No budget runs have been recorded yet.</p>");
  } else {
    out.push('<nav class="machines" aria-label="Machines">');
    for (const h of histories) {
      out.push(
        `<a href="#machine-${escaped(h.key)}">${escaped(h.machine)} (${h.entries.length})</a>`,
      );
    }
    out.push("</nav>");

    for (const h of histories) {
      out.push(`<section id="machine-${escaped(h.key)}">`);
      out.push(
        `<h2>${escaped(h.machine)} <small>(${h.entries.length} run${h.entries.length === 1 ? "" : "s"})</small></h2>`,
      );
      const kinds = buildKinds(h.entries);
      for (const kind of kinds) {
        for (const line of renderKindSection(h.entries, kind)) out.push(line);
      }
      out.push("</section>");
    }
  }

  out.push("</body>");
  out.push("</html>");
  return out.join("\n") + "\n";
}
