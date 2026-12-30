// Unit tests for node:fs callback API (readFile, writeFile, appendFile, mkdir, readdir,
// rename, rm, rmdir, stat, lstat, unlink, truncate, chmod, chown, readlink, realpath,
// symlink, link, mkdtemp, utimes, lutimes, opendir, open/close/fstat/ftruncate/fchmod/fsync/
// fdatasync/exists, plus callback forms of copyFile, cp, and access).
import {
  constants,
  Dirent,
  existsSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  Stats,
  statSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import {
  chmod,
  chown,
  close,
  Dir,
  exists,
  fchmod,
  fdatasync,
  fstat,
  fsync,
  ftruncate,
  link,
  lstat,
  lutimes,
  mkdir,
  mkdtemp,
  open,
  opendir,
  readdir,
  readdirEntries,
  readFile,
  readlink,
  realpath,
  rename,
  rm,
  rmdir,
  stat,
  symlink,
  truncate,
  unlink,
  utimes,
  writeFile,
} from "../../src/std/modules/fs-callbacks.fsh";
import {
  access,
  appendFile,
  copyFile,
  cp,
} from "../../src/std/modules/fs-streams.fsh";
import { nodeCoverage } from "../../src/nodestd.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { removed, same, scratch } from "./support.fsh";

function writeMockTypes(dir: string, files: Ref<[string, string][]>): void {
  for (const [rel, contents] of files) {
    try {
      mkdirSync(dirname(join(dir, rel)), { recursive: true });
      writeFileSync(join(dir, rel), contents);
    } catch (e) {
      assert(false, `failed to write ${rel}: ${e.message}`);
    }
  }
}

function readString(path: string): string {
  try {
    return new TextDecoder().decode(readFileSync(path));
  } catch (e) {
    assert(false, `readFileSync(${path}) failed: ${e.message}`);
    return "";
  }
}

async function run(body: () => Promise<void> throws IoError): Promise<void> {
  try {
    await body();
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  }
}

// Awaits a void callback result delivered via a channel.
async function awaitErr(
  invoke: (done: (err: IoError | null) => void) => void,
): Promise<IoError | null> {
  const ch = new Channel<{ err: IoError | null }>(1);
  const tx = ch.clone();
  invoke(move (err: IoError | null) => {
    tx.trySend({ err });
  });
  const got = await ch.receive();
  return got !== null ? got.err : null;
}

// Awaits a void callback from an async function (copyFile/cp/access/appendFile).
async function awaitAsyncCb(
  invoke: (done: (err: IoError | null) => void) => Promise<void> throws IoError,
): Promise<IoError | null> throws IoError {
  const ch = new Channel<{ err: IoError | null }>(1);
  const tx = ch.clone();
  await invoke(move (err: IoError | null) => {
    tx.trySend({ err });
  });
  const got = await ch.receive();
  return got !== null ? got.err : null;
}

// Awaits a (err, value) callback result delivered via a channel.
async function awaitVal<T>(
  invoke: (done: (err: IoError | null, value?: T) => void) => void,
): Promise<{ err: IoError | null; value?: T }> {
  const ch = new Channel<{ err: IoError | null; value?: T }>(1);
  const tx = ch.clone();
  invoke(move (err: IoError | null, value?: T) => {
    tx.trySend({ err, value });
  });
  const got = await ch.receive();
  return got ?? { err: null, value: undefined };
}

test("node:fs registration and survey --node-std coverage for callback API", () => {
  const src = STD_MODULES["fs"];
  assert(src !== undefined, "STD_MODULES entry for fs");
  const text = src!;
  assert(
    text.indexOf('from "std:os";') === text.lastIndexOf('from "std:os";'),
    "concatenated std:fs should strip standalone fs-callbacks.fsh import header",
  );
  same(stdModule("node:fs") ?? "", "fs", "node:fs specifier");
  same(stdModule("std:fs") ?? "", "fs", "std:fs specifier");

  const dir = scratch("fish-fs-callbacks-nodestd-");
  writeMockTypes(dir, [
    ["node_modules/@types/node/package.json", `{"types":"index.d.ts"}`],
    [
      "node_modules/@types/node/index.d.ts",
      `/// <reference path="fs.d.ts" />`,
    ],
    [
      "node_modules/@types/node/fs.d.ts",
      `declare module "node:fs" {
  export class Dir {}
  export function readFile(path: string, cb: any): void;
  export function writeFile(path: string, data: any, cb: any): void;
  export function appendFile(path: string, data: any, cb: any): void;
  export function mkdir(path: string, cb: any): void;
  export function readdir(path: string, cb: any): void;
  export function rename(oldPath: string, newPath: string, cb: any): void;
  export function rm(path: string, cb: any): void;
  export function rmdir(path: string, cb: any): void;
  export function stat(path: string, cb: any): void;
  export function lstat(path: string, cb: any): void;
  export function unlink(path: string, cb: any): void;
  export function truncate(path: string, cb: any): void;
  export function chmod(path: string, mode: any, cb: any): void;
  export function chown(path: string, uid: number, gid: number, cb: any): void;
  export function readlink(path: string, cb: any): void;
  export function realpath(path: string, cb: any): void;
  export function symlink(target: string, path: string, cb: any): void;
  export function link(existingPath: string, newPath: string, cb: any): void;
  export function mkdtemp(prefix: string, cb: any): void;
  export function utimes(path: string, atime: any, mtime: any, cb: any): void;
  export function lutimes(path: string, atime: any, mtime: any, cb: any): void;
  export function opendir(path: string, cb: any): void;
  export function open(path: string, cb: any): void;
  export function close(fd: number, cb?: any): void;
  export function fstat(fd: number, cb: any): void;
  export function ftruncate(fd: number, cb: any): void;
  export function fchmod(fd: number, mode: number, cb: any): void;
  export function fsync(fd: number, cb: any): void;
  export function fdatasync(fd: number, cb: any): void;
  export function exists(path: string, cb: any): void;
  export function copyFile(src: string, dest: string, cb: any): void;
  export function cp(src: string, dest: string, cb: any): void;
  export function access(path: string, cb: any): void;
}`,
    ],
  ]);

  const cov = nodeCoverage(dir, ["fs"]);
  if (typeof cov === "string") {
    assert(false, cov);
  } else {
    same(`${cov.modules.length}`, "1", "one module reported");
    const m = cov.modules[0]!.clone();
    same(`${m.missing}`, "0", "zero missing exports");
    same(`${m.differing}`, "0", "zero differing exports");
    same(`${m.present}`, "34", "all 34 checked exports present");
  }
  removed(dir);
});

test("readFile and writeFile callbacks (bytes, utf8, options, ENOENT, abort)", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-cb-rw-");
    const file = join(dir, "hello.txt");

    // writeFile with string
    const wErr = await awaitErr((done) => writeFile(file, "hello fish!", done));
    assert(wErr === null, "writeFile succeeds");

    // readFile without encoding returns u8[]
    const bytesRes = await awaitVal<u8[]>((done) => readFile(file, done));
    assert(bytesRes.err === null, "readFile bytes err is null");
    assert(bytesRes.value !== undefined, "readFile bytes value present");
    same(
      new TextDecoder().decode(bytesRes.value!),
      "hello fish!",
      "readFile returns raw bytes",
    );

    // readFile with "utf8" returns string
    const utf8Res = await awaitVal<string>((done) =>
      readFile(file, "utf8", done),
    );
    assert(utf8Res.err === null, "readFile utf8 err is null");
    same(utf8Res.value ?? "", "hello fish!", "readFile utf8 string");

    // readFile with { encoding: "utf8" }
    const optRes = await awaitVal<string>((done) =>
      readFile(file, { encoding: "utf8", flag: "r" }, done),
    );
    assert(optRes.err === null, "readFile options err is null");
    same(optRes.value ?? "", "hello fish!", "readFile options string");

    // readFile with hex encoding
    const hexRes = await awaitVal<string>((done) =>
      readFile(file, { encoding: "hex" }, done),
    );
    assert(hexRes.err === null, "readFile hex err is null");
    same(hexRes.value ?? "", "68656c6c6f206669736821", "readFile hex");

    // writeFile with bytes and flush/mode options
    const binFile = join(dir, "bin.dat");
    const wbErr = await awaitErr((done) =>
      writeFile(
        binFile,
        new TextEncoder().encode("binary"),
        { flush: true, mode: 0o600 },
        done,
      ),
    );
    assert(wbErr === null, "writeFile bytes with options succeeds");
    same(readString(binFile), "binary", "writeFile bytes content");

    // ENOENT error delivery
    const missingRes = await awaitVal<u8[]>((done) =>
      readFile(join(dir, "does-not-exist.txt"), done),
    );
    assert(missingRes.err !== null, "readFile missing delivers error");
    same(missingRes.err!.code, "ENOENT", "readFile missing error code ENOENT");

    // Aborted signal delivers ABORT_ERR
    const ac = new AbortController();
    ac.abort();
    const abortRes = await awaitVal<string>((done) =>
      readFile(file, { encoding: "utf8", signal: ac.signal }, done),
    );
    assert(abortRes.err !== null, "readFile aborted delivers error");
    same(abortRes.err!.code, "ABORT_ERR", "readFile aborted code");

    const wAbort = await awaitErr((done) =>
      writeFile(file, "nope", { signal: ac.signal }, done),
    );
    assert(wAbort !== null, "writeFile aborted delivers error");
    same(wAbort!.code, "ABORT_ERR", "writeFile aborted code");

    removed(dir);
  });
});

