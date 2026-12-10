// The golden runner's build cache: each program's build kept under a key of the compiler and
// everything the build reads, so a run with an unchanged fishc reruns binaries instead of building
// them. Case programs are written to a fresh temporary directory every run, which the compiler's
// own caches key by, so without this every run rebuilds all of them.
import { createHash } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { binaryName, type Outcome, type Program } from "./harness.fsh";

const FORMAT = "1";
const DAY_MS = 86400000.0;

// What a kept build gave, as `result.json` holds it.
type Kept = { stdout: string; stderr: string; exitCode: i64 };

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

// Keeps a finished build in `entry`, with the binary at `out` when it made one, giving where the
// binary now is (`out` when nothing was kept). Written aside and renamed into place, so a runner
// reading it never sees half of it; another runner keeping the same build first wins.
export function keep(entry: string, built: Ref<Outcome>, out: string, p: Ref<Program>): string {
  if (built.timedOut || built.signal !== "") return out;
  const staging = `${entry}.${process.pid}`;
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
