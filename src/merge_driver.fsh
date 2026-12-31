// `fishc merge-driver`: a semantic 3-way merge driver for `.fsh` files.
// Merges imports by module specifier, top-level declarations by (kind, name),
// and top-level object-literal declarations by property key; formats and
// optionally checks clean merges, and falls back to git conflict markers
// inside a single conflicting body or entry.

import { spawnSync } from "std:child_process";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join, resolve } from "std:path";
import { analyze } from "./analysis.fsh";
import { newSession } from "./compilation.fsh";
import { CompileError } from "./diag.fsh";
import type { Comment } from "./lexer.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parseWithComments,
  type Declarator,
  type Expr,
  type ObjectProp,
  type Pattern,
  type PropertyName,
  type Specifier,
  type Stmt,
} from "./parser.fsh";
import { format } from "./printer.fsh";

export type MergeOptions = {
  labelOurs?: string;
  labelTheirs?: string;
  markerSize?: i64;
  formatOutput?: boolean;
  checkFile?: string;
};

export type MergeResult = {
  output: string;
  conflicts: i64;
  formatted: boolean;
  checked: boolean;
  checkError?: string;
};

type SpecifierEntry = {
  name: string;
  alias: string | undefined;
  typeOnly: boolean;
};

type ImportGroup = {
  module: string;
  defaultName: string | undefined;
  defaultTypeOnly: boolean;
  namespaceName: string | undefined;
  namespaceTypeOnly: boolean;
  sideEffect: boolean;
  named: SpecifierEntry[];
  attributesText: string | undefined;
  leadingComments: string;
  rawText: string;
  extraRaw: string[];
};

type DeclItem = {
  key: string;
  text: string;
  objParts: ObjLiteralParts | undefined;
  braced: boolean;
};

type ParsedFile = {
  header: string;
  imports: ImportGroup[];
  decls: DeclItem[];
  trailing: string;
};

type ObjEntry = {
  key: string;
  code: string;
  leadingComment: string;
  trailingComment: string;
};

type ObjLiteralParts = {
  prefix: string;
  suffix: string;
  entries: ObjEntry[];
  trailingComment: string;
};

type BracedParts = {
  header: string;
  body: string;
  footer: string;
};

function normalizeNewlines(s: string): string {
  return s.includes("\r") ? s.replace(/\r\n?/g, "\n") : s;
}

function markerLine(ch: string, size: i64, label: string): string {
  const n = size > 0 ? size : 7;
  const bar = ch.repeat(n as usize);
  return label.length > 0 ? `${bar} ${label}` : bar;
}

function conflictBlock(
  oursText: string,
  theirsText: string,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): string {
  const open = markerLine("<", markerSize, labelOurs);
  const mid = markerLine("=", markerSize, "");
  const close = markerLine(">", markerSize, labelTheirs);
  let out = `${open}\n`;
  if (oursText.length > 0) {
    out += oursText;
    if (!oursText.endsWith("\n")) out += "\n";
  }
  out += `${mid}\n`;
  if (theirsText.length > 0) {
    out += theirsText;
    if (!theirsText.endsWith("\n")) out += "\n";
  }
  out += close;
  return out;
}

// --- 3-way line merge (LCS-based diff3) ---

type EditOp = {
  baseStart: i64;
  baseEnd: i64;
  sideLines: string[];
};

function splitLines(s: string): string[] {
  if (s.length === 0) return [];
  const trimmed = s.endsWith("\n") ? s.slice(0, (s.length as i64) - 1) : s;
  return trimmed.split("\n");
}

function lcsMatches(a: Ref<string[]>, b: Ref<string[]>): [i64, i64][] {
  const n = a.length as i64;
  const m = b.length as i64;
  // Guard against quadratic blowup on very large inputs.
  if (n * m > 400000) return [];
  const cols = m + 1;
  let dp: i64[] = [];
  const total = (n + 1) * cols;
  for (let k: i64 = 0; k < total; k++) dp.push(0);
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      const idx = (i * cols + j) as usize;
      if (a[i as usize]! === b[j as usize]!) {
        dp[idx] = dp[((i + 1) * cols + (j + 1)) as usize]! + 1;
      } else {
        const down = dp[((i + 1) * cols + j) as usize]!;
        const right = dp[(i * cols + (j + 1)) as usize]!;
        dp[idx] = down >= right ? down : right;
      }
    }
  }
  let pairs: [i64, i64][] = [];
  let i: i64 = 0;
  let j: i64 = 0;
  while (i < n && j < m) {
    if (a[i as usize]! === b[j as usize]!) {
      pairs.push([i, j]);
      i++;
      j++;
    } else if (
      dp[((i + 1) * cols + j) as usize]! >= dp[(i * cols + (j + 1)) as usize]!
    ) {
      i++;
    } else {
      j++;
    }
  }
  return pairs;
}

function computeEdits(base: Ref<string[]>, side: Ref<string[]>): EditOp[] {
  const matches = lcsMatches(base, side);
  let ops: EditOp[] = [];
  let bi: i64 = 0;
  let si: i64 = 0;
  for (const pair of matches) {
    const mb = pair[0];
    const ms = pair[1];
    if (bi < mb || si < ms) {
      let lines: string[] = [];
      for (let k = si; k < ms; k++) lines.push(side[k as usize]!);
      ops.push({ baseStart: bi, baseEnd: mb, sideLines: lines });
    }
    bi = mb + 1;
    si = ms + 1;
  }
  const bn = base.length as i64;
  const sn = side.length as i64;
  if (bi < bn || si < sn) {
    let lines: string[] = [];
    for (let k = si; k < sn; k++) lines.push(side[k as usize]!);
    ops.push({ baseStart: bi, baseEnd: bn, sideLines: lines });
  }
  return ops;
}

