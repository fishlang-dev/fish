// Embeddable C-ABI entrypoint for the self-hosted Fish compiler.
// Build with `fishc build --lib src/embed.fsh -o build/fishc` (or `--lib=shared`)
// to emit the library, its C header (`fishc.h`), pkg-config, and CMake files.
//
// All handles are opaque positive `i64` values with explicit create/free lifetimes.
// Handle IDs increase monotonically and are never reused, so invalid or already-freed
// handles are safely rejected without crashing.
//
// Strings returned as `MutPtr<u8>` are NUL-terminated UTF-8 buffers allocated on the
// C heap; callers must release non-null pointers with `fishc_string_free`.
import { readFileSync } from "std:fs";
import { resolve } from "std:path";
import { expanded, sourced } from "./analysis.fsh";
import { liftBenches } from "./benches.fsh";
import { check, type Checked } from "./check.fsh";
import { shownName } from "./classes.fsh";
import { newCompilation, newSession, type Session } from "./compilation.fsh";
import {
  CompileError,
  copyNames,
  Lines,
  NOTE,
  said,
  sourceOf,
  type Source,
} from "./diag.fsh";
import { liftFuzz } from "./fuzz.fsh";
import { sqlSchemaOf, stylesheetOf } from "./manifest.fsh";
import { load, type Loaded } from "./modules.fsh";
import { Index } from "./navigate.fsh";
import { parse, type Stmt } from "./parser.fsh";
import { format } from "./printer.fsh";
import { liftTests } from "./tests.fsh";
import { topologyFileOf } from "./topology.fsh";

declare function malloc(size: usize): MutPtr<u8>;
declare function free(ptr: MutPtr<u8>): void;

const SEVERITY_ERROR: i32 = 1;
const SEVERITY_WARNING: i32 = 2;
const SEVERITY_NOTE: i32 = 3;

type EmbedDiagnostic = {
  code: string;
  severity: i32;
  message: string;
  file: string;
  line: usize;
  column: usize;
  start: usize;
  end: usize;
};

type EmbedSymbol = {
  name: string;
  kind: string;
  line: usize;
  column: usize;
  start: usize;
  end: usize;
};

type EmbedTyped = {
  start: usize;
  end: usize;
  text: string;
};

type SessionEntry = {
  id: i64;
  session: Session;
  open: Map<string, string>;
  checks: usize;
};

type SessionTable = {
  next: i64;
  entries: SessionEntry[];
};

type ResultEntry = {
  ok: boolean;
  diagnostics: EmbedDiagnostic[];
  symbols: EmbedSymbol[];
  typed: EmbedTyped[];
};

type ResultTable = {
  next: i64;
  entries: Map<i64, ResultEntry>;
};

const SESSIONS = lazy(() =>
  new Lock<SessionTable>({
    next: 1,
    entries: [],
  }),
);

const RESULTS = lazy(() =>
  new Lock<ResultTable>({
    next: 1,
    entries: new Map<i64, ResultEntry>(),
  }),
);

const MAX_INPUT_BYTES: usize = 64 * 1024 * 1024;

// Reads `len` UTF-8 bytes from a C pointer into a Fish string.
// Returns undefined if `len` exceeds MAX_INPUT_BYTES or `ptr` is null with non-zero `len`.
function readUtf8(ptr: Ptr<u8>, len: usize): string | undefined {
  if (len === 0) return "";
  if (len > MAX_INPUT_BYTES || unsafe { ptr.isNull() }) return undefined;
  let buf = Buffer.alloc(len as i64);
  for (let i: usize = 0; i < len; i++) {
    buf[i] = unsafe { ptr.offset(i as i64).read() };
  }
  return new TextDecoder().decode(buf);
}

