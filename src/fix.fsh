import { existsSync, readFileSync, realpathSync } from "std:fs";
import { basename, dirname, join, relative, resolve, sep } from "std:path";
import {
  CompileError,
  copyNames,
  Lines,
  shown,
  sourceOf,
  type Fix,
  type FixKind,
  type Source,
  type TextEdit,
} from "./diag.fsh";
import {
  parse,
  type Expr,
  type Param,
  type Pattern,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { Queries } from "./queries.fsh";
import { STD_BASE } from "./std.fsh";
import {
  bodyOf,
  statementsOf,
  type Arenas,
  type BodyId,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import {
  type CloneSite,
  type OwnershipLint,
  type Session,
  type Tables,
} from "./compilation.fsh";
import { cachedSession } from "./mathlib.fsh";
import { walk, type AnyNode } from "./nodes.fsh";
import { suggestion } from "./suggest.fsh";

// Multi-round, trial-verifying auto-fixer for Fish borrow, move, mutability, misspelled-name,
// throws-clause, and missing-import errors. Candidate fixes on each diagnostic are tried against
// an in-memory re-check before being kept; borrow fixes are preferred over `.clone()`, and a
// `throws` clause that would make callers fail is rejected and reported rather than propagated.

export type AppliedFix = {
  file: string;
  line: usize;
  kind: FixKind;
  message: string;
};
export type SkippedFix = {
  file: string;
  line: usize;
  kind: FixKind;
  message: string;
};
export type FixReport = {
  applied: AppliedFix[];
  skipped: SkippedFix[];
  remaining: CompileError[];
  edited: Map<string, string>;
  originals: Map<string, string>;
  hitLimit: boolean;
};

type FileEdit = { path: string; start: usize; end: usize; text: string };
type SpanRange = { start: usize; end: usize };

const MAX_ROUNDS: usize = 128;

function copyMap(src: Ref<Map<string, string>>): Map<string, string> {
  let out = new Map<string, string>();
  for (const [k, v] of src) out.set(k, v);
  return out;
}

function isNonProjectSource(file: string): boolean {
  return (
    file === "<std>" ||
    file === "bun" ||
    file.startsWith("std:") ||
    file.startsWith("node:") ||
    file.startsWith("fish:")
  );
}

export function isOwnershipCode(code: string): boolean {
  return (
    code === "E0201" ||
    code === "E0202" ||
    code === "E0206" ||
    code === "E0207" ||
    code === "E0214" ||
    code === "E0215"
  );
}

const DID_YOU_MEAN = /; did you mean '([^']+)'\?(?:$|;)/;

function isFixableThrowsKey(key: string): boolean {
  return (
    key === "check.mustDeclareThrow" ||
    key === "check.mustDeclareThrows" ||
    key === "check.throwWrong" ||
    key === "check.throwWrongFrom" ||
    key === "check.raiseWrong" ||
    key === "check.raiseWrongFrom"
  );
}

function isSingleFixable(e: Ref<CompileError>): boolean {
  for (const f of e.fixes) {
    if (f.manual !== true) return true;
  }
  if (
    e.start < STD_BASE &&
    e.end < STD_BASE &&
    e.end > e.start &&
    DID_YOU_MEAN.test(e.message)
  )
    return true;
  if (e.code === "E0602" && isFixableThrowsKey(e.key)) return true;
  return false;
}

// Whether `fishc fix` has a candidate repair for `e` (or any error inside a grouped `e`).
export function isFixableError(e: Ref<CompileError>): boolean {
  if (e.errors.length > 0) {
    for (const x of e.errors) if (isSingleFixable(x)) return true;
    return false;
  }
  return isSingleFixable(e);
}

// The trailing line noting that `fishc fix` can repair `e`, or "" when it has no automatic fix.
export function fixHint(e: Ref<CompileError>): string {
  return isFixableError(e) ? "\n\nhelp: run 'fishc fix' to apply a fix" : "";
}

// Flattens a CompileError (or grouped CompileErrors) into individual errors carrying sources and names.
function flattenErrors(err: CompileError): CompileError[] {
  if (err.errors.length === 0) return [err];
  let out: CompileError[] = [];
  for (const e of err.errors) {
    let copy = e.clone();
    if (copy.sources.length === 0) {
      let sources: Source[] = [];
      for (const s of err.sources)
        sources.push({ base: s.base, src: s.src, file: s.file });
      copy.sources = sources;
    }
    if (copy.names.local.size === 0 && copy.names.madeUp.size === 0)
      copy.names = copyNames(err.names);
    out.push(copy);
  }
  return out;
}

type CheckOutcome = {
  errors: CompileError[];
  warnings: CompileError[];
  sources: Source[];
};

// Runs a clean in-memory check over `entry` with unsaved buffers `open`, reusing the
// shared `std` parse cache in `session` across trials.
/** @throws {Error | IoError} */
function checkBuffersWithWarnings(
  session: Mut<Session>,
  entry: string,
  manifest: string | undefined,
  open: Ref<Map<string, string>>,
  editing: boolean,
): CheckOutcome {
  let looked: string[] = [];
  let queries = new Queries(entry, manifest, copyMap(open), editing);
  let trial = cachedSession();
  trial.checkCache = false;
  trial.std = {
    kept: session.std.kept.clone(),
    times: session.std.times.clone(),
    parses: session.std.parses,
    last: session.std.last,
  };
  try {
    let made = queries.checked(trial, looked, undefined);
    session.std = {
      kept: made.checked.tables.session.std.kept.splice(0),
      times: made.checked.tables.session.std.times.splice(0),
      parses: made.checked.tables.session.std.parses,
      last: made.checked.tables.session.std.last,
    };
    let sources: Source[] = [];
    for (const s of made.loaded.sources)
      sources.push({ base: s.base, src: s.src, file: s.file });
    let warnings: CompileError[] = [];
    for (const w of made.checked.warnings) {
      let copy = w.clone();
      if (copy.sources.length === 0) {
        let ws: Source[] = [];
        for (const s of sources)
          ws.push({ base: s.base, src: s.src, file: s.file });
        copy.sources = ws;
      }
      warnings.push(copy);
    }
    return { errors: [], warnings, sources };
  } catch (e) {
    if (e instanceof CompileError)
      return { errors: flattenErrors(e), warnings: [], sources: [] };
    throw e;
  }
}

/** @throws {Error | IoError} */
function checkBuffers(
  session: Mut<Session>,
  entry: string,
  manifest: string | undefined,
  open: Ref<Map<string, string>>,
  editing: boolean,
): CompileError[] {
  return checkBuffersWithWarnings(session, entry, manifest, open, editing)
    .errors;
}

function enclosingInList(
  stmts: Ref<Stmt[]>,
  offset: usize,
): SpanRange | undefined {
  for (const s of stmts) {
    if (offset < s.start || offset > s.end) continue;
    const hit = enclosingInStmt(s, offset);
    if (hit !== undefined) return hit;
  }
  return undefined;
}

function enclosingInExpr(e: Ref<Expr>, offset: usize): SpanRange | undefined {
  if (offset < e.start || offset > e.end) return undefined;
  if (e.kind === "arrow") {
    const nested = Array.isArray(e.body)
      ? enclosingInList(e.body, offset)
      : enclosingInExpr(e.body, offset);
    if (nested !== undefined) return nested;
    return { start: e.start, end: e.end };
  }
  if (e.kind === "function") {
    const nested = enclosingInList(e.body, offset);
    if (nested !== undefined) return nested;
    return { start: e.start, end: e.end };
  }
  if (e.kind === "class") {
    for (const m of e.members) {
      if (offset >= m.start && offset <= m.end) {
        if (m.kind === "method" && m.body !== undefined) {
          const nested = enclosingInList(m.body!, offset);
          if (nested !== undefined) return nested;
        } else if (m.kind === "field" && m.init !== undefined) {
          const nested = enclosingInExpr(m.init!, offset);
          if (nested !== undefined) return nested;
        }
        return { start: m.start, end: m.end };
      }
    }
    return undefined;
  }
  if (e.kind === "call") {
    const calleeHit = enclosingInExpr(e.callee, offset);
    if (calleeHit !== undefined) return calleeHit;
    for (const a of e.args) {
      const hit = enclosingInExpr(a, offset);
      if (hit !== undefined) return hit;
    }
    return undefined;
  }
  if (e.kind === "new") {
    const calleeHit = enclosingInExpr(e.callee, offset);
    if (calleeHit !== undefined) return calleeHit;
    if (e.args !== undefined) {
      for (const a of e.args!) {
        const hit = enclosingInExpr(a, offset);
        if (hit !== undefined) return hit;
      }
    }
    return undefined;
  }
  if (e.kind === "object") {
    for (const p of e.props) {
      if (offset < p.start || offset > p.end) continue;
      if (p.kind === "property") return enclosingInExpr(p.value, offset);
      if (p.kind === "spread") return enclosingInExpr(p.value, offset);
      if (p.kind === "method") {
        const nested = enclosingInList(p.body, offset);
        if (nested !== undefined) return nested;
        return { start: p.start, end: p.end };
      }
    }
    return undefined;
  }
  if (e.kind === "array") {
    for (const el of e.elements) {
      if (el !== undefined) {
        const hit = enclosingInExpr(el!, offset);
        if (hit !== undefined) return hit;
      }
    }
    return undefined;
  }
  if (e.kind === "assign") {
    return (
      enclosingInExpr(e.target, offset) ?? enclosingInExpr(e.value, offset)
    );
  }
  if (e.kind === "binary") {
    return enclosingInExpr(e.left, offset) ?? enclosingInExpr(e.right, offset);
  }
  if (e.kind === "conditional") {
    return (
      enclosingInExpr(e.cond, offset) ??
      enclosingInExpr(e.then, offset) ??
      enclosingInExpr(e.else, offset)
    );
  }
  if (e.kind === "sequence") {
    for (const x of e.exprs) {
      const hit = enclosingInExpr(x, offset);
      if (hit !== undefined) return hit;
    }
    return undefined;
  }
  if (
    e.kind === "as" ||
    e.kind === "satisfies" ||
    e.kind === "assertion" ||
    e.kind === "nonNull" ||
    e.kind === "instantiation" ||
    e.kind === "comptime" ||
    e.kind === "unsafe"
  )
    return enclosingInExpr(e.expr, offset);
  if (e.kind === "unary") return enclosingInExpr(e.operand, offset);
  if (e.kind === "spread" || e.kind === "destructure")
    return enclosingInExpr(e.value, offset);
  if (e.kind === "member") return enclosingInExpr(e.object, offset);
  if (e.kind === "index") {
    return (
      enclosingInExpr(e.object, offset) ?? enclosingInExpr(e.index, offset)
    );
  }
  return undefined;
}

