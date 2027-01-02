// Native TypeScript npm package discovery, source hashing, and fish.lock persistence.
// Kept separate from the probe runner so module loading can consult fish.lock without
// creating a module cycle through the checker.
import { createHash, randomUUID } from "std:crypto";
import {
  existsSync,
  lstatSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { dirname, isAbsolute, join, relative, resolve } from "std:path";
import { NODE_MODULES } from "./noderesolve.fsh";
import { tomlTables, type Table, type TomlValue } from "./toml.fsh";
import { bestPattern } from "./typings.fsh";
import { LOCKFILE, vendoredNpmDir } from "./vendor.fsh";

// Compilation mode recorded per npm package in `fish.lock`.
export type NpmCompileMode = "native" | "js";

// Discovered TypeScript source entry point inside an installed npm package.
export type NpmTsEntry = {
  packageName: string;
  packageDir: string;
  version: string | undefined;
  subpath: string;
  sourceEntry: string;
  entryFile: string;
};

// Per-package native compilation decision stored in a `[[npm]]` entry of `fish.lock`.
export type NpmNativeRecord = {
  name: string;
  version: string | undefined;
  mode: NpmCompileMode;
  sourceEntry: string;
  sourceDigest: string;
};

// Result of checking `fish.lock` for a cached decision against the current source digest.
export type NpmNativeLookup =
  | { status: "valid"; record: NpmNativeRecord }
  | { status: "stale"; record: NpmNativeRecord }
  | { status: "missing" };

// Full parsed `[[npm]]` entry used when rewriting `fish.lock` so existing fields are preserved.
type NpmLockEntry = {
  name: string;
  version: string | undefined;
  source: string | undefined;
  checksum: string | undefined;
  mode: NpmCompileMode | undefined;
  sourceEntry: string | undefined;
  sourceDigest: string | undefined;
};

type ExportTarget =
  | string
  | null
  | ExportTarget[]
  | { [key: string]: ExportTarget };

type PackageManifest = {
  name?: string;
  version?: string;
  fish?: string;
  source?: string;
  types?: string;
  typings?: string;
  main?: string;
  module?: string;
  exports?: ExportTarget;
};

const TS_CONDITIONS = ["fish", "source", "import", "default", "types"];

function isFile(path: string): boolean {
  if (!existsSync(path)) return false;
  try {
    return statSync(path).isFile();
  } catch (_e) {
    return false;
  }
}

function isDirectory(path: string): boolean {
  if (!existsSync(path)) return false;
  try {
    return statSync(path).isDirectory();
  } catch (_e) {
    return false;
  }
}

function realOr(path: string): string {
  try {
    return realpathSync(path);
  } catch (_e) {
    return resolve(path);
  }
}

// True for TypeScript implementation source files (excluding `.d.ts` declaration files).
export function isTsSourceFile(path: string): boolean {
  if (
    path.endsWith(".d.ts") ||
    path.endsWith(".d.mts") ||
    path.endsWith(".d.cts")
  )
    return false;
  return (
    path.endsWith(".ts") || path.endsWith(".mts") || path.endsWith(".cts")
  );
}

// Splits a bare npm specifier into its package name and optional subpath, returning undefined
// for relative paths, built-ins, Fish/Rust/std specifiers, or invalid/traversal names.
export function splitNpmSpecifier(
  specifier: string,
): { name: string; sub: string } | undefined {
  if (
    specifier === "" ||
    specifier.includes("\0") ||
    specifier.includes("\\") ||
    specifier.startsWith(".") ||
    specifier.startsWith("/") ||
    specifier.startsWith("#") ||
    specifier.startsWith("std:") ||
    specifier.startsWith("node:") ||
    specifier.startsWith("bun:") ||
    specifier === "bun" ||
    specifier.startsWith("rust:") ||
    specifier.startsWith("fish:") ||
    specifier.startsWith("build:")
  )
    return undefined;
  const parts = specifier.split("/");
  const scoped = specifier.startsWith("@");
  if (scoped && parts.length < 2) return undefined;
  const name = parts.slice(0, scoped ? 2 : 1).join("/");
  if (
    name === "" ||
    name.length > 214 ||
    name.includes("..") ||
    !/^(?:@[a-z0-9][a-z0-9._-]*\/)?[a-z0-9][a-z0-9._-]*$/.test(name)
  )
    return undefined;
  if (!scoped && NODE_MODULES.has(name)) return undefined;
  const subParts = parts.slice(scoped ? 2 : 1);
  for (const seg of subParts) {
    if (seg === "" || seg === "." || seg === "..") return undefined;
  }
  const sub = subParts.join("/");
  return { name, sub };
}

// Locates an installed npm package directory for `pkgName`, starting from `fromDir`.
export function findNpmPackageRoot(
  fromDir: string,
  pkgName: string,
): string | undefined {
  const vendored = vendoredNpmDir(fromDir, pkgName);
  if (vendored !== undefined) {
    if ("error" in vendored) return undefined;
    return realOr(vendored.dir);
  }
  for (let d = resolve(fromDir); ; d = dirname(d)) {
    const root = join(d, "node_modules", pkgName);
    if (isDirectory(root)) return realOr(root);
    if (dirname(d) === d) break;
  }
  return undefined;
}

function readPackageManifest(pkgDir: string): PackageManifest {
  const manifestPath = join(pkgDir, "package.json");
  if (!isFile(manifestPath)) return {};
  try {
    const text = readFileSync(manifestPath, "utf8");
    if (!text.trimStart().startsWith("{")) return {};
    return JSON.parse<PackageManifest>(text);
  } catch (_e) {
    return {};
  }
}

// Resolves a relative candidate inside `pkgDir` only if it is a non-absolute path that stays
// within `pkgDir` (after resolving symlinks) and is a TypeScript source file (not `.d.ts`).
export function insideTsFile(pkgDir: string, rel: string): string | undefined {
  if (
    rel === "" ||
    rel.includes("\0") ||
    rel.includes("\\") ||
    isAbsolute(rel) ||
    rel.startsWith("/")
  )
    return undefined;
  const clean = rel.startsWith("./") ? rel.slice(2) : rel;
  const full = resolve(pkgDir, clean);
  const realRoot = realOr(pkgDir);
  if (!isFile(full)) return undefined;
  const realFile = realOr(full);
  const relBack = relative(realRoot, realFile);
  if (relBack === "" || relBack.startsWith("..") || relBack.startsWith("/"))
    return undefined;
  return isTsSourceFile(realFile) ? realFile : undefined;
}

function candidateTsFile(pkgDir: string, rel: string): string | undefined {
  const direct = insideTsFile(pkgDir, rel);
  if (direct !== undefined) return direct;
  if (!rel.endsWith(".ts") && !rel.endsWith(".mts") && !rel.endsWith(".cts")) {
    const withTs = insideTsFile(pkgDir, `${rel}.ts`);
    if (withTs !== undefined) return withTs;
    const withIndex = insideTsFile(pkgDir, join(rel, "index.ts"));
    if (withIndex !== undefined) return withIndex;
  }
  return undefined;
}

function exportsTsTarget(
  exports: Ref<ExportTarget>,
  key: string,
  pkgDir: string,
): string | undefined {
  if (
    exports === null ||
    typeof exports === "string" ||
    Array.isArray(exports) ||
    !Object.keys(exports).some((k) => k.startsWith("."))
  ) {
    return key === "."
      ? conditionedTs(exports, pkgDir, undefined)
      : undefined;
  }
  for (const [k, value] of Object.entries(exports))
    if (k === key) return conditionedTs(value, pkgDir, undefined);
  const best = bestPattern(Object.keys(exports), key);
  if (best === undefined) return undefined;
  for (const [k, value] of Object.entries(exports))
    if (k === best.pattern) return conditionedTs(value, pkgDir, best.match);
  return undefined;
}

function conditionedTs(
  t: Ref<ExportTarget>,
  pkgDir: string,
  match: string | undefined,
): string | undefined {
  if (t === null) return undefined;
  if (typeof t === "string") {
    const expanded = match === undefined ? t : t.replaceAll("*", match);
    return candidateTsFile(pkgDir, expanded);
  }
  if (Array.isArray(t)) {
    for (const item of t) {
      const hit = conditionedTs(item, pkgDir, match);
      if (hit !== undefined) return hit;
    }
    return undefined;
  }
  for (const cond of TS_CONDITIONS) {
    for (const [k, value] of Object.entries(t)) {
      if (k !== cond) continue;
      const hit = conditionedTs(value, pkgDir, match);
      if (hit !== undefined) return hit;
    }
  }
  return undefined;
}

// Discovers a TypeScript source entry point inside an installed npm package directory.
// Checks `package.json` `fish`, `source`, `exports`, `types`/`typings`, `main`/`module`,
// and conventional `src/index.ts` alongside `dist/`.
export function discoverNpmTsEntry(
  packageDir: string,
  sub = "",
  packageName?: string,
): NpmTsEntry | undefined {
  if (!isDirectory(packageDir)) return undefined;
  const realDir = realOr(packageDir);
  const manifest = readPackageManifest(realDir);
  const name = packageName ?? manifest.name ?? "";
  const version = manifest.version;
  let found: string | undefined = undefined;

  if (sub === "") {
    if (manifest.fish !== undefined)
      found = candidateTsFile(realDir, manifest.fish!);
    if (found === undefined && manifest.source !== undefined)
      found = candidateTsFile(realDir, manifest.source!);
    if (found === undefined && manifest.exports !== undefined)
      found = exportsTsTarget(manifest.exports!, ".", realDir);
    if (found === undefined && manifest.types !== undefined)
      found = insideTsFile(realDir, manifest.types!);
    if (found === undefined && manifest.typings !== undefined)
      found = insideTsFile(realDir, manifest.typings!);
    if (found === undefined && manifest.main !== undefined)
      found = insideTsFile(realDir, manifest.main!);
    if (found === undefined && manifest.module !== undefined)
      found = insideTsFile(realDir, manifest.module!);
    if (found === undefined) {
      const fallbacks = ["src/index.ts", "src/index.mts", "index.ts"];
      for (const rel of fallbacks) {
        found = insideTsFile(realDir, rel);
        if (found !== undefined) break;
      }
    }
  } else {
    if (manifest.exports !== undefined)
      found = exportsTsTarget(manifest.exports!, `./${sub}`, realDir);
    if (found === undefined) {
      const fallbacks = [
        `src/${sub}.ts`,
        `src/${sub}/index.ts`,
        `${sub}.ts`,
        `${sub}/index.ts`,
      ];
      for (const rel of fallbacks) {
        found = insideTsFile(realDir, rel);
        if (found !== undefined) break;
      }
    }
  }

  if (found === undefined) return undefined;
  const relEntry = relative(realDir, found!).replaceAll("\\", "/");
  return {
    packageName: name,
    packageDir: realDir,
    version,
    subpath: sub,
    sourceEntry: relEntry,
    entryFile: found!,
  };
}

// Discovers a TypeScript source entry point for a bare npm import specifier from `fromFile`.
export function discoverNpmTsForSpecifier(
  fromFile: string,
  specifier: string,
): NpmTsEntry | undefined {
  const split = splitNpmSpecifier(specifier);
  if (split === undefined) return undefined;
  const root = findNpmPackageRoot(dirname(fromFile), split.name);
  if (root === undefined) return undefined;
  return discoverNpmTsEntry(root, split.sub, split.name);
}

// Collects all TypeScript source files and `package.json` inside `rootDir` in sorted relative order.
function collectSourceFiles(
  rootDir: string,
  curDir: string,
  out: Mut<string[]>,
): void {
  let names: string[];
  try {
    names = readdirSync(curDir);
  } catch (_e) {
    return;
  }
  names.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  for (const name of names) {
    if (name === "node_modules" || name === ".git") continue;
    const full = join(curDir, name);
    let isDir: boolean;
    let isReg: boolean;
    try {
      const st = lstatSync(full);
      if (st.isSymbolicLink()) continue;
      isDir = st.isDirectory();
      isReg = st.isFile();
    } catch (_e) {
      continue;
    }
    if (isDir) {
      collectSourceFiles(rootDir, full, out);
    } else if (isReg) {
      const rel = relative(rootDir, full).replaceAll("\\", "/");
      if (rel === "package.json" || isTsSourceFile(rel)) out.push(rel);
    }
  }
}

// Computes a deterministic SHA-256 digest over `package.json` and all `.ts`/`.mts`/`.cts`
// implementation files in an npm package directory.
export function npmSourceDigest(packageDir: string): string {
  const realDir = realOr(packageDir);
  let files: string[] = [];
  collectSourceFiles(realDir, realDir, files);
  files.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  let hash = createHash("sha256");
  for (const rel of files) {
    hash.update(rel);
    hash.update("\0");
    try {
      hash.update(readFileSync(join(realDir, rel)));
    } catch (_e) {
      // Skip files that disappeared between listing and reading.
    }
    hash.update("\0");
  }
  return `sha256:${hash.digest("hex")}`;
}

function tableString(t: Ref<Table>, key: string): string | undefined {
  const found = t.keys.get(key);
  if (found === undefined) return undefined;
  const v: Ref<TomlValue> = found.value.value;
  return typeof v === "string" ? `${v}` : undefined;
}

function tableList(
  tables: Ref<Map<string, Table | Table[]>>,
  key: string,
): Table[] {
  const found = tables.get(key);
  if (found === undefined) return [];
  if (Array.isArray(found)) {
    let out: Table[] = [];
    for (const item of found) out.push(item.clone());
    return out;
  }
  return [found.clone()];
}

function extractNpmLockEntries(
  tables: Ref<Map<string, Table | Table[]>>,
): NpmLockEntry[] {
  let out: NpmLockEntry[] = [];
  for (const t of tableList(tables, "npm")) {
    const name = tableString(t, "name");
    if (name === undefined || name === "") continue;
    const rawMode = tableString(t, "mode");
    const mode: NpmCompileMode | undefined =
      rawMode === "native" ? "native" : rawMode === "js" ? "js" : undefined;
    out.push({
      name,
      version: tableString(t, "version"),
      source: tableString(t, "source"),
      checksum: tableString(t, "checksum"),
      mode,
      sourceEntry: tableString(t, "source_entry"),
      sourceDigest: tableString(t, "source_digest"),
    });
  }
  return out;
}

function parseNpmLockEntries(src: string): NpmLockEntry[] {
  try {
    const tables = tomlTables(src);
    return extractNpmLockEntries(tables);
  } catch (_e) {
    return [];
  }
}

/** @throws {Error} */
function parseNpmLockEntriesStrict(
  src: string,
  lockPath: string,
): NpmLockEntry[] {
  try {
    const tables = tomlTables(src);
    return extractNpmLockEntries(tables);
  } catch (e) {
    throw new Error(`can't parse ${lockPath}: ${e.message}`);
  }
}

// Reads all `[[npm]]` entries in `rootDir/fish.lock` that carry a recorded compilation mode.
// Existing `fish.lock` files without `mode`/`source_entry`/`source_digest` are cleanly ignored.
export function readNpmNativeLocks(rootDir: string): NpmNativeRecord[] {
  const lockPath = join(resolve(rootDir), LOCKFILE);
  if (!isFile(lockPath)) return [];
  let src: string;
  try {
    src = readFileSync(lockPath, "utf8");
  } catch (_e) {
    return [];
  }
  let out: NpmNativeRecord[] = [];
  for (const e of parseNpmLockEntries(src)) {
    if (
      e.mode !== undefined &&
      e.sourceEntry !== undefined &&
      e.sourceDigest !== undefined
    ) {
      out.push({
        name: e.name,
        version: e.version,
        mode: e.mode!,
        sourceEntry: e.sourceEntry!,
        sourceDigest: e.sourceDigest!,
      });
    }
  }
  return out;
}

// Looks up the recorded compilation mode for `pkgName` in `rootDir/fish.lock` and checks whether
// its recorded source digest still matches `currentDigest`.
export function lookupNpmNativeLock(
  rootDir: string,
  pkgName: string,
  currentDigest: string,
): NpmNativeLookup {
  const records = readNpmNativeLocks(rootDir);
  for (const rec of records) {
    if (rec.name !== pkgName) continue;
    if (rec.sourceDigest === currentDigest)
      return { status: "valid", record: rec.clone() };
    return { status: "stale", record: rec.clone() };
  }
  return { status: "missing" };
}

// Strips existing `[[npm]]` sections from `had` while preserving header comments, `version = 1`,
// `[[package]]`, `[[rust]]`, and `[[crate]]` sections verbatim.
function stripNpmSections(had: string): string {
  let kept: string[] = [];
  let skipping = false;
  for (const line of had.split("\n")) {
    const trimmed = line.trim();
    if (trimmed.startsWith("[[")) {
      skipping = trimmed === "[[npm]]";
    } else if (trimmed.startsWith("[")) {
      skipping = false;
    }
    if (!skipping) kept.push(line);
  }
  return kept.join("\n").trimEnd();
}

function formatNpmEntry(e: Ref<NpmLockEntry>): string {
  let lines: string[] = ["[[npm]]", `name = ${JSON.stringify(e.name)}`];
  if (e.version !== undefined && e.version! !== "")
    lines.push(`version = ${JSON.stringify(e.version!)}`);
  if (e.source !== undefined && e.source! !== "")
    lines.push(`source = ${JSON.stringify(e.source!)}`);
  if (e.checksum !== undefined && e.checksum! !== "")
    lines.push(`checksum = ${JSON.stringify(e.checksum!)}`);
  if (e.mode !== undefined)
    lines.push(`mode = ${JSON.stringify(e.mode!)}`);
  if (e.sourceEntry !== undefined && e.sourceEntry! !== "")
    lines.push(`source_entry = ${JSON.stringify(e.sourceEntry!)}`);
  if (e.sourceDigest !== undefined && e.sourceDigest! !== "")
    lines.push(`source_digest = ${JSON.stringify(e.sourceDigest!)}`);
  return lines.join("\n");
}

// Records or updates an `[[npm]]` native/js compilation decision in `rootDir/fish.lock`,
// preserving all existing `[[package]]`, `[[rust]]`, `[[crate]]`, and other `[[npm]]` entries.
// Throws instead of overwriting if an existing `fish.lock` cannot be parsed as valid TOML.
/** @throws {Error | IoError} */
export function writeNpmNativeLock(
  rootDir: string,
  record: Ref<NpmNativeRecord>,
): void {
  const lockPath = join(resolve(rootDir), LOCKFILE);
  const had = isFile(lockPath) ? readFileSync(lockPath, "utf8") : undefined;
  let entries: NpmLockEntry[] =
    had === undefined || had.trim() === ""
      ? []
      : parseNpmLockEntriesStrict(had, lockPath);
  let updated = false;
  for (let i: usize = 0; i < entries.length; i++) {
    if (entries[i]!.name !== record.name) continue;
    if (record.version !== undefined) entries[i]!.version = record.version!;
    entries[i]!.mode = record.mode;
    entries[i]!.sourceEntry = record.sourceEntry;
    entries[i]!.sourceDigest = record.sourceDigest;
    updated = true;
    break;
  }
  if (!updated) {
    entries.push({
      name: record.name,
      version: record.version,
      source: undefined,
      checksum: undefined,
      mode: record.mode,
      sourceEntry: record.sourceEntry,
      sourceDigest: record.sourceDigest,
    });
  }
  entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));

  const base =
    had === undefined || had.trim() === ""
      ? "# Written by fishc build; it records exactly which packages a build used.\nversion = 1"
      : stripNpmSections(had);
  let sections: string[] = [];
  for (const e of entries) sections.push(formatNpmEntry(e));
  const text = `${base}\n\n${sections.join("\n\n")}\n`;
  if (text === had) return;
  const tmp = `${lockPath}.${randomUUID()}.tmp`;
  writeFileSync(tmp, text);
  renameSync(tmp, lockPath);
}

// Determines the directory holding `fish.lock` for an entry file: the Fish package directory
// when present, else the nearest directory holding `fish.lock` or `package.json`, else the
// entry file's own directory.
export function npmLockRootFor(entryFile: string, fishDir?: string): string {
  if (fishDir !== undefined && fishDir !== "") return resolve(fishDir);
  const start = dirname(resolve(entryFile));
  for (let d = start; ; d = dirname(d)) {
    if (isFile(join(d, LOCKFILE))) return d;
    if (dirname(d) === d) break;
  }
  for (let d = start; ; d = dirname(d)) {
    if (isFile(join(d, "package.json"))) return d;
    if (dirname(d) === d) break;
  }
  return start;
}
