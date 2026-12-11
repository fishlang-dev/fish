// `fishc lsp`: the Language Server Protocol's JSON-RPC over stdin and stdout.
import { closeSync, openSync, writeSync } from "std:fs";
import { basename, dirname, relative, resolve } from "std:path";
import { fileURLToPath, pathToFileURL } from "std:url";
import type { Checked } from "./check.fsh";
import { type Session } from "./compilation.fsh";
import {
  explainBorrows,
  explainHtml,
  explainJson,
  functionsIn,
} from "./explain.fsh";
import { extractable, extractFunction } from "./extract.fsh";
import { throwFixes } from "./throwfix.fsh";
import { unchanged, type Kept } from "./incremental.fsh";
import { Importable, offered } from "./completion.fsh";
import {
  here,
  Index,
  membersOf,
  staticsOf,
  type Declared,
  type Fn,
  type Member,
  type Typed,
} from "./navigate.fsh";
import type { Ids } from "./ids.fsh";
import { docText } from "./lexer.fsh";
import { parse, type Stmt } from "./parser.fsh";
import { resolveSpecifier, specifierOf } from "./modules.fsh";
import { format } from "./printer.fsh";
import { formatRange } from "./fmt.fsh";
import { testOf } from "./tests.fsh";
import { Queries } from "./queries.fsh";
import { cachedSession } from "./mathlib.fsh";
import {
  CompileError,
  copyNames,
  formatError,
  Lines,
  NOTE,
  said,
  shown,
  sourceOf,
  written,
  type BorrowEvent,
  type Source,
} from "./diag.fsh";
import { STD_BASE } from "./std.fsh";
import { Stuck, stuckFile } from "./stuck.fsh";
import { formatLayouts, layoutsOf } from "./typelayout.fsh";
import type { Type } from "./typing.fsh";
import { compiledOf } from "./emit.fsh";

// The parameters of the methods served, each of which names a document; the methods that take
// none name nothing.
type Params = {
  textDocument?: { uri: string; text?: string };
  contentChanges?: { text: string }[];
  range?: Range;
  position?: Position;
  context?: { includeDeclaration?: boolean; diagnostics?: { code?: string }[] };
  name?: string;
  initializationOptions?: Options;
  settings?: { fsh?: Settings };
  capabilities?: {
    workspace?: {
      inlayHint?: { refreshSupport?: boolean };
      codeLens?: { refreshSupport?: boolean };
    };
    textDocument?: {
      codeAction?: { resolveSupport?: { properties: string[] } };
    };
  };
  // A code action being resolved, as `textDocument/codeAction` gave it.
  data?: { uri: string; range: Range };
  // A call hierarchy item, as `textDocument/prepareCallHierarchy` gave it: the document whose check
  // it was found in, and where the function's name starts in that check.
  item?: { data?: { uri: string; start: usize } };
};
// What the client turns on and off: in `initialize`'s options, and as the editor's `fsh` settings
// in `workspace/didChangeConfiguration`. An empty logPath records nothing.
type Options = { inlayHints?: boolean; codeLens?: boolean; logPath?: string };
type Settings = {
  inlayHints?: { enabled?: boolean };
  codeLens?: { enabled?: boolean };
  lsp?: { logPath?: string };
};
type Message = { id?: i64 | string | null; method?: string; params?: Params };

type Position = { line: usize; character: usize };
type Range = { start: Position; end: Position };
type Location = { uri: string; range: Range };
type Related = { location: Location; message: string };
type Diagnostic = {
  range: Range;
  severity: i64;
  code: string;
  source: string;
  message: string;
  relatedInformation?: Related[];
};
type Item = {
  name: string;
  kind: usize;
  uri: string;
  range: Range;
  selectionRange: Range;
  data: { uri: string; start: usize };
};
type Hint = {
  position: Position;
  label: string;
  paddingLeft: boolean;
  tooltip?: string;
};

// The message bodies whole in `buffer`, and the bytes after them, which wait for more input.
// Each body follows headers ending in a blank line, with `Content-Length` its length in bytes.
export function frames(buffer: Buffer): { bodies: string[]; rest: Buffer } {
  let bodies: string[] = [];
  let at: usize = 0;
  while (true) {
    const end = headersEnd(buffer, at);
    if (end < 0) break;
    const start = (end as usize) + 4;
    const length = /^content-length: *(\d+)/im.exec(
      new TextDecoder().decode(buffer.slice(at as i64, end)),
    );
    // Headers without a length can't say where the body ends; skip them.
    if (length === null) {
      at = start;
      continue;
    }
    const size = (Number(length[1]!) ?? 0) as usize;
    if (buffer.length < start + size) break;
    bodies.push(
      new TextDecoder().decode(
        buffer.slice(start as i64, (start + size) as i64),
      ),
    );
    at = start + size;
  }
  return { bodies, rest: buffer.slice(at as i64) };
}

// Where the blank line ending the headers from `from` starts, or -1 when it hasn't arrived.
function headersEnd(buffer: Ref<Buffer>, from: usize): i64 {
  for (let i = from; i + 3 < buffer.length; i++)
    if (
      buffer[i] === 13 &&
      buffer[i + 1] === 10 &&
      buffer[i + 2] === 13 &&
      buffer[i + 3] === 10
    )
      return i as i64;
  return -1;
}

// LSP's positions count UTF-16 code units, as the compiler's offsets into a JavaScript string do.
// The offset of a position in `src`, clamped to its line's end and to the text's.
function offsetOf(src: string, at: Ref<Position>): usize {
  let start: usize = 0;
  for (let line: usize = 0; line < at.line; line++) {
    const newline = src.indexOf("\n", start as i64);
    if (newline < 0) return src.length;
    start = (newline as usize) + 1;
  }
  const newline = src.indexOf("\n", start as i64);
  const end: usize = newline < 0 ? src.length : (newline as usize);
  return Math.min(start + at.character, end);
}

// `lines` keeps each file's line starts, so a request locating many places scans each text once.
function position(
  lines: Mut<Lines>,
  file: string,
  src: string,
  offset: usize,
): Position {
  const { line, col } = lines.locate(file, src, Math.min(offset, src.length));
  return { line: line - 1, character: col - 1 };
}

// Where a span of the program checked from `path` lies, in whichever of its files holds it; std
// has no file an editor can open.
function located(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  start: usize,
  end: usize,
): Location | undefined {
  if (start >= STD_BASE) return undefined;
  const at = sourceOf(text, path, start, sources);
  const range = {
    start: position(lines, at.file, at.src, at.offset),
    end: position(lines, at.file, at.src, at.offset + (end - start)),
  };
  return { uri: pathToFileURL(resolve(dirname(path), at.file)).href, range };
}

// The diagnostics checking `text`, the document at `path`, gives, with its imports read from the
// open documents, by path, before the disk, and the check itself when there are none, with its
// warnings in this document. An error in another file shows at the document's start, saying where
// it is. `kept` is the last check of this document, which an edit rechecks only the changed bodies
// of; a check that fails gives nothing back, so the next one starts afresh.
/** @throws {Error | IoError} */
export function diagnose(
  session: Session,
  path: string,
  text: string,
  open: Map<string, string>,
  kept: Kept | undefined,
): { diagnostics: Diagnostic[]; kept?: Kept } {
  let queries = new Queries(path, undefined, open, true);
  let looked: string[] = [];
  try {
    let made = queries.checked(session, looked, kept);
    const uri = pathToFileURL(path).href;
    let lines = new Lines();
    let warnings: Diagnostic[] = [];
    for (const w of made.checked.warnings) {
      const at = located(
        lines,
        path,
        text,
        made.loaded.sources,
        w.start,
        w.end,
      );
      if (at !== undefined && at.uri === uri)
        warnings.push({
          range: at.range,
          severity: w.code === NOTE ? 3 : 2,
          code: w.code,
          source: "fish",
          message: said(w, w.names),
        });
    }
    return { diagnostics: warnings, kept: made };
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    let lines = new Lines();
    let diagnostics: Diagnostic[] = [];
    for (const x of errorsOf(e))
      diagnostics.push(diagnostic(lines, x, path, text));
    return { diagnostics };
  }
}