function enclosingInStmt(s: Ref<Stmt>, offset: usize): SpanRange | undefined {
  if (s.kind === "export") return enclosingInStmt(s.body, offset);
  if (s.kind === "exportDefault") {
    if (s.declaration !== undefined)
      return enclosingInStmt(s.declaration!, offset);
    if (s.value !== undefined) return enclosingInExpr(s.value!, offset);
    return undefined;
  }
  if (s.kind === "let") {
    for (const d of s.declarations) {
      if (d.init !== undefined) {
        const hit = enclosingInExpr(d.init!, offset);
        if (hit !== undefined) return hit;
      }
    }
    return undefined;
  }
  if (s.kind === "expr") return enclosingInExpr(s.expr, offset);
  if (s.kind === "return") {
    if (s.value !== undefined) return enclosingInExpr(s.value!, offset);
    return undefined;
  }
  if (s.kind === "function") {
    if (s.body !== undefined) {
      const nested = enclosingInList(s.body!, offset);
      if (nested !== undefined) return nested;
    }
    return { start: s.start, end: s.end };
  }
  if (s.kind === "class") {
    for (const m of s.members) {
      if (offset >= m.start && offset <= m.end) {
        if (m.kind === "method" && m.body !== undefined) {
          const nested = enclosingInList(m.body!, offset);
          if (nested !== undefined) return nested;
        } else if (m.kind === "field" && m.init !== undefined) {
          const nested = enclosingInExpr(m.init!, offset);
          if (nested !== undefined) return nested;
        }
        return { start: m.start, end: m.end };
      }
    }
    return undefined;
  }
  if (s.kind === "block" || s.kind === "comptime" || s.kind === "unsafe")
    return enclosingInList(s.body, offset);
  if (s.kind === "namespace" && s.body !== undefined)
    return enclosingInList(s.body!, offset);
  if (s.kind === "if") {
    const thenHit = enclosingInList(s.then, offset);
    if (thenHit !== undefined) return thenHit;
    if (s.else !== undefined) return enclosingInList(s.else!, offset);
    return undefined;
  }
  if (
    s.kind === "while" ||
    s.kind === "doWhile" ||
    s.kind === "for" ||
    s.kind === "forIn" ||
    s.kind === "forOf"
  )
    return enclosingInList(s.body, offset);
  if (s.kind === "labeled") return enclosingInStmt(s.body, offset);
  if (s.kind === "try") {
    const tryHit = enclosingInList(s.block, offset);
    if (tryHit !== undefined) return tryHit;
    if (s.handler !== undefined) {
      const catchHit = enclosingInList(s.handler!, offset);
      if (catchHit !== undefined) return catchHit;
    }
    if (s.finalizer !== undefined) return enclosingInList(s.finalizer!, offset);
    return undefined;
  }
  if (s.kind === "switch") {
    for (const c of s.cases) {
      const caseHit = enclosingInList(c.body, offset);
      if (caseHit !== undefined) return caseHit;
    }
    return undefined;
  }
  return undefined;
}

// Finds the innermost enclosing function or class method span containing `offset` in a parsed AST.
function enclosingCallable(
  stmts: Ref<Stmt[]>,
  offset: usize,
): SpanRange | undefined {
  return enclosingInList(stmts, offset);
}

// Resolves a single program-space TextEdit into a validated file-local edit inside `projectRoot`.
/** @throws {IoError} */
function resolveFileEdit(
  entry: string,
  entrySrc: string,
  projectRoot: string,
  open: Ref<Map<string, string>>,
  sources: Ref<Source[]>,
  start: usize,
  end: usize,
  text: string,
  kind: FixKind,
): FileEdit | undefined {
  if (start >= STD_BASE || end >= STD_BASE || start > end) return undefined;
  const s = sourceOf(entrySrc, entry, start, sources);
  const e = sourceOf(entrySrc, entry, end, sources);
  if (s.file !== e.file || s.offset > e.offset) return undefined;
  if (isNonProjectSource(s.file)) return undefined;
  const rawPath = s.file === entry ? entry : resolve(dirname(entry), s.file);
  let path = rawPath;
  if (!open.has(rawPath)) {
    if (!existsSync(rawPath)) return undefined;
    try {
      path = realpathSync(rawPath);
    } catch (_e) {
      return undefined;
    }
  }
  const rootPrefix = projectRoot.endsWith(sep)
    ? projectRoot
    : projectRoot + sep;
  if (path !== projectRoot && !path.startsWith(rootPrefix)) return undefined;
  if (path.includes(`${sep}node_modules${sep}`)) return undefined;
  const current = open.get(path) ?? readFileSync(path, "utf8");
  if (e.offset > current.length) return undefined;
  // Guard token replacements against stale or macro-expanded spans.
  if (
    kind === "mut" &&
    text === "let" &&
    current.slice(s.offset as i64, e.offset as i64) !== "const"
  )
    return undefined;
  if (
    kind === "mut" &&
    text === "Mut" &&
    current.slice(s.offset as i64, e.offset as i64) !== "Ref"
  )
    return undefined;
  return { path, start: s.offset, end: e.offset, text };
}

type TrialApplied = {
  next: Map<string, string>;
  primaryFile: string;
  primaryOffset: usize;
  primaryLine: usize;
  calleeSpan?: SpanRange;
  edits: FileEdit[];
};

// Adjusts a file offset after applying a set of non-overlapping edits to the same file.
function shiftedOffset(
  offset: usize,
  edits: Ref<FileEdit[]>,
  filePath: string,
): usize {
  let delta: i64 = 0;
  for (const ed of edits) {
    if (ed.path !== filePath) continue;
    if (ed.end <= offset)
      delta += (ed.text.length as i64) - ((ed.end - ed.start) as i64);
  }
  const shifted = (offset as i64) + delta;
  return shifted > 0 ? (shifted as usize) : 0;
}

// Re-parses `filePath` from `open` and finds the enclosing callable at `offset`.
/** @throws {IoError} */
function callableAt(
  open: Ref<Map<string, string>>,
  filePath: string,
  offset: usize,
): SpanRange | undefined {
  const text = open.get(filePath) ?? readFileSync(filePath, "utf8");
  try {
    const parsed = parse(text, { last: 0 });
    return enclosingCallable(parsed, offset);
  } catch (_e) {
    return undefined;
  }
}

// Applies a Fix's edits onto a copy of `open`, verifying no overlaps and clean re-parse.
/** @throws {IoError} */
function applyFixCandidate(
  entry: string,
  projectRoot: string,
  open: Ref<Map<string, string>>,
  sources: Ref<Source[]>,
  fix: Ref<Fix>,
  lines: Mut<Lines>,
): TrialApplied | undefined {
  if (fix.edits.length === 0) return undefined;
  const entrySrc = open.get(entry) ?? readFileSync(entry, "utf8");
  let byFile = new Map<string, FileEdit[]>();
  let allEdits: FileEdit[] = [];
  let primaryFile = "";
  let primaryOffset: usize = 0;
  let primaryLine: usize = 1;
  for (let i: usize = 0; i < fix.edits.length; i++) {
    const ed: Ref<TextEdit> = fix.edits[i]!;
    const resolved = resolveFileEdit(
      entry,
      entrySrc,
      projectRoot,
      open,
      sources,
      ed.start,
      ed.end,
      ed.text,
      fix.kind,
    );
    if (resolved === undefined) return undefined;
    const editPath = resolved.path;
    if (i === 0) {
      primaryFile = editPath;
      primaryOffset = resolved.start;
      const cur = open.get(editPath) ?? readFileSync(editPath, "utf8");
      primaryLine = lines.locate(editPath, cur, resolved.start).line;
    }
    allEdits.push({
      path: resolved.path,
      start: resolved.start,
      end: resolved.end,
      text: resolved.text,
    });
    const existing = byFile.get(editPath);
    if (existing === undefined) byFile.set(editPath, [resolved]);
    else {
      let list: FileEdit[] = existing;
      list.push(resolved);
      byFile.set(editPath, list);
    }
  }
  let next = copyMap(open);
  let calleeSpan: SpanRange | undefined = undefined;
  for (const [path, rawEdits] of byFile) {
    let edits = [...rawEdits];
    edits.sort((a, b) =>
      a.start !== b.start
        ? (b.start as i64) - (a.start as i64)
        : (b.end as i64) - (a.end as i64),
    );
    // Reject overlapping edits within one fix.
    for (let i: usize = 1; i < edits.length; i++) {
      if (edits[i]!.end > edits[i - 1]!.start) return undefined;
    }
    let text = next.get(path) ?? readFileSync(path, "utf8");
    for (const ed of edits) {
      text =
        text.slice(0, ed.start as i64) + ed.text + text.slice(ed.end as i64);
    }
    // Every edited file must still parse cleanly before we spend a full type check on it.
    let parsed: Stmt[];
    try {
      parsed = parse(text, { last: 0 });
    } catch (_e) {
      return undefined;
    }
    if (path === primaryFile)
      calleeSpan = enclosingCallable(
        parsed,
        shiftedOffset(primaryOffset, allEdits, primaryFile),
      );
    next.set(path, text);
  }
  return {
    next,
    primaryFile,
    primaryOffset,
    primaryLine,
    calleeSpan,
    edits: allEdits,
  };
}

