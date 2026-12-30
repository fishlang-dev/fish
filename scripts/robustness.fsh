// Robustness fuzzer and pipeline-invariant engine for the Fish compiler.
//
// Mutates real Fish programs from the test corpus with a deterministic PRNG so inputs reach the
// parser, type checker, borrow checker, lowering, and code generator rather than dying in the
// lexer. Asserts the compiler's error contract (bounded execution, no internal crash or panic, and
// every reported diagnostic span within the file it names), reduces failing programs with the
// compiler's reducer, and verifies the pipeline invariants:
//   1. Print-then-parse round-trip preserves AST structure and is formatting-idempotent.
//   2. Applying a rewrite table twice is idempotent.
//   3. Node IDs are positive and unique after lowering and macro expansion.
//   4. Two separate compiler processes emit identical LLVM IR.

import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { dirname, join, resolve } from "std:path";
import {
  nextId,
  nodeIdOf,
  Rewrites,
  walk,
  type AnyNode,
  type Ids,
} from "../src/nodes.fsh";
import { parse, type Expr, type Stmt } from "../src/parser.fsh";
import { format, programShape } from "../src/printer.fsh";
import { cloneExpr, rebuiltStmts } from "../src/rebuild.fsh";
import { closing, reduce } from "../src/reduce.fsh";
import { nodeSpanKey } from "../src/walk.fsh";
import { environment, programsOf, ran } from "../tests/harness.fsh";

// Deterministic 31-bit linear congruential PRNG (non-overflowing in i64).
export class Rng {
  state: i64;

  constructor(seed: i64) {
    let s = seed % 2147483647;
    if (s <= 0) s += 2147483646;
    this.state = s;
  }

  next(this: Mut<this>): i64 {
    this.state = (this.state * 1103515245 + 12345) % 2147483648;
    return (this.state / 256) % 8388608;
  }

  below(this: Mut<this>, n: i64): i64 {
    if (n <= 1) return 0;
    return this.next() % n;
  }

  chance(this: Mut<this>, num: i64, den: i64): boolean {
    return this.below(den) < num;
  }

  pick(this: Mut<this>, items: Ref<string[]>): string {
    return items[this.below(items.length as i64) as usize]!;
  }
}

export type SeedProgram = {
  name: string;
  file: string;
  src: string;
};

export type MutatedProgram = {
  src: string;
  mutations: string[];
};

export type DiagnosticNote = {
  message: string;
  file: string;
  line: i64;
  column: i64;
  endLine: i64;
  endColumn: i64;
  start: i64;
  end: i64;
};

export type DiagnosticItem = {
  severity: string;
  code: string;
  message: string;
  file: string;
  line: i64;
  column: i64;
  endLine: i64;
  endColumn: i64;
  start: i64;
  end: i64;
  note?: DiagnosticNote;
  notes?: DiagnosticNote[];
};

export type DiagnosticReport = {
  version: i64;
  diagnostics: DiagnosticItem[];
};

export type ContractVerdict = {
  ok: boolean;
  // "compiled" | "compile-error" | "timeout" | "signal" | "ice" | "span"
  kind: string;
  detail: string;
  diagnostics: i64;
};

export type InvariantResult = {
  name: string;
  ok: boolean;
  skipped: boolean;
  detail: string;
};

export type InvariantReport = {
  program: string;
  ok: boolean;
  checks: InvariantResult[];
};

// Loads real single-file and multi-case programs from `corpusDir` into `tmpDir`.
export function loadCorpus(
  corpusDir: string,
  tmpDir: string,
): SeedProgram[] throws IoError {
  let entries = readdirSync(corpusDir).filter((e) => !e.startsWith("."));
  entries.sort();
  let out: SeedProgram[] = [];
  for (const entry of entries) {
    const full = join(corpusDir, entry);
    if (!entry.endsWith(".fsh") && !existsSync(join(full, "main.fsh")))
      continue;
    let progs = programsOf(corpusDir, tmpDir, entry);
    for (const p of progs) {
      if (p.problem !== "") continue;
      if (p.src.trim() === "") continue;
      out.push({ name: p.name, file: p.file, src: p.src });
    }
  }
  return out;
}

const OP_PAIRS: string[][] = [
  ["===", "!=="],
  ["!==", "==="],
  ["==", "!="],
  ["!=", "=="],
  ["<=", "<"],
  [">=", ">"],
  ["&&", "||"],
  ["||", "&&"],
  ["??", "||"],
  ["+=", "-="],
  ["-=", "+="],
  [" + ", " - "],
  [" - ", " + "],
  [" * ", " / "],
  [" / ", " % "],
  [" < ", " <= "],
  [" > ", " >= "],
  ["?.", "."],
];

const TYPE_NAMES: string[] = [
  "i64",
  "f64",
  "u8",
  "usize",
  "string",
  "boolean",
  "void",
  "null",
  "unknown",
  "never",
];