test("mkdir, readdir, readdirEntries, opendir, rm, rmdir callbacks", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-cb-dirs-");
    const nested = join(dir, "a", "b", "c");

    // mkdir recursive returns first created directory
    const mkRes = await awaitVal<string>((done) =>
      mkdir(nested, { recursive: true }, done),
    );
    assert(mkRes.err === null, "mkdir recursive succeeds");
    same(mkRes.value ?? "", join(dir, "a"), "mkdir recursive returns made path");
    assert(existsSync(nested), "nested directory exists");

    // mkdir without recursive on existing dir fails with EEXIST
    const mkDup = await awaitVal<string>((done) => mkdir(nested, done));
    assert(mkDup.err !== null, "mkdir existing fails");
    same(mkDup.err!.code, "EEXIST", "mkdir existing error code EEXIST");

    writeFileSync(join(dir, "a", "one.txt"), "1");
    writeFileSync(join(nested, "two.txt"), "2");

    // readdir flat
    const rdRes = await awaitVal<string[]>((done) =>
      readdir(join(dir, "a"), done),
    );
    assert(rdRes.err === null, "readdir succeeds");
    let names = rdRes.value!;
    names.sort();
    same(names.join(","), "b,one.txt", "readdir flat entries");

    // readdir recursive
    const rdRec = await awaitVal<string[]>((done) =>
      readdir(join(dir, "a"), { recursive: true }, done),
    );
    assert(rdRec.err === null, "readdir recursive succeeds");
    let recNames = rdRec.value!;
    recNames.sort();
    same(recNames.join(","), "b,b/c,b/c/two.txt,one.txt", "readdir recursive");

    // readdirEntries returns Dirent[]
    const rdEnt = await awaitVal<Dirent[]>((done) =>
      readdirEntries(join(dir, "a"), done),
    );
    assert(rdEnt.err === null, "readdirEntries succeeds");
    let sawFile = false;
    let sawDir = false;
    for (const e of rdEnt.value!) {
      if (e.name === "one.txt" && e.isFile()) sawFile = true;
      if (e.name === "b" && e.isDirectory()) sawDir = true;
    }
    assert(sawFile && sawDir, "readdirEntries identifies file and dir");

    // opendir callback returns Dir
    const odRes = await awaitVal<Dir>((done) => opendir(join(dir, "a"), done));
    assert(odRes.err === null, "opendir succeeds");
    let odNames: string[] = [];
    for await (const entry of odRes.value!) {
      odNames.push(entry.name);
    }
    odNames.sort();
    same(odNames.join(","), "b,one.txt", "opendir iterates entries");

    // rmdir on empty directory
    const emptyDir = join(dir, "empty");
    mkdirSync(emptyDir);
    const rmdirErr = await awaitErr((done) => rmdir(emptyDir, done));
    assert(rmdirErr === null, "rmdir empty succeeds");
    assert(!existsSync(emptyDir), "emptyDir removed");

    // rmdir on missing directory returns ENOENT
    const rmdirMissing = await awaitErr((done) => rmdir(emptyDir, done));
    assert(rmdirMissing !== null, "rmdir missing fails");
    same(rmdirMissing!.code, "ENOENT", "rmdir missing code ENOENT");

    // rm recursive removes tree
    const rmErr = await awaitErr((done) =>
      rm(join(dir, "a"), { recursive: true, force: true }, done),
    );
    assert(rmErr === null, "rm recursive succeeds");
    assert(!existsSync(join(dir, "a")), "tree removed by rm");

    removed(dir);
  });
});