// Allocates a NUL-terminated UTF-8 C string on the C heap. Caller frees with `fishc_string_free`.
function allocCString(text: string): MutPtr<u8> {
  const bytes = Buffer.from(text, "utf8");
  const len = bytes.length as usize;
  const out = unsafe { malloc(len + 1) };
  if (unsafe { out.isNull() }) return out;
  for (let i: usize = 0; i < len; i++) {
    unsafe {
      out.offset(i as i64).write(bytes[i]!);
    }
  }
  unsafe {
    out.offset(len as i64).write(0);
  }
  return out;
}

function nullMut(): MutPtr<u8> {
  return unsafe { nullPtr<u8>() };
}

function severityOf(code: string, isError: boolean): i32 {
  if (isError) return SEVERITY_ERROR;
  if (code === NOTE) return SEVERITY_NOTE;
  return SEVERITY_WARNING;
}

function flattenError(
  e: Ref<CompileError>,
  entryFile: string,
  entrySrc: string,
  lines: Mut<Lines>,
  isError: boolean,
  out: Mut<EmbedDiagnostic[]>,
): void {
  if (e.errors.length > 0) {
    for (const sub of e.errors) {
      flattenError(sub, entryFile, entrySrc, lines, isError, out);
    }
    return;
  }
  const where = sourceOf(entrySrc, entryFile, e.start, e.sources);
  const pos = lines.locate(where.file, where.src, where.offset);
  const endOffset =
    e.end >= e.start ? where.offset + (e.end - e.start) : where.offset;
  out.push({
    code: e.code,
    severity: severityOf(e.code, isError),
    message: said(e, e.names),
    file: where.file,
    line: pos.line,
    column: pos.col,
    start: where.offset,
    end: endOffset,
  });
}

function collectStmtSymbols(
  src: string,
  lines: Mut<Lines>,
  s: Ref<Stmt>,
  out: Mut<EmbedSymbol[]>,
): void {
  if (s.kind === "export" || s.kind === "declare") {
    collectStmtSymbols(src, lines, s.body, out);
    return;
  }
  if (s.kind === "exportDefault") {
    if (s.declaration !== undefined)
      collectStmtSymbols(src, lines, s.declaration!, out);
    return;
  }
  if (s.kind === "function") {
    const pos = lines.locate("<src>", src, s.start);
    out.push({
      name: s.name === "" ? "default" : s.name,
      kind: "function",
      line: pos.line,
      column: pos.col,
      start: s.start,
      end: s.end,
    });
  } else if (s.kind === "class") {
    const pos = lines.locate("<src>", src, s.start);
    out.push({
      name: s.name ?? "default",
      kind: "class",
      line: pos.line,
      column: pos.col,
      start: s.start,
      end: s.end,
    });
  } else if (s.kind === "interface") {
    const pos = lines.locate("<src>", src, s.start);
    out.push({
      name: s.name,
      kind: "interface",
      line: pos.line,
      column: pos.col,
      start: s.start,
      end: s.end,
    });
  } else if (s.kind === "enum") {
    const pos = lines.locate("<src>", src, s.start);
    out.push({
      name: s.name,
      kind: "enum",
      line: pos.line,
      column: pos.col,
      start: s.start,
      end: s.end,
    });
  } else if (s.kind === "typeAlias") {
    const pos = lines.locate("<src>", src, s.start);
    out.push({
      name: s.name,
      kind: "type",
      line: pos.line,
      column: pos.col,
      start: s.start,
      end: s.end,
    });
  } else if (s.kind === "let") {
    for (const d of s.declarations) {
      if (d.target.kind === "ident") {
        const pos = lines.locate("<src>", src, d.start);
        out.push({
          name: d.target.name,
          kind: s.keyword,
          line: pos.line,
          column: pos.col,
          start: d.start,
          end: d.end,
        });
      }
    }
  }
}

function collectSymbols(src: string): EmbedSymbol[] {
  let out: EmbedSymbol[] = [];
  let stmts: Stmt[];
  try {
    stmts = parse(src, { last: 0 });
  } catch (e) {
    return out;
  }
  let lines = new Lines();
  for (const s of stmts) collectStmtSymbols(src, lines, s, out);
  return out;
}