const KEYWORD_SWAPS: string[][] = [
  ["const ", "let "],
  ["let ", "const "],
  ["Ref<", "Mut<"],
  ["Mut<", "Ref<"],
  ["public ", "private "],
  ["private ", "public "],
  ["break;", "continue;"],
  ["continue;", "break;"],
  ["true", "false"],
  ["false", "true"],
  ["null", "undefined"],
  ["async ", ""],
  ["return ", "throw "],
];

const LITERAL_REPLACEMENTS: string[] = [
  "0",
  "1",
  "-1",
  "9223372036854775807",
  '""',
  "null",
  "true",
  "false",
  "[]",
];

// Non-directive, non-empty line indices in `lines`.
function codeLineIndices(lines: Ref<string[]>): usize[] {
  let out: usize[] = [];
  for (let i: usize = 0; i < lines.length; i++) {
    const trimmed = lines[i]!.trim();
    if (trimmed === "" || trimmed.startsWith("//")) continue;
    out.push(i);
  }
  return out;
}

// Replaces the `which`-th occurrence of `needle` in `text` with `replacement`.
function replaceOccurrence(
  text: string,
  needle: string,
  replacement: string,
  which: i64,
): string {
  let pos: i64 = 0;
  let seen: i64 = 0;
  while (pos <= (text.length as i64) - (needle.length as i64)) {
    const at = text.indexOf(needle, pos);
    if (at < 0) return text;
    if (seen === which) {
      return (
        text.slice(0, at) +
        replacement +
        text.slice(at + (needle.length as i64))
      );
    }
    seen++;
    pos = at + (needle.length as i64);
  }
  return text;
}

function countOccurrences(text: string, needle: string): i64 {
  if (needle === "") return 0;
  let pos: i64 = 0;
  let count: i64 = 0;
  while (pos <= (text.length as i64) - (needle.length as i64)) {
    const at = text.indexOf(needle, pos);
    if (at < 0) break;
    count++;
    pos = at + (needle.length as i64);
  }
  return count;
}

// Extracts identifier-like tokens from `src` for splicing mutations.
function extractIdentifiers(src: string): string[] {
  const reserved = new Set<string>([
    "function",
    "const",
    "let",
    "var",
    "if",
    "else",
    "for",
    "while",
    "return",
    "throw",
    "try",
    "catch",
    "finally",
    "class",
    "interface",
    "type",
    "enum",
    "import",
    "export",
    "from",
    "async",
    "await",
    "new",
    "true",
    "false",
    "null",
    "undefined",
    "this",
    "super",
    "switch",
    "case",
    "default",
    "break",
    "continue",
    "void",
    "typeof",
    "instanceof",
    "in",
    "of",
    "as",
  ]);
  let seen = new Set<string>();
  let out: string[] = [];
  let i: usize = 0;
  while (i < src.length) {
    const c = src.charAt(i as i64);
    if (/^[A-Za-z_]$/.test(c)) {
      let j = i + 1;
      while (j < src.length && /^[A-Za-z0-9_]$/.test(src.charAt(j as i64))) j++;
      const word = src.slice(i as i64, j as i64);
      if (word.length >= 2 && !reserved.has(word) && !seen.has(word)) {
        seen.add(word);
        out.push(word);
      }
      i = j;
    } else {
      i++;
    }
  }
  return out;
}

function mutateDeleteLineOrBlock(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  let lines = src.split("\n");
  const idxs = codeLineIndices(lines);
  if (idxs.length <= 1) return { src, label: "" };
  const chosen = idxs[rng.below(idxs.length as i64) as usize]!;
  const end = closing(lines, chosen as i64);
  if (end > (chosen as i64) && rng.chance(1, 2)) {
    const next = lines
      .slice(0, chosen as i64)
      .concat(lines.slice(end + 1))
      .join("\n");
    return {
      src: next,
      label: `delete-block(${chosen + 1}..${end + 1})`,
    };
  }
  const next = lines
    .slice(0, chosen as i64)
    .concat(lines.slice((chosen as i64) + 1))
    .join("\n");
  return { src: next, label: `delete-line(${chosen + 1})` };
}

function mutateDuplicateLine(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  let lines = src.split("\n");
  const idxs = codeLineIndices(lines);
  if (idxs.length === 0) return { src, label: "" };
  const chosen = idxs[rng.below(idxs.length as i64) as usize]!;
  const line = lines[chosen]!;
  const next = lines
    .slice(0, (chosen as i64) + 1)
    .concat([line])
    .concat(lines.slice((chosen as i64) + 1))
    .join("\n");
  return { src: next, label: `dup-line(${chosen + 1})` };
}