function arraysEqual(a: Ref<string[]>, b: Ref<string[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function applyEditsToRange(
  base: Ref<string[]>,
  ops: Ref<EditOp[]>,
  start: i64,
  end: i64,
): string[] {
  let out: string[] = [];
  if (start === end) {
    for (const op of ops) {
      if (op.baseStart === start && op.baseEnd === start) {
        for (const line of op.sideLines) out.push(line);
      }
    }
    return out;
  }
  let cur = start;
  for (const op of ops) {
    if (op.baseEnd < start || op.baseStart > end) continue;
    // Boundary insertions belong to their own pure-insertion region.
    if (
      op.baseStart === op.baseEnd &&
      (op.baseStart === start || op.baseStart === end)
    )
      continue;
    while (cur < op.baseStart && cur < end) {
      out.push(base[cur as usize]!);
      cur++;
    }
    for (const line of op.sideLines) out.push(line);
    if (op.baseEnd > cur) cur = op.baseEnd;
  }
  while (cur < end) {
    out.push(base[cur as usize]!);
    cur++;
  }
  return out;
}

export function mergeLines3Way(
  baseSrc: string,
  oursSrc: string,
  theirsSrc: string,
  labelOurs: string = "ours",
  labelTheirs: string = "theirs",
  markerSize: i64 = 7,
): { output: string; conflicts: i64 } {
  if (oursSrc === theirsSrc) return { output: oursSrc, conflicts: 0 };
  if (oursSrc === baseSrc) return { output: theirsSrc, conflicts: 0 };
  if (theirsSrc === baseSrc) return { output: oursSrc, conflicts: 0 };

  const baseLines = splitLines(baseSrc);
  const oursLines = splitLines(oursSrc);
  const theirsLines = splitLines(theirsSrc);
  const trailingNewline =
    oursSrc.endsWith("\n") ||
    theirsSrc.endsWith("\n") ||
    baseSrc.endsWith("\n");

  const oursOps = computeEdits(baseLines, oursLines);
  const theirsOps = computeEdits(baseLines, theirsLines);

  // Merge overlapping edit ranges across ours and theirs into sorted regions.
  // Keep pure insertions [e, e] separate from adjacent non-empty ranges [s, e] (s < e)
  // so neither the edit nor the adjacent insertion is dropped.
  type Region = { start: i64; end: i64 };
  let raw: Region[] = [];
  for (const op of oursOps) raw.push({ start: op.baseStart, end: op.baseEnd });
  for (const op of theirsOps)
    raw.push({ start: op.baseStart, end: op.baseEnd });
  raw.sort((a, b) => (a.start !== b.start ? a.start - b.start : a.end - b.end));

  let regions: Region[] = [];
  for (const r of raw) {
    if (regions.length === 0) {
      regions.push({ start: r.start, end: r.end });
    } else {
      const lastIdx = regions.length - 1;
      const lastStart = regions[lastIdx]!.start;
      const lastEnd = regions[lastIdx]!.end;
      const overlaps =
        r.start < lastEnd ||
        (r.start === lastEnd && lastStart === lastEnd && r.start === r.end);
      if (overlaps) {
        if (r.end > lastEnd)
          regions[lastIdx] = { start: lastStart, end: r.end };
      } else {
        regions.push({ start: r.start, end: r.end });
      }
    }
  }

  let outLines: string[] = [];
  let conflicts: i64 = 0;
  let pos: i64 = 0;
  const bn = baseLines.length as i64;

  for (const reg of regions) {
    while (pos < reg.start) {
      outLines.push(baseLines[pos as usize]!);
      pos++;
    }
    let baseSlice: string[] = [];
    for (let k = reg.start; k < reg.end; k++)
      baseSlice.push(baseLines[k as usize]!);
    const oSlice = applyEditsToRange(baseLines, oursOps, reg.start, reg.end);
    const tSlice = applyEditsToRange(baseLines, theirsOps, reg.start, reg.end);

    if (arraysEqual(oSlice, tSlice)) {
      for (const l of oSlice) outLines.push(l);
    } else if (arraysEqual(oSlice, baseSlice)) {
      for (const l of tSlice) outLines.push(l);
    } else if (arraysEqual(tSlice, baseSlice)) {
      for (const l of oSlice) outLines.push(l);
    } else {
      conflicts++;
      outLines.push(markerLine("<", markerSize, labelOurs));
      for (const l of oSlice) outLines.push(l);
      outLines.push(markerLine("=", markerSize, ""));
      for (const l of tSlice) outLines.push(l);
      outLines.push(markerLine(">", markerSize, labelTheirs));
    }
    pos = reg.end;
  }

  while (pos < bn) {
    outLines.push(baseLines[pos as usize]!);
    pos++;
  }

  let text = outLines.join("\n");
  if (trailingNewline && text.length > 0 && !text.endsWith("\n")) text += "\n";
  return { output: text, conflicts };
}

// --- Source slicing and comment attachment ---

function lineStartOf(src: string, pos: usize): usize {
  let i = pos as i64;
  while (i > 0 && src.charCodeAt((i - 1) as usize) !== 10) i--;
  return i as usize;
}

function skipSemicolonAndInlineComment(src: string, end: usize): usize {
  let i = end as i64;
  const len = src.length as i64;
  while (i < len) {
    const ch = src.charCodeAt(i as usize);
    if (ch === 32 || ch === 9) {
      i++;
    } else if (ch === 59) {
      i++;
      break;
    } else {
      break;
    }
  }
  // Include a trailing single-line comment on the same line if present.
  let j = i;
  while (
    j < len &&
    (src.charCodeAt(j as usize) === 32 || src.charCodeAt(j as usize) === 9)
  )
    j++;
  if (
    j + 1 < len &&
    src.charCodeAt(j as usize) === 47 &&
    src.charCodeAt((j + 1) as usize) === 47
  ) {
    while (j < len && src.charCodeAt(j as usize) !== 10) j++;
    return j as usize;
  }
  return i as usize;
}

function hasBlankLineBetween(src: string, a: usize, b: usize): boolean {
  if (a >= b) return false;
  const gap = src.slice(a as i64, b as i64);
  let newlines: i64 = 0;
  for (let i: usize = 0; i < gap.length; i++) {
    if (gap.charCodeAt(i) === 10) newlines++;
  }
  return newlines >= 2;
}

function collectPatternNames(p: Ref<Pattern>, out: Mut<string[]>): void {
  if (p.kind === "ident") {
    out.push(p.name);
  } else if (p.kind === "object") {
    for (const prop of p.props) collectPatternNames(prop.value, out);
    if (p.rest !== undefined) collectPatternNames(p.rest!, out);
  } else if (p.kind === "array") {
    for (const el of p.elements) {
      if (el !== undefined) collectPatternNames(el!, out);
    }
    if (p.rest !== undefined) collectPatternNames(p.rest!, out);
  } else if (p.kind === "default") {
    collectPatternNames(p.target, out);
  } else if (p.kind === "typed") {
    collectPatternNames(p.target, out);
  } else if (p.kind === "at") {
    collectPatternNames(p.target, out);
    collectPatternNames(p.pattern, out);
  }
}

function declKeyOf(stmt: Ref<Stmt>, src: string): string {
  if (stmt.kind === "export") return declKeyOf(stmt.body, src);
  if (stmt.kind === "declare") return `declare:${declKeyOf(stmt.body, src)}`;
  if (stmt.kind === "function") return `function:${stmt.name}`;
  if (stmt.kind === "class")
    return stmt.name !== undefined ? `class:${stmt.name}` : "unnamed:class";
  if (stmt.kind === "interface") return `interface:${stmt.name}`;
  if (stmt.kind === "typeAlias") return `type:${stmt.name}`;
  if (stmt.kind === "enum") return `enum:${stmt.name}`;
  if (stmt.kind === "namespace") return `namespace:${stmt.name}`;
  if (stmt.kind === "let") {
    if (stmt.declarations.length === 1) {
      const target: Ref<Pattern> = stmt.declarations[0]!.target;
      if (target.kind === "ident") return `var:${target.name}`;
    }
    let names: string[] = [];
    for (const d of stmt.declarations) collectPatternNames(d.target, names);
    if (names.length > 0) {
      names.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
      return `let:${names.join(",")}`;
    }
    return "unnamed:let";
  }
  if (stmt.kind === "exportDefault") return "exportDefault:default";
  if (stmt.kind === "exportNamed")
    return `exportNamed:${stmt.module ?? "local"}`;
  if (stmt.kind === "exportAll") return `exportAll:${stmt.module}`;
  if (stmt.kind === "expr") {
    const e: Ref<Expr> = stmt.expr;
    if (
      e.kind === "call" &&
      e.callee.kind === "ident" &&
      e.args.length >= 1 &&
      e.args[0]!.kind === "string"
    ) {
      const arg0: Ref<Expr> = e.args[0]!;
      if (arg0.kind === "string") return `call:${e.callee.name}:${arg0.value}`;
    }
  }
  return `unnamed:${stmt.kind}`;
}

function specifierKey(s: Ref<SpecifierEntry>): string {
  return s.alias !== undefined ? `${s.name} as ${s.alias}` : s.name;
}

function addImportStmt(
  groups: Mut<ImportGroup[]>,
  indexByMod: Mut<Map<string, usize>>,
  stmt: Ref<Stmt>,
  src: string,
  sliceStart: usize,
  sliceEnd: usize,
): void {
  if (stmt.kind !== "import") return;
  const mod = stmt.module;
  const raw = src.slice(sliceStart as i64, sliceEnd as i64).trim();
  const leading =
    stmt.start > sliceStart
      ? src.slice(sliceStart as i64, stmt.start as i64).trim()
      : "";
  const attrs =
    stmt.attributes !== undefined
      ? src
          .slice(stmt.attributes!.start as i64, stmt.attributes!.end as i64)
          .trim()
      : undefined;
  const isSideEffect =
    stmt.default === undefined &&
    stmt.namespace === undefined &&
    stmt.named === undefined;

  let existingIdx = indexByMod.get(mod);
  if (existingIdx === undefined) {
    let named: SpecifierEntry[] = [];
    if (stmt.named !== undefined) {
      for (const sp of stmt.named!) {
        named.push({
          name: sp.name,
          alias: sp.alias,
          typeOnly: stmt.typeOnly || sp.typeOnly,
        });
      }
    }
    const idx = groups.length;
    groups.push({
      module: mod,
      defaultName: stmt.default,
      defaultTypeOnly: stmt.default !== undefined && stmt.typeOnly,
      namespaceName: stmt.namespace,
      namespaceTypeOnly: stmt.namespace !== undefined && stmt.typeOnly,
      sideEffect: isSideEffect,
      named,
      attributesText: attrs,
      leadingComments: leading,
      rawText: raw,
      extraRaw: [],
    });
    indexByMod.set(mod, idx);
  } else {
    const idx = existingIdx!;
    groups[idx]!.rawText = `${groups[idx]!.rawText}\n${raw}`;
    if (leading.length > 0) {
      groups[idx]!.leadingComments =
        groups[idx]!.leadingComments.length > 0
          ? `${groups[idx]!.leadingComments}\n${leading}`
          : leading;
    }
    if (attrs !== undefined) {
      if (groups[idx]!.attributesText === undefined) {
        groups[idx]!.attributesText = attrs;
      } else if (groups[idx]!.attributesText! !== attrs!) {
        groups[idx]!.extraRaw.push(raw);
        return;
      }
    }
    if (stmt.default !== undefined) {
      if (groups[idx]!.defaultName === undefined) {
        groups[idx]!.defaultName = stmt.default;
        groups[idx]!.defaultTypeOnly = stmt.typeOnly;
      } else if (groups[idx]!.defaultName! === stmt.default!) {
        groups[idx]!.defaultTypeOnly =
          groups[idx]!.defaultTypeOnly && stmt.typeOnly;
      } else {
        groups[idx]!.extraRaw.push(raw);
        return;
      }
    }
    if (stmt.namespace !== undefined) {
      if (groups[idx]!.namespaceName === undefined) {
        groups[idx]!.namespaceName = stmt.namespace;
        groups[idx]!.namespaceTypeOnly = stmt.typeOnly;
      } else if (groups[idx]!.namespaceName! === stmt.namespace!) {
        groups[idx]!.namespaceTypeOnly =
          groups[idx]!.namespaceTypeOnly && stmt.typeOnly;
      } else {
        groups[idx]!.extraRaw.push(raw);
        return;
      }
    }
    if (isSideEffect) groups[idx]!.sideEffect = true;
    if (stmt.named !== undefined) {
      let seen = new Map<string, usize>();
      for (let j: usize = 0; j < groups[idx]!.named.length; j++) {
        seen.set(specifierKey(groups[idx]!.named[j]!), j);
      }
      for (const sp of stmt.named!) {
        const entry: SpecifierEntry = {
          name: sp.name,
          alias: sp.alias,
          typeOnly: stmt.typeOnly || sp.typeOnly,
        };
        const k = specifierKey(entry);
        const prevIdx = seen.get(k);
        if (prevIdx === undefined) {
          seen.set(k, groups[idx]!.named.length);
          groups[idx]!.named.push(entry);
        } else if (!entry.typeOnly) {
          // Value import subsumes a duplicate type-only import of the same specifier.
          groups[idx]!.named[prevIdx!]!.typeOnly = false;
        }
      }
    }
  }
}

function parseFileItems(src: string): ParsedFile | undefined {
  let ids: Ids = { last: 0 };
  let stmts: Stmt[] = [];
  let comments: Comment[] = [];
  try {
    const parsed = parseWithComments(src, ids);
    stmts = parsed.program;
    comments = parsed.comments;
  } catch {
    return undefined;
  }

  let header = "";
  let imports: ImportGroup[] = [];
  let importIndex = new Map<string, usize>();
  let decls: DeclItem[] = [];
  let keyCounts = new Map<string, i64>();

  let prevEnd: usize = 0;
  for (let i: usize = 0; i < stmts.length; i++) {
    const stmt: Ref<Stmt> = stmts[i]!;
    // Find comments between prevEnd and stmt.start.
    let between: { start: usize; end: usize }[] = [];
    for (const c of comments) {
      if (c.start >= prevEnd && c.end <= stmt.start) {
        between.push({ start: c.start, end: c.end });
      }
    }

    let sliceStart = lineStartOf(src, stmt.start);
    if (between.length > 0) {
      if (i === 0) {
        // Split leading comments at the last blank line: comments before a blank line
        // are file header comments; comments directly above the first statement attach to it.
        let attachIdx: i64 = between.length as i64;
        let anchor = stmt.start;
        for (let k = (between.length as i64) - 1; k >= 0; k--) {
          const cStart = between[k as usize]!.start;
          const cEnd = between[k as usize]!.end;
          if (hasBlankLineBetween(src, cEnd, anchor)) break;
          attachIdx = k;
          anchor = cStart;
        }
        if (attachIdx > 0) {
          const hdrEnd = between[(attachIdx - 1) as usize]!.end;
          header = src.slice(0, hdrEnd as i64).trim();
        }
        if (attachIdx < (between.length as i64)) {
          sliceStart = lineStartOf(src, between[attachIdx as usize]!.start);
        }
      } else {
        sliceStart = lineStartOf(src, between[0]!.start);
      }
    }

    const sliceEnd = skipSemicolonAndInlineComment(src, stmt.end);
    prevEnd = sliceEnd;

    if (stmt.kind === "import") {
      addImportStmt(imports, importIndex, stmt, src, sliceStart, sliceEnd);
    } else {
      const baseKey = declKeyOf(stmt, src);
      const count = keyCounts.get(baseKey) ?? 0;
      keyCounts.set(baseKey, count + 1);
      const uniqueKey = count === 0 ? baseKey : `${baseKey}#${count}`;
      const text = src.slice(sliceStart as i64, sliceEnd as i64).trim();
      const objParts = extractObjectLiteralFromStmt(
        stmt,
        src,
        sliceStart,
        sliceEnd,
        comments,
      );
      const innerDecl = unwrapExportOrDeclare(stmt);
      const braced =
        innerDecl.kind === "function" ||
        innerDecl.kind === "class" ||
        innerDecl.kind === "interface" ||
        innerDecl.kind === "enum" ||
        innerDecl.kind === "namespace";
      decls.push({
        key: uniqueKey,
        text,
        objParts,
        braced,
      });
    }
  }

  let trailing = "";
  if (stmts.length === 0) {
    header = src.trim();
  } else {
    trailing = src.slice(prevEnd as i64).trim();
  }

  return { header, imports, decls, trailing };
}

// --- Import merging ---

function formatSpecifier(
  s: Ref<SpecifierEntry>,
  importTypeOnly: boolean,
): string {
  const prefix = !importTypeOnly && s.typeOnly ? "type " : "";
  return s.alias !== undefined
    ? `${prefix}${s.name} as ${s.alias}`
    : `${prefix}${s.name}`;
}

function renderImportGroup(g: Ref<ImportGroup>): string {
  const modLit = JSON.stringify(g.module);
  const attrSuffix =
    g.attributesText !== undefined ? ` with ${g.attributesText}` : "";

  let stmtsOut: string[] = [];

  if (
    g.defaultName === undefined &&
    g.namespaceName === undefined &&
    g.named.length === 0 &&
    g.extraRaw.length === 0
  ) {
    stmtsOut.push(`import ${modLit}${attrSuffix};`);
  } else {
    let sortedNamed: SpecifierEntry[] = [];
    for (const sp of g.named) {
      sortedNamed.push({
        name: sp.name,
        alias: sp.alias,
        typeOnly: sp.typeOnly,
      });
    }
    sortedNamed.sort((a, b) => {
      const ka = a.name.toLowerCase();
      const kb = b.name.toLowerCase();
      if (ka < kb) return -1;
      if (ka > kb) return 1;
      if (a.name < b.name) return -1;
      if (a.name > b.name) return 1;
      const aa = a.alias ?? "";
      const ab = b.alias ?? "";
      return aa < ab ? -1 : aa > ab ? 1 : 0;
    });

    let defToEmit = g.defaultName;
    // `import type Default` cannot be combined with named or namespace bindings in one statement.
    if (
      defToEmit !== undefined &&
      g.defaultTypeOnly &&
      (sortedNamed.length > 0 || g.namespaceName !== undefined)
    ) {
      stmtsOut.push(`import type ${defToEmit!} from ${modLit}${attrSuffix};`);
      defToEmit = undefined;
    }

    // `* as ns` cannot be combined with `{ ... }` in one statement; emit namespace separately.
    if (g.namespaceName !== undefined) {
      const nsTypeKw = g.namespaceTypeOnly ? "type " : "";
      if (
        defToEmit !== undefined &&
        !g.defaultTypeOnly &&
        !g.namespaceTypeOnly &&
        sortedNamed.length === 0
      ) {
        stmtsOut.push(
          `import ${defToEmit!}, * as ${g.namespaceName!} from ${modLit}${attrSuffix};`,
        );
        defToEmit = undefined;
      } else {
        stmtsOut.push(
          `import ${nsTypeKw}* as ${g.namespaceName!} from ${modLit}${attrSuffix};`,
        );
      }
    }

    if (sortedNamed.length > 0) {
      const allNamedTypeOnly = sortedNamed.every((sp) => sp.typeOnly);
      const wholeTypeOnly = defToEmit === undefined && allNamedTypeOnly;
      const specs = sortedNamed
        .map((sp) => formatSpecifier(sp, wholeTypeOnly))
        .join(", ");
      const typeKw = wholeTypeOnly ? "type " : "";
      const head =
        defToEmit !== undefined
          ? `${defToEmit!}, { ${specs} }`
          : `{ ${specs} }`;
      stmtsOut.push(`import ${typeKw}${head} from ${modLit}${attrSuffix};`);
      defToEmit = undefined;
    }

    if (defToEmit !== undefined) {
      const defTypeKw = g.defaultTypeOnly ? "type " : "";
      stmtsOut.push(
        `import ${defTypeKw}${defToEmit!} from ${modLit}${attrSuffix};`,
      );
    }

    for (const extra of g.extraRaw) stmtsOut.push(extra);
  }

  const body = stmtsOut.join("\n");
  return g.leadingComments.length > 0 ? `${g.leadingComments}\n${body}` : body;
}

function specEquals(
  a: Ref<SpecifierEntry | undefined>,
  b: Ref<SpecifierEntry | undefined>,
): boolean {
  if (a === undefined && b === undefined) return true;
  if (a === undefined || b === undefined) return false;
  return (
    a!.name === b!.name && a!.alias === b!.alias && a!.typeOnly === b!.typeOnly
  );
}

function mergeSingleImport(
  base: ImportGroup | undefined,
  ours: ImportGroup | undefined,
  theirs: ImportGroup | undefined,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): { text: string | undefined; conflicts: i64 } {
  const bText = base !== undefined ? renderImportGroup(base!) : undefined;
  const oText = ours !== undefined ? renderImportGroup(ours!) : undefined;
  const tText = theirs !== undefined ? renderImportGroup(theirs!) : undefined;

  if (oText === tText)
    return {
      text: ours !== undefined ? ours!.rawText : undefined,
      conflicts: 0,
    };
  if (oText === bText)
    return {
      text: theirs !== undefined ? theirs!.rawText : undefined,
      conflicts: 0,
    };
  if (tText === bText)
    return {
      text: ours !== undefined ? ours!.rawText : undefined,
      conflicts: 0,
    };

  // One side deleted the entire import while the other modified it.
  if (ours === undefined || theirs === undefined) {
    return {
      text: conflictBlock(
        ours !== undefined ? ours!.rawText : "",
        theirs !== undefined ? theirs!.rawText : "",
        labelOurs,
        labelTheirs,
        markerSize,
      ),
      conflicts: 1,
    };
  }

  // Attributes or extra statements that differ on both sides conflict cleanly.
  const bAttr = base?.attributesText;
  const oAttr = ours!.attributesText;
  const tAttr = theirs!.attributesText;
  let mergedAttr: string | undefined = undefined;
  if (oAttr === tAttr) mergedAttr = oAttr;
  else if (oAttr === bAttr) mergedAttr = tAttr;
  else if (tAttr === bAttr) mergedAttr = oAttr;
  else {
    return {
      text: conflictBlock(
        ours!.rawText,
        theirs!.rawText,
        labelOurs,
        labelTheirs,
        markerSize,
      ),
      conflicts: 1,
    };
  }

  const bExtra = base !== undefined ? base!.extraRaw.join("\n") : "";
  const oExtra = ours!.extraRaw.join("\n");
  const tExtra = theirs!.extraRaw.join("\n");
  let mergedExtra: string[] = [];
  if (oExtra === tExtra) {
    for (const s of ours!.extraRaw) mergedExtra.push(s);
  } else if (oExtra === bExtra) {
    for (const s of theirs!.extraRaw) mergedExtra.push(s);
  } else if (tExtra === bExtra) {
    for (const s of ours!.extraRaw) mergedExtra.push(s);
  } else {
    return {
      text: conflictBlock(
        ours!.rawText,
        theirs!.rawText,
        labelOurs,
        labelTheirs,
        markerSize,
      ),
      conflicts: 1,
    };
  }

  // Both sides have an import for the same module: merge specifiers, default, namespace.
  const bDef = base?.defaultName;
  const oDef = ours!.defaultName;
  const tDef = theirs!.defaultName;
  let mergedDef: string | undefined = undefined;
  let mergedDefType = false;
  if (oDef === tDef) {
    mergedDef = oDef;
    if (mergedDef !== undefined) {
      const bDefType = base?.defaultTypeOnly ?? false;
      if (ours!.defaultTypeOnly === theirs!.defaultTypeOnly)
        mergedDefType = ours!.defaultTypeOnly;
      else if (ours!.defaultTypeOnly === bDefType)
        mergedDefType = theirs!.defaultTypeOnly;
      else if (theirs!.defaultTypeOnly === bDefType)
        mergedDefType = ours!.defaultTypeOnly;
      else mergedDefType = ours!.defaultTypeOnly && theirs!.defaultTypeOnly;
    }
  } else if (oDef === bDef) {
    mergedDef = tDef;
    mergedDefType = theirs!.defaultTypeOnly;
  } else if (tDef === bDef) {
    mergedDef = oDef;
    mergedDefType = ours!.defaultTypeOnly;
  } else {
    return {
      text: conflictBlock(
        ours!.rawText,
        theirs!.rawText,
        labelOurs,
        labelTheirs,
        markerSize,
      ),
      conflicts: 1,
    };
  }

  const bNs = base?.namespaceName;
  const oNs = ours!.namespaceName;
  const tNs = theirs!.namespaceName;
  let mergedNs: string | undefined = undefined;
  let mergedNsType = false;
  if (oNs === tNs) {
    mergedNs = oNs;
    if (mergedNs !== undefined) {
      const bNsType = base?.namespaceTypeOnly ?? false;
      if (ours!.namespaceTypeOnly === theirs!.namespaceTypeOnly)
        mergedNsType = ours!.namespaceTypeOnly;
      else if (ours!.namespaceTypeOnly === bNsType)
        mergedNsType = theirs!.namespaceTypeOnly;
      else if (theirs!.namespaceTypeOnly === bNsType)
        mergedNsType = ours!.namespaceTypeOnly;
      else mergedNsType = ours!.namespaceTypeOnly && theirs!.namespaceTypeOnly;
    }
  } else if (oNs === bNs) {
    mergedNs = tNs;
    mergedNsType = theirs!.namespaceTypeOnly;
  } else if (tNs === bNs) {
    mergedNs = oNs;
    mergedNsType = ours!.namespaceTypeOnly;
  } else {
    return {
      text: conflictBlock(
        ours!.rawText,
        theirs!.rawText,
        labelOurs,
        labelTheirs,
        markerSize,
      ),
      conflicts: 1,
    };
  }

  let bMap = new Map<string, SpecifierEntry>();
  if (base !== undefined) {
    for (const sp of base!.named) bMap.set(specifierKey(sp), sp.clone());
  }
  let oMap = new Map<string, SpecifierEntry>();
  for (const sp of ours!.named) oMap.set(specifierKey(sp), sp.clone());
  let tMap = new Map<string, SpecifierEntry>();
  for (const sp of theirs!.named) tMap.set(specifierKey(sp), sp.clone());

  let allKeys: string[] = [];
  let seenKeys = new Set<string>();
  const addKeys = (list: Ref<SpecifierEntry[]>) => {
    for (const sp of list) {
      const k = specifierKey(sp);
      if (!seenKeys.has(k)) {
        seenKeys.add(k);
        allKeys.push(k);
      }
    }
  };
  if (base !== undefined) addKeys(base!.named);
  addKeys(ours!.named);
  addKeys(theirs!.named);

  let mergedNamed: SpecifierEntry[] = [];
  for (const k of allKeys) {
    const bSp = bMap.get(k);
    const oSp = oMap.get(k);
    const tSp = tMap.get(k);
    if (specEquals(oSp, tSp)) {
      if (oSp !== undefined)
        mergedNamed.push({
          name: oSp!.name,
          alias: oSp!.alias,
          typeOnly: oSp!.typeOnly,
        });
    } else if (specEquals(oSp, bSp)) {
      if (tSp !== undefined)
        mergedNamed.push({
          name: tSp!.name,
          alias: tSp!.alias,
          typeOnly: tSp!.typeOnly,
        });
    } else if (specEquals(tSp, bSp)) {
      if (oSp !== undefined)
        mergedNamed.push({
          name: oSp!.name,
          alias: oSp!.alias,
          typeOnly: oSp!.typeOnly,
        });
    } else if (oSp !== undefined && tSp !== undefined) {
      // Both touched the same specifier (e.g. one dropped `type` so it's now value-imported):
      // prefer value import if either side needs it as a value.
      mergedNamed.push({
        name: oSp!.name,
        alias: oSp!.alias,
        typeOnly: oSp!.typeOnly && tSp!.typeOnly,
      });
    } else {
      // One deleted, one modified: fall back to conflict markers on this import.
      return {
        text: conflictBlock(
          ours!.rawText,
          theirs!.rawText,
          labelOurs,
          labelTheirs,
          markerSize,
        ),
        conflicts: 1,
      };
    }
  }

  const sideEffect =
    ours!.sideEffect ||
    theirs!.sideEffect ||
    (mergedDef === undefined &&
      mergedNs === undefined &&
      mergedNamed.length === 0 &&
      mergedExtra.length === 0 &&
      (base?.sideEffect ?? false));

  if (
    mergedDef === undefined &&
    mergedNs === undefined &&
    mergedNamed.length === 0 &&
    mergedExtra.length === 0 &&
    !sideEffect
  ) {
    return { text: undefined, conflicts: 0 };
  }

  const leadMerged = mergeSimpleText(
    base?.leadingComments ?? "",
    ours!.leadingComments,
    theirs!.leadingComments,
    labelOurs,
    labelTheirs,
    markerSize,
  );

  const mergedGroup: ImportGroup = {
    module: ours!.module,
    defaultName: mergedDef,
    defaultTypeOnly: mergedDefType,
    namespaceName: mergedNs,
    namespaceTypeOnly: mergedNsType,
    sideEffect,
    named: mergedNamed,
    attributesText: mergedAttr,
    leadingComments: leadMerged.text,
    rawText: "",
    extraRaw: mergedExtra,
  };
  return {
    text: renderImportGroup(mergedGroup),
    conflicts: leadMerged.conflicts,
  };
}

function emitImportSlotAdditions(
  slot: string,
  oursAdded: Ref<Map<string, string[]>>,
  theirsAdded: Ref<Map<string, string[]>>,
  oursMap: Ref<Map<string, ImportGroup>>,
  theirsMap: Ref<Map<string, ImportGroup>>,
  emitted: Mut<Set<string>>,
  lines: Mut<string[]>,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): i64 {
  let addedMods: string[] = [];
  for (const m of oursAdded.get(slot) ?? []) {
    if (!emitted.has(m)) {
      emitted.add(m);
      addedMods.push(m);
    }
  }
  for (const m of theirsAdded.get(slot) ?? []) {
    if (!emitted.has(m)) {
      emitted.add(m);
      addedMods.push(m);
    }
  }
  addedMods.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  let conflicts: i64 = 0;
  for (const m of addedMods) {
    const res = mergeSingleImport(
      undefined,
      oursMap.get(m),
      theirsMap.get(m),
      labelOurs,
      labelTheirs,
      markerSize,
    );
    conflicts += res.conflicts;
    if (res.text !== undefined) lines.push(res.text!);
  }
  return conflicts;
}

function mergeImports(
  base: Ref<ImportGroup[]>,
  ours: Ref<ImportGroup[]>,
  theirs: Ref<ImportGroup[]>,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): { lines: string[]; conflicts: i64 } {
  let baseMap = new Map<string, ImportGroup>();
  let baseOrder: string[] = [];
  for (const g of base) {
    baseMap.set(g.module, g.clone());
    baseOrder.push(g.module);
  }
  let oursMap = new Map<string, ImportGroup>();
  for (const g of ours) oursMap.set(g.module, g.clone());
  let theirsMap = new Map<string, ImportGroup>();
  for (const g of theirs) theirsMap.set(g.module, g.clone());

  // Collect modules added by ours and theirs (anchored after preceding base module).
  let oursAdded = new Map<string, string[]>();
  let anchor = "__START__";
  for (const g of ours) {
    if (baseMap.has(g.module)) {
      anchor = g.module;
    } else {
      let list = oursAdded.get(anchor) ?? [];
      list.push(g.module);
      oursAdded.set(anchor, list);
    }
  }

  let theirsAdded = new Map<string, string[]>();
  anchor = "__START__";
  for (const g of theirs) {
    if (baseMap.has(g.module)) {
      anchor = g.module;
    } else {
      let list = theirsAdded.get(anchor) ?? [];
      list.push(g.module);
      theirsAdded.set(anchor, list);
    }
  }

  let lines: string[] = [];
  let conflicts: i64 = 0;
  let emitted = new Set<string>();

  conflicts += emitImportSlotAdditions(
    "__START__",
    oursAdded,
    theirsAdded,
    oursMap,
    theirsMap,
    emitted,
    lines,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  for (const m of baseOrder) {
    emitted.add(m);
    const res = mergeSingleImport(
      baseMap.get(m),
      oursMap.get(m),
      theirsMap.get(m),
      labelOurs,
      labelTheirs,
      markerSize,
    );
    conflicts += res.conflicts;
    if (res.text !== undefined) lines.push(res.text!);
    conflicts += emitImportSlotAdditions(
      m,
      oursAdded,
      theirsAdded,
      oursMap,
      theirsMap,
      emitted,
      lines,
      labelOurs,
      labelTheirs,
      markerSize,
    );
  }

  return { lines, conflicts };
}

// --- Object-literal declaration merging ---

function propNameKey(key: Ref<PropertyName>, src: string): string {
  if (typeof key === "string") return key;
  if (key.kind === "string") return key.value;
  if (key.kind === "int") return `${key.value}`;
  if (key.kind === "ident") return key.name;
  return src.slice(key.start as i64, key.end as i64).trim();
}

function objectPropKey(prop: Ref<ObjectProp>, src: string): string {
  if (prop.kind === "property") return `prop:${propNameKey(prop.key, src)}`;
  if (prop.kind === "shorthand") return `prop:${prop.name}`;
  if (prop.kind === "method") return `method:${propNameKey(prop.key, src)}`;
  if (prop.kind === "get") return `get:${propNameKey(prop.key, src)}`;
  if (prop.kind === "set") return `set:${propNameKey(prop.key, src)}`;
  if (prop.kind === "spread")
    return `spread:${src.slice(prop.value.start as i64, prop.value.end as i64).trim()}`;
  return `prop:${src.slice(prop.start as i64, prop.end as i64).trim()}`;
}

function unwrapObjectExpr(expr: Ref<Expr>): Ref<Expr> | undefined {
  const same: Ref<Expr> = expr;
  if (expr.kind === "object") return same;
  if (expr.kind === "as") return unwrapObjectExpr(expr.expr);
  if (expr.kind === "satisfies") return unwrapObjectExpr(expr.expr);
  return undefined;
}

function unwrapExportStmt(stmt: Ref<Stmt>): Ref<Stmt> {
  if (stmt.kind === "export") return unwrapExportStmt(stmt.body);
  return stmt;
}

function unwrapExportOrDeclare(stmt: Ref<Stmt>): Ref<Stmt> {
  if (stmt.kind === "export") return unwrapExportOrDeclare(stmt.body);
  if (stmt.kind === "declare") return unwrapExportOrDeclare(stmt.body);
  return stmt;
}

function renderObjEntry(e: Ref<ObjEntry>): string {
  const lead = e.leadingComment.length > 0 ? `${e.leadingComment}\n` : "";
  const trail = e.trailingComment.length > 0 ? ` ${e.trailingComment}` : "";
  return `${lead}  ${e.code},${trail}`;
}

function skipCommaAndInlineComment(
  src: string,
  end: usize,
  limit: usize,
): { nextPos: usize; trailingComment: string } {
  let i = end as i64;
  const max = limit as i64;
  while (i < max) {
    const ch = src.charCodeAt(i as usize);
    if (ch === 32 || ch === 9) {
      i++;
    } else if (ch === 44) {
      i++;
      break;
    } else {
      break;
    }
  }
  let j = i;
  while (
    j < max &&
    (src.charCodeAt(j as usize) === 32 || src.charCodeAt(j as usize) === 9)
  )
    j++;
  if (
    j + 1 < max &&
    src.charCodeAt(j as usize) === 47 &&
    src.charCodeAt((j + 1) as usize) === 47
  ) {
    const cStart = j;
    while (j < max && src.charCodeAt(j as usize) !== 10) j++;
    return {
      nextPos: j as usize,
      trailingComment: src.slice(cStart, j).trim(),
    };
  }
  return { nextPos: i as usize, trailingComment: "" };
}

function extractObjectLiteralFromStmt(
  stmt: Ref<Stmt>,
  src: string,
  sliceStart: usize,
  sliceEnd: usize,
  comments: Ref<Comment[]>,
): ObjLiteralParts | undefined {
  const inner = unwrapExportStmt(stmt);
  if (inner.kind !== "let") return undefined;
  if (inner.declarations.length !== 1) return undefined;
  const decl: Ref<Declarator> = inner.declarations[0]!;
  if (decl.target.kind !== "ident" || decl.init === undefined) return undefined;
  const objExpr = unwrapObjectExpr(decl.init!);
  if (objExpr === undefined || objExpr.kind !== "object") return undefined;

  const prefix = src.slice(sliceStart as i64, objExpr.start as i64);
  const suffix = src.slice(objExpr.end as i64, sliceEnd as i64);
  const closePos = objExpr.end > 0 ? objExpr.end - 1 : objExpr.end;

  let entries: ObjEntry[] = [];
  let keyCounts = new Map<string, i64>();
  let cursor = objExpr.start + 1;
  for (const prop of objExpr.props) {
    const baseKey = objectPropKey(prop, src);
    const c = keyCounts.get(baseKey) ?? 0;
    keyCounts.set(baseKey, c + 1);
    const key = c === 0 ? baseKey : `${baseKey}#${c}`;
    const code = src.slice(prop.start as i64, prop.end as i64).trim();

    let leadStart: usize | undefined = undefined;
    let leadEnd: usize = cursor;
    for (const cm of comments) {
      if (cm.start >= cursor && cm.end <= prop.start) {
        if (leadStart === undefined) leadStart = cm.start;
        leadEnd = cm.end;
      }
    }
    const leadingComment =
      leadStart !== undefined
        ? src.slice(leadStart! as i64, leadEnd as i64).trim()
        : "";

    const after = skipCommaAndInlineComment(src, prop.end, closePos);
    cursor = after.nextPos;
    entries.push({
      key,
      code,
      leadingComment,
      trailingComment: after.trailingComment,
    });
  }

  let trailStart: usize | undefined = undefined;
  let trailEnd: usize = cursor;
  for (const cm of comments) {
    if (cm.start >= cursor && cm.end <= closePos) {
      if (trailStart === undefined) trailStart = cm.start;
      trailEnd = cm.end;
    }
  }
  const trailingComment =
    trailStart !== undefined
      ? src.slice(trailStart! as i64, trailEnd as i64).trim()
      : "";

  return { prefix, suffix, entries, trailingComment };
}

function emitObjSlotAdditions(
  slot: string,
  oursAdded: Ref<Map<string, string[]>>,
  theirsAdded: Ref<Map<string, string[]>>,
  oursMap: Ref<Map<string, string>>,
  theirsMap: Ref<Map<string, string>>,
  emitted: Mut<Set<string>>,
  lines: Mut<string[]>,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): i64 {
  let conflicts: i64 = 0;
  for (const k of oursAdded.get(slot) ?? []) {
    if (emitted.has(k)) continue;
    emitted.add(k);
    const oText = oursMap.get(k)!;
    const tText = theirsMap.get(k);
    if (tText === undefined || tText! === oText) {
      lines.push(oText);
    } else {
      conflicts++;
      lines.push(
        conflictBlock(oText, tText!, labelOurs, labelTheirs, markerSize),
      );
    }
  }
  for (const k of theirsAdded.get(slot) ?? []) {
    if (emitted.has(k)) continue;
    emitted.add(k);
    const tText = theirsMap.get(k)!;
    const oText = oursMap.get(k);
    if (oText === undefined || oText! === tText) {
      lines.push(tText);
    } else {
      conflicts++;
      lines.push(
        conflictBlock(oText!, tText, labelOurs, labelTheirs, markerSize),
      );
    }
  }
  return conflicts;
}

function mergeObjectLiteralDecl(
  base: Ref<DeclItem>,
  ours: Ref<DeclItem>,
  theirs: Ref<DeclItem>,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): { text: string; conflicts: i64 } | undefined {
  const bObj: Ref<ObjLiteralParts | undefined> = base.objParts;
  const oObj: Ref<ObjLiteralParts | undefined> = ours.objParts;
  const tObj: Ref<ObjLiteralParts | undefined> = theirs.objParts;
  if (bObj === undefined || oObj === undefined || tObj === undefined)
    return undefined;

  // Merge prefix and suffix.
  let prefix = "";
  if (oObj!.prefix.trim() === tObj!.prefix.trim()) prefix = oObj!.prefix;
  else if (oObj!.prefix.trim() === bObj!.prefix.trim()) prefix = tObj!.prefix;
  else if (tObj!.prefix.trim() === bObj!.prefix.trim()) prefix = oObj!.prefix;
  else return undefined;

  let suffix = "";
  if (oObj!.suffix.trim() === tObj!.suffix.trim()) suffix = oObj!.suffix;
  else if (oObj!.suffix.trim() === bObj!.suffix.trim()) suffix = tObj!.suffix;
  else if (tObj!.suffix.trim() === bObj!.suffix.trim()) suffix = oObj!.suffix;
  else return undefined;

  let baseMap = new Map<string, string>();
  let baseOrder: string[] = [];
  for (const e of bObj!.entries) {
    baseMap.set(e.key, renderObjEntry(e));
    baseOrder.push(e.key);
  }
  let oursMap = new Map<string, string>();
  for (const e of oObj!.entries) oursMap.set(e.key, renderObjEntry(e));
  let theirsMap = new Map<string, string>();
  for (const e of tObj!.entries) theirsMap.set(e.key, renderObjEntry(e));

  let oursAdded = new Map<string, string[]>();
  let anchor = "__START__";
  for (const e of oObj!.entries) {
    if (baseMap.has(e.key)) {
      anchor = e.key;
    } else {
      let list = oursAdded.get(anchor) ?? [];
      list.push(e.key);
      oursAdded.set(anchor, list);
    }
  }

  let theirsAdded = new Map<string, string[]>();
  anchor = "__START__";
  for (const e of tObj!.entries) {
    if (baseMap.has(e.key)) {
      anchor = e.key;
    } else {
      let list = theirsAdded.get(anchor) ?? [];
      list.push(e.key);
      theirsAdded.set(anchor, list);
    }
  }

  let lines: string[] = [];
  let conflicts: i64 = 0;
  let emitted = new Set<string>();

  conflicts += emitObjSlotAdditions(
    "__START__",
    oursAdded,
    theirsAdded,
    oursMap,
    theirsMap,
    emitted,
    lines,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  for (const k of baseOrder) {
    emitted.add(k);
    const bText = baseMap.get(k)!;
    const oText = oursMap.get(k);
    const tText = theirsMap.get(k);
    if (oText === undefined && tText === undefined) {
      // Both deleted this entry.
    } else if (oText !== undefined && tText === undefined) {
      if (oText! === bText) {
        // Only theirs deleted it.
      } else {
        conflicts++;
        lines.push(
          conflictBlock(oText!, "", labelOurs, labelTheirs, markerSize),
        );
      }
    } else if (oText === undefined && tText !== undefined) {
      if (tText! === bText) {
        // Only ours deleted it.
      } else {
        conflicts++;
        lines.push(
          conflictBlock("", tText!, labelOurs, labelTheirs, markerSize),
        );
      }
    } else if (oText! === tText!) {
      lines.push(oText!);
    } else if (oText! === bText) {
      lines.push(tText!);
    } else if (tText! === bText) {
      lines.push(oText!);
    } else {
      conflicts++;
      lines.push(
        conflictBlock(oText!, tText!, labelOurs, labelTheirs, markerSize),
      );
    }
    conflicts += emitObjSlotAdditions(
      k,
      oursAdded,
      theirsAdded,
      oursMap,
      theirsMap,
      emitted,
      lines,
      labelOurs,
      labelTheirs,
      markerSize,
    );
  }

  const trailMerged = mergeSimpleText(
    bObj!.trailingComment,
    oObj!.trailingComment,
    tObj!.trailingComment,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  conflicts += trailMerged.conflicts;
  if (trailMerged.text.length > 0) lines.push(`  ${trailMerged.text}`);

  const body = lines.length === 0 ? "{}" : `{\n${lines.join("\n")}\n}`;
  return { text: `${prefix.trimStart()}${body}${suffix}`, conflicts };
}

// --- Braced declaration body fallback ---

function extractBracedBody(item: Ref<DeclItem>): BracedParts | undefined {
  if (!item.braced) return undefined;
  const text = item.text;
  // Find the outermost body `{ ... }` by scanning from the end for the closing `}`
  // and matching its opening `{`.
  let closeIdx: i64 = (text.length as i64) - 1;
  while (
    closeIdx >= 0 &&
    (text.charCodeAt(closeIdx as usize) === 32 ||
      text.charCodeAt(closeIdx as usize) === 9 ||
      text.charCodeAt(closeIdx as usize) === 10 ||
      text.charCodeAt(closeIdx as usize) === 59)
  ) {
    closeIdx--;
  }
  if (closeIdx < 0 || text.charCodeAt(closeIdx as usize) !== 125)
    return undefined;

  // Match braces backward, skipping strings and comments conservatively via simple nesting
  // (accurate for Fish bodies; if unbalanced, return undefined and fall back to whole-decl conflict).
  let depth: i64 = 0;
  let openIdx: i64 = -1;
  let inSingle = false;
  let inDouble = false;
  let inTemplate = false;
  for (let i: i64 = 0; i <= closeIdx; i++) {
    const ch = text.charCodeAt(i as usize);
    const next = i + 1 <= closeIdx ? text.charCodeAt((i + 1) as usize) : 0;
    if (inSingle) {
      if (ch === 92) {
        i++;
      } else if (ch === 39) {
        inSingle = false;
      }
      continue;
    }
    if (inDouble) {
      if (ch === 92) {
        i++;
      } else if (ch === 34) {
        inDouble = false;
      }
      continue;
    }
    if (inTemplate) {
      if (ch === 92) {
        i++;
      } else if (ch === 96) {
        inTemplate = false;
      }
      continue;
    }
    if (ch === 47 && next === 47) {
      while (i <= closeIdx && text.charCodeAt(i as usize) !== 10) i++;
      continue;
    }
    if (ch === 47 && next === 42) {
      i += 2;
      while (
        i + 1 <= closeIdx &&
        !(
          text.charCodeAt(i as usize) === 42 &&
          text.charCodeAt((i + 1) as usize) === 47
        )
      ) {
        i++;
      }
      i++;
      continue;
    }
    if (ch === 39) {
      inSingle = true;
    } else if (ch === 34) {
      inDouble = true;
    } else if (ch === 96) {
      inTemplate = true;
    } else if (ch === 123) {
      if (depth === 0) openIdx = i;
      depth++;
    } else if (ch === 125) {
      depth--;
    }
  }
  if (depth !== 0 || openIdx < 0) return undefined;

  const header = text.slice(0, openIdx + 1);
  let body = text.slice(openIdx + 1, closeIdx);
  if (body.startsWith("\n")) body = body.slice(1);
  const footer = text.slice(closeIdx);
  return { header, body, footer };
}

function mergeConflictingDecl(
  base: Ref<DeclItem>,
  ours: Ref<DeclItem>,
  theirs: Ref<DeclItem>,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): { text: string; conflicts: i64 } {
  const objMerged = mergeObjectLiteralDecl(
    base,
    ours,
    theirs,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  if (objMerged !== undefined) return objMerged!;

  const bBraced = extractBracedBody(base);
  const oBraced = extractBracedBody(ours);
  const tBraced = extractBracedBody(theirs);
  if (bBraced !== undefined && oBraced !== undefined && tBraced !== undefined) {
    let header: string | undefined = undefined;
    if (oBraced!.header === tBraced!.header) header = oBraced!.header;
    else if (oBraced!.header === bBraced!.header) header = tBraced!.header;
    else if (tBraced!.header === bBraced!.header) header = oBraced!.header;

    if (header !== undefined) {
      const bodyMerged = mergeLines3Way(
        bBraced!.body,
        oBraced!.body,
        tBraced!.body,
        labelOurs,
        labelTheirs,
        markerSize,
      );
      const inner = bodyMerged.output.endsWith("\n")
        ? bodyMerged.output
        : `${bodyMerged.output}\n`;
      return {
        text: `${header!}\n${inner}${oBraced!.footer}`,
        conflicts: bodyMerged.conflicts,
      };
    }
  }

  return {
    text: conflictBlock(
      ours.text,
      theirs.text,
      labelOurs,
      labelTheirs,
      markerSize,
    ),
    conflicts: 1,
  };
}

// --- Top-level declarations merging ---

function emitDeclSlotAdditions(
  slot: string,
  ours: Ref<DeclItem[]>,
  theirs: Ref<DeclItem[]>,
  oursAdded: Ref<Map<string, string[]>>,
  theirsAdded: Ref<Map<string, string[]>>,
  oursMap: Ref<Map<string, usize>>,
  theirsMap: Ref<Map<string, usize>>,
  emitted: Mut<Set<string>>,
  blocks: Mut<string[]>,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): i64 {
  let conflicts: i64 = 0;
  for (const k of oursAdded.get(slot) ?? []) {
    if (emitted.has(k)) continue;
    emitted.add(k);
    const oItem: Ref<DeclItem> = ours[oursMap.get(k)!]!;
    const tIdx = theirsMap.get(k);
    if (tIdx === undefined) {
      blocks.push(oItem.text);
    } else {
      const tItem: Ref<DeclItem> = theirs[tIdx!]!;
      if (oItem.text === tItem.text) {
        blocks.push(oItem.text);
      } else {
        conflicts++;
        blocks.push(
          conflictBlock(
            oItem.text,
            tItem.text,
            labelOurs,
            labelTheirs,
            markerSize,
          ),
        );
      }
    }
  }
  for (const k of theirsAdded.get(slot) ?? []) {
    if (emitted.has(k)) continue;
    emitted.add(k);
    const tItem: Ref<DeclItem> = theirs[theirsMap.get(k)!]!;
    const oIdx = oursMap.get(k);
    if (oIdx === undefined) {
      blocks.push(tItem.text);
    } else {
      const oItem: Ref<DeclItem> = ours[oIdx!]!;
      if (oItem.text === tItem.text) {
        blocks.push(oItem.text);
      } else {
        conflicts++;
        blocks.push(
          conflictBlock(
            oItem.text,
            tItem.text,
            labelOurs,
            labelTheirs,
            markerSize,
          ),
        );
      }
    }
  }
  return conflicts;
}

function mergeDecls(
  base: Ref<DeclItem[]>,
  ours: Ref<DeclItem[]>,
  theirs: Ref<DeclItem[]>,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): { blocks: string[]; conflicts: i64 } {
  let baseMap = new Map<string, usize>();
  let baseOrder: string[] = [];
  for (let i: usize = 0; i < base.length; i++) {
    baseMap.set(base[i]!.key, i);
    baseOrder.push(base[i]!.key);
  }
  let oursMap = new Map<string, usize>();
  for (let i: usize = 0; i < ours.length; i++) oursMap.set(ours[i]!.key, i);
  let theirsMap = new Map<string, usize>();
  for (let i: usize = 0; i < theirs.length; i++)
    theirsMap.set(theirs[i]!.key, i);

  let oursAdded = new Map<string, string[]>();
  let anchor = "__START__";
  for (const d of ours) {
    if (baseMap.has(d.key)) {
      anchor = d.key;
    } else {
      let list = oursAdded.get(anchor) ?? [];
      list.push(d.key);
      oursAdded.set(anchor, list);
    }
  }

  let theirsAdded = new Map<string, string[]>();
  anchor = "__START__";
  for (const d of theirs) {
    if (baseMap.has(d.key)) {
      anchor = d.key;
    } else {
      let list = theirsAdded.get(anchor) ?? [];
      list.push(d.key);
      theirsAdded.set(anchor, list);
    }
  }

  let blocks: string[] = [];
  let conflicts: i64 = 0;
  let emitted = new Set<string>();

  conflicts += emitDeclSlotAdditions(
    "__START__",
    ours,
    theirs,
    oursAdded,
    theirsAdded,
    oursMap,
    theirsMap,
    emitted,
    blocks,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  for (const k of baseOrder) {
    emitted.add(k);
    const bItem: Ref<DeclItem> = base[baseMap.get(k)!]!;
    const oIdx = oursMap.get(k);
    const tIdx = theirsMap.get(k);
    if (oIdx === undefined && tIdx === undefined) {
      // Both deleted this declaration.
    } else if (oIdx !== undefined && tIdx === undefined) {
      const oItem: Ref<DeclItem> = ours[oIdx!]!;
      if (oItem.text === bItem.text) {
        // Only theirs deleted it.
      } else {
        conflicts++;
        blocks.push(
          conflictBlock(oItem.text, "", labelOurs, labelTheirs, markerSize),
        );
      }
    } else if (oIdx === undefined && tIdx !== undefined) {
      const tItem: Ref<DeclItem> = theirs[tIdx!]!;
      if (tItem.text === bItem.text) {
        // Only ours deleted it.
      } else {
        conflicts++;
        blocks.push(
          conflictBlock("", tItem.text, labelOurs, labelTheirs, markerSize),
        );
      }
    } else {
      const oItem: Ref<DeclItem> = ours[oIdx!]!;
      const tItem: Ref<DeclItem> = theirs[tIdx!]!;
      if (oItem.text === tItem.text) {
        blocks.push(oItem.text);
      } else if (oItem.text === bItem.text) {
        blocks.push(tItem.text);
      } else if (tItem.text === bItem.text) {
        blocks.push(oItem.text);
      } else {
        const merged = mergeConflictingDecl(
          bItem,
          oItem,
          tItem,
          labelOurs,
          labelTheirs,
          markerSize,
        );
        conflicts += merged.conflicts;
        blocks.push(merged.text);
      }
    }
    conflicts += emitDeclSlotAdditions(
      k,
      ours,
      theirs,
      oursAdded,
      theirsAdded,
      oursMap,
      theirsMap,
      emitted,
      blocks,
      labelOurs,
      labelTheirs,
      markerSize,
    );
  }

  return { blocks, conflicts };
}

function mergeSimpleText(
  base: string,
  ours: string,
  theirs: string,
  labelOurs: string,
  labelTheirs: string,
  markerSize: i64,
): { text: string; conflicts: i64 } {
  if (ours === theirs) return { text: ours, conflicts: 0 };
  if (ours === base) return { text: theirs, conflicts: 0 };
  if (theirs === base) return { text: ours, conflicts: 0 };
  return {
    text: conflictBlock(ours, theirs, labelOurs, labelTheirs, markerSize),
    conflicts: 1,
  };
}

function finalizeResult(
  merged: string,
  conflicts: i64,
  options: Ref<MergeOptions>,
): MergeResult {
  let output = merged;
  let formatted = false;
  if (conflicts === 0 && options.formatOutput !== false) {
    try {
      output = format(output);
      formatted = true;
    } catch {
      formatted = false;
    }
  }
  let checked = false;
  let checkError: string | undefined = undefined;
  if (conflicts === 0 && options.checkFile !== undefined) {
    try {
      const session = newSession();
      analyze(session, output, options.checkFile!);
      checked = true;
    } catch (e) {
      if (e instanceof CompileError) {
        checkError = e.message;
      } else {
        checkError = (e as { message: string }).message;
      }
    }
  }
  return { output, conflicts, formatted, checked, checkError };
}

// Semantic 3-way merge of three Fish source strings.
export function mergeFsh(
  baseSrc: string,
  oursSrc: string,
  theirsSrc: string,
  options: MergeOptions = {},
): MergeResult {
  const base = normalizeNewlines(baseSrc);
  const ours = normalizeNewlines(oursSrc);
  const theirs = normalizeNewlines(theirsSrc);
  const labelOurs = options.labelOurs ?? "ours";
  const labelTheirs = options.labelTheirs ?? "theirs";
  const markerSize = options.markerSize ?? 7;

  // Fast paths.
  if (ours === theirs) return finalizeResult(ours, 0, options);
  if (ours === base) return finalizeResult(theirs, 0, options);
  if (theirs === base) return finalizeResult(ours, 0, options);

  // Parse all three versions; fall back to 3-way line merge if any version fails to parse.
  const bParsed = parseFileItems(base);
  const oParsed = parseFileItems(ours);
  const tParsed = parseFileItems(theirs);
  if (bParsed === undefined || oParsed === undefined || tParsed === undefined) {
    const fallback = mergeLines3Way(
      base,
      ours,
      theirs,
      labelOurs,
      labelTheirs,
      markerSize,
    );
    return finalizeResult(fallback.output, fallback.conflicts, options);
  }

  let conflicts: i64 = 0;
  let sections: string[] = [];

  const headerMerged = mergeSimpleText(
    bParsed!.header,
    oParsed!.header,
    tParsed!.header,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  conflicts += headerMerged.conflicts;
  if (headerMerged.text.length > 0) sections.push(headerMerged.text);

  const importsMerged = mergeImports(
    bParsed!.imports,
    oParsed!.imports,
    tParsed!.imports,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  conflicts += importsMerged.conflicts;
  if (importsMerged.lines.length > 0)
    sections.push(importsMerged.lines.join("\n"));

  const declsMerged = mergeDecls(
    bParsed!.decls,
    oParsed!.decls,
    tParsed!.decls,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  conflicts += declsMerged.conflicts;
  for (const block of declsMerged.blocks) sections.push(block);

  const trailingMerged = mergeSimpleText(
    bParsed!.trailing,
    oParsed!.trailing,
    tParsed!.trailing,
    labelOurs,
    labelTheirs,
    markerSize,
  );
  conflicts += trailingMerged.conflicts;
  if (trailingMerged.text.length > 0) sections.push(trailingMerged.text);

  let merged = sections.join("\n\n");
  if (merged.length > 0 && !merged.endsWith("\n")) merged += "\n";

  // Verify that a 0-conflict semantic merge parses and formats cleanly; if not,
  // fall back to 3-way line merge rather than returning invalid code with exit 0.
  if (conflicts === 0) {
    let valid = true;
    try {
      if (options.formatOutput !== false) {
        format(merged);
      } else {
        let checkIds: Ids = { last: 0 };
        parseWithComments(merged, checkIds);
      }
    } catch {
      valid = false;
    }
    if (!valid) {
      const fallback = mergeLines3Way(
        base,
        ours,
        theirs,
        labelOurs,
        labelTheirs,
        markerSize,
      );
      return finalizeResult(fallback.output, fallback.conflicts, options);
    }
  }

  return finalizeResult(merged, conflicts, options);
}

// Git configuration snippet for registering `fishc merge-driver` on `.fsh` files.
export function mergeDriverConfigSnippet(): string {
  return `# .gitattributes
*.fsh merge=fish

# git config (local repository)
git config merge.fish.name "Fish semantic merge driver"
git config merge.fish.driver "fishc merge-driver %O %A %B --marker-size %L"
`;
}

// Registers the Fish semantic merge driver in the local git repository at `dir`
// (local `.git/config` and `.gitattributes`, never global git config).
export function installMergeDriver(dir: string): {
  ok: boolean;
  message: string;
} {
  const top = spawnSync("git", ["rev-parse", "--show-toplevel"], { cwd: dir });
  if (top.status !== 0) {
    return {
      ok: false,
      message:
        "fishc merge-driver: not inside a git repository; run from a git repo or use '--print-config'",
    };
  }
  const root = new TextDecoder().decode(top.stdout).trim();
  const cfgName = spawnSync(
    "git",
    ["config", "merge.fish.name", "Fish semantic merge driver"],
    { cwd: root },
  );
  if (cfgName.status !== 0) {
    return {
      ok: false,
      message: "fishc merge-driver: failed to set git config merge.fish.name",
    };
  }
  const cfgDriver = spawnSync(
    "git",
    [
      "config",
      "merge.fish.driver",
      "fishc merge-driver %O %A %B --marker-size %L",
    ],
    { cwd: root },
  );
  if (cfgDriver.status !== 0) {
    return {
      ok: false,
      message: "fishc merge-driver: failed to set git config merge.fish.driver",
    };
  }

  const attrsPath = join(root, ".gitattributes");
  const rule = "*.fsh merge=fish";
  try {
    let attrs = existsSync(attrsPath) ? readFileSync(attrsPath, "utf8") : "";
    const hasRule = attrs.split("\n").some((l) => l.trim() === rule);
    if (!hasRule) {
      if (attrs.length > 0 && !attrs.endsWith("\n")) attrs += "\n";
      attrs += `${rule}\n`;
      writeFileSync(attrsPath, attrs);
    }
  } catch (e) {
    return {
      ok: false,
      message: `fishc merge-driver: can't update '${attrsPath}': ${(e as { message: string }).message}`,
    };
  }

  return {
    ok: true,
    message: `configured Fish semantic merge driver in '${root}' (.git/config and .gitattributes)`,
  };
}

// File-based git merge driver entrypoint: reads base/ours/theirs, writes the merged
// result into `oursFile` in place, and returns 0 on clean merge or 1 on conflicts/check error.
export function runMergeDriver(
  baseFile: string,
  oursFile: string,
  theirsFile: string,
  options: MergeOptions = {},
): i64 {
  let baseSrc = "";
  let oursSrc = "";
  let theirsSrc = "";
  try {
    baseSrc = readFileSync(baseFile, "utf8");
    oursSrc = readFileSync(oursFile, "utf8");
    theirsSrc = readFileSync(theirsFile, "utf8");
  } catch (e) {
    console.error(
      `fishc merge-driver: can't read input file: ${(e as { message: string }).message}`,
    );
    return 1;
  }

  const mergedOpts: MergeOptions = {
    labelOurs: options.labelOurs,
    labelTheirs: options.labelTheirs,
    markerSize: options.markerSize,
    formatOutput: options.formatOutput,
    checkFile:
      options.checkFile !== undefined ? resolve(options.checkFile!) : undefined,
  };
  const result = mergeFsh(baseSrc, oursSrc, theirsSrc, mergedOpts);

  try {
    writeFileSync(oursFile, result.output);
  } catch (e) {
    console.error(
      `fishc merge-driver: can't write '${oursFile}': ${(e as { message: string }).message}`,
    );
    return 1;
  }

  if (result.checkError !== undefined) {
    console.error(`fishc merge-driver: check failed: ${result.checkError!}`);
    return 1;
  }

  return result.conflicts === 0 ? 0 : 1;
}
