import { CATALOGS, message, translated, translatedFound } from "./messages.fsh";

// The names a compilation made up, which a message shows as the user knows them. `local` holds
// the names local declarations are hoisted under, 'Point@0', and a macro's private names,
// 'helper@m0', each shown as written; `madeUp` maps a name like a test's function, `test "x"`, to
// how it reads, as the test it is. Only names recorded here are rewritten, so text a user wrote,
// like a string "user@1", is left alone.
// It also maps a generic class's name with its long arguments hashed, `Box<#k3j2h1>`, which its
// members are named by, to the whole name.
export type Names = { local: Set<string>; madeUp: Map<string, string> };

// How a message reads: without the suffix a top-level name takes to tell it apart from another
// file's (`helper-fsh2`), and with made-up names shown as the user knows them.
export function shown(text: string, names: Ref<Names>): string {
  let out = spelledOut(text, names);
  for (const [name, display] of names.madeUp)
    if (!isClass(name)) out = quotedAs(out, name, display);
  return out.replace(/(?<=[\w$])-fsh\d+\b/g, "");
}

// `text` with each `'name'` in it, or `'name-fsh2'` for another file's, as `display`.
function quotedAs(text: string, name: string, display: string): string {
  let out = "";
  let from: usize = 0;
  for (
    let found = text.indexOf(`'${name}`);
    found >= 0;
    found = text.indexOf(`'${name}`, from as i64)
  ) {
    const at = found as usize;
    let end = at + name.length + 1;
    if (text.startsWith("-fsh", end as i64)) {
      let digits = end + 4;
      while (
        digits < text.length &&
        text.charAt(digits as i64) >= "0" &&
        text.charAt(digits as i64) <= "9"
      )
        digits++;
      if (digits > end + 4) end = digits;
    }
    // `'name.clone()'` is what to write, so a name shown as code is shown there too.
    if (text.charAt(end as i64) === "." && display.startsWith("'")) {
      out += text.slice(from as i64, at as i64) + display.slice(0, -1);
      from = end;
      continue;
    }
    if (text.charAt(end as i64) !== "'") {
      out += text.slice(from as i64, (at + 1) as i64);
      from = at + 1;
      continue;
    }
    out += text.slice(from as i64, at as i64) + display;
    from = end + 1;
  }
  return out + text.slice(from as i64);
}

// Whether a made-up name is a class's hashed one.
function isClass(name: string): boolean {
  return name.includes("<#") && name.endsWith(">");
}

// `text` with each generic class in it named whole.
function spelledOut(text: string, names: Ref<Names>): string {
  if (!text.includes("<#")) return text;
  let out = text;
  for (const [short, whole] of names.madeUp)
    if (isClass(short)) out = out.replaceAll(short, whole);
  return out;
}

// `text` with the hoisted names in it as they were written.
export function written(text: string, names: Ref<Names>): string {
  return text.replace(/([\w$]+)@m?\d+/g, (m, name: string) =>
    names.local.has(m) ? name : m,
  );
}

// Another location an error refers to, like where a value was moved. One raised by key carries
// the catalog's `key` and its `args`, as an error raised through `catalogued` does.
export type Note = {
  message: string;
  start: usize;
  end: usize;
  key?: string;
  args?: string[];
};

// A note whose message is the catalog's `key` with `args`, raised with its English text.
export function noted(
  key: string,
  args: string[],
  start: usize,
  end: usize,
): Note {
  return { message: message(key, args), start, end, key, args };
}

export function copyNote(n: Ref<Note>): Note {
  return n.key === undefined
    ? { message: n.message, start: n.start, end: n.end }
    : {
        message: n.message,
        start: n.start,
        end: n.end,
        key: n.key!,
        args: [...n.args!],
      };
}

export function copyNotes(notes: Ref<Note[]>): Note[] {
  return notes.map((n) => copyNote(n));
}