function mutateSwapLines(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  let lines = src.split("\n");
  const idxs = codeLineIndices(lines);
  if (idxs.length < 2) return { src, label: "" };
  const a = idxs[rng.below(idxs.length as i64) as usize]!;
  let b = idxs[rng.below(idxs.length as i64) as usize]!;
  if (a === b) b = idxs[((idxs.indexOf(a) + 1) % (idxs.length as i64)) as usize]!;
  const tmp = lines[a]!;
  lines[a] = lines[b]!;
  lines[b] = tmp;
  return { src: lines.join("\n"), label: `swap-lines(${a + 1},${b + 1})` };
}

function mutateOperator(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  let candidates: usize[] = [];
  for (let i: usize = 0; i < OP_PAIRS.length; i++) {
    if (src.includes(OP_PAIRS[i]![0]!)) candidates.push(i);
  }
  if (candidates.length === 0) return { src, label: "" };
  const idx = candidates[rng.below(candidates.length as i64) as usize]!;
  const from = OP_PAIRS[idx]![0]!;
  const to = OP_PAIRS[idx]![1]!;
  const n = countOccurrences(src, from);
  const which = rng.below(n);
  return {
    src: replaceOccurrence(src, from, to, which),
    label: `op(${from.trim()}->${to.trim()})`,
  };
}

function mutateTypeAnnotation(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  let found: string[] = [];
  for (const t of TYPE_NAMES) {
    if (src.includes(`: ${t}`)) found.push(t);
  }
  if (found.length === 0) return { src, label: "" };
  const from = rng.pick(found);
  const mode = rng.below(4);
  let to = rng.pick(TYPE_NAMES);
  if (mode === 1) to = `Ref<${from}>`;
  else if (mode === 2) to = `Mut<${from}>`;
  else if (mode === 3) to = `${from} | null`;
  const needle = `: ${from}`;
  const n = countOccurrences(src, needle);
  const which = rng.below(n);
  return {
    src: replaceOccurrence(src, needle, `: ${to}`, which),
    label: `type(${from}->${to})`,
  };
}

function mutateKeyword(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  let candidates: usize[] = [];
  for (let i: usize = 0; i < KEYWORD_SWAPS.length; i++) {
    if (src.includes(KEYWORD_SWAPS[i]![0]!)) candidates.push(i);
  }
  if (candidates.length === 0) return { src, label: "" };
  const idx = candidates[rng.below(candidates.length as i64) as usize]!;
  const from = KEYWORD_SWAPS[idx]![0]!;
  const to = KEYWORD_SWAPS[idx]![1]!;
  const n = countOccurrences(src, from);
  const which = rng.below(n);
  return {
    src: replaceOccurrence(src, from, to, which),
    label: `kw(${from.trim()}->${to.trim()})`,
  };
}

function mutateIdentOrLiteral(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  const idents = extractIdentifiers(src);
  if (idents.length >= 2 && rng.chance(2, 3)) {
    const a = rng.pick(idents);
    let b = rng.pick(idents);
    if (a === b) b = idents[0] === a ? idents[1]! : idents[0]!;
    const n = countOccurrences(src, a);
    const which = rng.below(n);
    return {
      src: replaceOccurrence(src, a, b, which),
      label: `ident(${a}->${b})`,
    };
  }
  const rep = rng.pick(LITERAL_REPLACEMENTS);
  const m = /\b\d+\b/.exec(src);
  if (m !== null) {
    const lit = m[0]!;
    const n = countOccurrences(src, lit);
    const which = rng.below(n);
    return {
      src: replaceOccurrence(src, lit, rep, which),
      label: `lit(${lit}->${rep})`,
    };
  }
  return { src, label: "" };
}

function mutateDelimiterOrClone(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  if (src.includes(".clone()") && rng.chance(1, 2)) {
    const n = countOccurrences(src, ".clone()");
    return {
      src: replaceOccurrence(src, ".clone()", "", rng.below(n)),
      label: "drop-clone",
    };
  }
  if (src.includes(";") && rng.chance(1, 2)) {
    const n = countOccurrences(src, ";");
    const which = rng.below(n);
    return {
      src: replaceOccurrence(src, ";", "", which),
      label: "drop-semi",
    };
  }
  if (src.includes(", ")) {
    const n = countOccurrences(src, ", ");
    const which = rng.below(n);
    return {
      src: replaceOccurrence(src, ", ", " ", which),
      label: "drop-comma",
    };
  }
  return { src, label: "" };
}

function mutateTruncate(
  src: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  let lines = src.split("\n");
  if (lines.length <= 2) return { src, label: "" };
  const keep = 1 + rng.below((lines.length as i64) - 1);
  return {
    src: lines.slice(0, keep).join("\n") + "\n",
    label: `truncate(${keep}/${lines.length})`,
  };
}

