// Pure helpers for linting foreign source files (`.c`, `.cpp`, `.cc`, `.cxx`, `.h`, `.hpp`,
// `.rs`) under `src/` and `vendor/` and `declare function` declarations under `src/` against
// a shrinking, checked-in allowlist.

export const FOREIGN_EXTENSIONS: string[] = [
  ".c",
  ".cpp",
  ".cc",
  ".cxx",
  ".h",
  ".hpp",
  ".rs",
];

export type ForeignLintOptions = {
  update: boolean;
  root: string | undefined;
  allowlist: string | undefined;
};

export type ParseArgsResult =
  { ok: true; options: ForeignLintOptions } | { ok: false; error: string };

export type ParsedAllowlist = {
  files: string[];
  declares: string[];
};

export type ParseAllowlistResult =
  { ok: true; allowlist: ParsedAllowlist } | { ok: false; error: string };

export type ForeignLintResult = {
  unexpectedFiles: string[];
  staleFiles: string[];
  unexpectedDeclares: string[];
  staleDeclares: string[];
  totalFiles: usize;
  totalDeclares: usize;
};

// Normalizes path separators to POSIX `/` and strips leading `./`.
export function normalizeRelPath(path: string): string {
  let p = path.replaceAll("\\", "/");
  while (p.startsWith("./")) {
    p = p.slice(2);
  }
  return p;
}

// Returns true if `relPath` is a foreign source file under `src/` or `vendor/`.
export function isForeignSourcePath(relPath: string): boolean {
  const norm = normalizeRelPath(relPath);
  if (!norm.startsWith("src/") && !norm.startsWith("vendor/")) {
    return false;
  }
  const lower = norm.toLowerCase();
  for (let i: usize = 0; i < FOREIGN_EXTENSIONS.length; i++) {
    if (lower.endsWith(FOREIGN_EXTENSIONS[i]!)) {
      return true;
    }
  }
  return false;
}

// Returns true if `relPath` is a Fish source file under `src/` (including `src/std/`).
export function isScannedFishPath(relPath: string): boolean {
  const norm = normalizeRelPath(relPath);
  return norm.startsWith("src/") && norm.endsWith(".fsh");
}

function isIdentStart(code: u16): boolean {
  return (
    (code >= 65 && code <= 90) ||
    (code >= 97 && code <= 122) ||
    code === 95 ||
    code === 36
  );
}

function isIdentPart(code: u16): boolean {
  return isIdentStart(code) || (code >= 48 && code <= 57);
}

function isWhitespace(code: u16): boolean {
  return code === 32 || code === 9 || code === 10 || code === 13 || code === 12;
}

// Sorts a string array in ASCII/lexicographical order and removes duplicates.
export function sortUnique(items: Ref<string[]>): string[] {
  let copy: string[] = [];
  for (let i: usize = 0; i < items.length; i++) {
    copy.push(items[i]!);
  }
  copy.sort((a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0));
  let out: string[] = [];
  for (let i: usize = 0; i < copy.length; i++) {
    const item = copy[i]!;
    if (out.length === 0 || out[out.length - 1]! !== item) {
      out.push(item);
    }
  }
  return out;
}