// An error as a diagnostic of the document at `path`; one in another file is shown at its start,
// naming where it is.
function diagnostic(
  lines: Mut<Lines>,
  e: Ref<CompileError>,
  path: string,
  text: string,
): Diagnostic {
  const uri = pathToFileURL(path).href;
  const at = located(lines, path, text, e.sources, e.start, e.end);
  let related: Related[] = [];
  for (const n of e.notes) {
    const there = located(lines, path, text, e.sources, n.start, n.end);
    if (there !== undefined)
      related.push({ location: there, message: shown(n.message, e.names) });
  }
  if (at !== undefined && at.uri === uri)
    return withRelated(
      {
        range: at.range,
        severity: 1,
        code: e.code,
        source: "fish",
        message: said(e, e.names),
      },
      related,
    );
  const elsewhere = sourceOf(text, path, e.start, e.sources);
  const { line, col } = lines.locate(
    elsewhere.file,
    elsewhere.src,
    Math.min(elsewhere.offset, elsewhere.src.length),
  );
  if (at !== undefined)
    related.unshift({ location: at, message: said(e, e.names) });
  return withRelated(
    {
      range: {
        start: { line: 0, character: 0 },
        end: { line: 0, character: 0 },
      },
      severity: 1,
      code: e.code,
      source: "fish",
      message: `${elsewhere.file}:${line}:${col}: ${said(e, e.names)}`,
    },
    related,
  );
}

// A diagnostic with its related places, when it has any.
function withRelated(d: Diagnostic, related: Related[]): Diagnostic {
  let out = d;
  if (related.length > 0) out.relatedInformation = related;
  return out;
}

function before(a: Ref<Position>, b: Ref<Position>): boolean {
  return a.line < b.line || (a.line === b.line && a.character <= b.character);
}

// A type as its program's names read to the user.
function named(checked: Ref<Checked>, t: Type): string {
  return shown(
    written(checked.tables.typing.show(t), checked.tables.names),
    checked.tables.names,
  );
}

// A hint after each fallible call and `await` in `text` within `range`, naming what it can throw.
// A generic body's definition and its instances share nodes, so a place is hinted once. Places are
// mapped through `sources`, so a body a kept check read again is hinted where it is written now.
export function hints(
  checked: Ref<Checked>,
  sources: Ref<Source[]>,
  text: string,
  range: Ref<Range>,
): Hint[] {
  let found = new Map<usize, Hint>();
  let lines = new Lines();
  for (const instance of compiledOf(checked)) {
    for (const [at, raised] of instance.raises.entries()) {
      const end = here(sources, at.end);
      // Past the document's text is another file's.
      if (at.kind === "throw" || end > text.length || found.has(end)) continue;
      const place = position(lines, "", text, end);
      if (!before(range.start, place) || !before(place, range.end)) continue;
      let hint: Hint = {
        position: place,
        label: `throws ${named(checked, raised.from)}`,
        paddingLeft: true,
      };
      if (raised.wrapper !== undefined)
        hint.tooltip = `becomes '${named(checked, raised.to)}' through 'From'`;
      found.set(end, hint);
    }
  }
  let ends = [...found.keys()];
  ends.sort((a, b) => (a as i64) - (b as i64));
  let out: Hint[] = [];
  for (const end of ends) out.push(found.get(end)!);
  return out;
}

// The layout of the type `shown` names in the document, as `fishc layout` prints it, in a block
// to append to a hover; empty when it names no type with a layout, such as a type parameter.
// It checks the document again, so it runs only when a hover asks.
function layoutBlock(path: string, text: string, shown: string): string {
  try {
    return (
      "\n\n```text\n" + formatLayouts(layoutsOf(path, text, shown)) + "```"
    );
  } catch (e) {
    return "";
  }
}

// The name written at `offset`, and where it starts; none after a `.`, where it is a member.
function wordAt(
  text: string,
  offset: usize,
): { word: string; start: usize } | undefined {
  let start = offset;
  while (start > 0 && /[\w$]/.test(text.charAt((start - 1) as i64))) start--;
  let end = offset;
  while (end < text.length && /[\w$]/.test(text.charAt(end as i64))) end++;
  if (
    end === start ||
    /\d/.test(text.charAt(start as i64)) ||
    (start > 0 && text.charAt((start - 1) as i64) === ".")
  )
    return undefined;
  return { word: text.slice(start as i64, end as i64), start };
}

// The doc comment attached to the declaration whose name starts at `at` in `src`: the `/** ... */`
// written just before the words leading up to the name, such as `export async function` or `static`.
// ponytail: a decorator between the comment and the declaration hides the comment; reading the
// parser's attached `doc` instead needs the declaration's node, which the index doesn't keep.
export function docAt(src: string, at: usize): string | undefined {
  let i = at;
  while (true) {
    while (i > 0 && /\s/.test(src.charAt((i - 1) as i64))) i--;
    if (i > 0 && src.charAt((i - 1) as i64) === "*") {
      i--;
      continue;
    }
    let w = i;
    while (w > 0 && /[\w$]/.test(src.charAt((w - 1) as i64))) w--;
    if (
      w === i ||
      !/^(?:export|default|declare|async|function|class|interface|type|enum|namespace|const|let|var|abstract|static|readonly|public|private|protected|override|get|set|accessor)$/.test(
        src.slice(w as i64, i as i64),
      )
    )
      break;
    i = w;
  }
  const before = src.slice(0, i as i64);
  if (!before.endsWith("*/")) return undefined;
  const open = before.lastIndexOf("/**");
  if (open < 0) return undefined;
  const comment = before.slice(open);
  if (
    !/^\/\*\*[^/]/.test(comment) ||
    comment.slice(2, (comment.length - 2) as i64).includes("*/")
  )
    return undefined;
  const doc = docText(comment);
  return doc === "" ? undefined : doc;
}

// The doc comment of the declaration at `decl`, in whichever of the program's files holds it.
function docOf(index: Ref<Index>, decl: Ref<Declared | undefined>): string {
  if (decl === undefined) return "";
  for (const f of index.files) {
    if (decl!.start < f.base || decl!.start >= f.base + f.src.length) continue;
    const doc = docAt(f.src, decl!.start - f.base);
    return doc === undefined ? "" : `\n\n${doc!}`;
  }
  return "";
}

// What hovering at `offset` shows: the type of the expression there, as `name: type` for a name,
// its declaration's doc comment, where the name is declared and how its type is laid out; or, on a
// type's name, its doc comment and layout.
/** @throws {TypeError} */
export function hover(
  checked: Ref<Checked>,
  index: Ref<Index>,
  path: string,
  text: string,
  offset: usize,
): string {
  const typed = index.typedAt(offset);
  const decl = index.declAt(offset);
  const doc = docOf(index, decl);
  let lines = new Lines();
  if (typed === undefined) {
    const w = wordAt(text, offset);
    if (w === undefined) return "null";
    const block = layoutBlock(path, text, w!.word);
    if (block === "" && doc === "") return "null";
    const range = {
      start: position(lines, path, text, w!.start),
      end: position(lines, path, text, w!.start + w!.word.length),
    };
    // A name nothing types, such as a declaration's own, isn't known to be a type's.
    const value =
      block === ""
        ? doc.slice(2)
        : "```fsh\ntype " + w!.word + "\n```" + doc + block;
    return JSON.stringify({ contents: { kind: "markdown", value }, range });
  }
  const t = named(checked, typed!.type);
  let value =
    "```fsh\n" +
    (typed!.name === undefined ? t : `${typed!.name!}: ${t}`) +
    "\n```" +
    doc;
  if (decl !== undefined) {
    const at = located(lines, path, text, index.files, decl!.start, decl!.end);
    if (at !== undefined)
      value += `\n\nDeclared in \`${relative(dirname(path), fileURLToPath(at!.uri))}:${at!.range.start.line + 1}\``;
  }
  value += layoutBlock(path, text, t);
  const range = {
    start: position(lines, path, text, typed!.start),
    end: position(lines, path, text, typed!.end),
  };
  return JSON.stringify({ contents: { kind: "markdown", value }, range });
}