function mutateSpliceDonor(
  src: string,
  donor: string,
  rng: Mut<Rng>,
): { src: string; label: string } {
  const donorLines = donor.split("\n");
  const dIdxs = codeLineIndices(donorLines);
  let targetLines = src.split("\n");
  const tIdxs = codeLineIndices(targetLines);
  if (dIdxs.length === 0 || tIdxs.length === 0) return { src, label: "" };
  const dLine = donorLines[dIdxs[rng.below(dIdxs.length as i64) as usize]!]!;
  const at = tIdxs[rng.below(tIdxs.length as i64) as usize]!;
  const next = targetLines
    .slice(0, at as i64)
    .concat([dLine])
    .concat(targetLines.slice(at as i64))
    .join("\n");
  return { src: next, label: `splice-donor(${at + 1})` };
}

// Applies `rounds` deterministic syntax/type/statement mutations to `src`.
export function mutateProgram(
  src: string,
  rng: Mut<Rng>,
  donor = "",
  rounds: i64 = 0,
): MutatedProgram {
  const count = rounds > 0 ? rounds : 1 + rng.below(3);
  let cur = src;
  let applied: string[] = [];
  for (let r: i64 = 0; r < count; r++) {
    let step = { src: cur, label: "" };
    for (let attempt = 0; attempt < 5; attempt++) {
      const choice = rng.below(donor !== "" ? 10 : 9);
      if (choice === 0) step = mutateDeleteLineOrBlock(cur, rng);
      else if (choice === 1) step = mutateDuplicateLine(cur, rng);
      else if (choice === 2) step = mutateSwapLines(cur, rng);
      else if (choice === 3) step = mutateOperator(cur, rng);
      else if (choice === 4) step = mutateTypeAnnotation(cur, rng);
      else if (choice === 5) step = mutateKeyword(cur, rng);
      else if (choice === 6) step = mutateIdentOrLiteral(cur, rng);
      else if (choice === 7) step = mutateDelimiterOrClone(cur, rng);
      else if (choice === 8) step = mutateTruncate(cur, rng);
      else step = mutateSpliceDonor(cur, donor, rng);
      if (step.label !== "" && step.src !== cur) break;
    }
    if (step.label !== "" && step.src !== cur) {
      cur = step.src;
      applied.push(step.label);
    }
  }
  return { src: cur, mutations: applied };
}

// Counts lines in a file (1-based line numbers can refer up to `lineCount`, including EOF line).
function lineCountOf(text: string): i64 {
  let count: i64 = 1;
  for (let i: usize = 0; i < text.length; i++) {
    if (text.charAt(i as i64) === "\n") count++;
  }
  return count;
}

function checkSpanEntry(
  label: string,
  file: string,
  start: i64,
  end: i64,
  line: i64,
  column: i64,
  endLine: i64,
  endColumn: i64,
  files: Mut<Map<string, string>>,
  problems: Mut<string[]>,
): void {
  if (file === "") {
    problems.push(`${label}: diagnostic has empty file name`);
    return;
  }
  let content = files.get(file);
  if (content === undefined) {
    if (existsSync(file)) {
      try {
        const read = readFileSync(file, "utf8");
        files.set(file, read);
        content = read;
      } catch (_e) {}
    }
  }
  if (content === undefined) {
    if (!file.startsWith("std:")) {
      problems.push(`${label}: named file '${file}' does not exist`);
    }
    return;
  }
  const len = content!.length as i64;
  if (start < 0 || end < 0) {
    problems.push(
      `${label} (${file}): negative span offsets [${start}, ${end}]`,
    );
  }
  if (start > end) {
    problems.push(
      `${label} (${file}): inverted span start=${start} > end=${end}`,
    );
  }
  if (start > len || end > len) {
    problems.push(
      `${label} (${file}): span [${start}, ${end}] exceeds file length ${len}`,
    );
  }
  const maxLines = lineCountOf(content!);
  if (line < 1 || column < 1) {
    problems.push(
      `${label} (${file}): invalid start position ${line}:${column}`,
    );
  }
  if (endLine < line || (endLine === line && endColumn < column)) {
    problems.push(
      `${label} (${file}): end ${endLine}:${endColumn} precedes start ${line}:${column}`,
    );
  }
  if (line > maxLines || endLine > maxLines) {
    problems.push(
      `${label} (${file}): line range ${line}..${endLine} exceeds ${maxLines} lines`,
    );
  }
}

