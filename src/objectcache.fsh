import {
  existsSync,
  linkSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir, userInfo } from "node:os";
import { join } from "node:path";
import { cacheDir } from "./target.fsh";

// `fishc cache`: the object cache's size, and its objects cleaned while no build uses them. A
// process marks itself in `builds/<pid>` before it names its first object, then looks for a clean;
// a clean marks itself in `cleaning`, then looks for builds. Whichever looks second sees the
// other, so a clean never removes an object a build is about to link: it refuses, naming the build,
// and a build that sees a clean waits for it to end.
// ponytail: a dead build's pid taken by another process makes a clean refuse until that one ends;
// the message names the pid.

export type Usage = { dir: string; objects: usize; bytes: i64 };

export function objectsDir(): string {
  return join(cacheDir(), "objects");
}

const buildsDir = () => join(cacheDir(), "builds");
const cleaningPath = () => join(cacheDir(), "cleaning");

// How many objects the cache holds and the bytes of everything in it, half-written objects and
// locks included.
/** @throws {IoError} */
export function cacheUsage(): Usage {
  const dir = objectsDir();
  let usage: Usage = { dir, objects: 0, bytes: 0 };
  if (!existsSync(dir)) return usage;
  for (const name of readdirSync(dir)) {
    try {
      const s = statSync(join(dir, name));
      if (!s.isFile()) continue;
      usage.bytes += s.size;
      if (name.endsWith(".o")) usage.objects++;
    } catch (_gone) {
      // Renamed into place or removed by a build in the meantime.
    }
  }
  return usage;
}

// `bytes` as people read it, in powers of 1024.
export function sizeText(bytes: i64): string {
  if (bytes < 1024) return `${bytes} B`;
  const units = ["KiB", "MiB", "GiB", "TiB"];
  let n = (bytes as f64) / 1024;
  let i: usize = 0;
  while (n >= 1024 && i + 1 < units.length) {
    n /= 1024;
    i++;
  }
  return `${n.toFixed(1)} ${units[i]!}`;
}

function alive(pid: i64): boolean {
  if (pid <= 0) return false;
  try {
    return process.kill(pid, 0);
  } catch (e) {
    return (e as IoError).code === "EPERM";
  }
}

// A new directory for this process's scratch files, named for it, so one a killed fishc left
// behind is known for one.
/** @throws {IoError} */
export function scratchDir(prefix: string): string {
  return mkdtempSync(join(tmpdir(), `${prefix}p${process.pid}-`));
}

// Removes the scratch directories of this process, or without `mine`, of those that have ended.
// One another machine or container shares the temporary directory with may be running under a pid
// not seen here, so one that ended is taken to have only once an hour has passed. Anyone can make
// an entry of that name in a shared temporary directory, so only a directory as `scratchDir` makes
// them is removed: this user's own, which no one else can swap a part of for a link meanwhile.
export function sweepScratch(mine: boolean): void {
  let names: string[] = [];
  try {
    names = readdirSync(tmpdir());
  } catch (_unreadable) {
    return;
  }
  const me = userInfo().uid;
  for (const name of names) {
    const made = /^fishc-(?:[a-z]+-)*p(\d+)-[^-]+$/.exec(name);
    if (made === null) continue;
    const pid = parseInt(made[1]!) ?? 0;
    if (mine ? pid !== process.pid : alive(pid)) continue;
    const dir = join(tmpdir(), name);
    try {
      const s = lstatSync(dir);
      if (!s.isDirectory() || s.uid !== me || (s.mode & 0o077) !== 0) continue;
      if (!mine && (Date.now() as f64) - s.mtimeMs < 3600000) continue;
      rmSync(dir, { recursive: true, force: true });
    } catch (_theirs) {
      // Another user's, or removed by another build in the meantime.
    }
  }
}

// The pid of the clean running, if one is; a mark left by a clean that died is removed.
/** @throws {IoError} */
function cleaner(): i64 | undefined {
  let text = "";
  try {
    text = readFileSync(cleaningPath(), "utf8");
  } catch (_none) {
    return undefined;
  }
  const pid = parseInt(text.trim()) ?? 0;
  if (alive(pid)) return pid;
  rmSync(cleaningPath(), { force: true });
  return undefined;
}

// Marks this process as one reading the object cache, first waiting out any clean running.
/** @throws {IoError} */
export function joinBuilds(): void {
  const mine = join(buildsDir(), `${process.pid}`);
  mkdirSync(buildsDir(), { recursive: true });
  while (true) {
    writeFileSync(mine, "");
    if (cleaner() === undefined) return;
    rmSync(mine, { force: true });
    Bun.sleepSync(20);
  }
}

// The processes other than this one marked as reading the cache and still running; the marks of
// those that ended are removed.
/** @throws {IoError} */
function liveBuilds(): i64[] {
  let live: i64[] = [];
  if (!existsSync(buildsDir())) return live;
  for (const name of readdirSync(buildsDir())) {
    const pid = parseInt(name) ?? 0;
    if (pid === process.pid) continue;
    if (alive(pid)) live.push(pid);
    else rmSync(join(buildsDir(), name), { force: true });
  }
  return live;
}

// Removes every object, giving what the cache held, unless a build or another clean is running.
/** @throws {Error | IoError} */
export function cleanObjects(): Usage {
  mkdirSync(cacheDir(), { recursive: true });
  // Written apart, then linked into place, so a build never reads a mark without its pid.
  const temp = `${cleaningPath()}.${process.pid}`;
  writeFileSync(temp, `${process.pid}\n`);
  try {
    for (let tries = 0; true; tries++) {
      try {
        linkSync(temp, cleaningPath());
        break;
      } catch (e) {
        if ((e as IoError).code !== "EEXIST") throw e;
        const other = cleaner();
        if (other !== undefined)
          throw new Error(
            `another fishc cache clean is running (process ${other}); try again once it ends`,
          );
        if (tries >= 3) throw e;
      }
    }
  } finally {
    rmSync(temp, { force: true });
  }
  try {
    const live = liveBuilds();
    if (live.length > 0)
      throw new Error(
        `a fishc build, watch or daemon is using the cache (process ${live.map((p) => `${p}`).join(", ")}); try again once it ends`,
      );
    const was = cacheUsage();
    rmSync(objectsDir(), { recursive: true, force: true });
    return was;
  } finally {
    rmSync(cleaningPath(), { force: true });
  }
}
