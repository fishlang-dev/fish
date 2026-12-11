// The portability leaderboard's content: the releases recorded under benchmarks/rankings, what each
// unblocked against the one before, and the page scripts/leaderboard.fsh writes from them.
import { type Corpus, type Graded, type Pin } from "./pinned.fsh";

// The parts of `fishc survey --rank --json` the page shows; the rest of a record is left unread.
export type Step = { feature: string; files: usize; lines: usize };
export type Ranked = {
  curve: { start: { files: usize; lines: usize; share: f64 }; steps: Step[] };
};
// `grades` is missing from a record made before grades were kept.
export type Release = {
  version: string;
  repos: Pin[];
  grades?: Graded[];
  ranking: Ranked;
};
// A feature the previous release's curve waited on and this one's doesn't, with what waited on it.
export type Unblocked = { feature: string; files: usize; lines: usize };
export type Change = { name: string; then: string; now: string };

/** @throws {Error} */
export function readRelease(text: string): Release {
  let parsed: Release | undefined = undefined;
  try {
    parsed = JSON.parse<Release>(text);
  } catch (e) {
    throw new Error(
      `it isn't a ranking record: ${(e as { message: string }).message}`,
    );
  }
  const r = parsed!;
  if (partsOf(r.version).length === 0)
    throw new Error(`'${r.version}' isn't a release version`);
  return r;
}

// The version's numbers, as in [0, 1, 4] for "0.1.4"; none when it isn't one.
function partsOf(version: string): i64[] {
  const m = /^(\d+)\.(\d+)\.(\d+)\S*$/.exec(version);
  if (m === null) return [];
  return [parseInt(m[1]!)!, parseInt(m[2]!)!, parseInt(m[3]!)!];
}

function older(a: Ref<Release>, b: Ref<Release>): i64 {
  const x = partsOf(a.version);
  const y = partsOf(b.version);
  for (let i: usize = 0; i < 3; i++) if (x[i]! !== y[i]!) return x[i]! - y[i]!;
  return a.version < b.version ? -1 : a.version > b.version ? 1 : 0;
}

// The releases oldest first.
export function ordered(releases: Ref<Release[]>): Release[] {
  let out = releases.slice();
  out.sort((a, b) => older(a, b));
  return out;
}

// What `now` unblocked since `then`: the features `then` still waited on that `now` doesn't, the
// most lines first.
export function unblocked(then: Ref<Release>, now: Ref<Release>): Unblocked[] {
  let waiting = new Set<string>();
  for (const s of now.ranking.curve.steps) waiting.add(s.feature);
  let out: Unblocked[] = [];
  for (const s of then.ranking.curve.steps) {
    if (!waiting.has(s.feature))
      out.push({ feature: s.feature, files: s.files, lines: s.lines });
  }
  out.sort((a, b) => (b.lines as i64) - (a.lines as i64));
  return out;
}

// The repo's grade in the release as shown, "no grade" when too little could be read; undefined
// when the release didn't grade it. Fish reads a null grade as absent, so the two are told apart here.
function gradeIn(r: Ref<Release>, name: string): string | undefined {
  const grades: Ref<Graded[] | undefined> = r.grades;
  if (grades === undefined) return undefined;
  const g = grades.find((x) => x.name === name);
  if (g === undefined) return undefined;
  const grade: Ref<string | null> = g.grade;
  return grade === null ? "no grade" : grade.clone();
}

// The repos graded in both releases whose grade changed.
export function gradeChanges(then: Ref<Release>, now: Ref<Release>): Change[] {
  let out: Change[] = [];
  const grades: Ref<Graded[] | undefined> = now.grades;
  if (grades === undefined) return out;
  for (const g of grades) {
    const before = gradeIn(then, g.name);
    const after = gradeIn(now, g.name)!;
    if (before !== undefined && before !== after)
      out.push({ name: g.name, then: before!, now: after });
  }
  return out;
}