// Extracts all Fish `declare function <name>(...)` declarations from a `.fsh` source string,
// skipping line comments (`//`), block comments (`/* ... */`), quoted strings (`"..."`, `'...'`),
// and template literals (`` `...` ``, including nested `${...}` expressions).
// Returns sorted unique function names.
export function extractDeclareFunctions(source: string): string[] {
  const n: usize = source.length;
  let i: usize = 0;
  let found: string[] = [];

  // Tracks template literal interpolation brace depths: each entry is the `{` depth
  // inside an active `${ ... }` interpolation.
  let templateExprDepths: i64[] = [];

  // Tracks whether the immediately preceding non-whitespace token was `.`,
  // `declare`, or `declare function`.
  let prevToken = "";
  let prevWasDeclare = false;
  let expectFnName = false;

  while (i < n) {
    const c = source.charCodeAt(i);

    // Whitespace
    if (isWhitespace(c)) {
      i++;
      continue;
    }

    // Line comment `// ...`
    if (c === 47 && i + 1 < n && source.charCodeAt(i + 1) === 47) {
      i += 2;
      while (i < n && source.charCodeAt(i) !== 10) {
        i++;
      }
      continue;
    }

    // Block comment `/* ... */`
    if (c === 47 && i + 1 < n && source.charCodeAt(i + 1) === 42) {
      i += 2;
      while (i + 1 < n) {
        if (source.charCodeAt(i) === 42 && source.charCodeAt(i + 1) === 47) {
          i += 2;
          break;
        }
        i++;
      }
      if (i + 1 >= n && i < n) {
        i = n;
      }
      continue;
    }

    // Single or double quoted string
    if (c === 34 || c === 39) {
      const quote = c;
      i++;
      while (i < n) {
        const ch = source.charCodeAt(i);
        if (ch === 92) {
          i += 2;
          continue;
        }
        i++;
        if (ch === quote) break;
      }
      prevToken = "";
      prevWasDeclare = false;
      expectFnName = false;
      continue;
    }

    // Template literal start `` ` ``
    if (c === 96) {
      i++;
      while (i < n) {
        const ch = source.charCodeAt(i);
        if (ch === 92) {
          i += 2;
          continue;
        }
        if (ch === 96) {
          i++;
          break;
        }
        if (ch === 36 && i + 1 < n && source.charCodeAt(i + 1) === 123) {
          i += 2;
          templateExprDepths.push(1);
          break;
        }
        i++;
      }
      prevToken = "";
      prevWasDeclare = false;
      expectFnName = false;
      continue;
    }

    // Track braces when inside a template `${ ... }` interpolation
    if (templateExprDepths.length > 0) {
      if (c === 123) {
        const idx = templateExprDepths.length - 1;
        templateExprDepths[idx] = templateExprDepths[idx]! + 1;
        i++;
        prevToken = "{";
        prevWasDeclare = false;
        expectFnName = false;
        continue;
      }
      if (c === 125) {
        const idx = templateExprDepths.length - 1;
        const depth = templateExprDepths[idx]! - 1;
        i++;
        prevToken = "";
        prevWasDeclare = false;
        expectFnName = false;
        if (depth === 0) {
          templateExprDepths.pop();
          // Resume scanning the enclosing template literal
          while (i < n) {
            const ch = source.charCodeAt(i);
            if (ch === 92) {
              i += 2;
              continue;
            }
            if (ch === 96) {
              i++;
              break;
            }
            if (ch === 36 && i + 1 < n && source.charCodeAt(i + 1) === 123) {
              i += 2;
              templateExprDepths.push(1);
              break;
            }
            i++;
          }
        } else {
          templateExprDepths[idx] = depth;
        }
        continue;
      }
    }

    // Identifier / keyword
    if (isIdentStart(c)) {
      const start: usize = i;
      i++;
      while (i < n && isIdentPart(source.charCodeAt(i))) {
        i++;
      }
      const word = source.slice(start as i64, i as i64);

      if (expectFnName) {
        // Confirm followed by `(` or `<` after optional whitespace
        let look: usize = i;
        while (look < n && isWhitespace(source.charCodeAt(look))) {
          look++;
        }
        if (
          look < n &&
          (source.charCodeAt(look) === 40 || source.charCodeAt(look) === 60)
        ) {
          found.push(word);
        }
        prevToken = word;
        prevWasDeclare = false;
        expectFnName = false;
      } else if (prevWasDeclare && word === "function") {
        prevToken = word;
        prevWasDeclare = false;
        expectFnName = true;
      } else if (word === "declare" && prevToken !== ".") {
        prevToken = word;
        prevWasDeclare = true;
        expectFnName = false;
      } else {
        prevToken = word;
        prevWasDeclare = false;
        expectFnName = false;
      }
      continue;
    }

    // Punctuation
    if (c === 46) {
      prevToken = ".";
    } else {
      prevToken = "";
    }
    prevWasDeclare = false;
    expectFnName = false;
    i++;
  }

  return sortUnique(found);
}

// Formats a `(file, functionName)` pair into its canonical allowlist key.
export function formatDeclareKey(relPath: string, fnName: string): string {
  return `${normalizeRelPath(relPath)} ${fnName}`;
}