// Validates the JSON emitted by `fishc check --json`: every diagnostic and note must name a real
// file and carry a span inside `[0, file.length]` with valid line/column bounds.
export function validateDiagnosticsJson(
  jsonText: string,
  knownFiles: Ref<Map<string, string>>,
  entryFile: string,
): { problems: string[]; count: i64 } {
  let problems: string[] = [];
  let files = new Map<string, string>([...knownFiles]);
  const trimmed = jsonText.trim();
  if (trimmed === "") {
    problems.push(`${entryFile}: empty JSON diagnostics output`);
    return { problems, count: 0 };
  }
  let report: DiagnosticReport;
  try {
    report = JSON.parse<DiagnosticReport>(trimmed);
  } catch (e) {
    problems.push(`${entryFile}: invalid JSON diagnostics: ${e.message}`);
    return { problems, count: 0 };
  }
  if (report.version !== 1) {
    problems.push(
      `${entryFile}: unexpected diagnostics version ${report.version}`,
    );
  }
  for (let i: usize = 0; i < report.diagnostics.length; i++) {
    const d: Ref<DiagnosticItem> = report.diagnostics[i]!;
    checkSpanEntry(
      `diagnostic[${i}](${d.code})`,
      d.file,
      d.start,
      d.end,
      d.line,
      d.column,
      d.endLine,
      d.endColumn,
      files,
      problems,
    );
    if (d.notes !== undefined) {
      for (let j: usize = 0; j < d.notes!.length; j++) {
        const n: Ref<DiagnosticNote> = d.notes![j]!;
        checkSpanEntry(
          `diagnostic[${i}].note[${j}]`,
          n.file,
          n.start,
          n.end,
          n.line,
          n.column,
          n.endLine,
          n.endColumn,
          files,
          problems,
        );
      }
    }
  }
  return { problems, count: report.diagnostics.length as i64 };
}

// Classifies a `fishc check <file> --json` outcome against the compiler's error contract.
export function classifyCheckRun(
  exitCode: i64,
  signal: string,
  timedOut: boolean,
  stdout: string,
  stderr: string,
  knownFiles: Ref<Map<string, string>>,
  entryFile: string,
): ContractVerdict {
  if (timedOut) {
    return {
      ok: false,
      kind: "timeout",
      detail: "compiler hung past timeout",
      diagnostics: 0,
    };
  }
  if (signal !== "") {
    return {
      ok: false,
      kind: "signal",
      detail: `compiler killed by ${signal}`,
      diagnostics: 0,
    };
  }
  if (
    stderr.includes("panicked at ") ||
    stderr.includes("internal error:") ||
    stdout.includes("internal error:")
  ) {
    const first = (stderr !== "" ? stderr : stdout)
      .split("\n")
      .slice(0, 4)
      .join("\n")
      .trim();
    return {
      ok: false,
      kind: "ice",
      detail: first,
      diagnostics: 0,
    };
  }
  if (exitCode === 0) {
    const trimmed = stdout.trim();
    if (trimmed !== "" && trimmed.startsWith("{")) {
      const checked = validateDiagnosticsJson(trimmed, knownFiles, entryFile);
      if (checked.problems.length > 0) {
        return {
          ok: false,
          kind: "span",
          detail: checked.problems.join("; "),
          diagnostics: checked.count,
        };
      }
      return {
        ok: true,
        kind: "compiled",
        detail: "",
        diagnostics: checked.count,
      };
    }
    return { ok: true, kind: "compiled", detail: "", diagnostics: 0 };
  }
  // Non-zero exit: must be a valid structured compile error with valid spans.
  const trimmedOut = stdout.trim();
  if (trimmedOut.startsWith("{")) {
    const checked = validateDiagnosticsJson(trimmedOut, knownFiles, entryFile);
    if (checked.problems.length > 0) {
      return {
        ok: false,
        kind: "span",
        detail: checked.problems.join("; "),
        diagnostics: checked.count,
      };
    }
    if (checked.count === 0) {
      return {
        ok: false,
        kind: "ice",
        detail: `non-zero exit (${exitCode}) with 0 diagnostics: ${stderr.trim()}`,
        diagnostics: 0,
      };
    }
    return {
      ok: true,
      kind: "compile-error",
      detail: "",
      diagnostics: checked.count,
    };
  }
  return {
    ok: false,
    kind: "ice",
    detail: `non-zero exit (${exitCode}) without structured compile error:\n${(stderr + "\n" + stdout).trim().slice(0, 600)}`,
    diagnostics: 0,
  };
}

// Runs `fishc check --json` (and `fishc build --emit-llvm` when `check` passes) under `timeoutMs`.
export async function checkErrorContract(
  fishc: string,
  file: string,
  src: string,
  timeoutMs: i64,
  env: Ref<{ [name: string]: string }>,
): Promise<ContractVerdict> throws IoError {
  const absFile = resolve(file);
  let known = new Map<string, string>();
  known.set(absFile, src);
  known.set(file, src);
  const res = await ran(
    [fishc, "check", absFile, "--json", "--no-check-cache"],
    dirname(absFile),
    env.clone(),
    null,
    timeoutMs,
  );
  const verdict = classifyCheckRun(
    res.exitCode,
    res.signal,
    res.timedOut,
    res.stdout,
    res.stderr,
    known,
    absFile,
  );
  if (!verdict.ok || verdict.kind !== "compiled") return verdict;

  // Program type-checked cleanly: exercise lowering and LLVM IR emission too.
  const ir = await ran(
    [fishc, "build", absFile, "--emit-llvm"],
    dirname(absFile),
    env.clone(),
    null,
    timeoutMs,
  );
  if (ir.timedOut) {
    return {
      ok: false,
      kind: "timeout",
      detail: "codegen (--emit-llvm) hung past timeout",
      diagnostics: verdict.diagnostics,
    };
  }
  if (ir.signal !== "") {
    return {
      ok: false,
      kind: "signal",
      detail: `codegen killed by ${ir.signal}`,
      diagnostics: verdict.diagnostics,
    };
  }
  if (
    ir.stderr.includes("panicked at ") ||
    ir.stderr.includes("internal error:")
  ) {
    return {
      ok: false,
      kind: "ice",
      detail: ir.stderr.split("\n").slice(0, 4).join("\n").trim(),
      diagnostics: verdict.diagnostics,
    };
  }
  if (
    ir.exitCode !== 0 &&
    !ir.stderr.includes("error[") &&
    !ir.stderr.includes("error:")
  ) {
    return {
      ok: false,
      kind: "ice",
      detail: `codegen exited ${ir.exitCode} without compile error: ${ir.stderr.trim().slice(0, 400)}`,
      diagnostics: verdict.diagnostics,
    };
  }
  return verdict;
}