function escaped(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function shown(grade: string | undefined): string {
  return grade ?? "-";
}

// Graded repos by score, the least porting work first, then the ungraded.
function standing(r: Ref<Release>): Graded[] {
  const grades: Ref<Graded[] | undefined> = r.grades;
  let out: Graded[] = grades === undefined ? [] : grades.slice();
  out.sort((a, b) => {
    if (a.grade === null || b.grade === null)
      return (a.grade === null ? 1 : 0) - (b.grade === null ? 1 : 0);
    return a.score < b.score ? -1 : a.score > b.score ? 1 : 0;
  });
  return out;
}

function table(r: Ref<Release>, corpus: Ref<Corpus>): string[] {
  let rows: string[] = [];
  for (const g of standing(r)) {
    const pin = corpus.repos.find((p) => p.name === g.name);
    const name =
      pin === undefined
        ? escaped(g.name)
        : `<a href="${escaped(pin.url)}">${escaped(g.name)}</a>`;
    rows.push(
      `<tr><td>${name}</td><td>${escaped(shown(gradeIn(r, g.name)))}</td><td>${g.score}</td><td>${g.files}</td><td>${g.lines}</td></tr>`,
    );
  }
  for (const p of corpus.repos) {
    if (gradeIn(r, p.name) === undefined)
      rows.push(
        `<tr><td><a href="${escaped(p.url)}">${escaped(p.name)}</a></td><td colspan="4">not graded in this release</td></tr>`,
      );
  }
  return [
    "<table>",
    "<tr><th>repo</th><th>grade</th><th>score per 1000 lines</th><th>files</th><th>lines</th></tr>",
    ...rows,
    "</table>",
  ];
}

function history(releases: Ref<Release[]>, corpus: Ref<Corpus>): string[] {
  let head = "<tr><th>repo</th>";
  for (const r of releases) head += `<th>${escaped(r.version)}</th>`;
  let out = ["<table>", `${head}</tr>`];
  for (const p of corpus.repos) {
    let row = `<tr><td>${escaped(p.name)}</td>`;
    for (const r of releases)
      row += `<td>${escaped(shown(gradeIn(r, p.name)))}</td>`;
    out.push(`${row}</tr>`);
  }
  out.push("</table>");
  return out;
}

function changes(then: Ref<Release> | undefined, now: Ref<Release>): string[] {
  const share = now.ranking.curve.start.share;
  let out = [`<h3>${escaped(now.version)}</h3>`];
  if (then === undefined) {
    out.push(
      `<p>${share}% of the corpus's lines portable; the first release recorded.</p>`,
    );
    return out;
  }
  out.push(
    `<p>${share}% of the corpus's lines portable, from ${then.ranking.curve.start.share}% in ${escaped(then.version)}.</p>`,
  );
  const freed = unblocked(then, now);
  if (freed.length === 0)
    out.push("<p>Unblocked no feature the corpus waited on.</p>");
  else {
    out.push("<ul>");
    for (const u of freed)
      out.push(
        `<li><code>${escaped(u.feature)}</code>, used by ${u.files} files (${u.lines} lines)</li>`,
      );
    out.push("</ul>");
  }
  for (const c of gradeChanges(then, now))
    out.push(
      `<p>${escaped(c.name)}: ${escaped(c.then)} to ${escaped(c.now)}</p>`,
    );
  return out;
}

const STYLE =
  "body{font-family:system-ui,sans-serif;max-width:60rem;margin:2rem auto;padding:0 1rem;line-height:1.5}table{border-collapse:collapse;margin:1rem 0}th,td{border:1px solid #ccc;padding:.25rem .6rem;text-align:left}";

// The whole page: the latest release's grades, every release's grades side by side, then what each
// release unblocked, newest first. `releases` is oldest first.
export function page(corpus: Ref<Corpus>, releases: Ref<Release[]>): string {
  let out = [
    "<!DOCTYPE html>",
    '<html lang="en">',
    "<head>",
    '<meta charset="utf-8">',
    "<title>Fish portability leaderboard</title>",
    `<style>${STYLE}</style>`,
    "</head>",
    "<body>",
    "<h1>Fish portability leaderboard</h1>",
  ];
  out.push(
    "<p>How hard each pinned TypeScript repo is to port to Fish, graded by <code>fishc survey</code> at each release.</p>",
  );
  if (releases.length === 0) {
    out.push("<p>No release has recorded a ranking yet.</p>");
  } else {
    const latest: Ref<Release> = releases[releases.length - 1]!;
    out.push(`<h2>Grades in ${escaped(latest.version)}</h2>`);
    for (const l of table(latest, corpus)) out.push(l);
    out.push("<h2>Grades by release</h2>");
    for (const l of history(releases, corpus)) out.push(l);
    out.push("<h2>What each release unblocked</h2>");
    for (let i = releases.length; i > 0; i--) {
      const now: Ref<Release> = releases[i - 1]!;
      const lines =
        i >= 2 ? changes(releases[i - 2]!, now) : changes(undefined, now);
      for (const l of lines) out.push(l);
    }
  }
  out.push("</body>");
  out.push("</html>");
  return out.join("\n") + "\n";
}