test("rename, stat, lstat, unlink, truncate, chmod, chown, utimes callbacks", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-cb-meta-");
    const f1 = join(dir, "one.txt");
    const f2 = join(dir, "two.txt");
    writeFileSync(f1, "0123456789");

    // rename
    const renErr = await awaitErr((done) => rename(f1, f2, done));
    assert(renErr === null, "rename succeeds");
    assert(!existsSync(f1) && existsSync(f2), "file moved");

    // stat
    const stRes = await awaitVal<Stats>((done) => stat(f2, done));
    assert(stRes.err === null, "stat succeeds");
    assert(stRes.value!.isFile(), "stat reports file");
    same(`${stRes.value!.size}`, "10", "stat size 10");

    // truncate to 4 bytes
    const trErr = await awaitErr((done) => truncate(f2, 4, done));
    assert(trErr === null, "truncate(4) succeeds");
    same(readString(f2), "0123", "file truncated to 4 bytes");

    // truncate with default len (0)
    const tr0Err = await awaitErr((done) => truncate(f2, done));
    assert(tr0Err === null, "truncate(0) succeeds");
    same(readString(f2), "", "file truncated to 0 bytes");

    // chmod
    const cmErr = await awaitErr((done) => chmod(f2, 0o600, done));
    assert(cmErr === null, "chmod succeeds");
    same(`${statSync(f2).mode & 0o777}`, `${0o600}`, "mode updated to 0o600");

    // chown validation (out of range uid delivers ERR_OUT_OF_RANGE)
    const coRange = await awaitErr((done) => chown(f2, -2, -1, done));
    assert(coRange !== null, "chown invalid uid fails");
    same(coRange!.code, "ERR_OUT_OF_RANGE", "chown out of range code");

    // chown on missing file delivers ENOENT
    const coMissing = await awaitErr((done) =>
      chown(join(dir, "missing"), -1, -1, done),
    );
    assert(coMissing !== null, "chown missing fails");
    same(coMissing!.code, "ENOENT", "chown missing code ENOENT");

    // utimes
    const utErr = await awaitErr((done) =>
      utimes(f2, 1700000000.0, 1700000100.0, done),
    );
    assert(utErr === null, "utimes succeeds");
    const stAfter = statSync(f2);
    assert(
      stAfter.mtimeMs >= 1699999000000.0 && stAfter.mtimeMs <= 1700001100000.0,
      "utimes updated mtime",
    );

    // exists
    const exCh = new Channel<boolean>(1);
    const exTx = exCh.clone();
    exists(f2, move (ok: boolean) => {
      exTx.trySend(ok);
    });
    assert((await exCh.receive()) === true, "exists true for existing file");

    // unlink
    const ulErr = await awaitErr((done) => unlink(f2, done));
    assert(ulErr === null, "unlink succeeds");
    assert(!existsSync(f2), "file unlinked");

    // stat missing -> ENOENT
    const stMissing = await awaitVal<Stats>((done) => stat(f2, done));
    assert(stMissing.err !== null, "stat missing fails");
    same(stMissing.err!.code, "ENOENT", "stat missing code ENOENT");

    removed(dir);
  });
});