function errorFileAndOffset(
  entry: string,
  entrySrc: string,
  e: Ref<CompileError>,
  lines: Mut<Lines>,
): { path: string; offset: usize; line: usize } | undefined {
  if (e.start >= STD_BASE) return undefined;
  const loc = sourceOf(entrySrc, entry, e.start, e.sources);
  if (isNonProjectSource(loc.file)) return undefined;
  const raw = loc.file === entry ? entry : resolve(dirname(entry), loc.file);
  if (!existsSync(raw)) return undefined;
  let path: string;
  try {
    path = realpathSync(raw);
  } catch (_e) {
    return undefined;
  }
  return {
    path,
    offset: loc.offset,
    line: lines.locate(loc.file, loc.src, loc.offset).line,
  };
}

function errorKey(
  entry: string,
  entrySrc: string,
  e: Ref<CompileError>,
  lines: Mut<Lines>,
): string {
  const loc = sourceOf(entrySrc, entry, e.start, e.sources);
  const pos = lines.locate(loc.file, loc.src, loc.offset);
  return `${loc.file}:${pos.line}:${e.code}:${e.message}`;
}

function errorTag(
  entry: string,
  entrySrc: string,
  e: Ref<CompileError>,
): string {
  const loc = sourceOf(entrySrc, entry, e.start, e.sources);
  return `${loc.file}:${e.code}:${e.message}`;
}

/** @throws {IoError} */
function hasErrorKey(
  entry: string,
  open: Ref<Map<string, string>>,
  errors: Ref<CompileError[]>,
  target: string,
): boolean {
  const entrySrc = open.get(entry) ?? readFileSync(entry, "utf8");
  let lines = new Lines();
  for (const e of errors)
    if (errorKey(entry, entrySrc, e, lines) === target) return true;
  return false;
}

// Whether any error in `errors` lies inside `calleeSpan` of `filePath` (meaning the edited callee
// body itself cannot borrow that parameter).
/** @throws {IoError} */
function hasErrorInCallable(
  entry: string,
  open: Ref<Map<string, string>>,
  errors: Ref<CompileError[]>,
  filePath: string,
  span: Ref<SpanRange>,
): boolean {
  const entrySrc = open.get(entry) ?? readFileSync(entry, "utf8");
  let lines = new Lines();
  for (const e of errors) {
    const loc = errorFileAndOffset(entry, entrySrc, e, lines);
    if (
      loc !== undefined &&
      loc.path === filePath &&
      loc.offset >= span.start &&
      loc.offset <= span.end
    )
      return true;
  }
  return false;
}

// Checks whether an equal-count callee-borrow trial introduced a regression (such as breaking a
// typed callback, subclass override, or interface implementation) by comparing against `.clone()`.
/** @throws {Error | IoError} */
function borrowSafeWithClone(
  entry: string,
  beforeOpen: Ref<Map<string, string>>,
  beforeErrors: Ref<CompileError[]>,
  trialOpen: Ref<Map<string, string>>,
  trialErrors: Ref<CompileError[]>,
  cloneOpen: Ref<Map<string, string>>,
  cloneErrors: Ref<CompileError[]>,
): boolean {
  if (cloneErrors.length < trialErrors.length) return false;
  const beforeSrc = beforeOpen.get(entry) ?? readFileSync(entry, "utf8");
  const trialSrc = trialOpen.get(entry) ?? readFileSync(entry, "utf8");
  const cloneSrc = cloneOpen.get(entry) ?? readFileSync(entry, "utf8");
  let allowed = new Set<string>();
  for (const e of beforeErrors) allowed.add(errorTag(entry, beforeSrc, e));
  for (const e of cloneErrors) allowed.add(errorTag(entry, cloneSrc, e));
  for (const e of trialErrors) {
    if (!allowed.has(errorTag(entry, trialSrc, e))) return false;
  }
  return true;
}

// When no `.clone()` fallback exists, reject if the borrow introduced a non-ownership error.
/** @throws {Error | IoError} */
function borrowSafeWithoutClone(
  entry: string,
  beforeOpen: Ref<Map<string, string>>,
  beforeErrors: Ref<CompileError[]>,
  trialOpen: Ref<Map<string, string>>,
  trialErrors: Ref<CompileError[]>,
): boolean {
  const beforeSrc = beforeOpen.get(entry) ?? readFileSync(entry, "utf8");
  const trialSrc = trialOpen.get(entry) ?? readFileSync(entry, "utf8");
  let beforeTags = new Set<string>();
  for (const e of beforeErrors) beforeTags.add(errorTag(entry, beforeSrc, e));
  for (const e of trialErrors) {
    if (
      !beforeTags.has(errorTag(entry, trialSrc, e)) &&
      !isOwnershipCode(e.code)
    )
      return false;
  }
  return true;
}

// Returns true when `trialErrors` introduces no error tags absent from `beforeErrors`.
/** @throws {IoError} */
function noNewErrors(
  entry: string,
  beforeOpen: Ref<Map<string, string>>,
  beforeErrors: Ref<CompileError[]>,
  trialOpen: Ref<Map<string, string>>,
  trialErrors: Ref<CompileError[]>,
): boolean {
  if (trialErrors.length === 0) return true;
  const beforeSrc = beforeOpen.get(entry) ?? readFileSync(entry, "utf8");
  const trialSrc = trialOpen.get(entry) ?? readFileSync(entry, "utf8");
  let beforeTags = new Set<string>();
  for (const e of beforeErrors) beforeTags.add(errorTag(entry, beforeSrc, e));
  for (const e of trialErrors) {
    if (!beforeTags.has(errorTag(entry, trialSrc, e))) return false;
  }
  return true;
}

// Returns true when `trialErrors` introduces a new error (absent from `beforeErrors`) whose
// span overlaps `[spanStart, spanEnd)` in `filePath` (or cannot be located in a project file).
/** @throws {IoError} */
function hasOverlappingNewError(
  entry: string,
  beforeOpen: Ref<Map<string, string>>,
  beforeErrors: Ref<CompileError[]>,
  trialOpen: Ref<Map<string, string>>,
  trialErrors: Ref<CompileError[]>,
  filePath: string,
  spanStart: usize,
  spanEnd: usize,
): boolean {
  const beforeSrc = beforeOpen.get(entry) ?? readFileSync(entry, "utf8");
  const trialSrc = trialOpen.get(entry) ?? readFileSync(entry, "utf8");
  let beforeTags = new Set<string>();
  for (const e of beforeErrors) beforeTags.add(errorTag(entry, beforeSrc, e));
  let lines = new Lines();
  for (const e of trialErrors) {
    if (beforeTags.has(errorTag(entry, trialSrc, e))) continue;
    const loc = errorFileAndOffset(entry, trialSrc, e, lines);
    if (loc === undefined) return true;
    const eLen: usize = e.end > e.start ? e.end - e.start : 1;
    const eStart = loc.offset;
    const eEnd = eStart + eLen;
    if (loc.path === filePath && eStart < spanEnd && eEnd > spanStart)
      return true;
  }
  return false;
}

// Builds a misspelled-name Fix when `err.message` ends with `; did you mean '...'?` and the
// trailing identifier of `err`'s span is close to that suggestion.
/** @throws {IoError} */
function misspelledCandidate(
  entry: string,
  entrySrc: string,
  projectRoot: string,
  open: Ref<Map<string, string>>,
  err: Ref<CompileError>,
): Fix | undefined {
  const meant = DID_YOU_MEAN.exec(err.message);
  if (meant === null) return undefined;
  if (err.start >= STD_BASE || err.end >= STD_BASE || err.start >= err.end)
    return undefined;
  const resolved = resolveFileEdit(
    entry,
    entrySrc,
    projectRoot,
    open,
    err.sources,
    err.start,
    err.end,
    "",
    "rename",
  );
  if (resolved === undefined) return undefined;
  const current =
    open.get(resolved.path) ?? readFileSync(resolved.path, "utf8");
  const said = current.slice(resolved.start as i64, resolved.end as i64);
  const name = /#?[\w$]+$/.exec(said);
  if (name === null) return undefined;
  const near = meant[1]!;
  if (suggestion(name[0]!, [near]) !== near) return undefined;
  if (err.end < name[0]!.length) return undefined;
  const editStart = err.end - name[0]!.length;
  return {
    kind: "rename",
    message: `Change '${name[0]!}' to '${near}'`,
    edits: [{ start: editStart, end: err.end, text: near }],
  };
}

type ThrowsHolder = {
  start: usize;
  end: usize;
  after: usize;
  returns: usize | undefined;
  throwsEnd: usize | undefined;
  writable: boolean;
};

function lastSpanEnd<T extends SpanRange>(xs: Ref<T[]>, from: usize): usize {
  let end = from;
  for (const x of xs) if (x.end > end) end = x.end;
  return end;
}

function charBefore(text: string, at: usize): string {
  let i = at;
  while (i > 0 && text.slice((i as i64) - 1, i as i64).trim() === "") i--;
  return i === 0 ? "" : text.slice((i as i64) - 1, i as i64);
}

function makeThrowsHolder(
  start: usize,
  end: usize,
  afterBase: usize,
  params: Ref<Param[]>,
  returns: Ref<TypeNode | undefined>,
  throwsNode: Ref<TypeNode | undefined>,
  writable: boolean,
): ThrowsHolder {
  const after = lastSpanEnd(params, afterBase);
  const hasJsdocThrows = throwsNode !== undefined && throwsNode!.start <= after;
  const throwsEnd =
    throwsNode !== undefined && throwsNode!.start > after
      ? throwsNode!.end
      : undefined;
  return {
    start,
    end,
    after,
    returns: returns === undefined ? undefined : returns!.end,
    throwsEnd,
    writable: writable && !hasJsdocThrows,
  };
}

