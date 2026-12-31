import { createHash, randomUUID } from "std:crypto";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { homedir } from "std:os";
import { dirname, isAbsolute, join, resolve, sep } from "std:path";
import { MANIFEST } from "./manifest.fsh";
import { validCrate } from "./rust.fsh";
import { cacheDir } from "./target.fsh";
import { tomlTables, type Table, type TomlValue } from "./toml.fsh";

// `fishc vendor`: copies every Fish, npm and Rust dependency listed in `fish.lock` into a local
// vendor directory, verifying each entry's SHA-256 checksum against the lockfile, and checks that
// an existing vendor directory matches `fish.lock` with `--check`.

export const LOCKFILE = "fish.lock";
export const VENDOR_DIR = "vendor";
export const VENDOR_MANIFEST = "vendor.toml";

export type VendorKind = "fish" | "npm" | "rust";

export type LockedDep = {
  kind: VendorKind;
  name: string;
  version?: string;
  source: string;
  checksum?: string;
  unsafe?: boolean;
};

export type VendoredEntry = {
  kind: VendorKind;
  name: string;
  version?: string;
  relPath: string;
  checksum: string;
};

export type VendorResult = {
  vendorDir: string;
  entries: VendoredEntry[];
};

export type VendorCheckResult = {
  ok: boolean;
  vendorDir: string;
  checked: usize;
  problems: string[];
};

export type VendoredNpmLookup =
  | { dir: string }
  | { error: string };

// A fetched package's files, by their paths inside it. A `local` package, one being worked on, is
// read without its hidden entries, its build output and its node_modules, and without the packages
// nested in it.
/** @throws {IoError} */
function filesUnder(dir: string, at: string, local = false): string[] {
  let out: string[] = [];
  for (const name of readdirSync(join(dir, at))) {
    const path = at !== "" ? `${at}/${name}` : name;
    // A link is hashed as where it points, so adding or changing one changes the sum.
    const isDir = lstatSync(join(dir, path)).isDirectory();
    if (
      local &&
      (name.startsWith(".") ||
        (isDir &&
          (name === "target" ||
            name === "node_modules" ||
            existsSync(join(dir, path, MANIFEST)))))
    )
      continue;
    if (isDir) out = out.concat(filesUnder(dir, path, local));
    else out.push(path);
  }
  return out;
}

// Where a symbolic link at `at` points, or undefined when it isn't one.
function linkTarget(at: string): string | undefined {
  try {
    return readlinkSync(at);
  } catch (_e) {
    return undefined;
  }
}

// The sha256 of every file of a fetched package, by sorted relative path: it is a copy nothing
// should change, so any change to anything a build could read from it changes the sum. A `local`
// package's is of its files as `filesUnder` reads them.
/** @throws {IoError} */
export function checksumOf(dir: string, local = false): string {
  let hash = createHash("sha256");
  let paths = filesUnder(dir, "", local);
  paths.sort();
  for (const path of paths) {
    const at = join(dir, path);
    const link = linkTarget(at);
    hash
      .update(path)
      .update("\0")
      .update(link === undefined ? readFileSync(at) : `-> ${link}`)
      .update("\0");
  }
  return hash.digest("hex");
}

// The first symbolic link under `dir`, as a path inside it.
/** @throws {IoError} */
export function firstSymlink(dir: string, at: string = ""): string | undefined {
  for (const name of readdirSync(join(dir, at))) {
    const path = at !== "" ? `${at}/${name}` : name;
    const info = lstatSync(join(dir, path));
    if (info.isSymbolicLink()) return path;
    const inner = info.isDirectory() ? firstSymlink(dir, path) : undefined;
    if (inner !== undefined) return inner;
  }
  return undefined;
}

// Whether `s` is a safe single path segment with no traversal or separator characters.
export function isSafeSegment(s: string): boolean {
  return (
    s !== "" &&
    s !== "." &&
    s !== ".." &&
    !s.includes("/") &&
    !s.includes("\\") &&
    !s.includes("..") &&
    !s.includes("\0")
  );
}

// Whether `name` is a safe unscoped (`pkg`) or scoped (`@scope/pkg`) npm package name.
export function isSafeNpmName(name: string): boolean {
  if (
    name === "" ||
    name.includes("\\") ||
    name.includes("..") ||
    name.includes("\0") ||
    name.startsWith("/") ||
    name.endsWith("/")
  )
    return false;
  if (name.startsWith("@")) {
    const parts = name.split("/");
    if (parts.length !== 2) return false;
    const scope = parts[0]!.slice(1);
    const pkg = parts[1]!;
    return (
      isSafeSegment(scope) &&
      !scope.startsWith(".") &&
      isSafeSegment(pkg) &&
      !pkg.startsWith(".")
    );
  }
  return isSafeSegment(name) && !name.startsWith(".");
}

// Strips an optional `sha256:` prefix and verifies that the digest is 64 lowercase hex digits.
/** @throws {Error} */
export function normalizeChecksum(raw: string, label: string): string {
  const hex = raw.startsWith("sha256:") ? raw.slice(7) : raw;
  if (!/^[0-9a-f]{64}$/.test(hex))
    throw new Error(
      `invalid checksum '${raw}' for ${label}: expected 'sha256:<64 hex digits>'`,
    );
  return hex;
}