// Parses the checked-in `scripts/foreign_allowlist.txt` manifest.
export function parseAllowlist(text: string): ParseAllowlistResult {
  const lines = text.split("\n");
  let files: string[] = [];
  let declares: string[] = [];
  let seenFiles = new Set<string>();
  let seenDeclares = new Set<string>();

  for (let i: usize = 0; i < lines.length; i++) {
    const raw = lines[i]!.trim();
    if (raw === "" || raw.startsWith("#")) continue;

    if (raw.startsWith("file ")) {
      const path = normalizeRelPath(raw.slice(5).trim());
      if (path === "" || path.includes(" ")) {
        return {
          ok: false,
          error: `allowlist line ${i + 1}: invalid file entry '${raw}'`,
        };
      }
      if (seenFiles.has(path)) {
        return {
          ok: false,
          error: `allowlist line ${i + 1}: duplicate file entry '${path}'`,
        };
      }
      seenFiles.add(path);
      files.push(path);
      continue;
    }

    if (raw.startsWith("declare ")) {
      const rest = raw.slice(8).trim();
      const spaceIdx = rest.indexOf(" ");
      if (spaceIdx <= 0) {
        return {
          ok: false,
          error: `allowlist line ${i + 1}: invalid declare entry '${raw}'`,
        };
      }
      const path = normalizeRelPath(rest.slice(0, spaceIdx).trim());
      const fnName = rest.slice(spaceIdx + 1).trim();
      if (path === "" || fnName === "" || fnName.includes(" ")) {
        return {
          ok: false,
          error: `allowlist line ${i + 1}: invalid declare entry '${raw}'`,
        };
      }
      const key = formatDeclareKey(path, fnName);
      if (seenDeclares.has(key)) {
        return {
          ok: false,
          error: `allowlist line ${i + 1}: duplicate declare entry '${key}'`,
        };
      }
      seenDeclares.add(key);
      declares.push(key);
      continue;
    }

    return {
      ok: false,
      error: `allowlist line ${i + 1}: unrecognized directive '${raw}'`,
    };
  }

  return {
    ok: true,
    allowlist: {
      files: sortUnique(files),
      declares: sortUnique(declares),
    },
  };
}

// Serializes the allowlist deterministically for `scripts/foreign_allowlist.txt`.
export function formatAllowlist(
  files: Ref<string[]>,
  declares: Ref<string[]>,
): string {
  const sortedFiles = sortUnique(files);
  const sortedDeclares = sortUnique(declares);

  let lines: string[] = [
    "# Foreign code allowlist for src/ and vendor/.",
    "# Managed by `fishc run scripts/foreign_lint.fsh -- --update`.",
    "# Entries may only be removed as runtime units move to Fish; adding new",
    "# foreign source files or `declare function` declarations fails `--check`.",
    "#",
    "# Format:",
    "#   file <relative-path>",
    "#   declare <relative-path> <function-name>",
    "",
  ];

  for (let i: usize = 0; i < sortedFiles.length; i++) {
    lines.push(`file ${sortedFiles[i]!}`);
  }
  if (sortedFiles.length > 0 && sortedDeclares.length > 0) {
    lines.push("");
  }
  for (let i: usize = 0; i < sortedDeclares.length; i++) {
    lines.push(`declare ${sortedDeclares[i]!}`);
  }
  lines.push("");
  return lines.join("\n");
}

// Compares actual foreign files and `declare function` entries against the allowlist.
export function evaluateForeignLint(
  actualFiles: Ref<string[]>,
  actualDeclares: Ref<string[]>,
  allowedFiles: Ref<string[]>,
  allowedDeclares: Ref<string[]>,
): ForeignLintResult {
  const normActualFiles = sortUnique(actualFiles);
  const normActualDeclares = sortUnique(actualDeclares);
  const normAllowedFiles = sortUnique(allowedFiles);
  const normAllowedDeclares = sortUnique(allowedDeclares);

  let actualFileSet = new Set<string>();
  for (let i: usize = 0; i < normActualFiles.length; i++) {
    actualFileSet.add(normActualFiles[i]!);
  }
  let allowedFileSet = new Set<string>();
  for (let i: usize = 0; i < normAllowedFiles.length; i++) {
    allowedFileSet.add(normAllowedFiles[i]!);
  }

  let actualDeclareSet = new Set<string>();
  for (let i: usize = 0; i < normActualDeclares.length; i++) {
    actualDeclareSet.add(normActualDeclares[i]!);
  }
  let allowedDeclareSet = new Set<string>();
  for (let i: usize = 0; i < normAllowedDeclares.length; i++) {
    allowedDeclareSet.add(normAllowedDeclares[i]!);
  }

  let unexpectedFiles: string[] = [];
  for (let i: usize = 0; i < normActualFiles.length; i++) {
    const f = normActualFiles[i]!;
    if (!allowedFileSet.has(f)) unexpectedFiles.push(f);
  }

  let staleFiles: string[] = [];
  for (let i: usize = 0; i < normAllowedFiles.length; i++) {
    const f = normAllowedFiles[i]!;
    if (!actualFileSet.has(f)) staleFiles.push(f);
  }

  let unexpectedDeclares: string[] = [];
  for (let i: usize = 0; i < normActualDeclares.length; i++) {
    const d = normActualDeclares[i]!;
    if (!allowedDeclareSet.has(d)) unexpectedDeclares.push(d);
  }

  let staleDeclares: string[] = [];
  for (let i: usize = 0; i < normAllowedDeclares.length; i++) {
    const d = normAllowedDeclares[i]!;
    if (!actualDeclareSet.has(d)) staleDeclares.push(d);
  }

  return {
    unexpectedFiles,
    staleFiles,
    unexpectedDeclares,
    staleDeclares,
    totalFiles: normActualFiles.length,
    totalDeclares: normActualDeclares.length,
  };
}