function throwHolding(text: string, n: AnyNode): ThrowsHolder | undefined {
  if (n.of === "stmt") {
    const s: Ref<Stmt> = n.node;
    if (s.kind !== "function" || s.body === undefined) return undefined;
    return makeThrowsHolder(
      s.start,
      s.end,
      lastSpanEnd(s.typeParams, s.start),
      s.params,
      s.returnType,
      s.throws,
      true,
    );
  }
  if (n.of === "classMember") {
    const m = n.node;
    const from = lastSpanEnd(m.decorators, m.start);
    if (m.kind === "method" && m.body !== undefined)
      return makeThrowsHolder(
        m.start,
        m.end,
        lastSpanEnd(m.typeParams, from),
        m.params,
        m.returnType,
        m.throws,
        true,
      );
    if ((m.kind === "get" || m.kind === "set") && m.body !== undefined)
      return makeThrowsHolder(
        m.start,
        m.end,
        from,
        m.params,
        m.returnType,
        m.throws,
        true,
      );
    if (m.kind === "constructor" && m.body !== undefined)
      return makeThrowsHolder(
        m.start,
        m.end,
        from,
        m.params,
        undefined,
        m.throws,
        true,
      );
    return undefined;
  }
  if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "method" || p.kind === "get" || p.kind === "set")
      return makeThrowsHolder(
        p.start,
        p.end,
        p.start,
        p.params,
        p.returnType,
        undefined,
        false,
      );
    return undefined;
  }
  if (n.of !== "expr") return undefined;
  const e = n.node;
  if (e.kind === "function")
    return makeThrowsHolder(
      e.start,
      e.end,
      lastSpanEnd(e.typeParams, e.start),
      e.params,
      e.returnType,
      undefined,
      false,
    );
  if (e.kind !== "arrow") return undefined;
  const bare =
    e.params.length === 1 && charBefore(text, e.params[0]!.start) !== "(";
  return makeThrowsHolder(
    e.start,
    e.end,
    lastSpanEnd(e.typeParams, e.start),
    e.params,
    e.returnType,
    e.throws,
    !bare,
  );
}

function throwHolderOf(
  text: string,
  program: Ref<Stmt[]>,
  start: usize,
  end: usize,
): ThrowsHolder | undefined {
  let best: ThrowsHolder | undefined = undefined;
  walk({ of: "stmts", node: program }, (n) => {
    const h = throwHolding(text, n);
    if (h === undefined || h!.start > start || h!.end < end) return;
    if (best === undefined || h!.end - h!.start < best!.end - best!.start)
      best = h;
  });
  return best;
}

type ThrowsCandidate = {
  edit: FileEdit;
  line: usize;
  who: string;
  errType: string;
  holderStart: usize;
  holderEnd: usize;
  message: string;
};

function whoOfThrowsError(e: Ref<CompileError>): string {
  if (
    (e.key === "check.mustDeclareThrow" ||
      e.key === "check.mustDeclareThrows") &&
    e.args.length >= 1
  )
    return shown(e.args[0]!, e.names);
  if (
    (e.key === "check.throwWrong" ||
      e.key === "check.throwWrongFrom" ||
      e.key === "check.raiseWrong" ||
      e.key === "check.raiseWrongFrom") &&
    e.args.length >= 3
  )
    return shown(e.args[2]!, e.names);
  return "";
}

/** @throws {IoError} */
function throwsCandidate(
  entry: string,
  entrySrc: string,
  projectRoot: string,
  open: Ref<Map<string, string>>,
  err: Ref<CompileError>,
  lines: Mut<Lines>,
): ThrowsCandidate | undefined {
  if (err.code !== "E0602" || !isFixableThrowsKey(err.key)) return undefined;
  let who: string;
  let errType: string;
  if (
    err.key === "check.mustDeclareThrow" ||
    err.key === "check.mustDeclareThrows"
  ) {
    if (err.args.length < 2) return undefined;
    who = shown(err.args[0]!, err.names);
    errType = shown(err.args[1]!, err.names);
  } else {
    if (err.args.length < 3) return undefined;
    errType = shown(err.args[0]!, err.names);
    who = shown(err.args[2]!, err.names);
  }
  if (who === "" || errType === "") return undefined;
  const resolved = resolveFileEdit(
    entry,
    entrySrc,
    projectRoot,
    open,
    err.sources,
    err.start,
    err.end,
    "",
    "throws",
  );
  if (resolved === undefined) return undefined;
  const text = open.get(resolved.path) ?? readFileSync(resolved.path, "utf8");
  let program: Stmt[];
  try {
    program = parse(text, { last: 0 });
  } catch (_e) {
    return undefined;
  }
  const h = throwHolderOf(text, program, resolved.start, resolved.end);
  if (h === undefined || !h!.writable) return undefined;
  let editAt: usize;
  let editText: string;
  let message: string;
  if (h!.throwsEnd !== undefined) {
    editAt = h!.throwsEnd!;
    editText = ` | ${errType}`;
    message = `Extend 'throws' on ${who} with '${errType}'`;
  } else if (h!.returns !== undefined) {
    editAt = h!.returns!;
    editText = ` throws ${errType}`;
    message = `Add 'throws ${errType}' to ${who}`;
  } else {
    const close = text.indexOf(")", h!.after as i64);
    if (close < 0) return undefined;
    editAt = (close as usize) + 1;
    editText = ` throws ${errType}`;
    message = `Add 'throws ${errType}' to ${who}`;
  }
  const line = lines.locate(resolved.path, text, editAt).line;
  return {
    edit: { path: resolved.path, start: editAt, end: editAt, text: editText },
    line,
    who,
    errType,
    holderStart: h!.start,
    holderEnd: h!.end,
    message,
  };
}

function stateSignature(open: Ref<Map<string, string>>): string {
  let keys: string[] = [];
  for (const k of open.keys()) keys.push(k);
  keys.sort();
  let parts: string[] = [];
  for (const k of keys) parts.push(`${k}\0${open.get(k) ?? ""}`);
  return parts.join("\u0001");
}

function commitMap(
  open: Mut<Map<string, string>>,
  originals: Mut<Map<string, string>>,
  next: Ref<Map<string, string>>,
): void {
  for (const [p, t] of next) {
    if (!originals.has(p)) {
      let orig: string;
      try {
        orig = readFileSync(p, "utf8");
      } catch (_e) {
        orig = "";
      }
      originals.set(p, orig);
    }
    open.set(p, t);
  }
}

// Runs the multi-round trial-verifying fix loop over `entry` (within `projectRoot`).
/** @throws {Error | IoError} */
export function fixProgram(
  entryFile: string,
  manifest: string | undefined,
  projectRoot: string,
): FixReport {
  const entry = realpathSync(resolve(entryFile));
  let initial = new Map<string, string>();
  initial.set(entry, readFileSync(entry, "utf8"));
  return fixBuffers(entry, manifest, projectRoot, initial, false, MAX_ROUNDS);
}