// Whether `commit` is a safe hexadecimal git commit hash (7 to 64 hex digits, no path traversal).
export function isValidGitCommit(commit: string): boolean {
  return isSafeSegment(commit) && /^[0-9a-f]{7,64}$/i.test(commit);
}

// Validates a locked dependency's name, version and checksum against path traversal and malformed values.
/** @throws {Error} */
export function validateLockedDep(dep: Ref<LockedDep>): void {
  if (dep.kind === "npm") {
    if (!isSafeNpmName(dep.name))
      throw new Error(
        `unsafe npm package name '${dep.name}' in ${LOCKFILE}: path traversal or invalid segment`,
      );
  } else if (dep.kind === "rust") {
    if (
      !isSafeSegment(dep.name) ||
      dep.name.startsWith(".") ||
      !validCrate(dep.name)
    )
      throw new Error(
        `unsafe Rust crate name '${dep.name}' in ${LOCKFILE}: path traversal or invalid crate name`,
      );
  } else {
    if (!isSafeSegment(dep.name) || dep.name.startsWith("."))
      throw new Error(
        `unsafe Fish package name '${dep.name}' in ${LOCKFILE}: path traversal or invalid segment`,
      );
    if (dep.source.startsWith("git+")) {
      const rest = dep.source.slice(4);
      const hashAt = rest.lastIndexOf("#");
      if (hashAt < 0)
        throw new Error(
          `Fish git dependency '${dep.name}' in ${LOCKFILE} has invalid source '${dep.source}'`,
        );
      const commit = rest.slice(hashAt + 1);
      if (!isValidGitCommit(commit))
        throw new Error(
          `unsafe git commit '${commit}' for Fish dependency '${dep.name}' in ${LOCKFILE}`,
        );
    }
  }
  if (dep.version !== undefined) {
    if (!isSafeSegment(dep.version!) || dep.version!.startsWith("."))
      throw new Error(
        `unsafe version '${dep.version!}' for ${dep.kind} dependency '${dep.name}' in ${LOCKFILE}`,
      );
  }
  if (dep.checksum !== undefined)
    normalizeChecksum(dep.checksum!, `${dep.kind} dependency '${dep.name}'`);
}

// Deterministic path of a vendored dependency relative to the vendor directory.
/** @throws {Error} */
export function vendorRelPath(dep: Ref<LockedDep>): string {
  validateLockedDep(dep);
  if (dep.kind === "npm") return `npm/${dep.name}`;
  if (dep.kind === "rust")
    return dep.version !== undefined
      ? `rust/${dep.name}-${dep.version!}`
      : `rust/${dep.name}`;
  return dep.version !== undefined
    ? `fish/${dep.name}-${dep.version!}`
    : `fish/${dep.name}`;
}

// Ensures `targetPath` resolves strictly inside `baseDir`.
/** @throws {Error} */
function ensureInside(baseDir: string, targetPath: string, label: string): void {
  const base = resolve(baseDir);
  const target = resolve(targetPath);
  const prefix = base.endsWith(sep) ? base : `${base}${sep}`;
  if (!target.startsWith(prefix))
    throw new Error(
      `path traversal rejected for ${label}: '${targetPath}' escapes '${baseDir}'`,
    );
}

// Whether `path` exists as a symbolic link (detects dangling symlinks too).
function isSymlinkPath(path: string): boolean {
  try {
    return lstatSync(path).isSymbolicLink();
  } catch (_e) {
    return false;
  }
}

// Checks that `vendorDir` and every path segment of `rel` under it are free of symbolic links,
// and when `dst` exists that its real path stays strictly inside `realpathSync(vendorDir)`.
// When `includeFinal` is false, only `vendorDir` and intermediate directories are checked for
// symlinks (used before replacing a symlink at `dst` itself with a real copy).
/** @throws {Error | IoError} */
function ensureSafeVendorPath(
  vendorDir: string,
  rel: string,
  label: string,
  includeFinal = true,
): void {
  const dst = join(vendorDir, rel);
  ensureInside(vendorDir, dst, label);
  if (isSymlinkPath(vendorDir))
    throw new Error(
      `vendor directory '${vendorDir}' is a symbolic link; symlinks are not allowed`,
    );
  const parts = rel.split("/");
  const limit = includeFinal ? parts.length : (parts.length - 1) as usize;
  let cur = vendorDir;
  let curRel = "";
  for (let i: usize = 0; i < limit; i++) {
    const seg = parts[i]!;
    cur = join(cur, seg);
    curRel = curRel !== "" ? `${curRel}/${seg}` : seg;
    if (isSymlinkPath(cur))
      throw new Error(
        `symbolic link not allowed at '${curRel}' for ${label}`,
      );
  }
  if (includeFinal && existsSync(dst) && existsSync(vendorDir)) {
    const realBase = realpathSync(vendorDir);
    const realTarget = realpathSync(dst);
    const prefix = realBase.endsWith(sep) ? realBase : `${realBase}${sep}`;
    if (!realTarget.startsWith(prefix))
      throw new Error(
        `path traversal rejected for ${label}: '${dst}' resolves outside '${vendorDir}'`,
      );
  }
}

