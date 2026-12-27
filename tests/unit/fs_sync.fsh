// The std `fs` module's blocking calls against node's: the same calls
// in a directory of their own, output compared.
import { spawnSync } from "std:child_process";
import {
  chmodSync,
  lstatSync,
  mkdirSync,
  realpathSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import {
  built,
  onSystem,
  ranFor,
  reference,
  removed,
  same,
  scratch,
  text,
} from "./support.fsh";

// What `setup` makes in a directory: a directory with its parents, a file and its text, a symlink
// from its target, or a file read-only.
type Made =
  | { dir: string }
  | { file: string; text: string }
  | { link: string; target: string }
  | { readOnly: string };

function setup(dir: string, made: Ref<Made[]>): void {
  try {
    for (const m of made) {
      if ("dir" in m) mkdirSync(join(dir, m.dir), { recursive: true });
      else if ("file" in m) writeFileSync(join(dir, m.file), m.text);
      else if ("link" in m) symlinkSync(m.target, join(dir, m.link));
      else chmodSync(join(dir, m.readOnly), 0o444);
    }
  } catch (e) {
    assert(false, `can't set up ${dir}: ${e.message}`);
  }
}

function made(dir: string): void {
  try {
    mkdirSync(dir);
  } catch (e) {
    assert(false, e.message);
  }
}

function real(dir: string): string {
  try {
    return realpathSync(dir);
  } catch (e) {
    assert(false, e.message);
    return dir;
  }
}

// `made` is set up in both directories first; absolute paths print as `<dir>`. Gives the two
// directories, the Fish program's then node's, under `tmp`.
function compare(
  tmp: string,
  name: string,
  imports: string,
  body: string,
  setups: Ref<Made[]>,
  nodeBody: string,
): [string, string] {
  const fishDir = join(tmp, `${name}-fish`);
  const nodeDir = join(tmp, `${name}-node`);
  made(fishDir);
  made(nodeDir);
  setup(fishDir, setups);
  setup(nodeDir, setups);
  // A body that awaits runs in an async main, as node's runs in an async arrow.
  const async = body.includes("await ");
  const out = built(
    tmp,
    name,
    `${imports}\n${async ? "async " : ""}function main(): ${async ? "Promise<void>" : "void"} throws IoError {${body}\n}\n`,
  );
  const fish = spawnSync("env", ["FISH_LEAKS=1", out], { cwd: fishDir });
  const script = `const fs = require("node:fs"); const { readFileSync, writeFileSync, existsSync, statSync, lstatSync, readdirSync, realpathSync, mkdtempSync, rmSync, symlinkSync, mkdirSync, renameSync, copyFileSync, unlinkSync, accessSync, utimesSync, lutimesSync, chmodSync, readlinkSync, linkSync, constants, openSync, readSync, writeSync, closeSync, fstatSync, ftruncateSync, fchmodSync, fsyncSync } = fs; const fsp = require("node:fs/promises"); const { access, utimes, lutimes, chmod, symlink, readlink, link, realpath, open } = fsp; (${async ? "async " : ""}() => {${nodeBody}\n})();`;
  // Node's directory is a new one each run, so its answer is recorded with a name in its place,
  // and for each system, since what a file call gives differs between them.
  const node = reference(onSystem(`fs_sync-${name}`), script, () => {
    const got = ranFor("node", ["-e", script], nodeDir);
    return {
      status: got.status,
      stdout: got.stdout.replaceAll(real(nodeDir), "<dir>"),
      stderr: got.stderr.replaceAll(real(nodeDir), "<dir>"),
    };
  });
  same(text(fish.stderr), "", `${name}'s stderr`);
  same(node.stderr, "", "node's stderr");
  same(
    text(fish.stdout).replaceAll(real(fishDir), "<dir>"),
    node.stdout,
    `${name}'s output`,
  );
  return [fishDir, nodeDir];
}

function rwImports(): string {
  return `import { readFileSync, writeFileSync, existsSync } from "node:fs";
import * as fs from "fs";`;
}

function rwBody(): string {
  return `
  writeFileSync("a.txt", "héllo\\nworld");
  const bytes = readFileSync("a.txt");
  const text = readFileSync("a.txt", "utf8");
  const again = fs.readFileSync("a.txt", { encoding: "utf8" });
  console.log(bytes.length, text, again === text);
  fs.writeFileSync("b.dat", new TextEncoder().encode("bytes"));
  console.log(readFileSync("b.dat", "utf-8"), existsSync("b.dat"), existsSync("."), existsSync("nope"), existsSync(""));
  for (const p of ["missing.txt", ".", "a.txt/nested"]) {
    try {
      readFileSync(p);
      console.log("read", p);
    } catch (e) {
      console.log(e.message, e.code, e.syscall);
    }
  }
  try {
    writeFileSync("no/such/dir/x.txt", "x");
  } catch (e) {
    console.log(e.message, e.code, e.syscall);
  }`;
}

function metaImports(): string {
  return `import { writeFileSync, existsSync, statSync, lstatSync, readdirSync, realpathSync, mkdtempSync, rmSync } from "node:fs";`;
}

function metaBody(): string {
  return `
  const s = statSync("d/f.txt");
  console.log(s.size, s.mode, s.isFile(), s.isDirectory(), s.isSymbolicLink(), s.mtimeMs > 0);
  const d = statSync("d");
  console.log(d.isDirectory(), d.mode, lstatSync("ln").isSymbolicLink(), statSync("ln").isFile(), lstatSync("d/f.txt").isSymbolicLink());
  console.log(readdirSync("."), readdirSync("d"));
  console.log(realpathSync("ln"), realpathSync("d/../d/f.txt"));
  const t = mkdtempSync("tmp-");
  console.log(t.length, t.startsWith("tmp-"), statSync(t).isDirectory());
  writeFileSync(t + "/inner.txt", "x");
  rmSync(t, { recursive: true });
  rmSync("missing", { force: true });
  rmSync("d/f.txt");
  console.log(existsSync(t), existsSync("d/f.txt"), readdirSync("."));
  for (const p of ["missing", "d/missing/x"]) {
    try { statSync(p); } catch (e) { console.log(e.message, e.code, e.syscall); }
    try { lstatSync(p); } catch (e) { console.log(e.message, e.code, e.syscall); }
    try { readdirSync(p); } catch (e) { console.log(e.message, e.code, e.syscall); }
    try { realpathSync(p); } catch (e) { console.log(e.message, e.code, e.syscall); }
    try { rmSync(p); } catch (e) { console.log(e.message, e.code, e.syscall); }
  }
  try { readdirSync("ln"); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { mkdtempSync("nope/x-"); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { rmSync("d"); } catch (e) { console.log(e.message, e.code, e.syscall); }`;
}

function realpathImports(): string {
  return `import { realpathSync } from "node:fs";`;
}

function realpathBody(): string {
  return `
  console.log(realpathSync(""), realpathSync("lnd/.."));
  for (const p of ["dangling", "dangling/x", "lnd/missing", "lnd/../missing", "real/../nope", "loop1", "loop1/x"]) {
    try { realpathSync(p); } catch (e) { console.log(e.message, e.code, e.syscall); }
  }`;
}

function mkdirImports(): string {
  return `import { mkdirSync, statSync, realpathSync } from "node:fs";`;
}

function mkdirBody(): string {
  return `
  console.log(mkdirSync("a") === undefined, mkdirSync("x/y/z", { recursive: true }), mkdirSync("x/y", { recursive: true }) === undefined);
  console.log(mkdirSync("p/q/", { recursive: true }), mkdirSync("r/./s/../t", { recursive: true }), statSync("r/s/../t").isDirectory());
  console.log(mkdirSync(realpathSync(".") + "/abs/b", { recursive: true }));
  mkdirSync("m1", { mode: 0o700 });
  mkdirSync("m2", 0o750);
  console.log(statSync("m1").mode & 0o777, statSync("m2").mode & 0o777);
  const cases: [string, boolean][] = [["a", false], ["f", false], ["x/missing/y", false], ["f", true], ["f/q/r", true], ["", false], ["", true]];
  for (const [p, recursive] of cases) {
    try { mkdirSync(p, { recursive }); } catch (e) { console.log(e.message, e.code, e.syscall, e.path === p); }
  }`;
}

function moveImports(): string {
  return `import { readFileSync, writeFileSync, statSync, lstatSync, existsSync, readdirSync, renameSync, copyFileSync, unlinkSync, constants } from "node:fs";
import * as fs from "fs";`;
}

function moveBody(): string {
  return `
  renameSync("f", "a/g");
  renameSync("a/g", "f");
  copyFileSync("f", "c");
  writeFileSync("c2", "long text here");
  fs.copyFileSync("f", "c2");
  copyFileSync("f", "c3", constants.COPYFILE_EXCL);
  copyFileSync("f", "c4", fs.constants.COPYFILE_FICLONE);
  copyFileSync("f", "f");
  copyFileSync("lf", "cl");
  writeFileSync("c9", "old old");
  copyFileSync("f", "c9", constants.COPYFILE_FICLONE);
  copyFileSync("lf", "cl2", constants.COPYFILE_FICLONE);
  copyFileSync("f", "dl");
  console.log(readFileSync("c9", "utf8"), lstatSync("cl2").isSymbolicLink(), lstatSync("dl").isSymbolicLink(), readFileSync("made", "utf8"), statSync("c").mtimeMs === statSync("f").mtimeMs);
  console.log(readFileSync("c", "utf8"), readFileSync("c2", "utf8"), readFileSync("c3", "utf8"), readFileSync("f", "utf8"));
  console.log(statSync("c").mode === statSync("f").mode, lstatSync("cl").isSymbolicLink());
  unlinkSync("c");
  unlinkSync("ln");
  console.log(existsSync("c"), readdirSync("."));
  const pairs: [string, string][] = [["nope", "a/h"], ["a/missing", "zz/g"], ["md", "x"]];
  for (const [from, to] of pairs) {
    try { renameSync(from, to); } catch (e) { console.log(e.message, e.code, e.syscall, e.path ?? "none"); }
  }
  const copies: [string, string, i64][] = [["f", "c3", 1], ["nope", "c5", 0], ["a", "c6", 0], ["f", "a", 0], ["f", "zz/c", 0], ["f", "c7", 8], ["f", "c8", 4]];
  for (const [from, to, mode] of copies) {
    // A mode out of range is node's RangeError, with no system call; Fish's IoError gives "".
    try { copyFileSync(from, to, mode); } catch (e) { console.log(e.message, e.code, e.code === "ERR_OUT_OF_RANGE" ? "-" : e.syscall, e.path ?? "none"); }
  }
  for (const p of ["c", "a", "f/x"]) {
    try { unlinkSync(p); } catch (e) { console.log(e.message, e.code, e.syscall, e.path ?? "none"); }
  }
  console.log(readdirSync("."));`;
}

function fdImports(): string {
  return `import { readFileSync, writeFileSync, statSync, openSync, readSync, writeSync, closeSync, fstatSync, ftruncateSync, fchmodSync, fsyncSync } from "node:fs";
import * as fs from "fs";`;
}

function fdBody(): string {
  return `
  const text = new TextDecoder();
  const fd = openSync("f", "r+");
  let b = new Uint8Array(4);
  console.log(readSync(fd, b, 0, 4, 0), text.decode(b), readSync(fd, b), readSync(fd, b, 1, 3), text.decode(b));
  console.log(readSync(fd, b, 0, 4, -1), readSync(fd, b, 0, 4, null), readSync(fd, b, 0, 0), readSync(fd, b, 4, 0), readSync(fd, b, 0, 2, 100));
  console.log(writeSync(fd, "XY", 0), writeSync(fd, "Zé"), writeSync(fd, b, 1, 2, 12), fs.writeSync(fd, b, 3), writeSync(fd, ""), writeSync(fd, "ab", -2, "utf8"));
  console.log(readFileSync("f", "utf8"));
  const s = fstatSync(fd);
  console.log(s.size, s.isFile(), s.isDirectory(), s.mode === statSync("f").mode, s.mtimeMs === statSync("f").mtimeMs);
  ftruncateSync(fd, 3);
  console.log(readFileSync("f", "utf8"));
  ftruncateSync(fd, -5);
  fchmodSync(fd, 0o600);
  fsyncSync(fd);
  console.log(statSync("f").size, statSync("f").mode & 0o777);
  closeSync(fd);
  let empty = new Uint8Array(0);
  const reads: [i64, i64, i64 | null][] = [[-1, 2, null], [0, -1, null], [3, 2, null], [0, 2, -2], [0, 2, 9007199254740992], [0, 5, null]];
  const g = openSync("g", "r");
  for (const [offset, length, position] of reads) {
    try { readSync(g, b, offset, length, position); } catch (e) { console.log(e.message, e.code); }
  }
  try { readSync(g, empty, 0, 1); } catch (e) { console.log(e.message, e.code); }
  console.log(readSync(g, empty));
  const writes: [i64, i64][] = [[-1, 0], [5, 0], [0, -1], [0, 5], [1, 4]];
  for (const [offset, length] of writes) {
    try { writeSync(g, b, offset, length); } catch (e) { console.log(e.message, e.code); }
  }
  try { writeSync(g, "x"); } catch (e) { console.log(e.message, e.code, e.syscall, e.path ?? "none"); }
  closeSync(g);
  try { readSync(g, b); } catch (e) { console.log(e.message, e.code, e.syscall, e.path ?? "none"); }
  try { writeSync(g, b); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { fstatSync(g); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { ftruncateSync(g); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { fchmodSync(g, 0o644); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { fsyncSync(g); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { closeSync(g); } catch (e) { console.log(e.message, e.code, e.syscall); }
  const fds: i64[] = [-1, 2147483648, 4294967297, -4294967297];
  for (const n of fds) {
    try { closeSync(n); } catch (e) { console.log(e.message, e.code); }
    try { readSync(n, b); } catch (e) { console.log(e.message, e.code); }
    try { fs.writeSync(n, "x"); } catch (e) { console.log(e.message, e.code); }
  }
  try { readSync(g, b, 0, 4294967297); } catch (e) { console.log(e.message, e.code); }
  console.log(readSync(g, b, 0, -1099511627776));
  try { writeSync(g, b, 0, -1099511627776); } catch (e) { console.log(e.message, e.code); }
  try { fchmodSync(4294967297, 4294967297); } catch (e) { console.log(e.message, e.code); }
  try { ftruncateSync(4294967297, 1); } catch (e) { console.log(e.message, e.code); }
  try { ftruncateSync(0, 9007199254740992); } catch (e) { console.log(e.message, e.code); }
  try { fchmodSync(0, -1); } catch (e) { console.log(e.message, e.code); }
  const d = openSync(".");
  try { readSync(d, b); } catch (e) { console.log(e.message, e.code, e.syscall); }
  closeSync(d);
  const w = openSync("w", "w", 0o640);
  console.log(statSync("w").mode & 0o777);
  try { readSync(w, b); } catch (e) { console.log(e.message, e.code, e.syscall); }
  writeSync(w, "one");
  closeSync(w);
  const a = openSync("w", "a");
  writeSync(a, "two");
  closeSync(a);
  closeSync(openSync("w", "a+"));
  closeSync(openSync("new", "wx+"));
  closeSync(openSync("g", "rs+"));
  closeSync(openSync("g", 0));
  console.log(readFileSync("w", "utf8"), readFileSync("new", "utf8").length);
  const opens: [string, string, i64][] = [["missing", "r", 0o666], ["missing", "r+", 0o666], ["g", "wx", 0o666], ["g", "xa+", 0o666], ["g", "bogus", 0o666], [".", "w", 0o666], ["", "r", 0o666], ["q", "w", -1], ["q", "w", 4294967296], ["a\\0b", "r", 0o666]];
  for (const [path, flags, mode] of opens) {
    try { closeSync(openSync(path, flags, mode)); } catch (e) { console.log(e.message, e.code, e.code.startsWith("ERR_") ? "-" : e.syscall, e.path ?? "none"); }
  }`;
}

function accessImports(): string {
  return `import { accessSync, constants } from "node:fs";
import * as fsp from "node:fs/promises";
import { access } from "fs/promises";`;
}

function accessBody(): string {
  return `
  console.log(constants.F_OK, constants.R_OK, constants.W_OK, constants.X_OK, fsp.constants.W_OK);
  accessSync("f");
  accessSync("d", constants.R_OK | constants.W_OK | constants.X_OK);
  const cases: [string, i64][] = [["ro", constants.W_OK], ["ro", constants.R_OK | constants.X_OK], ["missing", constants.F_OK], ["f/x", 0], ["", 0], ["f", 8], ["f", -1]];
  for (const [p, mode] of cases) {
    // A mode out of range is node's RangeError, with no system call; Fish's IoError gives "".
    try { accessSync(p, mode); console.log("ok", p); } catch (e) { console.log(e.message, e.code, e.code === "ERR_OUT_OF_RANGE" ? "-" : e.syscall, e.path ?? "none"); }
  }
  await access("ro", constants.R_OK);
  await fsp.access("d");
  for (const [p, mode] of cases) {
    try { await access(p, mode); console.log("ok", p); } catch (e) { console.log(e.message, e.code, e.code === "ERR_OUT_OF_RANGE" ? "-" : e.syscall, e.path ?? "none"); }
  }`;
}

function utimesImports(): string {
  return `import { utimesSync, lutimesSync, statSync, lstatSync } from "node:fs";
import * as fsp from "node:fs/promises";
import { utimes } from "fs/promises";`;
}

function utimesBody(): string {
  return `
  const zero: f64 = 0;
  utimesSync("f", 1, 2);
  console.log(statSync("f").mtimeMs);
  utimesSync("f", 1000.5, 2.123456789);
  console.log(statSync("f").mtimeMs);
  utimesSync("f", 0, -5);
  console.log(statSync("f").mtimeMs > 1.7e12);
  utimesSync("d", new Date(5000), new Date(-1500));
  console.log(statSync("d").mtimeMs);
  lutimesSync("dl", 7, 8.25);
  console.log(lstatSync("dl").mtimeMs);
  const bad: [f64, f64][] = [[zero / zero, 1], [1, 1 / zero], [-1 / zero, zero / zero]];
  for (const [a, m] of bad) {
    try { utimesSync("f", a, m); } catch (e) { console.log(e.message, e.code, e.path ?? "none"); }
    try { await utimes("f", a, m); } catch (e) { console.log(e.message, e.code, e.path ?? "none"); }
  }
  for (const p of ["missing", "", "dl", "f/x"]) {
    try { utimesSync(p, 1, 2); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
    try { lutimesSync(p + "/y", 1, 2); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
    try { await fsp.utimes(p, 1, 2); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
    try { await fsp.lutimes(p, 1, 2); console.log("set", p); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  }
  await utimes("g", new Date(1234567), 0.4567891);
  await fsp.lutimes("ln", 3.5, 4.75);
  utimesSync("f", 11.000001, 12.9999999);`;
}

function chmodImports(): string {
  return `import { chmodSync, statSync } from "node:fs";
import * as fsp from "node:fs/promises";
import { chmod } from "fs/promises";`;
}

function chmodBody(): string {
  return `
  chmodSync("f", 0o600);
  console.log(statSync("f").mode);
  chmodSync("f", "644");
  console.log(statSync("f").mode);
  chmodSync("g", 0o100755);
  chmodSync("d", "0700");
  await chmod("h", 0o640);
  await fsp.chmod("i", "4");
  const modes: (i64 | string)[] = ["0o644", "abc", "", "8", "it's", "a'b\\"c", "a'b\\"c\`d", "a'b\\"c$\\{d}", "x".repeat(140), -1, 4294967296, 2147483647, -5000000000, 9000000000, "7777777777777"];
  // A mode refused before any system call is node's TypeError or RangeError; Fish's IoError gives "".
  for (const m of modes) {
    try { chmodSync("j", m); console.log("ok", m); } catch (e) { console.log(e.message, e.code, e.code.startsWith("ERR_") ? "-" : e.syscall, e.path ?? "none"); }
    try { await chmod("j", m); console.log("ok", m); } catch (e) { console.log(e.message, e.code, e.code.startsWith("ERR_") ? "-" : e.syscall, e.path ?? "none"); }
  }
  chmodSync("j", 0o600);
  for (const p of ["missing", "dl", "", "f/x"]) {
    try { chmodSync(p, 0o644); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
    try { await fsp.chmod(p, "644"); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  }`;
}

function linksImports(): string {
  return `import { symlinkSync, linkSync, readlinkSync, lstatSync, statSync, readFileSync } from "node:fs";
import * as fsp from "node:fs/promises";
import { symlink, readlink, realpath } from "fs/promises";`;
}

function linksBody(): string {
  return `
  symlinkSync("f", "s1");
  symlinkSync("d", "s2", "dir");
  symlinkSync("nowhere", "s3", "file");
  // An empty target is a link on macOS and ENOENT on Linux; either way both say the same.
  try { symlinkSync("", "s4", null); console.log(readlinkSync("s4").length); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  await symlink("f", "s5");
  await fsp.symlink("s5", "s6", "junction");
  linkSync("f", "h1");
  await fsp.link("s1", "h2");
  const r6 = await readlink("s6");
  const rl = await fsp.readlink("dl");
  console.log(readlinkSync("s1"), readlinkSync("s2"), readlinkSync("s3"), r6, rl);
  console.log(lstatSync("s5").isSymbolicLink(), lstatSync("h1").isSymbolicLink(), statSync("f").size, readFileSync("h2", "utf8"), readFileSync("s6", "utf8"));
  const p6 = await realpath("s6");
  const p2 = await fsp.realpath("d/../s2");
  const here = await realpath(".");
  console.log(p6, p2, here);
  const pairs: [string, string][] = [["f", "s1"], ["x", "no/such/s"], ["f", "f/x"], ["f", ""]];
  for (const [target, path] of pairs) {
    try { symlinkSync(target, path); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
    try { await symlink(target, path); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  }
  const links: [string, string][] = [["f", "h1"], ["missing", "h3"], ["dl", "h4"], ["d", "h5"], ["", "h6"]];
  for (const [from, to] of links) {
    try { linkSync(from, to); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
    try { await fsp.link(from, to); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  }
  for (const p of ["f", "missing", "", "f/x", "d"]) {
    try { readlinkSync(p); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
    try { await readlink(p); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  }
  for (const p of ["missing", "dl", "", "f/x", "no/x/.."]) {
    try { const r = await realpath(p); console.log(r); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  }`;
}

function handleImports(): string {
  return `import { readFileSync, statSync, openSync, closeSync } from "node:fs";
import { open } from "node:fs/promises";
async function drop(): Promise<void> throws IoError {
  const _h = await open("g");
}`;
}

function handleBody(): string {
  return `
  const text = new TextDecoder();
  const fh = await open("f", "r+");
  let b = new Uint8Array(4);
  const first = await fh.read(b, 0, 4, 0);
  console.log(fh.fd > 2, first.bytesRead, text.decode(b));
  const second = await fh.read(b, 1, 2);
  const third = await fh.read(b);
  console.log(second.bytesRead, third.bytesRead, text.decode(b));
  const fourth = await fh.read(b, 0, 4, 100);
  console.log(fourth.bytesRead);
  const w1 = await fh.write("XY", 0);
  const w2 = await fh.write(b.slice(), 1, 2, 12);
  const w3 = await fh.write(b.slice());
  const w4 = await fh.write("é");
  console.log(w1.bytesWritten, w2.bytesWritten, w3.bytesWritten, w4.bytesWritten, readFileSync("f", "utf8"));
  const s = await fh.stat();
  console.log(s.size, s.isFile(), s.mode === statSync("f").mode);
  await fh.truncate(3);
  console.log(readFileSync("f", "utf8"));
  await fh.truncate();
  await fh.chmod(0o600);
  await fh.sync();
  console.log(statSync("f").size, statSync("f").mode & 0o777);
  try { await fh.read(b, 0, 5); } catch (e) { console.log(e.message, e.code); }
  try { await fh.write(b.slice(), 5); } catch (e) { console.log(e.message, e.code); }
  try { await fh.read(b, 0, 4294967300); } catch (e) { console.log(e.message, e.code); }
  await fh.close();
  await fh.close();
  console.log(fh.fd);
  try { await fh.read(b); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.write("x"); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.stat(); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.truncate(); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.sync(); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.chmod(0o644); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await open("missing"); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  try { await open("f", "zz"); } catch (e) { console.log(e.message, e.code); }
  const a = await open("g", "a");
  await a.write("more");
  await a.close();
  console.log(readFileSync("g", "utf8"));
  const d = await open(".");
  try { await d.read(b, 0, 1, 0); } catch (e) { console.log(e.message, e.code, e.syscall); }
  await d.close();
  const before = openSync("g");
  closeSync(before);
  await drop();
  const after = openSync("g");
  console.log(after === before);
  closeSync(after);`;
}

function handleNodeBody(): string {
  return `
  const text = new TextDecoder();
  const fh = await open("f", "r+");
  let b = new Uint8Array(4);
  const first = await fh.read(b, 0, 4, 0);
  console.log(fh.fd > 2, first.bytesRead, text.decode(b));
  const second = await fh.read(b, 1, 2);
  const third = await fh.read(b);
  console.log(second.bytesRead, third.bytesRead, text.decode(b));
  const fourth = await fh.read(b, 0, 4, 100);
  console.log(fourth.bytesRead);
  const w1 = await fh.write("XY", 0);
  const w2 = await fh.write(b.slice(), 1, 2, 12);
  const w3 = await fh.write(b.slice());
  const w4 = await fh.write("é");
  console.log(w1.bytesWritten, w2.bytesWritten, w3.bytesWritten, w4.bytesWritten, readFileSync("f", "utf8"));
  const s = await fh.stat();
  console.log(s.size, s.isFile(), s.mode === statSync("f").mode);
  await fh.truncate(3);
  console.log(readFileSync("f", "utf8"));
  await fh.truncate();
  await fh.chmod(0o600);
  await fh.sync();
  console.log(statSync("f").size, statSync("f").mode & 0o777);
  try { await fh.read(b, 0, 5); } catch (e) { console.log(e.message, e.code); }
  try { await fh.write(b.slice(), 5); } catch (e) { console.log(e.message, e.code); }
  try { await fh.read(b, 0, 4294967300); } catch (e) { console.log(e.message, e.code); }
  await fh.close();
  await fh.close();
  console.log(fh.fd);
  try { await fh.read(b); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.write("x"); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.stat(); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.truncate(); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.sync(); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await fh.chmod(0o644); } catch (e) { console.log(e.message, e.code, e.syscall); }
  try { await open("missing"); } catch (e) { console.log(e.message, e.code, e.syscall, e.path); }
  try { await open("f", "zz"); } catch (e) { console.log(e.message, e.code); }
  const a = await open("g", "a");
  await a.write("more");
  await a.close();
  console.log(readFileSync("g", "utf8"));
  const d = await open(".");
  try { await d.read(b, 0, 1, 0); } catch (e) { console.log(e.message, e.code, e.syscall); }
  await d.close();
  const before = openSync("g");
  closeSync(before);
  await (await open("g")).close();
  const after = openSync("g");
  console.log(after === before);
  closeSync(after);`;
}

function queuedProgram(): string {
  return `import { open, readFile } from "node:fs/promises";
import { openSync, readSync, writeSync, closeSync } from "node:fs";
function hold(fifo: i64): i64 {
  let one = new Uint8Array(1);
  try {
    return readSync(fifo, one);
  } catch (e) {
    return -1;
  }
}
async function main(): Promise<void> throws IoError {
  const fifo = openSync("fifo", "r+");
  const fh = await open("a", "w");
  const other = fh.clone();
  const asked = fh.clone();
  let hogs: JoinHandle<i64>[] = [];
  for (let i = 0; i < 520; i++) hogs.push(spawn(async () => { const n = await spawnBlocking(() => hold(fifo)); return n; }));
  await sleep(200);
  const writer = spawn(async () => {
    const r = await other.write("SECRET");
    return r.bytesWritten;
  });
  const stats = spawn(async () => {
    const s = await asked.stat();
    return s.size;
  });
  await sleep(50);
  const closing = spawn(async () => { await fh.close(); });
  await sleep(50);
  const b = openSync("b", "w");
  writeSync(fifo, new Uint8Array(520));
  while (hogs.length > 0) {
    const h = hogs.pop()!;
    await h;
  }
  try {
    const n = await writer;
    console.log("wrote", n);
    await closing;
    await stats;
  } catch (e) {
    console.log(e.message, e.code, e.syscall);
  }
  closeSync(b);
  closeSync(fifo);
  const inB = await readFile("b");
  const inA = await readFile("a");
  console.log(inB.length, inA.length);
}
`;
}

test(
  "readFileSync, writeFileSync and existsSync give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(tmp, "rw", rwImports(), rwBody(), [], rwBody());
    removed(tmp);
  },
  { timeout: 30_000 },
);

