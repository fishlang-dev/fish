// File-level batching for the golden runner: plain output-only cases of a multi-case file are
// compiled as modules of one generated dispatcher program so codegen, clang and linking run once
// per file instead of once per case, while each case executes in its own process with its own
// module filename preserved for panic locations and messages.
import { createHash } from "node:crypto";
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { join } from "node:path";
import { cacheable } from "./goldencache.fsh";
import {
  binaryName,
  directive,
  type Outcome,
  type Program,
} from "./harness.fsh";

const BATCH_FORMAT = "batch-2";
const MAX_TIMEOUT: i64 = 120;
const SYSTEMS = ["linux", "darwin"];

// Directives that disqualify a case from file-level batching because they alter compilation,
// check build diagnostics, pass custom runtime inputs, or expect non-plain outcomes.
const DISALLOWED_DIRECTIVES = [
  "error",
  "errors",
  "warning",
  "note",
  "panic",
  "fails",
  "stderr",
  "mode",
  "link",
  "flag",
  "stdin",
  "args",
  "env",
  "allocs",
  "ir",
  "ir-not",
];

const MAIN_DECL_RE = /^(?:export\s+)?(?:async\s+)?function\s+main\s*\(\s*\)/;
const MAIN_CALL_RE = /\bmain\s*\(/;
const MODULE_LABEL_RE = /^[\w-]+\.fsh$/;
const ARGV_RE = /\bargv\b/;

// Details extracted from a case's top-level `main` declaration.
export type CaseMainInfo = {
  lineIndex: usize;
  isAsync: boolean;
  throwsClause: boolean;
};

// Metadata for one case compiled into a file's batch binary.
export type BatchCase = {
  index: usize;
  caseName: string;
  moduleFile: string;
  entryName: string;
  isAsync: boolean;
  throwsClause: boolean;
};

// A group of eligible cases from one multi-case file (partitioned by sync/async), referenced by
// their indices in the caller's program list.
export type FileBatch = {
  fileName: string;
  isAsync: boolean;
  programIndices: usize[];
};

// Result of partitioning a program list into file batches (2+ cases each) and standalone singles.
export type BatchPlan = {
  batches: FileBatch[];
  singles: usize[];
};

// A batch directory written to disk, ready to compile `mainFile`.
export type MaterializedBatch = {
  dir: string;
  mainFile: string;
  cases: BatchCase[];
};

// Stored metadata for a cached batch build in `result.json`.
type KeptBatch = {
  stdout: string;
  stderr: string;
  exitCode: i64;
};

// Returns the parent multi-case filename (e.g. "abort.fsh") for a case program, or "" otherwise.
export function caseFileName(p: Ref<Program>): string {
  const at = p.name.indexOf(" > ");
  return at > 0 ? p.name.slice(0, at) : "";
}

// Returns the case's local name (e.g. "abort_clone") for a case program, or "" otherwise.
export function caseLocalName(p: Ref<Program>): string {
  const at = p.name.indexOf(" > ");
  return at > 0 ? p.name.slice(at + 3) : "";
}

// Returns whether a case's module filename is safe and cannot collide with `batch_main.fsh`.
export function isValidModuleLabel(label: string): boolean {
  return MODULE_LABEL_RE.test(label) && label !== "batch_main.fsh";
}

// Inspects a case source for a single top-level `main()` declaration with empty parameters,
// void (or Promise<void> for async) return type, and no recursive `main(...)` calls elsewhere.
export function analyzeCaseMain(src: string): CaseMainInfo | undefined {
  const lines = src.split("\n");
  let foundLine: i64 = -1;
  let isAsync = false;
  let afterParams = "";
  for (let i: usize = 0; i < lines.length; i++) {
    const line = lines[i]!;
    const m = MAIN_DECL_RE.exec(line);
    if (m !== null) {
      if (foundLine >= 0) return undefined;
      foundLine = i as i64;
      isAsync = m[0]!.includes("async");
      afterParams = line.slice(m[0]!.length as i64);
      if (MAIN_CALL_RE.test(afterParams)) return undefined;
    } else if (MAIN_CALL_RE.test(line)) {
      return undefined;
    }
  }
  if (foundLine < 0) return undefined;
  let header = "";
  let foundBrace = false;
  for (let i: usize = foundLine as usize; i < lines.length; i++) {
    const seg = i === (foundLine as usize) ? afterParams : lines[i]!;
    const brace = seg.indexOf("{");
    if (brace >= 0) {
      header += seg.slice(0, brace);
      foundBrace = true;
      break;
    }
    header += seg + "\n";
  }
  if (!foundBrace) return undefined;
  const throwsMatch = /\bthrows\b/.exec(header);
  const throwsClause = throwsMatch !== null;
  const beforeThrows =
    throwsMatch !== null ? header.slice(0, header.indexOf("throws")) : header;
  const retPart = beforeThrows.trim();
  if (retPart !== "") {
    if (!retPart.startsWith(":")) return undefined;
    const retType = retPart.slice(1).trim();
    if (isAsync) {
      if (retType !== "Promise<void>") return undefined;
    } else {
      if (retType !== "void") return undefined;
    }
  }
  return { lineIndex: foundLine as usize, isAsync, throwsClause };
}

function isPureConstLine(trimmed: string): boolean {
  const eq = trimmed.indexOf("=");
  if (eq < 0) return false;
  const rhs = trimmed.slice(eq + 1).trim();
  if (rhs === "") return false;
  // Reject any initializer that can invoke functions, construct structs/disposers,
  // inspect runtime state, or await at module startup.
  if (
    rhs.includes("(") ||
    rhs.includes("{") ||
    rhs.includes("=>") ||
    rhs.includes("${") ||
    /\b(new|await|process|Bun|Symbol|throw|comptime)\b/.test(rhs)
  ) {
    return false;
  }
  return true;
}

// Conservatively checks that a case contains only pure top-level declarations (no top-level
// executable statements, `let`/`var`/`using`, `@init`, top-level `await`, or runtime `const`
// initializers/disposers that would execute across all cases in a batch).
export function hasOnlyPureTopLevel(src: string): boolean {
  const lines = src.split("\n");
  let braceDepth: i64 = 0;
  let parenDepth: i64 = 0;
  let bracketDepth: i64 = 0;
  let inBlockComment = false;
  let inImport = false;
  let inTypeDecl = false;

  for (let li: usize = 0; li < lines.length; li++) {
    const line = lines[li]!;
    const atTop =
      !inBlockComment &&
      braceDepth === 0 &&
      parenDepth === 0 &&
      bracketDepth === 0;
    if (atTop) {
      const trimmed = line.trim();
      if (
        trimmed !== "" &&
        !trimmed.startsWith("//") &&
        !trimmed.startsWith("/*")
      ) {
        if (/^@init\b/.test(trimmed)) return false;
        if (trimmed.startsWith("@")) {
          // Non-@init decorator line; declaration follows on a later line.
        } else if (/^import\s+(?:type\s+)?[\{*A-Za-z_]/.test(trimmed)) {
          inImport = true;
          inTypeDecl = false;
        } else if (
          /^(?:export\s+)?(?:declare\s+)?(?:abstract\s+)?(?:type|interface|enum|class|namespace)\b/.test(
            trimmed,
          )
        ) {
          inImport = false;
          inTypeDecl = /^(?:export\s+)?(?:declare\s+)?type\b/.test(trimmed);
        } else if (
          /^(?:export\s+)?(?:declare\s+)?(?:async\s+)?function\b/.test(trimmed)
        ) {
          inImport = false;
          inTypeDecl = false;
        } else if (/^export\s+(?:\{|type\b)/.test(trimmed)) {
          inImport = false;
          inTypeDecl = false;
        } else if (/^(?:export\s+)?const\b/.test(trimmed)) {
          inImport = false;
          inTypeDecl = false;
          if (!isPureConstLine(trimmed)) return false;
        } else if (
          inTypeDecl &&
          (trimmed.startsWith("|") || trimmed.startsWith("&"))
        ) {
          // Continuation of a multi-line union or intersection type alias.
        } else {
          return false;
        }
      }
    }

    // Scan characters to track nesting and block comments, and reject trailing top-level
    // statements placed on the same line after a closing `}`.
    let i: usize = 0;
    const n = line.length;
    let inSingle = false;
    let inDouble = false;
    let inTemplate = false;
    let closedTopBrace = false;
    while (i < n) {
      const ch = line.slice(i as i64, (i + 1) as i64);
      const next = i + 1 < n ? line.slice((i + 1) as i64, (i + 2) as i64) : "";
      if (inBlockComment) {
        if (ch === "*" && next === "/") {
          inBlockComment = false;
          i += 2;
        } else {
          i++;
        }
        continue;
      }
      if (inSingle) {
        if (ch === "\\") i += 2;
        else {
          if (ch === "'") inSingle = false;
          i++;
        }
        continue;
      }
      if (inDouble) {
        if (ch === "\\") i += 2;
        else {
          if (ch === '"') inDouble = false;
          i++;
        }
        continue;
      }
      if (inTemplate) {
        if (ch === "\\") i += 2;
        else {
          if (ch === "`") inTemplate = false;
          i++;
        }
        continue;
      }
      if (ch === "/" && next === "/") break;
      if (ch === "/" && next === "*") {
        inBlockComment = true;
        i += 2;
        continue;
      }
      if (ch === "'") {
        inSingle = true;
        i++;
        continue;
      }
      if (ch === '"') {
        inDouble = true;
        i++;
        continue;
      }
      if (ch === "`") {
        inTemplate = true;
        i++;
        continue;
      }
      if (closedTopBrace) {
        if (ch !== " " && ch !== "\t" && ch !== ";") {
          const rest = line.slice(i as i64).trim();
          if (inImport && rest.startsWith("from ")) {
            inImport = false;
            break;
          }
          return false;
        }
      }
      if (ch === "{") braceDepth++;
      else if (ch === "}") {
        braceDepth--;
        if (braceDepth < 0) return false;
        if (braceDepth === 0 && parenDepth === 0 && bracketDepth === 0) {
          closedTopBrace = true;
        }
      } else if (ch === "(") parenDepth++;
      else if (ch === ")") {
        parenDepth--;
        if (parenDepth < 0) return false;
      } else if (ch === "[") bracketDepth++;
      else if (ch === "]") {
        bracketDepth--;
        if (bracketDepth < 0) return false;
      }
      i++;
    }
    if (
      !inBlockComment &&
      braceDepth === 0 &&
      parenDepth === 0 &&
      bracketDepth === 0
    ) {
      if (inImport && line.includes(" from ")) inImport = false;
      if (inTypeDecl && line.trim().endsWith(";")) inTypeDecl = false;
    }
  }
  return (
    !inBlockComment &&
    braceDepth === 0 &&
    parenDepth === 0 &&
    bracketDepth === 0
  );
}

function hasValidOs(src: string): boolean {
  for (const named of directive(src, "os")) {
    if (!SYSTEMS.includes(named.trim())) return false;
  }
  return true;
}

function hasValidTimeout(src: string): boolean {
  const given = directive(src, "timeout");
  if (given.length === 0) return true;
  if (given.length > 1) return false;
  const text = given[0]!.trim();
  const seconds = /^[1-9][0-9]{0,2}$/.test(text) ? (parseInt(text) ?? 0) : 0;
  return seconds >= 1 && seconds <= MAX_TIMEOUT;
}

// Whether a golden program is eligible to be compiled into its file's shared batch binary:
// a valid multi-case output-only program with no special mode, flag, error, diagnostic, runtime
// input, non-zero exit code, relative import, argv inspection, or top-level runtime code.
export function isBatchEligible(p: Ref<Program>): boolean {
  if (p.problem !== "") return false;
  if (!p.name.includes(" > ")) return false;
  if (!isValidModuleLabel(p.label)) return false;
  const src = p.src;
  for (const key of DISALLOWED_DIRECTIVES) {
    if (directive(src, key).length > 0) return false;
  }
  for (const code of directive(src, "exit")) {
    if (code.trim() !== "0") return false;
  }
  if (!hasValidOs(src)) return false;
  if (!hasValidTimeout(src)) return false;
  if (!cacheable(src)) return false;
  if (ARGV_RE.test(src)) return false;
  if (!hasOnlyPureTopLevel(src)) return false;
  return analyzeCaseMain(src) !== undefined;
}

// Rewrites a case's top-level `main` declaration in place to `export [async] function <entryName>`
// on the exact same line so source line numbers and panic locations match the original case file.
export function rewriteCaseModule(
  src: string,
  entryName: string,
): string | undefined {
  const info = analyzeCaseMain(src);
  if (info === undefined) return undefined;
  if (src.includes(entryName)) return undefined;
  let lines = src.split("\n");
  const line = lines[info.lineIndex]!;
  const m = MAIN_DECL_RE.exec(line);
  if (m === null) return undefined;
  const prefix = info.isAsync
    ? `export async function ${entryName}()`
    : `export function ${entryName}()`;
  lines[info.lineIndex] = prefix + line.slice(m[0]!.length as i64);
  return lines.join("\n");
}

// Generates the combined dispatcher module `batch_main.fsh` that imports each case module and
// dispatches by the first CLI argument (case index).
export function generateBatchDispatcher(cases: Ref<BatchCase[]>): string {
  let out: string[] = [];
  let anyAsync = false;
  for (const c of cases) {
    if (c.isAsync) anyAsync = true;
    out.push(`import { ${c.entryName} } from "./${c.moduleFile}";`);
  }
  out.push("");
  out.push(
    anyAsync
      ? "async function main(): Promise<void> {"
      : "function main(): void {",
  );
  out.push("  const args = process.argv.slice(2);");
  out.push('  const id = args.length > 0 ? args[0]! : "";');
  for (let i: usize = 0; i < cases.length; i++) {
    const c = cases[i]!.clone();
    const cond =
      i === 0
        ? `  if (id === "${c.index}") {`
        : `  } else if (id === "${c.index}") {`;
    out.push(cond);
    const call = c.isAsync ? `await ${c.entryName}();` : `${c.entryName}();`;
    if (c.throwsClause) {
      out.push("    try {");
      out.push(`      ${call}`);
      out.push("    } catch (e) {");
      out.push("      console.error(e);");
      out.push("      process.exit(1);");
      out.push("    }");
    } else {
      out.push(`    ${call}`);
    }
  }
  if (cases.length > 0) {
    out.push("  } else {");
    out.push("    console.error(`unknown batch case: ${id}`);");
    out.push("    process.exit(2);");
    out.push("  }");
  } else {
    out.push("  console.error(`unknown batch case: ${id}`);");
    out.push("  process.exit(2);");
  }
  out.push("}");
  out.push("");
  return out.join("\n");
}

// Partitions `programs` into file batches (grouped by file and sync/async, with 2+ eligible cases
// each, sorted deterministically by case name) and standalone singles. Every index
// 0..programs.length-1 appears in either one batch or `singles`.
export function planFileBatches(programs: Ref<Program[]>): BatchPlan {
  let byGroup = new Map<string, usize[]>();
  let groupMeta = new Map<string, { fileName: string; isAsync: boolean }>();
  let groupOrder: string[] = [];
  let singles: usize[] = [];
  for (let i: usize = 0; i < programs.length; i++) {
    const p = programs[i]!.clone();
    if (!isBatchEligible(p)) {
      singles.push(i);
      continue;
    }
    const info = analyzeCaseMain(p.src);
    if (info === undefined) {
      singles.push(i);
      continue;
    }
    const file = caseFileName(p);
    const key = `${file}\0${info!.isAsync ? "async" : "sync"}`;
    let group = byGroup.get(key);
    if (group === undefined) {
      groupOrder.push(key.clone());
      groupMeta.set(key.clone(), { fileName: file, isAsync: info!.isAsync });
      byGroup.set(key, [i]);
    } else {
      let next = group!.clone();
      next.push(i);
      byGroup.set(key, next);
    }
  }
  let batches: FileBatch[] = [];
  for (const key of groupOrder) {
    let indices = byGroup.get(key)!.clone();
    if (indices.length < 2) {
      for (const idx of indices) singles.push(idx);
      continue;
    }
    // Sort deterministically by case name so timing-driven execution order never thrashes cache keys.
    indices.sort((a, b) => {
      const na = programs[a]!.name;
      const nb = programs[b]!.name;
      return na < nb ? -1 : na > nb ? 1 : 0;
    });
    // Guard against duplicate module filenames within a batch.
    let seenLabels = new Set<string>();
    let unique = true;
    for (const idx of indices) {
      const lbl = programs[idx]!.label;
      if (seenLabels.has(lbl)) {
        unique = false;
        break;
      }
      seenLabels.add(lbl.clone());
    }
    if (!unique) {
      for (const idx of indices) singles.push(idx);
      continue;
    }
    const meta = groupMeta.get(key)!;
    batches.push({
      fileName: meta.fileName.clone(),
      isAsync: meta.isAsync,
      programIndices: indices,
    });
  }
  return { batches, singles };
}

// Writes rewritten case modules (each under its own `<caseName>.fsh` filename) and
// `batch_main.fsh` into `batchDir`.
export function writeBatchFiles(
  batchDir: string,
  programs: Ref<Program[]>,
): MaterializedBatch | undefined throws IoError {
  let cases: BatchCase[] = [];
  let rewrittenSources: string[] = [];
  let seenFiles = new Set<string>();
  for (let i: usize = 0; i < programs.length; i++) {
    const p = programs[i]!.clone();
    if (!isValidModuleLabel(p.label)) return undefined;
    if (seenFiles.has(p.label)) return undefined;
    seenFiles.add(p.label.clone());
    const info = analyzeCaseMain(p.src);
    if (info === undefined) return undefined;
    const entryName = `case_${i}_main`;
    const rewritten = rewriteCaseModule(p.src, entryName);
    if (rewritten === undefined) return undefined;
    rewrittenSources.push(rewritten!);
    cases.push({
      index: i,
      caseName: caseLocalName(p),
      moduleFile: p.label.clone(),
      entryName,
      isAsync: info!.isAsync,
      throwsClause: info!.throwsClause,
    });
  }
  mkdirSync(batchDir, { recursive: true });
  for (let i: usize = 0; i < programs.length; i++) {
    writeFileSync(join(batchDir, cases[i]!.moduleFile), rewrittenSources[i]!);
  }
  const mainFile = join(batchDir, "batch_main.fsh");
  writeFileSync(mainFile, generateBatchDispatcher(cases));
  return { dir: batchDir, mainFile, cases };
}

// Computes a deterministic cache key for a file batch from its filename, build flags, and
// ordered case names, module filenames, and sources.
export function batchBuildKey(
  fileName: string,
  flags: Ref<string[]>,
  programs: Ref<Program[]>,
): string {
  let hash = createHash("sha256");
  hash.update(`${BATCH_FORMAT}\0${fileName}\0${flags.join("\0")}\0`);
  for (const p of programs) {
    hash.update(`${p.name}\0${p.label}\0${p.src}\0`);
  }
  return hash.digest("hex").slice(0, 32);
}

// Where a file batch's kept binary lives in its cache entry.
export function keptBatchBinaryPath(entry: string, fileName: string): string {
  return join(entry, `batch_${binaryName(fileName)}`);
}

// Returns the kept batch binary path if `entry` holds a successful batch build, or undefined.
export function keptBatchBinary(
  entry: string,
  fileName: string,
): string | undefined {
  try {
    const k = JSON.parse<KeptBatch>(
      readFileSync(join(entry, "result.json"), "utf8"),
    );
    if (k.exitCode !== 0) return undefined;
    const bin = keptBatchBinaryPath(entry, fileName);
    return existsSync(bin) ? bin : undefined;
  } catch (_e) {
    return undefined;
  }
}

function uniqueBatchStaging(entry: string): string {
  const rand = Math.floor(Math.random() * 1000000000.0) as i64;
  return `${entry}.${process.pid}.${rand}`;
}

// Atomically stores a successful batch build in `entry`, returning the kept binary path (or `out`
// if not kept).
export function keepBatchBuild(
  entry: string,
  built: Ref<Outcome>,
  out: string,
  fileName: string,
): string {
  if (built.timedOut || built.signal !== "" || built.exitCode !== 0) return out;
  if (out === "" || !existsSync(out)) return out;
  const staging = uniqueBatchStaging(entry);
  try {
    mkdirSync(staging, { recursive: true });
    copyFileSync(out, join(staging, `batch_${binaryName(fileName)}`));
    const kept: KeptBatch = {
      stdout: built.stdout,
      stderr: built.stderr,
      exitCode: built.exitCode,
    };
    writeFileSync(join(staging, "result.json"), JSON.stringify(kept));
    renameSync(staging, entry);
    return keptBatchBinaryPath(entry, fileName);
  } catch (_e) {
    try {
      rmSync(staging, { recursive: true, force: true });
    } catch (_e2) {}
    return out;
  }
}
