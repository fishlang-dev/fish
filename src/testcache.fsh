// What `fishc test` keeps about a package between runs, and how `--shard` slices its test files.
import { createHash } from "std:crypto";
import { readFileSync, realpathSync, renameSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { partial } from "./mathlib.fsh";
import { cacheDir } from "./target.fsh";

// How long a file's tests took together in the last full run, in milliseconds, the file named
// relative to its package.
type FileTime = { file: string; ms: f64 };

// A test by its file, relative to its package, its name, and the simulation seed it failed under
// when it failed in simulation mode (stored as a decimal string for full 64-bit precision).
export type TestKey = { file: string; name: string; seed?: string };

// The package's test cache as stored: file times, the tests that failed when they last ran, and
// the compiler binary digest from the last completed run.
type Stored = { times: FileTime[]; failed?: TestKey[]; compiler?: string };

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

// Where the package at `dir` keeps its test cache, named by the package's real path.
/** @throws {IoError} */
export function cachePath(dir: string): string {
  let hash = createHash("sha256");
  hash.update(realpathSync(dir));
  return join(cacheDir(), "tests", `${hash.digest("hex").slice(0, 16)}.json`);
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

// `<i>/<n>` as `--shard` takes it, `i` from 1 to `n`, or undefined.
export function parseShard(
  text: string,
): { index: usize; count: usize } | undefined {
  const m = /^([1-9][0-9]{0,5})\/([1-9][0-9]{0,5})$/.exec(text);
  if (m === null) return undefined;
  const index = (Number(m[1]!) ?? 0) as usize;
  const count = (Number(m[2]!) ?? 0) as usize;
  return index <= count ? { index, count } : undefined;
}

// Each of `keys`' weight: its stored time, the mean of the stored ones when it has none, or 1 for
// all when none has one.
function weightsOf(keys: Ref<string[]>, times: Ref<Map<string, f64>>): f64[] {
  let sum: f64 = 0;
  let known: usize = 0;
  for (const k of keys) {
    const ms = times.get(k);
    if (ms !== undefined) {
      sum += ms;
      known++;
    }
  }
  const fallback: f64 = known === 0 ? 1 : sum / (known as f64);
  let weights: f64[] = [];
  for (const k of keys)
    weights.push(known === 0 ? 1 : (times.get(k) ?? fallback));
  return weights;
}

// The indexes of `keys` heaviest first by `weights`, by key on a tie, then in their given order.
function heaviestFirst(keys: Ref<string[]>, weights: Ref<f64[]>): usize[] {
  let order: usize[] = [];
  for (let i: usize = 0; i < keys.length; i++) order.push(i);
  order.sort((a, b) =>
    weights[a]! !== weights[b]!
      ? weights[b]! > weights[a]!
        ? 1
        : -1
      : keys[a]! !== keys[b]!
        ? keys[a]! < keys[b]!
          ? -1
          : 1
        : a < b
          ? -1
          : a > b
            ? 1
            : 0,
  );
  return order;
}

// The order to start a run's tests in, by index, `keys` naming each test's file as `times` does:
// the tests of the file that took longest in the last full run first, so a slow file doesn't start
// last and run alone at the end, each file's tests in their given order. A file is weighed as
// `shardOf` weighs it.
export function slowestFirst(
  keys: Ref<string[]>,
  times: Ref<Map<string, f64>>,
): usize[] {
  return heaviestFirst(keys, weightsOf(keys, times));
}

// The files of shard `index` of `count`, in their given order. `keys` names each file as `times`
// does. Heaviest first, each file goes to the lightest shard, the lowest on a tie; a file's weight
// is its stored time, the mean of the stored ones when it has none, or 1 for all when none has one.
// Every job given the same files and times picks the same slices.
export function shardOf(
  files: Ref<string[]>,
  keys: Ref<string[]>,
  index: usize,
  count: usize,
  times: Ref<Map<string, f64>>,
): string[] {
  const weights = weightsOf(keys, times);
  let loads: f64[] = [];
  for (let s: usize = 0; s < count; s++) loads.push(0);
  let picked = new Set<usize>();
  for (const i of heaviestFirst(keys, weights)) {
    let lightest: usize = 0;
    for (let s: usize = 1; s < count; s++)
      if (loads[s]! < loads[lightest]!) lightest = s;
    loads[lightest] = loads[lightest]! + weights[i]!;
    if (lightest + 1 === index) picked.add(i);
  }
  let out: string[] = [];
  for (let i: usize = 0; i < files.length; i++)
    if (picked.has(i)) out.push(files[i]!);
  return out;
}