// Shrinks a failing program using the compiler's delta reducer.
export function reduceFailure(
  src: string,
  reproduces: (candidate: string) => boolean,
): string {
  return reduce(src, reproduces);
}

// Synchronous reduction of a contract-failing program against `fishc check --json`.
export function reduceContractFailure(
  fishc: string,
  dir: string,
  src: string,
  expectedKind: string,
): string {
  const candidateFile = join(dir, "reduce_candidate.fsh");
  const absFile = resolve(candidateFile);
  const decoder = new TextDecoder();
  const reduced = reduce(src, (tried) => {
    try {
      writeFileSync(absFile, tried);
    } catch (_e) {
      return false;
    }
    const r = spawnSync(
      fishc,
      ["check", absFile, "--json", "--no-check-cache"],
      { cwd: dir },
    );
    let known = new Map<string, string>();
    known.set(absFile, tried);
    const verdict = classifyCheckRun(
      r.status ?? -1,
      r.signal ?? "",
      false,
      decoder.decode(r.stdout),
      decoder.decode(r.stderr),
      known,
      absFile,
    );
    return !verdict.ok && verdict.kind === expectedKind;
  });
  try {
    rmSync(absFile, { force: true });
  } catch (_e) {}
  return reduced;
}

// --- Pipeline Invariants ---

function nodeKindOf(n: Ref<AnyNode>): string {
  switch (n.of) {
    case "typeNode":
      return n.node.kind;
    case "expr":
      return n.node.kind;
    case "stmt":
      return n.node.kind;
    case "typeMember":
      return n.node.kind;
    case "objectProp":
      return n.node.kind;
    case "classMember":
      return n.node.kind;
    case "pattern":
      return n.node.kind;
    case "typeAlias":
      return n.node.kind;
    case "interface":
      return n.node.kind;
    case "func":
      return n.node.kind;
    case "classNode":
      return "class";
  }
  return "";
}

// Verifies every AST node has a positive ID and no two distinct nodes share an ID.
export function auditNodeIds(roots: AnyNode, where: string): string[] {
  let problems: string[] = [];
  let seen = new Map<i64, string>();
  walk(roots, (n) => {
    if (n.of === "stmts" || n.of === "jsName") return;
    const id = nodeIdOf(n);
    const kind = nodeKindOf(n);
    const span = nodeSpanKey(n);
    const shown = `${kind} ${span}`;
    if (id < 1) {
      problems.push(`${where}: node ${kind === "" ? n.of : kind} has id ${id}`);
    } else if (seen.has(id) && seen.get(id)! !== shown) {
      problems.push(
        `${where}: duplicate id ${id} (${seen.get(id)!} vs ${shown})`,
      );
    } else {
      seen.set(id, shown);
    }
  });
  return problems;
}

// Invariant 1: Printing then parsing gives back the same AST shape, and formatting again is a no-op.
export function checkPrintParseInvariant(src: string): InvariantResult {
  let ids: Ids = { last: 0 };
  let before: Stmt[];
  try {
    before = parse(src, ids);
  } catch (_e) {
    return {
      name: "print-parse",
      ok: true,
      skipped: true,
      detail: "source does not parse",
    };
  }
  const beforeShape = programShape(before);
  let printed: string;
  try {
    printed = format(src);
  } catch (e) {
    return {
      name: "print-parse",
      ok: false,
      skipped: false,
      detail: `format threw: ${e.message}`,
    };
  }
  let ids2: Ids = { last: 0 };
  let after: Stmt[];
  try {
    after = parse(printed, ids2);
  } catch (e) {
    return {
      name: "print-parse",
      ok: false,
      skipped: false,
      detail: `formatted output failed to parse: ${e.message}`,
    };
  }
  const afterShape = programShape(after);
  if (beforeShape !== afterShape) {
    return {
      name: "print-parse",
      ok: false,
      skipped: false,
      detail: "print-then-parse changed AST shape",
    };
  }
  try {
    const printed2 = format(printed);
    if (printed2 !== printed) {
      return {
        name: "print-parse",
        ok: false,
        skipped: false,
        detail: "formatting twice produced different output",
      };
    }
  } catch (e) {
    return {
      name: "print-parse",
      ok: false,
      skipped: false,
      detail: `second format threw: ${e.message}`,
    };
  }
  return { name: "print-parse", ok: true, skipped: false, detail: "" };
}