// One source-range replacement in program offset space, resolved to a file via `sourceOf`.
export type TextEdit = { start: usize; end: usize; text: string };
// Fixes are ordered by preference: shared borrows first, mutable borrows/let next, clones last.
export type FixKind =
  | "borrow"
  | "mut"
  | "clone"
  | "match"
  | "cast"
  | "rename"
  | "convert"
  | "import"
  | "spawn"
  | "throws";
export type Fix = {
  message: string;
  edits: TextEdit[];
  kind: FixKind;
  // When true, the fix is offered in the editor but not applied automatically by `fishc fix`.
  manual?: boolean;
};
// Missing members for a class that fails an `implements` check, used by the editor quick fix.
export type ImplementStub = {
  trait: string;
  classStart: usize;
  classEnd: usize;
  members: string[];
};

// A move or a loan the move checker made, for a run that asked its session to log them: the
// span of what moved or was lent, what happened as a message says it, and for a loan a variable
// holds, where its holder is last used. Offsets are the program's, as an error's are.
export type BorrowEvent = {
  kind: "move" | "lend";
  start: usize;
  end: usize;
  text: string;
  until?: usize;
};

// A file of a program other than the one an error is rendered against, from `base` on. `moves`
// is set once `fishc watch` checks it again from what it kept: the nodes it kept hold their
// first positions, and each stretch of those, as its start, its end and its start in `src` now,
// says where they are now. `made` marks the one standing for the code macros made, whose `src` is
// empty: where each of its offsets is written.
export type Source = {
  base: usize;
  src: string;
  file: string;
  moves?: [usize, usize, usize][];
  made?: Made;
};

// Where an offset into a source's file is in its text now.
export function movedOffset(s: Ref<Source>, offset: usize): usize {
  if (s.moves === undefined) return offset;
  for (const [a, b, x] of s.moves!)
    if (offset >= a && offset < b) return offset - a + x;
  // The end of a span is just past its stretch.
  for (const [a, b, x] of s.moves!)
    if (offset === b && b > a) return offset - a + x;
  return offset;
}

// Where the code macros make is placed, past every file and before std's prelude. A quote's nodes
// are all written at one place, and what is spliced among them at others, so the order they run in
// can't be read off where they are written: src/placed.fsh gives each a place of its own here, in
// order. A table, `made`, says where each of those offsets is written. The moves check keys loans by
// offsets and fractions down to 1/65536, which an `f64` holds exactly only below 2 ** 37.
export const MADE_BASE: usize = 2 ** 36;

// Where the code macros make is written. `at` has a place for each offset from `MADE_BASE`. Nodes
// that share an edge, as `f` and `f(x)` do, share its offset though they may be written apart:
// `apart` has the span of each whose edges `at` gives another's place for, by `apartKey`.
export type Made = { at: usize[]; apart: Map<usize, [usize, usize]> };

export function apartKey(start: usize, end: usize): usize {
  return (start - MADE_BASE) * 2 ** 27 + (end - start);
}

export function copyMade(made: Ref<Made>): Made {
  let apart = new Map<usize, [usize, usize]>();
  for (const [k, [start, end]] of made.apart) apart.set(k, [start, end]);
  return { at: [...made.at], apart };
}

// Where the code at `offset` is written, in a program whose files are `sources`.
export function placeOf(sources: Ref<Source[]>, offset: usize): usize {
  if (offset < MADE_BASE || offset >= 2 * MADE_BASE) return offset;
  const i = sources.findIndex((s) => s.made !== undefined);
  return i < 0 ? offset : writtenIn(sources[i as usize]!.made!, offset);
}

// Where what stands from `start` to `end` starts as it is written.
export function startOf(
  sources: Ref<Source[]>,
  start: usize,
  end: usize,
): usize {
  if (start < MADE_BASE || start >= 2 * MADE_BASE) return start;
  const i = sources.findIndex((s) => s.made !== undefined);
  return i < 0 ? start : spanIn(sources[i as usize]!.made!, start, end)[0];
}

// Where the code at `offset` is written, through `made`. One no macro made, or past those made so far,
// which only a macro's own node can claim, is given back.
export function writtenIn(made: Ref<Made>, offset: usize): usize {
  if (offset < MADE_BASE || offset - MADE_BASE >= made.at.length) return offset;
  return made.at[offset - MADE_BASE]!;
}

