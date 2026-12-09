// `fishc lsp`: the Language Server Protocol's JSON-RPC over stdin and stdout.
import { closeSync, openSync, writeSync } from "node:fs";
import { basename, dirname, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import type { Arenas, InstanceId } from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import { type Session } from "./compilation.fsh";
import { explainBorrows, explainHtml, explainJson, functionsIn } from "./explain.fsh";
import { extractable, extractFunction } from "./extract.fsh";
import { unchanged, type Kept } from "./incremental.fsh";
import { here, Index, membersOf, staticsOf, type Declared, type Member, type Typed } from "./navigate.fsh";
import type { Ids } from "./ids.fsh";
import { parse, parseWithComments, type Stmt } from "./parser.fsh";
import { folds, selection } from "./ranges.fsh";
import { format } from "./printer.fsh";
import { testOf } from "./tests.fsh";
import { Queries } from "./queries.fsh";
import { cachedSession } from "./mathlib.fsh";
import { CODES, explain, explainShort } from "./codes.fsh";
import { catalogued, CompileError, copyNames, formatError, Lines, NOTE, said, shown, sourceOf, written, type BorrowEvent, type Source } from "./diag.fsh";
import { STD_BASE } from "./std.fsh";
import { formatLayouts, layoutsOf } from "./typelayout.fsh";
import type { Type } from "./typing.fsh";
import { compiledOf } from "./emit.fsh";
import { MANIFEST } from "./manifest.fsh";
import { checkManifest } from "./workspace.fsh";
import { importsOf, migrations, unsuppressedHits } from "./migrate.fsh";
import { findingsIn, type Action } from "./survey.fsh";

// The parameters of the methods served, each of which names a document; the methods that take
// none name nothing.
type Params = {
  textDocument?: { uri: string; text?: string }; contentChanges?: { text: string }[]; range?: Range; position?: Position; positions?: Position[]; context?: { includeDeclaration?: boolean }; name?: string; code?: string;
  initializationOptions?: Options; settings?: { fsh?: Settings };
  capabilities?: { workspace?: { inlayHint?: { refreshSupport?: boolean }; codeLens?: { refreshSupport?: boolean } }; textDocument?: { codeAction?: { resolveSupport?: { properties: string[] } } } };
  // A code action being resolved, as `textDocument/codeAction` gave it.
  data?: { uri: string; range: Range };
};
// What the client turns on and off: in `initialize`'s options, and as the editor's `fsh` settings
// in `workspace/didChangeConfiguration`. An empty logPath records nothing.
type Options = { inlayHints?: boolean; codeLens?: boolean; logPath?: string };
type Settings = { inlayHints?: { enabled?: boolean }; codeLens?: { enabled?: boolean }; lsp?: { logPath?: string } };
type Message = { id?: i64 | string | null; method?: string; params?: Params };

type Position = { line: usize; character: usize };
type Range = { start: Position; end: Position };
type Location = { uri: string; range: Range };
type Related = { location: Location; message: string };
// `tags` holds 1, LSP's `Unnecessary`, on unused and unreachable code, which editors fade.
type Diagnostic = { range: Range; severity: i64; code: string; source: string; message: string; tags?: i64[]; relatedInformation?: Related[] };
type Hint = { position: Position; label: string; paddingLeft?: boolean; paddingRight?: boolean; tooltip?: string };

// The message bodies whole in `buffer`, and the bytes after them, which wait for more input.
// Each body follows headers ending in a blank line, with `Content-Length` its length in bytes.
export function frames(buffer: Buffer): { bodies: string[]; rest: Buffer } {
  let bodies: string[] = [];
  let at: usize = 0;
  while (true) {
    const end = headersEnd(buffer, at);
    if (end < 0) break;
    const start = (end as usize) + 4;
    const length = /^content-length: *(\d+)/im.exec(new TextDecoder().decode(buffer.slice(at as i64, end)));
    // Headers without a length can't say where the body ends; skip them.
    if (length === null) {
      at = start;
      continue;
    }
    const size = (Number(length[1]!) ?? 0) as usize;
    if (buffer.length < start + size) break;
    bodies.push(new TextDecoder().decode(buffer.slice(start as i64, (start + size) as i64)));
    at = start + size;
  }
  return { bodies, rest: buffer.slice(at as i64) };
}

// Where the blank line ending the headers from `from` starts, or -1 when it hasn't arrived.
function headersEnd(buffer: Ref<Buffer>, from: usize): i64 {
  for (let i = from; i + 3 < buffer.length; i++) if (buffer[i] === 13 && buffer[i + 1] === 10 && buffer[i + 2] === 13 && buffer[i + 3] === 10) return i as i64;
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
  const end: usize = newline < 0 ? src.length : newline as usize;
  return Math.min(start + at.character, end);
}

// `lines` keeps each file's line starts, so a request locating many places scans each text once.
function position(lines: Mut<Lines>, file: string, src: string, offset: usize): Position {
  const { line, col } = lines.locate(file, src, Math.min(offset, src.length));
  return { line: line - 1, character: col - 1 };
}

// Where a span of the program checked from `path` lies, in whichever of its files holds it; std
// has no file an editor can open.
function located(lines: Mut<Lines>, path: string, text: string, sources: Ref<Source[]>, start: usize, end: usize): Location | undefined {
  if (start >= STD_BASE) return undefined;
  const at = sourceOf(text, path, start, sources);
  const range = { start: position(lines, at.file, at.src, at.offset), end: position(lines, at.file, at.src, at.offset + (end - start)) };
  return { uri: pathToFileURL(resolve(dirname(path), at.file)).href, range };
}

// The diagnostics checking `text`, the document at `path`, gives, with its imports read from the
// open documents, by path, before the disk, and the check itself when there are none, with its
// warnings in this document. An error in another file shows at the document's start, saying where
// it is. `kept` is the last check of this document, which an edit rechecks only the changed bodies
// of; a check that fails gives nothing back, so the next one starts afresh.
/** @throws {Error | IoError} */
export function diagnose(session: Session, path: string, text: string, open: Map<string, string>, kept: Kept | undefined): { diagnostics: Diagnostic[]; kept?: Kept; moves: Hint[] } {
  let queries = new Queries(path, undefined, open, true);
  let looked: string[] = [];
  try {
    let made = queries.checked(session, looked, kept);
    const uri = pathToFileURL(path).href;
    let lines = new Lines();
    let warnings: Diagnostic[] = [];
    for (const w of made.checked.warnings) {
      const at = located(lines, path, text, made.loaded.sources, w.start, w.end);
      if (at === undefined || at.uri !== uri) continue;
      let d: Diagnostic = { range: at.range, severity: w.code === NOTE ? 3 : 2, code: w.code, source: "fish", message: said(w, w.names) };
      if (w.code === "W0001" || w.code === "W0002") d.tags = [1];
      warnings.push(d);
    }
    return { diagnostics: warnings, kept: made, moves: [] };
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    let lines = new Lines();
    let diagnostics: Diagnostic[] = [];
    let moves: Hint[] = [];
    const uri = pathToFileURL(path).href;
    for (const x of errorsOf(e)) {
      diagnostics.push(diagnostic(lines, x, path, text));
      // A use after a move notes the move, which a failed check has no other record of.
      if (x.code !== "E0201" || x.note === undefined) continue;
      const moved = located(lines, path, text, x.sources, x.note.start, x.note.end);
      if (moved !== undefined && moved.uri === uri) moves.push(moveHint(moved.range.start));
    }
    return { diagnostics, moves };
  }
}

// The diagnostics checking `text` as the manifest at `path` gives: its error at its span, or one in
// another manifest, a member's or the workspace root's, at the document's start, saying where it is.
/** @throws {Error | IoError} */
export function manifestDiagnostics(path: string, text: string): Diagnostic[] {
  let out: Diagnostic[] = [];
  try {
    checkManifest(path, text);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    let lines = new Lines();
    let found = errorsOf(e);
    for (let i: usize = 0; i < found.length; i++) {
      // A manifest's error names its file from the working directory, and `diagnostic` reads it
      // from the document's.
      let sources: Source[] = [];
      for (const s of found[i]!.sources) sources.push({ base: s.base, src: s.src, file: relative(dirname(path), resolve(s.file)) });
      found[i]!.sources = sources;
      out.push(diagnostic(lines, found[i]!, path, text));
    }
  }
  return out;
}

// The diagnostics of a `.ts` file being ported, at `path`: the migration lint's hits no suppression
// turns off, saying what `fishc lint` says, then what the survey finds there besides, or the parse
// error when Fish's parser can't read the text. What Fish rejects or doesn't support yet is a
// warning, and a rewrite to make, by hand or by `fishc lint --fix`, information.
export function migrationDiagnostics(path: string, text: string): Diagnostic[] {
  let out: Diagnostic[] = [];
  if (path.endsWith(".d.ts")) return out;
  let lines = new Lines();
  try {
    let ids: Ids = { last: 0 };
    const hits = unsuppressedHits(text, migrations(parseWithComments(text, ids), text, importsOf(path, new Set<string>())));
    for (const h of hits) {
      let args: string[] = [];
      if (h.args !== undefined) args = [...h.args!];
      const told = catalogued("E0802", h.key ?? `migrate.reject${h.rule}`, args, h.start, h.end).message;
      out.push(portingHint(lines, path, text, h.start, h.end, h.action, h.rule, "fish lint", told));
    }
    for (const f of findingsIn(path, text)) {
      if (hits.some((h) => h.rule === f.rule && h.start === f.at)) continue;
      out.push(portingHint(lines, path, text, f.at, f.at, f.action, f.rule, "fish survey", f.message));
    }
  } catch (e) {
    for (const one of errorsOf(e)) out.push(diagnostic(lines, one, path, text));
  }
  return out;
}

function portingHint(lines: Mut<Lines>, path: string, text: string, start: usize, end: usize, action: Action, code: string, source: string, message: string): Diagnostic {
  const range = { start: position(lines, path, text, start), end: position(lines, path, text, end) };
  return { range, severity: action === "reject" || action === "unsupported" ? 2 : 3, code, source, message };
}

// Whether the document at `uri` is a TypeScript file, which answers no request made of Fish source
// and, unless it is a declaration file, gets the migration hints.
function isPorted(uri: string): boolean {
  return uri.startsWith("file:") && uri.endsWith(".ts");
}

// Whether the document at `uri` is a package's manifest, which is checked as one and answers no
// request made of Fish source.
function isManifest(uri: string): boolean {
  return uri.startsWith("file:") && uri.endsWith(`/${MANIFEST}`);
}

// An error as a diagnostic of the document at `path`; one in another file is shown at its start,
// naming where it is.
function diagnostic(lines: Mut<Lines>, e: Ref<CompileError>, path: string, text: string): Diagnostic {
  const uri = pathToFileURL(path).href;
  const at = located(lines, path, text, e.sources, e.start, e.end);
  let related: Related[] = [];
  if (e.note !== undefined) {
    const there = located(lines, path, text, e.sources, e.note.start, e.note.end);
    if (there !== undefined) related.push({ location: there, message: shown(e.note.message, e.names) });
  }
  if (at !== undefined && at.uri === uri) return withRelated({ range: at.range, severity: 1, code: e.code, source: "fish", message: said(e, e.names) }, related);
  const elsewhere = sourceOf(text, path, e.start, e.sources);
  const { line, col } = lines.locate(elsewhere.file, elsewhere.src, Math.min(elsewhere.offset, elsewhere.src.length));
  if (at !== undefined) related.unshift({ location: at, message: said(e, e.names) });
  return withRelated({ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, severity: 1, code: e.code, source: "fish", message: `${elsewhere.file}:${line}:${col}: ${said(e, e.names)}` }, related);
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
  return shown(written(checked.tables.typing.show(t), checked.tables.names), checked.tables.names);
}

// A hint after each fallible call and `await` in `text` within `range`, naming what it can throw.
// A generic body's definition and its instances share nodes, so a place is hinted once. Places are
// mapped through `sources`, so a body a kept check read again is hinted where it is written now.
export function hints(checked: Ref<Checked>, sources: Ref<Source[]>, text: string, range: Ref<Range>): Hint[] {
  let found = new Map<usize, Hint>();
  let lines = new Lines();
  for (const instance of compiledOf(checked)) {
    for (const [at, raised] of instance.raises.entries()) {
      const end = here(sources, at.end);
      // Past the document's text is another file's.
      if (at.kind === "throw" || end > text.length || found.has(end)) continue;
      const place = position(lines, "", text, end);
      if (!before(range.start, place) || !before(place, range.end)) continue;
      let hint: Hint = { position: place, label: `throws ${named(checked, raised.from)}`, paddingLeft: true };
      if (raised.wrapper !== undefined) hint.tooltip = `becomes '${named(checked, raised.to)}' through 'From'`;
      found.set(end, hint);
    }
  }
  let ends = [...found.keys()];
  ends.sort((a, b) => (a as i64) - (b as i64));
  let out: Hint[] = [];
  for (const end of ends) out.push(found.get(end)!);
  return out;
}

function moveHint(at: Position): Hint {
  return { position: at, label: "move", paddingRight: true };
}

// A hint before each use in `text` within `range` that moves a value out of its place, which
// can't be read again until it is given a new one. Like `hints`, a place is hinted once.
export function moveHints(checked: Ref<Checked>, sources: Ref<Source[]>, text: string, range: Ref<Range>): Hint[] {
  let found = new Set<usize>();
  for (const instance of compiledOf(checked)) {
    if (instance.moves === undefined) continue;
    for (const start of instance.moves!) {
      const at = here(sources, start);
      if (at < text.length) found.add(at);
    }
  }
  let starts = [...found];
  starts.sort((a, b) => (a as i64) - (b as i64));
  let lines = new Lines();
  let out: Hint[] = [];
  for (const start of starts) {
    const place = position(lines, "", text, start);
    if (before(range.start, place) && before(place, range.end)) out.push(moveHint(place));
  }
  return out;
}

// Each binding's name in `text`, as LSP's semantic tokens encode them: five numbers per name, its
// line and start relative to the name before it, its length, its type and its modifiers' bits, by
// their places in the legend `CAPABILITIES` sends. `mutable` marks a binding that can be assigned
// again, `readonly` one that can't, and `mutableBorrow` one holding a `Mut` borrow.
// A generic body's definition and its instances share nodes, so a name is marked once; a name the
// compiler made up, or one written in another file, isn't marked at all.
export function semanticTokens(checked: Ref<Checked>, sources: Ref<Source[]>, text: string): usize[] {
  const arenas: Ref<Arenas> = checked.tables.arenas;
  let found = new Map<usize, [usize, usize, usize]>();
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    for (const [node, id] of instance.locals.entries()) {
      const local = arenas.localOf(id);
      if (!/^[A-Za-z_$][\w$]*$/.test(local.name)) continue;
      const start = wordIn(text, here(sources, node.start), here(sources, node.end), local.name);
      if (start === undefined || found.has(start!)) continue;
      let bits: usize = checked.tables.declarations.has(node.id) ? 1 : 0;
      bits |= local.mutable ? 4 : 2;
      const r = checked.tables.typing.recOf(local.type);
      if (r?.kind === "ref" && r.mutable) bits |= 8;
      found.set(start!, [local.name.length, local.param ? 1 : 0, bits]);
    }
  }
  let starts = [...found.keys()];
  starts.sort((a, b) => (a as i64) - (b as i64));
  let lines = new Lines();
  let out: usize[] = [];
  let line: usize = 0;
  let character: usize = 0;
  for (const start of starts) {
    const at = position(lines, "", text, start);
    const [length, kind, bits] = found.get(start)!;
    out.push(at.line - line);
    out.push(at.line === line ? at.character - character : at.character);
    out.push(length);
    out.push(kind);
    out.push(bits);
    line = at.line;
    character = at.character;
  }
  return out;
}

