// `fishc review <base>..<head>`: a review summary comparing two commits across exported API
// changes, parameters that now move instead of borrowing, new unsafe blocks and C calls,
// capabilities gained, and new hidden copies, formatted as plain text, Markdown, or JSON.
import {
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join, relative, resolve } from "std:path";
import { bodyOf } from "./arenas.fsh";
import { capabilityReport, type Reached } from "./capabilities.fsh";
import { newSession, type Tables } from "./compilation.fsh";
import { deepCopies } from "./deepcopies.fsh";
import { CompileError, formatError, locate } from "./diag.fsh";
import { firstLine, git } from "./git.fsh";
import type { Kept } from "./incremental.fsh";
import { MANIFEST, readManifest, type Capability } from "./manifest.fsh";
import type { Module } from "./modules.fsh";
import { ownershipOf, type Owned } from "./ownerdiff.fsh";
import type {
  ClassMember,
  Param,
  Pattern,
  PropertyName,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import { writtenAt, type SourceFile } from "./program.fsh";
import { Queries } from "./queries.fsh";
import { auditLoaded } from "./unsafeaudit.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

export type ApiChange = {
  kind: string;
  file: string;
  symbolKind: string;
  name: string;
  before?: string;
  after?: string;
};

export type MovedParam = {
  file: string;
  fn: string;
  param: string;
  was: string;
  now: string;
};

export type UnsafeSite = {
  kind: string;
  file: string;
  line: usize;
  col: usize;
  detail: string;
};

export type CapabilityGain = {
  pkg: string;
  capability: string;
  at: string;
};

export type HiddenCopy = {
  kind: string;
  file: string;
  line: usize;
  col: usize;
  fn: string;
  detail: string;
};

export type ReviewReport = {
  base: string;
  head: string;
  apiChanges: ApiChange[];
  movedParams: MovedParam[];
  newUnsafe: UnsafeSite[];
  capabilitiesGained: CapabilityGain[];
  newCopies: HiddenCopy[];
};

type ExportEntry = {
  file: string;
  symbolKind: string;
  name: string;
  signature: string;
};

type RevisionSnapshot = {
  exports: Map<string, ExportEntry>;
  ownership: Map<string, Owned>;
  astParamModes: Map<string, Map<string, string>>;
  unsafeSites: UnsafeSite[];
  capabilities: Reached[];
  copies: HiddenCopy[];
};

// Rejects empty refs, leading dashes (git option injection), whitespace, and control characters.
export function validateGitRef(ref: string): void throws Error {
  if (ref === "") throw new Error("git revision cannot be empty");
  if (ref.startsWith("-"))
    throw new Error(
      `invalid git revision '${ref}': revision names must not start with '-'`,
    );
  for (let i: usize = 0; i < ref.length; i++) {
    const code = ref.charCodeAt(i);
    if (code <= 32 || code === 127)
      throw new Error(
        `invalid git revision '${ref}': contains whitespace or control characters`,
      );
  }
}

// Parses `<base>..<head>` or `<base>` (meaning `<base>..HEAD`), validating both revisions.
export function parseReviewRange(
  spec: string,
): { base: string; head: string } throws Error {
  if (spec === "") throw new Error("commit range cannot be empty");
  const dots = spec.indexOf("..");
  let base = "";
  let head = "HEAD";
  if (dots >= 0) {
    base = spec.slice(0, dots);
    const rest = spec.slice(dots + 2);
    head = rest === "" ? "HEAD" : rest;
  } else {
    base = spec;
  }
  validateGitRef(base);
  validateGitRef(head);
  return { base, head };
}

function normalizePath(dir: string, filePath: string): string {
  const absDir = resolve(dir);
  let realDir = absDir;
  try {
    realDir = realpathSync(absDir);
  } catch (_e) {}
  let normalized = filePath;
  if (filePath.startsWith(realDir)) {
    normalized = relative(realDir, filePath);
  } else if (filePath.startsWith(absDir)) {
    normalized = relative(absDir, filePath);
  } else {
    const resolved = resolve(realDir, filePath);
    if (resolved.startsWith(realDir)) normalized = relative(realDir, resolved);
  }
  return normalized.replaceAll("\\", "/");
}

function stripDirPrefix(dir: string, text: string): string {
  const absDir = resolve(dir);
  let realDir = absDir;
  try {
    realDir = realpathSync(absDir);
  } catch (_e) {}
  const realSlash = realDir.endsWith("/") ? realDir : `${realDir}/`;
  const absSlash = absDir.endsWith("/") ? absDir : `${absDir}/`;
  return text.replaceAll(realSlash, "").replaceAll(absSlash, "");
}

function collapseSpaces(text: string): string {
  return text.replace(/\s+/g, " ").trim();
}

function declarationHeader(text: string): string {
  let depth: i64 = 0;
  let angle: i64 = 0;
  for (let i: usize = 0; i < text.length; i++) {
    const ch = text[i]!;
    if (ch === "(" || ch === "[") depth++;
    else if (ch === ")" || ch === "]") depth--;
    else if (ch === "<") angle++;
    else if (ch === ">" && angle > 0) angle--;
    else if (ch === "{" && depth === 0 && angle === 0)
      return collapseSpaces(text.slice(0, i as i64));
  }
  return collapseSpaces(text.replace(/;$/, ""));
}

function propNameText(name: Ref<PropertyName>): string {
  if (typeof name === "string") return name;
  return "[computed]";
}

function classSignature(
  src: string,
  base: usize,
  start: usize,
  end: usize,
  members: Ref<ClassMember[]>,
): string {
  const full = src.slice((start - base) as i64, (end - base) as i64);
  const head = declarationHeader(full);
  let parts: string[] = [];
  for (const m of members) {
    if (m.modifiers.includes("private") || m.modifiers.includes("protected"))
      continue;
    const raw = src.slice((m.start - base) as i64, (m.end - base) as i64);
    if (m.kind === "field") {
      const label = propNameText(m.name);
      const typed =
        m.type !== undefined
          ? `: ${collapseSpaces(src.slice((m.type!.start - base) as i64, (m.type!.end - base) as i64))}`
          : "";
      const opt = m.optional ? "?" : "";
      const stat = m.modifiers.includes("static") ? "static " : "";
      const ro = m.modifiers.includes("readonly") ? "readonly " : "";
      parts.push(`${stat}${ro}${label}${opt}${typed}`);
    } else {
      parts.push(declarationHeader(raw));
    }
  }
  return parts.length === 0 ? head : `${head} { ${parts.join("; ")} }`;
}

function isOwnModule(
  m: Ref<Module>,
  rootPkg: string | undefined,
  hasPackages: boolean,
): boolean {
  if (
    m.src === "" ||
    m.path.startsWith("std:") ||
    m.path.startsWith("pkg:") ||
    m.path.startsWith("rust:") ||
    m.path.startsWith("dts:") ||
    m.path === "build:"
  )
    return false;
  if (hasPackages && m.pkg !== rootPkg) return false;
  return true;
}

function extractExports(
  dir: string,
  kept: Ref<Kept>,
  out: Mut<Map<string, ExportEntry>>,
): void {
  const hasPackages = kept.loaded.fish !== undefined;
  const rootPkg = hasPackages ? kept.loaded.fish![0]!.dir : undefined;
  for (const m of kept.loaded.modules) {
    if (!isOwnModule(m, rootPkg, hasPackages)) continue;
    const file = normalizePath(dir, m.path);
    for (const s of m.statements) {
      if (s.kind !== "export") continue;
      const d: Ref<Stmt> = s.body;
      const raw = m.src.slice(
        (s.start - m.base) as i64,
        (s.end - m.base) as i64,
      );
      if (d.kind === "function") {
        const key = `${file}:${d.name}`;
        out.set(key, {
          file,
          symbolKind: "function",
          name: d.name,
          signature: declarationHeader(raw),
        });
      } else if (d.kind === "class" && d.name !== undefined) {
        const key = `${file}:${d.name!}`;
        out.set(key, {
          file,
          symbolKind: "class",
          name: d.name!,
          signature: classSignature(m.src, m.base, s.start, s.end, d.members),
        });
      } else if (d.kind === "interface") {
        const key = `${file}:${d.name}`;
        out.set(key, {
          file,
          symbolKind: "interface",
          name: d.name,
          signature: collapseSpaces(raw),
        });
      } else if (d.kind === "typeAlias") {
        const key = `${file}:${d.name}`;
        out.set(key, {
          file,
          symbolKind: "type",
          name: d.name,
          signature: collapseSpaces(raw.replace(/;$/, "")),
        });
      } else if (d.kind === "enum") {
        const key = `${file}:${d.name}`;
        out.set(key, {
          file,
          symbolKind: "enum",
          name: d.name,
          signature: collapseSpaces(raw),
        });
      } else if (d.kind === "let") {
        for (const decl of d.declarations) {
          const target: Ref<Pattern> = decl.target;
          if (target.kind !== "ident") continue;
          const typed =
            decl.type !== undefined
              ? `: ${collapseSpaces(m.src.slice((decl.type!.start - m.base) as i64, (decl.type!.end - m.base) as i64))}`
              : "";
          const key = `${file}:${target.name}`;
          out.set(key, {
            file,
            symbolKind: d.keyword,
            name: target.name,
            signature: `export ${d.keyword} ${target.name}${typed}`,
          });
        }
      }
    }
  }
}

function astModeOf(typeNode: Ref<TypeNode | undefined>): string {
  if (typeNode === undefined) return "owned";
  if (typeNode.kind === "ref") {
    if (typeNode.name === "Ref") return "Ref";
    if (typeNode.name === "Mut") return "Mut";
  }
  return "owned";
}

function recordParams(
  params: Ref<Param[]>,
  into: Mut<Map<string, string>>,
): void {
  for (const p of params) {
    if (p.pattern.kind !== "ident") continue;
    into.set(p.pattern.name, astModeOf(p.type));
  }
}

function extractAstParamModes(
  dir: string,
  kept: Ref<Kept>,
  out: Mut<Map<string, Map<string, string>>>,
): void {
  const hasPackages = kept.loaded.fish !== undefined;
  const rootPkg = hasPackages ? kept.loaded.fish![0]!.dir : undefined;
  for (const m of kept.loaded.modules) {
    if (!isOwnModule(m, rootPkg, hasPackages)) continue;
    const file = normalizePath(dir, m.path);
    for (const s of m.statements) {
      const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
      if (d.kind === "function") {
        let modes = new Map<string, string>();
        recordParams(d.params, modes);
        out.set(`${file}:${d.name}`, modes);
      } else if (d.kind === "class" && d.name !== undefined) {
        for (const mem of d.members) {
          if (mem.kind === "method" && typeof mem.name === "string") {
            let modes = new Map<string, string>();
            recordParams(mem.params, modes);
            out.set(`${file}:${d.name!}.${mem.name}`, modes);
          }
        }
      }
    }
  }
}

function extractExternDecls(
  dir: string,
  m: Ref<Module>,
  n: AnyNode,
  out: Mut<UnsafeSite[]>,
): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (
      s.kind === "declare" &&
      s.body.kind === "function" &&
      s.body.body === undefined
    ) {
      const pos = locate(m.src, s.start - m.base);
      out.push({
        kind: "extern-decl",
        file: normalizePath(dir, m.path),
        line: pos.line,
        col: pos.col,
        detail: `declare function ${s.body.name}`,
      });
    }
  }
  forEachChild(n, (c) => extractExternDecls(dir, m, c, out));
}