// Runs the multi-round trial-verifying fix loop over `entryFile` starting from in-memory
// buffers `initialOpen`, bounded to at most `maxSteps` applied fixes.
/** @throws {Error | IoError} */
export function fixBuffers(
  entryFile: string,
  manifest: string | undefined,
  projectRoot: string,
  initialOpen: Ref<Map<string, string>>,
  editingMode: boolean,
  maxSteps: usize,
): FixReport {
  let entry = resolve(entryFile);
  try {
    entry = realpathSync(entry);
  } catch (_e) {
    try {
      entry = join(realpathSync(dirname(entry)), basename(entry));
    } catch (_e2) {}
  }
  let root = resolve(projectRoot);
  try {
    root = realpathSync(root);
  } catch (_e) {}
  let open = new Map<string, string>();
  let originals = new Map<string, string>();
  for (const [k, v] of initialOpen) {
    let canon = resolve(k);
    try {
      canon = realpathSync(canon);
    } catch (_e) {
      // Keep resolved path if file is not yet canonicalizable.
    }
    originals.set(canon, v);
    open.set(canon, v);
  }
  const entryOrig = open.get(entry) ?? readFileSync(entry, "utf8");
  if (!originals.has(entry)) originals.set(entry, entryOrig);
  if (!open.has(entry)) open.set(entry, entryOrig);

  let session = cachedSession();
  session.checkCache = false;
  let editing = editingMode;
  let errors = checkBuffers(session, entry, manifest, open, editing);
  // If a standalone file has no `main`, switch to editing mode so library modules and tests fix too.
  if (
    !editing &&
    errors.length === 1 &&
    errors[0]!.code === "E0405" &&
    errors[0]!.start === 0 &&
    errors[0]!.end === 0
  ) {
    editing = true;
    errors = checkBuffers(session, entry, manifest, open, editing);
  }

  let seen = new Set<string>();
  seen.add(stateSignature(open));

  let applied: AppliedFix[] = [];
  let skipped: SkippedFix[] = [];
  let skippedKeys = new Set<string>();
  let stoppedImproving = false;
  for (
    let round: usize = 0;
    round < maxSteps && applied.length < maxSteps && errors.length > 0;
    round++
  ) {
    let nextErrors: CompileError[] | undefined = undefined;
    const entrySrc = open.get(entry) ?? entryOrig;
    let roundLines = new Lines();
    for (
      let ei: usize = 0;
      ei < errors.length && nextErrors === undefined;
      ei++
    ) {
      const err: Ref<CompileError> = errors[ei]!;
      const key = errorKey(entry, entrySrc, err, roundLines);
      const directMut = err.code === "E0206" || err.code === "E0207";
      // Lazy `.clone()` baseline for comparing equal-count callee-borrow trials against regressions.
      let cloneChecked = false;
      let cloneOpen: Map<string, string> | undefined = undefined;
      let cloneErrors: CompileError[] | undefined = undefined;

      // Build non-import candidate list: ownership/rename fixes attached to the error first,
      // followed by a misspelled-name candidate from `; did you mean '...'?`.
      let candidates: Fix[] = [];
      let importCandidates: Fix[] = [];
      let hasRename = false;
      for (const f of err.fixes) {
        if (f.manual === true) continue;
        let edits: TextEdit[] = [];
        for (const ed of f.edits)
          edits.push({ start: ed.start, end: ed.end, text: ed.text });
        const copy: Fix = { message: f.message, edits, kind: f.kind };
        if (f.kind === "import") {
          importCandidates.push(copy);
        } else {
          if (f.kind === "rename") hasRename = true;
          candidates.push(copy);
        }
      }
      if (!hasRename) {
        const typo = misspelledCandidate(entry, entrySrc, root, open, err);
        if (typo !== undefined) candidates.push(typo!);
      }

      // 1. Try ownership and misspelled-name fixes in preference order.
      for (
        let fi: usize = 0;
        fi < candidates.length && nextErrors === undefined;
        fi++
      ) {
        const candidate: Ref<Fix> = candidates[fi]!;
        const trial = applyFixCandidate(
          entry,
          root,
          open,
          err.sources,
          candidate,
          roundLines,
        );
        if (trial === undefined) continue;
        const sig = stateSignature(trial.next);
        if (seen.has(sig)) continue;
        const after = checkBuffers(
          session,
          entry,
          manifest,
          trial.next,
          editing,
        );
        const targetGone = !hasErrorKey(entry, trial.next, after, key);
        if (!targetGone) continue;

        if (candidate.kind === "rename") {
          const renamedLen: usize =
            candidate.edits.length > 0 && candidate.edits[0]!.text.length > 0
              ? candidate.edits[0]!.text.length
              : 1;
          const cleanDrop =
            after.length < errors.length &&
            noNewErrors(entry, open, errors, trial.next, after);
          const unblockedNext =
            after.length === errors.length &&
            !hasOverlappingNewError(
              entry,
              open,
              errors,
              trial.next,
              after,
              trial.primaryFile,
              trial.primaryOffset,
              trial.primaryOffset + renamedLen,
            );
          if (cleanDrop || unblockedNext) {
            seen.add(sig);
            commitMap(open, originals, trial.next);
            applied.push({
              file: trial.primaryFile,
              line: trial.primaryLine,
              kind: candidate.kind,
              message: candidate.message,
            });
            nextErrors = after;
            break;
          }
          continue;
        }

        // If this candidate changed a callee parameter to borrow (Ref/Mut) for a move error,
        // reject it whenever the callee body itself now fails to check.
        const calleeBorrow =
          !directMut &&
          (candidate.kind === "borrow" || candidate.kind === "mut");
        if (
          calleeBorrow &&
          trial.calleeSpan !== undefined &&
          hasErrorInCallable(
            entry,
            trial.next,
            after,
            trial.primaryFile,
            trial.calleeSpan!,
          )
        ) {
          continue;
        }

        // Accept immediately when total errors drop without introducing non-ownership regressions,
        // or when a direct mutability fix or verified borrow/clone unblocks checking cleanly.
        let acceptDirect =
          after.length < errors.length &&
          (!calleeBorrow ||
            after.length === 0 ||
            (trial.calleeSpan !== undefined &&
              borrowSafeWithoutClone(entry, open, errors, trial.next, after)));
        if (
          !acceptDirect &&
          after.length === errors.length &&
          (!calleeBorrow || candidate.kind === "borrow")
        ) {
          if (!calleeBorrow) {
            acceptDirect = true;
          } else if (trial.calleeSpan !== undefined) {
            if (!cloneChecked) {
              cloneChecked = true;
              for (const cf of err.fixes) {
                if (cf.kind !== "clone") continue;
                const ct = applyFixCandidate(
                  entry,
                  root,
                  open,
                  err.sources,
                  cf,
                  roundLines,
                );
                if (ct !== undefined) {
                  cloneErrors = checkBuffers(
                    session,
                    entry,
                    manifest,
                    ct.next,
                    editing,
                  );
                  cloneOpen = ct.next;
                }
                break;
              }
            }
            acceptDirect =
              cloneOpen !== undefined && cloneErrors !== undefined
                ? borrowSafeWithClone(
                    entry,
                    open,
                    errors,
                    trial.next,
                    after,
                    cloneOpen!,
                    cloneErrors!,
                  )
                : borrowSafeWithoutClone(
                    entry,
                    open,
                    errors,
                    trial.next,
                    after,
                  );
          }
        }
        if (acceptDirect) {
          seen.add(sig);
          commitMap(open, originals, trial.next);
          applied.push({
            file: trial.primaryFile,
            line: trial.primaryLine,
            kind: candidate.kind,
            message: candidate.message,
          });
          nextErrors = after;
          break;
        }

        // 1-step mut lookahead: upgrading a callee param to `Mut<T>` may reveal `const x` -> `let x`
        // or `Ref<T>` -> `Mut<T>` at a caller; accept both together if the callee stays clean and
        // error count drops (or progresses cleanly without introducing regressions).
        if (
          calleeBorrow &&
          candidate.kind === "mut" &&
          after.length === errors.length &&
          applied.length + 2 <= maxSteps
        ) {
          let paired = false;
          let trialLines = new Lines();
          for (let ai: usize = 0; ai < after.length && !paired; ai++) {
            const follow: Ref<CompileError> = after[ai]!;
            for (const ffix of follow.fixes) {
              if (ffix.kind !== "mut") continue;
              const trial2 = applyFixCandidate(
                entry,
                root,
                trial.next,
                follow.sources,
                ffix,
                trialLines,
              );
              if (trial2 === undefined) continue;
              const sig2 = stateSignature(trial2.next);
              if (seen.has(sig2)) continue;
              const after2 = checkBuffers(
                session,
                entry,
                manifest,
                trial2.next,
                editing,
              );
              const calleeOffset2 = shiftedOffset(
                trial.primaryOffset,
                trial2.edits,
                trial.primaryFile,
              );
              const calleeSpan2 = callableAt(
                trial2.next,
                trial.primaryFile,
                calleeOffset2,
              );
              if (
                calleeSpan2 !== undefined &&
                hasErrorInCallable(
                  entry,
                  trial2.next,
                  after2,
                  trial.primaryFile,
                  calleeSpan2!,
                )
              )
                continue;
              const followKey = errorKey(
                entry,
                trial.next.get(entry) ?? entryOrig,
                follow,
                trialLines,
              );
              let acceptPair =
                after2.length < errors.length &&
                (after2.length === 0 ||
                  (calleeSpan2 !== undefined &&
                    borrowSafeWithoutClone(
                      entry,
                      open,
                      errors,
                      trial2.next,
                      after2,
                    )));
              if (
                !acceptPair &&
                after2.length === errors.length &&
                calleeSpan2 !== undefined &&
                !hasErrorKey(entry, trial2.next, after2, followKey)
              ) {
                if (!cloneChecked) {
                  cloneChecked = true;
                  for (const cf of err.fixes) {
                    if (cf.kind !== "clone") continue;
                    const ct = applyFixCandidate(
                      entry,
                      root,
                      open,
                      err.sources,
                      cf,
                      roundLines,
                    );
                    if (ct !== undefined) {
                      cloneErrors = checkBuffers(
                        session,
                        entry,
                        manifest,
                        ct.next,
                        editing,
                      );
                      cloneOpen = ct.next;
                    }
                    break;
                  }
                }
                acceptPair =
                  cloneOpen !== undefined && cloneErrors !== undefined
                    ? borrowSafeWithClone(
                        entry,
                        open,
                        errors,
                        trial2.next,
                        after2,
                        cloneOpen!,
                        cloneErrors!,
                      )
                    : borrowSafeWithoutClone(
                        entry,
                        open,
                        errors,
                        trial2.next,
                        after2,
                      );
              }
              if (acceptPair) {
                seen.add(sig2);
                commitMap(open, originals, trial2.next);
                applied.push({
                  file: trial.primaryFile,
                  line: trial.primaryLine,
                  kind: candidate.kind,
                  message: candidate.message,
                });
                applied.push({
                  file: trial2.primaryFile,
                  line: trial2.primaryLine,
                  kind: ffix.kind,
                  message: ffix.message,
                });
                nextErrors = after2;
                paired = true;
                break;
              }
            }
          }
        }
      }

      // 2. Try adding or extending a `throws` clause; reject and report if callers fail.
      if (
        nextErrors === undefined &&
        err.code === "E0602" &&
        isFixableThrowsKey(err.key)
      ) {
        const tc = throwsCandidate(
          entry,
          entrySrc,
          root,
          open,
          err,
          roundLines,
        );
        if (tc !== undefined) {
          const trialNext = applyFileEdits(open, [
            {
              path: tc!.edit.path.clone(),
              start: tc!.edit.start,
              end: tc!.edit.end,
              text: tc!.edit.text.clone(),
            },
          ]);
          if (trialNext !== undefined) {
            const sig = stateSignature(trialNext!);
            if (!seen.has(sig)) {
              const after = checkBuffers(
                session,
                entry,
                manifest,
                trialNext!,
                editing,
              );
              const targetGone = !hasErrorKey(entry, trialNext!, after, key);
              const trialSrc =
                trialNext!.get(entry) ?? readFileSync(entry, "utf8");
              let beforeTags = new Set<string>();
              for (const be of errors)
                beforeTags.add(errorTag(entry, entrySrc, be));
              const shiftedEnd = tc!.holderEnd + tc!.edit.text.length;
              let brokenCallers: string[] = [];
              let hasUnexpected = false;
              let firstUnexpected: string | undefined = undefined;
              let afterLines = new Lines();
              for (const ae of after) {
                if (beforeTags.has(errorTag(entry, trialSrc, ae))) continue;
                const loc = errorFileAndOffset(entry, trialSrc, ae, afterLines);
                const insideHolder =
                  loc !== undefined &&
                  loc!.path === tc!.edit.path &&
                  loc!.offset >= tc!.holderStart &&
                  loc!.offset <= shiftedEnd;
                if (ae.code === "E0602" && !insideHolder) {
                  const callerWho = whoOfThrowsError(ae);
                  if (callerWho !== "" && !brokenCallers.includes(callerWho))
                    brokenCallers.push(callerWho);
                  else if (callerWho === "") hasUnexpected = true;
                } else if (ae.code !== "E0602" || !insideHolder) {
                  hasUnexpected = true;
                  if (firstUnexpected === undefined)
                    firstUnexpected = shown(ae.message, ae.names);
                }
              }
              if (brokenCallers.length > 0) {
                const skipKey = `${tc!.edit.path}:${tc!.line}:${tc!.who}:${tc!.errType}`;
                if (!skippedKeys.has(skipKey)) {
                  skippedKeys.add(skipKey);
                  const whoFails =
                    brokenCallers.length === 1
                      ? `${brokenCallers[0]!} would fail to handle it`
                      : `${brokenCallers[0]!} and ${brokenCallers.length - 1} more would fail to handle it`;
                  skipped.push({
                    file: tc!.edit.path,
                    line: tc!.line,
                    kind: "throws",
                    message: `${tc!.message} skipped because ${whoFails}`,
                  });
                }
              } else if (
                targetGone &&
                after.length < errors.length &&
                !hasUnexpected
              ) {
                seen.add(sig);
                commitMap(open, originals, trialNext!);
                applied.push({
                  file: tc!.edit.path,
                  line: tc!.line,
                  kind: "throws",
                  message: tc!.message,
                });
                nextErrors = after;
              } else if (firstUnexpected !== undefined) {
                const skipKey = `${tc!.edit.path}:${tc!.line}:${tc!.who}:${tc!.errType}`;
                if (!skippedKeys.has(skipKey)) {
                  skippedKeys.add(skipKey);
                  skipped.push({
                    file: tc!.edit.path,
                    line: tc!.line,
                    kind: "throws",
                    message: `${tc!.message} skipped: ${firstUnexpected!}`,
                  });
                }
              }
            }
          }
        }
      }

      // 3. Try missing-import fixes attached to the diagnostic.
      for (
        let ii: usize = 0;
        ii < importCandidates.length && nextErrors === undefined;
        ii++
      ) {
        const candidate: Ref<Fix> = importCandidates[ii]!;
        const trial = applyFixCandidate(
          entry,
          root,
          open,
          err.sources,
          candidate,
          roundLines,
        );
        if (trial === undefined) continue;
        const sig = stateSignature(trial.next);
        if (seen.has(sig)) continue;
        const after = checkBuffers(
          session,
          entry,
          manifest,
          trial.next,
          editing,
        );
        const targetGone = !hasErrorKey(entry, trial.next, after, key);
        if (!targetGone) continue;
        const cleanDrop =
          after.length < errors.length &&
          noNewErrors(entry, open, errors, trial.next, after);
        let unblockedNext = false;
        if (!cleanDrop && after.length === errors.length) {
          const importLen: usize =
            candidate.edits.length > 0 && candidate.edits[0]!.text.length > 0
              ? candidate.edits[0]!.text.length
              : 1;
          const badImport = hasOverlappingNewError(
            entry,
            open,
            errors,
            trial.next,
            after,
            trial.primaryFile,
            trial.primaryOffset,
            trial.primaryOffset + importLen,
          );
          const origLoc = errorFileAndOffset(entry, entrySrc, err, roundLines);
          let badUse = false;
          if (origLoc !== undefined) {
            const errLen: usize = err.end > err.start ? err.end - err.start : 1;
            const sStart = shiftedOffset(
              origLoc!.offset,
              trial.edits,
              origLoc!.path,
            );
            badUse = hasOverlappingNewError(
              entry,
              open,
              errors,
              trial.next,
              after,
              origLoc!.path,
              sStart,
              sStart + errLen,
            );
          }
          unblockedNext = !badImport && !badUse;
        }
        if (cleanDrop || unblockedNext) {
          seen.add(sig);
          commitMap(open, originals, trial.next);
          applied.push({
            file: trial.primaryFile,
            line: trial.primaryLine,
            kind: candidate.kind,
            message: candidate.message,
          });
          nextErrors = after;
          break;
        }
      }
    }
    if (nextErrors === undefined) {
      stoppedImproving = true;
      break;
    }
    errors = nextErrors!;
  }
  const hitLimit = errors.length > 0 && !stoppedImproving;

  // Once there are no compile errors, apply machine-applicable fixes attached to warnings
  // (such as hidden deep-copy warnings), verifying each trial compiles with 0 errors and removes
  // the warning.
  if (errors.length === 0 && applied.length < maxSteps) {
    let checked = checkBuffersWithWarnings(
      session,
      entry,
      manifest,
      open,
      editing,
    );
    let warnings = checked.warnings;
    let sources = checked.sources;
    for (
      let round: usize = 0;
      round < maxSteps && applied.length < maxSteps && warnings.length > 0;
      round++
    ) {
      let nextWarnings: CompileError[] | undefined = undefined;
      let nextSources: Source[] | undefined = undefined;
      const entrySrc = open.get(entry) ?? entryOrig;
      let roundLines = new Lines();
      for (
        let wi: usize = 0;
        wi < warnings.length && nextWarnings === undefined;
        wi++
      ) {
        const warn: Ref<CompileError> = warnings[wi]!;
        if (warn.fixes.length === 0) continue;
        const key = errorKey(entry, entrySrc, warn, roundLines);
        for (
          let fi: usize = 0;
          fi < warn.fixes.length && nextWarnings === undefined;
          fi++
        ) {
          const candidate: Ref<Fix> = warn.fixes[fi]!;
          if (candidate.manual === true) continue;
          const trial = applyFixCandidate(
            entry,
            root,
            open,
            sources,
            candidate,
            roundLines,
          );
          if (trial === undefined) continue;
          const sig = stateSignature(trial.next);
          if (seen.has(sig)) continue;
          const after = checkBuffersWithWarnings(
            session,
            entry,
            manifest,
            trial.next,
            editing,
          );
          if (after.errors.length > 0) continue;
          if (hasErrorKey(entry, trial.next, after.warnings, key)) continue;
          if (after.warnings.length > warnings.length) continue;
          seen.add(sig);
          commitMap(open, originals, trial.next);
          applied.push({
            file: trial.primaryFile,
            line: trial.primaryLine,
            kind: candidate.kind,
            message: candidate.message,
          });
          nextWarnings = after.warnings;
          nextSources = after.sources;
        }
      }
      if (nextWarnings === undefined) break;
      warnings = nextWarnings!;
      sources = nextSources!;
    }
  }

  let edited = new Map<string, string>();
  for (const [path, text] of open) {
    const orig = originals.get(path);
    if (orig !== undefined && orig !== text) edited.set(path, text);
  }
  return { applied, skipped, remaining: errors, edited, originals, hitLimit };
}