test(
  "statSync, lstatSync, readdirSync, realpathSync, mkdtempSync and rmSync give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "meta",
      metaImports(),
      metaBody(),
      [
        { dir: "d" },
        { file: "d/f.txt", text: "abc" },
        { file: "d/b.txt", text: "" },
        { link: "ln", target: "d/f.txt" },
      ],
      metaBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

test(
  "a failing realpathSync names the part node's walk stops at",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "realpath",
      realpathImports(),
      realpathBody(),
      [
        { dir: "real/deep" },
        { link: "dangling", target: "nowhere" },
        { link: "lnd", target: "real/deep" },
        { link: "loop1", target: "loop2" },
        { link: "loop2", target: "loop1" },
      ],
      realpathBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

test(
  "mkdirSync makes a directory, or with recursive its missing parents, as node's does",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "mkdir",
      mkdirImports(),
      mkdirBody(),
      [{ file: "f", text: "hi" }],
      mkdirBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

test(
  "renameSync, copyFileSync and unlinkSync give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "move",
      moveImports(),
      moveBody(),
      [
        { file: "f", text: "hi" },
        { dir: "a" },
        { dir: "md" },
        { dir: "x/y" },
        { link: "lf", target: "f" },
        { link: "ln", target: "nowhere" },
        { link: "dl", target: "made" },
      ],
      moveBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

test(
  "openSync, readSync, writeSync and the other descriptor calls give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "fd",
      fdImports(),
      fdBody(),
      [
        { file: "f", text: "hello world" },
        { file: "g", text: "abc" },
      ],
      fdBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

// A handle dropped without close closes its file, so the next open reuses its descriptor; node
// closes one only when it is collected, so its side closes it.
test(
  "open gives a FileHandle whose calls give what node's give, closed when dropped",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "handle",
      handleImports(),
      handleBody(),
      [
        { file: "f", text: "hello world" },
        { file: "g", text: "abc" },
      ],
      handleNodeBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

// A call queued on the blocking pool when another task closes the handle must not run on the
// descriptor's number, which the next open reuses: a write is waited for, and any other call fails.
// The pool's threads are first all held by reads of a FIFO, so both wait in the queue across the
// close and the open.
test(
  "a FileHandle call queued across close() never reaches the file that reuses its descriptor",
  () => {
    const dir = scratch("fish-fs-sync-");
    assert(
      spawnSync("mkfifo", [join(dir, "fifo")]).status === 0,
      "mkfifo failed",
    );
    const out = built(dir, "main", queuedProgram());
    const run = spawnSync("env", ["FISH_LEAKS=1", out], { cwd: dir });
    same(text(run.stderr), "", "the program's stderr");
    same(
      text(run.stdout),
      "wrote 6\nfile closed EBADF fstat\n0 6\n",
      "the output",
    );
    removed(dir);
  },
  { timeout: 30_000 },
);

test(
  "accessSync and access give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "access",
      accessImports(),
      accessBody(),
      [
        { dir: "d" },
        { file: "f", text: "hi" },
        { file: "ro", text: "hi" },
        { readOnly: "ro" },
      ],
      accessBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

// The access and change times of the files a test set them on, to the nanosecond, as the system's
// own `stat` reads them, a link's own and not its target's. Linux's are read as dates in UTC, since
// uutils' stat, Ubuntu's since 25.10, prints a time before 1970 with a fraction as seconds wrongly.
function times(dir: string): string {
  const format =
    process.platform === "darwin" ? ["-f", "%Fa %Fm"] : ["-c", "%x %y"];
  let out: string[] = [];
  for (const p of ["f", "g", "d", "dl", "ln"]) {
    const run = spawnSync("env", ["TZ=UTC0", "stat", ...format, join(dir, p)]);
    same(text(run.stderr), "", `reading ${p}'s times`);
    out.push(`${p} ${text(run.stdout).trim()}`);
  }
  return out.join("\n");
}

test(
  "utimesSync, lutimesSync, utimes and lutimes give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    const [fishDir, nodeDir] = compare(
      tmp,
      "utimes",
      utimesImports(),
      utimesBody(),
      [
        { dir: "d" },
        { file: "f", text: "hi" },
        { file: "g", text: "hi" },
        { link: "dl", target: "nowhere" },
        { link: "ln", target: "g" },
      ],
      utimesBody(),
    );
    same(
      times(fishDir),
      reference(onSystem("fs_sync-utimes-left"), utimesBody(), () => ({
        status: 0,
        stdout: times(nodeDir),
        stderr: "",
      })).stdout,
      "the times",
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

function modes(dir: string): string {
  let out: string[] = [];
  try {
    for (const p of ["f", "g", "h", "i", "j", "d"])
      out.push(`${p} ${lstatSync(join(dir, p)).mode}`);
  } catch (e) {
    assert(false, e.message);
  }
  return out.join("\n");
}

test(
  "chmodSync and chmod give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    const [fishDir, nodeDir] = compare(
      tmp,
      "chmod",
      chmodImports(),
      chmodBody(),
      [
        { dir: "d" },
        { file: "f", text: "hi" },
        { file: "g", text: "hi" },
        { file: "h", text: "hi" },
        { file: "i", text: "hi" },
        { file: "j", text: "hi" },
        { link: "dl", target: "nowhere" },
      ],
      chmodBody(),
    );
    same(
      modes(fishDir),
      reference(onSystem("fs_sync-chmod-left"), chmodBody(), () => ({
        status: 0,
        stdout: modes(nodeDir),
        stderr: "",
      })).stdout,
      "the modes",
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);

test(
  "symlinkSync, linkSync, readlinkSync and their promise forms, with realpath, give what node's give",
  () => {
    const tmp = scratch("fish-fs-sync-");
    compare(
      tmp,
      "links",
      linksImports(),
      linksBody(),
      [
        { dir: "d" },
        { file: "f", text: "hi" },
        { link: "dl", target: "nowhere" },
      ],
      linksBody(),
    );
    removed(tmp);
  },
  { timeout: 30_000 },
);