function extractClonesInNode(
  dir: string,
  m: Ref<Module>,
  n: AnyNode,
  fnName: string,
  out: Mut<HiddenCopy[]>,
): void {
  let currentFn = fnName;
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function") currentFn = s.name;
  }
  if (n.of === "expr") {
    const e = n.node;
    if (
      e.kind === "call" &&
      e.args.length === 0 &&
      e.callee.kind === "member" &&
      e.callee.name === "clone"
    ) {
      const pos = locate(m.src, e.start - m.base);
      const raw = collapseSpaces(
        m.src.slice((e.start - m.base) as i64, (e.end - m.base) as i64),
      );
      out.push({
        kind: "clone",
        file: normalizePath(dir, m.path),
        line: pos.line,
        col: pos.col,
        fn: currentFn,
        detail: raw,
      });
    }
  }
  forEachChild(n, (c) => extractClonesInNode(dir, m, c, currentFn, out));
}

function enclosingFunction(
  tables: Ref<Tables>,
  compiled: Ref<Kept>,
  at: usize,
): string {
  let bestStart: usize = 0;
  let bestName = "<top-level>";
  let found = false;
  for (const id of compiled.checked.instances) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    if (body.closure !== undefined || body.foreign === true) continue;
    if (at >= body.start && at < body.end) {
      if (!found || body.start > bestStart) {
        bestStart = body.start;
        bestName = inst.symbol.replace(/#\d+$/, "");
        found = true;
      }
    }
  }
  return bestName;
}

