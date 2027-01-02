// case: fs_encoding_not_literal
// error: 'readFile' takes its encoding as a literal, like "utf8" or { encoding: "utf8" }, so its type is known while compiling
import { readFile } from "node:fs/promises";
async function main(): Promise<void> throws IoError {
  const e = "utf8";
  const t = await readFile("x", e);
}
// case: fs_encoding_unknown
// error: 'readFile' knows the "utf8" encoding so far, not "latin1"
import { readFile } from "node:fs/promises";
async function main(): Promise<void> throws IoError {
  const t = await readFile("x", "latin1");
}
// case: fs_types
// expect: true
import { readFile } from "node:fs/promises";
async function main(): Promise<void> {
  try {
    const bytes: u8[] = await readFile("/nonexistent-fish-file");
  } catch (e) {
    console.log(e.code === "ENOENT");
  }
}
// case: fs_unknown_member
// error: 'std:fs/promises' has no export named 'statfs'
import * as fs from "node:fs/promises";
async function main(): Promise<void> {
  fs.statfs(".");
}
// case: fs_encoding_shadowed
// expect: x:utf8
// expect: y:utf8
import { readFile } from "node:fs/promises";
function local(): void {
  const readFile = (p: string, e: string): string => `${p}:${e}`;
  console.log(readFile("x", "utf8"));
}
function nested(): void {
  function readFile(p: string, e: string): string {
    return `${p}:${e}`;
  }
  console.log(readFile("y", "utf8"));
}
async function main(): Promise<void> {
  local();
  nested();
}
// case: fs_encoding_parameter
// expect: in.txt:utf8
import { readFile } from "node:fs/promises";
function load(readFile: (p: string, e: string) => string): string {
  return readFile("in.txt", "utf8");
}
async function main(): Promise<void> {
  console.log(load((p: string, e: string): string => `${p}:${e}`));
}
// case: fs_sync_in_async
// expect: true fish
// The blocking calls work inside async functions.
import { writeFileSync, readFileSync, existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sync-in-async-"));
  const file = join(dir, "sync.txt");
  try {
    writeFileSync(file, "fish");
    console.log(existsSync(file), readFileSync(file, "utf8"));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
// case: fs_sync_unknown_member
// error: 'std:fs' has no export named 'watchFile'
import * as fs from "node:fs";
function main(): void { fs.watchFile("x"); }
// case: fs_read_sync_offset_without_length
// error: no overload of 'readSync' takes (i64, Uint8Array, i64)
import { readSync } from "node:fs";
function main(): void throws IoError {
  let b = new Uint8Array(4);
  readSync(0, b, 1);
}
// case: fs_write_sync_other_encoding
// error: no overload of 'writeSync' takes (i64, "ab", i64, "hex")
import { writeSync } from "node:fs";
function main(): void throws IoError {
  writeSync(1, "ab", 0, "hex");
}
// case: fs_descriptor_block_std_only
// error: '__FileDescriptor' is internal to std
declare function fsh_rt_fd_hold(fd: i64): __FileDescriptor;
function main() {
  const held = unsafe { fsh_rt_fd_hold(1) };
}
// case: fs_readdir_file_types
// expect: a false true false true
// expect: b.txt true false false true
// expect: c false false true true
// expect: a,b.txt,c 3
// A link is an entry of its own kind, not its target's.
import { mkdtempSync, mkdirSync, readdirSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-dirent-");
  writeFileSync(dir + "/b.txt", "hi");
  mkdirSync(dir + "/a");
  symlinkSync("b.txt", dir + "/c");
  let entries = readdirSync(dir, { withFileTypes: true });
  entries.sort((x, y) => (x.name < y.name ? -1 : x.name > y.name ? 1 : 0));
  for (const e of entries) console.log(e.name, e.isFile(), e.isDirectory(), e.isSymbolicLink(), e.parentPath === dir);
  let names = readdirSync(dir);
  names.sort();
  console.log(names.join(","), readdirSync(dir, { withFileTypes: false }).length);
  rmSync(dir, { recursive: true });
}
// case: fs_readdir_recursive
// expect: a,a/b,a/b/c.txt,a/x.txt,link,top.txt
// expect: a/b/c.txt true
// expect: link false true
// expect: 6 a,a/b,a/b/c.txt,a/x.txt,link,top.txt
// expect: 6 true
// A recursive read gives paths relative to the directory, and walks into no link to a directory.
import { mkdtempSync, mkdirSync, readdirSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import * as fsp from "node:fs/promises";
import { readdir } from "node:fs/promises";
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-readdir-");
  mkdirSync(dir + "/a/b", { recursive: true });
  writeFileSync(dir + "/a/b/c.txt", "c");
  writeFileSync(dir + "/a/x.txt", "x");
  writeFileSync(dir + "/top.txt", "t");
  symlinkSync("a", dir + "/link");
  let names = readdirSync(dir, { recursive: true });
  names.sort();
  console.log(names.join(","));
  const entries = readdirSync(dir, { withFileTypes: true, recursive: true });
  for (const e of entries) if (e.name === "c.txt") console.log(e.parentPath.slice((dir.length as i64) + 1) + "/" + e.name, e.isFile());
  for (const e of entries) if (e.name === "link") console.log(e.name, e.isDirectory(), e.isSymbolicLink());
  let viaPromise = await readdir(dir, { recursive: true });
  viaPromise.sort();
  console.log(viaPromise.length, viaPromise.join(","));
  const typed = await fsp.readdir(dir, { withFileTypes: true, recursive: true });
  console.log(typed.length, typed.some((e) => e.name === "b" && e.isDirectory()));
  rmSync(dir, { recursive: true });
}
// case: fs_readdir_file_types_not_literal
// error: 'readdir' takes withFileTypes as a literal, true or false
import { readdir } from "node:fs/promises";
async function main(): Promise<void> throws IoError {
  const typed = process.argv.length > 5;
  const _names = await readdir(".", { withFileTypes: typed });
}
// case: fs_cp_recursive
// expect: ERR_FS_EISDIR Recursive option is required to copy a directory: cp returned EISDIR (<dir>/src is a directory (not copied)) <dir>/src
// expect: a.txt,link,sub b <dir>/src/a.txt 2000000
// expect: a
// expect: ERR_FS_CP_EEXIST Target already exists: cp returned EEXIST (<dir>/out/a.txt already exists) <dir>/out/a.txt
// expect: ERR_FS_CP_EINVAL Invalid src or dest: cp returned EINVAL (cannot copy <dir>/src to a subdirectory of self <dir>/src/sub/inner) <dir>/src/sub/inner
// expect: ERR_FS_CP_EINVAL Invalid src or dest: cp returned EINVAL (src and dest cannot be the same) <dir>/src/
// expect: ERR_FS_CP_DIR_TO_NON_DIR Cannot overwrite non-directory with directory: cp returned ENOTDIR (cannot overwrite non-directory <dir>/out/a.txt with directory <dir>/src) <dir>/out/a.txt
// expect: ERR_FS_CP_NON_DIR_TO_DIR Cannot overwrite directory with non-directory: cp returned EISDIR (cannot overwrite directory <dir>/out/sub with non-directory <dir>/src/a.txt) <dir>/out/sub
// A tree copied with its link and times, an existing file kept without force, and a directory
// never copied into itself.
import { cpSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, readlinkSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
function shown(e: IoError, dir: string): string {
  return e.code + " " + e.message.replaceAll(dir, "<dir>");
}
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-cp-");
  mkdirSync(dir + "/src/sub", { recursive: true });
  writeFileSync(dir + "/src/a.txt", "a");
  writeFileSync(dir + "/src/sub/b.txt", "b");
  symlinkSync("a.txt", dir + "/src/link");
  utimesSync(dir + "/src/a.txt", 1000, 2000);
  try {
    cpSync(dir + "/src", dir + "/out");
  } catch (e) {
    console.log(shown(e, dir));
  }
  cpSync(dir + "/src", dir + "/out", { recursive: true, preserveTimestamps: true });
  let names = readdirSync(dir + "/out");
  names.sort();
  console.log(names.join(","), readFileSync(dir + "/out/sub/b.txt", "utf8"), readlinkSync(dir + "/out/link").replaceAll(dir, "<dir>"), statSync(dir + "/out/a.txt").mtimeMs);
  writeFileSync(dir + "/src/a.txt", "new");
  cpSync(dir + "/src/a.txt", dir + "/out/a.txt", { force: false });
  console.log(readFileSync(dir + "/out/a.txt", "utf8"));
  const attempts: [string, string, boolean][] = [["/src/a.txt", "/out/a.txt", false], ["/src", "/src/sub/inner", true], ["/src", "/src/", true], ["/src", "/out/a.txt", true], ["/src/a.txt", "/out/sub", true]];
  for (const [from, to, recursive] of attempts) {
    try {
      cpSync(dir + from, dir + to, { recursive, force: recursive, errorOnExist: true });
    } catch (e) {
      console.log(shown(e, dir));
    }
  }
  rmSync(dir, { recursive: true });
}
// case: fs_cp_async
// expect: new
// cp is cpSync on the blocking pool, overwriting by default.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { cp } from "node:fs/promises";
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-cp-");
  writeFileSync(dir + "/a.txt", "new");
  writeFileSync(dir + "/b.txt", "old");
  await cp(dir + "/a.txt", dir + "/b.txt");
  console.log(readFileSync(dir + "/b.txt", "utf8"));
  rmSync(dir, { recursive: true });
}
// case: fs_append_sync
// expect: false
// expect: one,two,three,four,five
// appendFileSync makes a missing file, then adds to its end; an encoding of "utf8" is dropped.
import { appendFileSync, existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-append-");
  const p = dir + "/log.txt";
  console.log(existsSync(p));
  appendFileSync(p, "one,");
  appendFileSync(p, "two,", "utf8");
  appendFileSync(p, "three,", { encoding: "utf8" });
  appendFileSync(p, new TextEncoder().encode("four,"));
  appendFileSync(p, "");
  appendFileSync(p, "five");
  console.log(readFileSync(p, "utf8"));
  rmSync(dir, { recursive: true });
}
// case: fs_append_async
// expect: start,one,two
// expect: ENOENT
// appendFile is appendFileSync on the blocking pool.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { appendFile } from "node:fs/promises";
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-append-");
  writeFileSync(dir + "/a.txt", "start,");
  await appendFile(dir + "/a.txt", "one,");
  await appendFile(dir + "/a.txt", "two", "utf8");
  console.log(readFileSync(dir + "/a.txt", "utf8"));
  try {
    await appendFile(dir + "/missing/a.txt", "x");
  } catch (e) {
    console.log(e.code);
  }
  rmSync(dir, { recursive: true });
}
// case: fs_append_encoding_unknown
// error: 'appendFileSync' knows the "utf8" encoding so far, not "latin1"
import { appendFileSync } from "node:fs";
function main(): void throws IoError {
  appendFileSync("x", "y", "latin1");
}
// case: fs_directory_operations
// expect: <dir>/a true
// expect: EEXIST EEXIST: file already exists, mkdir '<dir>/a'
// expect: x
// expect: EEXIST EEXIST: file already exists, copyfile '<dir>/a/b/c/x.txt' -> '<dir>/y.txt'
// expect: false x x.txt
// expect: ERR_FS_EISDIR Path is a directory: rm returned EISDIR (is a directory) <dir>/b
// expect: ENOENT ENOENT: no such file or directory, lstat '<dir>/missing'
// expect: a,z.txt
// expect: false
// A recursive mkdir gives the first directory it made, and nothing when all were there; rm takes
// a directory only with recursive, and a missing path only with force.
import { constants, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
function shown(e: IoError, dir: string): string {
  return e.code + " " + e.message.replaceAll(dir, "<dir>");
}
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-dirops-");
  console.log(mkdirSync(dir + "/a/b/c", { recursive: true })?.replaceAll(dir, "<dir>"), mkdirSync(dir + "/a/b", { recursive: true }) === undefined);
  try {
    mkdirSync(dir + "/a");
  } catch (e) {
    console.log(shown(e, dir));
  }
  writeFileSync(dir + "/a/b/c/x.txt", "x");
  writeFileSync(dir + "/y.txt", "y");
  copyFileSync(dir + "/a/b/c/x.txt", dir + "/y.txt");
  console.log(readFileSync(dir + "/y.txt", "utf8"));
  try {
    copyFileSync(dir + "/a/b/c/x.txt", dir + "/y.txt", constants.COPYFILE_EXCL);
  } catch (e) {
    console.log(shown(e, dir));
  }
  renameSync(dir + "/y.txt", dir + "/z.txt");
  renameSync(dir + "/a/b", dir + "/b");
  console.log(existsSync(dir + "/y.txt"), readFileSync(dir + "/z.txt", "utf8"), readdirSync(dir + "/b/c").join(","));
  for (const path of ["/b", "/missing"]) {
    try {
      rmSync(dir + path);
    } catch (e) {
      console.log(shown(e, dir));
    }
  }
  rmSync(dir + "/missing", { force: true });
  rmSync(dir + "/b", { recursive: true });
  let names = readdirSync(dir);
  names.sort();
  console.log(names.join(","));
  rmSync(dir, { recursive: true });
  console.log(existsSync(dir));
}
// case: fs_rm_deep_tree
// expect: false kept.txt
// expect: EACCES 1
// expect: false
// A removal goes deeper than the directories it holds open and removes a link, not what it leads
// to; one that can't empty a directory stops there with the error.
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-rmdeep-");
  mkdirSync(dir + "/outside");
  writeFileSync(dir + "/outside/kept.txt", "");
  let at = dir + "/tree";
  for (let i = 0; i < 40; i++) {
    mkdirSync(at + "/side" + "/s".repeat(i), { recursive: true });
    writeFileSync(at + "/f", "");
    symlinkSync(dir + "/outside", at + "/link");
    at += "/d";
  }
  rmSync(dir + "/tree/", { recursive: true });
  console.log(existsSync(dir + "/tree"), readdirSync(dir + "/outside").join(","));
  mkdirSync(dir + "/a/b", { recursive: true });
  writeFileSync(dir + "/a/b/f", "");
  chmodSync(dir + "/a/b", 0o555);
  try {
    rmSync(dir + "/a", { recursive: true, force: true });
  } catch (e) {
    console.log(e.code, readdirSync(dir + "/a/b").length);
  }
  chmodSync(dir + "/a/b", 0o755);
  rmSync(dir, { recursive: true });
  console.log(existsSync(dir));
}
// case: fs_rm_swapped_for_link
// expect: 3000
// expect: false
// A directory swapped for a link while a removal empties it leaves the link's target whole.
import { existsSync, mkdirSync, mkdtempSync, readdirSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
function filled(dir: string): void throws IoError {
  mkdirSync(dir, { recursive: true });
  for (let i = 0; i < 3000; i++) writeFileSync(dir + "/" + i, "");
}
function swap(dir: string): void throws IoError {
  const sub = dir + "/tree/sub";
  try {
    while (readdirSync(sub).length > 2900) {}
    renameSync(sub, dir + "/moved");
    symlinkSync(dir + "/outside", sub);
  } catch (e) {
    if (e.code !== "ENOENT") throw e;
  }
}
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-rmswap-");
  filled(dir + "/outside");
  filled(dir + "/tree/sub");
  const tree = dir + "/tree";
  const removing = spawnBlocking(() => {
    try {
      rmSync(tree, { recursive: true });
    } catch (e) {
      console.log(e.message);
    }
  });
  const swapping = spawnBlocking(() => swap(dir));
  await removing;
  await swapping;
  console.log(readdirSync(dir + "/outside").length);
  rmSync(dir, { recursive: true });
  console.log(existsSync(dir));
}
// case: fs_rm_two_removers
// expect: 0 false
// Removers of one deep tree at once each take what another removed as gone, also where the
// directories they hold closed are the ones that went.
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-rmtwo-");
  const tree = dir + "/tree";
  let failed = 0;
  for (let round = 0; round < 60; round++) {
    let at = tree;
    for (let i = 0; i < 60; i++) {
      at += "/d";
      mkdirSync(at, { recursive: true });
      for (let j = 0; j < 4; j++) writeFileSync(at + "/f" + j, "");
    }
    let removers: JoinHandle<boolean>[] = [];
    for (let i = 0; i < 3; i++)
      removers.push(spawnBlocking((): boolean => {
        try {
          rmSync(tree, { recursive: true, force: true });
          return true;
        } catch (e) {
          return false;
        }
      }));
    while (removers.length > 0) {
      const remover = removers.pop()!;
      if (!(await remover)) failed++;
    }
  }
  console.log(failed, existsSync(tree));
  rmSync(dir, { recursive: true });
}
// case: fs_directory_operations_async
// expect: <dir>/a true
// expect: x
// expect: EEXIST
// expect: false x.txt
// expect: ERR_FS_EISDIR
// expect: c,z.txt
// expect: false
// The promise forms are the sync ones on the blocking pool.
import { constants, existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { copyFile, mkdir, readdir, rename, rm } from "node:fs/promises";
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-dirops-");
  const made = await mkdir(dir + "/a/b/c", { recursive: true });
  const again = await mkdir(dir + "/a/b", { recursive: true });
  console.log(made?.replaceAll(dir, "<dir>"), again === undefined);
  writeFileSync(dir + "/x.txt", "x");
  writeFileSync(dir + "/y.txt", "y");
  await copyFile(dir + "/x.txt", dir + "/y.txt");
  console.log(readFileSync(dir + "/y.txt", "utf8"));
  try {
    await copyFile(dir + "/x.txt", dir + "/y.txt", constants.COPYFILE_EXCL);
  } catch (e) {
    console.log(e.code);
  }
  await rename(dir + "/y.txt", dir + "/z.txt");
  await rename(dir + "/x.txt", dir + "/a/b/c/x.txt");
  await rename(dir + "/a/b/c", dir + "/c");
  const listed = await readdir(dir + "/c");
  console.log(existsSync(dir + "/y.txt"), listed.join(","));
  try {
    await rm(dir + "/a");
  } catch (e) {
    console.log(e.code);
  }
  await rm(dir + "/missing", { force: true });
  await rm(dir + "/a", { recursive: true });
  let names = await readdir(dir);
  names.sort();
  console.log(names.join(","));
  await rm(dir, { recursive: true });
  console.log(existsSync(dir));
}
// case: fs_readdir_file_types_missing
// expect: ENOENT
import { readdirSync } from "node:fs";
function main() {
  try {
    readdirSync("/fish-no-such-dir", { withFileTypes: true });
  } catch (e) {
    console.log(e.code);
  }
}
// case: fs_read_descriptor
// expect: ab 0
import { openSync, readFileSync, writeFileSync, mkdtempSync, rmSync } from "node:fs";
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-fd-");
  writeFileSync(dir + "/in.txt", "ab");
  const fd = openSync(dir + "/in.txt");
  console.log(readFileSync(fd, "utf8"), readFileSync(fd).length);
  rmSync(dir, { recursive: true });
}
// case: fs_stat_fields
// expect: 1 2 true true true
// expect: 1000000 2000000 1970-01-01T00:33:20.000Z true true
// expect: true true true
import { closeSync, fstatSync, linkSync, mkdtempSync, openSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
function same(a: { dev: u64; ino: u64 }, b: { dev: u64; ino: u64 }): boolean {
  return a.dev === b.dev && a.ino === b.ino;
}
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-stat-");
  writeFileSync(dir + "/f", "hi");
  writeFileSync(dir + "/g", "hi");
  const one = statSync(dir + "/f").nlink;
  linkSync(dir + "/f", dir + "/h");
  const s = statSync(dir + "/f");
  console.log(one, s.nlink, same(statSync(dir + "/f"), statSync(dir + "/h")), !same(statSync(dir + "/f"), statSync(dir + "/g")), s.dev === statSync(dir).dev);
  utimesSync(dir + "/f", 1000, 2000);
  const t = statSync(dir + "/f");
  console.log(t.atimeMs, t.mtimeMs, t.mtime.toISOString(), t.ctimeMs > t.mtimeMs, t.birthtimeMs >= 0);
  const fd = openSync(dir + "/f");
  const u = fstatSync(fd);
  console.log(same(fstatSync(fd), statSync(dir + "/f")), u.uid === t.uid && u.gid === t.gid, u.mtimeMs === t.mtimeMs && u.atimeMs === t.atimeMs && u.ctimeMs === t.ctimeMs && u.birthtimeMs === t.birthtimeMs);
  closeSync(fd);
  rmSync(dir, { recursive: true });
}
// case: fs_stat_throw_if_no_entry
// expect: true true
// expect: true true
// expect: ENOENT ENOTDIR
// expect: true
import { lstatSync, mkdtempSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-stat-");
  writeFileSync(dir + "/f", "hi");
  symlinkSync("missing", dir + "/ln");
  console.log(statSync(dir + "/none", { throwIfNoEntry: false }) === undefined, statSync(dir + "/f/x", { throwIfNoEntry: false }) === undefined);
  console.log(statSync(dir + "/f", { throwIfNoEntry: false })?.isFile() ?? false, lstatSync(dir + "/ln", { throwIfNoEntry: false })?.isSymbolicLink() ?? false);
  let codes: string[] = [];
  for (const p of [dir + "/none", dir + "/f/x"]) {
    try {
      statSync(p, { throwIfNoEntry: true });
    } catch (e) {
      codes.push(e.code);
    }
  }
  console.log(codes.join(" "));
  console.log(statSync(dir + "/ln", { throwIfNoEntry: false }) === undefined);
  rmSync(dir, { recursive: true });
}
// case: fs_open_flags
// expect: ELOOP
// expect: hello
import { closeSync, constants, mkdtempSync, openSync, readFileSync, rmSync, symlinkSync, writeSync } from "node:fs";
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-flags-");
  symlinkSync("target", dir + "/ln");
  try {
    openSync(dir + "/ln", constants.O_WRONLY | constants.O_NOFOLLOW);
  } catch (e) {
    console.log(e.code);
  }
  const fd = openSync(dir + "/f", constants.O_RDWR | constants.O_CREAT | constants.O_EXCL | constants.O_TRUNC | constants.O_APPEND | constants.O_SYNC);
  writeSync(fd, "hello");
  closeSync(fd);
  const r = openSync(dir + "/f", constants.O_RDONLY);
  console.log(readFileSync(r, "utf8"));
  closeSync(r);
  rmSync(dir, { recursive: true });
}
// case: fs_fsync
// expect: synced hello
// expect: EBADF fsync
// expect: EBADF fdatasync
import { closeSync, fdatasyncSync, fsyncSync, mkdtempSync, openSync, readFileSync, rmSync, writeSync } from "node:fs";
function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-fsync-");
  const fd = openSync(dir + "/f", "w");
  writeSync(fd, "hello");
  fsyncSync(fd);
  fdatasyncSync(fd);
  closeSync(fd);
  console.log("synced", readFileSync(dir + "/f", "utf8"));
  try { fsyncSync(fd); } catch (e) { console.log(e.code, e.syscall); }
  try { fdatasyncSync(fd); } catch (e) { console.log(e.code, e.syscall); }
  rmSync(dir, { recursive: true });
}
// case: fs_handle_read_overflow_release
// mode: release
// expect: overflow: ERR_OUT_OF_RANGE
// expect: past: ERR_OUT_OF_RANGE
// expect: min: ERR_OUT_OF_RANGE
// expect: ok: 5 hello
// FileHandle.read must not overflow offset + length in release builds (F-2393).
import { open } from "node:fs/promises";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-f2393-"));
  const file = join(dir, "data.txt");
  writeFileSync(file, "hello world from fish");
  const fh = await open(file, "r");
  let buf: u8[] = new Array(16).fill(0 as u8);
  try {
    const _r = await fh.read(buf, 1, 9223372036854775807, 0);
    console.log("overflow: allowed");
  } catch (e) {
    console.log("overflow:", e.code);
  }
  try {
    const _r = await fh.read(buf, 100, 1, 0);
    console.log("past: allowed");
  } catch (e) {
    console.log("past:", e.code);
  }
  try {
    const _r = await fh.read(buf, -9223372036854775807 - 1, null, 0);
    console.log("min: allowed");
  } catch (e) {
    console.log("min:", e.code);
  }
  const got = await fh.read(buf, 0, 5, 0);
  console.log("ok:", got.bytesRead, new TextDecoder().decode(buf.slice(0, got.bytesRead)));
  await fh.close();
  rmSync(dir, { recursive: true });
}
// case: fs_handle_whole_file_methods
// expect: 11 hello world
// expect: rest: world
// expect: lines: one|two||three
// expect: stream: 15 0
// A handle's whole-file reads start at its own position, and a line keeps no "\r\n".
import { open } from "node:fs/promises";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const file = join(dir, "data.txt");
  const w = await open(file, "w");
  await w.writeFile("hello world");
  await w.datasync();
  await w.close();
  const r = await open(file);
  const all = await r.readFile();
  console.log(all.length, new TextDecoder().decode(all));
  await r.close();
  const p = await open(file);
  let head: u8[] = new Array(6).fill(0 as u8);
  const _got = await p.read(head, 0, 6, null);
  const rest = await p.readFile();
  console.log("rest:", new TextDecoder().decode(rest));
  await p.close();
  writeFileSync(file, "one\r\ntwo\n\nthree");
  const l = await open(file);
  let lines: string[] = [];
  for await (const line of l.readLines()) lines.push(line);
  console.log("lines:", lines.join("|"));
  await l.close();
  const s = await open(file);
  let size = 0;
  let empty = 0;
  for await (const chunk of s.readableWebStream()) size += chunk.length as i64;
  for await (const chunk of s.readableWebStream()) empty += chunk.length as i64;
  console.log("stream:", size, empty);
  await s.close();
  rmSync(dir, { recursive: true });
}
// case: fs_detached_pool_job_at_shutdown
// expect: exiting
// Detached async file pool jobs in flight at shutdown must not UAF fsh_injected.ring (F-2493).
import { readFile } from "node:fs/promises";