// The span `start` to `end` as it is written, or just where it starts when its ends are written
// apart, as those of an expression spliced from two places are.
export function spanIn(
  made: Ref<Made>,
  start: usize,
  end: usize,
): [usize, usize] {
  if (start >= MADE_BASE && start < 2 * MADE_BASE && end >= start) {
    const own = made.apart.get(apartKey(start, end));
    if (own !== undefined) return [own[0], own[1]];
  }
  const from = writtenIn(made, start);
  const to = writtenIn(made, end);
  return from !== start && (to < from || to - from >= 2 ** 24)
    ? [from, from + 1]
    : [from, to];
}

// `e`, each error it groups, and what they refer to, at the spans they are written at.
export function errorIn(made: Ref<Made>, e: CompileError): CompileError {
  let out = e;
  placeIn(made, out);
  for (let i: usize = 0; i < out.errors.length; i++)
    placeIn(made, out.errors[i]!);
  return out;
}

function placeIn(made: Ref<Made>, e: Mut<CompileError>): void {
  const [start, end] = spanIn(made, e.start, e.end);
  e.start = start;
  e.end = end;
  for (let i: usize = 0; i < e.notes.length; i++) {
    const [from, to] = spanIn(made, e.notes[i]!.start, e.notes[i]!.end);
    e.notes[i]!.start = from;
    e.notes[i]!.end = to;
  }
  if (e.causedBy !== undefined) {
    const [from, to] = spanIn(made, e.causedBy!.start, e.causedBy!.end);
    e.causedBy!.start = from;
    e.causedBy!.end = to;
  }
  for (let i: usize = 0; i < e.fixes.length; i++)
    for (let j: usize = 0; j < e.fixes[i]!.edits.length; j++) {
      const x: Ref<TextEdit> = e.fixes[i]!.edits[j]!;
      const [from, to] = spanIn(made, x.start, x.end);
      e.fixes[i]!.edits[j]!.start = from;
      e.fixes[i]!.edits[j]!.end = to;
    }
  if (e.implementStub !== undefined) {
    const [from, to] = spanIn(
      made,
      e.implementStub!.classStart,
      e.implementStub!.classEnd,
    );
    e.implementStub!.classStart = from;
    e.implementStub!.classEnd = to;
  }
  borrowsIn(made, e.borrows);
}

// The moves and loans logged, at the spans they are written at.
export function borrowsIn(made: Ref<Made>, events: Mut<BorrowEvent[]>): void {
  for (let i: usize = 0; i < events.length; i++) {
    const [from, to] = spanIn(made, events[i]!.start, events[i]!.end);
    events[i]!.start = from;
    events[i]!.end = to;
    if (events[i]!.until !== undefined)
      events[i]!.until = writtenIn(made, events[i]!.until!);
  }
}

// A user-facing compile error pointing at a [start, end) source range, with its code from
// src/codes.fsh. `sources` holds the program's other files, when it spans several, and `names` the
// names its compilation made up, both given by `named` where the error leaves the compilation.
// The code of a note: what comptime code printed, reported beside the warnings at the call that
// printed it, which is neither an error nor a warning.
export const NOTE = "note";

export class CompileError extends Error {
  code: string;
  start: usize;
  end: usize;
  // The other locations the error refers to, in the order they are rendered under it.
  notes: Note[] = [];
  sources: Source[] = [];
  names: Names = { local: new Set(), madeUp: new Map() };
  // The errors a group from one build stands for, in source order; none for a single error.
  errors: CompileError[] = [];
  // The moves and loans logged before the check failed, when its session logs them: the session
  // is dropped with the check, so its log leaves with the error.
  borrows: BorrowEvent[] = [];
  // Machine-applicable candidate fixes, ordered from most preferred (borrows) to fallback (clones).
  fixes: Fix[] = [];
  // The message's key in src/messages.fsh and its arguments, for one raised through `catalogued`.
  key: string = "";
  args: string[] = [];
  // For a parse error, the catalog's message for what was found instead and its arguments, shown
  // after the message as `, found <token>`; empty for any other error.
  found: string = "";
  foundArgs: string[] = [];
  // For an error reported only because another failed first, that error, also its last note. A
  // group shows such errors only when `--all-errors` asks.
  causedBy: Note | undefined = undefined;
  // Missing members for an unsatisfied `implements` clause, when any can be generated.
  implementStub: ImplementStub | undefined = undefined;