function extractTyped(
  checked: Ref<Checked>,
  loaded: Ref<Loaded>,
): EmbedTyped[] {
  let out: EmbedTyped[] = [];
  const index = new Index(
    checked,
    loaded.modules,
    loaded.sources,
    undefined,
    new Map<string, usize>(),
    0,
  );
  for (const entry of index.typed) {
    const shownType = checked.tables.typing.show(entry.type);
    const text =
      entry.name === undefined
        ? shownType
        : `${shownName(entry.name!)}: ${shownType}`;
    out.push({
      start: entry.start,
      end: entry.end,
      text,
    });
  }
  return out;
}

function checkWithSession(
  session: Session,
  filename: string,
  source: string,
  open: Ref<Map<string, string>>,
): { result: ResultEntry; session: Session } {
  const file = resolve(filename);
  let diagnostics: EmbedDiagnostic[] = [];
  let typed: EmbedTyped[] = [];
  let lines = new Lines();
  let ok = false;
  let keptSession = newSession();
  const symbols = collectSymbols(source);

  let overlay = new Map<string, string>();
  for (const [k, v] of open) overlay.set(k, v);

  try {
    let compilation = newCompilation(session);
    compilation.sql = sqlSchemaOf(file);
    compilation.css = stylesheetOf(file);
    compilation.topology = topologyFileOf(file);
    compilation.tests = true;
    let loaded = load(
      compilation,
      file,
      source,
      move (path: string): string | undefined => overlay.get(resolve(path)),
    );
    let program: Stmt[];
    try {
      const first = loaded.modules[0]!.pkg;
      let own: string[] = [];
      for (const m of loaded.modules)
        if (m.pkg === first && !m.path.startsWith("std:")) own.push(m.path);
      liftTests(compilation, loaded.modules, own);
      liftFuzz(compilation, loaded.modules, own);
      liftBenches(compilation, loaded.modules, own);
      program = expanded(compilation, loaded, false);
    } catch (e) {
      if (e instanceof CompileError)
        throw sourced(e, copyNames(compilation.names), loaded.sources);
      throw e;
    }
    let checked: Checked;
    try {
      checked = check(compilation, program, false, false, true);
    } catch (e) {
      if (e instanceof CompileError)
        throw sourced(e, undefined, loaded.sources);
      throw e;
    }
    for (const w of checked.warnings) {
      const withSources = sourced(w.clone(), undefined, loaded.sources);
      flattenError(withSources, file, source, lines, false, diagnostics);
    }
    typed = extractTyped(checked, loaded);
    ok = true;
    keptSession = checked.tables.session;
  } catch (e) {
    if (e instanceof CompileError) {
      flattenError(e, file, source, lines, true, diagnostics);
    } else {
      diagnostics.push({
        code: "E0000",
        severity: SEVERITY_ERROR,
        message: (e as { message: string }).message,
        file,
        line: 1,
        column: 1,
        start: 0,
        end: 0,
      });
    }
  }

  return {
    result: { ok, diagnostics, symbols, typed },
    session: keptSession,
  };
}

function storeResult(entry: ResultEntry): i64 {
  return RESULTS.update((table) => {
    const id: i64 = table.next;
    table.next += 1;
    table.entries.set(id, entry);
    return id;
  });
}

function popSession(
  table: Mut<SessionTable>,
  handle: i64,
): SessionEntry | undefined {
  let rest: SessionEntry[] = [];
  let found: SessionEntry | undefined = undefined;
  while (table.entries.length > 0) {
    const item = table.entries.pop()!;
    if (item.id === handle && found === undefined) found = item;
    else rest.push(item);
  }
  table.entries = rest;
  return found;
}

function takeSession(
  handle: i64,
): { session: Session; open: Map<string, string> } | undefined {
  if (handle <= 0) return undefined;
  return SESSIONS.update(
    (table): { session: Session; open: Map<string, string> } | undefined => {
    const entry = popSession(table, handle);
    if (entry === undefined) return undefined;
    let open = new Map<string, string>();
    for (const [k, v] of entry!.open) open.set(k, v);
    const taken = entry!.session;
    table.entries.push({
      id: handle,
      session: newSession(),
      open: entry!.open,
      checks: entry!.checks,
    });
    return { session: taken, open };
  });
}