function extractImplicitCopies(
  dir: string,
  kept: Ref<Kept>,
  out: Mut<HiddenCopy[]>,
): void {
  const tables: Ref<Tables> = kept.checked.tables;
  const files: Ref<SourceFile[]> = tables.files;
  const warnings = deepCopies(tables, kept.checked.instances);
  for (const w of warnings) {
    const start = writtenAt(files, w.start);
    const at = files.findLast((f) => start >= f.base);
    if (at === undefined || at.std) continue;
    const pos = locate(at.src, start - at.base);
    out.push({
      kind: "implicit-copy",
      file: normalizePath(dir, at.file),
      line: pos.line,
      col: pos.col,
      fn: enclosingFunction(tables, kept, w.start),
      detail: w.message,
    });
  }
}

function collectFishFiles(dir: string, baseDir: string, out: Mut<string[]>): void {
  let entries: string[] = [];
  try {
    entries = readdirSync(dir);
  } catch (_e) {
    return;
  }
  entries.sort();
  for (const name of entries) {
    if (
      name === ".git" ||
      name === "node_modules" ||
      name === "build" ||
      name === "tests" ||
      name === ".fish"
    )
      continue;
    const full = join(dir, name);
    let isDir = false;
    try {
      isDir = statSync(full).isDirectory();
    } catch (_e) {
      continue;
    }
    if (isDir) collectFishFiles(full, baseDir, out);
    else if (name.endsWith(".fsh")) out.push(relative(baseDir, full));
  }
}

