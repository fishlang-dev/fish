// `fishc explain-borrows`: a file's source with a line under each place where ownership does
// something, from what the move checker logged and the ownership errors the check gave.
import {
  lineStarts,
  locateIn,
  shown,
  type BorrowEvent,
  type CompileError,
  type Names,
} from "./diag.fsh";
import type { Stmt } from "./parser.fsh";

// What is printed under a source line: where on it, how far it is underlined, and its lines of
// text. `order` keeps marks at one spot as they were given.
type Mark = {
  start: usize;
  line: usize;
  col: usize;
  width: usize;
  lines: string[];
  order: usize;
};

// The checker stops a body at its first ownership error, so nothing after it was looked at.
const UNANALYSED = "the rest of this function isn't analysed past this error";

// A loan's text without the word that tells a mutable loan from a shared one.
function shared(text: string): string {
  return text.replace(" mutably", "");
}

function mark(
  src: string,
  starts: Ref<usize[]>,
  start: usize,
  end: usize,
  lines: string[],
  order: usize,
): Mark {
  const at = locateIn(src, starts, start);
  // A span running past its line is underlined to the line's end.
  const width = Math.max(1, Math.min(end, at.lineEnd) - start);
  return { start, line: at.line, col: at.col, width, lines, order };
}

// Each event once. A loop's body is walked more than once and a generic body once per instance,
// each logging the same events again. A receiver is lent shared while its arguments run and then
// mutably for the call, which the mutable loan alone says.
function distinct(events: Ref<BorrowEvent[]>): BorrowEvent[] {
  let kept: BorrowEvent[] = [];
  let seen = new Map<string, usize>();
  for (const e of events) {
    const key = `${e.kind} ${e.start} ${e.end} ${shared(e.text)}`;
    const same = seen.get(key);
    if (same === undefined) {
      seen.set(key, kept.length);
      kept.push({ ...e });
    } else if (e.text !== shared(e.text)) kept[same] = { ...e };
  }
  return kept;
}

// The offsets lines `first` to `last` of `src` cover, counted from 1, or why they can't be shown.
export function lineRange(
  src: string,
  first: usize,
  last: usize,
): { start: usize; end: usize } | string {
  const starts = lineStarts(src);
  const count = src.endsWith("\n") ? starts.length - 1 : starts.length;
  if (first < 1 || last < first)
    return `'${first}-${last}' isn't a range of lines; give a line, or the first and last lines as in 3-7`;
  if (first > count)
    return `line ${first} is past the end of the file, which has ${count} line${count === 1 ? "" : "s"}`;
  const end = last < starts.length ? starts[last]! - 1 : src.length;
  return { start: starts[first - 1]!, end };
}

// Where an offset is, as JSON members named `line` and `col`.
function placed(
  src: string,
  starts: Ref<usize[]>,
  offset: usize,
  line: string,
  col: string,
): string {
  const at = locateIn(src, starts, offset);
  return `"${line}":${at.line},"${col}":${at.col}`;
}

