// Selecting which test files a commit changed for `fishc test --since <commit>`:
// git diff since `<commit>` plus uncommitted working-tree changes, global invalidation for
// manifest/lockfile/compiler/native changes, and transitive import + comptime read dependencies.
import { existsSync, readFileSync, realpathSync } from "std:fs";
import { basename, dirname, join, relative, resolve } from "std:path";
import { compilerDigest } from "./checkcache.fsh";
import { firstLine, git } from "./git.fsh";
import {
  aliasedSpecifier,
  findManifest,
  MANIFEST,
  readableFiles,
  readManifest,
  readsOf,
  type PathAlias,
} from "./manifest.fsh";
import { resolveSpecifier, specifierOf } from "./modules.fsh";
import { walk, type Ids } from "./nodes.fsh";
import { parse, type Expr, type Span, type Stmt } from "./parser.fsh";
import type { Reads } from "./reads.fsh";
import { readCompiler } from "./testcache.fsh";
import { testsListedIn } from "./tests.fsh";

const LOCKFILE = "fish.lock";

// Files changed since `<commit>` in git, including staged, unstaged, and untracked working-tree
// changes. `files` holds canonicalized absolute paths; `relativeFiles` holds slash-normalized
// paths relative to `repoRoot`.
export type ChangedFiles = {
  repoRoot: string;
  files: Set<string>;
  relativeFiles: string[];
};

// The result of selecting tests affected since `<commit>`.
// When `allReason` is set, global invalidation triggered and every file in `selected` must run.
export type SinceSelection = {
  selected: string[];
  omitted: string[];
  omittedTests: usize;
  allReason?: string;
};

// Direct dependencies of one `.fsh` file: resolved imported `.fsh`/`.ts` files, direct comptime
// or build-script file reads, and whether parsing or resolving failed so callers conservatively
// include the test.
type FileDeps = {
  imports: string[];
  reads: string[];
  uncertain: boolean;
};

function realOr(path: string): string {
  const abs = resolve(path);
  try {
    return realpathSync(abs);
  } catch (_e) {
    return abs;
  }
}

function slashPath(path: string): string {
  return path.replaceAll("\\", "/");
}

// Validates `<commit>` for `--since`, rejecting empty refs, leading `-` (option injection),
// and NUL bytes. Returns an error message when invalid, or undefined when valid.
export function validateSinceCommit(commit: string): string | undefined {
  if (commit === "" || commit.startsWith("-") || commit.includes("\0"))
    return `fishc test: --since takes a git commit or ref, not '${commit}'`;
  return undefined;
}

// Queries git for every file changed since `commit` plus uncommitted working-tree changes
// (staged, unstaged, and untracked non-ignored files).
/** @throws {Error} */
export function changedFilesSince(dir: string, commit: string): ChangedFiles {
  const bad = validateSinceCommit(commit);
  if (bad !== undefined) throw new Error(bad!);
  const top = git(dir, "rev-parse", "--show-toplevel");
  if (top.status !== 0)
    throw new Error(
      `fishc test: --since requires a git repository: ${firstLine(new TextDecoder().decode(top.stderr))}`,
    );
  const repoRoot = realOr(new TextDecoder().decode(top.stdout).trim());
  const diff = git(
    repoRoot,
    "-c",
    "core.quotepath=false",
    "diff",
    "--name-only",
    "--no-renames",
    "--no-ext-diff",
    "-z",
    commit,
    "--",
  );
  if (diff.status !== 0)
    throw new Error(
      `fishc test: --since '${commit}' failed: ${firstLine(new TextDecoder().decode(diff.stderr))}`,
    );
  let files = new Set<string>();
  let relSet = new Set<string>();
  const addRel = (raw: string) => {
    if (raw === "") return;
    const rel = slashPath(raw);
    relSet.add(rel);
    const full = join(repoRoot, rel);
    files.add(resolve(full));
    files.add(realOr(full));
  };
  const diffOut = new TextDecoder().decode(diff.stdout);
  for (const entry of diffOut.split("\0")) addRel(entry);
  // Untracked non-ignored files in the working tree.
  const untracked = git(
    repoRoot,
    "-c",
    "core.quotepath=false",
    "ls-files",
    "--others",
    "--exclude-standard",
    "-z",
  );
  if (untracked.status === 0) {
    const out = new TextDecoder().decode(untracked.stdout);
    for (const entry of out.split("\0")) addRel(entry);
  }
  // Belt-and-suspenders working-tree status (staged/unstaged/untracked/renamed).
  const status = git(
    repoRoot,
    "-c",
    "core.quotepath=false",
    "status",
    "--porcelain=v1",
    "-z",
  );
  if (status.status === 0) {
    const entries = new TextDecoder().decode(status.stdout).split("\0");
    let i: usize = 0;
    while (i < entries.length) {
      const entry = entries[i]!;
      i++;
      if (entry.length < 4) continue;
      const x = entry.charAt(0);
      const y = entry.charAt(1);
      addRel(entry.slice(3));
      if (x === "R" || x === "C" || y === "R" || y === "C") {
        if (i < entries.length) {
          addRel(entries[i]!);
          i++;
        }
      }
    }
  }
  let relativeFiles = [...relSet];
  relativeFiles.sort();
  return { repoRoot, files, relativeFiles };
}

