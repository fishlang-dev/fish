// Compiler function reachability coverage map and diff-based golden program selection.
// Records which compiler functions each golden program reaches, then uses `git diff`
// plus a lexer-aware Fish function span extractor to select only the affected subset of
// golden programs while falling back conservatively to all programs whenever safety
// cannot be proven.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";

export const COVERAGE_MAP_VERSION: i64 = 1;
export const COVERAGE_MAP_ENV = "FISH_GOLDEN_COVERAGE_MAP";

export type GoldenCoverageMap = {
  version: i64;
  programs: string[];
  functions: Record<string, i64[]>;
};

export type ProgramCoverageRecord = {
  program: string;
  reached: string[];
};

export type ChangedFile = {
  path: string;
  deleted: boolean;
  lines: i64[];
  deletionAnchors: i64[];
};

export type FunctionSpan = {
  name: string;
  aliases: string[];
  startLine: i64;
  endLine: i64;
};

export type SpanExtraction = {
  spans: FunctionSpan[];
  balanced: boolean;
  finalDepth: i64;
};

export type SelectionResult = {
  fallbackAll: boolean;
  reason: string;
  selected: string[];
  changedFunctions: string[];
};

export function defaultCoverageMapPath(repoRoot: string): string {
  const fromEnv = process.env[COVERAGE_MAP_ENV] ?? "";
  if (fromEnv !== "") return fromEnv;
  return join(repoRoot, "tests", "golden-coverage.json");
}

export function emptyCoverageMap(): GoldenCoverageMap {
  return {
    version: COVERAGE_MAP_VERSION,
    programs: [],
    functions: {},
  };
}

// Builds a compact, deterministic coverage map from per-program reachability records.
export function buildCoverageMap(
  records: Ref<ProgramCoverageRecord[]>,
): GoldenCoverageMap {
  let programSet = new Set<string>();
  for (const rec of records) programSet.add(rec.program.clone());
  let programs: string[] = [];
  for (const p of programSet) programs.push(p.clone());
  programs.sort();

  let programIndex = new Map<string, i64>();
  for (let i: usize = 0; i < programs.length; i++) {
    programIndex.set(programs[i]!.clone(), i as i64);
  }

  let fnSets = new Map<string, Set<i64>>();
  for (const rec of records) {
    const pIdx = programIndex.get(rec.program);
    if (pIdx === undefined) continue;
    for (const rawFn of rec.reached) {
      const fnKey = normalizeFnKey(rawFn);
      if (fnKey === "") continue;
      let set = fnSets.get(fnKey);
      if (set === undefined) {
        let fresh = new Set<i64>();
        fresh.add(pIdx!);
        fnSets.set(fnKey, fresh);
      } else {
        let updated = set!;
        updated.add(pIdx!);
        fnSets.set(fnKey, updated);
      }
    }
  }

  let fnKeys: string[] = [];
  for (const k of fnSets.keys()) fnKeys.push(k.clone());
  fnKeys.sort();

  let functions: Record<string, i64[]> = {};
  for (const k of fnKeys) {
    const set = fnSets.get(k)!;
    let indices: i64[] = [];
    for (const idx of set) indices.push(idx);
    indices.sort((a, b) => a - b);
    functions[k] = indices;
  }

  return {
    version: COVERAGE_MAP_VERSION,
    programs,
    functions,
  };
}

// Normalizes a `file:fn` key to forward slashes and `src/...` when inside a `src/` tree.
export function normalizeFnKey(raw: string): string {
  const trimmed = raw.trim();
  if (trimmed === "") return "";
  const colon = trimmed.lastIndexOf(":");
  if (colon <= 0 || colon + 1 >= (trimmed.length as i64)) return "";
  let file = trimmed.slice(0, colon).replaceAll("\\", "/");
  while (file.startsWith("./")) file = file.slice(2);
  const srcIdx = file.lastIndexOf("/src/");
  if (srcIdx >= 0) file = file.slice(srcIdx + 1);
  const fnName = trimmed.slice(colon + 1);
  return `${file}:${fnName}`;
}