// Formats a relative file display path for CLI output.
export function displayFixPath(path: string, cwd: string): string {
  let base: string;
  try {
    base = realpathSync(cwd);
  } catch (_e) {
    base = cwd;
  }
  const rel = relative(base, path);
  return rel !== "" ? rel : path;
}

const CLONE_SUFFIX = /^\s*\??\.\s*clone\s*\(\s*\)$/;

type CloneCandidate = {
  edit: FileEdit;
  line: usize;
  message: string;
};

type RawCallerClone = {
  cut: usize;
  end: usize;
  exprName: string;
};

type ParamCandidate = {
  kind: "byValue" | "mutToRef";
  file: string;
  start: usize;
  end: usize;
  line: usize;
  fnName: string;
  paramName: string;
  typeText: string;
  changed: boolean;
  callerClones: CloneCandidate[];
};

type CloneScan = {
  errors: CompileError[];
  clones: CloneCandidate[];
  params: ParamCandidate[];
};

// Applies a list of file-local edits onto a copy of `open`, rejecting overlaps or syntax errors.
/** @throws {IoError} */
function applyFileEdits(
  open: Ref<Map<string, string>>,
  edits: Ref<FileEdit[]>,
): Map<string, string> | undefined {
  if (edits.length === 0) return copyMap(open);
  let byFile = new Map<string, FileEdit[]>();
  for (const ed of edits) {
    const copy: FileEdit = {
      path: ed.path.clone(),
      start: ed.start,
      end: ed.end,
      text: ed.text.clone(),
    };
    const existing = byFile.get(ed.path);
    if (existing === undefined) byFile.set(ed.path.clone(), [copy]);
    else {
      let list: FileEdit[] = existing;
      list.push(copy);
      byFile.set(ed.path.clone(), list);
    }
  }
  let next = copyMap(open);
  for (const [path, rawEdits] of byFile) {
    let sorted = [...rawEdits];
    sorted.sort((a, b) =>
      a.start !== b.start
        ? (b.start as i64) - (a.start as i64)
        : (b.end as i64) - (a.end as i64),
    );
    for (let i: usize = 1; i < sorted.length; i++) {
      if (sorted[i]!.end > sorted[i - 1]!.start) return undefined;
    }
    let text = next.get(path) ?? readFileSync(path, "utf8");
    for (const ed of sorted) {
      text =
        text.slice(0, ed.start as i64) + ed.text + text.slice(ed.end as i64);
    }
    try {
      parse(text, { last: 0 });
    } catch (_e) {
      return undefined;
    }
    next.set(path, text);
  }
  return next;
}