function isNativeDepPath(rel: string): boolean {
  const norm = slashPath(rel);
  const name = basename(norm);
  if (
    norm.endsWith(".c") ||
    norm.endsWith(".h") ||
    norm.endsWith(".rs") ||
    name === "Cargo.toml" ||
    name === "Cargo.lock"
  )
    return true;
  if (norm.startsWith("native/") || norm.includes("/native/")) return true;
  return false;
}

function isCompilerRepo(repoRoot: string): boolean {
  return (
    existsSync(join(repoRoot, "stage0.toml")) &&
    existsSync(join(repoRoot, "src", "main.fsh"))
  );
}

// Returns why every test must run, or undefined when per-file dependency filtering applies.
export function globalInvalidationReason(
  repoRoot: string,
  relativeFiles: Ref<string[]>,
  storedCompiler?: string,
  currentCompiler?: string,
): string | undefined {
  if (
    storedCompiler !== undefined &&
    currentCompiler !== undefined &&
    storedCompiler !== currentCompiler
  )
    return "compiler changed";
  const inCompilerRepo = isCompilerRepo(repoRoot);
  for (const rel of relativeFiles) {
    const norm = slashPath(rel);
    const name = basename(norm);
    if (name === MANIFEST) return `${MANIFEST} changed`;
    if (name === LOCKFILE) return `${LOCKFILE} changed`;
    if (isNativeDepPath(norm)) return `native dependency changed (${norm})`;
    if (inCompilerRepo && norm.startsWith("src/"))
      return "compiler source changed";
  }
  return undefined;
}

// Direct imports and compile-time file reads of a single `.fsh` file.
function directDepsOf(
  file: string,
  pkgDir: string,
  aliases: Ref<PathAlias[]>,
  reads: Ref<Reads | undefined>,
  cache: Mut<Map<string, FileDeps>>,
): FileDeps {
  const key = realOr(file);
  const cached = cache.get(key);
  if (cached !== undefined) return cached!.clone();
  let src = "";
  try {
    src = readFileSync(key, "utf8");
  } catch (_e) {
    const out: FileDeps = { imports: [], reads: [], uncertain: true };
    cache.set(key, out.clone());
    return out;
  }
  let parsedStatements: Stmt[] = [];
  let ids: Ids = { last: 0 };
  try {
    parsedStatements = parse(src, ids);
  } catch (_e) {
    const out: FileDeps = { imports: [], reads: [], uncertain: true };
    cache.set(key, out.clone());
    return out;
  }
  let imports: string[] = [];
  let readDeps: string[] = [];
  let uncertain = false;
  let comptimeFns = new Set<string>();
  let comptimeNamespaces = new Set<string>();
  const dummySpan: Span = { start: 0, end: 0 };
  for (const s of parsedStatements) {
    if (s.kind === "import" && s.module === "std:comptime") {
      if (s.namespace !== undefined) comptimeNamespaces.add(s.namespace!);
      if (s.named !== undefined) {
        for (const sp of s.named!) {
          if (sp.name === "readText" || sp.name === "readBytes")
            comptimeFns.add(sp.alias ?? sp.name);
        }
      }
      continue;
    }
    const spec = specifierOf(s);
    if (spec === undefined) continue;
    if (spec === "build:") {
      readDeps.push(realOr(join(pkgDir, "build.fsh")));
      continue;
    }
    if (
      spec.startsWith("std:") ||
      spec.startsWith("node:") ||
      spec.startsWith("bun:") ||
      spec.startsWith("rust:") ||
      spec.startsWith("c:")
    )
      continue;
    let mapped = spec;
    if (aliases.length > 0) {
      try {
        mapped = aliasedSpecifier(pkgDir, aliases, key, spec) ?? spec;
      } catch (_e) {
        uncertain = true;
      }
    }
    if (!/^\.\.?(\/|$)/.test(mapped)) continue;
    let looked: string[] = [];
    try {
      const target = resolveSpecifier(key, mapped, dummySpan, looked);
      imports.push(realOr(target));
    } catch (_e) {
      for (const candidate of looked) readDeps.push(realOr(candidate));
      uncertain = true;
    }
  }
  if (comptimeFns.size > 0 || comptimeNamespaces.size > 0) {
    const readRoot = reads !== undefined ? reads!.dir : pkgDir;
    let dynamicRead = false;
    walk({ of: "stmts", node: parsedStatements }, (n) => {
      if (n.of !== "expr" || n.node.kind !== "call") return;
      const callee: Ref<Expr> = n.node.callee;
      const isReadCall =
        (callee.kind === "ident" && comptimeFns.has(callee.name)) ||
        (callee.kind === "member" &&
          callee.object.kind === "ident" &&
          comptimeNamespaces.has(callee.object.name) &&
          (callee.name === "readText" || callee.name === "readBytes"));
      if (!isReadCall) return;
      if (n.node.args.length > 0) {
        const firstArg: Ref<Expr> = n.node.args[0]!;
        if (firstArg.kind === "string") {
          readDeps.push(realOr(join(readRoot, firstArg.value)));
        } else {
          dynamicRead = true;
        }
      } else {
        dynamicRead = true;
      }
    });
    if (dynamicRead) {
      if (reads !== undefined) {
        const allReads: (Reads | undefined)[] = [
          { dir: reads!.dir, globs: [...reads!.globs] },
        ];
        for (const f of readableFiles(allReads)) readDeps.push(realOr(f));
      } else {
        uncertain = true;
      }
    }
  }
  const out: FileDeps = { imports, reads: readDeps, uncertain };
  cache.set(key, out.clone());
  return out;
}