// Builds a non-trivial Rewrites table over real nodes in `stmts` (replacing expressions and
// statements with fresh lowered nodes) without introducing cycles.
function buildSampleRewrites(stmts: Ref<Stmt[]>, ids: Mut<Ids>): Rewrites {
  let rewrites = new Rewrites();
  let replacedExprs: i64 = 0;
  let replacedStmts: i64 = 0;
  walk({ of: "stmts", node: stmts }, (n) => {
    if (n.of === "expr" && replacedExprs < 8) {
      const e: Ref<Expr> = n.node;
      if (e.kind === "int") {
        rewrites.replace(e, { ...e, value: e.value });
        replacedExprs++;
      } else if (e.kind === "ident") {
        rewrites.replace(e, { ...e, name: e.name });
        replacedExprs++;
      } else if (e.kind === "binary") {
        const left = cloneExpr(e.left);
        const right = cloneExpr(e.right);
        rewrites.replace(e, {
          id: nextId(ids),
          kind: "binary",
          op: e.op,
          left,
          right,
          start: e.start,
          end: e.end,
        });
        replacedExprs++;
      }
    } else if (n.of === "stmt" && replacedStmts < 4) {
      const s: Ref<Stmt> = n.node;
      if (s.kind === "expr") {
        rewrites.replaceStmt(s, {
          id: nextId(ids),
          kind: "expr",
          expr: cloneExpr(s.expr),
          start: s.start,
          end: s.end,
        });
        replacedStmts++;
      }
    }
  });
  return rewrites;
}

// Invariant 2: Applying a rewrite table twice produces the exact same AST as applying it once.
export function checkRewriteIdempotencyInvariant(src: string): InvariantResult {
  let ids: Ids = { last: 0 };
  let stmts: Stmt[];
  try {
    stmts = parse(src, ids);
  } catch (_e) {
    return {
      name: "rewrite-idempotent",
      ok: true,
      skipped: true,
      detail: "source does not parse",
    };
  }
  const rewrites = buildSampleRewrites(stmts, ids);
  rebuiltStmts(stmts, rewrites);
  const onceShape = programShape(stmts);
  rebuiltStmts(stmts, rewrites);
  const twiceShape = programShape(stmts);
  if (onceShape !== twiceShape) {
    return {
      name: "rewrite-idempotent",
      ok: false,
      skipped: false,
      detail: "applying rewrite table twice changed AST shape",
    };
  }
  return { name: "rewrite-idempotent", ok: true, skipped: false, detail: "" };
}

// Invariant 3: Node IDs are positive and unique after lowering and macro expansion.
export function checkUniqueNodeIdsInvariant(
  src: string,
  expandedSrc?: string,
): InvariantResult {
  let ids: Ids = { last: 0 };
  let stmts: Stmt[];
  try {
    stmts = parse(src, ids);
  } catch (_e) {
    return {
      name: "unique-node-ids",
      ok: true,
      skipped: true,
      detail: "source does not parse",
    };
  }
  const parsedProblems = auditNodeIds({ of: "stmts", node: stmts }, "parsed");
  if (parsedProblems.length > 0) {
    return {
      name: "unique-node-ids",
      ok: false,
      skipped: false,
      detail: parsedProblems.slice(0, 5).join("; "),
    };
  }
  const rewrites = buildSampleRewrites(stmts, ids);
  rebuiltStmts(stmts, rewrites);
  const loweredProblems = auditNodeIds({ of: "stmts", node: stmts }, "lowered");
  if (loweredProblems.length > 0) {
    return {
      name: "unique-node-ids",
      ok: false,
      skipped: false,
      detail: loweredProblems.slice(0, 5).join("; "),
    };
  }
  if (expandedSrc !== undefined && expandedSrc!.trim() !== "") {
    let expIds: Ids = { last: 0 };
    let expStmts: Stmt[];
    try {
      expStmts = parse(expandedSrc!, expIds);
    } catch (e) {
      return {
        name: "unique-node-ids",
        ok: false,
        skipped: false,
        detail: `macro-expanded output failed to parse: ${e.message}`,
      };
    }
    const expProblems = auditNodeIds(
      { of: "stmts", node: expStmts },
      "expanded",
    );
    if (expProblems.length > 0) {
      return {
        name: "unique-node-ids",
        ok: false,
        skipped: false,
        detail: expProblems.slice(0, 5).join("; "),
      };
    }
  }
  return { name: "unique-node-ids", ok: true, skipped: false, detail: "" };
}