function returnSession(handle: i64, session: Session): void {
  if (handle <= 0) return;
  SESSIONS.update((table) => {
    let entry = popSession(table, handle);
    if (entry === undefined) return;
    entry!.session = session;
    entry!.checks += 1;
    table.entries.push(entry!);
  });
}

// --- Exported C ABI ---

// Returns the C ABI version of this embeddable compiler library.
export function fishc_abi_version(): i32 {
  return 1;
}

// Frees a UTF-8 string returned by any `fishc_*` function. Safe to call with NULL.
export function fishc_string_free(ptr: MutPtr<u8>): void {
  unsafe {
    if (!ptr.isNull()) free(ptr);
  }
}

// Creates a new compiler session with its own cached arenas.
// Free with `fishc_session_free`.
export function fishc_session_new(): i64 {
  return SESSIONS.update((table): i64 => {
    const id: i64 = table.next;
    table.next += 1;
    table.entries.push({
      id,
      session: newSession(),
      open: new Map<string, string>(),
      checks: 0,
    });
    return id;
  });
}

// Frees a compiler session handle. Returns true if freed, false if invalid or already freed.
export function fishc_session_free(session: i64): boolean {
  if (session <= 0) return false;
  return SESSIONS.update((table) => popSession(table, session) !== undefined);
}

// Returns true if `session` refers to a live session handle.
export function fishc_session_is_valid(session: i64): boolean {
  if (session <= 0) return false;
  return SESSIONS.update((table) =>
    table.entries.some((e) => e.id === session),
  );
}

// Sets an in-memory file overlay on `session` for import resolution before disk.
// Returns false if `session` is invalid or either input buffer is invalid.
export function fishc_session_set_file(
  session: i64,
  path: Ptr<u8>,
  path_len: usize,
  source: Ptr<u8>,
  source_len: usize,
): boolean {
  if (!fishc_session_is_valid(session)) return false;
  const rawPath = readUtf8(path, path_len);
  const text = readUtf8(source, source_len);
  if (rawPath === undefined || text === undefined) return false;
  const resolved = resolve(rawPath!);
  return SESSIONS.update((table): boolean => {
    let entry = popSession(table, session);
    if (entry === undefined) return false;
    entry!.open.set(resolved, text!);
    table.entries.push(entry!);
    return true;
  });
}

// Removes an in-memory file overlay from `session`.
// Returns false if `session` is invalid or `path` is invalid.
export function fishc_session_remove_file(
  session: i64,
  path: Ptr<u8>,
  path_len: usize,
): boolean {
  if (!fishc_session_is_valid(session)) return false;
  const rawPath = readUtf8(path, path_len);
  if (rawPath === undefined) return false;
  const resolved = resolve(rawPath!);
  return SESSIONS.update((table): boolean => {
    let entry = popSession(table, session);
    if (entry === undefined) return false;
    entry!.open.delete(resolved);
    table.entries.push(entry!);
    return true;
  });
}

// Checks in-memory Fish source under `filename` within `session`.
// Returns a result handle (> 0), or 0 if `session` or any input buffer is invalid.
// Free the returned handle with `fishc_result_free`.
export function fishc_check_source(
  session: i64,
  filename: Ptr<u8>,
  filename_len: usize,
  source: Ptr<u8>,
  source_len: usize,
): i64 {
  if (!fishc_session_is_valid(session)) return 0;
  const name = readUtf8(filename, filename_len);
  const src = readUtf8(source, source_len);
  if (name === undefined || src === undefined) return 0;
  const taken = takeSession(session);
  if (taken === undefined) return 0;
  const checked = checkWithSession(
    taken!.session,
    name! === "" ? "input.fsh" : name!,
    src!,
    taken!.open,
  );
  returnSession(session, checked.session);
  return storeResult(checked.result);
}