// Checks `open` with ownership tracking enabled and extracts:
// 1. needless `.clone()` sites (whole-variable and loop-head clones), and
// 2. non-exported non-Copy by-value (or unneeded `Mut<T>`) parameters along with their callers'
//    `.clone()` arguments.
/** @throws {Error | IoError} */
function scanForClones(
  session: Mut<Session>,
  entry: string,
  manifest: string | undefined,
  projectRoot: string,
  open: Ref<Map<string, string>>,
  editing: boolean,
): CloneScan {
  let looked: string[] = [];
  let queries = new Queries(entry, manifest, copyMap(open), editing);
  let trial = cachedSession();
  trial.checkCache = false;
  trial.std = {
    kept: session.std.kept.clone(),
    times: session.std.times.clone(),
    parses: session.std.parses,
    last: session.std.last,
  };
  trial.ownership = {
    clones: new Map<usize, CloneSite>(),
    loops: new Map<usize, CloneSite>(),
    params: new Map<usize, usize>(),
    needed: new Set<usize>(),
    changed: new Set<LocalId>(),
  };
  try {
    let made = queries.checked(trial, looked, undefined);
    session.std = {
      kept: made.checked.tables.session.std.kept.splice(0),
      times: made.checked.tables.session.std.times.splice(0),
      parses: made.checked.tables.session.std.parses,
      last: made.checked.tables.session.std.last,
    };
    let sources: Source[] = [];
    for (const s of made.loaded.sources)
      sources.push({ base: s.base, src: s.src, file: s.file });
    const entrySrc = open.get(entry) ?? readFileSync(entry, "utf8");
    let lines = new Lines();

    let clones: CloneCandidate[] = [];
    let seenCloneEdits = new Set<string>();
    const lint: Ref<OwnershipLint | undefined> =
      made.checked.tables.session.ownership;
    if (lint !== undefined) {
      for (const [start, site] of lint.clones) {
        if (lint.needed.has(start)) continue;
        const resolved = resolveFileEdit(
          entry,
          entrySrc,
          projectRoot,
          open,
          sources,
          site.cut,
          site.end,
          "",
          "clone",
        );
        if (resolved === undefined) continue;
        const cur =
          open.get(resolved.path) ?? readFileSync(resolved.path, "utf8");
        if (
          !CLONE_SUFFIX.test(
            cur.slice(resolved.start as i64, resolved.end as i64),
          )
        )
          continue;
        const key = `${resolved.path}:${resolved.start}:${resolved.end}`;
        if (seenCloneEdits.has(key)) continue;
        seenCloneEdits.add(key);
        const line = lines.locate(resolved.path, cur, resolved.start).line;
        clones.push({
          edit: resolved,
          line,
          message: `remove needless '.clone()' on '${site.name}'`,
        });
      }
      for (const [_start, site] of lint.loops) {
        const resolved = resolveFileEdit(
          entry,
          entrySrc,
          projectRoot,
          open,
          sources,
          site.cut,
          site.end,
          "",
          "clone",
        );
        if (resolved === undefined) continue;
        const cur =
          open.get(resolved.path) ?? readFileSync(resolved.path, "utf8");
        if (
          !CLONE_SUFFIX.test(
            cur.slice(resolved.start as i64, resolved.end as i64),
          )
        )
          continue;
        const key = `${resolved.path}:${resolved.start}:${resolved.end}`;
        if (seenCloneEdits.has(key)) continue;
        seenCloneEdits.add(key);
        const line = lines.locate(resolved.path, cur, resolved.start).line;
        clones.push({
          edit: resolved,
          line,
          message: `remove needless '.clone()' in loop over '${site.name}'`,
        });
      }
    }
    clones.sort((a, b) =>
      a.edit.path !== b.edit.path
        ? a.edit.path < b.edit.path
          ? -1
          : 1
        : (a.edit.start as i64) - (b.edit.start as i64),
    );

    // Group non-exported project function/method instances by BodyId.
    const tables: Ref<Tables> = made.checked.tables;
    const arenas: Ref<Arenas> = tables.arenas;
    let bodyInstances = new Map<BodyId, InstanceId[]>();
    for (const instId of made.checked.instances) {
      const inst = arenas.instanceOf(instId);
      const body = bodyOf(arenas, inst);
      if (
        body.start >= STD_BASE ||
        tables.generated.has(body) ||
        body.foreign === true ||
        body.js !== undefined ||
        body.rust !== undefined ||
        body.probe === true ||
        body.weak === true ||
        body.comptime !== undefined ||
        body.accessor === true ||
        body.closure !== undefined ||
        body.exported === true ||
        body.name === "main" ||
        (body.self !== undefined && body.self.constructor === true)
      )
        continue;
      const existing = bodyInstances.get(body.bodyId);
      if (existing === undefined) bodyInstances.set(body.bodyId, [instId]);
      else {
        let list: InstanceId[] = existing;
        list.push(instId);
        bodyInstances.set(body.bodyId, list);
      }
    }

    // Collect caller `.clone()` arguments for every candidate body and parameter index.
    let callerClonesByParam = new Map<string, RawCallerClone[]>();
    if (bodyInstances.size > 0) {
      for (const instId of made.checked.instances) {
        const inst = arenas.instanceOf(instId);
        const body = bodyOf(arenas, inst);
        if (body.start >= STD_BASE || tables.generated.has(body)) continue;
        walk({ of: "stmts", node: statementsOf(arenas, inst) }, (n) => {
          if (n.of !== "expr" || n.node.kind !== "call") return;
          const callExpr = n.node;
          const calleeId = inst.calls.get(callExpr);
          if (calleeId === undefined) return;
          const calleeBodyId = arenas.instanceOf(calleeId).body;
          if (!bodyInstances.has(calleeBodyId)) return;
          for (let ai: usize = 0; ai < callExpr.args.length; ai++) {
            const arg: Ref<Expr> = callExpr.args[ai]!;
            if (
              arg.start >= STD_BASE ||
              arg.kind !== "call" ||
              arg.args.length > 0 ||
              arg.optional ||
              arg.callee.kind !== "member" ||
              arg.callee.name !== "clone" ||
              arg.callee.optional
            )
              continue;
            const k = `${calleeBodyId}:${ai}`;
            const exprName =
              arg.callee.object.kind === "ident" ? arg.callee.object.name : "";
            const raw: RawCallerClone = {
              cut: arg.callee.object.end,
              end: arg.end,
              exprName,
            };
            const list = callerClonesByParam.get(k);
            if (list === undefined) callerClonesByParam.set(k, [raw]);
            else {
              let nextList: RawCallerClone[] = list;
              nextList.push(raw);
              callerClonesByParam.set(k, nextList);
            }
          }
        });
      }
    }

    let params: ParamCandidate[] = [];
    for (const [bodyId, instIds] of bodyInstances) {
      const body = bodyOf(arenas, arenas.instanceOf(instIds[0]!));
      let hasThis = false;
      if (body.params.length > 0) {
        const firstPat: Ref<Pattern> = body.params[0]!.pattern;
        hasThis = firstPat.kind === "ident" && firstPat.name === "this";
      }
      for (let pi: usize = 0; pi < body.params.length; pi++) {
        if (pi === 0 && hasThis) continue;
        const p: Ref<Param> = body.params[pi]!;
        if (
          p.pattern.kind !== "ident" ||
          p.rest ||
          p.type === undefined ||
          p.start >= STD_BASE
        )
          continue;
        const written: Ref<TypeNode> = p.type!;
        const resolved = resolveFileEdit(
          entry,
          entrySrc,
          projectRoot,
          open,
          sources,
          written.start,
          written.end,
          "",
          "borrow",
        );
        if (resolved === undefined) continue;
        const cur =
          open.get(resolved.path) ?? readFileSync(resolved.path, "utf8");
        const typeText = cur.slice(resolved.start as i64, resolved.end as i64);
        const line = lines.locate(resolved.path, cur, resolved.start).line;

        if (typeText.startsWith("Mut<")) {
          if (
            lint !== undefined &&
            lint.params.has(written.start) &&
            !lint.needed.has(written.start)
          ) {
            params.push({
              kind: "mutToRef",
              file: resolved.path,
              start: resolved.start,
              end: resolved.start + 3,
              line,
              fnName: body.name.clone(),
              paramName: p.pattern.name.clone(),
              typeText,
              changed: false,
              callerClones: [],
            });
          }
          continue;
        }
        if (typeText.startsWith("Ref<") || typeText.startsWith("Own<"))
          continue;

        let anyNonCopy = false;
        let anyChanged = false;
        for (const iid of instIds) {
          const inst = arenas.instanceOf(iid);
          const lid = inst.locals.get(p);
          if (lid === undefined) continue;
          const lt = arenas.localOf(lid).type;
          const rec = tables.typing.recOf(lt);
          const inner = rec !== undefined && rec.kind === "ref" ? rec.to : lt;
          if (!tables.typing.isCopy(inner)) anyNonCopy = true;
          if (lint !== undefined && lint.changed.has(lid)) anyChanged = true;
        }
        if (!anyNonCopy) continue;

        const argIdx = hasThis ? pi - 1 : pi;
        const rawCalls = callerClonesByParam.get(`${bodyId}:${argIdx}`);
        let callerClones: CloneCandidate[] = [];
        if (rawCalls !== undefined) {
          let seenCall = new Set<string>();
          for (const rc of rawCalls) {
            const cEdit = resolveFileEdit(
              entry,
              entrySrc,
              projectRoot,
              open,
              sources,
              rc.cut,
              rc.end,
              "",
              "clone",
            );
            if (cEdit === undefined) continue;
            const cCur =
              open.get(cEdit.path) ?? readFileSync(cEdit.path, "utf8");
            if (
              !CLONE_SUFFIX.test(
                cCur.slice(cEdit.start as i64, cEdit.end as i64),
              )
            )
              continue;
            const ck = `${cEdit.path}:${cEdit.start}:${cEdit.end}`;
            if (seenCall.has(ck)) continue;
            seenCall.add(ck);
            const cLine = lines.locate(cEdit.path, cCur, cEdit.start).line;
            const label =
              rc.exprName !== ""
                ? `remove needless '.clone()' on '${rc.exprName}' at call to '${body.name}'`
                : `remove needless '.clone()' at call to '${body.name}'`;
            callerClones.push({ edit: cEdit, line: cLine, message: label });
          }
          callerClones.sort((a, b) =>
            a.edit.path !== b.edit.path
              ? a.edit.path < b.edit.path
                ? -1
                : 1
              : (a.edit.start as i64) - (b.edit.start as i64),
          );
        }

        params.push({
          kind: "byValue",
          file: resolved.path,
          start: resolved.start,
          end: resolved.end,
          line,
          fnName: body.name.clone(),
          paramName: p.pattern.name.clone(),
          typeText,
          changed: anyChanged,
          callerClones,
        });
      }
    }
    params.sort((a, b) =>
      a.file !== b.file
        ? a.file < b.file
          ? -1
          : 1
        : (a.start as i64) - (b.start as i64),
    );

    return { errors: [], clones, params };
  } catch (e) {
    if (e instanceof CompileError)
      return { errors: flattenErrors(e), clones: [], params: [] };
    throw e;
  }
}

