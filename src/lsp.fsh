// `fishc lsp`: the Language Server Protocol's JSON-RPC over stdin and stdout.
import {
  closeSync,
  existsSync,
  lstatSync,
  openSync,
  readdirSync,
  readFileSync,
  writeSync,
} from "std:fs";
import { basename, dirname, join, relative, resolve } from "std:path";
import { fileURLToPath, pathToFileURL } from "std:url";
import type { Checked } from "./check.fsh";
import { shownName } from "./classes.fsh";
import { newCompilation, type Session } from "./compilation.fsh";
import {
  explainBorrows,
  explainHtml,
  explainJson,
  functionsIn,
} from "./explain.fsh";
import {
  extractable,
  extractableVar,
  extractFunction,
  extractVariable,
  inlineableVar,
  inlineVariable,
} from "./extract.fsh";
import { hasPortableFunction, portFunction, siblingFshPath } from "./port.fsh";
import {
  analyzeTsOwnership,
  tsHoverAt,
  tsInlayHints,
  tsRefusalDiagnostics,
  type TsAnalysis,
} from "./lsp_ts_hints.fsh";
import { throwFixes } from "./throwfix.fsh";
import { implementEdit } from "./implfix.fsh";
import { textIn, unchanged, type Kept } from "./incremental.fsh";
import { Importable, offered } from "./completion.fsh";
import {
  declaredFor,
  here,
  Index,
  membersOf,
  staticsOf,
  type Declared,
  type Fn,
  type Member,
  type Typed,
  type TypeItem,
} from "./navigate.fsh";
import type { Ids } from "./ids.fsh";
import { docText } from "./lexer.fsh";
import {
  isReserved,
  parse,
  parseWithComments,
  type ClassMember,
  type Declarator,
  type Expr,
  type Param,
  type Span,
  type Stmt,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { folds, selection } from "./ranges.fsh";
import { resolveSpecifier, specifierOf } from "./modules.fsh";
import { format } from "./printer.fsh";
import { formatRange } from "./fmt.fsh";
import { findManifest, MANIFEST } from "./manifest.fsh";
import { manifestCompletions, manifestHover } from "./lsp_manifest.fsh";
import { sqlCompletionsForDocument, sqlHoverForDocument } from "./lsp_sql.fsh";
import { checkManifest, loadManifest, readWorkspace } from "./workspace.fsh";
import { testOf } from "./tests.fsh";
import { Queries } from "./queries.fsh";
import { renameEdits, type Checks } from "./rename.fsh";
import {
  willRenameCapability,
  willRenameWorkspaceEdit,
  type FileRename,
} from "./filerename.fsh";
import { cachedSession } from "./mathlib.fsh";
import { CODES, explain, explainShort } from "./codes.fsh";
import {
  catalogued,
  CompileError,
  copyNames,
  formatError,
  Lines,
  NOTE,
  placeOf,
  said,
  shown,
  sourceOf,
  written,
  type BorrowEvent,
  type Fix,
  type ImplementStub,
  type Source,
  type TextEdit,
} from "./diag.fsh";
import { STD_BASE } from "./std.fsh";
import { Stuck, stuckFile } from "./stuck.fsh";
import {
  formatTutorHover,
  formatTutorNote,
  LEARN_COMMAND,
  OwnershipTutor,
  type TutorDiagInput,
  type TutorOptions,
  type TutorRelated,
} from "./lsp_tutor.fsh";
import { suggestion } from "./suggest.fsh";
import { formatHoverLayouts, layoutsOf } from "./typelayout.fsh";
import type { Type, Typing } from "./typing.fsh";
import {
  bodyOf,
  statementsOf,
  type Arenas,
  type BorrowMarkerKind,
  type ClassId,
  type ClassInfo,
  type DropKind,
  type InstanceId,
} from "./arenas.fsh";
import { walk } from "./nodes.fsh";
import { load, type Loaded, type Module } from "./modules.fsh";
import { compiledOf } from "./emit.fsh";
import { importsOf, migrations, unsuppressedHits } from "./migrate.fsh";
import { findingsIn, type Action } from "./survey.fsh";

// The parameters of the methods served, each of which names a document; the methods that take
// none name nothing.
export type Params = {
  textDocument?: { uri: string; text?: string; version?: i64 };
  contentChanges?: { text: string }[];
  range?: Range;
  position?: Position;
  positions?: Position[];
  context?: { includeDeclaration?: boolean; diagnostics?: { code?: string }[] };
  name?: string;
  code?: string;
  newName?: string;
  query?: string;
  files?: FileRename[];
  rootUri?: string | null;
  workspaceFolders?: { uri: string }[] | null;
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
  data?: { uri: string; range: Range; action?: string };
  // A call hierarchy item, as `textDocument/prepareCallHierarchy` gave it: the document whose check
  // it was found in, and where the function's name starts in that check.
  item?: { data?: { uri: string; start: usize } };
};
// What the client turns on and off: in `initialize`'s options, and as the editor's `fsh` settings
// in `workspace/didChangeConfiguration`. An empty logPath records nothing.
export type BorrowHintsMode = "all" | "mutAndMove" | "off";
function borrowHintsMode(raw: string | undefined): BorrowHintsMode | undefined {
  if (raw === "all") return "all";
  if (raw === "mutAndMove") return "mutAndMove";
  if (raw === "off") return "off";
  return undefined;
}
type Options = {
  inlayHints?: boolean;
  borrowHints?: string;
  codeLens?: boolean;
  logPath?: string;
  ownershipTutor?: TutorOptions;
};
type Settings = {
  inlayHints?: { enabled?: boolean; borrows?: string };
  codeLens?: { enabled?: boolean };
  ownershipTutor?: TutorOptions;
  lsp?: { logPath?: string };
};
type Message = { id?: i64 | string | null; method?: string; params?: Params };

type Position = { line: usize; character: usize };
type Range = { start: Position; end: Position };
type Location = { uri: string; range: Range };
type Related = { location: Location; message: string };
// `tags` holds 1, LSP's `Unnecessary`, on unused and unreachable code, which editors fade.
// A diagnostic's quick fixes, carried as its `data`: one or more edits of the document it is
// published for, with `preferred` marking the unambiguous lossless choice.
type QuickEdit = { range: Range; newText: string };
type Quick = { title: string; edits: QuickEdit[]; preferred: boolean };
type Diagnostic = {
  range: Range;
  severity: i64;
  code: string;
  source: string;
  message: string;
  tags?: i64[];
  relatedInformation?: Related[];
  data?: Quick[];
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
  paddingLeft?: boolean;
  paddingRight?: boolean;
  tooltip?: string;
};

const MAX_HEADER_BYTES: usize = 16 * 1024;
const MAX_BODY_BYTES: usize = 64 * 1024 * 1024;
const MAX_PENDING_BYTES: usize = MAX_HEADER_BYTES + 4 + MAX_BODY_BYTES;

// Parses decimal Content-Length digits into a bounded usize without f64 precision loss or overflow.
function parseLength(digits: string): usize | undefined {
  let value: usize = 0;
  for (let i: usize = 0; i < digits.length; i++) {
    const d = (digits.charCodeAt(i) - 48) as usize;
    if (value > (MAX_BODY_BYTES - d) / 10) return undefined;
    value = value * 10 + d;
  }
  return value;
}

// The message bodies whole in `buffer`, and the bytes after them, which wait for more input.
// Each body follows headers ending in a blank line, with `Content-Length` its length in bytes.
export function frames(buffer: Buffer): {
  bodies: string[];
  rest: Buffer;
  oversized?: boolean;
} {
  let bodies: string[] = [];
  let at: usize = 0;
  while (true) {
    const end = headersEnd(buffer, at);
    if (end < 0) {
      if (buffer.length - at > MAX_HEADER_BYTES)
        return { bodies, rest: Buffer.alloc(0), oversized: true };
      break;
    }
    if ((end as usize) - at > MAX_HEADER_BYTES)
      return { bodies, rest: Buffer.alloc(0), oversized: true };
    const start = (end as usize) + 4;
    const length = /^content-length: *(\d+)/im.exec(
      new TextDecoder().decode(buffer.slice(at as i64, end)),
    );
    // Headers without a length can't say where the body ends; skip them.
    if (length === null) {
      at = start;
      continue;
    }
    const size = parseLength(length[1]!);
    if (size === undefined)
      return { bodies, rest: Buffer.alloc(0), oversized: true };
    if (size > buffer.length - start) break;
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
  for (let i = from; i < buffer.length && buffer.length - i >= 4; i++)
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
): { diagnostics: Diagnostic[]; kept?: Kept; moves: Hint[] } {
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
      if (at === undefined || at.uri !== uri) continue;
      let d: Diagnostic = {
        range: at.range,
        severity: w.code === NOTE ? 3 : 2,
        code: w.code,
        source: "fish",
        message: said(w, w.names),
      };
      if (w.code === "W0001" || w.code === "W0002") d.tags = [1];
      const fix =
        fixQuick(lines, path, text, made.loaded.sources, uri, w) ??
        quickFix(lines, text, d);
      if (fix !== undefined) d.data = [fix!];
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
      if (x.code !== "E0201" || x.notes.length === 0) continue;
      const moved = located(
        lines,
        path,
        text,
        x.sources,
        x.notes[0]!.start,
        x.notes[0]!.end,
      );
      if (moved !== undefined && moved.uri === uri)
        moves.push(moveHint(moved.range.start));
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
      for (const s of found[i]!.sources)
        sources.push({
          base: s.base,
          src: s.src,
          file: relative(dirname(path), resolve(s.file)),
        });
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
  if (path.endsWith(".d.ts") || path.endsWith(".d.mts")) return out;
  let lines = new Lines();
  try {
    let ids: Ids = { last: 0 };
    const hits = unsuppressedHits(
      text,
      migrations(
        parseWithComments(text, ids),
        text,
        importsOf(path, new Set<string>()),
        undefined,
        undefined,
        true,
      ),
      undefined,
    );
    for (const h of hits) {
      let args: string[] = [];
      if (h.args !== undefined) args = [...h.args!];
      const told = catalogued(
        "E0802",
        h.key ?? `migrate.reject${h.rule}`,
        args,
        h.start,
        h.end,
      ).message;
      out.push(
        portingHint(
          lines,
          path,
          text,
          h.start,
          h.end,
          h.action,
          h.rule,
          "fish lint",
          told,
        ),
      );
    }
    for (const f of findingsIn(path, text)) {
      if (hits.some((h) => h.rule === f.rule && h.start === f.at)) continue;
      out.push(
        portingHint(
          lines,
          path,
          text,
          f.at,
          f.at,
          f.action,
          f.rule,
          "fish survey",
          f.message,
        ),
      );
    }
  } catch (e) {
    for (const one of errorsOf(e)) out.push(diagnostic(lines, one, path, text));
  }
  return out;
}

function portingHint(
  lines: Mut<Lines>,
  path: string,
  text: string,
  start: usize,
  end: usize,
  action: Action | "note",
  code: string,
  source: string,
  message: string,
): Diagnostic {
  const range = {
    start: position(lines, path, text, start),
    end: position(lines, path, text, end),
  };
  return {
    range,
    severity: action === "reject" || action === "unsupported" ? 2 : 3,
    code,
    source,
    message,
  };
}

// Whether the document at `uri` is a TypeScript file, which answers no request made of Fish source
// except porting code actions and, unless it is a declaration file, gets the migration hints.
function isPorted(uri: string): boolean {
  return (
    uri.startsWith("file:") &&
    (uri.endsWith(".ts") || uri.endsWith(".tsx") || uri.endsWith(".mts"))
  );
}

// Whether the document at `uri` is a package's manifest, which is checked as one and answers
// completion and hover from the manifest schema rather than Fish source requests.
function isManifest(uri: string): boolean {
  return uri.startsWith("file:") && uri.endsWith(`/${MANIFEST}`);
}

// Every diagnostic checking the program at `entry` gives, by the URI of the file it is in, every
// `.fsh` file the check read given an entry so a file whose problems are gone is cleared. Open files
// are read as they are now. `kept` is the program's last clean check, which this one starts from.
// None carries a quick fix: code actions are asked of open documents, whose own check gives them.
/** @throws {Error | IoError} */
export function packageDiagnostics(
  session: Session,
  entry: string,
  open: Map<string, string>,
  kept: Kept | undefined,
): {
  files: Map<string, Diagnostic[]>;
  kept?: Kept;
  read: Map<string, string | undefined>;
} {
  const text = textIn(open, entry) ?? "";
  let queries = new Queries(entry, undefined, open.clone(), true);
  let looked: string[] = [];
  let files = new Map<string, Diagnostic[]>();
  let lines = new Lines();
  try {
    let made = queries.checked(session, looked, kept);
    for (const f of made.contents.keys())
      if (f.endsWith(".fsh")) files.set(pathToFileURL(f).href, []);
    for (const w of made.checked.warnings) {
      const at = located(
        lines,
        entry,
        text,
        made.loaded.sources,
        w.start,
        w.end,
      );
      if (at !== undefined)
        filed(files, at.uri, {
          range: at.range,
          severity: w.code === NOTE ? 3 : 2,
          code: w.code,
          source: "fish",
          message: shown(w.message, w.names),
        });
    }
    const read = made.contents.clone();
    return { files, kept: made, read };
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    let read = new Map<string, string | undefined>();
    for (const f of looked) {
      read.set(f, textIn(open, f));
      if (f.endsWith(".fsh")) files.set(pathToFileURL(f).href, []);
    }
    for (const x of errorsOf(e)) {
      const at = located(lines, entry, text, x.sources, x.start, x.end);
      filed(
        files,
        at === undefined ? pathToFileURL(entry).href : at.uri,
        diagnostic(lines, x, entry, text, true),
      );
    }
    return { files, read };
  }
}

function filed(
  files: Mut<Map<string, Diagnostic[]>>,
  uri: string,
  d: Diagnostic,
) {
  let list: Diagnostic[] = [];
  const had = files.get(uri);
  if (had !== undefined) list = had!.clone();
  list.push(d);
  files.set(uri, list);
}

// An error as a diagnostic of the document at `path`; one in another file is shown at its start,
// naming where it is, unless `anywhere`, when it is shown where it is, with no quick fix.
function diagnostic(
  lines: Mut<Lines>,
  e: Ref<CompileError>,
  path: string,
  text: string,
  anywhere = false,
): Diagnostic {
  const uri = pathToFileURL(path).href;
  const at = located(lines, path, text, e.sources, e.start, e.end);
  let related: Related[] = [];
  for (const n of e.notes) {
    const there = located(lines, path, text, e.sources, n.start, n.end);
    if (there !== undefined)
      related.push({ location: there, message: shown(n.message, e.names) });
  }
  if (at !== undefined && (anywhere || at.uri === uri)) {
    let d: Diagnostic = {
      range: at.range,
      severity: 1,
      code: e.code,
      source: "fish",
      message: said(e, e.names),
    };
    if (!anywhere) {
      const converts = convertQuicks(lines, path, text, e.sources, uri, e);
      if (converts.length > 0) {
        d.data = converts;
      } else {
        const fix =
          implementQuick(lines, path, text, e.sources, uri, e) ??
          matchQuick(lines, path, text, e.sources, uri, e) ??
          renameQuick(lines, path, text, e.sources, uri, e) ??
          importQuick(lines, path, text, e.sources, uri, e) ??
          quickFix(lines, text, d);
        if (fix !== undefined) d.data = [fix!];
      }
    }
    return withRelated(d, related);
  }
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

// Converts a Fix on a diagnostic into an LSP Quick fix when all its edits lie in `uri`.
function fixToQuick(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  uri: string,
  f: Ref<Fix>,
): Quick | undefined {
  if (f.edits.length === 0) return undefined;
  let edits: QuickEdit[] = [];
  for (const ed of f.edits) {
    const at = located(lines, path, text, sources, ed.start, ed.end);
    if (at === undefined || at.uri !== uri) return undefined;
    edits.push({ range: at.range, newText: ed.text });
  }
  return {
    title: f.message,
    edits,
    preferred: f.manual !== true,
  };
}

// Converts a single-edit machine-applicable Fix on a diagnostic into an LSP Quick fix when its
// edit lies in the open document `uri`.
function fixQuick(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  uri: string,
  e: Ref<CompileError>,
): Quick | undefined {
  for (const f of e.fixes) {
    if (f.edits.length !== 1) continue;
    const q = fixToQuick(lines, path, text, sources, uri, f);
    if (q !== undefined) return q;
  }
  return undefined;
}

// Converts all numeric-conversion Fixes on an E0111/E0101 diagnostic into LSP Quick fixes.
function convertQuicks(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  uri: string,
  e: Ref<CompileError>,
): Quick[] {
  let out: Quick[] = [];
  for (const f of e.fixes) {
    if (f.kind !== "convert") continue;
    const q = fixToQuick(lines, path, text, sources, uri, f);
    if (q !== undefined) out.push(q!);
  }
  return out;
}

function implementQuick(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  uri: string,
  e: Ref<CompileError>,
): Quick | undefined {
  if (e.implementStub === undefined) return undefined;
  const stub: Ref<ImplementStub> = e.implementStub!;
  const classAt = located(
    lines,
    path,
    text,
    sources,
    stub.classStart,
    stub.classEnd,
  );
  if (classAt === undefined || classAt.uri !== uri) return undefined;
  const classStart = offsetOf(text, classAt.range.start);
  const classEnd = offsetOf(text, classAt.range.end);
  const made = implementEdit(text, classStart, classEnd, stub, e.names);
  if (made === undefined) return undefined;
  return {
    title: made!.title,
    edits: [
      {
        range: {
          start: position(lines, path, text, made!.start),
          end: position(lines, path, text, made!.end),
        },
        newText: made!.text,
      },
    ],
    preferred: true,
  };
}

// Converts a fill-in-missing-match-arms Fix on an E0607 diagnostic into an LSP Quick fix.
function matchQuick(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  uri: string,
  e: Ref<CompileError>,
): Quick | undefined {
  for (const f of e.fixes) {
    if (f.kind !== "match" || f.edits.length !== 1) continue;
    const q = fixToQuick(lines, path, text, sources, uri, f);
    if (q !== undefined) return q;
  }
  return undefined;
}

// Converts a single-edit rename Fix on a diagnostic (such as a misspelled object literal field)
// into an LSP Quick fix.
function renameQuick(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  uri: string,
  e: Ref<CompileError>,
): Quick | undefined {
  for (const f of e.fixes) {
    if (f.kind !== "rename" || f.edits.length !== 1) continue;
    const ed: Ref<TextEdit> = f.edits[0]!;
    const at = located(lines, path, text, sources, ed.start, ed.end);
    if (at === undefined || at.uri !== uri) continue;
    return {
      title: f.message,
      edits: [{ range: at.range, newText: ed.text }],
      preferred: true,
    };
  }
  return undefined;
}

// Converts a missing-import Fix on an E0401 diagnostic into an LSP Quick fix.
function importQuick(
  lines: Mut<Lines>,
  path: string,
  text: string,
  sources: Ref<Source[]>,
  uri: string,
  e: Ref<CompileError>,
): Quick | undefined {
  for (const f of e.fixes) {
    if (f.kind !== "import" || f.edits.length !== 1) continue;
    const ed: Ref<TextEdit> = f.edits[0]!;
    const at = located(lines, path, text, sources, ed.start, ed.end);
    if (at === undefined || at.uri !== uri) continue;
    return {
      title: f.message,
      edits: [{ range: at.range, newText: ed.text }],
      preferred: true,
    };
  }
  return undefined;
}

// The quick fix of a diagnostic of the document `text`: an unused name renamed to start with `_`,
// or a misspelled name replaced by the one its message suggests. The range of a misspelled member
// or import spans more than the name, so the name it ends with is replaced, and only when it is the
// one the suggestion is near.
function quickFix(
  lines: Mut<Lines>,
  text: string,
  d: Ref<Diagnostic>,
): Quick | undefined {
  const start = offsetOf(text, d.range.start);
  const end = offsetOf(text, d.range.end);
  const said = text.slice(start as i64, end as i64);
  if (d.code === "W0001") {
    const range = {
      start: position(lines, "", text, start),
      end: position(lines, "", text, end),
    };
    return {
      title: `Rename to '_${said}'`,
      edits: [{ range, newText: "_" + said }],
      preferred: true,
    };
  }
  const meant = /; did you mean '([^']+)'\?$/.exec(d.message);
  const name = /#?[\w$]+$/.exec(said);
  if (meant === null || name === null) return undefined;
  const near = meant[1]!;
  if (suggestion(name[0]!, [near]) !== near) return undefined;
  const from = end - name[0]!.length;
  const range = {
    start: position(lines, "", text, from),
    end: position(lines, "", text, end),
  };
  return {
    title: `Change to '${near}'`,
    edits: [{ range, newText: near }],
    preferred: true,
  };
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

// A hint after each fallible call and `await` in `text` within `range`, naming what it can throw,
// and after the name of each unannotated `let` and `const` in the document, `m`, naming its type.
// A generic body's definition and its instances share nodes, so a place is hinted once, with the
// definition's types. Places are mapped through `sources`, so a body a kept check read again is
// hinted where it is written now.
export function hints(
  checked: Ref<Checked>,
  loaded: Ref<Loaded>,
  text: string,
  range: Ref<Range>,
): Hint[] {
  const sources: Ref<Source[]> = loaded.sources;
  let found = new Map<usize, Hint>();
  let lines = new Lines();
  const arenas: Ref<Arenas> = checked.tables.arenas;
  let names = new Map<string, Span>();
  if (loaded.modules.length > 0)
    unannotated(loaded.modules[0]!.statements, names);
  let typed = new Map<string, [Type, boolean]>();
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    const definition = !instance.concrete;
    const body = bodyOf(arenas, instance);
    // A body an edit checked again isn't in the module as first loaded, only in the arena.
    if (here(sources, body.end) <= text.length)
      unannotated(statementsOf(arenas, instance), names);
    if (body.comptime === "const" && body.name.startsWith("const "))
      settle(
        typed,
        `${body.start}:${body.name.slice(6)}`,
        instance.returns,
        definition,
      );
    for (const [node, local] of instance.locals.entries()) {
      if (!checked.tables.declarations.has(node.id)) continue;
      const l = arenas.localOf(local);
      settle(typed, `${node.start}:${l.name}`, l.type, definition);
    }
  }
  for (const [key, at] of names.entries()) {
    const t = typed.get(key);
    if (t === undefined) continue;
    const end = here(sources, at.end);
    if (end > text.length || found.has(end)) continue;
    const place = position(lines, "", text, end);
    if (!before(range.start, place) || !before(place, range.end)) continue;
    const shown = named(checked, t![0]);
    if (
      shown.toLowerCase() ===
      text.slice(here(sources, at.start) as i64, end as i64).toLowerCase()
    )
      continue;
    // TypeScript's length, past which its hints are cut short.
    let hint: Hint = {
      position: place,
      label: ": " + (shown.length > 30 ? shown.slice(0, 27) + "..." : shown),
      paddingLeft: false,
    };
    if (shown.length > 30) hint.tooltip = shown;
    found.set(end, hint);
  }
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

function moveHint(at: Position): Hint {
  return { position: at, label: "move", paddingRight: true };
}

// A hint before each use in `text` within `range` that moves a value out of its place, which
// can't be read again until it is given a new one. Like `hints`, a place is hinted once.
export function moveHints(
  checked: Ref<Checked>,
  sources: Ref<Source[]>,
  text: string,
  range: Ref<Range>,
): Hint[] {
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
    if (before(range.start, place) && before(place, range.end))
      out.push(moveHint(place));
  }
  return out;
}

function borrowHint(at: Position, kind: BorrowMarkerKind): Hint {
  if (kind === "mut")
    return {
      position: at,
      label: "mut",
      paddingRight: true,
      tooltip: "lent mutably (Mut)",
    };
  if (kind === "move")
    return {
      position: at,
      label: "move",
      paddingRight: true,
      tooltip: "moved by value",
    };
  return {
    position: at,
    label: "ref",
    paddingRight: true,
    tooltip: "lent read-only (Ref)",
  };
}

// A hint before each non-Copy call argument in `text` within `range`, showing whether it is lent
// read-only (`ref`), lent mutably (`mut`), or moved (`move`). Deduplicates across generic
// instances and skips moves already marked by `moveHints`.
export function borrowHints(
  checked: Ref<Checked>,
  sources: Ref<Source[]>,
  text: string,
  range: Ref<Range>,
  mode: BorrowHintsMode = "all",
): Hint[] {
  if (mode === "off") return [];
  let moved = new Set<usize>();
  for (const instance of compiledOf(checked)) {
    if (instance.moves === undefined) continue;
    for (const start of instance.moves!) {
      const at = here(sources, start);
      if (at < text.length) moved.add(at);
    }
  }
  let found = new Map<usize, BorrowMarkerKind>();
  for (const instance of compiledOf(checked)) {
    if (instance.borrows === undefined) continue;
    for (const b of instance.borrows!) {
      if (mode === "mutAndMove" && b.kind === "read") continue;
      const at = here(sources, b.at);
      if (at >= text.length) continue;
      if (b.kind === "move" && moved.has(at)) continue;
      const prev = found.get(at);
      if (prev === undefined) {
        found.set(at, b.kind);
      } else if (prev !== b.kind) {
        if (b.kind === "move" || (b.kind === "mut" && prev === "read"))
          found.set(at, b.kind);
      }
    }
  }
  let ats = [...found.keys()];
  ats.sort((a, b) => (a as i64) - (b as i64));
  let lines = new Lines();
  let out: Hint[] = [];
  for (const at of ats) {
    const place = position(lines, "", text, at);
    if (!before(range.start, place) || !before(place, range.end)) continue;
    out.push(borrowHint(place, found.get(at)!));
  }
  return out;
}

function snapToBrace(text: string, at: usize): usize {
  if (at > 0 && at <= text.length && text.charCodeAt(at - 1) === 125) return at;
  let i = at;
  while (i < text.length) {
    const c = text.charCodeAt(i);
    if (c === 32 || c === 9 || c === 10 || c === 13) {
      i++;
    } else if (
      c === 47 &&
      i + 1 < text.length &&
      text.charCodeAt(i + 1) === 47
    ) {
      i += 2;
      while (i < text.length && text.charCodeAt(i) !== 10) i++;
    } else {
      break;
    }
  }
  return i < text.length && text.charCodeAt(i) === 125 ? i + 1 : at;
}

function dropHint(at: Position, names: Ref<string[]>, kind: DropKind): Hint {
  const joined = names.join(", ");
  const why =
    kind === "return"
      ? "dropped on return"
      : kind === "throw"
        ? "dropped on throw"
        : kind === "break"
          ? "dropped on break"
          : kind === "continue"
            ? "dropped on continue"
            : kind === "overwrite"
              ? "previous value dropped before assignment"
              : "dropped at end of scope";
  return {
    position: at,
    label: `drop ${joined}`,
    paddingLeft: true,
    tooltip: `${joined}: ${why}`,
  };
}

// A hint where live owned (non-Copy, drop-requiring) locals are dropped in `text` within `range`,
// at scope exits, early returns/throws/jumps, and overwrites.
export function dropHints(
  checked: Ref<Checked>,
  sources: Ref<Source[]>,
  text: string,
  range: Ref<Range>,
): Hint[] {
  let found = new Map<usize, { kind: DropKind; names: string[] }>();
  for (const instance of compiledOf(checked)) {
    if (instance.drops === undefined) continue;
    for (const d of instance.drops!) {
      const mapped = here(sources, d.at);
      if (mapped > text.length) continue;
      const at = d.kind === "scope" ? snapToBrace(text, mapped) : mapped;
      if (at > text.length) continue;
      const prev = found.get(at);
      if (prev === undefined) {
        found.set(at, { kind: d.kind, names: [...d.names] });
      } else {
        let merged = [...prev!.names];
        for (const name of d.names)
          if (!merged.includes(name)) merged.push(name);
        found.set(at, { kind: prev!.kind, names: merged });
      }
    }
  }
  let ats = [...found.keys()];
  ats.sort((a, b) => (a as i64) - (b as i64));
  let lines = new Lines();
  let out: Hint[] = [];
  for (const at of ats) {
    const place = position(lines, "", text, at);
    if (!before(range.start, place) || !before(place, range.end)) continue;
    const entry = found.get(at)!;
    out.push(dropHint(place, entry.names, entry.kind));
  }
  return out;
}

// Each binding's name in `text`, as LSP's semantic tokens encode them: five numbers per name, its
// line and start relative to the name before it, its length, its type and its modifiers' bits, by
// their places in the legend `CAPABILITIES` sends. `mutable` marks a binding that can be assigned
// again, `readonly` one that can't, and `mutableBorrow` one holding a `Mut` borrow.
// A generic body's definition and its instances share nodes, so a name is marked once; a name the
// compiler made up, or one written in another file, isn't marked at all.
export function semanticTokens(
  checked: Ref<Checked>,
  sources: Ref<Source[]>,
  text: string,
): usize[] {
  const arenas: Ref<Arenas> = checked.tables.arenas;
  let found = new Map<usize, [usize, usize, usize]>();
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    for (const [node, id] of instance.locals.entries()) {
      const local = arenas.localOf(id);
      if (!/^[A-Za-z_$][\w$]*$/.test(local.name)) continue;
      const start = wordIn(
        text,
        here(sources, node.start),
        here(sources, node.end),
        local.name,
      );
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
function wordIn(
  text: string,
  first: usize,
  last: usize,
  name: string,
): usize | undefined {
  const end = Math.min(last, text.length) as i64;
  for (let at = first as i64; at + (name.length as i64) <= end; at++) {
    if (!text.startsWith(name, at)) continue;
    if (at > 0 && /[\w$#.]/.test(text.charAt(at - 1))) continue;
    if (/[\w$]/.test(text.charAt(at + (name.length as i64)))) continue;
    return at as usize;
  }
  return undefined;
}

// Records a binding's type under `key`, a generic definition's over its instances'.
function settle(
  typed: Mut<Map<string, [Type, boolean]>>,
  key: string,
  type: Type,
  definition: boolean,
) {
  const was = typed.get(key);
  if (was !== undefined && (was![1] || !definition)) return;
  typed.set(key, [type, definition]);
}

// Where the name of each declarator in `statements` worth a type hint is written, added to `out`,
// keyed as the checker keys the binding: by the start of the statement it was split into, the
// declarator's own for all but the first, or the declarator's for a top-level const, and the name.
// As TypeScript does, a `const` whose value says its type, a literal, `new`, an object or an
// assertion, isn't hinted.
function unannotated(statements: Ref<Stmt[]>, out: Mut<Map<string, Span>>) {
  for (const s of statements) {
    walk({ of: "stmt", node: s }, (n) => {
      if (n.of !== "stmt" || n.node.kind !== "let") return;
      const st = n.node;
      for (let i: usize = 0; i < st.declarations.length; i++) {
        const d: Ref<Declarator> = st.declarations[i]!;
        if (
          d.target.kind !== "ident" ||
          d.type !== undefined ||
          d.init === undefined
        )
          continue;
        if (st.keyword === "const" && plain(d.init!)) continue;
        out.set(`${d.start}:${d.target.name}`, {
          start: d.target.start,
          end: d.target.end,
        });
        if (i === 0)
          out.set(`${st.start}:${d.target.name}`, {
            start: d.target.start,
            end: d.target.end,
          });
      }
    });
  }
}

function plain(e: Ref<Expr>): boolean {
  if (e.kind === "unary")
    return (
      (e.op === "-" || e.op === "+") &&
      (e.operand.kind === "int" ||
        e.operand.kind === "float" ||
        e.operand.kind === "bigint")
    );
  if (e.kind === "template") return e.exprs.length === 0;
  return [
    "int",
    "float",
    "bigint",
    "string",
    "bool",
    "null",
    "new",
    "object",
    "as",
    "satisfies",
  ].includes(e.kind);
}

// The layout, copy, and drop behavior of the type `shown` names in the document, in a block to
// append to a hover; empty when it names no type with a layout, such as a type parameter.
// It checks the document again, so it runs only when a hover asks.
function layoutBlock(path: string, text: string, shown: string): string {
  try {
    return (
      "\n\n```text\n" + formatHoverLayouts(layoutsOf(path, text, shown)) + "```"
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

// The doc comment of the declaration at `decl`, in the document at `path` holding `text` or
// whichever of the program's files holds it.
function docOf(
  index: Ref<Index>,
  path: string,
  text: string,
  decl: Ref<Declared | undefined>,
): string {
  if (decl === undefined) return "";
  const at = sourceOf(text, path, decl!.start, index.files);
  const doc = docAt(at.src, at.offset);
  return doc === undefined ? "" : `\n\n${doc!}`;
}

// What hovering at `offset` shows, in markdown, and where: the type of the expression there, as
// `name: type` for a name, its declaration's doc comment, where the name is declared and how its
// type is laid out; or, on a type's name, its doc comment and layout.
/** @throws {TypeError} */
export function hover(
  checked: Ref<Checked>,
  index: Ref<Index>,
  path: string,
  text: string,
  offset: usize,
): { value: string; range: Range } | undefined {
  const typed = index.typedAt(offset);
  const decl = index.declAt(offset);
  const doc = docOf(index, path, text, decl);
  let lines = new Lines();
  if (typed === undefined) {
    const w = wordAt(text, offset);
    if (w === undefined) return undefined;
    const block = layoutBlock(path, text, w!.word);
    if (block === "" && doc === "") return undefined;
    const range = {
      start: position(lines, path, text, w!.start),
      end: position(lines, path, text, w!.start + w!.word.length),
    };
    // A name nothing types, such as a declaration's own, isn't known to be a type's.
    const value =
      block === ""
        ? doc.slice(2)
        : "```fsh\ntype " + w!.word + "\n```" + doc + block;
    return { value, range };
  }
  const t = named(checked, typed!.type);
  let value =
    "```fsh\n" +
    (typed!.name === undefined ? t : `${shownName(typed!.name!)}: ${t}`) +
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
  return { value, range };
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
  let statements: Stmt[];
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
    let target: string;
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

// A class or interface as a type hierarchy item, found in the check of the document at `uri`;
// none for one in std.
function typeItemOf(
  lines: Mut<Lines>,
  index: Ref<Index>,
  uri: string,
  path: string,
  text: string,
  t: Ref<TypeItem>,
): Item | undefined {
  const span = located(
    lines,
    path,
    text,
    index.files,
    t.span.start,
    t.span.end,
  );
  const name = located(
    lines,
    path,
    text,
    index.files,
    t.decl.start,
    t.decl.end,
  );
  if (span === undefined || name === undefined) return undefined;
  return {
    name: t.name,
    kind: t.kind,
    uri: span!.uri,
    range: span!.range,
    selectionRange: name!.range,
    data: { uri, start: t.decl.start },
  };
}

// The type hierarchy's answers: the class or interface at `offset`, for
// `textDocument/prepareTypeHierarchy`, or the item's supertypes or subtypes.
export function typeHierarchy(
  index: Ref<Index>,
  uri: string,
  path: string,
  text: string,
  method: string,
  offset: usize,
  start: usize,
): string {
  let lines = new Lines();
  if (method === "textDocument/prepareTypeHierarchy") {
    const t = index.typeAt(offset);
    const item =
      t === undefined
        ? undefined
        : typeItemOf(lines, index, uri, path, text, t!);
    return item === undefined ? "null" : JSON.stringify([item!]);
  }
  const list =
    method === "typeHierarchy/supertypes"
      ? index.supertypesOf(start)
      : index.subtypesOf(start);
  let out: Item[] = [];
  for (const t of list) {
    const item = typeItemOf(lines, index, uri, path, text, t);
    if (item !== undefined) out.push(item!);
  }
  return JSON.stringify(out);
}

// The workspace edit renaming what is at `offset` of the first of `held`'s file to `to`, as
// `{ changes }` by file. `refused` says why it can't be renamed.
/** @throws {CompileError | Error | IoError} */
export function renamed(
  held: Ref<Checks[]>,
  offset: usize,
  to: string,
  open: Ref<Map<string, string>>,
  roots: Ref<string[]>,
): { edit: string } | { refused: string } {
  const path = held[0]!.entry;
  const made = renameEdits(held, path, offset, to, open, (root) => {
    let out: string[] = [];
    fshFilesUnder(root, out);
    for (const r of roots)
      if (!r.startsWith(`${root}/`) && r !== root) fshFilesUnder(r, out);
    return out;
  });
  if ("refused" in made) return { refused: made.refused };
  let lines = new Lines();
  let out: string[] = [];
  for (const [file, edits] of made.edits) {
    const src = made.texts.get(file)!;
    let list: string[] = [];
    for (const e of edits)
      list.push(
        JSON.stringify({
          range: {
            start: position(lines, file, src, e.start),
            end: position(lines, file, src, e.end),
          },
          newText: e.text,
        }),
      );
    out.push(`${JSON.stringify(pathToFileURL(file).href)}:[${list.join(",")}]`);
  }
  return { edit: `{"changes":{${out.join(",")}}}` };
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
  return typed!.name === undefined ? t : `${shownName(typed!.name!)}: ${t}`;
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
    // A class's name alone checks as its constructor, a function value with no members of its own.
    if (members.length > 0 || !bare)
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

// A signature as LSP shows it: parameter labels are offsets into its label.
type Signature = {
  label: string;
  documentation?: string;
  parameters: { label: [usize, usize] }[];
};

// A callee the cursor's call names: where the whole callee starts, as in `a.b.c` or `new C`, and
// where its last name is.
type Callee = { from: usize; nameStart: usize; nameEnd: usize; isNew: boolean };

// The call the cursor at `offset` is inside, and how many of its arguments come before the cursor.
// The document is read from its start, so a bracket in a string or comment is no bracket. The
// innermost open `(` whose callee is a name is the call; a block's `{` ends the search, since a
// call around a block doesn't take what is typed in it.
function callAt(
  text: string,
  offset: usize,
): { callee: Callee; active: usize } | undefined {
  let opens: usize[] = [];
  let commas: usize[] = [];
  let i: usize = 0;
  while (i < offset) {
    const c = text.charAt(i as i64);
    const next = text.charAt((i + 1) as i64);
    if (c === "/" && next === "/") {
      const end = text.indexOf("\n", i as i64);
      if (end < 0 || (end as usize) >= offset) return undefined;
      i = end as usize;
      continue;
    }
    if (c === "/" && next === "*") {
      const end = text.indexOf("*/", (i + 2) as i64);
      if (end < 0 || (end as usize) + 2 > offset) return undefined;
      i = (end as usize) + 2;
      continue;
    }
    if (c === '"' || c === "'" || c === "`") {
      i = stringEnd(text, i, offset);
      continue;
    }
    if (c === "(" || c === "[" || c === "{") {
      opens.push(i);
      commas.push(0);
    } else if ((c === ")" || c === "]" || c === "}") && opens.length > 0) {
      const _open = opens.pop();
      const _commas = commas.pop();
    } else if (c === "," && commas.length > 0)
      commas[commas.length - 1] = commas[commas.length - 1]! + 1;
    i++;
  }
  for (let k = opens.length; k > 0; k--) {
    const open = opens[k - 1]!;
    if (text.charAt(open as i64) === "{") {
      const before = text.slice(0, open as i64).trimEnd();
      if (before.endsWith(")") || before.endsWith("=>")) return undefined;
      continue;
    }
    if (text.charAt(open as i64) !== "(") continue;
    const callee = calleeBefore(text, open);
    if (callee !== undefined)
      return { callee: callee!, active: commas[k - 1]! };
  }
  return undefined;
}

// Just past the string, template or character literal opening at `at`, or `limit` when it doesn't
// close before it.
function stringEnd(text: string, at: usize, limit: usize): usize {
  const quote = text.charAt(at as i64);
  let i = at + 1;
  while (i < limit && text.charAt(i as i64) !== quote)
    i += text.charAt(i as i64) === "\\" ? 2 : 1;
  return Math.min(i + 1, limit);
}

// The callee of the `(` at `open`, past any type arguments; undefined when it is a keyword, as in
// `if (`, or a function's name in its declaration.
function calleeBefore(text: string, open: usize): Callee | undefined {
  let end = open;
  while (end > 0 && /\s/.test(text.charAt((end - 1) as i64))) end--;
  if (end > 0 && text.charAt((end - 1) as i64) === ">") {
    let depth: usize = 0;
    while (end > 0) {
      const c = text.charAt((end - 1) as i64);
      end--;
      if (c === ">") depth++;
      else if (c === "<") {
        depth--;
        if (depth === 0) break;
      } else if (c === ";" || c === "{" || c === "}") return undefined;
    }
    while (end > 0 && /\s/.test(text.charAt((end - 1) as i64))) end--;
  }
  let start = end;
  while (start > 0 && /[\w$#]/.test(text.charAt((start - 1) as i64))) start--;
  if (start === end) return undefined;
  const name = text.slice(start as i64, end as i64);
  if (/^\d/.test(name) || isReserved(name)) return undefined;
  const from = chainStart(text, end);
  const before = text.slice(0, from as i64).trimEnd();
  if (/\bfunction\s*\*?$/.test(before)) return undefined;
  return { from, nameStart: start, nameEnd: end, isNew: /\bnew$/.test(before) };
}

// Just past the `)` closing the call the cursor at `offset` is in, or `offset` when nothing does.
function callEnd(text: string, offset: usize): usize {
  let depth: usize = 0;
  let i = offset;
  while (i < text.length) {
    const c = text.charAt(i as i64);
    if (c === '"' || c === "'" || c === "`") {
      i = stringEnd(text, i, text.length);
      continue;
    }
    if (c === "(" || c === "[" || c === "{") depth++;
    else if (c === ")" || c === "]" || c === "}") {
      if (depth === 0) return c === ")" ? i + 1 : offset;
      depth--;
    }
    i++;
  }
  return offset;
}

// The signature help for the call the cursor at `offset` is in: a function's or a method's every
// signature, or a class's constructors' after `new`. The document is read with the call cut down to
// its callee, or to a method's receiver, whose type comes from checking it, as completion checks it
// and sharing completion's kept check; a name, which a call being typed needs no check to find, is
// looked up in the files the cut document loads. Each signature is read from its file's own parse,
// where overload signatures are as written.
/** @throws {Error | IoError} */
export function signatureHelp(
  path: string,
  text: string,
  offset: usize,
  open: Map<string, string>,
  last: Mut<Completed[]>,
): string {
  const call = callAt(text, offset);
  if (call === undefined) return "null";
  const c: Ref<Callee> = call!.callee;
  const name = text.slice(c.nameStart as i64, c.nameEnd as i64);
  let objectEnd = c.nameStart;
  const member = objectEnd > c.from;
  if (member) {
    objectEnd--;
    if (objectEnd > 0 && text.charAt((objectEnd - 1) as i64) === "?")
      objectEnd--;
  }
  if (c.isNew && member) return "null";
  const cut =
    text.slice(0, (member ? objectEnd : c.nameEnd) as i64) +
    text.slice(callEnd(text, offset) as i64);
  let found: Signature[] = [];
  if (member) {
    let files = open.clone();
    files.set(path, cut);
    if (checkedFor(cachedSession(), path, files, last)) {
      const object = typeEnding(last[0]!.index, c.from, objectEnd);
      if (object !== undefined)
        found = methodSignatures(
          last[0]!.kept.checked,
          last[0]!.kept.loaded,
          object!,
          name,
        );
    }
  }
  if (found.length === 0) {
    const owner = member ? text.slice(c.from as i64, objectEnd as i64) : name;
    if (!/^[A-Za-z_$][\w$]*$/.test(owner)) return "null";
    let loaded: Loaded | undefined;
    try {
      let compilation = newCompilation(cachedSession());
      loaded = load(compilation, path, cut, (p) => open.get(p));
    } catch (e) {
      if (e instanceof CompileError) return "null";
      throw e;
    }
    const src = declaringText(loaded!, owner);
    if (src === undefined) return "null";
    found = member
      ? signaturesIn(src!, owner, name, true)
      : c.isNew
        ? signaturesIn(src!, name, "constructor", false)
        : signaturesIn(src!, name, undefined, false);
  }
  if (found.length === 0) return "null";
  let active: usize = 0;
  for (let i: usize = 0; i < found.length; i++) {
    if (found[i]!.parameters.length > call!.active) {
      active = i;
      break;
    }
  }
  return JSON.stringify({
    signatures: found,
    activeSignature: active,
    activeParameter: call!.active,
  });
}

// The text of the file declaring `name` for the program's entry file: its own top-level
// declaration, or the one it imports, followed through re-exports.
function declaringText(loaded: Ref<Loaded>, name: string): string | undefined {
  if (loaded.modules.length === 0) return undefined;
  const decl = declaredFor(
    loaded.modules,
    loaded.sources,
    loaded.modules[0]!,
    name,
  );
  return decl === undefined ? undefined : textAt(loaded, decl!.start);
}

// The text now of the file holding the program's offset `at`.
function textAt(loaded: Ref<Loaded>, offset: usize): string | undefined {
  const at = placeOf(loaded.sources, offset);
  let found: i64 = -1;
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const base = loaded.modules[i]!.base;
    if (
      base <= at &&
      (found < 0 || base > loaded.modules[found as usize]!.base)
    )
      found = i as i64;
  }
  if (found < 0) return undefined;
  const m: Ref<Module> = loaded.modules[found as usize]!;
  for (const s of loaded.sources) if (s.base === m.base) return s.src;
  return m.src;
}

// The signatures of the method `name` a value of type `t` has: its class's, or the nearest class
// it extends that declares one.
function methodSignatures(
  checked: Ref<Checked>,
  loaded: Ref<Loaded>,
  t: Type,
  name: string,
): Signature[] {
  const typing: Ref<Typing> = checked.tables.typing;
  let at: Type = t;
  const r = typing.recOf(at);
  if (r?.kind === "ref") at = r.to;
  const d = typing.recOf(at);
  if (d?.kind === "dyn") at = d.of;
  if (typing.kindOf(at) !== "class") return [];
  const arenas: Ref<Arenas> = checked.tables.arenas;
  let id: ClassId | undefined = undefined;
  for (let c: usize = 1; c <= arenas.classCount(); c++)
    if (arenas.classOf(c as ClassId).type === at) id = c as ClassId;
  while (id !== undefined) {
    const info: Ref<ClassInfo> = arenas.classOf(id!);
    const node = arenas.classNodeOf(id!);
    const src = textAt(loaded, node.start);
    if (node.name !== undefined && src !== undefined) {
      const found = signaturesIn(src!, node.name!, name, false);
      if (found.length > 0) return found;
    }
    id = info.base;
  }
  return [];
}

// The signatures `src` declares at its top level for the function `name`; or, given `member`, for
// the class `name`'s methods of that name, its static ones when `statics`, or its constructors for
// "constructor". With overload signatures the implementation's is left out, as TypeScript leaves it.
function signaturesIn(
  src: string,
  name: string,
  member: string | undefined,
  statics: boolean,
): Signature[] {
  let program: Stmt[];
  try {
    program = parse(src, { last: 0 });
  } catch (e) {
    return [];
  }
  let overloads: Signature[] = [];
  let bodies: Signature[] = [];
  for (const s of program)
    collectSignatures(src, s, name, member, statics, overloads, bodies);
  return overloads.length > 0 ? overloads : bodies;
}

function collectSignatures(
  src: string,
  s: Ref<Stmt>,
  name: string,
  member: string | undefined,
  statics: boolean,
  overloads: Mut<Signature[]>,
  bodies: Mut<Signature[]>,
): void {
  if (s.kind === "export") {
    collectSignatures(src, s.body, name, member, statics, overloads, bodies);
    return;
  }
  if (member === undefined) {
    if (s.kind !== "function" || s.name !== name) return;
    const made = signatureOf(
      src,
      name,
      s.typeParams,
      s.params,
      s.returnType,
      s.doc,
    );
    if (s.body === undefined) overloads.push(made);
    else bodies.push(made);
    return;
  }
  if (s.kind !== "class" || s.name !== name) return;
  for (const m of s.members) {
    const made = memberSignature(src, m, name, member!, statics);
    if (made === undefined) continue;
    if (
      (m.kind === "method" || m.kind === "constructor") &&
      m.body === undefined
    )
      overloads.push(made!);
    else bodies.push(made!);
  }
}

// The signature of the class `owner`'s member `m` when it is the method `member`, static when
// `statics`, or a constructor when `member` is "constructor".
function memberSignature(
  src: string,
  m: Ref<ClassMember>,
  owner: string,
  member: string,
  statics: boolean,
): Signature | undefined {
  if (m.kind === "constructor")
    return member === "constructor"
      ? signatureOf(src, `new ${owner}`, [], m.params, undefined, m.doc)
      : undefined;
  if (
    m.kind !== "method" ||
    typeof m.name !== "string" ||
    m.name !== member ||
    m.modifiers.includes("static") !== statics
  )
    return undefined;
  return signatureOf(src, member, m.typeParams, m.params, m.returnType, m.doc);
}

// `name<T>(params): ret`, written as the declaration writes each part; a `this` parameter is left out.
function signatureOf(
  src: string,
  name: string,
  typeParams: Ref<TypeParam[]>,
  params: Ref<Param[]>,
  returnType: Ref<TypeNode | undefined>,
  doc: string | undefined,
): Signature {
  let label = name;
  if (typeParams.length > 0)
    label += "<" + typeParams.map((t) => spanText(src, t)).join(", ") + ">";
  label += "(";
  let parameters: { label: [usize, usize] }[] = [];
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    if (parameters.length > 0) label += ", ";
    const start = label.length;
    label += spanText(src, p);
    parameters.push({ label: [start, label.length] });
  }
  label += ")";
  if (returnType !== undefined)
    label += ": " + src.slice(returnType!.start as i64, returnType!.end as i64);
  let made: Signature = { label, parameters };
  if (doc !== undefined) made.documentation = doc!;
  return made;
}

function spanText(src: string, n: Ref<Span>): string {
  return src.slice(n.start as i64, n.end as i64);
}

// The edit formatting `text` makes, at `width` columns: the whole document replaced, or none when
// it is formatted already or doesn't parse. Given `selected`, lines from 1, only the statements they
// touch are formatted.
export function formatting(
  text: string,
  width: i64 = 80,
  selected?: [i64, i64],
): string {
  let formatted: string;
  try {
    formatted =
      selected === undefined
        ? format(text, width)
        : formatRange(text, selected[0], selected[1], width);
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

// The folding ranges of `text` from its parse, each over more than one line, or none when it
// doesn't parse. A range whose last line holds only its closing bracket ends the line before, so
// the bracket stays in sight, as TypeScript's server folds.
export function foldingRanges(text: string): string {
  let ids: Ids = { last: 0 };
  let program: Stmt[];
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
    out.push(
      `{"startLine":${first},"endLine":${last}${f.imports ? ',"kind":"imports"' : ""}}`,
    );
  }
  return `[${out.join(",")}]`;
}

// Whether the text ending at `end` ends with a closing bracket alone on its line.
function closesLine(text: string, end: usize): boolean {
  if (
    end === 0 ||
    !["}", "]", ")"].includes(text.slice((end as i64) - 1, end as i64))
  )
    return false;
  const lineStart = text.lastIndexOf("\n", (end as i64) - 1) + 1;
  return text.slice(lineStart, (end as i64) - 1).trim() === "";
}

// The selection ranges of `text` at each of `at`, from its parse: the nodes holding the position,
// innermost first, each the parent of the one before, out to the whole document; none when it
// doesn't parse.
export function selectionRanges(text: string, at: Ref<Position[]>): string {
  let ids: Ids = { last: 0 };
  let program: Stmt[];
  try {
    program = parse(text, ids);
  } catch (e) {
    return "null";
  }
  let lines = new Lines();
  let out: string[] = [];
  for (const p of at) {
    let chain = selection(program, offsetOf(text, p), text.length);
    if (
      chain.length === 0 ||
      chain[chain.length - 1]!.start !== 0 ||
      chain[chain.length - 1]!.end !== text.length
    )
      chain.push({ start: 0, end: text.length });
    let json = "";
    for (let i = chain.length; i > 0; i--) {
      const range = {
        start: position(lines, "", text, chain[i - 1]!.start),
        end: position(lines, "", text, chain[i - 1]!.end),
      };
      json =
        json === ""
          ? `{"range":${JSON.stringify(range)}}`
          : `{"range":${JSON.stringify(range)},"parent":${json}}`;
    }
    out.push(json);
  }
  return `[${out.join(",")}]`;
}

// The `[fmt] width` of the package holding `path`, or 80 when there is none or its manifest
// doesn't load: a broken manifest shouldn't stop the editor formatting.
function formatWidth(path: string): i64 {
  try {
    const found = findManifest(dirname(path));
    if (found === undefined) return 80;
    return loadManifest(found!).fmtWidth ?? 80;
  } catch (_e) {
    return 80;
  }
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
  let program: Stmt[];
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

// An entry of a document's outline, LSP's `DocumentSymbol`; a class's and an enum's have their
// members as `children`.
type Outlined = {
  name: string;
  detail: string;
  kind: i64;
  range: Range;
  selectionRange: Range;
  children?: Outlined[];
};

// LSP's symbol kinds.
const CLASS = 5;
const METHOD = 6;
const PROPERTY = 7;
const FIELD = 8;
const CONSTRUCTOR = 9;
const ENUM = 10;
const INTERFACE = 11;
const FUNCTION = 12;
const ENUM_MEMBER = 22;

// The outline of `text` from its parse alone: its functions, classes with their members, statics
// included, enums with theirs, interfaces and type aliases. Overload signatures fold into one entry
// with the implementation after them, as TypeScript's outline shows them. A document that doesn't
// parse has none.
export function outline(text: string): string {
  return JSON.stringify(outlined(text));
}

function outlined(text: string): Outlined[] {
  let program: Stmt[];
  try {
    program = parse(text, { last: 0 });
  } catch (e) {
    return [];
  }
  let lines = new Lines();
  let out: Outlined[] = [];
  let overloads = new Overloads();
  for (const s of program) outlineOf(text, lines, s, out, overloads);
  return out;
}

// LSP's `SymbolInformation`: a declaration found by `workspace/symbol`.
type Found = {
  name: string;
  kind: i64;
  location: Location;
  containerName?: string;
};

// The `workspace/symbol` answer: every declaration of the outlines of `files`, text by path, whose
// name matches `query`, files in path order, a class's and an enum's members named in them.
// ponytail: every file is parsed again on each request; keep outlines by text if large workspaces lag.
export function workspaceSymbols(
  files: Ref<Map<string, string>>,
  query: string,
): string {
  let paths: string[] = [];
  for (const [path, _text] of files) paths.push(path);
  paths.sort();
  const wanted = query.toLowerCase();
  let out: Found[] = [];
  for (const path of paths) {
    const uri = pathToFileURL(path).href;
    for (const e of outlined(files.get(path)!)) {
      if (matches(e.name, wanted))
        out.push({
          name: e.name,
          kind: e.kind,
          location: { uri, range: e.range.clone() },
        });
      if (e.children === undefined) continue;
      for (const c of e.children!)
        if (matches(c.name, wanted))
          out.push({
            name: c.name,
            kind: c.kind,
            location: { uri, range: c.range.clone() },
            containerName: e.name,
          });
    }
  }
  return JSON.stringify(out);
}

// Whether `query`'s characters, lowercase, appear in `name` in order, as editors filter symbols.
function matches(name: string, query: string): boolean {
  const lower = name.toLowerCase();
  let at: i64 = 0;
  for (const ch of query) {
    at = lower.indexOf(ch, at);
    if (at < 0) return false;
    at += ch.length as i64;
  }
  return true;
}

// The path a `file:` URI names, or undefined for any other URI.
function pathOf(uri: string): string | undefined {
  if (!uri.startsWith("file:")) return undefined;
  try {
    return fileURLToPath(uri);
  } catch (_e) {
    return undefined;
  }
}

// The text of the file at `path`, or undefined when it can't be read.
function textOf(path: string): string | undefined {
  try {
    return readFileSync(path, "utf8");
  } catch (_e) {
    return undefined;
  }
}

// The `.fsh` files under `dir` and the directories below it, by path, but for hidden directories
// and `node_modules`.
function fshFilesUnder(dir: string, out: Mut<string[]>): void {
  let names: string[] = [];
  try {
    names = readdirSync(dir);
  } catch (_e) {
    return;
  }
  for (const name of names) {
    const path = join(dir, name);
    let directory: boolean;
    try {
      const st = lstatSync(path);
      if (st.isFile() && name.endsWith(".fsh")) out.push(path);
      directory = st.isDirectory();
    } catch (_e) {
      continue;
    }
    if (directory && !name.startsWith(".") && name !== "node_modules")
      fshFilesUnder(path, out);
  }
}

function outlineOf(
  text: string,
  lines: Mut<Lines>,
  s: Ref<Stmt>,
  out: Mut<Outlined[]>,
  overloads: Mut<Overloads>,
): void {
  if (s.kind === "export" || s.kind === "declare") {
    outlineOf(text, lines, s.body, out, overloads);
    return;
  }
  if (s.kind === "exportDefault") {
    if (s.declaration !== undefined)
      outlineOf(text, lines, s.declaration!, out, overloads);
    return;
  }
  if (s.kind === "function") {
    const name = s.name === "" ? "default" : s.name;
    overloads.add(
      out,
      entry(
        text,
        lines,
        name,
        signatureOf(text, "", s.typeParams, s.params, s.returnType, undefined)
          .label,
        FUNCTION,
        s,
      ),
      s.body !== undefined,
    );
    return;
  }
  overloads.close();
  if (s.kind === "class") {
    let made = entry(text, lines, s.name ?? "default", "", CLASS, s);
    let children: Outlined[] = [];
    let inner = new Overloads();
    for (const m of s.members) memberOf(text, lines, m, children, inner);
    made.children = children;
    out.push(made);
  } else if (s.kind === "enum") {
    let made = entry(text, lines, s.name, "", ENUM, s);
    let children: Outlined[] = [];
    for (const m of s.members)
      children.push(entry(text, lines, m.name, "", ENUM_MEMBER, m));
    made.children = children;
    out.push(made);
  } else if (s.kind === "interface") {
    out.push(entry(text, lines, s.name, "", INTERFACE, s));
  } else if (s.kind === "typeAlias") {
    // typescript-language-server gives a type alias the class kind; LSP has none of its own.
    out.push(entry(text, lines, s.name, "", CLASS, s));
  }
}

// A class member's entry: its constructor, methods, fields and accessors, static or not. A member
// with a computed name, an index signature and a static block have none.
function memberOf(
  text: string,
  lines: Mut<Lines>,
  m: Ref<ClassMember>,
  out: Mut<Outlined[]>,
  overloads: Mut<Overloads>,
): void {
  const statics = m.modifiers.includes("static") ? "static " : "";
  if (m.kind === "constructor") {
    overloads.add(
      out,
      entry(
        text,
        lines,
        "constructor",
        signatureOf(text, "", [], m.params, undefined, undefined).label,
        CONSTRUCTOR,
        m,
      ),
      m.body !== undefined,
    );
    return;
  }
  if (m.kind === "method" && typeof m.name === "string") {
    overloads.add(
      out,
      entry(
        text,
        lines,
        m.name,
        statics +
          signatureOf(text, "", m.typeParams, m.params, m.returnType, undefined)
            .label,
        METHOD,
        m,
      ),
      m.body !== undefined,
    );
    return;
  }
  overloads.close();
  if (m.kind === "field" && typeof m.name === "string") {
    out.push(
      entry(
        text,
        lines,
        m.name,
        statics +
          (m.type === undefined
            ? ""
            : text.slice(m.type!.start as i64, m.type!.end as i64)),
        FIELD,
        m,
      ),
    );
  } else if (
    (m.kind === "get" || m.kind === "set") &&
    typeof m.name === "string"
  ) {
    out.push(entry(text, lines, m.name, statics + m.kind, PROPERTY, m));
  }
}

// An entry spanning the declaration `at`, with its name selected where it is first written in it.
function entry(
  text: string,
  lines: Mut<Lines>,
  name: string,
  detail: string,
  kind: i64,
  at: Ref<Span>,
): Outlined {
  const named = nameStart(text, name, at.start, at.end);
  const range = {
    start: position(lines, "", text, at.start),
    end: position(lines, "", text, at.end),
  };
  const selectionRange = {
    start: position(lines, "", text, named),
    end: position(lines, "", text, Math.min(named + name.length, at.end)),
  };
  return { name, detail, kind, range, selectionRange };
}

// Where `name` is first written as a whole word in `text` between `from` and `to`, or `from`.
function nameStart(text: string, name: string, from: usize, to: usize): usize {
  let at = text.indexOf(name, from as i64);
  while (at >= 0 && (at as usize) + name.length <= to) {
    if (
      !/[\w$#]/.test(text.charAt(at - 1)) &&
      !/[\w$]/.test(text.charAt(at + (name.length as i64)))
    )
      return at as usize;
    at = text.indexOf(name, at + 1);
  }
  return from;
}

// A run of overload signatures, which have no body, and the implementation after them, folded
// into the entry of the first: its range grown over each, its detail the first's signature and
// how many more signatures there are.
class Overloads {
  open: boolean;
  signatures: usize;
  first: string;

  constructor() {
    this.open = false;
    this.signatures = 0;
    this.first = "";
  }

  // Adds `made` to `entries`, or folds it into the last of them.
  add(
    this: Mut<this>,
    entries: Mut<Outlined[]>,
    made: Outlined,
    bodied: boolean,
  ): void {
    const n = entries.length;
    if (
      this.open &&
      n > 0 &&
      entries[n - 1]!.name === made.name &&
      entries[n - 1]!.kind === made.kind
    ) {
      entries[n - 1]!.range.end = made.range.end;
      if (!bodied) {
        this.signatures += 1;
        const more = this.signatures - 1;
        entries[n - 1]!.detail =
          `${this.first} (+${more} overload${more === 1 ? "" : "s"})`;
      }
      this.open = !bodied;
      return;
    }
    this.open = !bodied;
    this.signatures = 1;
    this.first = made.detail;
    entries.push(made);
  }

  // Ends a run, since a declaration of another kind came between.
  close(this: Mut<this>): void {
    this.open = false;
  }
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
// The programs the package at `root` builds, or each package of the workspace there: each one's
// `entry` and `lib`, those that exist. A manifest that doesn't load gives nothing; checking one of
// its files reports it.
function programsUnder(root: string): string[] {
  let dirs: string[] = [];
  try {
    const workspace = readWorkspace(join(root, MANIFEST));
    for (const m of workspace.members) dirs.push(m.dir);
  } catch (_e) {
    const found = findManifest(root);
    if (found !== undefined) dirs.push(dirname(found!));
  }
  let out: string[] = [];
  for (const dir of dirs) {
    try {
      const m = loadManifest(join(dir, MANIFEST));
      for (const f of [m.entry, m.lib]) {
        const path = resolve(m.dir, f);
        if (existsSync(path) && !out.includes(path)) out.push(path);
      }
    } catch (_e) {
      continue;
    }
  }
  return out;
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
  typeHierarchyProvider: true,
  implementationProvider: true,
  typeDefinitionProvider: true,
  documentHighlightProvider: true,
  documentLinkProvider: { resolveProvider: false },
  renameProvider: true,
  completionProvider: { triggerCharacters: ["."] },
  documentFormattingProvider: true,
  documentRangeFormattingProvider: true,
  codeLensProvider: { resolveProvider: false },
  foldingRangeProvider: true,
  selectionRangeProvider: true,
  codeActionProvider: {
    codeActionKinds: [
      "quickfix",
      "refactor.extract",
      "refactor.inline",
      "refactor.rewrite",
    ],
    resolveProvider: true,
  },
  signatureHelpProvider: { triggerCharacters: ["(", ","] },
  documentSymbolProvider: true,
  workspaceSymbolProvider: true,
  workspace: {
    fileOperations: {
      willRename: willRenameCapability(),
    },
  },
  semanticTokensProvider: {
    legend: {
      tokenTypes: ["variable", "parameter"],
      tokenModifiers: ["declaration", "readonly", "mutable", "mutableBorrow"],
    },
    full: true,
  },
};

const EXTRACT = "Extract function";
const EXTRACT_KIND = "refactor.extract.function";
const EXTRACT_VAR = "Extract variable";
const EXTRACT_VAR_KIND = "refactor.extract.constant";
const INLINE_VAR = "Inline variable";
const INLINE_VAR_KIND = "refactor.inline";
const PORT_FUNCTION = "Port this function to Fish";
const PORT_KIND = "refactor.rewrite";
const QUICKFIX = "quickfix";
// The client's command opening a code's whole explanation, which it reads with `fish/explain`.
const EXPLAIN = "fsh.explain";

// What a document's last clean check read: its own text and every file's, by path, so a pass over
// the open documents leaves one alone while they read the same, whether or not its check is held.
type Settled = { text: string; contents: Map<string, string | undefined> };

// The diagnostics a document's last check published, and the text it checked.
type Published = { text: string; diagnostics: Diagnostic[] };

// A document checked cleanly: which one, the text it was checked with, the check itself, which the
// next check of the same document starts from, and the index hover, definition and references read
// from it, made when one first asks, in an array since it is made after the check is held.
export type Held = { uri: string; text: string; kept: Kept; index: Index[] };

// A document whose check failed: the text checked, and the moves its use-after-move errors name.
type Broken = { text: string; moves: Hint[] };

// A program of the workspace's packages: its entry, its last clean check, the files its last check
// read as they read then, and what that check found, by file URI.
type Program = {
  entry: string;
  kept?: Kept;
  read?: Map<string, string | undefined>;
  files: Map<string, Diagnostic[]>;
};

// How many documents' checks are held, the least recently checked dropped first, so editing across
// a few open files keeps each one's check incremental while memory stays bounded.
const HELD: usize = 4;

// The server's state: the open documents' text, by URI, and the last clean checks of the most
// recently checked of them. A change is checked once the input that has arrived is read, so a
// burst of edits read together is checked once, and that check starts from the one before it.
type TsHintsCache = {
  text: string;
  version: i64;
  analysis: TsAnalysis;
};

export class Server {
  shutdown: boolean;
  documents: Map<string, string>;
  held: Held[];
  settled: Map<string, Settled>;
  broken: Map<string, Broken>;
  completed: Completed[];
  // The exports name completion offers to import, kept between requests.
  importable: Importable;
  // The diagnostics last published for each open document, with the text they were found in.
  published: Map<string, Published>;
  changed: boolean;
  // Whether inlay hints and code lenses are answered, and whether the client can be asked to ask
  // for them again when either is turned on or off.
  inlayHints: boolean;
  borrowHints: BorrowHintsMode;
  codeLens: boolean;
  refreshHints: boolean;
  refreshLenses: boolean;
  refreshes: i64;
  // The folders of the workspace, whose `.fsh` files `workspace/symbol` searches.
  roots: string[];
  // The programs of the packages in those folders, checked whole so closed files get diagnostics,
  // and the diagnostics last published from them, as JSON by the URI of a file no document has open.
  programs: Program[];
  fromPrograms: Map<string, string>;
  // Whether the client resolves a code action's edit once it is picked.
  resolvesEdits: boolean;
  // Which errors outlive edit after edit, recorded on this machine only.
  stuck: Stuck;
  // Session-scoped ownership tutor tracking repeated ownership diagnostics.
  tutor: OwnershipTutor;
  // Optional notification recorder used by in-process tests; defaults to stdout JSON-RPC.
  notifications?: { method: string; params: string }[];
  // Cached ownership analysis for open `.ts` files, keyed by URI and validated by `(text, version)`.
  tsHints: Map<string, TsHintsCache>;
  tsVersions: Map<string, i64>;
  tsAnalysisRuns: usize;

  constructor() {
    this.roots = [];
    this.programs = [];
    this.fromPrograms = new Map<string, string>();
    this.shutdown = false;
    this.documents = new Map<string, string>();
    this.held = [];
    this.settled = new Map<string, Settled>();
    this.broken = new Map<string, Broken>();
    this.completed = [];
    this.importable = new Importable();
    this.published = new Map<string, Published>();
    this.changed = false;
    this.inlayHints = true;
    this.borrowHints = "all";
    this.codeLens = true;
    this.refreshHints = false;
    this.refreshLenses = false;
    this.refreshes = 0;
    this.resolvesEdits = false;
    this.stuck = new Stuck(stuckFile());
    this.tutor = new OwnershipTutor();
    this.notifications = undefined;
    this.tsHints = new Map<string, TsHintsCache>();
    this.tsVersions = new Map<string, i64>();
    this.tsAnalysisRuns = 0;
  }

  emit(this: Mut<this>, method: string, params: string) {
    if (this.notifications !== undefined)
      this.notifications!.push({ method, params });
    else notify(method, params);
  }

  // Applies what the client turned on or off, asking it to fetch hints and lenses again when they
  // changed and it said it can.
  configure(this: Mut<this>, options: Ref<Options>) {
    const hints = options.inlayHints ?? this.inlayHints;
    const borrows = borrowHintsMode(options.borrowHints) ?? this.borrowHints;
    const lenses = options.codeLens ?? this.codeLens;
    const path = options.logPath;
    if (path !== undefined) {
      const refused = logTo(path!);
      if (refused !== undefined) failed(refused!);
    }
    if (
      (hints !== this.inlayHints || borrows !== this.borrowHints) &&
      this.refreshHints
    )
      this.refresh("workspace/inlayHint/refresh");
    if (lenses !== this.codeLens && this.refreshLenses)
      this.refresh("workspace/codeLens/refresh");
    this.inlayHints = hints;
    this.borrowHints = borrows;
    this.codeLens = lenses;
    const tutor: Ref<TutorOptions | undefined> = options.ownershipTutor;
    if (tutor !== undefined) this.tutor.configure(tutor!);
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

  // The moves the failed check of the document at `uri` named within `range`, while it reads as
  // it did then.
  brokenMoves(uri: string, range: Ref<Range>): Hint[] {
    const b = this.broken.get(uri);
    const written = this.documents.get(uri);
    let out: Hint[] = [];
    if (b === undefined || written === undefined || b!.text !== written!)
      return out;
    for (const m of b!.moves)
      if (before(range.start, m.position) && before(m.position, range.end))
        out.push({ ...m });
    return out;
  }

  // Each open file's unsaved text, by path.
  /** @throws {TypeError} */
  openFiles(): Map<string, string> {
    let open = new Map<string, string>();
    for (const [u, t] of this.documents)
      if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t.clone());
    return open;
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
      if (isManifest(uri)) {
        notify(
          "textDocument/publishDiagnostics",
          JSON.stringify({
            uri,
            diagnostics: manifestDiagnostics(fileURLToPath(uri), now),
          }),
        );
        return;
      }
      if (isPorted(uri)) {
        const path = fileURLToPath(uri);
        let diags = migrationDiagnostics(path, now);
        if (!uri.endsWith(".d.ts") && !uri.endsWith(".d.mts")) {
          const analysis = settling
            ? this.tsAnalysisFor(uri, false)
            : this.cachedTsAnalysis(uri);
          if (analysis !== undefined) {
            for (const r of tsRefusalDiagnostics(analysis!))
              diags.push({
                range: r.range.clone(),
                severity: r.severity,
                code: r.code,
                source: r.source,
                message: r.message,
              });
          }
        }
        this.emit(
          "textDocument/publishDiagnostics",
          JSON.stringify({ uri, diagnostics: diags }),
        );
        return;
      }
      // An open file's unsaved text, and any other's on disk.
      const open = this.openFiles();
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
      this.noteTutor(uri, now, found.diagnostics);
      notify(
        "textDocument/publishDiagnostics",
        JSON.stringify({ uri, diagnostics: found.diagnostics.clone() }),
      );
      this.published.set(uri, { text: now, diagnostics: found.diagnostics });
      this.broken.delete(uri);
      if (found.kept === undefined)
        this.broken.set(uri, { text: now, moves: found.moves });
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

  // Records ownership diagnostics seen for `uri` at `text` and attaches the tutor note and inline
  // borrow diagram to each diagnostic whose code has reached the configured threshold.
  noteTutor(
    this: Mut<this>,
    uri: string,
    text: string,
    diagnostics: Mut<Diagnostic[]>,
  ) {
    let codes: string[] = [];
    for (const d of diagnostics) if (d.severity === 1) codes.push(d.code);
    this.tutor.record(uri, text, codes);
    if (!this.tutor.enabled) return;
    for (let i: usize = 0; i < diagnostics.length; i++) {
      if (diagnostics[i]!.severity !== 1) continue;
      const offer = this.tutor.offer(uri, text, tutorInputOf(diagnostics[i]!));
      if (offer === undefined) continue;
      let rel: Related[] = [];
      if (diagnostics[i]!.relatedInformation !== undefined)
        for (const r of diagnostics[i]!.relatedInformation!)
          rel.push({ location: r.location.clone(), message: r.message });
      rel.push({
        location: { uri, range: diagnostics[i]!.range.clone() },
        message: formatTutorNote(offer!),
      });
      diagnostics[i]!.relatedInformation = rel;
    }
  }

  // Checks every open document, since any may import the one that changed.
  settle(this: Mut<this>) {
    if (!this.changed) return;
    this.changed = false;
    const uris = [...this.documents.keys()];
    for (const uri of uris) this.check(uri, true);
    this.checkPrograms();
  }

  // Checks each program of the workspace's packages that a file it read changed in, and publishes
  // what they found in the files no document has open, when it differs from what was published.
  checkPrograms(this: Mut<this>) {
    let open = new Map<string, string>();
    // The open documents by the URI a check names their files with, which may spell it otherwise.
    let shownAs = new Set<string>();
    for (const [u, t] of this.documents) {
      const path = pathOf(u);
      if (path === undefined) continue;
      open.set(resolve(path!), t);
      shownAs.add(pathToFileURL(resolve(path!)).href);
    }
    let merged = new Map<string, Diagnostic[]>();
    let rest: Program[] = [];
    while (this.programs.length > 0) {
      let p = this.programs.shift()!;
      let stale: boolean;
      try {
        stale = p.read === undefined || !unchanged(p.read!, open);
      } catch (_e) {
        stale = true;
      }
      if (stale) {
        try {
          const found = packageDiagnostics(
            cachedSession(),
            p.entry,
            open.clone(),
            p.kept,
          );
          p = {
            entry: p.entry,
            kept: found.kept,
            read: found.read,
            files: found.files,
          };
        } catch (e) {
          failed(
            `fishc couldn't check ${p.entry}: ${(e as { message: string }).message}`,
          );
          p = { entry: p.entry, files: new Map<string, Diagnostic[]>() };
        }
      }
      // A file two programs read shows the problems either found, not both.
      for (const [uri, ds] of p.files)
        if (
          !merged.has(uri) ||
          (merged.get(uri)!.length === 0 && ds.length > 0)
        )
          merged.set(uri, ds.clone());
      rest.push(p);
    }
    this.programs = rest;
    for (const uri of [...this.fromPrograms.keys()])
      if (!merged.has(uri) || shownAs.has(uri)) {
        if (!shownAs.has(uri))
          notify(
            "textDocument/publishDiagnostics",
            `{"uri":${JSON.stringify(uri)},"diagnostics":[]}`,
          );
        this.fromPrograms.delete(uri);
      }
    for (const [uri, ds] of merged) {
      if (shownAs.has(uri)) continue;
      const json = JSON.stringify(ds);
      if (this.fromPrograms.get(uri) === json) continue;
      notify(
        "textDocument/publishDiagnostics",
        `{"uri":${JSON.stringify(uri)},"diagnostics":${json}}`,
      );
      this.fromPrograms.set(uri, json);
    }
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
          borrowHints: fsh!.inlayHints?.borrows,
          codeLens: fsh!.codeLens?.enabled,
          ownershipTutor:
            fsh!.ownershipTutor !== undefined
              ? {
                  enabled: fsh!.ownershipTutor!.enabled,
                  threshold: fsh!.ownershipTutor!.threshold,
                }
              : undefined,
          logPath: fsh!.lsp?.logPath,
        });
    } else if (method === "textDocument/didOpen") {
      this.documents.set(uri, params.textDocument?.text ?? "");
      if (isPorted(uri)) {
        this.tsVersions.set(uri, params.textDocument?.version ?? 0);
        this.tsHints.delete(uri);
      }
      this.changed = true;
    } else if (method === "textDocument/didChange") {
      const changes: Ref<{ text: string }[] | undefined> =
        params.contentChanges;
      if (changes === undefined || changes.length === 0)
        throw new Error("a change gave no contentChanges");
      this.documents.set(uri, changes[changes.length - 1]!.text);
      if (isPorted(uri)) {
        const nextVer =
          params.textDocument?.version ?? (this.tsVersions.get(uri) ?? 0) + 1;
        this.tsVersions.set(uri, nextVer);
        this.tsHints.delete(uri);
      }
      this.changed = true;
    } else if (method === "textDocument/didSave") this.changed = true;
    else if (method === "textDocument/didClose") {
      this.documents.delete(uri);
      this.tsHints.delete(uri);
      this.tsVersions.delete(uri);
      const _dropped = this.taken(uri);
      this.settled.delete(uri);
      this.stuck.closed(uri);
      this.tutor.closed(uri);
      this.broken.delete(uri);
      this.published.delete(uri);
      const none: Diagnostic[] = [];
      this.emit(
        "textDocument/publishDiagnostics",
        JSON.stringify({ uri, diagnostics: none }),
      );
      // Its importers now read it from disk.
      this.changed = true;
    }
  }

  // Returns the cached TypeScript ownership analysis for `uri` if it matches the current
  // buffer text and version, without running any analysis.
  cachedTsAnalysis(uri: string): TsAnalysis | undefined {
    const text = this.documents.get(uri);
    if (text === undefined) return undefined;
    const version = this.tsVersions.get(uri) ?? 0;
    const cached = this.tsHints.get(uri);
    if (
      cached !== undefined &&
      cached!.text === text! &&
      cached!.version === version
    )
      return cached!.analysis.clone();
    return undefined;
  }

  // Lazily computes and caches TypeScript ownership hints for `uri` on demand or while idle.
  // When `publish` is true and a fresh analysis ran, publishes the combined `.ts` diagnostics
  // (migration hints plus Fish checker refusals).
  tsAnalysisFor(
    this: Mut<this>,
    uri: string,
    publish: boolean = true,
  ): TsAnalysis | undefined {
    if (!isPorted(uri) || uri.endsWith(".d.ts") || uri.endsWith(".d.mts"))
      return undefined;
    const text = this.documents.get(uri);
    if (text === undefined) return undefined;
    const version = this.tsVersions.get(uri) ?? 0;
    const cached = this.tsHints.get(uri);
    if (
      cached !== undefined &&
      cached!.text === text! &&
      cached!.version === version
    )
      return cached!.analysis.clone();
    let path: string;
    try {
      path = fileURLToPath(uri);
    } catch (_e) {
      return undefined;
    }
    const analysis = analyzeTsOwnership(path, text!);
    this.tsAnalysisRuns += 1;
    this.tsHints.set(uri, { text: text!, version, analysis: analysis.clone() });
    if (publish) {
      let diags = migrationDiagnostics(path, text!);
      for (const r of tsRefusalDiagnostics(analysis))
        diags.push({
          range: r.range.clone(),
          severity: r.severity,
          code: r.code,
          source: r.source,
          message: r.message,
        });
      this.emit(
        "textDocument/publishDiagnostics",
        JSON.stringify({ uri, diagnostics: diags }),
      );
    }
    return analysis;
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

  // The diagnostics published for the document at `uri`, while it reads as it did then, that touch
  // `from` to `to` and whose code `fishc explain` knows, one per code.
  explainable(
    uri: string,
    from: Ref<Position>,
    to: Ref<Position>,
  ): Diagnostic[] {
    const p = this.published.get(uri);
    const written = this.documents.get(uri);
    let out: Diagnostic[] = [];
    if (p === undefined || written === undefined || p!.text !== written!)
      return out;
    for (const d of p!.diagnostics) {
      if (
        !before(d.range.start, to) ||
        !before(from, d.range.end) ||
        CODES[d.code] === undefined ||
        out.some((o) => o.code === d.code)
      )
        continue;
      out.push({ ...d });
    }
    return out;
  }

  // Hover at `at`: the explanation of each diagnostic there, then the type there when the document
  // checked cleanly. A failed check has no types, so its errors are explained alone.
  hovered(this: Mut<this>, uri: string, at: Ref<Position>): string {
    let typed: { value: string; range: Range } | undefined = undefined;
    let sqlHandled = false;
    const docText = this.documents.get(uri);
    if (docText !== undefined && uri.startsWith("file:")) {
      try {
        let open = new Map<string, string>();
        for (const [u, t] of this.documents)
          if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
        const path = resolve(fileURLToPath(uri));
        const sql = sqlHoverForDocument(
          path,
          docText!,
          offsetOf(docText!, at),
          open,
        );
        if (sql.handled) {
          sqlHandled = true;
          typed = sql.hover;
        }
      } catch (_e) {
        typed = undefined;
      }
    }
    if (!sqlHandled && this.current(uri)) {
      const held: Ref<Held> = this.held[this.indexed(uri)]!;
      const index: Ref<Index> = held.index[0]!;
      try {
        typed = hover(
          held.kept.checked,
          index,
          fileURLToPath(uri),
          held.text,
          offsetOf(held.text, at),
        );
      } catch (e) {
        typed = undefined;
      }
    }
    const notes = this.explainable(uri, at, at);
    if (notes.length === 0)
      return typed === undefined
        ? "null"
        : JSON.stringify({
            contents: { kind: "markdown", value: typed!.value },
            range: typed!.range,
          });
    let parts = notes.map((d) => explainShort(d.code)!);
    const docTextNow = this.documents.get(uri);
    if (this.tutor.enabled && docTextNow !== undefined) {
      for (const d of notes) {
        const offer = this.tutor.offer(uri, docTextNow!, tutorInputOf(d));
        if (offer !== undefined) parts.push(formatTutorHover(offer!));
      }
    }
    if (typed !== undefined) parts.push(typed!.value);
    const range = typed === undefined ? notes[0]!.range.clone() : typed!.range;
    return JSON.stringify({
      contents: { kind: "markdown", value: parts.join("\n\n---\n\n") },
      range,
    });
  }

  // Hover, definition, type definition, references and implementations, at the request's position in the held check's document.
  navigate(this: Mut<this>, method: string, params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const at: Ref<Position | undefined> = params.position;
    if (at !== undefined && method === "textDocument/hover")
      return this.hovered(uri, at!);
    if (at === undefined || !this.current(uri))
      return method === "textDocument/references" ||
        method === "textDocument/implementation"
        ? "[]"
        : "null";
    const held: Ref<Held> = this.held[this.indexed(uri)]!;
    const index: Ref<Index> = held.index[0]!;
    let path: string;
    try {
      path = fileURLToPath(uri);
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

  // The type hierarchy: an item's supertypes and subtypes are read from the check of the document
  // it was prepared in.
  typeHierarchy(this: Mut<this>, method: string, params: Ref<Params>): string {
    const prepare = method === "textDocument/prepareTypeHierarchy";
    const uri = prepare
      ? (params.textDocument?.uri ?? "")
      : (params.item?.data?.uri ?? "");
    const at: Ref<Position | undefined> = params.position;
    if ((prepare && at === undefined) || !this.current(uri))
      return prepare ? "null" : "[]";
    const held: Ref<Held> = this.held[this.indexed(uri)]!;
    try {
      const offset = prepare ? offsetOf(held.text, at!) : 0;
      return typeHierarchy(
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

  // Rename, at the request's position in the held check's document.
  renaming(this: Mut<this>, params: Ref<Params>): Reply {
    const uri = params.textDocument?.uri ?? "";
    const at: Ref<Position | undefined> = params.position;
    const to = params.newName;
    if (at === undefined || to === undefined)
      return {
        code: -32602,
        message: "a rename needs a position and a new name",
      };
    if (!this.current(uri))
      return {
        code: -32602,
        message:
          "the document doesn't check cleanly yet, so its names can't be renamed",
      };
    const held: Ref<Held> = this.held[this.heldAt(uri) as usize]!;
    try {
      const open = this.openFiles();
      let checks: Checks[] = [
        { entry: resolve(fileURLToPath(uri)), kept: held.kept },
      ];
      for (const h of this.held)
        if (h.uri !== uri && unchanged(h.kept.contents, open))
          checks.push({ entry: resolve(fileURLToPath(h.uri)), kept: h.kept });
      for (const p of this.programs)
        if (p.kept !== undefined && unchanged(p.kept!.contents, open))
          checks.push({ entry: p.entry.clone(), kept: p.kept! });
      const done = renamed(
        checks,
        offsetOf(held.text, at!),
        to!,
        open,
        this.roots,
      );
      if ("refused" in done) return { code: -32602, message: done.refused };
      return { result: done.edit };
    } catch (e) {
      return {
        code: -32603,
        message: `fishc couldn't rename in '${uri}': ${(e as { message: string }).message}`,
      };
    }
  }

  // Completion, signature help, formatting, range formatting, code lenses, the outline, folding and
  // selection ranges, which read the document's text as it is now.
  edited(this: Mut<this>, method: string, params: Ref<Params>): string {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:")) return "null";
    try {
      const path = resolve(fileURLToPath(uri));
      if (method === "textDocument/formatting")
        return formatting(text!, formatWidth(path));
      if (method === "textDocument/rangeFormatting") {
        const range: Ref<Range | undefined> = params.range;
        if (range === undefined) return "null";
        // A selection ending at the start of a line leaves that line out.
        const end =
          range.end.character === 0 && range.end.line > range.start.line
            ? range.end.line - 1
            : range.end.line;
        return formatting(text!, formatWidth(path), [
          (range.start.line + 1) as i64,
          (end + 1) as i64,
        ]);
      }
      if (method === "textDocument/codeLens")
        return this.codeLens ? lenses(path, text!) : "[]";
      if (method === "textDocument/foldingRange") return foldingRanges(text!);
      const positions: Ref<Position[] | undefined> = params.positions;
      if (method === "textDocument/selectionRange")
        return positions === undefined
          ? "null"
          : selectionRanges(text!, positions!);
      if (method === "textDocument/documentSymbol") return outline(text!);
      const at: Ref<Position | undefined> = params.position;
      if (at === undefined) return "null";
      let open = new Map<string, string>();
      for (const [u, t] of this.documents)
        if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      if (method === "textDocument/signatureHelp")
        return signatureHelp(
          path,
          text!,
          offsetOf(text!, at!),
          open,
          this.completed,
        );
      const sql = sqlCompletionsForDocument(
        path,
        text!,
        offsetOf(text!, at!),
        open,
      );
      if (sql.handled)
        return JSON.stringify({ isIncomplete: false, items: sql.items });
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

  // The code actions for the request's range: quick fixes, "Explain" for each diagnostic there,
  // ownership tutor offers for repeated ownership errors, quick fixes for an unhandled error, then
  // "Extract function".
  actions(this: Mut<this>, params: Ref<Params>): Reply {
    const all = [
      ...this.quickFixes(params),
      ...this.explanations(params),
      ...this.tutorActions(params),
      ...this.throwActions(params),
      ...this.extraction(params),
      ...this.varActions(params),
    ];
    return { result: "[" + all.join(",") + "]" };
  }

  // Ownership tutor code actions for repeated ownership diagnostics in the request's range.
  tutorActions(params: Ref<Params>): string[] {
    if (!this.tutor.enabled) return [];
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    const range: Ref<Range | undefined> = params.range;
    if (text === undefined || range === undefined || !uri.startsWith("file:"))
      return [];
    let out: string[] = [];
    for (const d of this.explainable(uri, range!.start, range!.end)) {
      const offer = this.tutor.offer(uri, text!, tutorInputOf(d));
      if (offer === undefined) continue;
      const title = `Practice ${offer!.title}: ${offer!.command}`;
      out.push(
        JSON.stringify({
          title,
          kind: "quickfix",
          diagnostics: [d.clone()],
          command: {
            title,
            command: LEARN_COMMAND,
            arguments: [offer!.exercise, offer!.code],
          },
          data: { tutor: offer! },
        }),
      );
    }
    return out;
  }

  // `fish/ownershipTutor` and `fish/borrowDiagram`: returns the active tutor offer and inline
  // borrow diagram for an open document when an ownership diagnostic has reached the threshold.
  tutorReport(this: Mut<this>, params: Ref<Params>): Reply {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    if (text === undefined || !uri.startsWith("file:"))
      return { code: -32602, message: `'${uri}' isn't an open document` };
    const now = text!;
    if (this.published.get(uri)?.text !== now) this.check(uri, false);
    if (!this.tutor.enabled) return { result: "null" };
    const last = this.published.get(uri);
    if (last === undefined || last!.text !== now) return { result: "null" };
    const at: Ref<Position | undefined> = params.position;
    const wantCode = params.code;
    for (const d of last!.diagnostics) {
      if (d.severity !== 1) continue;
      if (wantCode !== undefined && d.code !== wantCode!) continue;
      if (
        at !== undefined &&
        (!before(d.range.start, at!) || !before(at!, d.range.end))
      )
        continue;
      const offer = this.tutor.offer(uri, now, tutorInputOf(d));
      if (offer !== undefined) return { result: JSON.stringify(offer!) };
    }
    return { result: "null" };
  }

  // The quick fixes of the diagnostics published for the document at `uri` that touch the request's
  // range, checking the document first when it changed since they were, each as JSON.
  quickFixes(this: Mut<this>, params: Ref<Params>): string[] {
    const uri = params.textDocument?.uri ?? "";
    const range: Ref<Range | undefined> = params.range;
    const text = this.documents.get(uri);
    if (range === undefined || text === undefined) return [];
    const now = text!;
    if (this.published.get(uri)?.text !== now) this.check(uri, false);
    const last = this.published.get(uri);
    if (last === undefined || last!.text !== now) return [];
    let out: string[] = [];
    for (const d of last!.diagnostics) {
      if (
        d.data === undefined ||
        !before(range.start, d.range.end) ||
        !before(d.range.start, range.end)
      )
        continue;
      for (const fix of d.data!) {
        const pref = fix.preferred ? `,"isPreferred":true` : "";
        out.push(
          `{"title":${JSON.stringify(fix.title)},"kind":"quickfix"${pref},"diagnostics":[${JSON.stringify(d)}],"edit":{"changes":{${JSON.stringify(uri)}:${JSON.stringify(fix.edits)}}}}`,
        );
      }
    }
    return out;
  }

  // Searches the folder `uri` names for symbols, when it names one on disk.
  root(this: Mut<this>, uri: string): void {
    const path = pathOf(uri);
    if (path !== undefined) this.roots.push(path!);
  }

  // The workspace's declarations matching `query`: its folders' files as disk holds them, with the
  // open documents, wherever they are, as they read now.
  symbols(this: Ref<this>, query: string): string {
    let found: string[] = [];
    for (const root of this.roots) fshFilesUnder(root, found);
    let files = new Map<string, string>();
    for (const path of found) {
      const text = textOf(path);
      if (text !== undefined) files.set(resolve(path), text!);
    }
    for (const [u, t] of this.documents) {
      const path = pathOf(u);
      if (path !== undefined && path!.endsWith(".fsh"))
        files.set(resolve(path!), t.clone());
    }
    return workspaceSymbols(files, query);
  }

  // `workspace/willRenameFiles`: rewrites every relative import, re-export, require and
  // `fish.toml` reference affected by renaming or moving `.fsh` files or directories.
  willRename(this: Ref<this>, params: Ref<Params>): string {
    const files: Ref<FileRename[] | undefined> = params.files;
    if (files === undefined || files!.length === 0) return "null";
    let open = new Map<string, string>();
    for (const [u, t] of this.documents) {
      const p = pathOf(u);
      if (p !== undefined) open.set(resolve(p!), t.clone());
    }
    return willRenameWorkspaceEdit(files!, open, this.roots);
  }

  // "Explain" for each diagnostic in the request's range whose code `fishc explain` knows, opening
  // its whole explanation.
  explanations(params: Ref<Params>): string[] {
    const uri = params.textDocument?.uri ?? "";
    const range: Ref<Range | undefined> = params.range;
    if (
      this.documents.get(uri) === undefined ||
      range === undefined ||
      !uri.startsWith("file:")
    )
      return [];
    let out: string[] = [];
    for (const d of this.explainable(uri, range!.start, range!.end)) {
      const title = `Explain ${d.code}: ${CODES[d.code]!.title}`;
      out.push(
        JSON.stringify({
          title,
          kind: "quickfix",
          diagnostics: [d.clone()],
          command: { title, command: EXPLAIN, arguments: [d.code] },
        }),
      );
    }
    return out;
  }

  // "Extract function" for a selection of statements. Making its edit checks the program twice, so
  // a client that resolves actions is given the action alone, and the edit once it is picked.
  extraction(params: Ref<Params>): string[] {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    const range: Ref<Range | undefined> = params.range;
    if (text === undefined || range === undefined || !uri.startsWith("file:"))
      return [];
    const start = offsetOf(text!, range!.start);
    const end = offsetOf(text!, range!.end);
    if (end <= start || !extractable(text!, start, end)) return [];
    if (this.resolvesEdits)
      return [
        JSON.stringify({
          title: EXTRACT,
          kind: EXTRACT_KIND,
          data: { uri, range: range!.clone() },
        }),
      ];
    const made = this.extracted(uri, start, end);
    if ("reason" in made)
      return [
        JSON.stringify({
          title: EXTRACT,
          kind: EXTRACT_KIND,
          disabled: { reason: made.reason },
        }),
      ];
    return [
      `{"title":${JSON.stringify(EXTRACT)},"kind":${JSON.stringify(EXTRACT_KIND)},"edit":${made.edit}}`,
    ];
  }

  // "Extract variable" and "Inline variable": each edit is checked against the compiler before the
  // action is offered, so refused or ill-typed edits are never shown.
  varActions(params: Ref<Params>): string[] {
    let out: string[] = [];
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    const range: Ref<Range | undefined> = params.range;
    if (text === undefined || range === undefined || !uri.startsWith("file:"))
      return out;
    const start = offsetOf(text!, range!.start);
    const end = offsetOf(text!, range!.end);
    const canExtract = end > start && extractableVar(text!, start, end);
    const canInline = inlineableVar(text!, start, end);
    if (!canExtract && !canInline) return out;
    try {
      const path = resolve(fileURLToPath(uri));
      let open = new Map<string, string>();
      for (const [u, t] of this.documents)
        if (u.startsWith("file:")) open.set(resolve(fileURLToPath(u)), t);
      let lines = new Lines();
      if (canExtract) {
        const made = extractVariable(path, text!, open, start, end);
        if (typeof made !== "string") {
          const edits = [
            {
              range: {
                start: position(lines, path, text!, made.insertAt),
                end: position(lines, path, text!, made.insertAt),
              },
              newText: made.declaration,
            },
            {
              range: {
                start: position(lines, path, text!, made.start),
                end: position(lines, path, text!, made.end),
              },
              newText: made.replacement,
            },
          ];
          const edit = `{"changes":{${JSON.stringify(uri)}:${JSON.stringify(edits)}}}`;
          out.push(
            `{"title":${JSON.stringify(EXTRACT_VAR)},"kind":${JSON.stringify(EXTRACT_VAR_KIND)},"edit":${edit}}`,
          );
        }
      }
      if (canInline) {
        const made = inlineVariable(path, text!, open, start, end);
        if (typeof made !== "string") {
          let edits: { range: Range; newText: string }[] = [];
          for (const d of made.edits)
            edits.push({
              range: {
                start: position(lines, path, text!, d.start),
                end: position(lines, path, text!, d.end),
              },
              newText: d.text,
            });
          const edit = `{"changes":{${JSON.stringify(uri)}:${JSON.stringify(edits)}}}`;
          out.push(
            `{"title":${JSON.stringify(INLINE_VAR)},"kind":${JSON.stringify(INLINE_VAR_KIND)},"edit":${edit}}`,
          );
        }
      }
    } catch (e) {
      return out;
    }
    return out;
  }

  // The quick fixes for a call whose error nothing handles, each as JSON with its edit, sought only
  // where the client says an E0602 error is, since each is tried against the checker.
  throwActions(params: Ref<Params>): string[] {
    let out: string[] = [];
    const uri = params.textDocument?.uri ?? "";
    const written = this.documents.get(uri);
    const range: Ref<Range | undefined> = params.range;
    const listed: Ref<{ code?: string }[] | undefined> =
      params.context?.diagnostics;
    if (
      written === undefined ||
      range === undefined ||
      !uri.startsWith("file:") ||
      listed === undefined ||
      !listed!.some((d) => d.code === "E0602")
    )
      return out;
    const text = written!;
    const start = offsetOf(text, range!.start);
    const end = offsetOf(text, range!.end);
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

  // "Port this function to Fish" for a TypeScript function, writing its Fish version into the
  // sibling `.fsh` file and publishing the checker's remaining diagnostics for that file.
  portActions(this: Mut<this>, params: Ref<Params>): Reply {
    const uri = params.textDocument?.uri ?? "";
    const text = this.documents.get(uri);
    const range: Ref<Range | undefined> = params.range;
    if (text === undefined || range === undefined || !uri.startsWith("file:"))
      return { result: "[]" };
    const start = offsetOf(text!, range!.start);
    const end = offsetOf(text!, range!.end);
    if (!hasPortableFunction(text!, start, end)) return { result: "[]" };
    if (this.resolvesEdits)
      return {
        result:
          "[" +
          JSON.stringify({
            title: PORT_FUNCTION,
            kind: PORT_KIND,
            data: { action: "port", uri, range: range!.clone() },
          }) +
          "]",
      };
    const made = this.buildPortAction(uri, start, end);
    if ("reason" in made)
      return {
        result:
          "[" +
          JSON.stringify({
            title: PORT_FUNCTION,
            kind: PORT_KIND,
            disabled: { reason: made.reason },
          }) +
          "]",
      };
    return { result: "[" + made.action + "]" };
  }

  // Ports the TypeScript function covering `[start, end]` in `uri` into its sibling `.fsh` file,
  // returning the `CodeAction` JSON with its `WorkspaceEdit`, and publishes the checker's
  // remaining diagnostics for the sibling `.fsh` URI.
  buildPortAction(
    this: Mut<this>,
    uri: string,
    start: usize,
    end: usize,
  ): { action: string } | { reason: string } {
    const text = this.documents.get(uri) ?? "";
    try {
      const tsPath = resolve(fileURLToPath(uri));
      const fshPath = siblingFshPath(tsPath);
      const fshUri = pathToFileURL(fshPath).href;
      const openFsh = this.documents.get(fshUri);
      const existing =
        openFsh !== undefined
          ? openFsh
          : existsSync(fshPath)
            ? textOf(fshPath)
            : undefined;
      const ported = portFunction(tsPath, text, start, end, existing);
      if (ported === undefined)
        return { reason: "place the cursor inside a function to port it" };
      const body = ported!.text.endsWith("\n")
        ? ported!.text
        : ported!.text + "\n";
      let resulting: string;
      let changes: string;
      if (existing === undefined) {
        resulting = body;
        const createOp = JSON.stringify({
          kind: "create",
          uri: fshUri,
          options: { ignoreIfExists: true },
        });
        const editOp = JSON.stringify({
          textDocument: { uri: fshUri, version: null },
          edits: [
            {
              range: {
                start: { line: 0, character: 0 },
                end: { line: 0, character: 0 },
              },
              newText: body,
            },
          ],
        });
        changes = `[${createOp},${editOp}]`;
      } else {
        const current = existing!;
        const sep =
          current === ""
            ? ""
            : current.endsWith("\n\n")
              ? ""
              : current.endsWith("\n")
                ? "\n"
                : "\n\n";
        const added = sep + body;
        resulting = current + added;
        let lines = new Lines();
        const at = position(lines, fshPath, current, current.length);
        const editOp = JSON.stringify({
          textDocument: { uri: fshUri, version: null },
          edits: [{ range: { start: at.clone(), end: at }, newText: added }],
        });
        changes = `[${editOp}]`;
      }
      let open = this.openFiles();
      open.set(fshPath, resulting);
      const found = diagnose(
        cachedSession(),
        fshPath,
        resulting,
        open,
        undefined,
      );
      this.emit(
        "textDocument/publishDiagnostics",
        JSON.stringify({
          uri: fshUri,
          diagnostics: found.diagnostics.clone(),
        }),
      );
      this.published.set(fshUri, {
        text: resulting,
        diagnostics: found.diagnostics,
      });
      return {
        action: `{"title":${JSON.stringify(PORT_FUNCTION)},"kind":${JSON.stringify(PORT_KIND)},"edit":{"documentChanges":${changes}}}`,
      };
    } catch (e) {
      return {
        reason: `fishc couldn't port the function: ${(e as { message: string }).message}`,
      };
    }
  }

  // `codeAction/resolve`: the picked action with its edit, or why it can't be made.
  resolved(this: Mut<this>, params: Ref<Params>): Reply {
    const data: Ref<
      { uri: string; range: Range; action?: string } | undefined
    > = params.data;
    if (data === undefined)
      return {
        code: -32602,
        message: "the code action has no data to resolve",
      };
    const text = this.documents.get(data!.uri);
    if (text === undefined)
      return { code: -32602, message: `'${data!.uri}' isn't an open document` };
    if (data!.action === "port") {
      const made = this.buildPortAction(
        data!.uri,
        offsetOf(text!, data!.range.start),
        offsetOf(text!, data!.range.end),
      );
      if ("reason" in made) return { code: -32803, message: made.reason };
      return { result: made.action };
    }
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
    const reqUri = params.textDocument?.uri ?? "";
    if (
      method === "textDocument/codeAction" &&
      isPorted(reqUri) &&
      !reqUri.endsWith(".d.ts") &&
      !reqUri.endsWith(".d.mts")
    )
      return this.portActions(params);
    if (
      method === "textDocument/inlayHint" &&
      isPorted(reqUri) &&
      !reqUri.endsWith(".d.ts") &&
      !reqUri.endsWith(".d.mts")
    ) {
      const range: Ref<Range | undefined> = params.range;
      if (!this.inlayHints || range === undefined) return { result: "[]" };
      const analysis = this.tsAnalysisFor(reqUri, true);
      if (analysis === undefined) return { result: "[]" };
      return {
        result: JSON.stringify(
          tsInlayHints(analysis!, range!, this.borrowHints),
        ),
      };
    }
    if (
      method === "textDocument/hover" &&
      isPorted(reqUri) &&
      !reqUri.endsWith(".d.ts") &&
      !reqUri.endsWith(".d.mts")
    ) {
      const at: Ref<Position | undefined> = params.position;
      if (at === undefined) return { result: "null" };
      const analysis = this.tsAnalysisFor(reqUri, true);
      if (analysis === undefined) return { result: "null" };
      const found = tsHoverAt(analysis!, at!);
      if (found === undefined) return { result: "null" };
      return {
        result: JSON.stringify({
          contents: { kind: "markdown", value: found!.value },
          range: found!.range,
        }),
      };
    }
    if (method === "textDocument/hover" && isManifest(reqUri)) {
      const at: Ref<Position | undefined> = params.position;
      const text = this.documents.get(reqUri);
      if (at === undefined || text === undefined) return { result: "null" };
      const found = manifestHover(text!, at!.line, at!.character);
      if (found === undefined) return { result: "null" };
      return {
        result: JSON.stringify({
          contents: { kind: "markdown", value: found!.value },
          range: found!.range,
        }),
      };
    }
    if (method === "textDocument/completion" && isManifest(reqUri)) {
      const at: Ref<Position | undefined> = params.position;
      const text = this.documents.get(reqUri);
      if (at === undefined || text === undefined) return { result: "[]" };
      return {
        result: JSON.stringify(
          manifestCompletions(text!, at!.line, at!.character),
        ),
      };
    }
    if (
      method.startsWith("textDocument/") &&
      (isManifest(reqUri) || isPorted(reqUri))
    )
      return {
        result:
          method === "textDocument/inlayHint" ||
          method === "textDocument/references" ||
          method === "textDocument/codeLens" ||
          method === "textDocument/foldingRange" ||
          method === "textDocument/codeAction"
            ? "[]"
            : "null",
      };
    if (method === "textDocument/inlayHint") {
      const uri = params.textDocument?.uri ?? "";
      const range: Ref<Range | undefined> = params.range;
      if (!this.inlayHints || range === undefined) return { result: "[]" };
      if (!this.current(uri))
        return { result: JSON.stringify(this.brokenMoves(uri, range)) };
      const h: Ref<Held> = this.held[this.heldAt(uri) as usize]!;
      let out = hints(h.kept.checked, h.kept.loaded, h.text, range);
      for (const m of moveHints(
        h.kept.checked,
        h.kept.loaded.sources,
        h.text,
        range,
      ))
        out.push({ ...m });
      for (const b of borrowHints(
        h.kept.checked,
        h.kept.loaded.sources,
        h.text,
        range,
        this.borrowHints,
      ))
        out.push({ ...b });
      for (const d of dropHints(
        h.kept.checked,
        h.kept.loaded.sources,
        h.text,
        range,
      ))
        out.push({ ...d });
      return { result: JSON.stringify(out) };
    }
    if (method === "textDocument/semanticTokens/full") {
      const uri = params.textDocument?.uri ?? "";
      if (!this.current(uri)) return { result: "null" };
      const h: Ref<Held> = this.held[this.heldAt(uri) as usize]!;
      return {
        result: JSON.stringify({
          data: semanticTokens(h.kept.checked, h.kept.loaded.sources, h.text),
        }),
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
      method === "textDocument/signatureHelp" ||
      method === "textDocument/formatting" ||
      method === "textDocument/rangeFormatting" ||
      method === "textDocument/codeLens" ||
      method === "textDocument/documentSymbol"
    )
      return { result: this.edited(method, params) };
    if (
      method === "textDocument/foldingRange" ||
      method === "textDocument/selectionRange"
    )
      return { result: this.edited(method, params) };
    if (method === "textDocument/rename") return this.renaming(params);
    if (
      method === "textDocument/prepareCallHierarchy" ||
      method === "callHierarchy/incomingCalls" ||
      method === "callHierarchy/outgoingCalls"
    )
      return { result: this.hierarchy(method, params) };
    if (
      method === "textDocument/prepareTypeHierarchy" ||
      method === "typeHierarchy/supertypes" ||
      method === "typeHierarchy/subtypes"
    )
      return { result: this.typeHierarchy(method, params) };
    if (method === "textDocument/documentHighlight")
      return { result: this.highlighted(params) };
    if (method === "textDocument/documentLink")
      return { result: this.linked(params) };
    if (method === "fish/explainBorrows") return this.explained(params);
    if (method === "fish/ownershipTutor" || method === "fish/borrowDiagram")
      return this.tutorReport(params);
    if (method === "fish/explain") {
      const code = params.code ?? "";
      const text = explain(code);
      if (text === undefined)
        return {
          code: -32602,
          message: `'${code}' isn't a code fishc explains; 'fishc explain' lists them`,
        };
      return { result: JSON.stringify({ text: text! }) };
    }
    if (method === "workspace/symbol")
      return { result: this.symbols(params.query ?? "") };
    if (method === "workspace/willRenameFiles")
      return { result: this.willRename(params) };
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
      const folders: Ref<{ uri: string }[] | null | undefined> =
        params.workspaceFolders;
      if (Array.isArray(folders)) for (const f of folders) this.root(f.uri);
      const root = params.rootUri;
      if (this.roots.length === 0 && root !== undefined && root !== null)
        this.root(root!);
      for (const r of this.roots)
        for (const entry of programsUnder(r))
          if (!this.programs.some((p) => p.entry === entry))
            this.programs.push({
              entry,
              files: new Map<string, Diagnostic[]>(),
            });
      this.changed = this.programs.length > 0;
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
    let message: Message | undefined;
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
// the traffic to `log` when it is given. Processes one editor client's requests sequentially.
@allow("blocking")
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
    if (chunk.length > MAX_PENDING_BYTES - pending.length) {
      failed("LSP message exceeds maximum size");
      break;
    }
    const framed = frames(Buffer.concat([pending, chunk]));
    pending = framed.rest;
    for (const body of framed.bodies) server.receive(body);
    server.settle();
    if (framed.oversized === true) {
      failed("LSP message exceeds maximum size");
      break;
    }
  }
  server.exit();
}

// Adapts a published diagnostic for the ownership tutor, omitting any prior tutor note so
// diagram generation uses only compiler-emitted related locations.
function tutorInputOf(d: Ref<Diagnostic>): TutorDiagInput {
  let related: TutorRelated[] = [];
  if (d.relatedInformation !== undefined) {
    for (const r of d.relatedInformation!) {
      if (r.message.startsWith("Ownership tutor (")) continue;
      related.push({
        location: {
          uri: r.location.uri,
          range: {
            start: {
              line: r.location.range.start.line,
              character: r.location.range.start.character,
            },
            end: {
              line: r.location.range.end.line,
              character: r.location.range.end.character,
            },
          },
        },
        message: r.message,
      });
    }
  }
  return {
    code: d.code,
    message: d.message,
    range: {
      start: { line: d.range.start.line, character: d.range.start.character },
      end: { line: d.range.end.line, character: d.range.end.character },
    },
    related,
  };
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