// Checks a Fish source file at `path` (reading from session overlays before disk).
// Returns a result handle (> 0), or 0 if `session` or `path` is invalid.
// Free the returned handle with `fishc_result_free`.
export function fishc_check_file(
  session: i64,
  path: Ptr<u8>,
  path_len: usize,
): i64 {
  if (!fishc_session_is_valid(session)) return 0;
  const rawPath = readUtf8(path, path_len);
  if (rawPath === undefined) return 0;
  const taken = takeSession(session);
  if (taken === undefined) return 0;
  const file = resolve(rawPath!);
  const overlaid = taken!.open.get(file);
  let src = "";
  let readErr: string | undefined = undefined;
  if (overlaid !== undefined) {
    src = overlaid!;
  } else {
    try {
      src = readFileSync(file, "utf8");
    } catch (e) {
      readErr = (e as { message: string }).message;
    }
  }
  if (readErr !== undefined) {
    returnSession(session, taken!.session);
    return storeResult({
      ok: false,
      diagnostics: [
        {
          code: "E0000",
          severity: SEVERITY_ERROR,
          message: `cannot read '${file}': ${readErr!}`,
          file,
          line: 1,
          column: 1,
          start: 0,
          end: 0,
        },
      ],
      symbols: [],
      typed: [],
    });
  }
  const checked = checkWithSession(taken!.session, file, src, taken!.open);
  returnSession(session, checked.session);
  return storeResult(checked.result);
}

// Frees a check result handle. Returns true if freed, false if invalid or already freed.
export function fishc_result_free(result: i64): boolean {
  if (result <= 0) return false;
  return RESULTS.update((table) => table.entries.delete(result));
}

// Returns true if `result` refers to a live result handle.
export function fishc_result_is_valid(result: i64): boolean {
  if (result <= 0) return false;
  return RESULTS.update((table) => table.entries.has(result));
}

// Returns true if `result` is valid and type-checking succeeded without errors.
export function fishc_result_ok(result: i64): boolean {
  if (result <= 0) return false;
  return RESULTS.update((table) => {
    const entry = table.entries.get(result);
    return entry !== undefined && entry!.ok;
  });
}

// Returns the number of diagnostics (errors, warnings, notes), or -1 if `result` is invalid.
export function fishc_result_diagnostic_count(result: i64): i64 {
  if (result <= 0) return -1;
  return RESULTS.update((table) => {
    const entry = table.entries.get(result);
    if (entry === undefined) return -1;
    return entry!.diagnostics.length as i64;
  });
}

// Returns the severity of diagnostic `index` (1=error, 2=warning, 3=note), or 0 if invalid.
export function fishc_result_diagnostic_severity(
  result: i64,
  index: usize,
): i32 {
  if (result <= 0) return 0;
  return RESULTS.update((table): i32 => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length) return 0;
    return entry!.diagnostics[index]!.severity;
  });
}

// Returns the 1-based line number of diagnostic `index`, or -1 if invalid.
export function fishc_result_diagnostic_line(result: i64, index: usize): i64 {
  if (result <= 0) return -1;
  return RESULTS.update((table) => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length) return -1;
    return entry!.diagnostics[index]!.line as i64;
  });
}

// Returns the 1-based column number of diagnostic `index`, or -1 if invalid.
export function fishc_result_diagnostic_column(result: i64, index: usize): i64 {
  if (result <= 0) return -1;
  return RESULTS.update((table) => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length) return -1;
    return entry!.diagnostics[index]!.column as i64;
  });
}

// Returns the 0-based start offset of diagnostic `index`, or -1 if invalid.
export function fishc_result_diagnostic_start(result: i64, index: usize): i64 {
  if (result <= 0) return -1;
  return RESULTS.update((table) => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length) return -1;
    return entry!.diagnostics[index]!.start as i64;
  });
}