// The places naming the declaration at `offset`, with the declaration itself when `withDecl`;
// std's have no file to show.
export function references(
  index: Ref<Index>,
  path: string,
  text: string,
  offset: usize,
  withDecl: boolean,
): Location[] {
  const decl = index.declAt(offset);
  if (decl === undefined) return [];
  let places: Declared[] = index.usesOf(decl!);
  if (withDecl) places.unshift(decl!);
  let lines = new Lines();
  let out: Location[] = [];
  for (const p of places) {
    const at = located(lines, path, text, index.files, p.start, p.end);
    if (at !== undefined) out.push(at!);
  }
  return out;
}

// The uses of the name at `offset` in the document at `uri`, its declaration among them when the
// declaration is there too.
export function highlights(
  index: Ref<Index>,
  uri: string,
  path: string,
  text: string,
  offset: usize,
): { range: Range }[] {
  const own = pathToFileURL(path).href;
  let out: { range: Range }[] = [];
  for (const l of references(index, path, text, offset, true))
    if (l.uri === own || l.uri === uri) out.push({ range: l.range.clone() });
  return out;
}

// Each relative specifier the document at `path` imports or re-exports from, as a link to the file
// it resolves to; a package's or std's has no file of the program's own, and one naming no file
// links nowhere.
export function links(
  path: string,
  text: string,
): { range: Range; target: string }[] {
  let statements: Stmt[] = [];
  try {
    statements = parse(text, { last: 0 });
  } catch (e) {
    return [];
  }
  let lines = new Lines();
  let out: { range: Range; target: string }[] = [];
  for (const s of statements) {
    const specifier = specifierOf(s);
    if (specifier === undefined || !/^\.\.?(\/|$)/.test(specifier!)) continue;
    let looked: string[] = [];
    let target = "";
    try {
      target = resolveSpecifier(
        path,
        specifier!,
        { start: s.start, end: s.end },
        looked,
      );
    } catch (e) {
      continue;
    }
    // Where the specifier is written: the last place its text appears in the statement.
    const at = text.lastIndexOf(specifier!, s.end as i64);
    if (at < (s.start as i64)) continue;
    const start = at as usize;
    const range = {
      start: position(lines, path, text, start),
      end: position(lines, path, text, start + specifier!.length),
    };
    out.push({ range, target: pathToFileURL(resolve(target)).href });
  }
  return out;
}

// What satisfies the interface or interface member at `offset`, the classes the program passes as
// that interface first; or, at a class or its member, the interfaces and members it satisfies.
export function implementations(
  index: Ref<Index>,
  path: string,
  text: string,
  offset: usize,
): Location[] {
  let lines = new Lines();
  let out: Location[] = [];
  for (const p of index.implementationsAt(offset)) {
    const at = located(lines, path, text, index.files, p.start, p.end);
    if (at !== undefined) out.push(at!);
  }
  return out;
}

// A function as a call hierarchy item, found in the check of the document at `uri`; none for one in std.
function itemOf(
  lines: Mut<Lines>,
  index: Ref<Index>,
  uri: string,
  path: string,
  text: string,
  f: Ref<Fn>,
): Item | undefined {
  const span = located(
    lines,
    path,
    text,
    index.files,
    f.span.start,
    f.span.end,
  );
  const name = located(
    lines,
    path,
    text,
    index.files,
    f.decl.start,
    f.decl.end,
  );
  if (span === undefined || name === undefined) return undefined;
  return {
    name: f.name,
    kind: f.kind,
    uri: span!.uri,
    range: span!.range,
    selectionRange: name!.range,
    data: { uri, start: f.decl.start },
  };
}

// The call hierarchy's answers: the function at `offset`, for `textDocument/prepareCallHierarchy`,
// or the calls into or out of the item's function, each caller or callee with the ranges in the
// caller where it is called.
export function callHierarchy(
  index: Ref<Index>,
  uri: string,
  path: string,
  text: string,
  method: string,
  offset: usize,
  start: usize,
): string {
  let lines = new Lines();
  if (method === "textDocument/prepareCallHierarchy") {
    const f = index.fnAt(offset);
    const item =
      f === undefined ? undefined : itemOf(lines, index, uri, path, text, f!);
    return item === undefined ? "null" : JSON.stringify([item!]);
  }
  const incoming = method === "callHierarchy/incomingCalls";
  let out: string[] = [];
  for (const c of index.callsOf(start, incoming)) {
    const item = itemOf(lines, index, uri, path, text, c.fn);
    if (item === undefined) continue;
    let ranges: Range[] = [];
    for (const a of c.at) {
      const l = located(lines, path, text, index.files, a.start, a.end);
      if (l !== undefined) ranges.push(l!.range);
    }
    out.push(
      `{${JSON.stringify(incoming ? "from" : "to")}:${JSON.stringify(item!)},"fromRanges":${JSON.stringify(ranges)}}`,
    );
  }
  return `[${out.join(",")}]`;
}

// `fishc type`: the type of the expression at 1-based `line` and `col` of `path`, whose text is
// `text`, as hover shows it, then where the name there is declared, relative to `cwd`; empty when
// nothing there has a type or a declaration. The file is checked as an editor checks it.
/** @throws {CompileError | Error | IoError | TypeError} */
export function typeAt(
  session: Session,
  path: string,
  text: string,
  line: usize,
  col: usize,
  cwd: string,
): string {
  let looked: string[] = [];
  const made = new Queries(
    path,
    undefined,
    new Map<string, string>(),
    true,
  ).checked(session, looked, undefined);
  const index = new Index(
    made.checked,
    made.loaded.modules,
    made.loaded.sources,
  );
  const offset = offsetOf(text, { line: line - 1, character: col - 1 });
  let out = "";
  const typed = typedText(made.checked, index, offset);
  if (typed !== undefined) out += `${typed!}\n`;
  const decl = index.declAt(offset);
  let lines = new Lines();
  const at =
    decl === undefined
      ? undefined
      : located(lines, path, text, index.files, decl!.start, decl!.end);
  if (at !== undefined)
    out += `defined at ${relative(cwd, fileURLToPath(at!.uri))}:${at!.range.start.line + 1}:${at!.range.start.character + 1}\n`;
  return out;
}

// The type of the expression at `offset`, as hover names it: `name: type` for a name; undefined
// when nothing there has a type.
export function typedText(
  checked: Ref<Checked>,
  index: Ref<Index>,
  offset: usize,
): string | undefined {
  const typed = index.typedAt(offset);
  if (typed === undefined) return undefined;
  const t = named(checked, typed!.type);
  return typed!.name === undefined ? t : `${typed!.name!}: ${t}`;
}