export function saveCoverageMap(
  path: string,
  map: Ref<GoldenCoverageMap>,
): void throws IoError {
  const dir = dirname(path);
  if (dir !== "" && dir !== "." && !existsSync(dir)) {
    mkdirSync(dir, { recursive: true });
  }
  writeFileSync(path, `${JSON.stringify(map)}\n`);
}

export function loadCoverageMap(path: string): GoldenCoverageMap | undefined {
  if (!existsSync(path)) return undefined;
  try {
    const raw = readFileSync(path, "utf8");
    const parsed = JSON.parse<GoldenCoverageMap>(raw);
    if (parsed.version !== COVERAGE_MAP_VERSION) return undefined;
    return parsed;
  } catch (_e) {
    return undefined;
  }
}

function sortedUnique(nums: Ref<i64[]>): i64[] {
  let seen = new Set<i64>();
  for (const n of nums) seen.add(n);
  let out: i64[] = [];
  for (const n of seen) out.push(n);
  out.sort((a, b) => a - b);
  return out;
}

function pushChangedFile(
  files: Mut<ChangedFile[]>,
  path: string,
  deleted: boolean,
  lines: Ref<i64[]>,
  deletionAnchors: Ref<i64[]>,
): void {
  if (path === "") return;
  files.push({
    path,
    deleted,
    lines: sortedUnique(lines),
    deletionAnchors: sortedUnique(deletionAnchors),
  });
}

// Parses a `git diff -U0` unified diff into per-file changed lines and pure deletion anchors.
// Also records `rename from <path>` as a deleted entry so renames out of `src/` are never missed.
export function parseUnifiedDiff(diffText: string): ChangedFile[] {
  let files: ChangedFile[] = [];
  let currentPath = "";
  let currentDeleted = false;
  let currentLines: i64[] = [];
  let currentDeletionAnchors: i64[] = [];

  for (const rawLine of diffText.split("\n")) {
    const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
    if (line.startsWith("diff --git ")) {
      pushChangedFile(
        files,
        currentPath.clone(),
        currentDeleted,
        currentLines,
        currentDeletionAnchors,
      );
      currentPath = "";
      currentDeleted = false;
      currentLines = [];
      currentDeletionAnchors = [];
      const parts = line.split(" ");
      if (parts.length >= 4) {
        let p = parts[3]!;
        if (p.startsWith("b/")) p = p.slice(2);
        currentPath = p.replaceAll("\\", "/");
      }
      continue;
    }
    if (line.startsWith("rename from ")) {
      const oldPath = line.slice(12).trim().replaceAll("\\", "/");
      if (oldPath !== "") {
        pushChangedFile(files, oldPath, true, [], []);
      }
      continue;
    }
    if (line.startsWith("rename to ")) {
      const newPath = line.slice(10).trim().replaceAll("\\", "/");
      if (newPath !== "") {
        currentPath = newPath;
        currentDeleted = false;
      }
      continue;
    }
    if (line.startsWith("+++ ")) {
      const target = line.slice(4).trim();
      if (target === "/dev/null") {
        currentDeleted = true;
      } else {
        let p = target.startsWith("b/") ? target.slice(2) : target;
        currentPath = p.replaceAll("\\", "/");
        currentDeleted = false;
      }
      continue;
    }
    if (line.startsWith("@@ ")) {
      // @@ -oldStart[,oldCount] +newStart[,newCount] @@
      const plusAt = line.indexOf(" +");
      if (plusAt < 0) continue;
      const afterPlus = line.slice(plusAt + 2);
      const spaceAt = afterPlus.indexOf(" ");
      const rangeStr = spaceAt < 0 ? afterPlus : afterPlus.slice(0, spaceAt);
      const commaAt = rangeStr.indexOf(",");
      const start =
        parseInt(commaAt < 0 ? rangeStr : rangeStr.slice(0, commaAt)) ?? 0;
      const count =
        commaAt < 0 ? 1 : (parseInt(rangeStr.slice(commaAt + 1)) ?? 0);
      if (count > 0) {
        for (let k: i64 = 0; k < count; k++) {
          currentLines.push(start + k);
        }
      } else {
        // Pure deletion immediately after `start` (0 means start of file).
        currentDeletionAnchors.push(start);
      }
    }
  }
  pushChangedFile(
    files,
    currentPath,
    currentDeleted,
    currentLines,
    currentDeletionAnchors,
  );
  return files;
}