// Transitive file dependencies of `entry`: itself, all transitively imported files, and any
// compile-time read files they reference.
export function transitiveDepsOf(
  entry: string,
  pkgDir: string,
  aliases: Ref<PathAlias[]>,
  reads: Ref<Reads | undefined>,
  cache: Mut<Map<string, FileDeps>>,
): { deps: Set<string>; uncertain: boolean } {
  let deps = new Set<string>();
  let visited = new Set<string>();
  let queue: string[] = [realOr(entry)];
  let uncertain = false;
  while (queue.length > 0) {
    const current = queue.pop()!;
    if (visited.has(current)) continue;
    visited.add(current);
    deps.add(current);
    const direct = directDepsOf(current, pkgDir, aliases, reads, cache);
    if (direct.uncertain) uncertain = true;
    for (const r of direct.reads) deps.add(r);
    for (const imp of direct.imports) {
      deps.add(imp);
      if (!visited.has(imp)) queue.push(imp);
    }
  }
  return { deps, uncertain };
}

function packageAliases(dir: string): PathAlias[] {
  try {
    const manifestPath = findManifest(dir);
    if (manifestPath === undefined) return [];
    const m = readManifest(
      readFileSync(manifestPath!, "utf8"),
      dirname(manifestPath!),
    );
    return m.paths !== undefined ? [...m.paths!] : [];
  } catch (_e) {
    return [];
  }
}

function countTestsIn(dir: string, file: string, docs: boolean): usize {
  try {
    const src = readFileSync(file, "utf8");
    return testsListedIn(src, relative(dir, file), docs).length;
  } catch (_e) {
    return 0;
  }
}

// Selects which files in `files` need to run for `fishc test --since <commit>`.
// When `checkCompiler` is true, also invalidates all tests if the compiler binary changed since
// the package's last cached test run.
/** @throws {Error} */
export function selectTestsSince(
  dir: string,
  files: Ref<string[]>,
  commit: string,
  docs: boolean,
  checkCompiler = true,
): SinceSelection {
  const pkgDir = realOr(dir);
  const changed = changedFilesSince(pkgDir, commit);
  const storedCompiler = checkCompiler ? readCompiler(pkgDir) : undefined;
  const currentCompiler = checkCompiler ? compilerDigest() : undefined;
  const allReason = globalInvalidationReason(
    changed.repoRoot,
    changed.relativeFiles,
    storedCompiler,
    currentCompiler,
  );
  if (allReason !== undefined) {
    return {
      selected: files.clone(),
      omitted: [],
      omittedTests: 0,
      allReason,
    };
  }
  const aliases = packageAliases(pkgDir);
  const reads = readsOf(join(pkgDir, MANIFEST));
  let depCache = new Map<string, FileDeps>();
  let selected: string[] = [];
  let omitted: string[] = [];
  let omittedTests: usize = 0;
  for (const f of files) {
    const info = transitiveDepsOf(f, pkgDir, aliases, reads, depCache);
    let affected = info.uncertain;
    if (!affected) {
      for (const dep of info.deps) {
        if (changed.files.has(dep)) {
          affected = true;
          break;
        }
      }
    }
    if (affected) {
      selected.push(f);
    } else {
      omitted.push(f);
      omittedTests += countTestsIn(pkgDir, f, docs);
    }
  }
  return { selected, omitted, omittedTests };
}
