// Deterministic simulation test result cache: stores passing sim test results under
// `cacheDir()/sim-tests/` keyed by the binary hash, test identity, simulation seed,
// property seed, runtime reporting flags, args, stdin, allowlisted env, snapshot hashes,
// and host platform/architecture.
import { createHash, randomUUID, type Hash } from "std:crypto";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { homedir, tmpdir } from "std:os";
import { dirname, join } from "std:path";

export const SIM_TEST_CACHE_VERSION: i64 = 1;

// Inputs that uniquely determine a deterministic simulation test execution.
export type SimTestKeyInput = {
  binaryHash: string;
  testId: string;
  simSeed: string;
  propSeed: string;
  leaks: boolean;
  allocs: boolean;
  budgetReport: boolean;
  args: string[];
  stdinHash: string;
  env: [string, string][];
  snapshotHash: string;
  os: string;
  arch: string;
};

// Cached result of a passing deterministic simulation test execution.
export type SimTestResult = {
  version: i64;
  key: string;
  passed: boolean;
  stdout: string;
  stderr: string;
  exitCode: i64;
  output: string;
  skip?: string;
  budgets?: string[];
};

// Runtime counters for simulation result cache hits, misses, and writes.
export type SimCacheStats = {
  hits: i64;
  misses: i64;
  writes: i64;
};

export function emptySimCacheStats(): SimCacheStats {
  return { hits: 0, misses: 0, writes: 0 };
}

// Same root resolution as `cacheDir()` in `src/target.fsh`, kept dependency-free so both
// `fishc test` and standalone scripts like `tests/run.fsh` share one cache layout.
function cacheRootBase(): string {
  const given = process.env.FISH_CACHE_DIR;
  if (given !== undefined && given !== "") return given;
  const xdg = process.env.XDG_CACHE_HOME;
  const home = homedir();
  const base =
    xdg !== undefined && xdg !== ""
      ? xdg
      : home !== ""
        ? join(home, ".cache")
        : tmpdir();
  return join(base, "fish");
}

// Root directory for cached deterministic simulation test results: `cacheDir()/sim-tests/`.
export function simTestCacheDir(): string {
  return join(cacheRootBase(), "sim-tests");
}

// Whether simulation result caching is disabled by `--no-cache` or `FISH_NO_TEST_CACHE`.
export function isSimCacheDisabled(noCache: boolean): boolean {
  if (noCache) return true;
  const raw = process.env.FISH_NO_TEST_CACHE ?? "";
  return raw === "1" || raw === "true";
}

// Whether test source is eligible for deterministic simulation result caching.
// Excludes tests that spawn host subprocesses, access host SQLite/FFI directly, or opt out.
export function isSimCacheEligibleSource(src: string): boolean {
  if (
    src.includes('"std:child_process"') ||
    src.includes("'std:child_process'") ||
    src.includes('"node:child_process"') ||
    src.includes("'node:child_process'") ||
    src.includes('"std:sqlite"') ||
    src.includes("'std:sqlite'") ||
    src.includes('"std:ffi"') ||
    src.includes("'std:ffi'") ||
    src.includes("declare function ") ||
    src.includes("// mode: native") ||
    src.includes("// sim-cache: off")
  )
    return false;
  return true;
}

// Checks whether the test source file at `path` is eligible for sim result caching.
// Missing or unreadable paths default to eligible so synthetic test harnesses can be cached.
export function isSimCacheEligibleFile(path: string): boolean {
  if (path === "" || !existsSync(path)) return true;
  try {
    return isSimCacheEligibleSource(readFileSync(path, "utf8"));
  } catch (_e) {
    return false;
  }
}

// SHA-256 hex digest of a compiled test binary, or undefined when unreadable.
export function hashBinary(path: string): string | undefined {
  if (path === "" || !existsSync(path)) return undefined;
  try {
    let hash = createHash("sha256");
    hash.update(readFileSync(path));
    return hash.digest("hex");
  } catch (_e) {
    return undefined;
  }
}

// SHA-256 hex digest of raw stdin bytes, or "" when absent or empty.
export function hashBytes(bytes: Ref<Uint8Array | null>): string {
  if (bytes === null || bytes.length === 0) return "";
  let hash = createHash("sha256");
  hash.update(bytes.clone());
  return hash.digest("hex");
}

// Feeds a length-prefixed string field into `hash` so embedded delimiters cannot collide.
function feed(hash: Mut<Hash>, s: string): void {
  hash.update(`${s.length}:${s}\0`);
}