const REGEX_PRECEDING_KEYWORDS = new Set<string>([
  "return",
  "throw",
  "case",
  "in",
  "of",
  "typeof",
  "void",
  "delete",
  "new",
  "yield",
  "await",
  "else",
  "do",
  "extends",
  "as",
  "satisfies",
  "throws",
]);

const NON_METHOD_KEYWORDS = new Set<string>([
  "if",
  "for",
  "while",
  "switch",
  "catch",
  "return",
  "throw",
  "new",
  "typeof",
  "else",
  "do",
  "try",
  "finally",
  "function",
  "class",
  "interface",
  "type",
  "const",
  "let",
  "var",
  "import",
  "export",
  "enum",
]);

const METHOD_MODIFIERS = new Set<string>([
  "public",
  "private",
  "protected",
  "static",
  "async",
  "override",
  "readonly",
  "abstract",
  "get",
  "set",
]);

const TYPE_LITERAL_PREV_TOKENS = new Set<string>([
  ":",
  "|",
  "&",
  "(",
  "<",
  ",",
  "=>",
  "=",
]);

function isIdentStart(ch: i64): boolean {
  return (
    (ch >= 65 && ch <= 90) ||
    (ch >= 97 && ch <= 122) ||
    ch === 95 ||
    ch === 36 ||
    ch === 35
  );
}

function isIdentPart(ch: i64): boolean {
  return (
    (ch >= 65 && ch <= 90) ||
    (ch >= 97 && ch <= 122) ||
    (ch >= 48 && ch <= 57) ||
    ch === 95 ||
    ch === 36
  );
}

function isDigit(ch: i64): boolean {
  return ch >= 48 && ch <= 57;
}

function isWhitespace(ch: i64): boolean {
  return ch === 32 || ch === 9 || ch === 10 || ch === 13;
}

