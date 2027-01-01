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

const BATCH_FORMAT = "batch-1";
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

const MAIN_DECL_RE = /^(?:export\s+)?(?:async\s+)?function\s+main\s*\(/;
const MAIN_CALL_RE = /\bmain\s*\(/;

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

// A group of eligible cases from one multi-case file, referenced by their indices in the
// caller's program list.
export type FileBatch = {
  fileName: string;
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

// Inspects a case source for a single top-level `main` declaration with no recursive `main(...)`
// calls elsewhere in the file.
export function analyzeCaseMain(src: string): CaseMainInfo | undefined {
  const lines = src.split("\n");
  let foundLine: i64 = -1;
  let isAsync = false;
  for (let i: usize = 0; i < lines.length; i++) {
    const line = lines[i]!;
    const m = MAIN_DECL_RE.exec(line);
    if (m !== null) {
      if (foundLine >= 0) return undefined;
      foundLine = i as i64;
      isAsync = m[0]!.includes("async");
      const rest = line.slice(m[0]!.length as i64);
      if (MAIN_CALL_RE.test(rest)) return undefined;
    } else if (MAIN_CALL_RE.test(line)) {
      return undefined;
    }
  }
  if (foundLine < 0) return undefined;
  let header = "";
  for (let i: usize = foundLine as usize; i < lines.length; i++) {
    const line = lines[i]!;
    const brace = line.indexOf("{");
    if (brace >= 0) {
      header += line.slice(0, brace);
      break;
    }
    header += line + "\n";
  }
  const throwsClause = /\bthrows\b/.test(header);
  return { lineIndex: foundLine as usize, isAsync, throwsClause };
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
// input, non-zero exit code, relative import, or argv inspection.
export function isBatchEligible(p: Ref<Program>): boolean {
  if (p.problem !== "") return false;
  if (!p.name.includes(" > ")) return false;
  if (p.label === "" || !p.label.endsWith(".fsh")) return false;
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
  if (src.includes("process.argv") || src.includes("Bun.argv")) return false;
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
    ? `export async function ${entryName}(`
    : `export function ${entryName}(`;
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

// Partitions `programs` into file batches (for files with 2+ eligible cases) and standalone
// singles (single-case files, directory programs, ineligible cases, and files with only 1 eligible
// case). Every index 0..programs.length-1 appears in either one batch or `singles`.
export function planFileBatches(programs: Ref<Program[]>): BatchPlan {
  let byFile = new Map<string, usize[]>();
  let fileOrder: string[] = [];
  let singles: usize[] = [];
  for (let i: usize = 0; i < programs.length; i++) {
    const p = programs[i]!.clone();
    if (!isBatchEligible(p)) {
      singles.push(i);
      continue;
    }
    const file = caseFileName(p);
    let group = byFile.get(file);
    if (group === undefined) {
      fileOrder.push(file.clone());
      byFile.set(file, [i]);
    } else {
      let next = group!.clone();
      next.push(i);
      byFile.set(file, next);
    }
  }
  let batches: FileBatch[] = [];
  for (const file of fileOrder) {
    const indices = byFile.get(file)!;
    if (indices.length < 2) {
      for (const idx of indices) singles.push(idx);
      continue;
    }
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
    batches.push({ fileName: file.clone(), programIndices: indices.clone() });
  }
  return { batches, singles };
}

// Writes rewritten case modules (each under its own `<caseName>.fsh` filename) and
// `batch_main.fsh` into `batchDir`.
export function writeBatchFiles(
  batchDir: string,
  programs: Ref<Program[]>,
): MaterializedBatch | undefined throws IoError {
  mkdirSync(batchDir, { recursive: true });
  let cases: BatchCase[] = [];
  let rewrittenSources: string[] = [];
  for (let i: usize = 0; i < programs.length; i++) {
    const p = programs[i]!.clone();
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