// Returns the 0-based end offset of diagnostic `index`, or -1 if invalid.
export function fishc_result_diagnostic_end(result: i64, index: usize): i64 {
  if (result <= 0) return -1;
  return RESULTS.update((table) => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length) return -1;
    return entry!.diagnostics[index]!.end as i64;
  });
}

// Returns the diagnostic code (e.g. "E0201") as a newly allocated C string, or NULL if invalid.
export function fishc_result_diagnostic_code(
  result: i64,
  index: usize,
): MutPtr<u8> {
  if (result <= 0) return nullMut();
  const value = RESULTS.update((table): string | undefined => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length)
      return undefined;
    return entry!.diagnostics[index]!.code.clone();
  });
  return value === undefined ? nullMut() : allocCString(value!);
}

// Returns the diagnostic message as a newly allocated C string, or NULL if invalid.
export function fishc_result_diagnostic_message(
  result: i64,
  index: usize,
): MutPtr<u8> {
  if (result <= 0) return nullMut();
  const value = RESULTS.update((table): string | undefined => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length)
      return undefined;
    return entry!.diagnostics[index]!.message.clone();
  });
  return value === undefined ? nullMut() : allocCString(value!);
}

// Returns the diagnostic file path as a newly allocated C string, or NULL if invalid.
export function fishc_result_diagnostic_file(
  result: i64,
  index: usize,
): MutPtr<u8> {
  if (result <= 0) return nullMut();
  const value = RESULTS.update((table): string | undefined => {
    const entry = table.entries.get(result);
    if (entry === undefined || index >= entry!.diagnostics.length)
      return undefined;
    return entry!.diagnostics[index]!.file.clone();
  });
  return value === undefined ? nullMut() : allocCString(value!);
}

// Returns all diagnostics as a JSON array string, or NULL if `result` is invalid.
export function fishc_result_diagnostics_json(result: i64): MutPtr<u8> {
  if (result <= 0) return nullMut();
  const json = RESULTS.update((table): string | undefined => {
    const entry = table.entries.get(result);
    if (entry === undefined) return undefined;
    return JSON.stringify(entry!.diagnostics);
  });
  return json === undefined ? nullMut() : allocCString(json!);
}

// Returns top-level symbols as a JSON array string, or NULL if `result` is invalid.
export function fishc_result_symbols_json(result: i64): MutPtr<u8> {
  if (result <= 0) return nullMut();
  const json = RESULTS.update((table): string | undefined => {
    const entry = table.entries.get(result);
    if (entry === undefined) return undefined;
    return JSON.stringify(entry!.symbols);
  });
  return json === undefined ? nullMut() : allocCString(json!);
}

// Returns the inferred type (and name if available) of the innermost expression covering
// byte `offset`, or NULL if `result` is invalid or no typed expression covers `offset`.
export function fishc_result_type_at(result: i64, offset: usize): MutPtr<u8> {
  if (result <= 0) return nullMut();
  const found = RESULTS.update((table): string | undefined => {
    const entry = table.entries.get(result);
    if (entry === undefined) return undefined;
    let best: string | undefined = undefined;
    let bestSpan: usize = 0;
    for (const item of entry!.typed) {
      if (offset < item.start || offset > item.end) continue;
      const span = item.end - item.start;
      if (best === undefined || span < bestSpan) {
        best = item.text.clone();
        bestSpan = span;
      }
    }
    return best;
  });
  return found === undefined ? nullMut() : allocCString(found!);
}

// Formats Fish source at `width` columns (defaults to 80 when `width <= 0`).
// Returns a newly allocated C string, or NULL if input is invalid or parsing fails.
export function fishc_format_source(
  source: Ptr<u8>,
  source_len: usize,
  width: i64,
): MutPtr<u8> {
  const src = readUtf8(source, source_len);
  if (src === undefined) return nullMut();
  const cols = width > 0 ? width : 80;
  try {
    return allocCString(format(src!, cols));
  } catch (e) {
    return nullMut();
  }
}

// Placeholder entrypoint so `fishc check src/embed.fsh` succeeds; omitted when built with `--lib`.
function main(): void {}