function discoverEntries(
  dir: string,
  explicitEntry: string | undefined,
): string[] {
  if (explicitEntry !== undefined) {
    const target = join(dir, explicitEntry!);
    return existsSync(target) ? [target] : [];
  }
  let entries: string[] = [];
  const manifestPath = join(dir, MANIFEST);
  if (existsSync(manifestPath)) {
    try {
      const m = readManifest(readFileSync(manifestPath, "utf8"), dir);
      const candidates = [m.entry, m.lib, "src/main.fsh", "src/lib.fsh"];
      for (const c of candidates) {
        if (c === "") continue;
        const full = join(dir, c);
        if (existsSync(full) && !entries.includes(full)) entries.push(full);
      }
    } catch (_e) {}
  }
  if (entries.length === 0) {
    for (const name of [
      "src/main.fsh",
      "src/lib.fsh",
      "main.fsh",
      "lib.fsh",
      "index.fsh",
    ]) {
      const full = join(dir, name);
      if (existsSync(full)) {
        entries.push(full);
        break;
      }
    }
  }
  if (entries.length === 0) {
    let found: string[] = [];
    collectFishFiles(dir, dir, found);
    for (const rel of found) entries.push(join(dir, rel));
  }
  return entries;
}

function mergeOwnership(
  dir: string,
  raw: Ref<Map<string, Owned>>,
  into: Mut<Map<string, Owned>>,
): void {
  for (const [_, o] of raw) {
    const file = normalizePath(dir, o.file);
    const key = `${file}:${o.name}`;
    if (!into.has(key)) {
      into.set(key, {
        file,
        name: o.name,
        start: o.start,
        end: o.end,
        modes: o.modes.clone(),
        clones: o.clones,
        moved: o.moved.clone(),
        lent: o.lent.clone(),
      });
    }
  }
}

function analyzeWorktree(
  dir: string,
  rev: string,
  explicitEntry: string | undefined,
): RevisionSnapshot throws Error {
  let snapshot: RevisionSnapshot = {
    exports: new Map<string, ExportEntry>(),
    ownership: new Map<string, Owned>(),
    astParamModes: new Map<string, Map<string, string>>(),
    unsafeSites: [],
    capabilities: [],
    copies: [],
  };
  const entries = discoverEntries(dir, explicitEntry);
  if (entries.length === 0) {
    if (explicitEntry !== undefined)
      throw new Error(`'${explicitEntry!}' is not in '${rev}'`);
    return snapshot;
  }
  let seenModules = new Set<string>();
  let capByPkg = new Map<string, Reached>();
  for (const entryPath of entries) {
    const relEntry = normalizePath(dir, entryPath);
    if (seenModules.has(relEntry)) continue;
    let session = newSession();
    session.checkCache = false;
    session.borrows = [];
    let looked: string[] = [];
    let kept: Kept;
    try {
      kept = new Queries(
        entryPath,
        undefined,
        new Map<string, string>(),
        true,
      ).checked(session, looked, undefined);
    } catch (e) {
      if (e instanceof CompileError) {
        let src = "";
        try {
          src = readFileSync(entryPath, "utf8");
        } catch (_io) {}
        throw new Error(
          `'${rev}' does not check:\n${formatError(e, relEntry, src, "error", false)}`,
        );
      }
      throw new Error(
        `checking '${rev}' failed: ${e instanceof Error || e instanceof IoError ? e.message : "an internal error"}`,
      );
    }

    const hasPackages = kept.loaded.fish !== undefined;
    const rootPkg = hasPackages ? kept.loaded.fish![0]!.dir : undefined;
    for (const m of kept.loaded.modules) {
      if (isOwnModule(m, rootPkg, hasPackages))
        seenModules.add(normalizePath(dir, m.path));
    }

    extractExports(dir, kept, snapshot.exports);
    mergeOwnership(dir, ownershipOf(kept), snapshot.ownership);
    extractAstParamModes(dir, kept, snapshot.astParamModes);

    const audits = auditLoaded(kept.loaded, relEntry);
    for (const a of audits) {
      for (const s of a.unsafe) {
        snapshot.unsafeSites.push({
          kind: "unsafe",
          file: normalizePath(dir, s.file),
          line: s.line,
          col: s.col,
          detail: s.what,
        });
      }
      for (const s of a.calls) {
        snapshot.unsafeSites.push({
          kind: "c-call",
          file: normalizePath(dir, s.file),
          line: s.line,
          col: s.col,
          detail: s.what,
        });
      }
    }
    for (const m of kept.loaded.modules) {
      if (!isOwnModule(m, rootPkg, hasPackages)) continue;
      extractExternDecls(
        dir,
        m,
        { of: "stmts", node: m.statements },
        snapshot.unsafeSites,
      );
      extractClonesInNode(
        dir,
        m,
        { of: "stmts", node: m.statements },
        "<top-level>",
        snapshot.copies,
      );
    }

    extractImplicitCopies(dir, kept, snapshot.copies);

    const capReport = capabilityReport(kept.loaded, relEntry);
    for (const r of capReport) {
      let existing = capByPkg.get(r.name);
      if (existing === undefined) {
        let caps: { capability: Capability; at: string }[] = [];
        for (const c of r.capabilities) {
          caps.push({
            capability: c.capability,
            at: stripDirPrefix(dir, c.at),
          });
        }
        capByPkg.set(r.name, {
          name: r.name,
          version: r.version,
          capabilities: caps,
        });
      } else {
        let updated = existing!;
        for (const c of r.capabilities) {
          if (!updated.capabilities.some((x) => x.capability === c.capability)) {
            updated.capabilities.push({
              capability: c.capability,
              at: stripDirPrefix(dir, c.at),
            });
          }
        }
        capByPkg.set(r.name, updated);
      }
    }
  }
  for (const [_, r] of capByPkg) snapshot.capabilities.push(r.clone());
  return snapshot;
}