// Lexer-aware Fish function and class-method span extractor.
// Properly skips line/block comments, single/double-quoted strings, regex literals (with character
// classes), and multi-line / arbitrarily nested template literals (`...${...}...`). Also tracks
// parameter parentheses and inline object type literals in signatures so `{ ... }` inside parameter
// or return types never opens or closes a function span.
export function extractFunctionSpansChecked(source: string): SpanExtraction {
  let spans: FunctionSpan[] = [];
  const n = source.length;
  let i: usize = 0;
  let lineNo: i64 = 1;

  let depth: i64 = 0;
  let parenDepth: i64 = 0;
  let inTemplate = false;
  let templateExprDepths: i64[] = [];
  let regexAllowed = true;
  let balanced = true;

  // Statement/header token state at current brace depth.
  let prevToken = "";
  let lineStartToken = true;
  let sawDeclare = false;

  // Pending function/method signature before its opening body `{`.
  let pendingFnName = "";
  let pendingFnAliases: string[] = [];
  let pendingFnStart: i64 = 0;
  let pendingFnTargetDepth: i64 = 0;
  let pendingFnSawParenOpen = false;
  let pendingFnSawParenClose = false;
  let pendingFnAwaitName = false;
  let pendingFnParenBase: i64 = 0;

  // Active function/method body being tracked.
  let activeFnName = "";
  let activeFnAliases: string[] = [];
  let activeFnStart: i64 = 0;
  let activeFnDepth: i64 = -1;

  // Pending / active class body at depth 0 -> 1.
  let pendingClassAwaitName = false;
  let pendingClassName = "";
  let activeClassName = "";
  let activeClassDepth: i64 = -1;

  // Candidate class method name seen at depth 1 (confirmed when `(` or `<` follows).
  let candidateMethodName = "";
  let candidateMethodLine: i64 = 0;

  while (i < n) {
    const ch = source.charCodeAt(i) as i64;
    const next = i + 1 < n ? (source.charCodeAt(i + 1) as i64) : 0;

    if (inTemplate) {
      if (ch === 92) {
        // '\' escape inside template literal
        if (next === 10) lineNo++;
        i += next !== 0 ? 2 : 1;
        continue;
      }
      if (ch === 96) {
        // closing '`'
        inTemplate = false;
        regexAllowed = false;
        prevToken = "`";
        i++;
        continue;
      }
      if (ch === 36 && next === 123) {
        // '${' interpolation start
        templateExprDepths.push(depth);
        depth++;
        inTemplate = false;
        regexAllowed = true;
        prevToken = "${";
        i += 2;
        continue;
      }
      if (ch === 10) lineNo++;
      i++;
      continue;
    }

    // Whitespace
    if (isWhitespace(ch)) {
      if (ch === 10) {
        lineNo++;
        lineStartToken = true;
      }
      i++;
      continue;
    }

    // Line comment `//`
    if (ch === 47 && next === 47) {
      i += 2;
      while (i < n && (source.charCodeAt(i) as i64) !== 10) i++;
      continue;
    }

    // Block comment `/* ... */`
    if (ch === 47 && next === 42) {
      i += 2;
      let closed = false;
      while (i < n) {
        const bc = source.charCodeAt(i) as i64;
        const bn = i + 1 < n ? (source.charCodeAt(i + 1) as i64) : 0;
        if (bc === 10) lineNo++;
        if (bc === 42 && bn === 47) {
          i += 2;
          closed = true;
          break;
        }
        i++;
      }
      if (!closed) balanced = false;
      continue;
    }

    // Single or double quoted string
    if (ch === 34 || ch === 39) {
      const quote = ch;
      i++;
      while (i < n) {
        const sc = source.charCodeAt(i) as i64;
        if (sc === 92) {
          if (i + 1 < n && (source.charCodeAt(i + 1) as i64) === 10) lineNo++;
          i += i + 1 < n ? 2 : 1;
          continue;
        }
        if (sc === 10) lineNo++;
        i++;
        if (sc === quote) break;
      }
      regexAllowed = false;
      prevToken = "str";
      lineStartToken = false;
      continue;
    }

    // Template literal start '`'
    if (ch === 96) {
      inTemplate = true;
      i++;
      lineStartToken = false;
      continue;
    }

    // Regex literal `/pattern/flags` when `/` is in expression-start position
    if (ch === 47 && regexAllowed) {
      i++;
      let inCharClass = false;
      let closedRegex = false;
      while (i < n) {
        const rc = source.charCodeAt(i) as i64;
        if (rc === 92) {
          if (i + 1 < n && (source.charCodeAt(i + 1) as i64) === 10) lineNo++;
          i += i + 1 < n ? 2 : 1;
          continue;
        }
        if (rc === 10) {
          lineNo++;
          i++;
          break;
        }
        if (rc === 91) {
          inCharClass = true;
          i++;
          continue;
        }
        if (rc === 93) {
          inCharClass = false;
          i++;
          continue;
        }
        if (rc === 47 && !inCharClass) {
          i++;
          closedRegex = true;
          break;
        }
        i++;
      }
      if (closedRegex) {
        while (i < n && isIdentPart(source.charCodeAt(i) as i64)) i++;
      }
      regexAllowed = false;
      prevToken = "regex";
      lineStartToken = false;
      continue;
    }

    // Number literal
    if (isDigit(ch)) {
      i++;
      while (i < n) {
        const nc = source.charCodeAt(i) as i64;
        if (isIdentPart(nc) || nc === 46) i++;
        else break;
      }
      regexAllowed = false;
      prevToken = "num";
      lineStartToken = false;
      continue;
    }

    // Identifier / keyword (including `#private` method names)
    if (isIdentStart(ch)) {
      const startIdx = i;
      i++;
      while (i < n && isIdentPart(source.charCodeAt(i) as i64)) i++;
      const word = source.slice(startIdx as i64, i as i64);

      if (activeFnDepth < 0) {
        if (depth === 0 && parenDepth === 0) {
          if (pendingFnAwaitName) {
            pendingFnName = word.clone();
            pendingFnAliases = [word.clone()];
            pendingFnAwaitName = false;
          } else if (pendingClassAwaitName) {
            pendingClassName = word.clone();
            pendingClassAwaitName = false;
          } else if (word === "declare" && lineStartToken) {
            sawDeclare = true;
          } else if (word === "function" && !sawDeclare && pendingFnName === "") {
            pendingFnAwaitName = true;
            pendingFnStart = lineNo;
            pendingFnTargetDepth = 0;
            pendingFnSawParenOpen = false;
            pendingFnSawParenClose = false;
            pendingFnParenBase = parenDepth;
          } else if (
            word === "class" &&
            !sawDeclare &&
            pendingClassName === "" &&
            pendingFnName === ""
          ) {
            pendingClassAwaitName = true;
          }
        } else if (
          depth === 1 &&
          activeClassName !== "" &&
          parenDepth === 0 &&
          pendingFnName === ""
        ) {
          if (METHOD_MODIFIERS.has(word)) {
            // Modifier before a class method or field; keep waiting for member name.
          } else if (
            !NON_METHOD_KEYWORDS.has(word) &&
            (lineStartToken ||
              METHOD_MODIFIERS.has(prevToken) ||
              prevToken === ";" ||
              prevToken === "}")
          ) {
            candidateMethodName = word.clone();
            candidateMethodLine = lineNo;
          } else {
            candidateMethodName = "";
          }
        }
      } else if (depth === 0 && lineStartToken && (word === "function" || word === "class")) {
        // Unexpected top-level declaration while still inside an active span indicates drift.
        balanced = false;
      }

      regexAllowed = REGEX_PRECEDING_KEYWORDS.has(word);
      prevToken = word;
      lineStartToken = false;
      continue;
    }

    // Multi-character operators we care about (`=>`, `++`, `--`)
    if (ch === 61 && next === 62) {
      // '=>'
      prevToken = "=>";
      regexAllowed = true;
      lineStartToken = false;
      i += 2;
      continue;
    }
    if ((ch === 43 && next === 43) || (ch === 45 && next === 45)) {
      // '++' or '--'
      prevToken = ch === 43 ? "++" : "--";
      regexAllowed = false;
      lineStartToken = false;
      i += 2;
      continue;
    }

    // Single-character punctuation
    if (ch === 40) {
      // '('
      if (
        depth === 1 &&
        activeClassName !== "" &&
        activeFnDepth < 0 &&
        pendingFnName === "" &&
        candidateMethodName !== "" &&
        parenDepth === 0
      ) {
        const qualified = `${activeClassName}.${candidateMethodName}`;
        pendingFnName = qualified.clone();
        pendingFnAliases = [qualified];
        if (candidateMethodName === "constructor") {
          pendingFnAliases.push(`new ${activeClassName}`);
        }
        pendingFnStart = candidateMethodLine;
        pendingFnTargetDepth = 1;
        pendingFnSawParenOpen = false;
        pendingFnSawParenClose = false;
        pendingFnParenBase = parenDepth;
        candidateMethodName = "";
      }
      if (
        pendingFnName !== "" &&
        !pendingFnSawParenOpen &&
        depth === pendingFnTargetDepth &&
        parenDepth === pendingFnParenBase
      ) {
        pendingFnSawParenOpen = true;
      }
      parenDepth++;
      prevToken = "(";
      regexAllowed = true;
      lineStartToken = false;
      i++;
      continue;
    }

    if (ch === 41) {
      // ')'
      if (parenDepth > 0) parenDepth--;
      if (
        pendingFnName !== "" &&
        pendingFnSawParenOpen &&
        !pendingFnSawParenClose &&
        depth === pendingFnTargetDepth &&
        parenDepth === pendingFnParenBase
      ) {
        pendingFnSawParenClose = true;
      }
      prevToken = ")";
      regexAllowed = false;
      lineStartToken = false;
      i++;
      continue;
    }

    if (ch === 123) {
      // '{'
      if (pendingClassName !== "" && depth === 0 && parenDepth === 0) {
        activeClassName = pendingClassName;
        activeClassDepth = 0;
        pendingClassName = "";
      } else if (
        pendingFnName !== "" &&
        activeFnDepth < 0 &&
        depth === pendingFnTargetDepth &&
        parenDepth === pendingFnParenBase &&
        pendingFnSawParenClose &&
        !TYPE_LITERAL_PREV_TOKENS.has(prevToken)
      ) {
        activeFnName = pendingFnName;
        activeFnAliases = pendingFnAliases;
        activeFnStart = pendingFnStart;
        activeFnDepth = depth;
        pendingFnName = "";
        pendingFnAliases = [];
        pendingFnSawParenOpen = false;
        pendingFnSawParenClose = false;
      }
      candidateMethodName = "";
      depth++;
      prevToken = "{";
      regexAllowed = true;
      lineStartToken = false;
      i++;
      continue;
    }

    if (ch === 125) {
      // '}'
      if (depth > 0) {
        depth--;
      } else {
        balanced = false;
      }
      // Check if this '}' closes a template interpolation `${ ... }`
      if (
        templateExprDepths.length > 0 &&
        depth === templateExprDepths[templateExprDepths.length - 1]!
      ) {
        templateExprDepths.pop();
        inTemplate = true;
        prevToken = "}";
        lineStartToken = false;
        i++;
        continue;
      }
      if (activeFnDepth >= 0 && depth === activeFnDepth) {
        spans.push({
          name: activeFnName,
          aliases: activeFnAliases,
          startLine: activeFnStart,
          endLine: lineNo,
        });
        activeFnName = "";
        activeFnAliases = [];
        activeFnStart = 0;
        activeFnDepth = -1;
      }
      if (activeClassDepth >= 0 && depth === activeClassDepth) {
        activeClassName = "";
        activeClassDepth = -1;
        candidateMethodName = "";
      }
      if (depth === 0) sawDeclare = false;
      prevToken = "}";
      regexAllowed = true;
      lineStartToken = false;
      i++;
      continue;
    }

    if (ch === 59) {
      // ';' cancels pending header/declare/candidate at the same depth outside parens
      if (parenDepth === 0) {
        if (pendingFnName !== "" && depth === pendingFnTargetDepth) {
          pendingFnName = "";
          pendingFnAliases = [];
          pendingFnSawParenOpen = false;
          pendingFnSawParenClose = false;
        }
        if (pendingFnAwaitName && depth === 0) pendingFnAwaitName = false;
        if (pendingClassName !== "" && depth === 0) pendingClassName = "";
        if (pendingClassAwaitName && depth === 0) pendingClassAwaitName = false;
        if (depth === 1) candidateMethodName = "";
        if (depth === 0) sawDeclare = false;
      }
      prevToken = ";";
      regexAllowed = true;
      lineStartToken = false;
      i++;
      continue;
    }

    // Other punctuation (e.g. `:`, `|`, `&`, `<`, `>`, `,`, `=`, `?`, `]`, `[`, `.`)
    const chStr = source[i]!;
    if (ch === 61 && depth === 1 && parenDepth === 0 && pendingFnName === "") {
      // Class field initializer (`foo = ...`) is not a method
      candidateMethodName = "";
    }
    if (ch === 58 && depth === 1 && parenDepth === 0 && pendingFnName === "") {
      // Class field type annotation (`foo: T`) is not a method
      candidateMethodName = "";
    }
    prevToken = chStr;
    regexAllowed = ch !== 93 && ch !== 46; // ']' and '.' do not precede regex literals
    lineStartToken = false;
    i++;
  }

  if (
    depth !== 0 ||
    parenDepth !== 0 ||
    inTemplate ||
    templateExprDepths.length > 0 ||
    activeFnDepth >= 0
  ) {
    balanced = false;
  }

  return { spans, balanced, finalDepth: depth };
}