async function reader(): Promise<i64> {
  let n: i64 = 0;
  for (let i = 0; i < 8; i++) {
    try {
      const data = await readFile("/dev/null");
      n += data.length as i64;
    } catch (_e) {
      return n;
    }
  }
  return n;
}

async function main() {
  for (let i = 0; i < 16; i++) {
    const _h = spawn(reader());
  }
  await yieldNow();
  console.log("exiting");
}
// case: fs_mkdtemp_disposable_sync
// expect: true
// expect: false
// expect: false
// expect: ENOENT: no such file or directory, mkdtemp '/nonexistent-fish-dir/x-XXXXXX'
import { existsSync, mkdtempDisposableSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
function main(): void throws IoError {
  let kept = "";
  {
    using dir = mkdtempDisposableSync(join(tmpdir(), "fish-temp-"));
    writeFileSync(join(dir.path, "a.txt"), "hi");
    kept = dir.path;
    console.log(existsSync(join(kept, "a.txt")));
  }
  console.log(existsSync(kept));
  let again = mkdtempDisposableSync(join(tmpdir(), "fish-temp-"));
  again.remove();
  again.remove();
  console.log(existsSync(again.path));
  try {
    mkdtempDisposableSync("/nonexistent-fish-dir/x-");
  } catch (e) {
    console.log(e.message);
  }
}
// case: fs_temp_file
// expect: true true true
// expect: false
// expect: 0o600
// expect: ENOENT
import { existsSync, statSync, tempFile } from "node:fs";
import { tmpdir } from "node:os";
import { dirname } from "node:path";
function main(): void throws IoError {
  let kept = "";
  {
    using f = tempFile({ prefix: "fish-", suffix: ".fsh" });
    kept = f.path;
    console.log(f.path.endsWith(".fsh"), dirname(f.path) === tmpdir(), statSync(f.path).size === 0);
  }
  console.log(existsSync(kept));
  using g = tempFile();
  console.log(`0o${(statSync(g.path).mode & 0o777).toString(8)}`);
  try {
    tempFile({ dir: "/nonexistent-fish-dir" });
  } catch (e) {
    console.log(e.code);
  }
}
// case: fs_mkdtemp_disposable_async
// expect: true
// expect: false
// expect: false
// expect: true
import { existsSync } from "node:fs";
import { mkdtemp, mkdtempDisposable } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
async function main(): Promise<void> throws IoError {
  let kept = "";
  {
    await using dir = await mkdtempDisposable(join(tmpdir(), "fish-temp-"));
    kept = dir.path;
    console.log(existsSync(kept));
  }
  console.log(existsSync(kept));
  {
    const dropped = await mkdtempDisposable(join(tmpdir(), "fish-temp-"));
    kept = dropped.path;
  }
  console.log(existsSync(kept));
  const plain = await mkdtemp(join(tmpdir(), "fish-temp-"));
  console.log(existsSync(plain));
}
// case: fs_glob
// expect: ["src/a/b/o.fsh","src/a/n.fsh","src/m.fsh"]
// expect: ["src","src/a","src/a/b","src/a/b/o.fsh","src/a/n.fsh","src/m.fsh","src/x.ts"]
// expect: ["src/a/b/o.fsh","src/a/n.fsh","src/m.fsh","top.fsh"]
// expect: ["src/m.fsh","top.fsh"]
// expect: ["src/a","src/m.fsh","src/x.ts"]
// expect: ["src/.hid/p.fsh"]
// expect: ["src/.hid/p.fsh","src/a/n.fsh"]
// expect: []
// expect: ["m.fsh"]
// expect: ["src/m.fsh"]
// expect: true
import { mkdirSync, writeFileSync } from "node:fs";
import { glob, mkdtempDisposable } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
async function found(pattern: string | string[], options: { cwd?: string; exclude?: string[] }): Promise<string[]> {
  let paths: string[] = [];
  for await (const p of glob(pattern, options)) paths.push(p);
  paths.sort();
  return paths;
}
async function main(): Promise<void> throws IoError {
  await using dir = await mkdtempDisposable(join(tmpdir(), "fish-glob-"));
  const cwd = dir.path.clone();
  for (const d of ["src/a/b", "src/.hid", "node_modules/x"]) mkdirSync(join(cwd, d), { recursive: true });
  for (const f of ["src/m.fsh", "src/a/n.fsh", "src/a/b/o.fsh", "src/.hid/p.fsh", "src/x.ts", "node_modules/x/q.fsh", "top.fsh"]) writeFileSync(join(cwd, f), "");
  console.log(JSON.stringify(await found("src/**/*.fsh", { cwd })));
  console.log(JSON.stringify(await found("src/**", { cwd })));
  console.log(JSON.stringify(await found("**/*.fsh", { cwd, exclude: ["node_modules"] })));
  console.log(JSON.stringify(await found(["*.fsh", "src/*.fsh", "top.fsh"], { cwd })));
  console.log(JSON.stringify(await found("src/*", { cwd })));
  console.log(JSON.stringify(await found("src/.hid/*", { cwd })));
  console.log(JSON.stringify(await found("src/{a,.hid}/*.fsh", { cwd })));
  console.log(JSON.stringify(await found("nope/*", { cwd })));
  console.log(JSON.stringify(await found("*.fsh", { cwd: join(cwd, "src") })));
  console.log(JSON.stringify(await found("./src/*.fsh", { cwd })));
  const absolute = await found(join(cwd, "src/*.fsh"), {});
  console.log(absolute.length === 1 && absolute[0] === join(cwd, "src/m.fsh"));
}
// case: fs_write_file_atomic_sync
// expect: one 644
// expect: hi 640
// expect: 600
// expect: true through
// expect: ENOENT
// expect: EISDIR
// expect: a.txt,d,link
import { chmodSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileAtomicSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-atomic-"));
  const file = join(dir, "a.txt");
  writeFileAtomicSync(file, "one", { mode: 0o644 });
  console.log(new TextDecoder().decode(readFileSync(file)), (statSync(file).mode & 0o777).toString(8));
  chmodSync(file, 0o640);
  writeFileAtomicSync(file, [104 as u8, 105 as u8]);
  console.log(new TextDecoder().decode(readFileSync(file)), (statSync(file).mode & 0o777).toString(8));
  writeFileAtomicSync(file, "m", { mode: 0o600 });
  console.log((statSync(file).mode & 0o777).toString(8));
  const link = join(dir, "link");
  symlinkSync(file, link);
  writeFileAtomicSync(link, "through");
  console.log(lstatSync(link).isSymbolicLink(), new TextDecoder().decode(readFileSync(file)));
  try {
    writeFileAtomicSync(join(dir, "nope", "x"), "x");
  } catch (e) {
    console.log(e.code);
  }
  mkdirSync(join(dir, "d"));
  try {
    writeFileAtomicSync(join(dir, "d"), "x");
  } catch (e) {
    console.log(e.code);
  }
  let names = readdirSync(dir);
  names.sort();
  console.log(names.join(","));
  rmSync(dir, { recursive: true, force: true });
}
// case: fs_write_file_atomic_async
// expect: async
import { mkdtempDisposable, readFileText, writeFileAtomic } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
async function main(): Promise<void> throws IoError {
  await using dir = await mkdtempDisposable(join(tmpdir(), "fish-atomic-"));
  const file = join(dir.path, "a.txt");
  await writeFileAtomic(file, "first");
  await writeFileAtomic(file, "async");
  const text = await readFileText(file);
  console.log(text);
}
// case: fs_lock_file_sync
// expect: true true
// expect: EAGAIN EAGAIN
// expect: free
// expect: shared free EAGAIN
// expect: released free
// expect: ENOENT
import { existsSync, lockFileSync, mkdtempDisposableSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
function tryLock(path: string, shared: boolean): string {
  try {
    let lock = lockFileSync(path, { shared, wait: false });
    lock.release();
    return "free";
  } catch (e) {
    return e.code;
  }
}
function main(): void throws IoError {
  using dir = mkdtempDisposableSync(join(tmpdir(), "fish-lock-"));
  const path = join(dir.path, "app.lock");
  {
    using held = lockFileSync(path);
    console.log(existsSync(path), held.path === path);
    console.log(tryLock(path, false), tryLock(path, true));
  }
  console.log(tryLock(path, false));
  {
    using a = lockFileSync(path, { shared: true });
    using b = lockFileSync(path, { shared: true });
    console.log("shared", tryLock(path, true), tryLock(path, false));
  }
  let lock = lockFileSync(path);
  lock.release();
  lock.release();
  console.log("released", tryLock(path, false));
  try {
    lockFileSync(join(dir.path, "missing", "x.lock"));
  } catch (e) {
    console.log(e.code);
  }
}
// case: fs_lock_file_async
// expect: held EAGAIN
// expect: waited EAGAIN
// expect: free
import { lockFileSync } from "std:fs";
import { lockFile, mkdtempDisposable } from "std:fs/promises";
import { tmpdir } from "std:os";
import { join } from "std:path";
function delay(ms: i64): Promise<void> { return new Promise((resolve) => { setTimeout(resolve, ms); }); }
function tryLock(path: string): string {
  try {
    let lock = lockFileSync(path, { wait: false });
    lock.release();
    return "free";
  } catch (e) {
    return e.code;
  }
}
async function main(): Promise<void> throws IoError {
  await using dir = await mkdtempDisposable(join(tmpdir(), "fish-lock-"));
  const path = join(dir.path, "app.lock");
  let first = await lockFile(path);
  const waiting = lockFile(path);
  await delay(50);
  console.log("held", tryLock(path));
  first.release();
  {
    using second = await waiting;
    console.log("waited", tryLock(path));
  }
  console.log(tryLock(path));
}
// case: fs_handle_read_that_lost_a_race
// expect: dropped
// expect: 0123
// expect: dropped
// expect: 456789
// A read at the file's own position that is dropped while it waits leaves the position where it was.
import { open, type FileHandle } from "node:fs/promises";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function late(): Promise<string> {
  return "dropped";
}

async function some(f: Ref<FileHandle>): Promise<string> throws IoError {
  let b = new Uint8Array(4);
  const r = await f.read(b);
  return new TextDecoder().decode(b.slice(0, r.bytesRead));
}

async function rest(f: Ref<FileHandle>): Promise<string> throws IoError {
  const all = await f.readFile();
  return new TextDecoder().decode(all);
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const file = join(dir, "ten.txt");
  writeFileSync(file, "0123456789");
  const f = await open(file);
  const first = await Promise.race([some(f), late()]);
  console.log(first);
  await sleep(30);
  const again = await some(f);
  console.log(again);
  const whole = await Promise.race([rest(f), late()]);
  console.log(whole);
  await sleep(30);
  const left = await rest(f);
  console.log(left);
  rmSync(dir, { recursive: true });
}
// case: fs_handle_pipe_read_that_lost_a_race
// expect: dropped
// expect: 0123
// expect: 4567
// What a dropped read of a pipe took goes to the next one, and a waiting read holds up no write.
import { open, type FileHandle } from "node:fs/promises";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function late(): Promise<string> {
  await sleep(20);
  return "dropped";
}

async function some(f: Ref<FileHandle>): Promise<string> throws IoError {
  let b = new Uint8Array(4);
  const r = await f.read(b);
  return new TextDecoder().decode(b.slice(0, r.bytesRead));
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const path = join(dir, "pipe");
  Bun.spawnSync(["mkfifo", path]);
  const f = await open(path, "r+");
  const first = await Promise.race([some(f), late()]);
  console.log(first);
  await f.write("01234567");
  await sleep(30);
  const a = await some(f);
  console.log(a);
  const b = await some(f);
  console.log(b);
  rmSync(dir, { recursive: true });
}
// case: fs_handle_many_overlapping_writes
// expect: 10000 true
// More writes under way on one handle than there are threads to make them all end, each whole.
import { open, type FileHandle } from "node:fs/promises";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function write(
  file: shared<{ f: FileHandle }>,
  line: string,
): Promise<void> {
  try {
    await file.f.write(line);
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const path = join(dir, "log");
  const file = shared({ f: await open(path, "w") });
  let writing: JoinHandle<void>[] = [];
  for (let i = 1000; i < 2000; i++)
    writing.push(spawn(write(file.clone(), `line ${i}\n`)));
  while (writing.length > 0) await writing.pop()!;
  const text = readFileSync(path, "utf8");
  let lines = text.split("\n");
  lines.pop();
  lines.sort();
  console.log(
    text.length,
    lines.every((l, i) => l === `line ${1000 + (i as i64)}`),
  );
  rmSync(dir, { recursive: true });
}
// case: fs_handle_overlapping_writes_simulated
// mode: sim
// env: FISH_SIM_SEED=3
// expect: aaaabbbbcccc
// The simulation makes blocking calls on one thread in any order, and writes still land in theirs.
import { open, type FileHandle } from "node:fs/promises";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const path = join(dir, "out");
  const f = await open(path, "w");
  await Promise.all([f.write("aaaa"), f.write("bbbb"), f.write("cccc")]);
  await f.close();
  console.log(readFileSync(path, "utf8"));
  rmSync(dir, { recursive: true });
}
// case: fs_handle_two_readers_of_a_pipe
// expect: one
// expect: rest
// expect: hung 0
// Bytes a reader of a pipe leaves go to a read already waiting, and two reads split a message.
import { open, type FileHandle } from "node:fs/promises";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

type Pipe = shared<{ f: FileHandle }>;

async function some(p: Pipe, n: i64): Promise<string> {
  try {
    let b: u8[] = new Array(n).fill(0 as u8);
    const r = await p.f.read(b);
    return new TextDecoder().decode(b.slice(0, r.bytesRead));
  } catch (e) {
    return e.message;
  }
}

async function late(): Promise<string> {
  await sleep(5000);
  return "hung";
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const path = join(dir, "pipe");
  Bun.spawnSync(["mkfifo", path]);
  const p: Pipe = shared({ f: await open(path, "r+") });
  await p.f.write("one\nrest");
  let waiting: JoinHandle<string>[] = [];
  for await (const line of p.f.readLines()) {
    console.log(line);
    waiting.push(spawn(some(p.clone(), 20)));
    await sleep(30);
    break;
  }
  const rest = await Promise.race([waiting.pop()!, late()]);
  console.log(rest);
  let hung = 0;
  for (let k = 0; k < 500 && hung === 0; k++) {
    const a = spawn(some(p.clone(), 4));
    const b = spawn(some(p.clone(), 4));
    await p.f.write("aaaabbbb");
    const x = await Promise.race([a, late()]);
    const y = await Promise.race([b, late()]);
    if (x + y !== "aaaabbbb" && x + y !== "bbbbaaaa") hung++;
  }
  console.log("hung", hung);
  rmSync(dir, { recursive: true });
}
// case: fs_handle_close_waits_for_writes
// expect: short 0
// close() ends after the writes asked for before it, though their callers have gone.
import { open, type FileHandle } from "node:fs/promises";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function late(): Promise<void> {
  await yieldNow();
}

async function write(
  f: Ref<FileHandle>,
  s: string,
): Promise<void> throws IoError {
  await f.write(s);
}

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const path = join(dir, "log");
  let short = 0;
  for (let k = 0; k < 50; k++) {
    const f = await open(path, "w");
    let want = "";
    for (let i = 0; i < 20; i++) {
      const row = `row ${i}\n`;
      want += row;
      await Promise.race([write(f, row), late()]);
    }
    await f.close();
    if (readFileSync(path, "utf8") !== want) short++;
  }
  console.log("short", short);
  rmSync(dir, { recursive: true });
}
// case: fs_handle_lines_left_early
// expect: one
// expect: two
// expect: [three|four]
// A loop over a handle's lines that is left early leaves the file after the last line it gave.
import { open } from "node:fs/promises";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-handle-"));
  const file = join(dir, "lines.txt");
  writeFileSync(file, "one\ntwo\r\nthree\nfour");
  const f = await open(file);
  for await (const line of f.readLines()) {
    console.log(line);
    if (line === "two") break;
  }
  let rest: string[] = [];
  for await (const line of f.readLines()) rest.push(line);
  console.log(`[${rest.join("|")}]`);
  rmSync(dir, { recursive: true });
}
