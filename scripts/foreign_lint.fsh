// Lints `src/` and `vendor/` against `scripts/foreign_allowlist.txt` to ensure no new
// C, C++, Rust, or vendored source files and no new `declare function` declarations
// enter the compiler or standard library, while requiring stale entries to be removed
// so the allowlist strictly shrinks as runtime units move to Fish.
//
// Usage:
//   fishc run scripts/foreign_lint.fsh -- [--check | --update] [--root <dir>] [--allowlist <path>]
import {
  existsSync,
  lstatSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "std:fs";
import { join, resolve } from "std:path";
import {
  evaluateForeignLint,
  extractDeclareFunctions,
  formatAllowlist,
  formatDeclareKey,
  formatLintReport,
  isForeignSourcePath,
  isScannedFishPath,
  lintPassed,
  parseAllowlist,
  parseForeignLintArgs,
  sortUnique,
} from "./foreign_lint_lib.fsh";

const USAGE =
  "usage: fishc run scripts/foreign_lint.fsh -- [--check | --update] [--root <dir>] [--allowlist <path>]";

function fail(message: string): never {
  console.error(`foreign-lint: ${message}`);
  return process.exit(1);
}

// Walks `dirPath` recursively, returning normalized relative paths (prefixed by `relPrefix`)
// for every regular file encountered.
function collectFiles(
  dirPath: string,
  relPrefix: string,
): string[] throws IoError {
  let out: string[] = [];
  if (!existsSync(dirPath)) return out;
  let stackDir: string[] = [dirPath];
  let stackRel: string[] = [relPrefix];

  while (stackDir.length > 0) {
    const curDir = stackDir.pop()!;
    const curRel = stackRel.pop()!;
    const entries = readdirSync(curDir);
    for (let i: usize = 0; i < entries.length; i++) {
      const name = entries[i]!;
      const full = join(curDir, name);
      const rel = `${curRel}/${name}`;
      const st = lstatSync(full);
      if (st.isDirectory()) {
        stackDir.push(full);
        stackRel.push(rel);
      } else if (st.isFile()) {
        out.push(rel);
      }
    }
  }
  return out;
}

type RepoScan = {
  files: string[];
  declares: string[];
};

function scanRepo(repoRoot: string): RepoScan throws IoError {
  let allPaths = collectFiles(join(repoRoot, "src"), "src");
  const vendorPaths = collectFiles(join(repoRoot, "vendor"), "vendor");
  for (let i: usize = 0; i < vendorPaths.length; i++) {
    allPaths.push(vendorPaths[i]!);
  }

  let foreignFiles: string[] = [];
  let declareKeys: string[] = [];

  for (let i: usize = 0; i < allPaths.length; i++) {
    const rel = allPaths[i]!;
    if (isForeignSourcePath(rel)) {
      foreignFiles.push(rel);
    } else if (isScannedFishPath(rel)) {
      const content = readFileSync(join(repoRoot, rel), "utf8");
      const fns = extractDeclareFunctions(content);
      for (let j: usize = 0; j < fns.length; j++) {
        declareKeys.push(formatDeclareKey(rel, fns[j]!));
      }
    }
  }

  return {
    files: sortUnique(foreignFiles),
    declares: sortUnique(declareKeys),
  };
}

function main(): void throws IoError {
  const parsedArgs = parseForeignLintArgs(process.argv.slice(2));
  if (parsedArgs.ok === false) {
    fail(`${parsedArgs.error}\n${USAGE}`);
  }
  const opts = parsedArgs.options;

  const repoRoot =
    opts.root !== undefined
      ? resolve(opts.root!)
      : resolve(import.meta.dir, "..");
  const allowlistPath =
    opts.allowlist !== undefined
      ? resolve(opts.allowlist!)
      : join(repoRoot, "scripts", "foreign_allowlist.txt");

  const scanned = scanRepo(repoRoot);

  if (opts.update) {
    const formatted = formatAllowlist(scanned.files, scanned.declares);
    writeFileSync(allowlistPath, formatted);
    console.log(
      `foreign-lint: updated ${allowlistPath} (${scanned.files.length} foreign files, ${scanned.declares.length} declare functions)`,
    );
    return;
  }

  if (!existsSync(allowlistPath)) {
    fail(
      `allowlist not found at ${allowlistPath}; run 'fishc run scripts/foreign_lint.fsh -- --update' to generate it`,
    );
  }

  const rawAllowlist = readFileSync(allowlistPath, "utf8");
  const parsedAllowlist = parseAllowlist(rawAllowlist);
  if (parsedAllowlist.ok === false) {
    fail(parsedAllowlist.error);
  }

  const result = evaluateForeignLint(
    scanned.files,
    scanned.declares,
    parsedAllowlist.allowlist.files,
    parsedAllowlist.allowlist.declares,
  );

  if (lintPassed(result)) {
    console.log(formatLintReport(result));
    return;
  }

  console.error(formatLintReport(result));
  process.exit(1);
}
