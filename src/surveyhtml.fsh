// Self-contained one-page HTML report for `fishc survey --html`: project grade and summary KPIs,
// files ranked by porting readiness, dependencies and Node built-ins, and a leaf-first suggested
// port order derived from the internal import graph.
import { existsSync, readFileSync } from "std:fs";
import { basename, dirname, join, resolve, sep } from "std:path";
import {
  dependencyCounts,
  GROUPS,
  type Dependencies,
  type Dependency,
  type Group,
} from "./deps.fsh";
import {
  readinessFromScans,
  surveyWithScans,
  type Blocker,
  type Builtin,
  type FileScan,
  type Readiness,
  type Report,
  type RoleCount,
  type RuleCount,
} from "./survey.fsh";

// One step in the suggested port order: a targeted file, its readiness, the internal project files
// it imports, how many project files import it, and whether cycle-breaking chose it early.
export type PortStep = {
  file: string;
  lines: usize;
  read: boolean;
  rewrites: usize;
  blockers: Blocker[];
  dependsOn: string[];
  usedBy: usize;
  cycle: boolean;
};

export type HtmlSurvey = {
  name: string;
  report: Report;
  files: Readiness[];
  order: PortStep[];
};

// Escapes HTML text and attribute values to prevent markup injection.
export function escapeHtml(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function normalized(path: string): string {
  let out = path.split(sep).join("/");
  while (out.startsWith("./")) out = out.slice(2);
  return out;
}

// Project name from package.json when present, else the directory's basename.
function projectName(dir: string): string {
  const pkgPath = join(dir, "package.json");
  if (existsSync(pkgPath)) {
    try {
      const parsed = JSON.parse<{ name?: string }>(readFileSync(pkgPath, "utf8"));
      if (parsed.name !== undefined && parsed.name!.trim() !== "")
        return parsed.name!;
    } catch (_e) {}
  }
  const base = basename(resolve(dir));
  return base !== "" ? base : dir;
}

// Resolves a relative import specifier from `fromFile` against the known project file paths.
function resolveLocal(
  fromFile: string,
  specifier: string,
  known: Ref<Set<string>>,
): string | undefined {
  const fromDir = dirname(normalized(fromFile));
  const raw = normalized(
    fromDir === "." ? specifier : join(fromDir, specifier),
  );
  let candidates: string[] = [raw];
  const jsStem = raw.replace(/\.(mjs|cjs|jsx|js)$/, "");
  if (jsStem !== raw) {
    candidates.push(`${jsStem}.ts`);
    candidates.push(`${jsStem}.tsx`);
    candidates.push(`${jsStem}.mts`);
  }
  candidates.push(`${raw}.ts`);
  candidates.push(`${raw}.tsx`);
  candidates.push(`${raw}.mts`);
  candidates.push(`${raw}/index.ts`);
  candidates.push(`${raw}/index.tsx`);
  candidates.push(`${raw}/index.mts`);
  for (const c of candidates) {
    const clean = normalized(c);
    if (known.has(clean)) return clean;
  }
  return undefined;
}

function blockerTotal(blockers: Ref<Blocker[]>): usize {
  let n: usize = 0;
  for (const b of blockers) n += b.count;
  return n;
}

function compareReadiness(a: Ref<Readiness>, b: Ref<Readiness>): i64 {
  if (a.blockers.length !== b.blockers.length)
    return (a.blockers.length as i64) - (b.blockers.length as i64);
  const found = (blockerTotal(a.blockers) as i64) - (blockerTotal(b.blockers) as i64);
  if (found !== 0) return found;
  if (a.rewrites !== b.rewrites)
    return (a.rewrites as i64) - (b.rewrites as i64);
  return a.file < b.file ? -1 : a.file > b.file ? 1 : 0;
}

// Leaf-first topological port order from internal imports, breaking ties by readiness so teams
// port independent, ready files before the files that import them.
export function portOrder(
  scans: Ref<FileScan[]>,
  ranked: Ref<Readiness[]>,
): PortStep[] {
  let known = new Set<string>();
  let byFile = new Map<string, Readiness>();
  for (const r of ranked) {
    const key = normalized(r.file);
    known.add(key);
    byFile.set(key, r.clone());
  }

  let deps = new Map<string, string[]>();
  let dependents = new Map<string, string[]>();
  for (const k of known) {
    deps.set(k, []);
    dependents.set(k, []);
  }

  for (const f of scans) {
    const key = normalized(f.file);
    if (!known.has(key)) continue;
    let fileDeps: string[] = [];
    for (const spec of f.imports) {
      const target = resolveLocal(key, spec, known);
      if (target === undefined || target === key) continue;
      if (!fileDeps.includes(target!)) {
        fileDeps.push(target!);
        let list = dependents.get(target!)!;
        list.push(key);
        dependents.set(target!, list);
      }
    }
    fileDeps.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    deps.set(key, fileDeps);
  }

  let remaining = new Map<string, usize>();
  let unvisited = new Set<string>();
  for (const k of known) {
    remaining.set(k, deps.get(k)!.length);
    unvisited.add(k);
  }

  let order: PortStep[] = [];
  while (unvisited.size > 0) {
    let available: string[] = [];
    for (const k of unvisited) {
      if (remaining.get(k)! === 0) available.push(k);
    }
    const cycle = available.length === 0;
    const chosen = (() => {
      if (!cycle) {
        available.sort((a, b) => compareReadiness(byFile.get(a)!, byFile.get(b)!));
        return available[0]!;
      }
      // Break an import cycle deterministically by fewest remaining dependencies, then readiness.
      let rest: string[] = [...unvisited];
      rest.sort((a, b) => {
        const ra = remaining.get(a)!;
        const rb = remaining.get(b)!;
        if (ra !== rb) return (ra as i64) - (rb as i64);
        return compareReadiness(byFile.get(a)!, byFile.get(b)!);
      });
      return rest[0]!;
    })();
    unvisited.delete(chosen);
    const r = byFile.get(chosen)!;
    const fileDeps = deps.get(chosen)!;
    const usedBy = dependents.get(chosen)!.length;
    order.push({
      file: r.file,
      lines: r.lines,
      read: r.read,
      rewrites: r.rewrites,
      blockers: r.blockers,
      dependsOn: fileDeps,
      usedBy,
      cycle,
    });
    const affected = dependents.get(chosen)!;
    for (const dep of affected) {
      if (!unvisited.has(dep)) continue;
      const prev = remaining.get(dep)!;
      if (prev > 0) remaining.set(dep, prev - 1);
    }
  }
  return order;
}

export function htmlSurvey(dir: string, exclude: string[] = []): HtmlSurvey {
  const { report, scans } = surveyWithScans(dir, exclude);
  const files = readinessFromScans(scans);
  const order = portOrder(scans, files);
  return { name: projectName(dir), report, files, order };
}

export function surveyHtml(dir: string, exclude: string[] = []): string {
  return formatReportHtml(htmlSurvey(dir, exclude));
}

function plural(n: usize, what: string): string {
  return `${n} ${what}${n === 1 ? "" : "s"}`;
}

function gradeClass(g: string | null): string {
  if (g === "A" || g === "B") return "badge-ok";
  if (g === "C") return "badge-warn";
  return "badge-bad";
}

function statusBadge(read: boolean, blockers: Ref<Blocker[]>): string {
  if (!read) return '<span class="badge badge-bad">unread</span>';
  if (blockers.length === 0)
    return '<span class="badge badge-ok">ready</span>';
  return '<span class="badge badge-warn">waiting</span>';
}

function blockersCell(blockers: Ref<Blocker[]>): string {
  if (blockers.length === 0) return '<span class="muted">-</span>';
  return blockers
    .map((b) => `<code>${escapeHtml(b.name)}</code> (${b.count})`)
    .join(", ");
}

function depBadge(group: Group): string {
  if (group === "std") return '<span class="badge badge-ok">std</span>';
  if (group === "pure") return '<span class="badge badge-info">pure JS/TS</span>';
  if (group === "planned")
    return '<span class="badge badge-warn">planned</span>';
  if (group === "native")
    return '<span class="badge badge-bad">native addon</span>';
  return '<span class="badge badge-muted">not installed</span>';
}

function depNote(d: Ref<Dependency>): string {
  const eq: Ref<{ name: string; planned: boolean } | undefined> = d.equivalent;
  if (eq !== undefined)
    return `${eq.planned ? "Planned: " : "Use "}${escapeHtml(eq.name)}`;
  if (d.group === "native")
    return "Native addon; needs a Fish library or C binding";
  if (d.group === "pure") return "Pure JS/TS; runs via bundled JS engine";
  return "Install node_modules to inspect";
}

function groupRank(g: Group): usize {
  for (let i: usize = 0; i < GROUPS.length; i++)
    if (GROUPS[i]! === g) return i;
  return GROUPS.length;
}

function builtinInFish(b: Ref<Builtin>): string {
  const e: Ref<{ name: string; planned: boolean; rewrite: boolean } | undefined> =
    b.equivalent;
  if (e === undefined) return "nothing planned";
  return `${e.planned ? "planned" : e.rewrite ? "rewrite" : "in std"}: ${e.name}`;
}

function ruleTable(rules: Ref<RuleCount[]>, heading: string): string[] {
  let rows: string[] = [];
  for (const x of rules) {
    if (x.count === 0) continue;
    if (rows.length === 10) break;
    const e = x.examples[0]!.clone();
    const loc = `${e.file}:${e.line}:${e.col}`;
    const note =
      e.note !== undefined && e.note !== ""
        ? ` <span class="muted">(${escapeHtml(e.note!)})</span>`
        : "";
    rows.push(
      `<tr><td class="num">${x.count}</td><td><code>${escapeHtml(x.id)}</code></td><td>${escapeHtml(x.title)}</td><td><code>${escapeHtml(loc)}</code>${note}</td></tr>`,
    );
  }
  if (rows.length === 0) return [];
  return [
    `<section>`,
    `<h2>${escapeHtml(heading)}</h2>`,
    "<table>",
    '<tr><th class="num">count</th><th>rule</th><th>detail</th><th>first seen</th></tr>',
    ...rows,
    "</table>",
    "</section>",
  ];
}

const STYLE =
  "body{font-family:system-ui,sans-serif;max-width:68rem;margin:2rem auto;padding:0 1rem;line-height:1.5;color:#111827}" +
  "h1,h2,h3{margin-top:1.75rem}h1{margin-top:0}" +
  "p.lead{color:#4b5563;margin-top:-.5rem}" +
  "nav.toc{display:flex;flex-wrap:wrap;gap:.5rem;margin:1rem 0}" +
  "nav.toc a{border:1px solid #d1d5db;border-radius:4px;padding:.2rem .6rem;text-decoration:none;color:#1d4ed8;font-size:.9rem}" +
  ".kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(11rem,1fr));gap:.75rem;margin:1rem 0}" +
  ".kpi{border:1px solid #d1d5db;border-radius:6px;padding:.75rem .9rem;background:#f9fafb}" +
  ".kpi-label{font-size:.78rem;text-transform:uppercase;letter-spacing:.04em;color:#6b7280}" +
  ".kpi-value{font-size:1.45rem;font-weight:700;margin-top:.15rem}" +
  ".kpi-sub{font-size:.82rem;color:#4b5563;margin-top:.15rem}" +
  "table{border-collapse:collapse;width:100%;margin:1rem 0;font-size:.9rem}" +
  "th,td{border:1px solid #ccc;padding:.35rem .6rem;text-align:left;vertical-align:top}" +
  "th{background:#f9fafb}th.num,td.num{text-align:right;white-space:nowrap}" +
  "code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:.86em}" +
  ".badge{display:inline-block;padding:.1rem .45rem;border-radius:999px;font-size:.78rem;font-weight:600;white-space:nowrap}" +
  ".badge-ok{background:#d1fae5;color:#065f46}" +
  ".badge-warn{background:#fef3c7;color:#92400e}" +
  ".badge-bad{background:#fee2e2;color:#991b1b}" +
  ".badge-info{background:#dbeafe;color:#1e40af}" +
  ".badge-muted{background:#e5e7eb;color:#374151}" +
  ".muted{color:#6b7280}";

// Renders a complete self-contained HTML5 survey report.
export function formatReportHtml(data: Ref<HtmlSurvey>): string {
  const r: Ref<Report> = data.report;
  const totalLines = r.lines + r.unread.lines;
  const share =
    totalLines === 0
      ? 0
      : Math.round(((r.lines * 100) as f64) / (totalLines as f64));
  const gradeLabel = r.grade !== null ? `Grade ${r.grade}` : "No grade";
  const readyCount = data.files.filter(
    (f) => f.read && f.blockers.length === 0,
  ).length;
  const totalBlockers = r.counts.reject + r.counts.unsupported;

  let out: string[] = [
    "<!DOCTYPE html>",
    '<html lang="en">',
    "<head>",
    '<meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1">',
    `<title>Fish survey: ${escapeHtml(data.name)}</title>`,
    `<style>${STYLE}</style>`,
    "</head>",
    "<body>",
    `<h1>Fish survey: ${escapeHtml(data.name)}</h1>`,
    '<p class="lead">Portability report generated by <code>fishc survey --html</code>.</p>',
    '<nav class="toc" aria-label="Sections">',
    '<a href="#summary">Summary</a>',
    '<a href="#files">Files by readiness</a>',
    '<a href="#port-order">Suggested port order</a>',
    '<a href="#dependencies">Dependencies</a>',
    "</nav>",
  ];

  // Summary KPIs.
  out.push('<section id="summary">');
  out.push("<h2>Summary</h2>");
  out.push('<div class="kpis">');
  out.push(
    `<div class="kpi"><div class="kpi-label">Grade</div><div class="kpi-value"><span class="badge ${gradeClass(r.grade)}">${escapeHtml(gradeLabel)}</span></div><div class="kpi-sub">score ${r.score} per 1000 lines${share < 100 ? ` (${share}% read)` : ""}</div></div>`,
  );
  out.push(
    `<div class="kpi"><div class="kpi-label">Files</div><div class="kpi-value">${r.files}</div><div class="kpi-sub">${readyCount} ready${r.unread.files > 0 ? `, ${r.unread.files} unread` : ""}</div></div>`,
  );
  const ported: Ref<RoleCount | undefined> = r.ported;
  const lineSub =
    ported !== undefined
      ? `${plural(ported.files, "file")} (${plural(ported.lines, "line")}) already in Fish`
      : r.unread.lines > 0
        ? `${plural(r.unread.lines, "unread line")}`
        : "non-blank lines read";
  out.push(
    `<div class="kpi"><div class="kpi-label">Lines</div><div class="kpi-value">${r.lines}</div><div class="kpi-sub">${escapeHtml(lineSub)}</div></div>`,
  );
  out.push(
    `<div class="kpi"><div class="kpi-label">Blockers</div><div class="kpi-value">${totalBlockers}</div><div class="kpi-sub">${r.counts.reject} rejected, ${r.counts.unsupported} waiting on Fish</div></div>`,
  );
  out.push(
    `<div class="kpi"><div class="kpi-label">Rewrites</div><div class="kpi-value">${r.counts.guided + r.counts.auto}</div><div class="kpi-sub">${r.counts.guided} guided, ${r.counts.auto} auto-fix</div></div>`,
  );
  out.push("</div>");
  out.push("</section>");

  // Files ranked by readiness.
  out.push('<section id="files">');
  out.push("<h2>Files ranked by readiness</h2>");
  out.push(
    `<p>${readyCount} of ${plural(data.files.length, "targeted file")} wait on nothing in Fish, ordered easiest to port first.</p>`,
  );
  if (data.files.length === 0) {
    out.push("<p>No targeted TypeScript files found.</p>");
  } else {
    out.push("<table>");
    out.push(
      '<tr><th class="num">#</th><th>file</th><th>status</th><th class="num">lines</th><th class="num">rewrites</th><th>blockers</th></tr>',
    );
    for (let i: usize = 0; i < data.files.length; i++) {
      const f: Ref<Readiness> = data.files[i]!;
      out.push(
        `<tr><td class="num">${i + 1}</td><td><code>${escapeHtml(f.file)}</code></td><td>${statusBadge(f.read, f.blockers)}</td><td class="num">${f.lines}</td><td class="num">${f.rewrites}</td><td>${blockersCell(f.blockers)}</td></tr>`,
      );
    }
    out.push("</table>");
  }
  out.push("</section>");

  // Suggested port order.
  out.push('<section id="port-order">');
  out.push("<h2>Suggested port order</h2>");
  out.push(
    "<p>Leaf-first order from the internal import graph, porting independent and ready files before the files that import them.</p>",
  );
  if (data.order.length === 0) {
    out.push("<p>No files to order.</p>");
  } else {
    out.push("<table>");
    out.push(
      '<tr><th class="num">step</th><th>file</th><th>status</th><th>depends on</th><th class="num">imported by</th><th class="num">rewrites</th><th>blockers</th></tr>',
    );
    for (let i: usize = 0; i < data.order.length; i++) {
      const s: Ref<PortStep> = data.order[i]!;
      const depCell =
        s.dependsOn.length === 0
          ? '<span class="muted">leaf</span>'
          : s.dependsOn.map((d) => `<code>${escapeHtml(d)}</code>`).join(", ") +
            (s.cycle ? ' <span class="badge badge-warn">cycle</span>' : "");
      out.push(
        `<tr><td class="num">${i + 1}</td><td><code>${escapeHtml(s.file)}</code></td><td>${statusBadge(s.read, s.blockers)}</td><td>${depCell}</td><td class="num">${s.usedBy}</td><td class="num">${s.rewrites}</td><td>${blockersCell(s.blockers)}</td></tr>`,
      );
    }
    out.push("</table>");
  }
  out.push("</section>");

  // Dependencies and Node built-ins.
  out.push('<section id="dependencies">');
  out.push("<h2>Dependencies</h2>");
  const deps: Ref<Dependencies | undefined> = r.dependencies;
  if (deps === undefined) {
    out.push("<p>No <code>package.json</code> dependencies found.</p>");
  } else {
    out.push(`<p>${escapeHtml(dependencyCounts(deps))}.</p>`);
    if (deps.problem !== undefined && deps.problem !== "")
      out.push(`<p class="muted">${escapeHtml(deps.problem!)}</p>`);
    if (deps.list.length > 0) {
      let sorted = deps.list.slice();
      sorted.sort((a, b) => {
        const ga = groupRank(a.group);
        const gb = groupRank(b.group);
        if (ga !== gb) return (ga as i64) - (gb as i64);
        return a.name < b.name ? -1 : a.name > b.name ? 1 : 0;
      });
      out.push("<table>");
      out.push(
        "<tr><th>package</th><th>version</th><th>scope</th><th>status</th><th>Fish equivalent / notes</th></tr>",
      );
      for (const d of sorted) {
        out.push(
          `<tr><td><code>${escapeHtml(d.name)}</code></td><td><code>${escapeHtml(d.version)}</code></td><td>${d.dev ? "dev" : "prod"}</td><td>${depBadge(d.group)}</td><td>${depNote(d)}</td></tr>`,
        );
      }
      out.push("</table>");
    }
  }

  const builtins: Ref<Builtin[] | undefined> = r.builtins;
  if (builtins !== undefined && builtins.length > 0) {
    out.push("<h3>Node built-ins</h3>");
    out.push("<table>");
    out.push(
      '<tr><th>module</th><th class="num">files</th><th class="num">waiting</th><th>in Fish</th><th>used</th></tr>',
    );
    for (const b of builtins) {
      const fns =
        b.functions.length === 0
          ? '<span class="muted">-</span>'
          : b.functions
              .map(
                (fn) =>
                  `<code>${escapeHtml(fn.name)}</code> (${fn.files}${fn.fish ? "" : ", not in Fish"})`,
              )
              .join(", ");
      out.push(
        `<tr><td><code>node:${escapeHtml(b.module)}</code></td><td class="num">${b.used}</td><td class="num">${b.files}</td><td>${escapeHtml(builtinInFish(b))}</td><td>${fns}</td></tr>`,
      );
    }
    out.push("</table>");
  }
  out.push("</section>");

  // Top rewrites and waiting on Fish.
  for (const line of ruleTable(
    r.rules.filter((x) => x.action !== "auto"),
    "Top rewrites",
  ))
    out.push(line);
  for (const line of ruleTable(r.waiting, "Waiting on Fish")) out.push(line);

  // Files left out of the grade.
  if (r.apart.length > 0) {
    out.push("<section>");
    out.push("<h2>Not graded</h2>");
    out.push(
      "<p>Files excluded from the grade because a Fish port does not target their role.</p>",
    );
    out.push("<table>");
    out.push(
      '<tr><th>role</th><th class="num">files</th><th class="num">lines</th><th>rule</th><th>example</th></tr>',
    );
    for (const a of r.apart) {
      out.push(
        `<tr><td>${escapeHtml(a.role)}</td><td class="num">${a.files.length}</td><td class="num">${a.lines}</td><td>${escapeHtml(a.rule)}</td><td><code>${escapeHtml(a.files[0]!)}</code></td></tr>`,
      );
    }
    out.push("</table>");
    out.push("</section>");
  }

  out.push("</body>");
  out.push("</html>");
  return out.join("\n") + "\n";
}