  constructor(
    code: string,
    message: string,
    start: usize,
    end: usize = start + 1,
    note?: Note,
  ) {
    super(message);
    this.code = code;
    this.start = start;
    this.end = end;
    if (note !== undefined) this.notes.push(note!);
  }

  clone(): CompileError {
    let out = new CompileError(this.code, this.message, this.start, this.end);
    out.notes = copyNotes(this.notes);
    let sources: Source[] = [];
    for (const s of this.sources)
      sources.push(
        s.moves !== undefined
          ? { base: s.base, src: s.src, file: s.file, moves: [...s.moves!] }
          : { base: s.base, src: s.src, file: s.file },
      );
    out.sources = sources;
    out.names = {
      local: new Set([...this.names.local]),
      madeUp: new Map([...this.names.madeUp]),
    };
    out.errors = this.errors.map((e) => e.clone());
    out.borrows = this.borrows.map((b) => ({ ...b }));
    out.fixes = copyFixes(this.fixes);
    out.key = this.key;
    out.args = [...this.args];
    out.found = this.found;
    out.foundArgs = [...this.foundArgs];
    if (this.causedBy !== undefined) out.causedBy = copyNote(this.causedBy!);
    if (this.implementStub !== undefined)
      out.implementStub = copyImplementStub(this.implementStub!);
    return out;
  }
}

