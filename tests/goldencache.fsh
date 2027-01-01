// The golden runner's build cache: each program's build kept under a key of the compiler and
// everything the build reads, so a run with an unchanged fishc reruns binaries instead of building
// them. Case programs are written to a fresh temporary directory every run, which the compiler's
// own caches key by, so without this every run rebuilds all of them.
import { spawnSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { binaryName, directive, environment, type Outcome, type Program } from "./harness.fsh";

const FORMAT = "1";
const IR_FORMAT = "1";
const DAY_MS = 86400000.0;
const TIMINGS_FILE = "timings.json";
const TIMINGS_VERSION: i64 = 1;

// What a kept build gave, as `result.json` holds it.
type Kept = { stdout: string; stderr: string; exitCode: i64 };

// How long a golden program took to build and run, in milliseconds.
type ProgramTime = { name: string; ms: f64 };

// Stored golden program timings under the golden cache root.
type StoredTimings = { version: i64; times: ProgramTime[] };

// A parsed `--shard <i>/<n>` specification, 1-based `index` from 1 to `count`.
export type Shard = { index: usize; count: usize };

// What an IR-keyed kept build holds in `meta.json`, reused across fishc rebuilds when the
// emitted LLVM IR, runtime hash, build flags, target and run inputs all match.
export type KeptIr = {
  irHash: string;
  runtimeHash: string;
  buildFlags: string[];
  target: string;
  runInputs: string;
  buildStderr: string;
  stdout: string;
  stderr: string;
  exitCode: i64;
  signal: string;
  binaryPath: string;
};

export function cacheRoot(): string {
  const given = process.env.FISH_CACHE_DIR ?? "";
  if (given !== "") return join(given, "goldens");
  const xdg = process.env.XDG_CACHE_HOME ?? "";
  const home = homedir();
  return join(xdg !== "" ? xdg : home !== "" ? join(home, ".cache") : tmpdir(), "fish", "goldens");
}

function sha(text: string): string {
  let hash = createHash("sha256");
  hash.update(text);
  return hash.digest("hex");
}

// The fishc as a path: as given when it names one, else the first on PATH.
function located(fishc: string): string {
  if (fishc.includes("/")) return fishc;
  for (const dir of (process.env.PATH ?? "").split(":")) if (dir !== "" && existsSync(join(dir, fishc))) return join(dir, fishc);
  return fishc;
}

// The directory one compiler's builds are kept in, named by the fishc as its own check cache names
// itself (path, size and when it was written) and by the clang it hands IR to. A generation unused
// for a day is removed; one in use by another runner is touched by it each run, so it stays.
export function generation(fishc: string, clang: string): string throws IoError {
  const path = located(fishc);
  const { size, mtimeMs } = statSync(path);
  const root = cacheRoot();
  const dir = join(root, sha(`${FORMAT}\0${path}\0${size}\0${mtimeMs}\0${clang}`).slice(0, 16));
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "used"), "");
  // ponytail: a day's generations are kept whatever their size; a fishc rebuilt many times a day
  // keeps one generation per build until then.
  const now = Date.now() as f64;
  for (const name of readdirSync(root)) {
    if (name === TIMINGS_FILE || name.startsWith(`${TIMINGS_FILE}.`) || name === "ir") continue;
    const other = join(root, name);
    if (other === dir) continue;
    const used = statSync(join(other, "used"), { throwIfNoEntry: false });
    if (used === undefined || now - used!.mtimeMs > DAY_MS) {
      try {
        rmSync(other, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
  return dir;
}

// Whether a program's build can be kept: not one reading files beside it, or baking in its path.
export function cacheable(src: string): boolean {
  return !src.includes("\"./") && !src.includes("\"../") && !src.includes("'./") && !src.includes("'../") && !src.includes("import.meta");
}

function filesUnder(dir: string, at: string, out: Mut<string[]>): void throws IoError {
  let names = readdirSync(join(dir, at));
  names.sort();
  for (const name of names) {
    const rel = at === "" ? name : join(at, name);
    if (statSync(join(dir, rel)).isDirectory()) filesUnder(dir, rel, out);
    else out.push(rel);
  }
}

// The nearest fish.toml at or above `dir`, or "" when there is none.
function manifestAbove(dir: string): string {
  let at = dir;
  while (true) {
    const path = join(at, "fish.toml");
    if (existsSync(path)) return path;
    const up = dirname(at);
    if (up === at) return "";
    at = up;
  }
}

// The key of a program's build: its build arguments other than the fishc and the output, its name,
// and every file it is built from. A directory program is each file under it, and a program that
// is not a case also takes the fish.toml a build would find above it.
export function buildKey(flags: Ref<string[]>, p: Ref<Program>): string throws IoError {
  const isCase = p.name.includes(" > ");
  let hash = createHash("sha256");
  hash.update(`${FORMAT}\0${p.name}\0${flags.join("\0")}\0`);
  if (!p.name.endsWith(".fsh") && !isCase) {
    let files: string[] = [];
    filesUnder(dirname(p.file), "", files);
    for (const f of files) {
      hash.update(`${f}\0`);
      hash.update(readFileSync(join(dirname(p.file), f)));
      hash.update("\0");
    }
  } else hash.update(p.src);
  if (!isCase) {
    const manifest = manifestAbove(dirname(p.file));
    if (manifest !== "") hash.update(`\0${readFileSync(manifest, "utf8")}`);
  }
  return hash.digest("hex").slice(0, 32);
}

// The kept build in `entry`, or undefined when there is none or it can't be read.
export function keptBuild(entry: string): Outcome | undefined {
  try {
    const k = JSON.parse<Kept>(readFileSync(join(entry, "result.json"), "utf8"));
    return { failed: false, printed: "", warnings: [], notes: [], stdout: k.stdout, stderr: k.stderr, exitCode: k.exitCode, signal: "", timedOut: false };
  } catch (_e) {
    return undefined;
  }
}

function uniqueStaging(entry: string): string {
  const rand = Math.floor(Math.random() * 1000000000.0) as i64;
  return `${entry}.${process.pid}.${rand}`;
}

// Keeps a finished build in `entry`, with the binary at `out` when it made one, giving where the
// binary now is (`out` when nothing was kept). Written aside and renamed into place, so a runner
// reading it never sees half of it; another runner keeping the same build first wins.
export function keep(entry: string, built: Ref<Outcome>, out: string, p: Ref<Program>): string {
  if (built.timedOut || built.signal !== "") return out;
  const staging = uniqueStaging(entry);
  try {
    mkdirSync(staging, { recursive: true });
    const made = out !== "" && built.exitCode === 0 && existsSync(out);
    if (made) copyFileSync(out, join(staging, binaryName(p.name)));
    const kept: Kept = { stdout: built.stdout, stderr: built.stderr, exitCode: built.exitCode };
    writeFileSync(join(staging, "result.json"), JSON.stringify(kept));
    renameSync(staging, entry);
    return made ? keptBinary(entry, p) : out;
  } catch (_e) {
    try {
      rmSync(staging, { recursive: true, force: true });
    } catch (_e2) {}
    return out;
  }
}

// Where a program's kept binary lives in its entry.
export function keptBinary(entry: string, p: Ref<Program>): string {
  return join(entry, binaryName(p.name));
}

// Where golden program timings live under `root`.
export function timingsPath(root: string): string {
  return join(root, TIMINGS_FILE);
}

// Each golden program's stored duration in milliseconds, by program name.
// Missing or unreadable timing files return an empty map.
export function readTimings(root: string): Map<string, f64> {
  let times = new Map<string, f64>();
  try {
    const kept = JSON.parse<StoredTimings>(readFileSync(timingsPath(root), "utf8"));
    if (kept.version !== TIMINGS_VERSION) return times;
    for (const t of kept.times) {
      if (t.name !== "" && t.ms >= 0 && Number.isFinite(t.ms)) times.set(t.name.clone(), t.ms);
    }
  } catch (_e) {}
  return times;
}

// Merges `ran`'s measured durations over those already stored under `root`, writing through a
// unique temporary file and rename so concurrent readers or runners never see a partial file.
// Write failures are ignored because timings are advisory cache data.
export function keepTimings(root: string, ran: Ref<Map<string, f64>>): void {
  if (ran.size === 0) return;
  let times = readTimings(root);
  let added = false;
  for (const [name, ms] of ran) {
    if (name !== "" && ms >= 0 && Number.isFinite(ms)) {
      times.set(name.clone(), ms);
      added = true;
    }
  }
  if (!added) return;
  let entries: ProgramTime[] = [];
  for (const [name, ms] of times) entries.push({ name: name.clone(), ms });
  entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  const payload: StoredTimings = { version: TIMINGS_VERSION, times: entries };
  const path = timingsPath(root);
  const temp = `${path}.${process.pid}.${randomUUID()}`;
  try {
    mkdirSync(root, { recursive: true });
    writeFileSync(temp, JSON.stringify(payload));
    renameSync(temp, path);
  } catch (_e) {
    try {
      rmSync(temp, { force: true });
    } catch (_e2) {}
  }
}

// Each of `names`' weight: its stored time, the mean of the stored ones when it has none, or 1 for
// all when none has one.
export function weightsOf(names: Ref<string[]>, times: Ref<Map<string, f64>>): f64[] {
  let sum: f64 = 0;
  let known: usize = 0;
  for (const name of names) {
    const ms = times.get(name);
    if (ms !== undefined && ms! >= 0 && Number.isFinite(ms!)) {
      sum += ms!;
      known++;
    }
  }
  const fallback: f64 = known === 0 ? 1 : sum / (known as f64);
  let weights: f64[] = [];
  for (const name of names) {
    const ms = times.get(name);
    weights.push(known === 0 ? 1 : ms !== undefined && ms! >= 0 && Number.isFinite(ms!) ? ms! : fallback);
  }
  return weights;
}

// The indexes of `names` heaviest first by `weights`, by name ascending on a tie, then in their
// given order.
export function heaviestFirst(names: Ref<string[]>, weights: Ref<f64[]>): usize[] {
  let order: usize[] = [];
  for (let i: usize = 0; i < names.length; i++) order.push(i);
  order.sort((a, b) =>
    weights[a]! !== weights[b]!
      ? weights[b]! > weights[a]!
        ? 1
        : -1
      : names[a]! !== names[b]!
        ? names[a]! < names[b]!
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

// The order to start golden programs in, by index: slowest first from `times`, with unseen
// programs weighed at the mean of the known ones and ties broken deterministically by name.
export function slowestFirst(names: Ref<string[]>, times: Ref<Map<string, f64>>): usize[] {
  return heaviestFirst(names, weightsOf(names, times));
}

// `<i>/<n>` as `--shard` takes it, `i` from 1 to `n`, or undefined.
export function parseShard(text: string): Shard | undefined {
  const m = /^([1-9][0-9]{0,5})\/([1-9][0-9]{0,5})$/.exec(text);
  if (m === null) return undefined;
  const index = (Number(m[1]!) ?? 0) as usize;
  const count = (Number(m[2]!) ?? 0) as usize;
  return index <= count ? { index, count } : undefined;
}

// The indexes of `names` belonging to shard `index` of `count`, in their given order.
// Heaviest first, each program goes to the lightest shard, the lowest on a tie; a program's weight
// is its stored time, the mean of the stored ones when it has none, or 1 for all when none has one.
// Every job given the same names and times picks the same slices.
export function shardIndices(names: Ref<string[]>, index: usize, count: usize, times: Ref<Map<string, f64>>): usize[] {
  if (index < 1 || index > count) return [];
  const weights = weightsOf(names, times);
  let loads: f64[] = [];
  for (let s: usize = 0; s < count; s++) loads.push(0);
  let picked = new Set<usize>();
  for (const i of heaviestFirst(names, weights)) {
    let lightest: usize = 0;
    for (let s: usize = 1; s < count; s++) if (loads[s]! < loads[lightest]!) lightest = s;
    loads[lightest] = loads[lightest]! + weights[i]!;
    if (lightest + 1 === index) picked.add(i);
  }
  let out: usize[] = [];
  for (let i: usize = 0; i < names.length; i++) if (picked.has(i)) out.push(i);
  return out;
}

// The names belonging to shard `index` of `count`, in their given order.
export function shardOf(names: Ref<string[]>, index: usize, count: usize, times: Ref<Map<string, f64>>): string[] {
  let out: string[] = [];
  for (const i of shardIndices(names, index, count, times)) out.push(names[i]!.clone());
  return out;
}

// SHA-256 hex digest of `text`.
export function contentHash(text: string): string {
  return sha(text);
}

// Where IR-keyed builds are kept across fishc generations.
export function irCacheDir(): string throws IoError {
  const dir = join(cacheRoot(), "ir");
  mkdirSync(dir, { recursive: true });
  return dir;
}

// Content hash of the C/C++ runtime sources and the Fish modules that assemble them under `root`.
// Returns "" when `src/runtime` is absent under `root`.
export function runtimeHash(root: string): string throws IoError {
  const rtDir = join(root, "src", "runtime");
  if (!existsSync(rtDir)) return "";
  let files: string[] = [];
  filesUnder(rtDir, "", files);
  let hash = createHash("sha256");
  hash.update(`${IR_FORMAT}\0`);
  for (const f of files) {
    hash.update(`runtime/${f}\0`);
    hash.update(readFileSync(join(rtDir, f)));
    hash.update("\0");
  }
  const extras = ["src/native.fsh", "src/js_native.fsh", "src/casemap.fsh", "src/unicode.fsh", "src/mathlib.fsh"];
  for (const rel of extras) {
    const full = join(root, rel);
    if (!existsSync(full)) continue;
    hash.update(`${rel}\0`);
    hash.update(readFileSync(full));
    hash.update("\0");
  }
  return hash.digest("hex");
}

// Queries `fishc --runtime-hash` for the hash of the runtime embedded in that compiler binary.
// If the binary does not support `--runtime-hash` (for example an older fishc), falls back to
// hashing the compiler binary itself so an older compiler never poisons a newer compiler's cache.
export function compilerRuntimeHash(fishc: string): string {
  const res = spawnSync(fishc, ["--runtime-hash"], { env: environment("NO_COLOR") });
  if (res.error === null && (res.status ?? -1) === 0) {
    const out = new TextDecoder().decode(res.stdout).trim();
    if (/^[0-9a-f]{64}$/.test(out)) return out;
  }
  try {
    const path = located(fishc);
    let hash = createHash("sha256");
    hash.update(readFileSync(path));
    return `bin:${hash.digest("hex")}`;
  } catch (_e) {
    return "";
  }
}

// What affects a program's build/run beyond its emitted IR: stdin, args, env, allocs, abort mode,
// and any nearest fish.toml manifest for non-case programs.
export function runInputsOf(p: Ref<Program>): string {
  let manifest = "";
  if (!p.name.includes(" > ")) {
    const path = manifestAbove(dirname(p.file));
    if (path !== "") {
      try {
        manifest = readFileSync(path, "utf8");
      } catch (_e) {}
    }
  }
  const parts: string[] = [
    `stdin:${directive(p.src, "stdin").join("\0")}`,
    `args:${directive(p.src, "args").join("\0")}`,
    `env:${directive(p.src, "env").join("\0")}`,
    `allocs:${directive(p.src, "allocs").join("\0")}`,
    `abort:${p.src.includes("// mode: abort") ? "1" : "0"}`,
    `sim:${directive(p.src, "mode").some((m) => m.trim() === "sim") ? "1" : "0"}`,
    `manifest:${manifest === "" ? "" : sha(manifest)}`,
  ];
  return parts.join("\n");
}

// Key for an IR-reused golden build: emitted LLVM IR, runtime hash, build flags, target and run inputs.
export function irKey(ir: string, rtHash: string, flags: Ref<string[]>, target: string, runInputs: string): string {
  let hash = createHash("sha256");
  hash.update(`${IR_FORMAT}\0${rtHash}\0${target}\0${flags.join("\0")}\0${runInputs}\0`);
  hash.update(ir);
  return hash.digest("hex").slice(0, 32);
}

function sameFlags(a: Ref<string[]>, b: Ref<string[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) if (a[i]! !== b[i]!) return false;
  return true;
}

// Looks up a kept IR-keyed build in `entry`, verifying all key components match.
export function keptIr(
  entry: string,
  irHash: string,
  rtHash: string,
  flags: Ref<string[]>,
  target: string,
  runInputs: string,
): KeptIr | undefined {
  try {
    const k = JSON.parse<KeptIr>(readFileSync(join(entry, "meta.json"), "utf8"));
    if (k.irHash !== irHash) return undefined;
    if (k.runtimeHash !== rtHash) return undefined;
    if (k.target !== target) return undefined;
    if (k.runInputs !== runInputs) return undefined;
    if (!sameFlags(k.buildFlags, flags)) return undefined;
    return k;
  } catch (_e) {
    return undefined;
  }
}

// Atomically stores an IR-keyed build result (and its binary when present) into `entry`.
export function keepIr(
  entry: string,
  irHash: string,
  rtHash: string,
  flags: Ref<string[]>,
  target: string,
  runInputs: string,
  buildStderr: string,
  run: Ref<Outcome>,
  binary: string,
  p: Ref<Program>,
): boolean {
  if (run.timedOut) return false;
  const staging = uniqueStaging(entry);
  try {
    mkdirSync(staging, { recursive: true });
    let keptPath = "";
    if (binary !== "" && existsSync(binary)) {
      const name = binaryName(p.name);
      copyFileSync(binary, join(staging, name));
      keptPath = join(entry, name);
    }
    const kept: KeptIr = {
      irHash,
      runtimeHash: rtHash,
      buildFlags: flags.clone(),
      target,
      runInputs,
      buildStderr,
      stdout: run.stdout,
      stderr: run.stderr,
      exitCode: run.exitCode,
      signal: run.signal,
      binaryPath: keptPath,
    };
    writeFileSync(join(staging, "meta.json"), JSON.stringify(kept));
    renameSync(staging, entry);
    return true;
  } catch (_e) {
    try {
      rmSync(staging, { recursive: true, force: true });
    } catch (_e2) {}
    return false;
  }
}