// Returns true when there are no unexpected or stale entries.
export function lintPassed(result: Ref<ForeignLintResult>): boolean {
  return (
    result.unexpectedFiles.length === 0 &&
    result.staleFiles.length === 0 &&
    result.unexpectedDeclares.length === 0 &&
    result.staleDeclares.length === 0
  );
}

// Formats a concise human-readable report for `--check`.
export function formatLintReport(result: Ref<ForeignLintResult>): string {
  if (lintPassed(result)) {
    return `foreign-lint: ok (${result.totalFiles} foreign files, ${result.totalDeclares} declare functions in allowlist)`;
  }

  let lines: string[] = [
    `foreign-lint: failed (${result.unexpectedFiles.length} unexpected files, ${result.staleFiles.length} stale files, ${result.unexpectedDeclares.length} unexpected declares, ${result.staleDeclares.length} stale declares)`,
  ];

  if (result.unexpectedFiles.length > 0) {
    lines.push(
      "  unexpected foreign files (new C/C++/Rust files in src/ or vendor/ are forbidden):",
    );
    for (let i: usize = 0; i < result.unexpectedFiles.length; i++) {
      lines.push(`    + ${result.unexpectedFiles[i]!}`);
    }
  }

  if (result.unexpectedDeclares.length > 0) {
    lines.push(
      "  unexpected `declare function` entries (new C/foreign declarations in src/ are forbidden):",
    );
    for (let i: usize = 0; i < result.unexpectedDeclares.length; i++) {
      lines.push(`    + ${result.unexpectedDeclares[i]!}`);
    }
  }

  if (result.staleFiles.length > 0) {
    lines.push(
      "  stale file allowlist entries (file was removed; shrink allowlist with `--update`):",
    );
    for (let i: usize = 0; i < result.staleFiles.length; i++) {
      lines.push(`    - ${result.staleFiles[i]!}`);
    }
  }

  if (result.staleDeclares.length > 0) {
    lines.push(
      "  stale `declare function` allowlist entries (declaration was removed; shrink allowlist with `--update`):",
    );
    for (let i: usize = 0; i < result.staleDeclares.length; i++) {
      lines.push(`    - ${result.staleDeclares[i]!}`);
    }
  }

  return lines.join("\n");
}

// Parses CLI arguments for `scripts/foreign_lint.fsh`.
export function parseForeignLintArgs(args: Ref<string[]>): ParseArgsResult {
  let sawCheck = false;
  let sawUpdate = false;
  let root: string | undefined = undefined;
  let allowlist: string | undefined = undefined;

  let i: usize = 0;
  while (i < args.length) {
    const arg = args[i]!;
    if (arg === "--check") {
      sawCheck = true;
      i++;
    } else if (arg === "--update") {
      sawUpdate = true;
      i++;
    } else if (arg === "--root") {
      if (i + 1 >= args.length) {
        return { ok: false, error: "--root requires a directory path" };
      }
      root = args[i + 1]!;
      i += 2;
    } else if (arg === "--allowlist") {
      if (i + 1 >= args.length) {
        return { ok: false, error: "--allowlist requires a file path" };
      }
      allowlist = args[i + 1]!;
      i += 2;
    } else {
      return { ok: false, error: `unknown argument '${arg}'` };
    }
  }

  if (sawCheck && sawUpdate) {
    return { ok: false, error: "--check and --update cannot be used together" };
  }

  return {
    ok: true,
    options: {
      update: sawUpdate,
      root,
      allowlist,
    },
  };
}
