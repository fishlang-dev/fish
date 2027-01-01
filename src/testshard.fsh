// Pure sharding and timing-merge helpers for `fishc test --shard <i>/<n>`.
// Kept free of compiler imports so unit tests can import and verify it quickly.

// How long a file's tests took together in a native run, in milliseconds, the file named
// relative to its package.
export type FileTime = { file: string; ms: f64 };

// A parsed `--shard <i>/<n>` specification, 1-indexed with `1 <= index <= count`.
export type Shard = { index: usize; count: usize };

// `<i>/<n>` as `--shard` takes it, `i` from 1 to `n`, or undefined.
export function parseShard(text: string): Shard | undefined {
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

// Merges `incoming` shard timing lists over `base`, returning entries sorted by file path.
export function mergeFileTimes(
  base: Ref<FileTime[]>,
  incoming: Ref<FileTime[][]>,
): FileTime[] {
  let byFile = new Map<string, f64>();
  for (const entry of base) byFile.set(entry.file, entry.ms);
  for (const batch of incoming)
    for (const entry of batch) byFile.set(entry.file, entry.ms);
  let merged: FileTime[] = [];
  for (const [file, ms] of byFile) merged.push({ file, ms });
  merged.sort((a, b) => (a.file < b.file ? -1 : a.file > b.file ? 1 : 0));
  return merged;
}