// What `explainBorrows` shows, as versioned JSON for editors and tools: each move, borrow and
// ownership conflict in source order, with its 1-based line and column, its end (exclusive) and
// offsets; a borrow says whether it is mutable and the line its last use is on.
export function explainJson(
  src: string,
  file: string,
  events: Ref<BorrowEvent[]>,
  errors: Ref<CompileError[]>,
  only?: { start: usize; end: usize },
): string {
  const starts = lineStarts(src);
  const names: Names = { local: new Set(), madeUp: new Map() };
  let found: { start: usize; order: usize; json: string }[] = [];
  const within = (start: usize): boolean =>
    only === undefined || (start >= only.start && start < only.end);
  for (const e of distinct(events)) {
    if (!within(e.start)) continue;
    let json = `{"kind":"${e.kind === "move" ? "move" : "borrow"}",${placed(src, starts, e.start, "line", "col")},${placed(src, starts, e.end, "endLine", "endCol")},"start":${e.start},"end":${e.end},"message":${JSON.stringify(shown(e.text, names))}`;
    if (e.kind === "lend") json += `,"mutable":${e.text !== shared(e.text)}`;
    if (e.until !== undefined)
      json += `,"until":${locateIn(src, starts, e.until).line}`;
    found.push({ start: e.start, order: found.length, json: `${json}}` });
  }
  for (const e of errors) {
    if (!within(e.start)) continue;
    let json = `{"kind":"conflict",${placed(src, starts, e.start, "line", "col")},${placed(src, starts, e.end, "endLine", "endCol")},"start":${e.start},"end":${e.end},"code":"${e.code}","message":${JSON.stringify(shown(e.message, names))}`;
    const notes = e.notes.map(
      (n) =>
        `{${placed(src, starts, n.start, "line", "col")},"message":${JSON.stringify(shown(n.message, names))}}`,
    );
    if (notes.length > 0)
      json += `,"note":${notes[0]!},"notes":[${notes.join(",")}]`;
    found.push({ start: e.start, order: found.length, json: `${json}}` });
  }
  found.sort((a, b) =>
    a.start !== b.start
      ? a.start < b.start
        ? -1
        : 1
      : a.order < b.order
        ? -1
        : 1,
  );
  return `{"version":1,"file":${JSON.stringify(file)},"events":[${found.map((f) => f.json).join(",")}]}`;
}

// `src`, the text of `file`, with `events` and `errors` under the lines they are on, their
// offsets into `src`. With `only`, just the lines that range covers.
export function explainBorrows(
  src: string,
  file: string,
  events: Ref<BorrowEvent[]>,
  errors: Ref<CompileError[]>,
  only?: { start: usize; end: usize },
): string {
  const starts = lineStarts(src);
  const kept = distinct(events);
  const names: Names = { local: new Set(), madeUp: new Map() };
  let marks: Mark[] = [];
  for (const e of kept) {
    if (only !== undefined && (e.start < only.start || e.start >= only.end))
      continue;
    let text = shown(e.text, names);
    if (e.until !== undefined) {
      const ends = locateIn(src, starts, e.until).line;
      text +=
        ends === locateIn(src, starts, e.start).line
          ? " to the end of this line"
          : ` until line ${ends}`;
    }
    marks.push(mark(src, starts, e.start, e.end, [text], marks.length));
  }
  for (const e of errors) {
    if (only !== undefined && (e.start < only.start || e.start >= only.end))
      continue;
    let lines = [`error[${e.code}]: ${shown(e.message, names)}`];
    for (const n of e.notes)
      lines.push(
        `line ${locateIn(src, starts, n.start).line}: ${shown(n.message, names)}`,
      );
    lines.push(UNANALYSED);
    marks.push(mark(src, starts, e.start, e.end, lines, marks.length));
  }
  let text = src.split("\n");
  if (text.length > 0 && text[text.length - 1]! === "") text.pop();
  const first = only === undefined ? 1 : locateIn(src, starts, only.start).line;
  const last =
    only === undefined
      ? text.length
      : Math.min(text.length, locateIn(src, starts, only.end).line);
  if (marks.length === 0)
    return `nothing moves or is lent in ${only === undefined ? file : `lines ${first} to ${last} of ${file}`}`;
  marks.sort((a, b) =>
    a.start !== b.start
      ? a.start < b.start
        ? -1
        : 1
      : a.order < b.order
        ? -1
        : 1,
  );
  const gutter = String(last).length;
  let out: string[] = [];
  let next: usize = 0;
  for (let n = first; n <= last; n++) {
    out.push(` ${" ".repeat(gutter - String(n).length)}${n} | ${text[n - 1]!}`);
    for (; next < marks.length && marks[next]!.line === n; next++) {
      const m: Ref<Mark> = marks[next]!;
      const under = ` ${" ".repeat(gutter)} | ${" ".repeat(m.col - 1)}`;
      out.push(`${under}${"^".repeat(m.width)} ${m.lines[0]!}`);
      for (let i: usize = 1; i < m.lines.length; i++)
        out.push(`${under}${" ".repeat(m.width)} ${m.lines[i]!}`);
    }
  }
  return out.join("\n");
}