// Confirms a batch of clone-removal candidates via trial checking, bisecting on failure so only
// rewrites that leave a cleanly checking program are applied.
/** @throws {Error | IoError} */
function confirmCloneBatch(
  session: Mut<Session>,
  entry: string,
  manifest: string | undefined,
  editing: boolean,
  open: Mut<Map<string, string>>,
  originals: Mut<Map<string, string>>,
  candidates: Ref<CloneCandidate[]>,
): CloneCandidate[] {
  if (candidates.length === 0) return [];
  let edits: FileEdit[] = [];
  for (const c of candidates) {
    edits.push({
      path: c.edit.path.clone(),
      start: c.edit.start,
      end: c.edit.end,
      text: c.edit.text.clone(),
    });
  }
  const trial = applyFileEdits(open, edits);
  if (trial !== undefined) {
    const errs = checkBuffers(session, entry, manifest, trial, editing);
    if (errs.length === 0) {
      commitMap(open, originals, trial);
      let kept: CloneCandidate[] = [];
      for (const c of candidates) {
        kept.push({
          edit: {
            path: c.edit.path.clone(),
            start: c.edit.start,
            end: c.edit.end,
            text: c.edit.text.clone(),
          },
          line: c.line,
          message: c.message.clone(),
        });
      }
      return kept;
    }
  }
  if (candidates.length === 1) return [];
  const mid = candidates.length >> 1;
  let leftIn: CloneCandidate[] = [];
  let rightIn: CloneCandidate[] = [];
  for (let i: usize = 0; i < candidates.length; i++) {
    const c: Ref<CloneCandidate> = candidates[i]!;
    const copy: CloneCandidate = {
      edit: {
        path: c.edit.path.clone(),
        start: c.edit.start,
        end: c.edit.end,
        text: c.edit.text.clone(),
      },
      line: c.line,
      message: c.message.clone(),
    };
    if (i < mid) leftIn.push(copy);
    else rightIn.push(copy);
  }
  const left = confirmCloneBatch(
    session,
    entry,
    manifest,
    editing,
    open,
    originals,
    leftIn,
  );
  if (left.length > 0) {
    let leftEdits: FileEdit[] = [];
    for (const l of left) {
      leftEdits.push({
        path: l.edit.path.clone(),
        start: l.edit.start,
        end: l.edit.end,
        text: l.edit.text.clone(),
      });
    }
    for (let i: usize = 0; i < rightIn.length; i++) {
      const r: Ref<CloneCandidate> = rightIn[i]!;
      const ns = shiftedOffset(r.edit.start, leftEdits, r.edit.path);
      const ne = shiftedOffset(r.edit.end, leftEdits, r.edit.path);
      rightIn[i]!.edit.start = ns;
      rightIn[i]!.edit.end = ne;
    }
  }
  const right = confirmCloneBatch(
    session,
    entry,
    manifest,
    editing,
    open,
    originals,
    rightIn,
  );
  return left.concat(right);
}

// Removes needless `.clone()` calls and narrows by-value (or unneeded `Mut<T>`) parameters to
// `Ref<T>` or `Mut<T>`, rippling caller `.clone()` removals for `Ref<T>` parameters. Every rewrite
// is verified against the full type and move checker before being kept.
/** @throws {Error | IoError} */
export function fixClones(
  entryFile: string,
  manifest: string | undefined,
  projectRoot: string,
): FixReport {
  const entry = realpathSync(resolve(entryFile));
  const root = realpathSync(resolve(projectRoot));
  let open = new Map<string, string>();
  let originals = new Map<string, string>();
  const entryOrig = readFileSync(entry, "utf8");
  originals.set(entry, entryOrig);
  open.set(entry, entryOrig);

  let session = cachedSession();
  session.checkCache = false;
  let editing = false;
  let initialErrors = checkBuffers(session, entry, manifest, open, editing);
  if (
    initialErrors.length === 1 &&
    initialErrors[0]!.code === "E0405" &&
    initialErrors[0]!.start === 0 &&
    initialErrors[0]!.end === 0
  ) {
    editing = true;
    initialErrors = checkBuffers(session, entry, manifest, open, editing);
  }
  if (initialErrors.length > 0) {
    let emptyApplied: AppliedFix[] = [];
    let emptySkipped: SkippedFix[] = [];
    return {
      applied: emptyApplied,
      skipped: emptySkipped,
      remaining: initialErrors,
      edited: new Map<string, string>(),
      originals,
      hitLimit: false,
    };
  }

  let seen = new Set<string>();
  seen.add(stateSignature(open));
  let applied: AppliedFix[] = [];

  for (let round: usize = 0; round < MAX_ROUNDS; round++) {
    // Pass 1: remove needless `.clone()` calls until fixpoint.
    for (let cloneRound: usize = 0; cloneRound < MAX_ROUNDS; cloneRound++) {
      const scan = scanForClones(session, entry, manifest, root, open, editing);
      if (scan.errors.length > 0 || scan.clones.length === 0) break;
      const beforeSig = stateSignature(open);
      const kept = confirmCloneBatch(
        session,
        entry,
        manifest,
        editing,
        open,
        originals,
        scan.clones,
      );
      const afterSig = stateSignature(open);
      if (kept.length === 0 || afterSig === beforeSig) break;
      seen.add(afterSig);
      for (const k of kept) {
        applied.push({
          file: k.edit.path,
          line: k.line,
          kind: "clone",
          message: k.message,
        });
      }
    }

    // Pass 2: narrow parameter modes (`Ref<T>` for read-only, `Mut<T>` for in-place mutating)
    // and ripple `.clone()` removals at callers of read-only parameters.
    const scan = scanForClones(session, entry, manifest, root, open, editing);
    if (scan.errors.length > 0 || scan.params.length === 0) break;
    let progressed = false;

    for (const cand of scan.params) {
      if (cand.kind === "mutToRef") {
        const paramEdit: FileEdit = {
          path: cand.file.clone(),
          start: cand.start,
          end: cand.end,
          text: "Ref",
        };
        const trial = applyFileEdits(open, [paramEdit]);
        if (trial === undefined) continue;
        const sig = stateSignature(trial);
        if (seen.has(sig)) continue;
        if (checkBuffers(session, entry, manifest, trial, editing).length > 0)
          continue;
        seen.add(sig);
        commitMap(open, originals, trial);
        applied.push({
          file: cand.file.clone(),
          line: cand.line,
          kind: "borrow",
          message: `narrow parameter '${cand.paramName}' of '${cand.fnName}' from 'Mut' to 'Ref'`,
        });
        progressed = true;
        break;
      }

      if (!cand.changed) {
        const paramEdit: FileEdit = {
          path: cand.file.clone(),
          start: cand.start,
          end: cand.end,
          text: `Ref<${cand.typeText}>`,
        };
        let combined: FileEdit[] = [
          {
            path: paramEdit.path.clone(),
            start: paramEdit.start,
            end: paramEdit.end,
            text: paramEdit.text.clone(),
          },
        ];
        for (const cc of cand.callerClones) {
          combined.push({
            path: cc.edit.path.clone(),
            start: cc.edit.start,
            end: cc.edit.end,
            text: cc.edit.text.clone(),
          });
        }
        const trialBoth = applyFileEdits(open, combined);
        if (trialBoth !== undefined) {
          const sig = stateSignature(trialBoth);
          if (
            !seen.has(sig) &&
            checkBuffers(session, entry, manifest, trialBoth, editing)
              .length === 0
          ) {
            seen.add(sig);
            commitMap(open, originals, trialBoth);
            applied.push({
              file: cand.file.clone(),
              line: cand.line,
              kind: "borrow",
              message: `narrow parameter '${cand.paramName}' of '${cand.fnName}' to 'Ref<${cand.typeText}>'`,
            });
            for (const cc of cand.callerClones) {
              applied.push({
                file: cc.edit.path.clone(),
                line: cc.line,
                kind: "clone",
                message: cc.message.clone(),
              });
            }
            progressed = true;
            break;
          }
        }
        // If bundling all caller clones failed, try narrowing the parameter alone, then bisect
        // caller clone removals on top of it.
        if (cand.callerClones.length > 0) {
          const trialParam = applyFileEdits(open, [paramEdit]);
          if (trialParam !== undefined) {
            const sig = stateSignature(trialParam);
            if (
              !seen.has(sig) &&
              checkBuffers(session, entry, manifest, trialParam, editing)
                .length === 0
            ) {
              seen.add(sig);
              commitMap(open, originals, trialParam);
              applied.push({
                file: cand.file.clone(),
                line: cand.line,
                kind: "borrow",
                message: `narrow parameter '${cand.paramName}' of '${cand.fnName}' to 'Ref<${cand.typeText}>'`,
              });
              // Re-entering the outer loop will immediately run Pass 1 with fresh offsets to strip
              // any caller `.clone()` calls that became needless under `Ref<T>`.
              progressed = true;
              break;
            }
          }
        }
      } else {
        // Mutating in place: try `Mut<T>` without stripping caller `.clone()` calls (Pass 1 already
        // stripped last-use clones, so any remaining `.clone()` protects the caller's value).
        const paramEdit: FileEdit = {
          path: cand.file.clone(),
          start: cand.start,
          end: cand.end,
          text: `Mut<${cand.typeText}>`,
        };
        const trial = applyFileEdits(open, [paramEdit]);
        if (trial === undefined) continue;
        const sig = stateSignature(trial);
        if (seen.has(sig)) continue;
        if (checkBuffers(session, entry, manifest, trial, editing).length > 0)
          continue;
        seen.add(sig);
        commitMap(open, originals, trial);
        applied.push({
          file: cand.file.clone(),
          line: cand.line,
          kind: "mut",
          message: `narrow parameter '${cand.paramName}' of '${cand.fnName}' to 'Mut<${cand.typeText}>'`,
        });
        progressed = true;
        break;
      }
    }

    if (!progressed) break;
  }

  let edited = new Map<string, string>();
  for (const [path, text] of open) {
    const orig = originals.get(path);
    if (orig !== undefined && orig !== text) edited.set(path, text);
  }
  let emptyRemaining: CompileError[] = [];
  let emptySkipped: SkippedFix[] = [];
  return {
    applied,
    skipped: emptySkipped,
    remaining: emptyRemaining,
    edited,
    originals,
    hitLimit: false,
  };
}