function diffExports(
  base: Ref<Map<string, ExportEntry>>,
  head: Ref<Map<string, ExportEntry>>,
): ApiChange[] {
  let out: ApiChange[] = [];
  for (const [key, h] of head) {
    const b = base.get(key);
    if (b === undefined) {
      out.push({
        kind: "added",
        file: h.file,
        symbolKind: h.symbolKind,
        name: h.name,
        after: h.signature,
      });
    } else if (b.signature !== h.signature || b.symbolKind !== h.symbolKind) {
      out.push({
        kind: "changed",
        file: h.file,
        symbolKind: h.symbolKind,
        name: h.name,
        before: b.signature,
        after: h.signature,
      });
    }
  }
  for (const [key, b] of base) {
    if (!head.has(key)) {
      out.push({
        kind: "removed",
        file: b.file,
        symbolKind: b.symbolKind,
        name: b.name,
        before: b.signature,
      });
    }
  }
  out.sort((a, b) =>
    a.file !== b.file
      ? a.file < b.file
        ? -1
        : 1
      : a.name !== b.name
        ? a.name < b.name
          ? -1
          : 1
        : a.kind < b.kind
          ? -1
          : a.kind > b.kind
            ? 1
            : 0,
  );
  return out;
}

function diffMovedParams(
  base: Ref<RevisionSnapshot>,
  head: Ref<RevisionSnapshot>,
): MovedParam[] {
  let out: MovedParam[] = [];
  let seen = new Set<string>();
  for (const [key, now] of head.ownership) {
    const was = base.ownership.get(key);
    if (was === undefined) continue;
    for (const [param, nowMode] of now.modes) {
      const wasMode = was.modes.get(param);
      if (
        (wasMode === "Ref" || wasMode === "Mut") &&
        nowMode === "owned"
      ) {
        const id = `${now.file}:${now.name}:${param}`;
        if (!seen.has(id)) {
          seen.add(id);
          out.push({
            file: now.file,
            fn: now.name,
            param,
            was: wasMode!,
            now: nowMode,
          });
        }
      }
    }
  }
  // Fallback for functions not instantiated in the checker (e.g. uncalled generics).
  for (const [key, nowModes] of head.astParamModes) {
    const wasModes = base.astParamModes.get(key);
    if (wasModes === undefined) continue;
    const colon = key.lastIndexOf(":");
    const file = colon >= 0 ? key.slice(0, colon) : "";
    const fn = colon >= 0 ? key.slice(colon + 1) : key;
    for (const [param, nowMode] of nowModes) {
      const wasMode = wasModes.get(param);
      if (
        (wasMode === "Ref" || wasMode === "Mut") &&
        nowMode === "owned"
      ) {
        const id = `${file}:${fn}:${param}`;
        if (!seen.has(id)) {
          seen.add(id);
          out.push({
            file,
            fn,
            param,
            was: wasMode!,
            now: nowMode,
          });
        }
      }
    }
  }
  out.sort((a, b) =>
    a.file !== b.file
      ? a.file < b.file
        ? -1
        : 1
      : a.fn !== b.fn
        ? a.fn < b.fn
          ? -1
          : 1
        : a.param < b.param
          ? -1
          : a.param > b.param
            ? 1
            : 0,
  );
  return out;
}