test("symlink, lstat, readlink, realpath, link, lutimes, mkdtemp callbacks", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-cb-links-");
    const target = join(dir, "target.txt");
    const sym = join(dir, "sym.txt");
    const hard = join(dir, "hard.txt");
    writeFileSync(target, "linked content");

    // symlink
    const symErr = await awaitErr((done) => symlink(target, sym, done));
    assert(symErr === null, "symlink succeeds");

    // lstat sees symlink, stat follows it
    const lstRes = await awaitVal<Stats>((done) => lstat(sym, done));
    assert(lstRes.err === null, "lstat succeeds");
    assert(lstRes.value!.isSymbolicLink(), "lstat sees symlink");

    const stRes = await awaitVal<Stats>((done) => stat(sym, done));
    assert(stRes.err === null, "stat follows symlink");
    assert(stRes.value!.isFile(), "stat target is file");

    // readlink
    const rlRes = await awaitVal<string>((done) => readlink(sym, done));
    assert(rlRes.err === null, "readlink succeeds");
    same(rlRes.value ?? "", target, "readlink returns target");

    // realpath
    const rpRes = await awaitVal<string>((done) => realpath(sym, done));
    const rpTarget = await awaitVal<string>((done) => realpath(target, done));
    assert(rpRes.err === null && rpTarget.err === null, "realpath succeeds");
    same(rpRes.value ?? "", rpTarget.value ?? "", "realpath resolves symlink");

    // lutimes on symlink
    const lutErr = await awaitErr((done) =>
      lutimes(sym, 1700000000.0, 1700000200.0, done),
    );
    assert(lutErr === null, "lutimes succeeds");
    assert(lstatSync(sym).isSymbolicLink(), "symlink still symlink after lutimes");

    // link (hard link)
    const lnErr = await awaitErr((done) => link(target, hard, done));
    assert(lnErr === null, "link succeeds");
    same(readString(hard), "linked content", "hard link reads same content");

    // mkdtemp
    const tmpRes = await awaitVal<string>((done) =>
      mkdtemp(join(dir, "tmp-cb-"), done),
    );
    assert(tmpRes.err === null, "mkdtemp succeeds");
    assert(
      tmpRes.value !== undefined && existsSync(tmpRes.value!),
      "mkdtemp created directory",
    );

    removed(dir);
  });
});