// One thing the page shows: a move, a shared or mutable loan, or a conflict, with the lines its
// span covers, the line its lifetime bar ends on and, for a conflict, the line of its note.
type Shown = {
  id: usize;
  kind: "move" | "shared" | "mut" | "conflict";
  start: usize;
  end: usize;
  line: usize;
  last: usize;
  text: string[];
  note?: usize;
};

// Pixels per source line; the bars and arrows beside the source are laid out by it.
const ROW: usize = 20;

function html(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

// What `explainBorrows` shows, as a self-contained HTML page: the source with each span
// highlighted, beside an SVG gutter of lifetime bars for loans (one lane each where they overlap),
// dots for moves and conflicts, and an arrow from each conflict's note to the conflict. Hovering
// anything lights up everything about the same event; the list beside says what each one is.
export function explainHtml(
  src: string,
  file: string,
  events: Ref<BorrowEvent[]>,
  errors: Ref<CompileError[]>,
  only?: { start: usize; end: usize },
): string {
  const starts = lineStarts(src);
  const names: Names = { local: new Set(), madeUp: new Map() };
  const within = (start: usize): boolean =>
    only === undefined || (start >= only.start && start < only.end);
  const lineOf = (offset: usize): usize => locateIn(src, starts, offset).line;
  let items: Shown[] = [];
  for (const e of distinct(events)) {
    if (!within(e.start)) continue;
    const kind: "move" | "shared" | "mut" =
      e.kind === "move" ? "move" : e.text !== shared(e.text) ? "mut" : "shared";
    const line = lineOf(e.start);
    const last = Math.max(
      line,
      e.until !== undefined
        ? lineOf(e.until)
        : lineOf(e.end > e.start ? e.end - 1 : e.start),
    );
    let text = shown(e.text, names);
    if (e.until !== undefined)
      text +=
        last === line ? " to the end of this line" : ` until line ${last}`;
    items.push({
      id: items.length,
      kind,
      start: e.start,
      end: e.end,
      line,
      last,
      text: [text],
    });
  }
  for (const e of errors) {
    if (!within(e.start)) continue;
    let text = [`error[${e.code}]: ${shown(e.message, names)}`];
    let made: Shown = {
      id: items.length,
      kind: "conflict",
      start: e.start,
      end: e.end,
      line: lineOf(e.start),
      last: lineOf(e.start),
      text,
    };
    // The arrow goes to the first note; every note is listed.
    if (e.notes.length > 0) made.note = lineOf(e.notes[0]!.start);
    for (const n of e.notes)
      made.text.push(`line ${lineOf(n.start)}: ${shown(n.message, names)}`);
    made.text.push(UNANALYSED);
    items.push(made);
  }
  items.sort((a, b) =>
    a.start !== b.start ? (a.start < b.start ? -1 : 1) : a.id < b.id ? -1 : 1,
  );
  let source = src.split("\n");
  if (source.length > 0 && source[source.length - 1]! === "") source.pop();
  const first = only === undefined ? 1 : lineOf(only.start);
  const last =
    only === undefined
      ? source.length
      : Math.min(source.length, lineOf(only.end));
  // Each loan's lane: the first whose bars all end above where it starts.
  let lanes: usize[] = [];
  let laneOf = new Map<usize, usize>();
  for (const it of items) {
    if (it.kind !== "shared" && it.kind !== "mut") continue;
    const free = lanes.findIndex((end) => end < it.line);
    const lane: usize = free < 0 ? lanes.length : (free as usize);
    if (lane === lanes.length) lanes.push(it.last);
    else lanes[lane] = it.last;
    laneOf.set(it.id, lane);
  }
  const y = (line: usize): usize =>
    (Math.max(first, Math.min(last, line)) - first) * ROW;
  const width = 52 + lanes.length * 12;
  const height = (last - first + 1) * ROW;
  let svg: string[] = [];
  for (const it of items) {
    const tip = `<title>${html(it.text.join("\n"))}</title>`;
    const lane = laneOf.get(it.id);
    if (lane !== undefined) {
      svg.push(
        `<rect class="bar ${it.kind}" data-e="${it.id}" x="${46 + lane * 12}" y="${y(it.line) + 3}" width="6" height="${y(it.last) - y(it.line) + ROW - 6}" rx="3">${tip}</rect>`,
      );
    } else {
      svg.push(
        `<circle class="dot ${it.kind}" data-e="${it.id}" cx="30" cy="${y(it.line) + ROW / 2}" r="${it.kind === "conflict" ? 6 : 4}">${tip}</circle>`,
      );
    }
    if (it.note !== undefined && it.note! >= first && it.note! <= last) {
      const from = y(it.note!) + ROW / 2;
      const to = y(it.line) + ROW / 2;
      svg.push(
        `<path class="arrow" data-e="${it.id}" d="M 24 ${from} C 2 ${from}, 2 ${to}, 22 ${to}" marker-end="url(#head)">${tip}</path>`,
      );
    }
  }
  let rows: string[] = [];
  for (let n = first; n <= last; n++) {
    const from = starts[n - 1]!;
    const to = from + source[n - 1]!.length;
    // Where a highlight begins or ends on this line, so each piece between is one set of events.
    let cuts: usize[] = [from, to];
    for (const it of items) {
      if (it.start > to || it.end <= from) continue;
      cuts.push(Math.max(from, it.start));
      cuts.push(Math.min(to, it.end));
    }
    cuts.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    let cells = "";
    for (let i: usize = 0; i + 1 < cuts.length; i++) {
      const a = cuts[i]!;
      const b = cuts[i + 1]!;
      if (a === b) continue;
      const over = items.filter((it) => it.start <= a && it.end >= b);
      const piece = html(src.slice(a as i64, b as i64));
      cells +=
        over.length === 0
          ? piece
          : `<span class="hl ${over.map((it) => it.kind).join(" ")}" data-e="${over.map((it) => `${it.id}`).join(" ")}">${piece}</span>`;
    }
    rows.push(
      `<div class="line" id="L${n}"><span class="n">${n}</span>${cells}</div>`,
    );
  }
  const listed = items.map(
    (it) =>
      `<li class="${it.kind}" data-e="${it.id}" data-line="${it.line}"><b>line ${it.line}</b> ${it.text.map((t) => html(t)).join("<br>")}</li>`,
  );
  const title =
    only === undefined ? file : `lines ${first} to ${last} of ${file}`;
  const empty =
    items.length === 0
      ? `<p>nothing moves or is lent in ${html(title)}</p>`
      : "";
  return `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Borrows in ${html(title)}</title>
<style>
:root{--move:#d97706;--shared:#2563eb;--mut:#c026d3;--conflict:#dc2626;--bg:#fff;--fg:#1f2328;--dim:#6e7781;--line:#eaeef2}
@media (prefers-color-scheme:dark){:root{--bg:#0d1117;--fg:#e6edf3;--dim:#8b949e;--line:#21262d}}
body{margin:0;font:14px/1.4 system-ui,sans-serif;background:var(--bg);color:var(--fg)}
header{padding:12px 16px;border-bottom:1px solid var(--line)}h1{font-size:16px;margin:0 0 6px}
.key span{margin-right:14px}.key i{display:inline-block;width:10px;height:10px;border-radius:5px;margin-right:4px;vertical-align:-1px}
main{display:flex;align-items:flex-start}
.code{position:relative;overflow-x:auto;flex:1;padding:8px 0}
.code svg{position:absolute;left:0;top:8px}
pre{margin:0 0 0 ${width}px;font:13px/${ROW}px ui-monospace,SFMono-Regular,Menlo,monospace}
.line{height:${ROW}px;white-space:pre}.n{display:inline-block;width:4ch;margin-right:2ch;text-align:right;color:var(--dim);user-select:none}
.hl{border-radius:3px}.hl.move{background:color-mix(in srgb,var(--move) 25%,transparent)}.hl.shared{background:color-mix(in srgb,var(--shared) 20%,transparent)}
.hl.mut{background:color-mix(in srgb,var(--mut) 22%,transparent)}.hl.conflict{text-decoration:wavy underline var(--conflict)}
.move{fill:var(--move)}.shared{fill:var(--shared)}.mut{fill:var(--mut)}.conflict{fill:var(--conflict)}
.arrow{fill:none;stroke:var(--conflict);stroke-width:1.5}#head path{fill:var(--conflict)}
.on{outline:2px solid var(--fg);outline-offset:1px}rect.on,circle.on{stroke:var(--fg);stroke-width:2;outline:none}path.on{stroke-width:3;outline:none}
aside{width:34%;max-width:440px;border-left:1px solid var(--line);max-height:100vh;overflow:auto;position:sticky;top:0}
ol{list-style:none;margin:0;padding:0}li{padding:6px 12px;border-bottom:1px solid var(--line);border-left:4px solid;cursor:pointer}
li.move{border-left-color:var(--move)}li.shared{border-left-color:var(--shared)}li.mut{border-left-color:var(--mut)}li.conflict{border-left-color:var(--conflict)}
</style></head><body>
<header><h1>${html(title)}</h1><div class="key"><span><i style="background:var(--move)"></i>move</span><span><i style="background:var(--shared)"></i>shared loan</span><span><i style="background:var(--mut)"></i>mutable loan</span><span><i style="background:var(--conflict)"></i>conflict</span></div>${empty}</header>
<main><div class="code"><svg width="${width}" height="${height}" viewBox="0 0 ${width} ${height}" aria-label="lifetimes"><defs><marker id="head" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="8" markerHeight="8" orient="auto"><path d="M0 0L8 4L0 8z"/></marker></defs>${svg.join("")}</svg><pre>${rows.join("")}</pre></div>
<aside><ol>${listed.join("")}</ol></aside></main>
<script>
function lit(ids, on) { ids.forEach(function (id) { document.querySelectorAll('[data-e~="' + id + '"]').forEach(function (x) { x.classList.toggle("on", on); }); }); }
document.querySelectorAll("[data-e]").forEach(function (el) {
  var ids = el.getAttribute("data-e").split(" ");
  el.addEventListener("mouseenter", function () { lit(ids, true); });
  el.addEventListener("mouseleave", function () { lit(ids, false); });
  el.addEventListener("click", function () {
    var line = el.getAttribute("data-line");
    var to = line ? document.getElementById("L" + line) : document.querySelector('li[data-e="' + ids[0] + '"]');
    if (to) to.scrollIntoView({ block: "center", behavior: "smooth" });
  });
});
</script></body></html>
`;
}

// The functions a file's statements declare, for picking one by name: each top-level function
// by its name, and each class's constructor, methods and accessors as `Class.name`.
export function functionsIn(
  program: Ref<Stmt[]>,
): { name: string; start: usize; end: usize }[] {
  let out: { name: string; start: usize; end: usize }[] = [];
  for (const top of program) {
    const s: Ref<Stmt> = top.kind === "export" ? top.body : top;
    if (s.kind === "function" && s.body !== undefined)
      out.push({ name: s.name, start: s.start, end: s.end });
    if (s.kind !== "class" || s.name === undefined) continue;
    for (const m of s.members) {
      let name: string | undefined = undefined;
      if (m.kind === "constructor") name = "constructor";
      else if (m.kind === "method" && typeof m.name === "string") name = m.name;
      else if (m.kind === "get" && typeof m.name === "string") name = m.name;
      else if (m.kind === "set" && typeof m.name === "string") name = m.name;
      if (name !== undefined)
        out.push({ name: `${s.name}.${name}`, start: m.start, end: m.end });
    }
  }
  return out;
}