// Where `name` is first written as a whole word in `text` from `first` to `last`; none past the
// text, which is another file's.
function wordIn(text: string, first: usize, last: usize, name: string): usize | undefined {
  const end = Math.min(last, text.length) as i64;
  for (let at = first as i64; at + (name.length as i64) <= end; at++) {
    if (!text.startsWith(name, at)) continue;
    if (at > 0 && /[\w$#.]/.test(text.charAt(at - 1))) continue;
    if (/[\w$]/.test(text.charAt(at + (name.length as i64)))) continue;
    return at as usize;
  }
  return undefined;
}

// The layout of the type `shown` names in the document, as `fishc layout` prints it, in a block
// to append to a hover; empty when it names no type with a layout, such as a type parameter.
// It checks the document again, so it runs only when a hover asks.
function layoutBlock(path: string, text: string, shown: string): string {
  try {
    return "\n\n```text\n" + formatLayouts(layoutsOf(path, text, shown)) + "```";
  } catch (e) {
    return "";
  }
}

// The name written at `offset`, and where it starts; none after a `.`, where it is a member.
function wordAt(text: string, offset: usize): { word: string; start: usize } | undefined {
  let start = offset;
  while (start > 0 && /[\w$]/.test(text.charAt((start - 1) as i64))) start--;
  let end = offset;
  while (end < text.length && /[\w$]/.test(text.charAt(end as i64))) end++;
  if (end === start || /\d/.test(text.charAt(start as i64)) || (start > 0 && text.charAt((start - 1) as i64) === ".")) return undefined;
  return { word: text.slice(start as i64, end as i64), start };
}

// What hovering at `offset` shows, in markdown, and where: the type of the expression there, as
// `name: type` for a name, where the name is declared and how its type is laid out; or, on a
// type's name, its layout.
/** @throws {TypeError} */
export function hover(checked: Ref<Checked>, index: Ref<Index>, path: string, text: string, offset: usize): { value: string; range: Range } | undefined {
  const typed = index.typedAt(offset);
  let lines = new Lines();
  if (typed === undefined) {
    const w = wordAt(text, offset);
    if (w === undefined) return undefined;
    const block = layoutBlock(path, text, w!.word);
    if (block === "") return undefined;
    const range = { start: position(lines, path, text, w!.start), end: position(lines, path, text, w!.start + w!.word.length) };
    return { value: "```fsh\ntype " + w!.word + "\n```" + block, range };
  }
  const t = named(checked, typed!.type);
  let value = "```fsh\n" + (typed!.name === undefined ? t : `${typed!.name!}: ${t}`) + "\n```";
  const decl = index.declAt(offset);
  if (decl !== undefined) {
    const at = located(lines, path, text, index.files, decl!.start, decl!.end);
    if (at !== undefined) value += `\n\nDeclared in \`${relative(dirname(path), fileURLToPath(at!.uri))}:${at!.range.start.line + 1}\``;
  }
  value += layoutBlock(path, text, t);
  const range = { start: position(lines, path, text, typed!.start), end: position(lines, path, text, typed!.end) };
  return { value, range };
}

// The places naming the declaration at `offset`, with the declaration itself when `withDecl`;
// std's have no file to show.
export function references(index: Ref<Index>, path: string, text: string, offset: usize, withDecl: boolean): Location[] {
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

// `fishc type`: the type of the expression at 1-based `line` and `col` of `path`, whose text is
// `text`, as hover shows it, then where the name there is declared, relative to `cwd`; empty when
// nothing there has a type or a declaration. The file is checked as an editor checks it.
/** @throws {CompileError | Error | IoError | TypeError} */
export function typeAt(session: Session, path: string, text: string, line: usize, col: usize, cwd: string): string {
  let looked: string[] = [];
  const made = new Queries(path, undefined, new Map<string, string>(), true).checked(session, looked, undefined);
  const index = new Index(made.checked, made.loaded.modules, made.loaded.sources);
  const offset = offsetOf(text, { line: line - 1, character: col - 1 });
  let out = "";
  const typed = typedText(made.checked, index, offset);
  if (typed !== undefined) out += `${typed!}\n`;
  const decl = index.declAt(offset);
  let lines = new Lines();
  const at = decl === undefined ? undefined : located(lines, path, text, index.files, decl!.start, decl!.end);
  if (at !== undefined) out += `defined at ${relative(cwd, fileURLToPath(at!.uri))}:${at!.range.start.line + 1}:${at!.range.start.character + 1}\n`;
  return out;
}

// The type of the expression at `offset`, as hover names it: `name: type` for a name; undefined
// when nothing there has a type.
export function typedText(checked: Ref<Checked>, index: Ref<Index>, offset: usize): string | undefined {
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
      while (i > 0 && !(src.charAt((i - 1) as i64) === c && (i < 2 || src.charAt((i - 2) as i64) !== "\\"))) i--;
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
    let item: { label: string; kind: i64; detail?: string } = { label: m.name, kind: m.kind === "field" ? 5 : m.kind === "method" ? 2 : m.kind === "enumMember" ? 20 : 10 };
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
export function complete(session: Session, path: string, text: string, offset: usize, open: Map<string, string>, last: Mut<Completed[]>, held: Ref<Held[]>): string {
  const none = '{"isIncomplete":false,"items":[]}';
  let start = offset;
  while (start > 0 && /[\w$#]/.test(text.charAt((start - 1) as i64))) start--;
  if (start === 0 || text.charAt((start - 1) as i64) !== ".") return none;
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
    return items(h.kept.checked, staticsOf(h.kept.checked, h.kept.loaded.modules, name, objectEnd));
  }
  const object = typeEnding(last[0]!.index, from, objectEnd);
  if (object !== undefined) {
    const members = membersOf(last[0]!.kept.checked, object!, objectEnd);
    return items(last[0]!.kept.checked, members);
  }
  if (bare) return items(last[0]!.kept.checked, staticsOf(last[0]!.kept.checked, last[0]!.kept.loaded.modules, name, objectEnd));
  return none;
}

// Whether `files` checks, the check kept in `last`, which is reused while the files are the same.
/** @throws {Error | IoError} */
function checkedFor(session: Session, path: string, files: Map<string, string>, last: Mut<Completed[]>): boolean {
  if (last.length > 0 && last[0]!.path === path && sameFiles(last[0]!.files, files) && unchanged(last[0]!.kept.contents, files)) return true;
  while (last.length > 0) last.pop();
  let looked: string[] = [];
  try {
    const made = new Queries(path, undefined, files.clone(), true).checked(session, looked, undefined);
    const index = new Index(made.checked, made.loaded.modules, made.loaded.sources);
    last.push({ path, files, kept: made, index });
    return true;
  } catch (e) {
    if (e instanceof CompileError) return false;
    throw e;
  }
}

// The type of the widest expression from `from` on that ends at `end`.
function typeEnding(index: Ref<Index>, from: usize, end: usize): Type | undefined {
  let found: i64 = -1;
  for (let i: usize = 0; i < index.typed.length; i++) {
    const t: Ref<Typed> = index.typed[i]!;
    if (t.end !== end || t.start < from) continue;
    if (found < 0 || t.start < index.typed[found as usize]!.start) found = i as i64;
  }
  return found < 0 ? undefined : index.typed[found as usize]!.type;
}

// The last completion's check: the document it was for, every open file's text it was checked
// with, the stripped document's included, and what it found.
export type Completed = { path: string; files: Map<string, string>; kept: Kept; index: Index };

function sameFiles(a: Ref<Map<string, string>>, b: Ref<Map<string, string>>): boolean {
  if (a.size !== b.size) return false;
  for (const [k, v] of a) if (b.get(k) !== v) return false;
  return true;
}

// The edit formatting `text` makes: the whole document replaced, or none when it is formatted
// already or doesn't parse.
export function formatting(text: string): string {
  let formatted = "";
  try {
    formatted = format(text);
  } catch (e) {
    return "null";
  }
  if (formatted === text) return "[]";
  let lines = new Lines();
  return JSON.stringify([{ range: { start: { line: 0, character: 0 }, end: position(lines, "", text, text.length) }, newText: formatted }]);
}

// The folding ranges of `text` from its parse, each over more than one line, or none when it
// doesn't parse. A range whose last line holds only its closing bracket ends the line before, so
// the bracket stays in sight, as TypeScript's server folds.
export function foldingRanges(text: string): string {
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(text, ids);
  } catch (e) {
    return "null";
  }
  let lines = new Lines();
  let out: string[] = [];
  let seen = new Set<string>();
  for (const f of folds(program)) {
    const first = position(lines, "", text, f.start).line;
    let last = position(lines, "", text, f.end).line;
    if (!f.imports && last > first && closesLine(text, f.end)) last--;
    if (last <= first || seen.has(`${first}:${last}`)) continue;
    seen.add(`${first}:${last}`);
    out.push(`{"startLine":${first},"endLine":${last}${f.imports ? ',"kind":"imports"' : ""}}`);
  }
  return `[${out.join(",")}]`;
}

// Whether the text ending at `end` ends with a closing bracket alone on its line.
function closesLine(text: string, end: usize): boolean {
  if (end === 0 || !["}", "]", ")"].includes(text.slice((end as i64) - 1, end as i64))) return false;
  const lineStart = text.lastIndexOf("\n", (end as i64) - 1) + 1;
  return text.slice(lineStart, (end as i64) - 1).trim() === "";
}

// The selection ranges of `text` at each of `at`, from its parse: the nodes holding the position,
// innermost first, each the parent of the one before, out to the whole document; none when it
// doesn't parse.
export function selectionRanges(text: string, at: Ref<Position[]>): string {
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(text, ids);
  } catch (e) {
    return "null";
  }
  let lines = new Lines();
  let out: string[] = [];
  for (const p of at) {
    let chain = selection(program, offsetOf(text, p), text.length);
    if (chain.length === 0 || chain[chain.length - 1]!.start !== 0 || chain[chain.length - 1]!.end !== text.length) chain.push({ start: 0, end: text.length });
    let json = "";
    for (let i = chain.length; i > 0; i--) {
      const range = { start: position(lines, "", text, chain[i - 1]!.start), end: position(lines, "", text, chain[i - 1]!.end) };
      json = json === "" ? `{"range":${JSON.stringify(range)}}` : `{"range":${JSON.stringify(range)},"parent":${json}}`;
    }
    out.push(json);
  }
  return `[${out.join(",")}]`;
}

// "Run" and "Debug" lenses above `main` and "Run test" and "Debug test" above each test, whose
// commands the editor runs as `fishc run` and `fishc test <name>`, or builds with `-g` and starts
// a debugger on; a document that doesn't parse has none.
export function lenses(path: string, text: string): string {
  let out: { range: Range; command: { title: string; command: string; arguments: string[] } }[] = [];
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
    if (declared.kind === "function" && declared.name === "main" && declared.body !== undefined) {
      const range = { start: position(lines, path, text, s.start), end: position(lines, path, text, s.start) };
      out.push({ range, command: { title: "Run", command: "fsh.run", arguments: [path] } });
      const again = { start: position(lines, path, text, s.start), end: position(lines, path, text, s.start) };
      out.push({ range: again, command: { title: "Debug", command: "fsh.debug", arguments: [path] } });
      continue;
    }
    try {
      const test = testOf(s);
      if (test !== undefined) {
        const range = { start: position(lines, path, text, s.start), end: position(lines, path, text, s.start) };
        out.push({ range, command: { title: "Run test", command: "fsh.runTest", arguments: [path, test!.name] } });
        const again = { start: position(lines, path, text, s.start), end: position(lines, path, text, s.start) };
        out.push({ range: again, command: { title: "Debug test", command: "fsh.debugTest", arguments: [path, test!.name] } });
      }
    } catch (e) {
      continue;
    }
  }
  // Every function gets an "Explain borrows" lens; the editor shows them only when asked to.
  for (const f of functionsIn(program)) {
    const range = { start: position(lines, path, text, f.start), end: position(lines, path, text, f.start) };
    out.push({ range, command: { title: "Explain borrows", command: "fsh.explainBorrows", arguments: [path, f.name] } });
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
export function explainChecked(session: Session, file: string, shownAs: string, src: string, open: Map<string, string>, only?: { start: usize; end: usize }, format: "text" | "json" | "html" = "text"): { text: string; error?: CompileError } {
  let logging = session;
  logging.checkCache = false;
  logging.borrows = [];
  let events: BorrowEvent[] = [];
  let errors: CompileError[] = [];
  try {
    let looked: string[] = [];
    const kept = new Queries(file, undefined, open).checked(logging, looked, undefined);
    const logged: Ref<BorrowEvent[] | undefined> = kept.checked.tables.session.borrows;
    if (logged !== undefined) for (const b of logged) if (b.end <= src.length) events.push({ ...b });
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    if (e.errors.length > 0) for (const x of e.errors) errors.push(x.clone());
    else errors.push(e.clone());
    if (errors.some((x) => !OWNERSHIP.has(x.code) || x.end > src.length)) return { text: "", error: e };
    for (const b of e.borrows) if (b.end <= src.length) events.push({ ...b });
  }
  const text = format === "json" ? explainJson(src, shownAs, events, errors, only) : format === "html" ? explainHtml(src, shownAs, events, errors, only) : explainBorrows(src, shownAs, events, errors, only);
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
  process.stdout.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
}

// An error the server reports to the client, recorded in the log as one.
function failed(message: string) {
  logged("!!", message);
  notify("window/logMessage", JSON.stringify({ type: 1, message }));
}

function notify(method: string, params: string) {
  send(`{"jsonrpc":"2.0","method":${JSON.stringify(method)},"params":${params}}`);
}

// What a request gives: its result's JSON, or an error with its code.
type Reply = { result: string } | { code: i64; message: string };

// What the server answers, sent in reply to `initialize`.
const CAPABILITIES = {
  textDocumentSync: 1, inlayHintProvider: true, hoverProvider: true, definitionProvider: true, referencesProvider: true,
  completionProvider: { triggerCharacters: ["."] }, documentFormattingProvider: true, codeLensProvider: { resolveProvider: false },
  foldingRangeProvider: true, selectionRangeProvider: true,
  codeActionProvider: { codeActionKinds: ["quickfix", "refactor.extract"], resolveProvider: true },
  semanticTokensProvider: { legend: { tokenTypes: ["variable", "parameter"], tokenModifiers: ["declaration", "readonly", "mutable", "mutableBorrow"] }, full: true },
};

const EXTRACT = "Extract function";
const EXTRACT_KIND = "refactor.extract.function";
// The client's command opening a code's whole explanation, which it reads with `fish/explain`.
const EXPLAIN = "fsh.explain";

// What a document's last clean check read: its own text and every file's, by path, so a pass over
// the open documents leaves one alone while they read the same, whether or not its check is held.
type Settled = { text: string; contents: Map<string, string | undefined> };

// A document checked cleanly: which one, the text it was checked with, the check itself, which the
// next check of the same document starts from, and the index hover, definition and references read
// from it, made when one first asks, in an array since it is made after the check is held.
export type Held = { uri: string; text: string; kept: Kept; index: Index[] };

// A document whose check failed: the text checked, and the moves its use-after-move errors name.
type Broken = { text: string; moves: Hint[] };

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
  broken: Map<string, Broken>;
  // The diagnostics last published for each Fish document, and the text they were for.
  published: Map<string, { text: string; diagnostics: Diagnostic[] }>;
  completed: Completed[];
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

  constructor() {
    this.shutdown = false;
    this.documents = new Map<string, string>();
    this.held = [];
    this.settled = new Map<string, Settled>();
    this.broken = new Map<string, Broken>();
    this.published = new Map<string, { text: string; diagnostics: Diagnostic[] }>();
    this.completed = [];
    this.changed = false;
    this.inlayHints = true;
    this.codeLens = true;
    this.refreshHints = false;
    this.refreshLenses = false;
    this.refreshes = 0;
    this.resolvesEdits = false;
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
    if (hints !== this.inlayHints && this.refreshHints) this.refresh("workspace/inlayHint/refresh");
    if (lenses !== this.codeLens && this.refreshLenses) this.refresh("workspace/codeLens/refresh");
    this.inlayHints = hints;
    this.codeLens = lenses;
  }

  // A request to the client, whose empty reply is read and dropped like any message with no method.
  refresh(this: Mut<this>, method: string) {
    this.refreshes += 1;
    send(`{"jsonrpc":"2.0","id":"fishc-${this.refreshes}","method":${JSON.stringify(method)}}`);
  }

  exit(): never {
    return process.exit(this.shutdown ? 0 : 1);
  }

  // The moves the failed check of the document at `uri` named within `range`, while it reads as
  // it did then.
  brokenMoves(uri: string, range: Ref<Range>): Hint[] {
    const b = this.broken.get(uri);
    const written = this.documents.get(uri);
    let out: Hint[] = [];
    if (b === undefined || written === undefined || b!.text !== written!) return out;
    for (const m of b!.moves) if (before(range.start, m.position) && before(m.position, range.end)) out.push({ ...m });
    return out;
  }

  // Where the held check of the document at `uri` is, or -1.
  heldAt(uri: string): i64 {
    for (let i: usize = 0; i < this.held.length; i++) if (this.held[i]!.uri === uri) return i as i64;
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
      if (isManifest(uri)) {
        notify("textDocument/publishDiagnostics", JSON.stringify({ uri, diagnostics: manifestDiagnostics(fileURLToPath(uri), now) }));
        return;
      }
      if (isPorted(uri)) {
        notify("textDocument/publishDiagnostics", JSON.stringify({ uri, diagnostics: migrationDiagnostics(fileURLToPath(uri), now) }));
        return;
      }
      // An open file's unsaved text, and any other's on disk.
      let open = new Map<string, string>();
      for (const [u, t] of this.documents) if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const last = this.settled.get(uri);
      if (settling && last !== undefined && last!.text === now && unchanged(last!.contents, open)) return;
      this.settled.delete(uri);
      let kept = this.taken(uri);
      const found = diagnose(cachedSession(), fileURLToPath(uri), now, open, kept);
      notify("textDocument/publishDiagnostics", JSON.stringify({ uri, diagnostics: found.diagnostics.clone() }));
      this.published.set(uri, { text: now, diagnostics: found.diagnostics });
      this.broken.delete(uri);
      if (found.kept === undefined) this.broken.set(uri, { text: now, moves: found.moves });
      if (found.kept !== undefined) {
        this.settled.set(uri, { text: now, contents: found.kept!.contents.clone() });
        this.held.push({ uri, text: now, kept: found.kept!, index: [] });
        if (this.held.length > HELD) this.held.shift();
      }
    } catch (e) {
      failed(`fishc couldn't check ${uri}: ${(e as { message: string }).message}`);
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
      if (fsh !== undefined) this.configure({ inlayHints: fsh!.inlayHints?.enabled, codeLens: fsh!.codeLens?.enabled, logPath: fsh!.lsp?.logPath });
    } else if (method === "textDocument/didOpen") {
      this.documents.set(uri, params.textDocument?.text ?? "");
      this.changed = true;
    } else if (method === "textDocument/didChange") {
      const changes: Ref<{ text: string }[] | undefined> = params.contentChanges;
      if (changes === undefined || changes.length === 0) throw new Error("a change gave no contentChanges");
      this.documents.set(uri, changes[changes.length - 1]!.text);
      this.changed = true;
    } else if (method === "textDocument/didSave") this.changed = true;
    else if (method === "textDocument/didClose") {
      this.documents.delete(uri);
      const _dropped = this.taken(uri);
      this.settled.delete(uri);
      this.broken.delete(uri);
      this.published.delete(uri);
      const none: Diagnostic[] = [];
      notify("textDocument/publishDiagnostics", JSON.stringify({ uri, diagnostics: none }));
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
    return at >= 0 && written !== undefined && this.held[at as usize]!.text === written!;
  }

  // The held check of the document at `uri`, which is fresh, with its index made the first time a
  // request needs it.
  indexed(this: Mut<this>, uri: string): usize {
    const at = this.heldAt(uri) as usize;
    if (this.held[at]!.index.length === 0) {
      const h: Ref<Held> = this.held[at]!;
      const made = new Index(h.kept.checked, h.kept.loaded.modules, h.kept.loaded.sources);
      this.held[at]!.index.push(made);
    }
    return at;
  }

  // The diagnostics published for the document at `uri`, while it reads as it did then, that touch
  // `from` to `to` and whose code `fishc explain` knows, one per code.
  explainable(uri: string, from: Ref<Position>, to: Ref<Position>): Diagnostic[] {
    const p = this.published.get(uri);
    const written = this.documents.get(uri);
    let out: Diagnostic[] = [];
    if (p === undefined || written === undefined || p!.text !== written!) return out;
    for (const d of p!.diagnostics) {
      if (!before(d.range.start, to) || !before(from, d.range.end) || CODES[d.code] === undefined || out.some((o) => o.code === d.code)) continue;
      out.push({ ...d });
    }
    return out;
  }

  // Hover at `at`: the explanation of each diagnostic there, then the type there when the document
  // checked cleanly. A failed check has no types, so its errors are explained alone.
  hovered(this: Mut<this>, uri: string, at: Ref<Position>): string {
    let typed: { value: string; range: Range } | undefined = undefined;
    if (this.current(uri)) {
      const held: Ref<Held> = this.held[this.indexed(uri)]!;
      const index: Ref<Index> = held.index[0]!;
      try {
        typed = hover(held.kept.checked, index, fileURLToPath(uri), held.text, offsetOf(held.text, at));
      } catch (e) {
        typed = undefined;
      }
    }
    const notes = this.explainable(uri, at, at);
    if (notes.length === 0) return typed === undefined ? "null" : JSON.stringify({ contents: { kind: "markdown", value: typed!.value }, range: typed!.range });
    let parts = notes.map((d) => explainShort(d.code)!);
    if (typed !== undefined) parts.push(typed!.value);
    const range = typed === undefined ? notes[0]!.range.clone() : typed!.range;
    return JSON.stringify({ contents: { kind: "markdown", value: parts.join("\n\n---\n\n") }, range });
  }

  // Hover, definition and references, at the request's position in the held check's document.
  navigate(this: Mut<this>, method: string, params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const at: Ref<Position | undefined> = params.position;
    if (at !== undefined && method === "textDocument/hover") return this.hovered(uri, at!);
    if (at === undefined || !this.current(uri)) return method === "textDocument/references" ? "[]" : "null";
    const held: Ref<Held> = this.held[this.indexed(uri)]!;
    const index: Ref<Index> = held.index[0]!;
    let path = "";
    try {
      path = fileURLToPath(uri);
    } catch (e) {
      return "null";
    }
    const offset = offsetOf(held.text, at!);
    if (method === "textDocument/definition") {
      const decl = index.declAt(offset);
      let lines = new Lines();
      const there = decl === undefined ? undefined : located(lines, path, held.text, index.files, decl!.start, decl!.end);
      return there === undefined ? "null" : JSON.stringify(there!);
    }
    return JSON.stringify(references(index, path, held.text, offset, params.context?.includeDeclaration ?? true));
  }

  // Completion, formatting, code lenses, folding and selection ranges, which read the document's
  // text as it is now.
  edited(this: Mut<this>, method: string, params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:")) return "null";
    try {
      const path = resolve(fileURLToPath(uri));
      if (method === "textDocument/formatting") return formatting(text!);
      if (method === "textDocument/codeLens") return this.codeLens ? lenses(path, text!) : "[]";
      if (method === "textDocument/foldingRange") return foldingRanges(text!);
      const positions: Ref<Position[] | undefined> = params.positions;
      if (method === "textDocument/selectionRange") return positions === undefined ? "null" : selectionRanges(text!, positions!);
      const at: Ref<Position | undefined> = params.position;
      if (at === undefined) return "null";
      let open = new Map<string, string>();
      for (const [u, t] of this.documents) if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const i = this.heldAt(uri);
      let held: Held[] = i < 0 ? [] : this.held.splice(i, 1);
      const answer = complete(cachedSession(), path, text!, offsetOf(text!, at!), open, this.completed, held);
      while (held.length > 0) this.held.push(held.shift()!);
      return answer;
    } catch (e) {
      failed(`fishc couldn't answer '${method}': ${(e as { message: string }).message}`);
      return "null";
    }
  }

  // `fish/explainBorrows`: the open document as it reads now, with where ownership moves and lends
  // values under its lines, or just the lines of the function `name` names, as `{ text }`. Any
  // other error the check stops on is the text instead, written as `fishc check` writes it.
  explained(this: Mut<this>, params: Ref<Params>): Reply {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:")) return { code: -32602, message: `'${uri}' isn't an open document` };
    let path = "";
    try {
      path = resolve(fileURLToPath(uri));
      let range: { start: usize; end: usize } | undefined = undefined;
      const name = params.name;
      if (name !== undefined) {
        const functions = functionsIn(parse(text!, { last: 0 }));
        const found = functions.find((f) => f.name === name!);
        if (found === undefined) return { code: -32602, message: `'${basename(path)}' has no function '${name!}'; it has ${functions.length === 0 ? "none" : functions.map((f) => f.name).join(", ")}` };
        range = { start: found!.start, end: found!.end };
      }
      let open = new Map<string, string>();
      for (const [u, t] of this.documents) if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const made = explainChecked(cachedSession(), path, basename(path), text!, open, range);
      return { result: JSON.stringify({ text: made.error !== undefined ? formatError(made.error!, basename(path), text!) : made.text }) };
    } catch (e) {
      if (e instanceof CompileError) return { result: JSON.stringify({ text: formatError(e, basename(path), text!) }) };
      return { code: -32603, message: `fishc couldn't explain the borrows of '${uri}': ${(e as { message: string }).message}` };
    }
  }

  // "Explain" for each diagnostic in the range whose code `fishc explain` knows, opening its whole
  // explanation, then "Extract function" for a selection of statements. Making that edit checks the
  // program twice, so a client that resolves actions is given the action alone, and the edit once
  // it is picked.
  actions(params: Ref<Params>): Reply {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    const range: Ref<Range | undefined> = params.range;
    if (text === undefined || range === undefined || !uri.startsWith("file:")) return { result: "[]" };
    let out: string[] = [];
    for (const d of this.explainable(uri, range!.start, range!.end)) {
      const title = `Explain ${d.code}: ${CODES[d.code]!.title}`;
      out.push(JSON.stringify({ title, kind: "quickfix", diagnostics: [d.clone()], command: { title, command: EXPLAIN, arguments: [d.code] } }));
    }
    const start = offsetOf(text!, range!.start);
    const end = offsetOf(text!, range!.end);
    if (end > start && extractable(text!, start, end)) {
      if (this.resolvesEdits) out.push(JSON.stringify({ title: EXTRACT, kind: EXTRACT_KIND, data: { uri, range: range!.clone() } }));
      else {
        const made = this.extracted(uri, start, end);
        if ("reason" in made) out.push(JSON.stringify({ title: EXTRACT, kind: EXTRACT_KIND, disabled: { reason: made.reason } }));
        else out.push(`{"title":${JSON.stringify(EXTRACT)},"kind":${JSON.stringify(EXTRACT_KIND)},"edit":${made.edit}}`);
      }
    }
    return { result: `[${out.join(",")}]` };
  }

  // `codeAction/resolve`: the picked action with its edit, or why it can't be made.
  resolved(params: Ref<Params>): Reply {
    const data: Ref<{ uri: string; range: Range } | undefined> = params.data;
    if (data === undefined) return { code: -32602, message: "the code action has no data to resolve" };
    const text = this.documents.get(data!.uri);
    if (text === undefined) return { code: -32602, message: `'${data!.uri}' isn't an open document` };
    const made = this.extracted(data!.uri, offsetOf(text!, data!.range.start), offsetOf(text!, data!.range.end));
    if ("reason" in made) return { code: -32803, message: made.reason };
    return { result: `{"title":${JSON.stringify(EXTRACT)},"kind":${JSON.stringify(EXTRACT_KIND)},"edit":${made.edit}}` };
  }

  // The workspace edit extracting the statements from `start` to `end` of the open document at
  // `uri`, as JSON, or why it can't be made.
  extracted(uri: string, start: usize, end: usize): { edit: string } | { reason: string } {
    const text = this.documents.get(uri) ?? "";
    try {
      const path = resolve(fileURLToPath(uri));
      let open = new Map<string, string>();
      for (const [u, t] of this.documents) if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      const made = extractFunction(path, text, open, start, end);
      if (typeof made === "string") return { reason: made };
      let lines = new Lines();
      const edits = [
        { range: { start: position(lines, path, text, made.start), end: position(lines, path, text, made.end) }, newText: made.call },
        { range: { start: position(lines, path, text, made.at), end: position(lines, path, text, made.at) }, newText: made.added },
      ];
      return { edit: `{"changes":{${JSON.stringify(uri)}:${JSON.stringify(edits)}}}` };
    } catch (e) {
      return { reason: `fishc couldn't extract a function: ${(e as { message: string }).message}` };
    }
  }

  request(this: Mut<this>, method: string, params: Ref<Params>): Reply {
    if (method.startsWith("textDocument/") && (isManifest(params.textDocument?.uri ?? "") || isPorted(params.textDocument?.uri ?? ""))) return { result: method === "textDocument/inlayHint" || method === "textDocument/references" || method === "textDocument/codeLens" || method === "textDocument/foldingRange" || method === "textDocument/codeAction" ? "[]" : "null" };
    if (method === "textDocument/inlayHint") {
      const uri = params.textDocument?.uri ?? "";
      const range: Ref<Range | undefined> = params.range;
      if (!this.inlayHints || range === undefined) return { result: "[]" };
      if (!this.current(uri)) return { result: JSON.stringify(this.brokenMoves(uri, range)) };
      const h: Ref<Held> = this.held[this.heldAt(uri) as usize]!;
      let out = hints(h.kept.checked, h.kept.loaded.sources, h.text, range);
      for (const m of moveHints(h.kept.checked, h.kept.loaded.sources, h.text, range)) out.push({ ...m });
      return { result: JSON.stringify(out) };
    }
    if (method === "textDocument/semanticTokens/full") {
      const uri = params.textDocument?.uri ?? "";
      if (!this.current(uri)) return { result: "null" };
      const h: Ref<Held> = this.held[this.heldAt(uri) as usize]!;
      return { result: JSON.stringify({ data: semanticTokens(h.kept.checked, h.kept.loaded.sources, h.text) }) };
    }
    if (method === "textDocument/hover" || method === "textDocument/definition" || method === "textDocument/references") return { result: this.navigate(method, params) };
    if (method === "textDocument/completion" || method === "textDocument/formatting" || method === "textDocument/codeLens") return { result: this.edited(method, params) };
    if (method === "textDocument/foldingRange" || method === "textDocument/selectionRange") return { result: this.edited(method, params) };
    if (method === "fish/explainBorrows") return this.explained(params);
    if (method === "fish/explain") {
      const code = params.code ?? "";
      const text = explain(code);
      if (text === undefined) return { code: -32602, message: `'${code}' isn't a code fishc explains; 'fishc explain' lists them` };
      return { result: JSON.stringify({ text: text! }) };
    }
    if (method === "textDocument/codeAction") return this.actions(params);
    if (method === "codeAction/resolve") return this.resolved(params);
    if (method === "initialize") {
      // Configured before refreshing is known, since nothing may be asked of the client before
      // this reply.
      const options: Ref<Options | undefined> = params.initializationOptions;
      if (options !== undefined) this.configure(options!);
      this.refreshHints = params.capabilities?.workspace?.inlayHint?.refreshSupport === true;
      this.refreshLenses = params.capabilities?.workspace?.codeLens?.refreshSupport === true;
      const resolving: Ref<{ properties: string[] } | undefined> = params.capabilities?.textDocument?.codeAction?.resolveSupport;
      this.resolvesEdits = resolving !== undefined && resolving!.properties.includes("edit");
      return { result: JSON.stringify({ capabilities: CAPABILITIES, serverInfo: { name: "fishc" } }) };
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
      send(`{"jsonrpc":"2.0","id":null,"error":${JSON.stringify({ code: -32700, message: (e as { message: string }).message })}}`);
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
        failed(`fishc couldn't handle '${method}': ${(e as { message: string }).message}`);
      }
      return;
    }
    const id = JSON.stringify(got.id);
    const reply = this.request(method, params);
    if ("result" in reply) send(`{"jsonrpc":"2.0","id":${id},"result":${reply.result}}`);
    else send(`{"jsonrpc":"2.0","id":${id},"error":${JSON.stringify({ code: reply.code, message: reply.message })}}`);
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