test("descriptor callbacks (open, fstat, ftruncate, fchmod, fsync, fdatasync, close)", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-cb-fd-");
    const file = join(dir, "fd.txt");
    writeFileSync(file, "abcdef");

    const openRes = await awaitVal<i64>((done) => open(file, "r+", done));
    assert(openRes.err === null, "open succeeds");
    const fd = openRes.value!;
    assert(fd >= 0, "valid fd");

    const fstRes = await awaitVal<Stats>((done) => fstat(fd, done));
    assert(fstRes.err === null, "fstat succeeds");
    same(`${fstRes.value!.size}`, "6", "fstat size 6");

    const ftrErr = await awaitErr((done) => ftruncate(fd, 3, done));
    assert(ftrErr === null, "ftruncate succeeds");

    const fcmErr = await awaitErr((done) => fchmod(fd, 0o640, done));
    assert(fcmErr === null, "fchmod succeeds");

    const fsyErr = await awaitErr((done) => fsync(fd, done));
    assert(fsyErr === null, "fsync succeeds");

    const fdsErr = await awaitErr((done) => fdatasync(fd, done));
    assert(fdsErr === null, "fdatasync succeeds");

    const clErr = await awaitErr((done) => close(fd, done));
    assert(clErr === null, "close succeeds");
    same(readString(file), "abc", "ftruncate persisted");

    removed(dir);
  });
});

test("callback forms of copyFile, cp, access, and appendFile", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-cb-async-overloads-");
    const src = join(dir, "src.txt");
    const dst = join(dir, "dst.txt");
    const cpDst = join(dir, "cp-dst.txt");
    writeFileSync(src, "alpha");

    // copyFile callback form
    const cfErr = await awaitAsyncCb((done) => copyFile(src, dst, done));
    assert(cfErr === null, "copyFile callback succeeds");
    same(readString(dst), "alpha", "copyFile copied content");

    // copyFile with COPYFILE_EXCL delivers EEXIST to callback
    const cfExcl = await awaitAsyncCb((done) =>
      copyFile(src, dst, constants.COPYFILE_EXCL, done),
    );
    assert(cfExcl !== null, "copyFile EXCL delivers error");
    same(cfExcl!.code, "EEXIST", "copyFile EXCL code EEXIST");

    // cp callback form
    const cpErr = await awaitAsyncCb((done) => cp(src, cpDst, done));
    assert(cpErr === null, "cp callback succeeds");
    same(readString(cpDst), "alpha", "cp copied content");

    // access callback form (present + ENOENT)
    const accOk = await awaitAsyncCb((done) =>
      access(src, constants.R_OK, done),
    );
    assert(accOk === null, "access callback succeeds on existing file");

    const accMissing = await awaitAsyncCb((done) =>
      access(join(dir, "nope.txt"), done),
    );
    assert(accMissing !== null, "access callback delivers error on missing");
    same(accMissing!.code, "ENOENT", "access missing code ENOENT");

    // appendFile callback form
    const appErr = await awaitAsyncCb((done) =>
      appendFile(dst, " beta", done),
    );
    assert(appErr === null, "appendFile callback succeeds");

    const appHexErr = await awaitAsyncCb((done) =>
      appendFile(dst, "21", "hex", done),
    );
    assert(appHexErr === null, "appendFile hex callback succeeds");
    same(readString(dst), "alpha beta!", "appendFile accumulated writes");

    removed(dir);
  });
});