// Extracts 1-indexed [startLine, endLine] spans for all top-level functions and class methods
// in a Fish source file.
export function extractFunctionSpans(source: string): FunctionSpan[] {
  return extractFunctionSpansChecked(source).spans;
}

function isConservativeFallbackPath(path: string): boolean {
  if (
    path.startsWith("src/runtime/") ||
    path.startsWith("src/std/") ||
    path.startsWith("std/") ||
    path.startsWith("vendor/") ||
    path.startsWith("scripts/")
  )
    return true;
  if (path.startsWith("src/") && !path.endsWith(".fsh")) return true;
  return false;
}

function programMatchesTestPath(programName: string, testPath: string): boolean {
  if (!testPath.startsWith("tests/programs/")) return false;
  const rel = testPath.slice("tests/programs/".length as i64);
  if (programName === rel) return true;
  if (programName.startsWith(`${rel} > `)) return true;
  const slash = rel.indexOf("/");
  if (slash > 0) {
    const dir = rel.slice(0, slash);
    if (programName === dir || programName.startsWith(`${dir} > `)) return true;
  }
  return false;
}

// Selects the exact subset of golden programs whose coverage touches any changed compiler
// function, falling back conservatively to all programs whenever a change cannot be
// proven to stay inside mapped function bodies.
export function selectAffectedPrograms(
  map: Ref<GoldenCoverageMap>,
  changedFiles: Ref<ChangedFile[]>,
  fileSources: Ref<Map<string, string>>,
  allPrograms: Ref<string[]>,
): SelectionResult {
  if (changedFiles.length === 0) {
    return {
      fallbackAll: false,
      reason: "no changed files",
      selected: [],
      changedFunctions: [],
    };
  }

  let mappedFiles = new Set<string>();
  for (const fnKey of Object.keys(map.functions)) {
    const colon = fnKey.lastIndexOf(":");
    if (colon > 0) mappedFiles.add(fnKey.slice(0, colon));
  }

  let selectedSet = new Set<string>();
  let changedFnSet = new Set<string>();

  for (const cf of changedFiles) {
    const path = cf.path.replaceAll("\\", "/");
    if (path.startsWith("tests/programs/")) {
      for (const prog of allPrograms) {
        if (programMatchesTestPath(prog, path)) selectedSet.add(prog.clone());
      }
      continue;
    }

    if (isConservativeFallbackPath(path)) {
      return {
        fallbackAll: true,
        reason: `conservative fallback for '${path}'`,
        selected: [...allPrograms],
        changedFunctions: [],
      };
    }

    if (!path.startsWith("src/") || !path.endsWith(".fsh")) {
      // Non-compiler files (docs, tests, religion state, etc.) do not trigger fallback.
      continue;
    }

    if (cf.deleted) {
      return {
        fallbackAll: true,
        reason: `deleted compiler file '${path}'`,
        selected: [...allPrograms],
        changedFunctions: [],
      };
    }

    if (!mappedFiles.has(path)) {
      return {
        fallbackAll: true,
        reason: `compiler file '${path}' is not in coverage map`,
        selected: [...allPrograms],
        changedFunctions: [],
      };
    }

    const src = fileSources.get(path);
    if (src === undefined) {
      return {
        fallbackAll: true,
        reason: `missing source for compiler file '${path}'`,
        selected: [...allPrograms],
        changedFunctions: [],
      };
    }

    const extracted = extractFunctionSpansChecked(src!);
    if (!extracted.balanced) {
      return {
        fallbackAll: true,
        reason: `unbalanced brace structure in '${path}' (final depth ${extracted.finalDepth})`,
        selected: [...allPrograms],
        changedFunctions: [],
      };
    }
    const spans = extracted.spans;

    if (cf.lines.length === 0 && cf.deletionAnchors.length === 0) {
      return {
        fallbackAll: true,
        reason: `no diff line info for '${path}'`,
        selected: [...allPrograms],
        changedFunctions: [],
      };
    }

    // Check added/modified lines (inclusive of startLine..endLine).
    for (const ln of cf.lines) {
      let matchedSpan: FunctionSpan | undefined = undefined;
      for (const sp of spans) {
        if (ln >= sp.startLine && ln <= sp.endLine) {
          matchedSpan = sp.clone();
          break;
        }
      }
      if (matchedSpan === undefined) {
        return {
          fallbackAll: true,
          reason: `change outside function body in '${path}' at line ${ln}`,
          selected: [...allPrograms],
          changedFunctions: [],
        };
      }

      let foundKey = "";
      for (const alias of matchedSpan!.aliases) {
        const candidate = `${path}:${alias}`;
        if (map.functions[candidate] !== undefined) {
          foundKey = candidate;
          break;
        }
      }
      if (foundKey === "") {
        return {
          fallbackAll: true,
          reason: `function '${path}:${matchedSpan!.name}' is not in coverage map`,
          selected: [...allPrograms],
          changedFunctions: [],
        };
      }

      changedFnSet.add(foundKey.clone());
      const indices = map.functions[foundKey]!;
      for (const idx of indices) {
        if (idx >= 0 && (idx as usize) < map.programs.length) {
          selectedSet.add(map.programs[idx as usize]!.clone());
        }
      }
    }

    // Check pure deletions: a deletion anchor `afterLine` is only proven to be inside a
    // function when strictly before its closing brace (`afterLine >= startLine && afterLine < endLine`).
    for (const anchor of cf.deletionAnchors) {
      let matchedSpan: FunctionSpan | undefined = undefined;
      for (const sp of spans) {
        if (anchor >= sp.startLine && anchor < sp.endLine) {
          matchedSpan = sp.clone();
          break;
        }
      }
      if (matchedSpan === undefined) {
        return {
          fallbackAll: true,
          reason: `pure deletion outside function body in '${path}' after line ${anchor}`,
          selected: [...allPrograms],
          changedFunctions: [],
        };
      }

      let foundKey = "";
      for (const alias of matchedSpan!.aliases) {
        const candidate = `${path}:${alias}`;
        if (map.functions[candidate] !== undefined) {
          foundKey = candidate;
          break;
        }
      }
      if (foundKey === "") {
        return {
          fallbackAll: true,
          reason: `function '${path}:${matchedSpan!.name}' is not in coverage map`,
          selected: [...allPrograms],
          changedFunctions: [],
        };
      }

      changedFnSet.add(foundKey.clone());
      const indices = map.functions[foundKey]!;
      for (const idx of indices) {
        if (idx >= 0 && (idx as usize) < map.programs.length) {
          selectedSet.add(map.programs[idx as usize]!.clone());
        }
      }
    }
  }

  let selected: string[] = [];
  for (const prog of allPrograms) {
    if (selectedSet.has(prog)) selected.push(prog.clone());
  }
  let changedFunctions: string[] = [];
  for (const fnKey of changedFnSet) changedFunctions.push(fnKey.clone());
  changedFunctions.sort();

  return {
    fallbackAll: false,
    reason: "",
    selected,
    changedFunctions,
  };
}

