// What `fishc test` keeps about a package between runs, and how `--shard` slices its test files.
import { createHash } from "std:crypto";
import { readFileSync, realpathSync, renameSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { partial } from "./mathlib.fsh";
import { cacheDir } from "./target.fsh";
import { type FileTime } from "./testshard.fsh";
export {
  mergeFileTimes,
  parseShard,
  shardOf,
  slowestFirst,
  type FileTime,
  type Shard,
} from "./testshard.fsh";
export {
  canonicalEnv,
  emptySimCacheStats,
  hashBinary,
  hashBytes,
  hashSnapshotDir,
  hasPendingSnapshotWrites,
  isSimCacheDisabled,
  isSimCacheEligibleFile,
  isSimCacheEligibleSource,
  readSimTestResult,
  SIM_TEST_CACHE_VERSION,
  simTestCacheDir,
  simTestCachePath,
  simTestKey,
  writeSimTestResult,
  type SimCacheStats,
  type SimTestKeyInput,
  type SimTestResult,
} from "./simtestcache.fsh";

// A test by its file, relative to its package, its name, and the simulation seed it failed under
// when it failed in simulation mode (stored as a decimal string for full 64-bit precision).
export type TestKey = { file: string; name: string; seed?: string };

// The package's test cache as stored: file times, the tests that failed when they last ran, and
// the compiler binary digest from the last completed run.
type Stored = { times: FileTime[]; failed?: TestKey[]; compiler?: string };

// A single shard's recorded file times, kept beside the main cache so concurrent or sequential
// shards reading the same cache still slice the files identically.
type ShardTimes = { times: FileTime[] };

// Parses an unsigned 64-bit decimal simulation seed, or undefined when invalid or out of range.
export function parseSimSeed(text: string): u64 | undefined {
  if (!/^[0-9]{1,20}$/.test(text)) return undefined;
  let value: u64 = 0 as u64;
  const maxDiv10: u64 = 1844674407370955161 as u64;
  for (let i: usize = 0; i < text.length; i++) {
    const d = (text.charCodeAt(i) - 48) as u64;
    if (value > maxDiv10 || (value === maxDiv10 && d > (5 as u64)))
      return undefined;
    value = value * (10 as u64) + d;
  }
  return value;
}

/** @throws {IoError} */
function cacheStem(dir: string): string {
  let hash = createHash("sha256");
  hash.update(realpathSync(dir));
  return hash.digest("hex").slice(0, 16);
}

// Where the package at `dir` keeps its test cache, named by the package's real path.
/** @throws {IoError} */
export function cachePath(dir: string): string {
  return join(cacheDir(), "tests", `${cacheStem(dir)}.json`);
}

// Where shard `index` of `count` writes its measured file times without altering `cachePath(dir)`.
/** @throws {IoError} */
export function shardTimesPath(
  dir: string,
  index: usize,
  count: usize,
): string {
  return join(
    cacheDir(),
    "tests",
    `${cacheStem(dir)}-shard-${index}of${count}.json`,
  );
}

function stored(dir: string): Stored {
  try {
    return JSON.parse<Stored>(readFileSync(cachePath(dir), "utf8"));
  } catch (_e) {
    return { times: [] };
  }
}

// Writes `kept` as the package's cache, through a rename so a run reading never sees half a file.
// A failure to write is ignored: the cache only ever saves work.
function write(dir: string, kept: Ref<Stored>) {
  try {
    const path = cachePath(dir);
    const temp = partial(path);
    writeFileSync(temp, JSON.stringify(kept));
    renameSync(temp, path);
  } catch (_e) {}
}

// The tests that failed when they last ran, in the order they were reported.
export function readFailed(dir: string): TestKey[] {
  const kept = stored(dir);
  return kept.failed === undefined ? [] : kept.failed!.clone();
}

// Stores `failed` as the tests that failed when they last ran.
export function keepFailed(dir: string, failed: Ref<TestKey[]>) {
  let kept = stored(dir);
  kept.failed = failed.clone();
  write(dir, kept);
}

// The compiler binary digest recorded by the last completed test run, or undefined if none.
export function readCompiler(dir: string): string | undefined {
  return stored(dir).compiler;
}

// Records the compiler binary digest used for this package's tests.
export function keepCompiler(dir: string, compiler: string) {
  let kept = stored(dir);
  kept.compiler = compiler;
  write(dir, kept);
}

// Each file's stored time, by its path relative to the package; none when the cache is missing
// or unreadable, which only costs a balanced shard.
export function readTimes(dir: string): Map<string, f64> {
  let times = new Map<string, f64>();
  const kept = stored(dir);
  for (const t of kept.times) times.set(t.file, t.ms);
  return times;
}

// Stores `ran`'s times over those kept.
export function keepTimes(dir: string, ran: Ref<Map<string, f64>>) {
  if (ran.size === 0) return;
  let times = readTimes(dir);
  for (const [file, ms] of ran) times.set(file, ms);
  let kept = stored(dir);
  kept.times = [];
  for (const [file, ms] of times) kept.times.push({ file, ms });
  kept.times.sort((a, b) => (a.file < b.file ? -1 : a.file > b.file ? 1 : 0));
  write(dir, kept);
}

// Writes `ran`'s times for shard `index` of `count` into a sidecar file so CI can merge every
// shard's timings into the main cache without perturbing sibling shards.
export function keepShardTimes(
  dir: string,
  index: usize,
  count: usize,
  ran: Ref<Map<string, f64>>,
) {
  if (ran.size === 0) return;
  try {
    let entries: FileTime[] = [];
    for (const [file, ms] of ran) entries.push({ file, ms });
    entries.sort((a, b) => (a.file < b.file ? -1 : a.file > b.file ? 1 : 0));
    const payload: ShardTimes = { times: entries };
    const path = shardTimesPath(dir, index, count);
    const temp = partial(path);
    writeFileSync(temp, JSON.stringify(payload));
    renameSync(temp, path);
  } catch (_e) {}
}