// An error whose message is the catalog's `key` with `args`, raised with its English text.
export function catalogued(
  code: string,
  key: string,
  args: string[],
  start: usize,
  end: usize = start + 1,
): CompileError {
  // A private member is named as written, without the class a subclass's own is kept apart by.
  const shown = args.map((a) =>
    a.startsWith("#") ? a.replace(/^(#[\w$]+)@.*$/, "$1") : a,
  );
  let e = new CompileError(code, message(key, shown), start, end);
  e.key = key;
  e.args = shown;
  return e;
}

// A parse error: the catalog's `key` with `args`, then `, found` and the catalog's `found` with
// `foundArgs`, raised with its English text.
export function foundInstead(
  key: string,
  args: string[],
  found: string,
  foundArgs: string[],
  start: usize,
  end: usize,
): CompileError {
  let e = new CompileError(
    "E0001",
    message("parser.found", [message(key, args), message(found, foundArgs)]),
    start,
    end,
  );
  e.key = key;
  e.args = args;
  e.found = found;
  e.foundArgs = foundArgs;
  return e;
}

// `e`'s message as shown, with `names` the ones its compilation made up: in the language
// `FISH_LANG` names when that language's catalog has it, else as it was raised.
export function said(e: Ref<CompileError>, names: Ref<Names>): string {
  const lang = process.env.FISH_LANG ?? "";
  if (e.key === "" || lang === "") return shown(e.message, names);
  const text =
    e.found === ""
      ? translated(e.key, e.args, lang, CATALOGS)
      : translatedFound(e.key, e.args, e.found, e.foundArgs, lang, CATALOGS);
  return shown(text === undefined ? e.message : written(text!, names), names);
}

// A note's message as shown, in the language `FISH_LANG` names when it was raised by key and that
// language's catalog has it, as `said` shows an error's.
export function noteSaid(n: Ref<Note>, names: Ref<Names>): string {
  const lang = process.env.FISH_LANG ?? "";
  if (n.key === undefined || lang === "") return shown(n.message, names);
  const text = translated(n.key!, n.args!, lang, CATALOGS);
  return shown(text === undefined ? n.message : written(text!, names), names);
}

export function copyFixes(fixes: Ref<Fix[]>): Fix[] {
  let out: Fix[] = [];
  for (const f of fixes) {
    let edits: TextEdit[] = [];
    for (const e of f.edits)
      edits.push({ start: e.start, end: e.end, text: e.text });
    out.push(
      f.manual === true
        ? { message: f.message, edits, kind: f.kind, manual: true }
        : { message: f.message, edits, kind: f.kind },
    );
  }
  return out;
}

export function copyImplementStub(stub: Ref<ImplementStub>): ImplementStub {
  return {
    trait: stub.trait,
    classStart: stub.classStart,
    classEnd: stub.classEnd,
    members: [...stub.members],
  };
}

export function withFixes(e: CompileError, fixes: Fix[]): CompileError {
  let out = e;
  out.fixes = fixes;
  return out;
}

// Several errors from one build, in source order. It reads as its first wherever only one error
// is looked at.
export class CompileErrors extends CompileError {
  constructor(errors: CompileError[]) {
    super(
      errors[0]!.code,
      errors[0]!.message,
      errors[0]!.start,
      errors[0]!.end,
    );
    this.notes = copyNotes(errors[0]!.notes);
    this.fixes = copyFixes(errors[0]!.fixes);
    this.key = errors[0]!.key;
    this.args = [...errors[0]!.args];
    this.found = errors[0]!.found;
    this.foundArgs = [...errors[0]!.foundArgs];
    if (errors[0]!.implementStub !== undefined)
      this.implementStub = copyImplementStub(errors[0]!.implementStub!);
    this.errors = errors;
  }
}

export function compileErrors(errors: CompileError[]): CompileError {
  let out = new CompileError(
    errors[0]!.code,
    errors[0]!.message,
    errors[0]!.start,
    errors[0]!.end,
  );
  out.notes = copyNotes(errors[0]!.notes);
  out.fixes = copyFixes(errors[0]!.fixes);
  out.key = errors[0]!.key;
  out.args = [...errors[0]!.args];
  out.found = errors[0]!.found;
  out.foundArgs = [...errors[0]!.foundArgs];
  if (errors[0]!.implementStub !== undefined)
    out.implementStub = copyImplementStub(errors[0]!.implementStub!);
  out.errors = errors;
  return out;
}

// Gives `e` the names its compilation made up, with the hoisted ones in its messages as written.
export function named(e: CompileError, names: Names): CompileError {
  let out = e;
  rename(out, names);
  for (let i = 0; i < out.errors.length; i++) rename(out.errors[i]!, names);
  // Its classes are named whole already, so it keeps no copy of every class's name.
  let madeUp = new Map<string, string>();
  for (const [k, v] of names.madeUp) if (!isClass(k)) madeUp.set(k, v);
  out.names = { local: names.local, madeUp };
  return out;
}

export function copyNames(names: Ref<Names>): Names {
  let local = new Set<string>();
  for (const n of names.local) local.add(n);
  let madeUp = new Map<string, string>();
  for (const [k, v] of names.madeUp) madeUp.set(k, v);
  return { local, madeUp };
}

// `e`'s messages with the hoisted names in them as written.
function rename(e: Mut<CompileError>, names: Ref<Names>): void {
  e.message = written(spelledOut(e.message, names), names);
  e.args = e.args.map((a) => spelledOut(a, names));
  for (let i: usize = 0; i < e.notes.length; i++) {
    e.notes[i]!.message = written(
      spelledOut(e.notes[i]!.message, names),
      names,
    );
    if (e.notes[i]!.args !== undefined)
      e.notes[i]!.args = e.notes[i]!.args!.map((a) => spelledOut(a, names));
  }
  if (e.implementStub !== undefined) {
    e.implementStub!.trait = written(
      spelledOut(e.implementStub!.trait, names),
      names,
    );
    e.implementStub!.members = e.implementStub!.members.map((m) =>
      written(spelledOut(m, names), names),
    );
  }
}

// Which source an offset is in: the entry file's, or another file's from `sources`, which ends
// with std's when the program was loaded with it.
export function sourceOf(
  src: string,
  file: string,
  offset: usize,
  sources: Ref<Source[]>,
): { src: string; file: string; offset: usize } {
  for (let i = sources.length; i > 0; i--) {
    const other: Ref<Source> = sources[i - 1]!;
    if (offset < other.base) continue;
    if (other.made !== undefined) {
      const at = writtenIn(other.made!, offset);
      return at === offset
        ? { src, file, offset: 0 }
        : sourceOf(src, file, at, sources);
    }
    return {
      src: other.src,
      file: other.file,
      offset: movedOffset(other, offset - other.base),
    };
  }
  return { src, file, offset };
}

// Where each line of a source starts, for locating many offsets in it.
export function lineStarts(src: string): usize[] {
  let starts: usize[] = [0];
  let newline = src.indexOf("\n");
  while (newline >= 0) {
    starts.push((newline as usize) + 1);
    newline = src.indexOf("\n", newline + 1);
  }
  return starts;
}

// 1-based line and column of a source offset, plus the bounds of its line.
export function locate(src: string, offset: usize) {
  return locateIn(src, lineStarts(src), offset);
}

// `locate` through `starts`, the source's `lineStarts`.
export function locateIn(src: string, starts: Ref<usize[]>, offset: usize) {
  let lo: usize = 0;
  let hi = starts.length;
  while (hi - lo > 1) {
    const mid = lo + (hi - lo) / 2;
    if (starts[mid]! <= offset) lo = mid;
    else hi = mid;
  }
  const lineStart = starts[lo]!;
  const lineEnd = lo + 1 < starts.length ? starts[lo + 1]! - 1 : src.length;
  return { line: lo + 1, col: offset - lineStart + 1, lineStart, lineEnd };
}

// The line starts of each text offsets are located in, found once per file.
export class Lines {
  tables: { file: string; length: usize; starts: usize[] }[] = [];

  locate(this: Mut<this>, file: string, src: string, offset: usize) {
    let i: usize = 0;
    while (
      i < this.tables.length &&
      (this.tables[i]!.file !== file || this.tables[i]!.length !== src.length)
    )
      i++;
    if (i === this.tables.length)
      this.tables.push({ file, length: src.length, starts: lineStarts(src) });
    return locateIn(src, this.tables[i]!.starts, offset);
  }
}

// Renders `file:line:col: error[E0201]: msg`, or another `kind` than `error`, followed by the
// source line with a caret underline, then the same for each of its notes. Only errors and warnings show
// the code: lint findings render through here under their rule's name. A group renders each
// error, a blank line apart, then a line counting them, as Rust's does, and how many each file
// has when they span several. Errors with a cause are folded into a line counting them unless
// `all` asks for them. With `colour`, the location, label, message and caret line are painted
// for a terminal, as rustc paints them. An error whose code `explanations` holds is followed by
// that text, the first time its code shows.
export function formatError(
  e: Ref<CompileError>,
  path: string,
  program: string,
  kind = "error",
  colour = false,
  all = false,
  explanations: Map<string, string> = new Map<string, string>(),
): string {
  let lines = new Lines();
  let told = new Set<string>();
  if (e.errors.length > 1) {
    let caused: usize = 0;
    for (const x of e.errors) if (x.causedBy !== undefined) caused++;
    // Errors are never all folded away.
    const folded = all || caused === e.errors.length ? 0 : caused;
    const shown = e.errors.length - folded;
    let out: string[] = [];
    for (const x of e.errors)
      if (folded === 0 || x.causedBy === undefined)
        out.push(
          rendered(x, e, path, program, kind, colour, lines) +
            explained(x.code, explanations, told),
        );
    if (folded > 0)
      out.push(
        `${paint("note", BOLD, colour)}: ${folded === 1 ? message("diag.foldedOne", []) : message("diag.folded", [`${folded}`])}`,
      );
    if (shown > 1)
      out.push(
        `${paint("error", RED, colour)}${paint(`: could not compile due to ${shown} previous errors${perFile(e, folded > 0, path, program)}`, BOLD, colour)}`,
      );
    return out.join("\n\n");
  }
  return (
    rendered(e, e, path, program, kind, colour, lines) +
    explained(e.code, explanations, told)
  );
}

// `code`'s explanation after a blank line, or "" when it has none or `told` already holds it.
function explained(
  code: string,
  explanations: Ref<Map<string, string>>,
  told: Mut<Set<string>>,
): string {
  const text = explanations.get(code);
  if (text === undefined || told.has(code)) return "";
  told.add(code);
  return `\n\n${text}`;
}

// How many of a group's shown errors each file has, in the order the files first appear, as
// `: 2 in a.fsh, 1 in b.fsh`; empty when they are all in one file.
function perFile(
  group: Ref<CompileError>,
  folding: boolean,
  path: string,
  program: string,
): string {
  let files: string[] = [];
  let counts: usize[] = [];
  for (const x of group.errors) {
    if (folding && x.causedBy !== undefined) continue;
    const sources: Ref<Source[]> =
      x.sources.length > 0 ? x.sources : group.sources;
    const file = sourceOf(program, path, x.start, sources).file;
    const i = files.indexOf(file);
    if (i < 0) {
      files.push(file);
      counts.push(1);
    } else counts[i as usize] = counts[i as usize]! + 1;
  }
  if (files.length < 2) return "";
  let parts: string[] = [];
  for (let i: usize = 0; i < files.length; i++)
    parts.push(`${counts[i]!} in ${files[i]!}`);
  return `: ${parts.join(", ")}`;
}

// One error, rendered against its group's sources when it has none of its own, and with the
// names its group's compilation made up.
function rendered(
  e: Ref<CompileError>,
  group: Ref<CompileError>,
  path: string,
  program: string,
  kind: string,
  colour: boolean,
  lines: Mut<Lines>,
): string {
  const as = e.code === NOTE ? "note" : kind;
  const head = as === "error" || as === "warning" ? `${as}[${e.code}]` : as;
  const tone = as === "error" ? RED : as === "warning" ? YELLOW : BOLD;
  const sources: Ref<Source[]> =
    e.sources.length > 0 ? e.sources : group.sources;
  let out = noteLines(
    head,
    said(e, group.names),
    e,
    tone,
    path,
    program,
    sources,
    colour,
    lines,
  );
  for (const n of e.notes)
    out = out.concat(
      noteLines(
        "note",
        noteSaid(n, group.names),
        n,
        BOLD,
        path,
        program,
        sources,
        colour,
        lines,
      ),
    );
  return out.join("\n");
}

// A note's location line, saying `message`, its source line and its caret line.
function noteLines(
  kind: string,
  message: string,
  note: Ref<Note>,
  tone: string,
  path: string,
  program: string,
  sources: Ref<Source[]>,
  colour: boolean,
  lines: Mut<Lines>,
): string[] {
  const { src, file, offset } = sourceOf(program, path, note.start, sources);
  // A position past its text would pad the caret line without end.
  const start = Math.min(offset, src.length);
  // Moved by an edit, the span starts somewhere else in its text now but is as long.
  const end = start + (note.end > note.start ? note.end - note.start : 0);
  const { line, col, lineStart, lineEnd } = lines.locate(file, src, start);
  const width = Math.max(1, Math.min(end, lineEnd) - start);
  const pad = " ".repeat(String(line).length);
  return [
    `${paint(`${file}:${line}:${col}:`, BOLD, colour)} ${paint(kind, tone, colour)}${paint(`: ${message}`, BOLD, colour)}`,
    ` ${line} | ${src.slice(lineStart as i64, lineEnd as i64)}`,
    ` ${pad} | ${" ".repeat(col - 1)}${paint("^".repeat(width), tone, colour)}`,
  ];
}

// `fishc build --json`'s report: each of `found` as a diagnostic of `severity`, a group's errors each
// on their own, with the file, the 1-based line and column, and the offsets into that file, of
// where it starts and ends, and of its notes: the first as `note`, every one in order as `notes`.
// Versioned, so a tool can tell a later shape apart.
export function diagnosticsJson(
  found: Ref<CompileError[]>,
  severity: string,
  path: string,
  program: string,
): string {
  let out: string[] = [];
  for (const group of found) {
    if (group.errors.length > 1)
      for (const e of group.errors)
        out.push(diagnosticJson(e, group, severity, path, program));
    else out.push(diagnosticJson(group, group, severity, path, program));
  }
  return `{"version":1,"diagnostics":[${out.join(",")}]}`;
}

function diagnosticJson(
  e: Ref<CompileError>,
  group: Ref<CompileError>,
  severity: string,
  path: string,
  program: string,
): string {
  const sources: Ref<Source[]> =
    e.sources.length > 0 ? e.sources : group.sources;
  const head = `"severity":${JSON.stringify(e.code === NOTE ? "note" : severity)},"code":${JSON.stringify(e.code)},${rangeJson(said(e, group.names), e, path, program, sources)}`;
  if (e.notes.length === 0) return `{${head}}`;
  let notes: string[] = [];
  for (const n of e.notes)
    notes.push(
      `{${rangeJson(noteSaid(n, group.names), n, path, program, sources)}}`,
    );
  return `{${head},"note":${notes[0]!},"notes":[${notes.join(",")}]}`;
}

// `message` and where it is, as JSON members.
function rangeJson(
  message: string,
  note: Ref<Note>,
  path: string,
  program: string,
  sources: Ref<Source[]>,
): string {
  const { src, file, offset } = sourceOf(program, path, note.start, sources);
  const start = Math.min(offset, src.length);
  const end = Math.min(
    start + (note.end > note.start ? note.end - note.start : 0),
    src.length,
  );
  const from = locate(src, start);
  const to = locate(src, end);
  return `"message":${JSON.stringify(message)},"file":${JSON.stringify(file)},"line":${from.line},"column":${from.col},"endLine":${to.line},"endColumn":${to.col},"start":${start},"end":${end}`;
}

const RED = "1;31";
const YELLOW = "1;33";
const BOLD = "1";

function paint(text: string, tone: string, colour: boolean): string {
  return colour ? `\x1b[${tone}m${text}\x1b[0m` : text;
}

// An error, or each of a group's, as a GitHub Actions workflow command (`::error file=...::`), so a
// CI run marks it on a pull request's changed lines. `kind` "warning" gives `::warning`.
export function githubAnnotations(
  e: Ref<CompileError>,
  path: string,
  program: string,
  kind = "error",
): string {
  let lines = new Lines();
  if (e.errors.length <= 1) return annotation(e, e, path, program, kind, lines);
  let out: string[] = [];
  for (const x of e.errors)
    out.push(annotation(x, e, path, program, kind, lines));
  return out.join("\n");
}

function annotation(
  e: Ref<CompileError>,
  group: Ref<CompileError>,
  path: string,
  program: string,
  kind: string,
  lines: Mut<Lines>,
): string {
  const level = kind === "warning" ? "warning" : "error";
  const sources: Ref<Source[]> =
    e.sources.length > 0 ? e.sources : group.sources;
  const { src, file, offset } = sourceOf(program, path, e.start, sources);
  const start = Math.min(offset, src.length);
  const end = Math.min(
    start + (e.end > e.start ? e.end - e.start : 0),
    src.length,
  );
  const from = lines.locate(file, src, start);
  const to = lines.locate(file, src, end);
  let message = said(e, group.names);
  for (const note of e.notes) {
    const n = sourceOf(program, path, note.start, sources);
    const at = lines.locate(n.file, n.src, Math.min(n.offset, n.src.length));
    message += `\nnote: ${n.file}:${at.line}:${at.col}: ${noteSaid(note, group.names)}`;
  }
  return `::${level} file=${property(file)},line=${from.line},col=${from.col},endLine=${to.line},endColumn=${to.col},title=${property(`${level}[${e.code}]`)}::${escapedData(message)}`;
}

// GitHub's escaping of a workflow command's message, and further of a property's value.
const escapedData = (text: string): string =>
  text.replaceAll("%", "%25").replaceAll("\r", "%0D").replaceAll("\n", "%0A");
const property = (text: string): string =>
  escapedData(text).replaceAll(":", "%3A").replaceAll(",", "%2C");