// Default vendor directory for a project root.
export function defaultVendorDir(rootDir: string): string {
  return join(resolve(rootDir), VENDOR_DIR);
}

// Whether `dir` is a Fish vendor directory created by `fishc vendor`.
export function isVendorDir(dir: string): boolean {
  return existsSync(join(dir, VENDOR_MANIFEST));
}

// Active vendor directory for `rootDir`, if one exists (`FISH_VENDOR_DIR` overrides `vendor/`).
export function activeVendorDir(rootDir: string): string | undefined {
  const envDir = process.env.FISH_VENDOR_DIR;
  if (envDir !== undefined && envDir !== "") {
    if (envDir.includes("\0")) return undefined;
    const candidate = isAbsolute(envDir) ? envDir : resolve(rootDir, envDir);
    return isVendorDir(candidate) ? candidate : undefined;
  }
  const fallback = defaultVendorDir(rootDir);
  return isVendorDir(fallback) ? fallback : undefined;
}

function tableString(t: Ref<Table>, key: string): string | undefined {
  const found = t.keys.get(key);
  if (found === undefined) return undefined;
  const v: Ref<TomlValue> = found.value.value;
  return typeof v === "string" ? `${v}` : undefined;
}

function tableBool(t: Ref<Table>, key: string): boolean {
  const found = t.keys.get(key);
  return found !== undefined && found.value.value === true;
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

function kindOrder(k: VendorKind): i64 {
  return k === "fish" ? 0 : k === "npm" ? 1 : 2;
}

// Reads every Fish, npm and Rust dependency recorded in `fish.lock` under `rootDir`.
/** @throws {Error | IoError} */
export function readLockedDeps(rootDir: string): LockedDep[] {
  const lockPath = join(resolve(rootDir), LOCKFILE);
  if (!existsSync(lockPath))
    throw new Error(
      `there is no ${LOCKFILE} in '${resolve(rootDir)}'; build the package once to write it`,
    );
  const src = readFileSync(lockPath, "utf8");
  let tables: Map<string, Table | Table[]> = new Map();
  try {
    tables = tomlTables(src);
  } catch (e) {
    throw new Error(`can't parse ${lockPath}: ${(e as { message: string }).message}`);
  }
  const top = tables.get("");
  const verEntry =
    top !== undefined && !Array.isArray(top)
      ? top.keys.get("version")
      : undefined;
  if (
    verEntry === undefined ||
    typeof verEntry.value.value !== "number" ||
    verEntry.value.value !== 1
  ) {
    throw new Error(
      `${LOCKFILE} in '${resolve(rootDir)}' is not version 1; unsupported lockfile format`,
    );
  }

  let deps: LockedDep[] = [];

  for (const t of tableList(tables, "package")) {
    const name = tableString(t, "name");
    const source = tableString(t, "source");
    if (name === undefined || source === undefined)
      throw new Error(`invalid [[package]] entry in ${LOCKFILE}: missing 'name' or 'source'`);
    const version = tableString(t, "version");
    const checksum = tableString(t, "checksum");
    const isUnsafe = tableBool(t, "unsafe");
    let kind: VendorKind = "fish";
    if (source.startsWith("npm+")) kind = "npm";
    else if (source.startsWith("cargo+") || source.startsWith("crates+"))
      kind = "rust";
    let dep: LockedDep = { kind, name, source };
    if (version !== undefined) dep.version = version;
    if (checksum !== undefined) dep.checksum = checksum;
    if (isUnsafe) dep.unsafe = true;
    validateLockedDep(dep);
    deps.push(dep);
  }

  for (const t of tableList(tables, "npm")) {
    const name = tableString(t, "name");
    if (name === undefined)
      throw new Error(`invalid [[npm]] entry in ${LOCKFILE}: missing 'name'`);
    const version = tableString(t, "version");
    const source = tableString(t, "source") ?? "npm+";
    const checksum = tableString(t, "checksum");
    let dep: LockedDep = { kind: "npm", name, source };
    if (version !== undefined) dep.version = version;
    if (checksum !== undefined) dep.checksum = checksum;
    validateLockedDep(dep);
    deps.push(dep);
  }

  for (const key of ["rust", "crate"]) {
    for (const t of tableList(tables, key)) {
      const name = tableString(t, "name");
      if (name === undefined)
        throw new Error(`invalid [[${key}]] entry in ${LOCKFILE}: missing 'name'`);
      const version = tableString(t, "version");
      const source = tableString(t, "source") ?? "crates+";
      const checksum = tableString(t, "checksum");
      let dep: LockedDep = { kind: "rust", name, source };
      if (version !== undefined) dep.version = version;
      if (checksum !== undefined) dep.checksum = checksum;
      validateLockedDep(dep);
      deps.push(dep);
    }
  }

  deps.sort((a, b) => {
    const ak = kindOrder(a.kind);
    const bk = kindOrder(b.kind);
    if (ak !== bk) return ak < bk ? -1 : 1;
    if (a.name !== b.name) return a.name < b.name ? -1 : 1;
    const av = a.version ?? "";
    const bv = b.version ?? "";
    return av < bv ? -1 : av > bv ? 1 : 0;
  });

  // Reject duplicate vendor destinations.
  let seen = new Set<string>();
  for (const dep of deps) {
    const rel = vendorRelPath(dep);
    if (seen.has(rel))
      throw new Error(
        `duplicate ${dep.kind} dependency '${dep.name}' in ${LOCKFILE}`,
      );
    seen.add(rel);
  }

  return deps;
}

// Locates a cached Fish registry package directory matching `url`, `name`, `version`, and `checksum`.
/** @throws {IoError} */
function findCachedFishRegistry(
  url: string,
  name: string,
  version: string,
  expectedHex: string,
): string | undefined {
  const parent = join(
    cacheDir(),
    "registry",
    createHash("sha256").update(url).digest("hex").slice(0, 12),
    name,
    version,
  );
  if (!existsSync(parent)) return undefined;
  for (const e of readdirSync(parent)) {
    if (!/^[0-9a-f]{64}$/.test(e)) continue;
    const dir = join(parent, e);
    if (!existsSync(dir) || !lstatSync(dir).isDirectory()) continue;
    if (checksumOf(dir) === expectedHex) return realpathSync(dir);
  }
  // If a directory exists with a mismatched checksum, return it so the caller reports mismatch.
  for (const e of readdirSync(parent)) {
    if (!/^[0-9a-f]{64}$/.test(e)) continue;
    const dir = join(parent, e);
    if (existsSync(dir) && lstatSync(dir).isDirectory())
      return realpathSync(dir);
  }
  return undefined;
}

// Locates a cached Fish git package directory matching `url` and `commit`.
/** @throws {IoError} */
function findCachedFishGit(url: string, commit: string): string | undefined {
  if (!isValidGitCommit(commit)) return undefined;
  const slug = `${url
    .replace(/^[a-z+]+:\/\//, "")
    .replace(/[^A-Za-z0-9._-]+/g, "-")
    .slice(-60)}-${createHash("sha256").update(url).digest("hex").slice(0, 12)}`;
  const repo = join(cacheDir(), "git", slug);
  if (!existsSync(repo)) return undefined;
  const exact = join(repo, commit);
  if (!isSymlinkPath(exact) && existsSync(exact) && lstatSync(exact).isDirectory())
    return realpathSync(exact);
  for (const entry of readdirSync(repo)) {
    if (!entry.endsWith(".commit")) continue;
    const marker = join(repo, entry);
    if (!lstatSync(marker).isFile()) continue;
    const recorded = readFileSync(marker, "utf8").trim();
    if (recorded === commit) {
      const dir = join(repo, entry.slice(0, (entry.length - 7) as i64));
      if (existsSync(dir) && lstatSync(dir).isDirectory())
        return realpathSync(dir);
    }
  }
  return undefined;
}

// Locates an npm package directory from node_modules or local npm cache.
/** @throws {IoError} */
function findNpmSource(
  rootDir: string,
  name: string,
  version: string | undefined,
): string | undefined {
  const inNodeModules = join(rootDir, "node_modules", name);
  if (existsSync(inNodeModules) && statSync(inNodeModules).isDirectory())
    return realpathSync(inNodeModules);

  let cacheRoots: string[] = [];
  const envCache = process.env.FISH_NPM_CACHE_DIR;
  if (envCache !== undefined && envCache !== "") cacheRoots.push(envCache);
  cacheRoots.push(join(cacheDir(), "npm"));

  for (const base of cacheRoots) {
    if (version !== undefined) {
      const byVer = join(base, name, version);
      if (existsSync(byVer) && statSync(byVer).isDirectory())
        return realpathSync(byVer);
      const byAt = join(base, `${name}@${version}`);
      if (existsSync(byAt) && statSync(byAt).isDirectory())
        return realpathSync(byAt);
    }
    const plain = join(base, name);
    if (existsSync(plain) && statSync(plain).isDirectory())
      return realpathSync(plain);
  }
  return undefined;
}

// Locates a Rust crate directory from path, CARGO_HOME registry cache, or Fish cache.
/** @throws {IoError} */
function findRustSource(
  rootDir: string,
  name: string,
  version: string | undefined,
  source: string,
): string | undefined {
  if (source.startsWith("path+")) {
    const rel = source.slice(5);
    const dir = resolve(rootDir, rel);
    if (existsSync(dir) && statSync(dir).isDirectory())
      return realpathSync(dir);
    return undefined;
  }
  if (version !== undefined) {
    const cargoHome = process.env.CARGO_HOME ?? join(homedir(), ".cargo");
    const registrySrc = join(cargoHome, "registry", "src");
    if (existsSync(registrySrc) && statSync(registrySrc).isDirectory()) {
      for (const idx of readdirSync(registrySrc)) {
        const candidate = join(registrySrc, idx, `${name}-${version}`);
        if (existsSync(candidate) && statSync(candidate).isDirectory())
          return realpathSync(candidate);
      }
    }
    const fishCrates = join(cacheDir(), "rust-crates", `${name}-${version}`);
    if (existsSync(fishCrates) && statSync(fishCrates).isDirectory())
      return realpathSync(fishCrates);
    const fishCargo = join(cacheDir(), "cargo", `${name}-${version}`);
    if (existsSync(fishCargo) && statSync(fishCargo).isDirectory())
      return realpathSync(fishCargo);
  }
  return undefined;
}

/** @throws {IoError} */
function existingVendoredDir(path: string): string | undefined {
  if (isSymlinkPath(path)) return undefined;
  if (existsSync(path) && lstatSync(path).isDirectory())
    return realpathSync(path);
  return undefined;
}

// Finds the local source directory for a locked dependency, falling back to an already-vendored copy.
/** @throws {Error | IoError} */
function locateSource(
  rootDir: string,
  vendorDir: string,
  dep: Ref<LockedDep>,
): string | undefined {
  const rel = vendorRelPath(dep);
  const existingVendor = join(vendorDir, rel);

  if (dep.kind === "fish") {
    if (dep.source.startsWith("registry+")) {
      const url = dep.source.slice(9);
      const version = dep.version;
      const checksum = dep.checksum;
      if (version === undefined || checksum === undefined)
        throw new Error(
          `Fish registry dependency '${dep.name}' in ${LOCKFILE} is missing 'version' or 'checksum'`,
        );
      const hex = normalizeChecksum(checksum, `fish dependency '${dep.name}'`);
      const cached = findCachedFishRegistry(url, dep.name, version, hex);
      if (cached !== undefined) return cached;
      return existingVendoredDir(existingVendor);
    }
    if (dep.source.startsWith("git+")) {
      const rest = dep.source.slice(4);
      const hashAt = rest.lastIndexOf("#");
      if (hashAt < 0)
        throw new Error(
          `Fish git dependency '${dep.name}' in ${LOCKFILE} has invalid source '${dep.source}'`,
        );
      const url = rest.slice(0, hashAt);
      const commit = rest.slice(hashAt + 1);
      if (!isValidGitCommit(commit))
        throw new Error(
          `unsafe git commit '${commit}' for Fish dependency '${dep.name}' in ${LOCKFILE}`,
        );
      const cached = findCachedFishGit(url, commit);
      if (cached !== undefined) return cached;
      return existingVendoredDir(existingVendor);
    }
    if (dep.source.startsWith("path+")) {
      const dir = resolve(rootDir, dep.source.slice(5));
      if (existsSync(dir) && statSync(dir).isDirectory())
        return realpathSync(dir);
      return existingVendoredDir(existingVendor);
    }
    throw new Error(
      `unsupported source '${dep.source}' for Fish dependency '${dep.name}' in ${LOCKFILE}`,
    );
  }

  if (dep.kind === "npm") {
    const found = findNpmSource(rootDir, dep.name, dep.version);
    if (found !== undefined) return found;
    return existingVendoredDir(existingVendor);
  }

  const found = findRustSource(rootDir, dep.name, dep.version, dep.source);
  if (found !== undefined) return found;
  return existingVendoredDir(existingVendor);
}

// Recursively copies regular files from `srcDir` into `dstDir`, refusing any symbolic links.
/** @throws {Error | IoError} */
function copyTreeNoSymlinks(srcDir: string, dstDir: string, label: string): void {
  const link = firstSymlink(srcDir);
  if (link !== undefined)
    throw new Error(
      `${label} contains a symbolic link at '${link}'; symlinks are not allowed in vendored dependencies`,
    );
  mkdirSync(dstDir, { recursive: true });
  let stack: string[] = [""];
  while (stack.length > 0) {
    const rel = stack.pop()!;
    const from = rel !== "" ? join(srcDir, rel) : srcDir;
    const to = rel !== "" ? join(dstDir, rel) : dstDir;
    mkdirSync(to, { recursive: true });
    for (const name of readdirSync(from)) {
      const nextRel = rel !== "" ? `${rel}/${name}` : name;
      const srcAt = join(srcDir, nextRel);
      const dstAt = join(dstDir, nextRel);
      const info = lstatSync(srcAt);
      if (info.isSymbolicLink())
        throw new Error(
          `${label} contains a symbolic link at '${nextRel}'; symlinks are not allowed in vendored dependencies`,
        );
      if (info.isDirectory()) {
        stack.push(nextRel);
      } else if (info.isFile()) {
        writeFileSync(dstAt, readFileSync(srcAt));
      }
    }
  }
}

// Prunes stale vendored entries under `vendorDir` that are not in `expected`.
/** @throws {IoError} */
function pruneStale(vendorDir: string, expected: Ref<Set<string>>): void {
  for (const kind of ["fish", "rust"]) {
    const base = join(vendorDir, kind);
    if (!existsSync(base) || !lstatSync(base).isDirectory()) continue;
    for (const entry of readdirSync(base)) {
      const rel = `${kind}/${entry}`;
      if (!expected.has(rel))
        rmSync(join(base, entry), { recursive: true, force: true });
    }
  }
  const npmBase = join(vendorDir, "npm");
  if (existsSync(npmBase) && lstatSync(npmBase).isDirectory()) {
    for (const entry of readdirSync(npmBase)) {
      const full = join(npmBase, entry);
      if (entry.startsWith("@") && lstatSync(full).isDirectory()) {
        for (const sub of readdirSync(full)) {
          const rel = `npm/${entry}/${sub}`;
          if (!expected.has(rel))
            rmSync(join(full, sub), { recursive: true, force: true });
        }
        if (readdirSync(full).length === 0)
          rmSync(full, { recursive: true, force: true });
      } else {
        const rel = `npm/${entry}`;
        if (!expected.has(rel))
          rmSync(full, { recursive: true, force: true });
      }
    }
  }
}

// Formats `vendor.toml` deterministically.
function formatVendorManifest(entries: Ref<VendoredEntry[]>): string {
  let lines: string[] = [
    "# Written by fishc vendor; records the vendored dependencies and their checksums.",
    "version = 1",
  ];
  for (const e of entries) {
    const ver =
      e.version !== undefined ? `\nversion = ${JSON.stringify(e.version!)}` : "";
    lines.push(
      `\n[[vendored]]\nkind = ${JSON.stringify(e.kind)}\nname = ${JSON.stringify(e.name)}${ver}\npath = ${JSON.stringify(e.relPath)}\nchecksum = ${JSON.stringify(`sha256:${e.checksum}`)}`,
    );
  }
  return `${lines.join("\n")}\n`;
}

// Copies every Fish, npm and Rust dependency listed in `fish.lock` into `vendorDir`, verifying
// every entry against its lockfile checksum and pruning stale entries.
/** @throws {Error | IoError} */
export function vendorDependencies(
  rootDir: string,
  vendorDir?: string,
): VendorResult {
  const absRoot = resolve(rootDir);
  if (vendorDir !== undefined && vendorDir!.includes("\0"))
    throw new Error("vendor directory path must not contain NUL bytes");
  const absVendor =
    vendorDir !== undefined ? resolve(vendorDir!) : defaultVendorDir(absRoot);
  const deps = readLockedDeps(absRoot);

  mkdirSync(absVendor, { recursive: true });
  if (isSymlinkPath(absVendor))
    throw new Error(
      `vendor directory '${absVendor}' is a symbolic link; symlinks are not allowed`,
    );
  let entries: VendoredEntry[] = [];
  let expectedPaths = new Set<string>();

  for (const dep of deps) {
    const rel = vendorRelPath(dep);
    const dst = join(absVendor, rel);
    const label = `${dep.kind} dependency '${dep.name}'`;
    ensureSafeVendorPath(absVendor, rel, label, false);
    expectedPaths.add(rel);

    const requiresChecksum = !dep.source.startsWith("path+");
    if (requiresChecksum && dep.checksum === undefined)
      throw new Error(
        `${dep.kind} dependency '${dep.name}' in ${LOCKFILE} has no checksum; cannot vendor unverified dependency`,
      );
    const expectedHex =
      dep.checksum !== undefined
        ? normalizeChecksum(dep.checksum!, label)
        : undefined;

    const src = locateSource(absRoot, absVendor, dep);
    if (src === undefined)
      throw new Error(
        `can't find ${dep.kind} dependency '${dep.name}'${dep.version !== undefined ? ` ${dep.version!}` : ""} in local cache; fetch or install it first`,
      );

    const link = firstSymlink(src);
    if (link !== undefined)
      throw new Error(
        `${dep.kind} dependency '${dep.name}' contains a symbolic link at '${link}'; symlinks are not allowed in vendored dependencies`,
      );

    const srcSum = checksumOf(src);
    if (expectedHex !== undefined && srcSum !== expectedHex!)
      throw new Error(
        `checksum mismatch for ${dep.kind} dependency '${dep.name}': ${LOCKFILE} expects sha256:${expectedHex!}, but source at '${src}' has sha256:${srcSum}`,
      );

    const alreadySame =
      !isSymlinkPath(dst) &&
      existsSync(dst) &&
      realpathSync(dst) === realpathSync(src);
    if (!alreadySame) {
      rmSync(dst, { recursive: true, force: true });
      copyTreeNoSymlinks(src, dst, label);
    }
    ensureSafeVendorPath(absVendor, rel, label, true);

    const dstSum = checksumOf(dst);
    if (expectedHex !== undefined && dstSum !== expectedHex!) {
      rmSync(dst, { recursive: true, force: true });
      throw new Error(
        `checksum mismatch after copying ${dep.kind} dependency '${dep.name}': expected sha256:${expectedHex!}, got sha256:${dstSum}`,
      );
    }

    let entry: VendoredEntry = {
      kind: dep.kind,
      name: dep.name,
      relPath: rel,
      checksum: dstSum,
    };
    if (dep.version !== undefined) entry.version = dep.version!;
    entries.push(entry);
  }

  pruneStale(absVendor, expectedPaths);

  const manifestPath = join(absVendor, VENDOR_MANIFEST);
  const tmp = `${manifestPath}.${randomUUID()}.tmp`;
  writeFileSync(tmp, formatVendorManifest(entries));
  renameSync(tmp, manifestPath);

  return { vendorDir: absVendor, entries };
}

// Verifies that `vendorDir` matches `fish.lock` completely without modifying any files: every
// locked dependency is present, free of symlinks, and matches its lockfile checksum, and no
// extra/stale packages exist in `vendorDir`.
/** @throws {Error | IoError} */
export function checkVendored(
  rootDir: string,
  vendorDir?: string,
): VendorCheckResult {
  const absRoot = resolve(rootDir);
  if (vendorDir !== undefined && vendorDir!.includes("\0"))
    throw new Error("vendor directory path must not contain NUL bytes");
  const absVendor =
    vendorDir !== undefined ? resolve(vendorDir!) : defaultVendorDir(absRoot);
  const deps = readLockedDeps(absRoot);

  let problems: string[] = [];
  if (isSymlinkPath(absVendor)) {
    problems.push(
      `vendor directory '${absVendor}' is a symbolic link; symlinks are not allowed`,
    );
    return { ok: false, vendorDir: absVendor, checked: 0, problems };
  }
  if (!existsSync(absVendor) || !statSync(absVendor).isDirectory()) {
    if (deps.length === 0)
      return { ok: true, vendorDir: absVendor, checked: 0, problems: [] };
    problems.push(
      `vendor directory '${absVendor}' does not exist; run 'fishc vendor'`,
    );
    return { ok: false, vendorDir: absVendor, checked: 0, problems };
  }

  let expectedPaths = new Set<string>();
  let checked: usize = 0;

  for (const dep of deps) {
    const rel = vendorRelPath(dep);
    const dst = join(absVendor, rel);
    const label = `${dep.kind} dependency '${dep.name}'`;
    expectedPaths.add(rel);

    try {
      ensureSafeVendorPath(absVendor, rel, label, true);
    } catch (e) {
      problems.push((e as { message: string }).message);
      continue;
    }

    if (!existsSync(dst) || !lstatSync(dst).isDirectory()) {
      problems.push(
        `missing vendored ${dep.kind} dependency '${dep.name}' (expected at '${rel}')`,
      );
      continue;
    }

    const link = firstSymlink(dst);
    if (link !== undefined) {
      problems.push(
        `vendored ${dep.kind} dependency '${dep.name}' contains a symbolic link at '${link}'`,
      );
      continue;
    }

    const requiresChecksum = !dep.source.startsWith("path+");
    if (requiresChecksum && dep.checksum === undefined) {
      problems.push(
        `${dep.kind} dependency '${dep.name}' in ${LOCKFILE} is missing a checksum`,
      );
      continue;
    }

    if (dep.checksum !== undefined) {
      const expectedHex = normalizeChecksum(
        dep.checksum!,
        `${dep.kind} dependency '${dep.name}'`,
      );
      const actualHex = checksumOf(dst);
      if (actualHex !== expectedHex) {
        problems.push(
          `checksum mismatch for vendored ${dep.kind} dependency '${dep.name}': ${LOCKFILE} expects sha256:${expectedHex}, got sha256:${actualHex}`,
        );
        continue;
      }
    }
    checked++;
  }

  // Detect extra/stale packages or symlinks in vendor subtrees on disk.
  for (const kind of ["fish", "rust"]) {
    const base = join(absVendor, kind);
    if (isSymlinkPath(base)) {
      problems.push(
        `symbolic link not allowed at '${kind}' inside vendor directory`,
      );
      continue;
    }
    if (!existsSync(base) || !lstatSync(base).isDirectory()) continue;
    let names = readdirSync(base);
    names.sort();
    for (const entry of names) {
      const rel = `${kind}/${entry}`;
      if (!expectedPaths.has(rel))
        problems.push(
          `extra vendored ${kind} dependency '${entry}' at '${rel}' is not in ${LOCKFILE}`,
        );
    }
  }
  const npmBase = join(absVendor, "npm");
  if (isSymlinkPath(npmBase)) {
    problems.push(
      `symbolic link not allowed at 'npm' inside vendor directory`,
    );
  } else if (existsSync(npmBase) && lstatSync(npmBase).isDirectory()) {
    let names = readdirSync(npmBase);
    names.sort();
    for (const entry of names) {
      const full = join(npmBase, entry);
      if (isSymlinkPath(full)) {
        problems.push(
          `symbolic link not allowed at 'npm/${entry}' inside vendor directory`,
        );
        continue;
      }
      if (entry.startsWith("@") && lstatSync(full).isDirectory()) {
        let subs = readdirSync(full);
        subs.sort();
        if (subs.length === 0) {
          problems.push(
            `extra empty scope directory 'npm/${entry}' is not in ${LOCKFILE}`,
          );
          continue;
        }
        for (const sub of subs) {
          const rel = `npm/${entry}/${sub}`;
          if (!expectedPaths.has(rel))
            problems.push(
              `extra vendored npm dependency '${entry}/${sub}' at '${rel}' is not in ${LOCKFILE}`,
            );
        }
      } else {
        const rel = `npm/${entry}`;
        if (!expectedPaths.has(rel))
          problems.push(
            `extra vendored npm dependency '${entry}' at '${rel}' is not in ${LOCKFILE}`,
          );
      }
    }
  }

  return { ok: problems.length === 0, vendorDir: absVendor, checked, problems };
}

// Verifies and returns the real path of a vendored Fish package.
/** @throws {Error | IoError} */
export function vendoredFishDir(
  vendorDir: string,
  name: string,
  version: string | undefined,
  expectedChecksum: string,
): string {
  const dep: LockedDep =
    version !== undefined
      ? { kind: "fish", name, version, source: "", checksum: expectedChecksum }
      : { kind: "fish", name, source: "", checksum: expectedChecksum };
  const rel = vendorRelPath(dep);
  const dst = join(vendorDir, rel);
  ensureSafeVendorPath(vendorDir, rel, `fish dependency '${name}'`, true);
  if (!existsSync(dst) || !lstatSync(dst).isDirectory())
    throw new Error(
      `vendored Fish dependency '${name}'${version !== undefined ? ` ${version!}` : ""} is missing from '${vendorDir}'; run 'fishc vendor'`,
    );
  const link = firstSymlink(dst);
  if (link !== undefined)
    throw new Error(
      `vendored Fish dependency '${name}' contains a symbolic link at '${link}'`,
    );
  const expectedHex = normalizeChecksum(
    expectedChecksum,
    `fish dependency '${name}'`,
  );
  const actualHex = checksumOf(dst);
  if (actualHex !== expectedHex)
    throw new Error(
      `checksum mismatch for vendored Fish dependency '${name}': ${LOCKFILE} expects sha256:${expectedHex}, got sha256:${actualHex}`,
    );
  return realpathSync(dst);
}

// Resolves a vendored npm package for `name` by walking up from `fromDir` for `fish.lock` + an
// active vendor directory. Returns undefined when no vendor directory applies or `name` is not
// locked; returns `{ error }` if the locked npm package is missing or tampered.
export function vendoredNpmDir(
  fromDir: string,
  name: string,
): VendoredNpmLookup | undefined {
  for (let d = resolve(fromDir); ; d = dirname(d)) {
    const lockPath = join(d, LOCKFILE);
    const vdir = activeVendorDir(d);
    if (existsSync(lockPath) && vdir !== undefined) {
      let deps: LockedDep[] = [];
      try {
        deps = readLockedDeps(d);
      } catch (e) {
        return { error: (e as { message: string }).message };
      }
      const match = deps.find((dep) => dep.kind === "npm" && dep.name === name);
      if (match === undefined) return undefined;
      try {
        const rel = vendorRelPath(match);
        const dst = join(vdir!, rel);
        ensureSafeVendorPath(vdir!, rel, `npm dependency '${name}'`, true);
        if (!existsSync(dst) || !lstatSync(dst).isDirectory())
          return {
            error: `vendored npm dependency '${name}' is missing from '${vdir!}'; run 'fishc vendor'`,
          };
        const link = firstSymlink(dst);
        if (link !== undefined)
          return {
            error: `vendored npm dependency '${name}' contains a symbolic link at '${link}'`,
          };
        if (match.checksum === undefined)
          return {
            error: `npm dependency '${name}' in ${LOCKFILE} has no checksum`,
          };
        const expectedHex = normalizeChecksum(
          match.checksum!,
          `npm dependency '${name}'`,
        );
        const actualHex = checksumOf(dst);
        if (actualHex !== expectedHex)
          return {
            error: `checksum mismatch for vendored npm dependency '${name}': ${LOCKFILE} expects sha256:${expectedHex}, got sha256:${actualHex}`,
          };
        return { dir: realpathSync(dst) };
      } catch (e) {
        return { error: (e as { message: string }).message };
      }
    }
    if (dirname(d) === d) break;
  }
  return undefined;
}

// Returns a map of Rust crate name -> verified vendored directory path when `rootDir` has an
// active vendor directory and Rust dependencies in `fish.lock`. Throws if any locked Rust crate
// is missing or fails checksum verification.
/** @throws {Error | IoError} */
export function vendoredRustMap(
  rootDir: string,
): Map<string, string> | undefined {
  const absRoot = resolve(rootDir);
  const vdir = activeVendorDir(absRoot);
  if (vdir === undefined || !existsSync(join(absRoot, LOCKFILE)))
    return undefined;
  const deps = readLockedDeps(absRoot);
  let out = new Map<string, string>();
  for (const dep of deps) {
    if (dep.kind !== "rust") continue;
    const rel = vendorRelPath(dep);
    const dst = join(vdir!, rel);
    ensureSafeVendorPath(vdir!, rel, `rust dependency '${dep.name}'`, true);
    if (!existsSync(dst) || !lstatSync(dst).isDirectory())
      throw new Error(
        `vendored Rust dependency '${dep.name}' is missing from '${vdir!}'; run 'fishc vendor'`,
      );
    const link = firstSymlink(dst);
    if (link !== undefined)
      throw new Error(
        `vendored Rust dependency '${dep.name}' contains a symbolic link at '${link}'`,
      );
    if (dep.checksum === undefined && !dep.source.startsWith("path+"))
      throw new Error(
        `Rust dependency '${dep.name}' in ${LOCKFILE} has no checksum`,
      );
    if (dep.checksum !== undefined) {
      const expectedHex = normalizeChecksum(
        dep.checksum!,
        `rust dependency '${dep.name}'`,
      );
      const actualHex = checksumOf(dst);
      if (actualHex !== expectedHex)
        throw new Error(
          `checksum mismatch for vendored Rust dependency '${dep.name}': ${LOCKFILE} expects sha256:${expectedHex}, got sha256:${actualHex}`,
        );
    }
    out.set(dep.name, realpathSync(dst));
  }
  return out.size > 0 ? out : undefined;
}