// Extracts LLVM `define` bodies keyed by function name for concise IR diff reporting.
function irDefines(ir: string): Map<string, string> {
  let out = new Map<string, string>();
  const lines = ir.split("\n");
  let name = "";
  let body: string[] = [];
  for (const line of lines) {
    if (name === "") {
      if (line.startsWith("define ")) {
        const at = line.indexOf("@");
        const lp = at >= 0 ? line.indexOf("(", at) : -1;
        name = at >= 0 && lp > at ? line.slice(at, lp) : line;
        body = [line];
      }
    } else {
      body.push(line);
      if (line === "}") {
        out.set(name, body.join("\n"));
        name = "";
        body = [];
      }
    }
  }
  return out;
}

// Reports the first function where two LLVM IR outputs diverge, or "" when identical.
export function firstIrDiff(a: string, b: string): string {
  if (a === b) return "";
  const left = irDefines(a);
  const right = irDefines(b);
  for (const [name, body] of left) {
    const other = right.get(name);
    if (other === undefined) return `function ${name} only in first IR`;
    if (other !== body) return `function ${name} differs between runs`;
  }
  for (const name of right.keys()) {
    if (!left.has(name)) return `function ${name} only in second IR`;
  }
  return "IR differs outside function definitions";
}

// Invariant 4: Two separate compiler processes emit byte-for-byte identical LLVM IR.
export async function checkIrDeterminismInvariant(
  fishc: string,
  file: string,
  timeoutMs: i64,
  env: Ref<{ [name: string]: string }>,
): Promise<InvariantResult> throws IoError {
  const absFile = resolve(file);
  const cwd = dirname(absFile);
  const r1 = await ran(
    [fishc, "build", absFile, "--emit-llvm"],
    cwd,
    env.clone(),
    null,
    timeoutMs,
  );
  if (r1.timedOut) {
    return {
      name: "ir-determinism",
      ok: false,
      skipped: false,
      detail: "first --emit-llvm run timed out",
    };
  }
  if (r1.signal !== "" || r1.stderr.includes("panicked at ")) {
    return {
      name: "ir-determinism",
      ok: false,
      skipped: false,
      detail: `first --emit-llvm crashed: ${r1.signal !== "" ? r1.signal : r1.stderr.slice(0, 200)}`,
    };
  }
  if (r1.exitCode !== 0) {
    return {
      name: "ir-determinism",
      ok: true,
      skipped: true,
      detail: "program does not build to IR",
    };
  }
  const r2 = await ran(
    [fishc, "build", absFile, "--emit-llvm"],
    cwd,
    env.clone(),
    null,
    timeoutMs,
  );
  if (r2.timedOut) {
    return {
      name: "ir-determinism",
      ok: false,
      skipped: false,
      detail: "second --emit-llvm run timed out",
    };
  }
  if (r2.signal !== "" || r2.stderr.includes("panicked at ")) {
    return {
      name: "ir-determinism",
      ok: false,
      skipped: false,
      detail: `second --emit-llvm crashed: ${r2.signal !== "" ? r2.signal : r2.stderr.slice(0, 200)}`,
    };
  }
  if (r2.exitCode !== 0) {
    return {
      name: "ir-determinism",
      ok: false,
      skipped: false,
      detail: `second --emit-llvm failed with exit ${r2.exitCode} after first succeeded`,
    };
  }
  const diff = firstIrDiff(r1.stdout, r2.stdout);
  if (diff !== "") {
    return {
      name: "ir-determinism",
      ok: false,
      skipped: false,
      detail: diff,
    };
  }
  return { name: "ir-determinism", ok: true, skipped: false, detail: "" };
}

// Runs all four pipeline invariants on `file` (whose source is `src`).
export async function checkAllInvariants(
  fishc: string,
  file: string,
  src: string,
  timeoutMs: i64,
  env: Ref<{ [name: string]: string }>,
): Promise<InvariantReport> throws IoError {
  const absFile = resolve(file);
  const c1 = checkPrintParseInvariant(src);
  const c2 = checkRewriteIdempotencyInvariant(src);

  let expandedSrc: string | undefined = undefined;
  const exp = await ran(
    [fishc, "expand", absFile],
    dirname(absFile),
    env.clone(),
    null,
    timeoutMs,
  );
  if (!exp.timedOut && exp.signal === "" && exp.exitCode === 0) {
    expandedSrc = exp.stdout;
  }
  const c3 = checkUniqueNodeIdsInvariant(src, expandedSrc);
  const c4 = await checkIrDeterminismInvariant(fishc, absFile, timeoutMs, env);
  const checks = [c1, c2, c3, c4];
  const ok = checks.every((c) => c.ok);
  return { program: file, ok, checks };
}

export function defaultEnv(): { [name: string]: string } {
  return environment("NO_COLOR");
}