function diffUnsafe(
  base: Ref<UnsafeSite[]>,
  head: Ref<UnsafeSite[]>,
): UnsafeSite[] {
  let counts = new Map<string, usize>();
  for (const s of base) {
    const key = `${s.kind}|${s.file}|${s.detail}`;
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }
  let out: UnsafeSite[] = [];
  for (const s of head) {
    const key = `${s.kind}|${s.file}|${s.detail}`;
    const n = counts.get(key) ?? 0;
    if (n > 0) {
      counts.set(key, n - 1);
    } else {
      out.push({
        kind: s.kind,
        file: s.file,
        line: s.line,
        col: s.col,
        detail: s.detail,
      });
    }
  }
  out.sort((a, b) =>
    a.file !== b.file
      ? a.file < b.file
        ? -1
        : 1
      : a.line !== b.line
        ? a.line < b.line
          ? -1
          : 1
        : a.col < b.col
          ? -1
          : a.col > b.col
            ? 1
            : 0,
  );
  return out;
}

function diffCapabilities(
  base: Ref<Reached[]>,
  head: Ref<Reached[]>,
): CapabilityGain[] {
  let out: CapabilityGain[] = [];
  for (const a of head) {
    let matchedIdx: usize | undefined = undefined;
    for (let i: usize = 0; i < base.length; i++) {
      if (base[i]!.name === a.name) {
        matchedIdx = i;
        break;
      }
    }
    if (matchedIdx === undefined && base.length === 1 && head.length === 1)
      matchedIdx = 0;
    for (const c of a.capabilities) {
      let had = false;
      if (matchedIdx !== undefined) {
        const b: Ref<Reached> = base[matchedIdx!]!;
        had = b.capabilities.some((x) => x.capability === c.capability);
      }
      if (!had) {
        out.push({
          pkg: a.name,
          capability: c.capability,
          at: c.at,
        });
      }
    }
  }
  out.sort((a, b) =>
    a.pkg !== b.pkg
      ? a.pkg < b.pkg
        ? -1
        : 1
      : a.capability < b.capability
        ? -1
        : a.capability > b.capability
          ? 1
          : 0,
  );
  return out;
}

function diffCopies(
  base: Ref<HiddenCopy[]>,
  head: Ref<HiddenCopy[]>,
): HiddenCopy[] {
  let counts = new Map<string, usize>();
  for (const c of base) {
    const key = `${c.kind}|${c.file}|${c.fn}|${c.detail}`;
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }
  let out: HiddenCopy[] = [];
  for (const c of head) {
    const key = `${c.kind}|${c.file}|${c.fn}|${c.detail}`;
    const n = counts.get(key) ?? 0;
    if (n > 0) {
      counts.set(key, n - 1);
    } else {
      out.push({
        kind: c.kind,
        file: c.file,
        line: c.line,
        col: c.col,
        fn: c.fn,
        detail: c.detail,
      });
    }
  }
  out.sort((a, b) =>
    a.file !== b.file
      ? a.file < b.file
        ? -1
        : 1
      : a.line !== b.line
        ? a.line < b.line
          ? -1
          : 1
        : a.col < b.col
          ? -1
          : a.col > b.col
            ? 1
            : 0,
  );
  return out;
}

