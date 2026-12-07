// `fishc explain-borrows`: a file's source with a line under each place where ownership does
// something, from what the move checker logged and the ownership errors the check gave.
import { lineStarts, locate, shown, type BorrowEvent, type CompileError, type Names } from "./diag.fsh";
import type { Stmt } from "./parser.fsh";

// What is printed under a source line: where on it, how far it is underlined, and its lines of
// text. `order` keeps marks at one spot as they were given.
type Mark = { start: usize; line: usize; col: usize; width: usize; lines: string[]; order: usize };

// The checker stops a body at its first ownership error, so nothing after it was looked at.
const UNANALYSED = "the rest of this function isn't analysed past this error";

// A loan's text without the word that tells a mutable loan from a shared one.
function shared(text: string): string {
  return text.replace(" mutably", "");
}

function mark(src: string, start: usize, end: usize, lines: string[], order: usize): Mark {
  const at = locate(src, start);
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
export function lineRange(src: string, first: usize, last: usize): { start: usize; end: usize } | string {
  const starts = lineStarts(src);
  const count = src.endsWith("\n") ? starts.length - 1 : starts.length;
  if (first < 1 || last < first) return `'${first}-${last}' isn't a range of lines; give a line, or the first and last lines as in 3-7`;
  if (first > count) return `line ${first} is past the end of the file, which has ${count} line${count === 1 ? "" : "s"}`;
  const end = last < starts.length ? starts[last]! - 1 : src.length;
  return { start: starts[first - 1]!, end };
}

// Where an offset is, as JSON members named `line` and `col`.
function placed(src: string, offset: usize, line: string, col: string): string {
  const at = locate(src, offset);
  return `"${line}":${at.line},"${col}":${at.col}`;
}

// What `explainBorrows` shows, as versioned JSON for editors and tools: each move, borrow and
// ownership conflict in source order, with its 1-based line and column, its end (exclusive) and
// offsets; a borrow says whether it is mutable and the line its last use is on.
export function explainJson(src: string, file: string, events: Ref<BorrowEvent[]>, errors: Ref<CompileError[]>, only?: { start: usize; end: usize }): string {
  const names: Names = { local: new Set(), madeUp: new Map() };
  let found: { start: usize; order: usize; json: string }[] = [];
  const within = (start: usize): boolean => only === undefined || (start >= only.start && start < only.end);
  for (const e of distinct(events)) {
    if (!within(e.start)) continue;
    let json = `{"kind":"${e.kind === "move" ? "move" : "borrow"}",${placed(src, e.start, "line", "col")},${placed(src, e.end, "endLine", "endCol")},"start":${e.start},"end":${e.end},"message":${JSON.stringify(shown(e.text, names))}`;
    if (e.kind === "lend") json += `,"mutable":${e.text !== shared(e.text)}`;
    if (e.until !== undefined) json += `,"until":${locate(src, e.until).line}`;
    found.push({ start: e.start, order: found.length, json: `${json}}` });
  }
  for (const e of errors) {
    if (!within(e.start)) continue;
    let json = `{"kind":"conflict",${placed(src, e.start, "line", "col")},${placed(src, e.end, "endLine", "endCol")},"start":${e.start},"end":${e.end},"code":"${e.code}","message":${JSON.stringify(shown(e.message, names))}`;
    if (e.note !== undefined) json += `,"note":{${placed(src, e.note.start, "line", "col")},"message":${JSON.stringify(shown(e.note.message, names))}}`;
    found.push({ start: e.start, order: found.length, json: `${json}}` });
  }
  found.sort((a, b) => (a.start !== b.start ? (a.start < b.start ? -1 : 1) : a.order < b.order ? -1 : 1));
  return `{"version":1,"file":${JSON.stringify(file)},"events":[${found.map((f) => f.json).join(",")}]}`;
}

// `src`, the text of `file`, with `events` and `errors` under the lines they are on, their
// offsets into `src`. With `only`, just the lines that range covers.
export function explainBorrows(src: string, file: string, events: Ref<BorrowEvent[]>, errors: Ref<CompileError[]>, only?: { start: usize; end: usize }): string {
  const kept = distinct(events);
  const names: Names = { local: new Set(), madeUp: new Map() };
  let marks: Mark[] = [];
  for (const e of kept) {
    if (only !== undefined && (e.start < only.start || e.start >= only.end)) continue;
    let text = shown(e.text, names);
    if (e.until !== undefined) {
      const ends = locate(src, e.until).line;
      text += ends === locate(src, e.start).line ? " to the end of this line" : ` until line ${ends}`;
    }
    marks.push(mark(src, e.start, e.end, [text], marks.length));
  }
  for (const e of errors) {
    if (only !== undefined && (e.start < only.start || e.start >= only.end)) continue;
    let lines = [`error[${e.code}]: ${shown(e.message, names)}`];
    if (e.note !== undefined) lines.push(`line ${locate(src, e.note.start).line}: ${shown(e.note.message, names)}`);
    lines.push(UNANALYSED);
    marks.push(mark(src, e.start, e.end, lines, marks.length));
  }
  let text = src.split("\n");
  if (text.length > 0 && text[text.length - 1]! === "") text.pop();
  const first = only === undefined ? 1 : locate(src, only.start).line;
  const last = only === undefined ? text.length : Math.min(text.length, locate(src, only.end).line);
  if (marks.length === 0) return `nothing moves or is lent in ${only === undefined ? file : `lines ${first} to ${last} of ${file}`}`;
  marks.sort((a, b) => (a.start !== b.start ? (a.start < b.start ? -1 : 1) : a.order < b.order ? -1 : 1));
  const gutter = String(last).length;
  let out: string[] = [];
  let next: usize = 0;
  for (let n = first; n <= last; n++) {
    out.push(` ${" ".repeat(gutter - String(n).length)}${n} | ${text[n - 1]!}`);
    for (; next < marks.length && marks[next]!.line === n; next++) {
      const m: Ref<Mark> = marks[next]!;
      const under = ` ${" ".repeat(gutter)} | ${" ".repeat(m.col - 1)}`;
      out.push(`${under}${"^".repeat(m.width)} ${m.lines[0]!}`);
      for (let i: usize = 1; i < m.lines.length; i++) out.push(`${under}${" ".repeat(m.width)} ${m.lines[i]!}`);
    }
  }
  return out.join("\n");
}

// The functions a file's statements declare, for picking one by name: each top-level function
// by its name, and each class's constructor, methods and accessors as `Class.name`.
export function functionsIn(program: Ref<Stmt[]>): { name: string; start: usize; end: usize }[] {
  let out: { name: string; start: usize; end: usize }[] = [];
  for (const top of program) {
    const s: Ref<Stmt> = top.kind === "export" ? top.body : top;
    if (s.kind === "function" && s.body !== undefined) out.push({ name: s.name, start: s.start, end: s.end });
    if (s.kind !== "class" || s.name === undefined) continue;
    for (const m of s.members) {
      let name: string | undefined = undefined;
      if (m.kind === "constructor") name = "constructor";
      else if (m.kind === "method" && typeof m.name === "string") name = m.name;
      else if (m.kind === "get" && typeof m.name === "string") name = m.name;
      else if (m.kind === "set" && typeof m.name === "string") name = m.name;
      if (name !== undefined) out.push({ name: `${s.name}.${name}`, start: m.start, end: m.end });
    }
  }
  return out;
}