export type GitDiffCollection = {
  ok: boolean;
  error: string;
  changedFiles: ChangedFile[];
  fileSources: Map<string, string>;
};

// Runs `git diff -U0 --no-renames <baseRef>` in `repoRoot` and loads current file contents for
// changed compiler files, also including untracked files under `src/` when diffing against `HEAD`.
export function collectGitChanges(
  repoRoot: string,
  baseRef: string,
): GitDiffCollection {
  const diffRes = spawnSync("git", ["diff", "-U0", "--no-renames", baseRef], {
    cwd: repoRoot,
    timeout: 30000,
  });
  if ((diffRes.status ?? -1) !== 0 || diffRes.error !== null) {
    const errText = new TextDecoder().decode(diffRes.stderr).trim();
    return {
      ok: false,
      error: errText !== "" ? errText : `git diff ${baseRef} failed`,
      changedFiles: [],
      fileSources: new Map<string, string>(),
    };
  }
  const diffText = new TextDecoder().decode(diffRes.stdout);
  let changedFiles = parseUnifiedDiff(diffText);

  if (baseRef === "HEAD") {
    const statusRes = spawnSync(
      "git",
      ["ls-files", "--others", "--exclude-standard", "src"],
      {
        cwd: repoRoot,
        timeout: 15000,
      },
    );
    if ((statusRes.status ?? -1) === 0 && statusRes.error === null) {
      const untracked = new TextDecoder().decode(statusRes.stdout);
      for (const raw of untracked.split("\n")) {
        const p = raw.trim().replaceAll("\\", "/");
        if (p !== "") {
          changedFiles.push({
            path: p,
            deleted: false,
            lines: [1],
            deletionAnchors: [],
          });
        }
      }
    }
  }

  let fileSources = new Map<string, string>();
  for (const cf of changedFiles) {
    if (cf.deleted) continue;
    if (cf.path.startsWith("src/") && cf.path.endsWith(".fsh")) {
      const full = join(repoRoot, cf.path);
      if (existsSync(full)) {
        try {
          fileSources.set(cf.path.clone(), readFileSync(full, "utf8"));
        } catch (_e) {}
      }
    }
  }

  return {
    ok: true,
    error: "",
    changedFiles,
    fileSources,
  };
}