// Compares `base` and `head` commits in `repoDir` (optionally scoped to `entry`) by checking out
// each commit into a temporary detached git worktree and cleaning it up in `finally`.
export function reviewCommits(
  repoDir: string,
  base: string,
  head: string,
  entry?: string,
): ReviewReport throws Error {
  validateGitRef(base);
  validateGitRef(head);
  const absRepo = resolve(repoDir);
  const top = git(absRepo, "rev-parse", "--show-toplevel");
  if (top.status !== 0)
    throw new Error(
      `'${repoDir}' is not in a git repository; 'fishc review' compares two commits`,
    );
  const rawRoot = new TextDecoder().decode(top.stdout).trim();
  let root = rawRoot;
  try {
    root = realpathSync(rawRoot);
  } catch (_e) {}
  let relEntry: string | undefined = undefined;
  if (entry !== undefined) {
    const fullEntry = resolve(absRepo, entry!);
    let resolvedEntry = fullEntry;
    if (existsSync(fullEntry)) {
      try {
        resolvedEntry = realpathSync(fullEntry);
      } catch (_e) {}
    }
    relEntry = relative(root, resolvedEntry);
  }

  const checkoutAndAnalyze = (rev: string): RevisionSnapshot throws Error => {
    let dir = "";
    try {
      dir = realpathSync(mkdtempSync(join(tmpdir(), "fishc-review-")));
    } catch (e) {
      throw new Error(
        `cannot create temporary directory: ${e instanceof Error || e instanceof IoError ? e.message : "io error"}`,
      );
    }
    let worktreeAdded = false;
    try {
      const added = git(
        root,
        "worktree",
        "add",
        "--detach",
        "--quiet",
        dir,
        `${rev}^{commit}`,
      );
      if (added.status !== 0) {
        throw new Error(
          `cannot check out '${rev}': ${firstLine(new TextDecoder().decode(added.stderr))}`,
        );
      }
      worktreeAdded = true;
      return analyzeWorktree(dir, rev, relEntry);
    } finally {
      if (worktreeAdded) git(root, "worktree", "remove", "--force", dir);
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  };

  const baseSnap = checkoutAndAnalyze(base);
  const headSnap = checkoutAndAnalyze(head);

  return {
    base,
    head,
    apiChanges: diffExports(baseSnap.exports, headSnap.exports),
    movedParams: diffMovedParams(baseSnap, headSnap),
    newUnsafe: diffUnsafe(baseSnap.unsafeSites, headSnap.unsafeSites),
    capabilitiesGained: diffCapabilities(
      baseSnap.capabilities,
      headSnap.capabilities,
    ),
    newCopies: diffCopies(baseSnap.copies, headSnap.copies),
  };
}

export function formatReviewText(report: Ref<ReviewReport>): string {
  let lines: string[] = [
    `Review summary: ${report.base}..${report.head}`,
    "",
  ];

  lines.push(`Exported API changes (${report.apiChanges.length}):`);
  if (report.apiChanges.length === 0) {
    lines.push("  none");
  } else {
    for (const c of report.apiChanges) {
      if (c.kind === "added") {
        lines.push(`  + [${c.file}] ${c.after ?? c.name}`);
      } else if (c.kind === "removed") {
        lines.push(`  - [${c.file}] ${c.before ?? c.name}`);
      } else {
        lines.push(`  ~ [${c.file}] ${c.name}`);
        lines.push(`      was: ${c.before ?? ""}`);
        lines.push(`      now: ${c.after ?? ""}`);
      }
    }
  }
  lines.push("");

  lines.push(
    `Parameters now moving instead of borrowing (${report.movedParams.length}):`,
  );
  if (report.movedParams.length === 0) {
    lines.push("  none");
  } else {
    for (const m of report.movedParams) {
      const target =
        m.param === "this" ? "'this'" : `parameter '${m.param}'`;
      lines.push(
        `  - [${m.file}] ${m.fn}: ${target} is now ${m.now} (was ${m.was})`,
      );
    }
  }
  lines.push("");

  lines.push(`New unsafe blocks and C calls (${report.newUnsafe.length}):`);
  if (report.newUnsafe.length === 0) {
    lines.push("  none");
  } else {
    for (const u of report.newUnsafe) {
      lines.push(`  - ${u.file}:${u.line}:${u.col}: ${u.detail}`);
    }
  }
  lines.push("");

  lines.push(`Capabilities gained (${report.capabilitiesGained.length}):`);
  if (report.capabilitiesGained.length === 0) {
    lines.push("  none");
  } else {
    for (const cap of report.capabilitiesGained) {
      lines.push(`  + ${cap.pkg}: ${cap.capability} (${cap.at})`);
    }
  }
  lines.push("");

  lines.push(`New hidden copies (${report.newCopies.length}):`);
  if (report.newCopies.length === 0) {
    lines.push("  none");
  } else {
    for (const cp of report.newCopies) {
      const label = cp.kind === "clone" ? "clone" : "implicit copy";
      lines.push(
        `  - ${cp.file}:${cp.line}:${cp.col} (${cp.fn}, ${label}): ${cp.detail}`,
      );
    }
  }

  return lines.join("\n");
}

function mdCode(text: string): string {
  return `\`${text.replaceAll("`", "'")}\``;
}

export function formatReviewMarkdown(report: Ref<ReviewReport>): string {
  let lines: string[] = [
    `## Fish Review Summary: ${mdCode(`${report.base}..${report.head}`)}`,
    "",
  ];

  lines.push(`### Exported API Changes (${report.apiChanges.length})`);
  if (report.apiChanges.length === 0) {
    lines.push("None.");
  } else {
    for (const c of report.apiChanges) {
      if (c.kind === "added") {
        lines.push(
          `- **Added** (${mdCode(c.file)}): ${mdCode(c.after ?? c.name)}`,
        );
      } else if (c.kind === "removed") {
        lines.push(
          `- **Removed** (${mdCode(c.file)}): ${mdCode(c.before ?? c.name)}`,
        );
      } else {
        lines.push(
          `- **Changed** (${mdCode(c.file)}) ${mdCode(c.name)}: ${mdCode(c.before ?? "")} -> ${mdCode(c.after ?? "")}`,
        );
      }
    }
  }
  lines.push("");

  lines.push(
    `### Parameters Now Moving Instead of Borrowing (${report.movedParams.length})`,
  );
  if (report.movedParams.length === 0) {
    lines.push("None.");
  } else {
    for (const m of report.movedParams) {
      lines.push(
        `- ${mdCode(`${m.file}:${m.fn}`)}: ${mdCode(m.param)} changed from ${mdCode(m.was)} to ${mdCode(m.now)}`,
      );
    }
  }
  lines.push("");

  lines.push(
    `### New Unsafe Blocks and C Calls (${report.newUnsafe.length})`,
  );
  if (report.newUnsafe.length === 0) {
    lines.push("None.");
  } else {
    for (const u of report.newUnsafe) {
      lines.push(
        `- ${mdCode(`${u.file}:${u.line}:${u.col}`)}: ${u.detail}`,
      );
    }
  }
  lines.push("");

  lines.push(`### Capabilities Gained (${report.capabilitiesGained.length})`);
  if (report.capabilitiesGained.length === 0) {
    lines.push("None.");
  } else {
    for (const cap of report.capabilitiesGained) {
      lines.push(
        `- ${mdCode(cap.pkg)}: gained ${mdCode(cap.capability)} (${cap.at})`,
      );
    }
  }
  lines.push("");

  lines.push(`### New Hidden Copies (${report.newCopies.length})`);
  if (report.newCopies.length === 0) {
    lines.push("None.");
  } else {
    for (const cp of report.newCopies) {
      const label = cp.kind === "clone" ? "clone" : "implicit copy";
      lines.push(
        `- ${mdCode(`${cp.file}:${cp.line}:${cp.col}`)} in ${mdCode(cp.fn)} (${label}): ${mdCode(cp.detail)}`,
      );
    }
  }

  return lines.join("\n");
}

export function formatReviewJson(report: Ref<ReviewReport>): string {
  const api = report.apiChanges.map((c) => {
    const before =
      c.before !== undefined ? `,"before":${JSON.stringify(c.before!)}` : "";
    const after =
      c.after !== undefined ? `,"after":${JSON.stringify(c.after!)}` : "";
    return `{"kind":${JSON.stringify(c.kind)},"file":${JSON.stringify(c.file)},"symbolKind":${JSON.stringify(c.symbolKind)},"name":${JSON.stringify(c.name)}${before}${after}}`;
  });
  const moved = report.movedParams.map(
    (m) =>
      `{"file":${JSON.stringify(m.file)},"function":${JSON.stringify(m.fn)},"param":${JSON.stringify(m.param)},"was":${JSON.stringify(m.was)},"now":${JSON.stringify(m.now)}}`,
  );
  const uns = report.newUnsafe.map(
    (u) =>
      `{"kind":${JSON.stringify(u.kind)},"file":${JSON.stringify(u.file)},"line":${u.line},"col":${u.col},"detail":${JSON.stringify(u.detail)}}`,
  );
  const caps = report.capabilitiesGained.map(
    (cap) =>
      `{"package":${JSON.stringify(cap.pkg)},"capability":${JSON.stringify(cap.capability)},"at":${JSON.stringify(cap.at)}}`,
  );
  const copies = report.newCopies.map(
    (cp) =>
      `{"kind":${JSON.stringify(cp.kind)},"file":${JSON.stringify(cp.file)},"line":${cp.line},"col":${cp.col},"function":${JSON.stringify(cp.fn)},"detail":${JSON.stringify(cp.detail)}}`,
  );
  return `{"version":1,"base":${JSON.stringify(report.base)},"head":${JSON.stringify(report.head)},"apiChanges":[${api.join(",")}],"movedParams":[${moved.join(",")}],"newUnsafe":[${uns.join(",")}],"capabilitiesGained":[${caps.join(",")}],"newCopies":[${copies.join(",")}]}`;
}