// The start of the expression a `.` at `end` follows: names, `.`, `?.` and bracketed calls and
// indexes, read backwards.
function chainStart(src: string, end: usize): usize {
  let i = end;
  while (i > 0) {
    const c = src.charAt((i - 1) as i64);
    if (c === ")" || c === "]") {
      const open = c === ")" ? "(" : "[";
      let depth: usize = 0;
      while (i > 0) {
        const d = src.charAt((i - 1) as i64);
        i--;
        if (d === c) depth++;
        else if (d === open) {
          depth--;
          if (depth === 0) break;
        }
      }
      continue;
    }
    // A string literal starts a chain at its opening quote. One ending in an escaped backslash,
    // as "a\\", isn't walked back over, and offers nothing.
    if (c === '"' || c === "'" || c === "`") {
      i--;
      while (
        i > 0 &&
        !(
          src.charAt((i - 1) as i64) === c &&
          (i < 2 || src.charAt((i - 2) as i64) !== "\\")
        )
      )
        i--;
      if (i > 0) i--;
      break;
    }
    if (!/[\w$#]/.test(c)) break;
    while (i > 0 && /[\w$#]/.test(src.charAt((i - 1) as i64))) i--;
    if (i > 0 && src.charAt((i - 1) as i64) === ".") {
      i--;
      if (i > 0 && src.charAt((i - 1) as i64) === "?") i--;
      continue;
    }
    break;
  }
  return i;
}

// Completion items for members, by LSP's kinds: a field, a method, a property, an enum member.
function items(checked: Ref<Checked>, members: Ref<Member[]>): string {
  let out: { label: string; kind: i64; detail?: string }[] = [];
  for (const m of members) {
    let item: { label: string; kind: i64; detail?: string } = {
      label: m.name,
      kind:
        m.kind === "field"
          ? 5
          : m.kind === "method"
            ? 2
            : m.kind === "enumMember"
              ? 20
              : 10,
    };
    if (m.type !== undefined) item.detail = named(checked, m.type!);
    out.push(item);
  }
  return JSON.stringify({ isIncomplete: false, items: out });
}

// The members offered after the `.` before `offset` in `text`, the document at `path`. Code being
// typed doesn't parse with `x.` in it, so the document is checked with the `.` and what follows it
// up to the cursor left out, and the expression ending where the `.` was gives the type. `last`
// holds the last completion's check and index, reused while the open files and every file it read
// are the same, as they are while the member's name is typed.
/** @throws {Error | IoError} */
export function complete(
  session: Session,
  path: string,
  text: string,
  offset: usize,
  open: Map<string, string>,
  last: Mut<Completed[]>,
  held: Ref<Held[]>,
  importable: Mut<Importable>,
): string {
  const none = '{"isIncomplete":false,"items":[]}';
  let start = offset;
  while (start > 0 && /[\w$#]/.test(text.charAt((start - 1) as i64))) start--;
  if (start === 0 || text.charAt((start - 1) as i64) !== ".")
    return start === offset
      ? none
      : names(path, text, start, offset, open, importable);
  let objectEnd = start - 1;
  if (objectEnd > 0 && text.charAt((objectEnd - 1) as i64) === "?") objectEnd--;
  const stripped = text.slice(0, objectEnd as i64) + text.slice(offset as i64);
  const from = chainStart(stripped, objectEnd);
  const name = stripped.slice(from as i64, objectEnd as i64);
  const bare = /^[A-Za-z_$][\w$]*$/.test(name);
  let files = open;
  files.set(path, stripped);
  if (!checkedFor(session, path, files, last)) {
    // A class's or an enum's name alone isn't a value, so the stripped document doesn't check; the
    // document's last clean check, `held`, still declares the statics the name offers.
    if (!bare || held.length === 0) return none;
    const h: Ref<Held> = held[0]!;
    return items(
      h.kept.checked,
      staticsOf(h.kept.checked, h.kept.loaded.modules, name, objectEnd),
    );
  }
  const object = typeEnding(last[0]!.index, from, objectEnd);
  if (object !== undefined) {
    const members = membersOf(last[0]!.kept.checked, object!, objectEnd);
    return items(last[0]!.kept.checked, members);
  }
  if (bare)
    return items(
      last[0]!.kept.checked,
      staticsOf(
        last[0]!.kept.checked,
        last[0]!.kept.loaded.modules,
        name,
        objectEnd,
      ),
    );
  return none;
}

// The names a word being typed from `start` to `offset` completes to, as items; one from another
// file or a std module carries the edit adding its import, and sorts after the names in scope.
function names(
  path: string,
  text: string,
  start: usize,
  offset: usize,
  open: Ref<Map<string, string>>,
  importable: Mut<Importable>,
): string {
  const found = offered(path, text, start, offset, open, importable);
  if (found === undefined) return '{"isIncomplete":false,"items":[]}';
  let lines = new Lines();
  let out: {
    label: string;
    kind: i64;
    detail?: string;
    sortText?: string;
    additionalTextEdits?: { range: Range; newText: string }[];
  }[] = [];
  for (const n of found!) {
    let item: {
      label: string;
      kind: i64;
      detail?: string;
      sortText?: string;
      additionalTextEdits?: { range: Range; newText: string }[];
    } = { label: n.name, kind: n.kind };
    if (n.from !== undefined && n.edit !== undefined) {
      const at = position(lines, path, text, n.edit!.at);
      item.detail = `import from ${JSON.stringify(n.from!)}`;
      item.sortText = `~${n.name}`;
      item.additionalTextEdits = [
        { range: { start: at.clone(), end: at }, newText: n.edit!.text },
      ];
    }
    out.push(item);
  }
  return JSON.stringify({ isIncomplete: false, items: out });
}

// Whether `files` checks, the check kept in `last`, which is reused while the files are the same.
/** @throws {Error | IoError} */
function checkedFor(
  session: Session,
  path: string,
  files: Map<string, string>,
  last: Mut<Completed[]>,
): boolean {
  if (
    last.length > 0 &&
    last[0]!.path === path &&
    sameFiles(last[0]!.files, files) &&
    unchanged(last[0]!.kept.contents, files)
  )
    return true;
  while (last.length > 0) last.pop();
  let looked: string[] = [];
  try {
    const made = new Queries(path, undefined, files.clone(), true).checked(
      session,
      looked,
      undefined,
    );
    const index = new Index(
      made.checked,
      made.loaded.modules,
      made.loaded.sources,
    );
    last.push({ path, files, kept: made, index });
    return true;
  } catch (e) {
    if (e instanceof CompileError) return false;
    throw e;
  }
}

// The type of the widest expression from `from` on that ends at `end`.
function typeEnding(
  index: Ref<Index>,
  from: usize,
  end: usize,
): Type | undefined {
  let found: i64 = -1;
  for (let i: usize = 0; i < index.typed.length; i++) {
    const t: Ref<Typed> = index.typed[i]!;
    if (t.end !== end || t.start < from) continue;
    if (found < 0 || t.start < index.typed[found as usize]!.start)
      found = i as i64;
  }
  return found < 0 ? undefined : index.typed[found as usize]!.type;
}

// The last completion's check: the document it was for, every open file's text it was checked
// with, the stripped document's included, and what it found.
export type Completed = {
  path: string;
  files: Map<string, string>;
  kept: Kept;
  index: Index;
};

function sameFiles(
  a: Ref<Map<string, string>>,
  b: Ref<Map<string, string>>,
): boolean {
  if (a.size !== b.size) return false;
  for (const [k, v] of a) if (b.get(k) !== v) return false;
  return true;
}

// The edit formatting `text` makes: the whole document replaced, or none when it is formatted
// already or doesn't parse. Given `selected`, lines from 1, only the statements they touch are formatted.
export function formatting(text: string, selected?: [i64, i64]): string {
  let formatted = "";
  try {
    formatted =
      selected === undefined
        ? format(text)
        : formatRange(text, selected[0], selected[1]);
  } catch (e) {
    return "null";
  }
  if (formatted === text) return "[]";
  let lines = new Lines();
  return JSON.stringify([
    {
      range: {
        start: { line: 0, character: 0 },
        end: position(lines, "", text, text.length),
      },
      newText: formatted,
    },
  ]);
}

// "Run" and "Debug" lenses above `main` and "Run test" and "Debug test" above each test, whose
// commands the editor runs as `fishc run` and `fishc test <name>`, or builds with `-g` and starts
// a debugger on; a document that doesn't parse has none.
export function lenses(path: string, text: string): string {
  let out: {
    range: Range;
    command: { title: string; command: string; arguments: string[] };
  }[] = [];
  let lines = new Lines();
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(text, ids);
  } catch (e) {
    return "[]";
  }
  for (const s of program) {
    const declared: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (
      declared.kind === "function" &&
      declared.name === "main" &&
      declared.body !== undefined
    ) {
      const range = {
        start: position(lines, path, text, s.start),
        end: position(lines, path, text, s.start),
      };
      out.push({
        range,
        command: { title: "Run", command: "fsh.run", arguments: [path] },
      });
      const again = {
        start: position(lines, path, text, s.start),
        end: position(lines, path, text, s.start),
      };
      out.push({
        range: again,
        command: { title: "Debug", command: "fsh.debug", arguments: [path] },
      });
      continue;
    }
    try {
      const test = testOf(s);
      if (test !== undefined) {
        const range = {
          start: position(lines, path, text, s.start),
          end: position(lines, path, text, s.start),
        };
        out.push({
          range,
          command: {
            title: "Run test",
            command: "fsh.runTest",
            arguments: [path, test!.name],
          },
        });
        const again = {
          start: position(lines, path, text, s.start),
          end: position(lines, path, text, s.start),
        };
        out.push({
          range: again,
          command: {
            title: "Debug test",
            command: "fsh.debugTest",
            arguments: [path, test!.name],
          },
        });
      }
    } catch (e) {
      continue;
    }
  }
  // Every function gets an "Explain borrows" lens; the editor shows them only when asked to.
  for (const f of functionsIn(program)) {
    const range = {
      start: position(lines, path, text, f.start),
      end: position(lines, path, text, f.start),
    };
    out.push({
      range,
      command: {
        title: "Explain borrows",
        command: "fsh.explainBorrows",
        arguments: [path, f.name],
      },
    });
  }
  return JSON.stringify(out);
}

// The errors that are what an explanation shows rather than what stops it.
const OWNERSHIP = new Set(["E0201", "E0202", "E0203", "E0204", "E0205"]);

// `file`, whose text is `src`, checked with `open` holding open files' unsaved text, and explained
// as `explainBorrows` writes it, or as `explainJson` or `explainHtml` do in those formats, under the name `shownAs`, or
// just `only`'s lines; `error` is set instead when the check stopped on anything but an ownership
// error in this file. `fishc explain-borrows` and the `fish/explainBorrows` request both explain
// through it. A check read back from the cache would log nothing, so it checks afresh, and keeps
// only this file's events: another file's offsets start past any this file's text reaches.
/** @throws {Error | IoError} */
export function explainChecked(
  session: Session,
  file: string,
  shownAs: string,
  src: string,
  open: Map<string, string>,
  only?: { start: usize; end: usize },
  format: "text" | "json" | "html" = "text",
): { text: string; error?: CompileError } {
  let logging = session;
  logging.checkCache = false;
  logging.borrows = [];
  let events: BorrowEvent[] = [];
  let errors: CompileError[] = [];
  try {
    let looked: string[] = [];
    const kept = new Queries(file, undefined, open).checked(
      logging,
      looked,
      undefined,
    );
    const logged: Ref<BorrowEvent[] | undefined> =
      kept.checked.tables.session.borrows;
    if (logged !== undefined)
      for (const b of logged) if (b.end <= src.length) events.push({ ...b });
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    if (e.errors.length > 0) for (const x of e.errors) errors.push(x.clone());
    else errors.push(e.clone());
    if (errors.some((x) => !OWNERSHIP.has(x.code) || x.end > src.length))
      return { text: "", error: e };
    for (const b of e.borrows) if (b.end <= src.length) events.push({ ...b });
  }
  const text =
    format === "json"
      ? explainJson(src, shownAs, events, errors, only)
      : format === "html"
        ? explainHtml(src, shownAs, events, errors, only)
        : explainBorrows(src, shownAs, events, errors, only);
  return { text };
}

// The descriptor traffic is recorded to, from `fishc lsp --log` or the client's logPath, when one
// is open.
const LOG = new Lock<i64[]>([]);

// Appends a timestamped line to the log when one is open: `<-` a message received, `->` one sent,
// `!!` an error. A log that can't be written is dropped rather than stopping the server.
function logged(marker: string, text: string) {
  const fd = LOG.update((f): i64 => (f.length > 0 ? f[0]! : -1));
  if (fd < 0) return;
  try {
    writeSync(fd, `[${new Date().toISOString()}] ${marker} ${text}\n`);
  } catch (_e) {
    logTo("");
  }
}

// Records traffic to `path`, appending, from now on, or to nothing for an empty path, closing the
// log before; gives why the log can't be opened, when it can't.
function logTo(path: string): string | undefined {
  const before = LOG.update((f): i64 => (f.length > 0 ? f.pop()! : -1));
  if (before >= 0) {
    try {
      closeSync(before);
    } catch (_e) {
      // A log already gone is closed as far as the server is concerned.
    }
  }
  if (path === "") return undefined;
  try {
    const fd = openSync(path, "a");
    LOG.update((f) => {
      f.push(fd);
    });
  } catch (e) {
    return `fishc can't write the log '${path}': ${e.message}`;
  }
  return undefined;
}

// A message framed as LSP sends one.
function send(body: string) {
  logged("->", body);
  process.stdout.write(
    `Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`,
  );
}

// An error the server reports to the client, recorded in the log as one.
function failed(message: string) {
  logged("!!", message);
  notify("window/logMessage", JSON.stringify({ type: 1, message }));
}

function notify(method: string, params: string) {
  send(
    `{"jsonrpc":"2.0","method":${JSON.stringify(method)},"params":${params}}`,
  );
}

// What a request gives: its result's JSON, or an error with its code.
type Reply = { result: string } | { code: i64; message: string };

// What the server answers, sent in reply to `initialize`.
const CAPABILITIES = {
  textDocumentSync: 1,
  inlayHintProvider: true,
  hoverProvider: true,
  definitionProvider: true,
  referencesProvider: true,
  callHierarchyProvider: true,
  implementationProvider: true,
  typeDefinitionProvider: true,
  documentHighlightProvider: true,
  documentLinkProvider: { resolveProvider: false },
  completionProvider: { triggerCharacters: ["."] },
  documentFormattingProvider: true,
  documentRangeFormattingProvider: true,
  codeLensProvider: { resolveProvider: false },
  codeActionProvider: {
    codeActionKinds: ["quickfix", "refactor.extract"],
    resolveProvider: true,
  },
};

const EXTRACT = "Extract function";
const EXTRACT_KIND = "refactor.extract.function";
const QUICKFIX = "quickfix";

// What a document's last clean check read: its own text and every file's, by path, so a pass over
// the open documents leaves one alone while they read the same, whether or not its check is held.
type Settled = { text: string; contents: Map<string, string | undefined> };

// A document checked cleanly: which one, the text it was checked with, the check itself, which the
// next check of the same document starts from, and the index hover, definition and references read
// from it, made when one first asks, in an array since it is made after the check is held.
export type Held = { uri: string; text: string; kept: Kept; index: Index[] };

// How many documents' checks are held, the least recently checked dropped first, so editing across
// a few open files keeps each one's check incremental while memory stays bounded.
const HELD: usize = 4;

// The server's state: the open documents' text, by URI, and the last clean checks of the most
// recently checked of them. A change is checked once the input that has arrived is read, so a
// burst of edits read together is checked once, and that check starts from the one before it.
class Server {
  shutdown: boolean;
  documents: Map<string, string>;
  held: Held[];
  settled: Map<string, Settled>;
  completed: Completed[];
  // The exports name completion offers to import, kept between requests.
  importable: Importable;
  changed: boolean;
  // Whether inlay hints and code lenses are answered, and whether the client can be asked to ask
  // for them again when either is turned on or off.
  inlayHints: boolean;
  codeLens: boolean;
  refreshHints: boolean;
  refreshLenses: boolean;
  refreshes: i64;
  // Whether the client resolves a code action's edit once it is picked.
  resolvesEdits: boolean;
  // Which errors outlive edit after edit, recorded on this machine only.
  stuck: Stuck;

  constructor() {
    this.shutdown = false;
    this.documents = new Map<string, string>();
    this.held = [];
    this.settled = new Map<string, Settled>();
    this.completed = [];
    this.importable = new Importable();
    this.changed = false;
    this.inlayHints = true;
    this.codeLens = true;
    this.refreshHints = false;
    this.refreshLenses = false;
    this.refreshes = 0;
    this.resolvesEdits = false;
    this.stuck = new Stuck(stuckFile());
  }

  // Applies what the client turned on or off, asking it to fetch hints and lenses again when they
  // changed and it said it can.
  configure(this: Mut<this>, options: Ref<Options>) {
    const hints = options.inlayHints ?? this.inlayHints;
    const lenses = options.codeLens ?? this.codeLens;
    const path = options.logPath;
    if (path !== undefined) {
      const refused = logTo(path!);
      if (refused !== undefined) failed(refused!);
    }
    if (hints !== this.inlayHints && this.refreshHints)
      this.refresh("workspace/inlayHint/refresh");
    if (lenses !== this.codeLens && this.refreshLenses)
      this.refresh("workspace/codeLens/refresh");
    this.inlayHints = hints;
    this.codeLens = lenses;
  }

  // A request to the client, whose empty reply is read and dropped like any message with no method.
  refresh(this: Mut<this>, method: string) {
    this.refreshes += 1;
    send(
      `{"jsonrpc":"2.0","id":"fishc-${this.refreshes}","method":${JSON.stringify(method)}}`,
    );
  }

  exit(): never {
    return process.exit(this.shutdown ? 0 : 1);
  }

  // Where the held check of the document at `uri` is, or -1.
  heldAt(uri: string): i64 {
    for (let i: usize = 0; i < this.held.length; i++)
      if (this.held[i]!.uri === uri) return i as i64;
    return -1;
  }

  // The held check of the document at `uri`, taken out of those held.
  taken(this: Mut<this>, uri: string): Kept | undefined {
    let kept: Kept | undefined = undefined;
    let rest: Held[] = [];
    while (this.held.length > 0) {
      let h = this.held.shift()!;
      if (h.uri === uri) kept = h.kept;
      else rest.push(h);
    }
    this.held = rest;
    return kept;
  }

  // Checks the open document at `uri` and publishes what it found. Each check compiles within a
  // session of its own, since a check uses up the one it is given, and starts from the last check
  // of this document when there is one. When `settling`, a document whose text and every file its
  // last clean check read are as they were is not checked again, since its diagnostics are already
  // published; that holds whether or not its check is still held, so dropping one never makes a
  // pass over the open documents check it from scratch.
  check(this: Mut<this>, uri: string, settling: boolean) {
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:")) return;
    const now = text!;
    try {
      // An open file's unsaved text, and any other's on disk.
      let open = new Map<string, string>();
      for (const [u, t] of this.documents)
        if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const last = this.settled.get(uri);
      if (
        settling &&
        last !== undefined &&
        last!.text === now &&
        unchanged(last!.contents, open)
      )
        return;
      this.settled.delete(uri);
      let kept = this.taken(uri);
      let found = diagnose(
        cachedSession(),
        fileURLToPath(uri),
        now,
        open,
        kept,
      );
      this.noteStuck(uri, now, found.diagnostics);
      notify(
        "textDocument/publishDiagnostics",
        JSON.stringify({ uri, diagnostics: found.diagnostics }),
      );
      if (found.kept !== undefined) {
        this.settled.set(uri, {
          text: now,
          contents: found.kept!.contents.clone(),
        });
        this.held.push({ uri, text: now, kept: found.kept!, index: [] });
        if (this.held.length > HELD) this.held.shift();
      }
    } catch (e) {
      failed(
        `fishc couldn't check ${uri}: ${(e as { message: string }).message}`,
      );
    }
  }

  // Records which errors the document at `uri` shows as it reads `text`, and adds to each error
  // among the costliest its note saying where it is explained or fixed.
  noteStuck(
    this: Mut<this>,
    uri: string,
    text: string,
    diagnostics: Mut<Diagnostic[]>,
  ) {
    let codes: string[] = [];
    for (const d of diagnostics) if (d.severity === 1) codes.push(d.code);
    this.stuck.seen(uri, text, codes);
    for (let i: usize = 0; i < diagnostics.length; i++) {
      if (diagnostics[i]!.severity !== 1) continue;
      const note = this.stuck.note(diagnostics[i]!.code);
      if (note !== undefined)
        diagnostics[i]!.message = `${diagnostics[i]!.message}\n\n${note!}`;
    }
  }

  // Checks every open document, since any may import the one that changed.
  settle(this: Mut<this>) {
    if (!this.changed) return;
    this.changed = false;
    const uris = [...this.documents.keys()];
    for (const uri of uris) this.check(uri, true);
  }

  /** @throws {Error} */
  notified(this: Mut<this>, method: string, params: Ref<Params>) {
    const uri = params.textDocument?.uri ?? "";
    if (method === "exit") this.exit();
    else if (method === "workspace/didChangeConfiguration") {
      const fsh: Ref<Settings | undefined> = params.settings?.fsh;
      if (fsh !== undefined)
        this.configure({
          inlayHints: fsh!.inlayHints?.enabled,
          codeLens: fsh!.codeLens?.enabled,
          logPath: fsh!.lsp?.logPath,
        });
    } else if (method === "textDocument/didOpen") {
      this.documents.set(uri, params.textDocument?.text ?? "");
      this.changed = true;
    } else if (method === "textDocument/didChange") {
      const changes: Ref<{ text: string }[] | undefined> =
        params.contentChanges;
      if (changes === undefined || changes.length === 0)
        throw new Error("a change gave no contentChanges");
      this.documents.set(uri, changes[changes.length - 1]!.text);
      this.changed = true;
    } else if (method === "textDocument/didSave") this.changed = true;
    else if (method === "textDocument/didClose") {
      this.documents.delete(uri);
      const _dropped = this.taken(uri);
      this.settled.delete(uri);
      this.stuck.closed(uri);
      const none: Diagnostic[] = [];
      notify(
        "textDocument/publishDiagnostics",
        JSON.stringify({ uri, diagnostics: none }),
      );
      // Its importers now read it from disk.
      this.changed = true;
    }
  }

  // Whether the held check is of the document at `uri` as it reads now, checking it first when it
  // isn't, so a request made before the change was checked doesn't wait for the next edit.
  current(this: Mut<this>, uri: string): boolean {
    if (!this.fresh(uri)) this.check(uri, false);
    return this.fresh(uri);
  }

  fresh(uri: string): boolean {
    const written = this.documents.get(uri);
    const at = this.heldAt(uri);
    return (
      at >= 0 &&
      written !== undefined &&
      this.held[at as usize]!.text === written!
    );
  }

  // The held check of the document at `uri`, which is fresh, with its index made the first time a
  // request needs it.
  indexed(this: Mut<this>, uri: string): usize {
    const at = this.heldAt(uri) as usize;
    if (this.held[at]!.index.length === 0) {
      const h: Ref<Held> = this.held[at]!;
      const made = new Index(
        h.kept.checked,
        h.kept.loaded.modules,
        h.kept.loaded.sources,
      );
      this.held[at]!.index.push(made);
    }
    return at;
  }

  // Hover, definition, type definition, references and implementations, at the request's position in the held check's document.
  navigate(this: Mut<this>, method: string, params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const at: Ref<Position | undefined> = params.position;
    if (at === undefined || !this.current(uri))
      return method === "textDocument/references" ||
        method === "textDocument/implementation"
        ? "[]"
        : "null";
    const held: Ref<Held> = this.held[this.indexed(uri)]!;
    const index: Ref<Index> = held.index[0]!;
    let path = "";
    try {
      path = fileURLToPath(uri);
      if (method === "textDocument/hover")
        return hover(
          held.kept.checked,
          index,
          path,
          held.text,
          offsetOf(held.text, at!),
        );
    } catch (e) {
      return "null";
    }
    const offset = offsetOf(held.text, at!);
    if (
      method === "textDocument/definition" ||
      method === "textDocument/typeDefinition"
    ) {
      const decl =
        method === "textDocument/definition"
          ? index.declAt(offset)
          : index.typeDeclAt(
              held.kept.checked,
              held.kept.loaded.modules,
              held.kept.loaded.sources,
              offset,
            );
      let lines = new Lines();
      const there =
        decl === undefined
          ? undefined
          : located(
              lines,
              path,
              held.text,
              index.files,
              decl!.start,
              decl!.end,
            );
      return there === undefined ? "null" : JSON.stringify(there!);
    }
    if (method === "textDocument/implementation")
      return JSON.stringify(implementations(index, path, held.text, offset));
    return JSON.stringify(
      references(
        index,
        path,
        held.text,
        offset,
        params.context?.includeDeclaration ?? true,
      ),
    );
  }

  // The call hierarchy: an item's calls are read from the check of the document it was prepared in.
  hierarchy(this: Mut<this>, method: string, params: Ref<Params>): string {
    const prepare = method === "textDocument/prepareCallHierarchy";
    const uri = prepare
      ? (params.textDocument?.uri ?? "")
      : (params.item?.data?.uri ?? "");
    const at: Ref<Position | undefined> = params.position;
    if ((prepare && at === undefined) || !this.current(uri))
      return prepare ? "null" : "[]";
    const held: Ref<Held> = this.held[this.indexed(uri)]!;
    try {
      const offset = prepare ? offsetOf(held.text, at!) : 0;
      return callHierarchy(
        held.index[0]!,
        uri,
        fileURLToPath(uri),
        held.text,
        method,
        offset,
        params.item?.data?.start ?? 0,
      );
    } catch (e) {
      return prepare ? "null" : "[]";
    }
  }

  // `textDocument/documentHighlight`: the uses of the name at the position, in its document.
  highlighted(this: Mut<this>, params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const at: Ref<Position | undefined> = params.position;
    if (at === undefined || !this.current(uri)) return "[]";
    const held: Ref<Held> = this.held[this.indexed(uri)]!;
    try {
      return JSON.stringify(
        highlights(
          held.index[0]!,
          uri,
          fileURLToPath(uri),
          held.text,
          offsetOf(held.text, at!),
        ),
      );
    } catch (e) {
      return "[]";
    }
  }

  // `textDocument/documentLink`: the open document's import specifiers as it reads now.
  linked(params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:")) return "[]";
    try {
      return JSON.stringify(links(resolve(fileURLToPath(uri)), text!));
    } catch (e) {
      return "[]";
    }
  }

  // Completion, formatting and code lenses, which read the document's text as it is now.
  edited(this: Mut<this>, method: string, params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:")) return "null";
    try {
      const path = resolve(fileURLToPath(uri));
      if (method === "textDocument/formatting") return formatting(text!);
      if (method === "textDocument/rangeFormatting") {
        const range: Ref<Range | undefined> = params.range;
        if (range === undefined) return "null";
        // A selection ending at the start of a line leaves that line out.
        const end =
          range.end.character === 0 && range.end.line > range.start.line
            ? range.end.line - 1
            : range.end.line;
        return formatting(text!, [
          (range.start.line + 1) as i64,
          (end + 1) as i64,
        ]);
      }
      if (method === "textDocument/codeLens")
        return this.codeLens ? lenses(path, text!) : "[]";
      const at: Ref<Position | undefined> = params.position;
      if (at === undefined) return "null";
      let open = new Map<string, string>();
      for (const [u, t] of this.documents)
        if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const i = this.heldAt(uri);
      let held: Held[] = i < 0 ? [] : this.held.splice(i, 1);
      const answer = complete(
        cachedSession(),
        path,
        text!,
        offsetOf(text!, at!),
        open,
        this.completed,
        held,
        this.importable,
      );
      while (held.length > 0) this.held.push(held.shift()!);
      return answer;
    } catch (e) {
      failed(
        `fishc couldn't answer '${method}': ${(e as { message: string }).message}`,
      );
      return "null";
    }
  }

  // `fish/explainBorrows`: the open document as it reads now, with where ownership moves and lends
  // values under its lines, or just the lines of the function `name` names, as `{ text }`. Any
  // other error the check stops on is the text instead, written as `fishc check` writes it.
  explained(this: Mut<this>, params: Ref<Params>): Reply {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:"))
      return { code: -32602, message: `'${uri}' isn't an open document` };
    let path = "";
    try {
      path = resolve(fileURLToPath(uri));
      let range: { start: usize; end: usize } | undefined = undefined;
      const name = params.name;
      if (name !== undefined) {
        const functions = functionsIn(parse(text!, { last: 0 }));
        const found = functions.find((f) => f.name === name!);
        if (found === undefined)
          return {
            code: -32602,
            message: `'${basename(path)}' has no function '${name!}'; it has ${functions.length === 0 ? "none" : functions.map((f) => f.name).join(", ")}`,
          };
        range = { start: found!.start, end: found!.end };
      }
      let open = new Map<string, string>();
      for (const [u, t] of this.documents)
        if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const made = explainChecked(
        cachedSession(),
        path,
        basename(path),
        text!,
        open,
        range,
      );
      return {
        result: JSON.stringify({
          text:
            made.error !== undefined
              ? formatError(made.error!, basename(path), text!)
              : made.text,
        }),
      };
    } catch (e) {
      if (e instanceof CompileError)
        return {
          result: JSON.stringify({
            text: formatError(e, basename(path), text!),
          }),
        };
      return {
        code: -32603,
        message: `fishc couldn't explain the borrows of '${uri}': ${(e as { message: string }).message}`,
      };
    }
  }

  // The quick fixes for an unhandled error at the range, and "Extract function" for a selection of
  // statements.
  actions(params: Ref<Params>): Reply {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    const range: Ref<Range | undefined> = params.range;
    if (text === undefined || range === undefined || !uri.startsWith("file:"))
      return { result: "[]" };
    const start = offsetOf(text!, range!.start);
    const end = offsetOf(text!, range!.end);
    let found = this.throwActions(uri, params, start, end);
    if (end > start && extractable(text!, start, end))
      found.push(this.extraction(uri, range!, start, end));
    return { result: `[${found.join(",")}]` };
  }

  // "Extract function", as JSON. Making its edit checks the program twice, so a client that
  // resolves actions is given the action alone, and the edit once it is picked.
  extraction(uri: string, range: Ref<Range>, start: usize, end: usize): string {
    if (this.resolvesEdits)
      return JSON.stringify({
        title: EXTRACT,
        kind: EXTRACT_KIND,
        data: { uri, range: range.clone() },
      });
    const made = this.extracted(uri, start, end);
    if ("reason" in made)
      return JSON.stringify({
        title: EXTRACT,
        kind: EXTRACT_KIND,
        disabled: { reason: made.reason },
      });
    return `{"title":${JSON.stringify(EXTRACT)},"kind":${JSON.stringify(EXTRACT_KIND)},"edit":${made.edit}}`;
  }

  // The quick fixes for a call whose error nothing handles, each as JSON with its edit, sought only
  // where the client says an E0602 error is, since each is tried against the checker.
  throwActions(
    uri: string,
    params: Ref<Params>,
    start: usize,
    end: usize,
  ): string[] {
    let out: string[] = [];
    const listed: Ref<{ code?: string }[] | undefined> =
      params.context?.diagnostics;
    if (listed === undefined || !listed!.some((d) => d.code === "E0602"))
      return out;
    const text = this.documents.get(uri) ?? "";
    try {
      const path = resolve(fileURLToPath(uri));
      let open = new Map<string, string>();
      for (const [u, t] of this.documents)
        if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      let lines = new Lines();
      for (const fix of throwFixes(path, text, open, start, end)) {
        if (fix.disabled !== undefined) {
          out.push(
            JSON.stringify({
              title: fix.title,
              kind: QUICKFIX,
              disabled: { reason: fix.disabled! },
            }),
          );
          continue;
        }
        let edits: { range: Range; newText: string }[] = [];
        for (const d of fix.edits)
          edits.push({
            range: {
              start: position(lines, path, text, d.start),
              end: position(lines, path, text, d.end),
            },
            newText: d.text,
          });
        out.push(
          `{"title":${JSON.stringify(fix.title)},"kind":${JSON.stringify(QUICKFIX)},"edit":{"changes":{${JSON.stringify(uri)}:${JSON.stringify(edits)}}}}`,
        );
      }
    } catch (e) {
      failed(
        `fishc couldn't make the quick fixes for ${uri}: ${(e as { message: string }).message}`,
      );
    }
    return out;
  }

  // `codeAction/resolve`: the picked action with its edit, or why it can't be made.
  resolved(params: Ref<Params>): Reply {
    const data: Ref<{ uri: string; range: Range } | undefined> = params.data;
    if (data === undefined)
      return {
        code: -32602,
        message: "the code action has no data to resolve",
      };
    const text = this.documents.get(data!.uri);
    if (text === undefined)
      return { code: -32602, message: `'${data!.uri}' isn't an open document` };
    const made = this.extracted(
      data!.uri,
      offsetOf(text!, data!.range.start),
      offsetOf(text!, data!.range.end),
    );
    if ("reason" in made) return { code: -32803, message: made.reason };
    return {
      result: `{"title":${JSON.stringify(EXTRACT)},"kind":${JSON.stringify(EXTRACT_KIND)},"edit":${made.edit}}`,
    };
  }

  // The workspace edit extracting the statements from `start` to `end` of the open document at
  // `uri`, as JSON, or why it can't be made.
  extracted(
    uri: string,
    start: usize,
    end: usize,
  ): { edit: string } | { reason: string } {
    const text = this.documents.get(uri) ?? "";
    try {
      const path = resolve(fileURLToPath(uri));
      let open = new Map<string, string>();
      for (const [u, t] of this.documents)
        if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const made = extractFunction(path, text, open, start, end);
      if (typeof made === "string") return { reason: made };
      let lines = new Lines();
      const edits = [
        {
          range: {
            start: position(lines, path, text, made.start),
            end: position(lines, path, text, made.end),
          },
          newText: made.call,
        },
        {
          range: {
            start: position(lines, path, text, made.at),
            end: position(lines, path, text, made.at),
          },
          newText: made.added,
        },
      ];
      return {
        edit: `{"changes":{${JSON.stringify(uri)}:${JSON.stringify(edits)}}}`,
      };
    } catch (e) {
      return {
        reason: `fishc couldn't extract a function: ${(e as { message: string }).message}`,
      };
    }
  }

  request(this: Mut<this>, method: string, params: Ref<Params>): Reply {
    if (method === "textDocument/inlayHint") {
      const uri = params.textDocument?.uri ?? "";
      const range: Ref<Range | undefined> = params.range;
      if (!this.inlayHints || !this.current(uri) || range === undefined)
        return { result: "[]" };
      const h: Ref<Held> = this.held[this.heldAt(uri) as usize]!;
      return {
        result: JSON.stringify(
          hints(h.kept.checked, h.kept.loaded.sources, h.text, range),
        ),
      };
    }
    if (
      method === "textDocument/hover" ||
      method === "textDocument/definition" ||
      method === "textDocument/typeDefinition" ||
      method === "textDocument/references" ||
      method === "textDocument/implementation"
    )
      return { result: this.navigate(method, params) };
    if (
      method === "textDocument/completion" ||
      method === "textDocument/formatting" ||
      method === "textDocument/rangeFormatting" ||
      method === "textDocument/codeLens"
    )
      return { result: this.edited(method, params) };
    if (
      method === "textDocument/prepareCallHierarchy" ||
      method === "callHierarchy/incomingCalls" ||
      method === "callHierarchy/outgoingCalls"
    )
      return { result: this.hierarchy(method, params) };
    if (method === "textDocument/documentHighlight")
      return { result: this.highlighted(params) };
    if (method === "textDocument/documentLink")
      return { result: this.linked(params) };
    if (method === "fish/explainBorrows") return this.explained(params);
    if (method === "textDocument/codeAction") return this.actions(params);
    if (method === "codeAction/resolve") return this.resolved(params);
    if (method === "initialize") {
      // Configured before refreshing is known, since nothing may be asked of the client before
      // this reply.
      const options: Ref<Options | undefined> = params.initializationOptions;
      if (options !== undefined) this.configure(options!);
      this.refreshHints =
        params.capabilities?.workspace?.inlayHint?.refreshSupport === true;
      this.refreshLenses =
        params.capabilities?.workspace?.codeLens?.refreshSupport === true;
      const resolving: Ref<{ properties: string[] } | undefined> =
        params.capabilities?.textDocument?.codeAction?.resolveSupport;
      this.resolvesEdits =
        resolving !== undefined && resolving!.properties.includes("edit");
      return {
        result: JSON.stringify({
          capabilities: CAPABILITIES,
          serverInfo: { name: "fishc" },
        }),
      };
    }
    if (method === "shutdown") {
      this.shutdown = true;
      return { result: "null" };
    }
    return { code: -32601, message: `'${method}' isn't supported` };
  }

  receive(this: Mut<this>, body: string) {
    logged("<-", body);
    let message: Message | undefined = undefined;
    try {
      message = JSON.parse<Message>(body);
    } catch (e) {
      send(
        `{"jsonrpc":"2.0","id":null,"error":${JSON.stringify({ code: -32700, message: (e as { message: string }).message })}}`,
      );
      return;
    }
    const got = message!;
    const method = got.method;
    if (method === undefined) return;
    const none: Params = {};
    const params = got.params ?? none;
    if (got.id === undefined) {
      try {
        this.notified(method, params);
      } catch (e) {
        failed(
          `fishc couldn't handle '${method}': ${(e as { message: string }).message}`,
        );
      }
      return;
    }
    const id = JSON.stringify(got.id);
    const reply = this.request(method, params);
    if ("result" in reply)
      send(`{"jsonrpc":"2.0","id":${id},"result":${reply.result}}`);
    else
      send(
        `{"jsonrpc":"2.0","id":${id},"error":${JSON.stringify({ code: reply.code, message: reply.message })}}`,
      );
  }
}

// Serves the protocol over stdin and stdout until input ends or the client says to exit, recording
// the traffic to `log` when it is given.
export async function serveLsp(log?: string): Promise<void> {
  if (log !== undefined) {
    const refused = logTo(log!);
    if (refused !== undefined) {
      console.error(refused!);
      process.exit(2);
    }
  }
  let server = new Server();
  let pending: Buffer = Buffer.alloc(0);
  for await (const chunk of process.stdin) {
    const framed = frames(Buffer.concat([pending, chunk]));
    pending = framed.rest;
    for (const body of framed.bodies) server.receive(body);
    server.settle();
  }
  server.exit();
}

// The errors `e` stands for, each with its group's sources when it has none of its own, and the
// names its group's compilation made up.
export function errorsOf(e: CompileError): CompileError[] {
  if (e.errors.length === 0) return [e];
  let out = e.errors;
  for (let i: usize = 0; i < out.length; i++) {
    if (out[i]!.sources.length === 0) out[i]!.sources = [...e.sources];
    out[i]!.names = copyNames(e.names);
  }
  return out;
}