// SHA-256 hex digest of all staged `.snap` files in `dir`, sorted by name, or "" if none.
export function hashSnapshotDir(dir: string): string {
  if (dir === "" || !existsSync(dir)) return "";
  try {
    let names = readdirSync(dir).filter((n) => n.endsWith(".snap"));
    if (names.length === 0) return "";
    names.sort();
    let hash = createHash("sha256");
    hash.update(`files:${names.length}\0`);
    for (const name of names) {
      const content = readFileSync(join(dir, name));
      feed(hash, name);
      hash.update(`${content.length}:`);
      hash.update(content);
      hash.update("\0");
    }
    return hash.digest("hex");
  } catch (_e) {
    return "";
  }
}

// Whether a test's snapshot directory received new or updated snapshots during execution.
export function hasPendingSnapshotWrites(dir: string): boolean {
  if (dir === "" || !existsSync(dir)) return false;
  try {
    for (const name of readdirSync(dir)) {
      if (name.endsWith(".received") || name.endsWith(".inline")) return true;
    }
    return false;
  } catch (_e) {
    return false;
  }
}

// Returns allowlisted environment pairs sorted deterministically by key.
export function canonicalEnv(entries: Ref<[string, string][]>): [string, string][] {
  let out: [string, string][] = [];
  for (const pair of entries) {
    const k = pair[0];
    if (k === "") continue;
    out.push([k.clone(), pair[1].clone()]);
  }
  out.sort((a, b) =>
    a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0,
  );
  return out;
}

// Computes the SHA-256 hex cache key for a deterministic simulation test execution.
export function simTestKey(input: Ref<SimTestKeyInput>): string {
  let hash = createHash("sha256");
  feed(hash, `v${SIM_TEST_CACHE_VERSION}`);
  feed(hash, input.binaryHash);
  feed(hash, input.testId);
  feed(hash, input.simSeed);
  feed(hash, input.propSeed);
  feed(hash, input.leaks ? "1" : "0");
  feed(hash, input.allocs ? "1" : "0");
  feed(hash, input.budgetReport ? "1" : "0");
  feed(hash, String(input.args.length));
  for (const arg of input.args) feed(hash, arg);
  feed(hash, input.stdinHash);
  const env = canonicalEnv(input.env);
  feed(hash, String(env.length));
  for (const pair of env) {
    feed(hash, pair[0]);
    feed(hash, pair[1]);
  }
  feed(hash, input.snapshotHash);
  feed(hash, input.os);
  feed(hash, input.arch);
  return hash.digest("hex");
}

// Path on disk for a cache entry under `cacheRoot` (defaulting to `simTestCacheDir()`).
export function simTestCachePath(key: string, cacheRoot = ""): string {
  const root = cacheRoot === "" ? simTestCacheDir() : cacheRoot;
  const prefix = key.length >= 2 ? key.slice(0, 2) : "00";
  return join(root, prefix, `${key}.json`);
}

// Reads a cached passing simulation test result for `key`, or undefined on miss or corruption.
export function readSimTestResult(
  key: string,
  cacheRoot = "",
): SimTestResult | undefined {
  if (key === "") return undefined;
  const path = simTestCachePath(key, cacheRoot);
  if (!existsSync(path)) return undefined;
  try {
    const raw = readFileSync(path, "utf8");
    const parsed = JSON.parse<SimTestResult>(raw);
    if (parsed.version !== SIM_TEST_CACHE_VERSION) return undefined;
    if (parsed.key !== key) return undefined;
    if (!parsed.passed) return undefined;
    return parsed;
  } catch (_e) {
    return undefined;
  }
}

// Atomically writes a passing simulation test result via temp file + `renameSync`.
// Refuses to cache failures; ignores I/O errors so caching never breaks a test run.
export function writeSimTestResult(
  result: Ref<SimTestResult>,
  cacheRoot = "",
): boolean {
  if (!result.passed || result.key === "") return false;
  if (result.version !== SIM_TEST_CACHE_VERSION) return false;
  const path = simTestCachePath(result.key, cacheRoot);
  const temp = `${path}.${process.pid}.${randomUUID()}`;
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(temp, JSON.stringify(result));
    renameSync(temp, path);
    return true;
  } catch (_e) {
    try {
      rmSync(temp, { force: true });
    } catch (_e2) {}
    return false;
  }
}
