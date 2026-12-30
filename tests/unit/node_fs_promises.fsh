// Unit tests for node:fs/promises: stat, lstat, unlink, rmdir, truncate, opendir, chown,
// and Node's options argument on readFile, writeFile, appendFile, mkdtemp, readlink, realpath.
import {
  existsSync,
  mkdirSync,
  readFileSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import {
  __fspAppendFileSyncBacked as appendFile,
  __fspMkdtempSyncBacked as mkdtemp,
  __fspReadFileSyncBacked as readFile,
  __fspReadFileTextSyncBacked as readFileText,
  __fspReadlinkSyncBacked as readlink,
  __fspRealpathSyncBacked as realpath,
  __fspWriteFileSyncBacked as writeFile,
  chown,
  Dir,
  lstat,
  opendir,
  rmdir,
  stat,
  truncate,
  unlink,
} from "../../src/std/modules/fs-promises-ops.fsh";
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

test("node:fs/promises registration and survey --node-std coverage", () => {
  const src = STD_MODULES["fs/promises"];
  assert(src !== undefined, "STD_MODULES entry for fs/promises");
  const text = src!;
  assert(
    text.indexOf('from "std:os";') === text.lastIndexOf('from "std:os";'),
    "concatenated std:fs/promises should strip standalone fs-promises-ops.fsh import header",
  );
  same(stdModule("node:fs/promises") ?? "", "fs/promises", "node: specifier");
  same(stdModule("std:fs/promises") ?? "", "fs/promises", "std: specifier");
  same(stdModule("fs/promises") ?? "", "fs/promises", "bare specifier");

  const dir = scratch("fish-fsp-nodestd-");
  writeMockTypes(dir, [
    ["node_modules/@types/node/package.json", `{"types":"index.d.ts"}`],
    [
      "node_modules/@types/node/index.d.ts",
      `/// <reference path="fs/promises.d.ts" />`,
    ],
    [
      "node_modules/@types/node/fs/promises.d.ts",
      `declare module "node:fs/promises" {
  export function stat(path: string, opts?: { bigint?: boolean }): Promise<any>;
  export function lstat(path: string, opts?: { bigint?: boolean }): Promise<any>;
  export function unlink(path: string): Promise<void>;
  export function rmdir(path: string, options?: { maxRetries?: number; retryDelay?: number; recursive?: boolean }): Promise<void>;
  export function truncate(path: string, len?: number): Promise<void>;
  export function opendir(path: string, options?: { encoding?: string; bufferSize?: number; recursive?: boolean }): Promise<any>;
  export function chown(path: string, uid: number, gid: number): Promise<void>;
  export function readFile(path: string, options?: { encoding?: string | null; flag?: string } | string | null): Promise<any>;
  export function writeFile(path: string, data: any, options?: { encoding?: string | null; mode?: number; flag?: string } | string | null): Promise<void>;
  export function appendFile(path: string, data: any, options?: { encoding?: string | null; mode?: number; flag?: string } | string | null): Promise<void>;
  export function mkdtemp(prefix: string, options?: { encoding?: string | null } | string | null): Promise<string>;
  export function readlink(path: string, options?: { encoding?: string | null } | string | null): Promise<string>;
  export function realpath(path: string, options?: { encoding?: string | null } | string | null): Promise<string>;
}`,
    ],
  ]);

  const cov = nodeCoverage(dir, ["fs/promises"]);
  if (typeof cov === "string") {
    assert(false, cov);
  } else {
    same(`${cov.modules.length}`, "1", "one module reported");
    const m = cov.modules[0]!.clone();
    same(`${m.missing}`, "0", "zero missing exports");
    same(`${m.differing}`, "0", "zero differing exports");
    same(`${m.present}`, "13", "all 13 checked exports present");
  }
  removed(dir);
});

async function run(body: () => Promise<void> throws IoError): Promise<void> {
  try {
    await body();
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  }
}

test("stat and lstat follow or inspect symlinks and report ENOENT", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-stat-");
  const file = join(dir, "hello.txt");
  const sub = join(dir, "sub");
  const link = join(dir, "link.txt");
  writeFileSync(file, "hello");
  mkdirSync(sub);
  symlinkSync(file, link);

  const stFile = await stat(file);
  assert(stFile.isFile(), "stat on file isFile");
  assert(!stFile.isDirectory(), "stat on file !isDirectory");
  same(`${stFile.size}`, "5", "stat file size");

  const stDir = await stat(sub, { bigint: false });
  assert(stDir.isDirectory(), "stat on dir isDirectory");

  const stLink = await stat(link);
  assert(stLink.isFile(), "stat follows symlink to file");
  assert(!stLink.isSymbolicLink(), "stat does not report symlink");

  const lstLink = await lstat(link, { bigint: false });
  assert(lstLink.isSymbolicLink(), "lstat reports symlink");
  assert(!lstLink.isFile(), "lstat on symlink !isFile");

  let errCode = "";
  try {
    const _missing = await stat(join(dir, "missing.txt"));
  } catch (e) {
    errCode = e.code;
  }
  same(errCode, "ENOENT", "stat on missing throws ENOENT");

  let lerrCode = "";
  try {
    const _missing = await lstat(join(dir, "missing.txt"));
  } catch (e) {
    lerrCode = e.code;
  }
  same(lerrCode, "ENOENT", "lstat on missing throws ENOENT");

  removed(dir);
  });
});

test("unlink removes files and symlinks without touching symlink target", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-unlink-");
  const target = join(dir, "target.txt");
  const link = join(dir, "link.txt");
  writeFileSync(target, "keep");
  symlinkSync(target, link);

  await unlink(link);
  assert(!existsSync(link), "symlink removed");
  assert(existsSync(target), "target preserved");

  await unlink(target);
  assert(!existsSync(target), "target file removed");

  let errCode = "";
  try {
    await unlink(join(dir, "no-such-file"));
  } catch (e) {
    errCode = e.code;
  }
  same(errCode, "ENOENT", "unlink on missing throws ENOENT");

  removed(dir);
  });
});

test("rmdir removes empty dirs, rejects non-empty/files, and supports recursive", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-rmdir-");
  const empty = join(dir, "empty");
  const nonempty = join(dir, "nonempty");
  const file = join(dir, "file.txt");
  mkdirSync(empty);
  mkdirSync(join(nonempty, "nested"), { recursive: true });
  writeFileSync(join(nonempty, "nested", "a.txt"), "a");
  writeFileSync(file, "x");

  await rmdir(empty);
  assert(!existsSync(empty), "empty dir removed");

  let nonEmptyCode = "";
  try {
    await rmdir(nonempty);
  } catch (e) {
    nonEmptyCode = e.code;
  }
  assert(
    nonEmptyCode === "ENOTEMPTY" || nonEmptyCode === "EEXIST",
    `non-empty dir error code: ${nonEmptyCode}`,
  );

  let fileCode = "";
  try {
    await rmdir(file);
  } catch (e) {
    fileCode = e.code;
  }
  same(fileCode, "ENOTDIR", "rmdir on file throws ENOTDIR");

  let missingCode = "";
  try {
    await rmdir(join(dir, "missing"));
  } catch (e) {
    missingCode = e.code;
  }
  same(missingCode, "ENOENT", "rmdir on missing throws ENOENT");

  await rmdir(nonempty, { recursive: true });
  assert(!existsSync(nonempty), "rmdir recursive removes tree");

  removed(dir);
  });
});

test("truncate shrinks, extends, defaults to 0, clamps negative, and validates range", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-truncate-");
  const file = join(dir, "data.bin");
  writeFileSync(file, "abcdefghij");

  await truncate(file, 4);
  same(readFileSync(file, "utf8"), "abcd", "truncate to 4");

  await truncate(file, 7);
  const extended = readFileSync(file);
  same(`${extended.length}`, "7", "truncate extends to 7");
  same(`${extended[4]}`, "0", "extended byte 4 is zero");
  same(`${extended[6]}`, "0", "extended byte 6 is zero");

  await truncate(file);
  same(`${readFileSync(file).length}`, "0", "default truncate empties file");

  writeFileSync(file, "hello");
  await truncate(file, -5);
  same(`${readFileSync(file).length}`, "0", "negative len truncates to 0");

  let rangeCode = "";
  try {
    await truncate(file, 9007199254740992);
  } catch (e) {
    rangeCode = e.code;
  }
  same(rangeCode, "ERR_OUT_OF_RANGE", "out-of-range len");

  let missingCode = "";
  try {
    await truncate(join(dir, "missing.bin"), 0);
  } catch (e) {
    missingCode = e.code;
  }
  same(missingCode, "ENOENT", "truncate missing throws ENOENT");

  removed(dir);
  });
});

test("opendir supports read, readSync, close, for await, recursive, and ERR_DIR_CLOSED", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-opendir-");
  mkdirSync(join(dir, "sub"));
  writeFileSync(join(dir, "a.txt"), "a");
  writeFileSync(join(dir, "sub", "b.txt"), "b");

  // Manual read() and close()
  const handle: Dir = await opendir(dir);
  same(handle.path, dir, "Dir.path matches opened path");
  let names: string[] = [];
  while (true) {
    const entry = await handle.read();
    if (entry === null) break;
    names.push(entry.name);
  }
  names.sort();
  same(names.join(","), "a.txt,sub", "read() yielded all entries");
  await handle.close();

  // Operations after close throw ERR_DIR_CLOSED
  let readAfterClose = "";
  try {
    const _e = await handle.read();
  } catch (e) {
    readAfterClose = e.code;
  }
  same(readAfterClose, "ERR_DIR_CLOSED", "read after close");

  let doubleClose = "";
  try {
    await handle.close();
  } catch (e) {
    doubleClose = e.code;
  }
  same(doubleClose, "ERR_DIR_CLOSED", "double close");

  // for await iteration and automatic close
  const iterHandle = await opendir(dir);
  let iterNames: string[] = [];
  for await (const entry of iterHandle) {
    iterNames.push(entry.name);
  }
  iterNames.sort();
  same(iterNames.join(","), "a.txt,sub", "for await yielded all entries");

  let closedAfterIter = "";
  try {
    const _e = await iterHandle.read();
  } catch (e) {
    closedAfterIter = e.code;
  }
  same(closedAfterIter, "ERR_DIR_CLOSED", "for await closes handle on finish");

  // Early break closes handle
  const breakHandle = await opendir(dir);
  let sawOne = false;
  for await (const _entry of breakHandle) {
    sawOne = true;
    break;
  }
  assert(sawOne, "early break saw one entry");
  let closedAfterBreak = "";
  try {
    const _e = await breakHandle.read();
  } catch (e) {
    closedAfterBreak = e.code;
  }
  same(closedAfterBreak, "ERR_DIR_CLOSED", "early break closes handle");

  // Recursive opendir
  const recHandle = await opendir(dir, { recursive: true });
  let recNames: string[] = [];
  for await (const entry of recHandle) {
    recNames.push(entry.name);
  }
  recNames.sort();
  same(recNames.join(","), "a.txt,b.txt,sub", "recursive opendir");

  // Missing dir throws ENOENT
  let missingCode = "";
  try {
    const _d = await opendir(join(dir, "nope"));
  } catch (e) {
    missingCode = e.code;
  }
  same(missingCode, "ENOENT", "opendir missing throws ENOENT");

  removed(dir);
  });
});

test("chown accepts own uid/gid and -1/-1, and validates range and ENOENT", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-chown-");
  const file = join(dir, "owned.txt");
  writeFileSync(file, "owner");

  const st = await stat(file);
  await chown(file, st.uid, st.gid);
  await chown(file, -1, -1);

  let badUid = "";
  try {
    await chown(file, -2, st.gid);
  } catch (e) {
    badUid = e.code;
  }
  same(badUid, "ERR_OUT_OF_RANGE", "uid < -1 throws ERR_OUT_OF_RANGE");

  let badGid = "";
  try {
    await chown(file, st.uid, 4294967296);
  } catch (e) {
    badGid = e.code;
  }
  same(badGid, "ERR_OUT_OF_RANGE", "gid > u32 max throws ERR_OUT_OF_RANGE");

  let missingCode = "";
  try {
    await chown(join(dir, "missing.txt"), st.uid, st.gid);
  } catch (e) {
    missingCode = e.code;
  }
  same(missingCode, "ENOENT", "chown on missing throws ENOENT");

  removed(dir);
  });
});

test("readFile, writeFile, and appendFile honor encoding, flag, mode, flush, and signal options", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-rwopts-");
  const file = join(dir, "opts.txt");

  // writeFile with flag: "wx" and mode
  await writeFile(file, "hello", { flag: "wx", mode: 0o600, flush: true });
  same(readFileSync(file, "utf8"), "hello", "writeFile wx created file");
  same(`${(statSync(file).mode & 0o777).toString(8)}`, "600", "writeFile mode");

  // writeFile with flag: "wx" on existing file throws EEXIST
  let existsCode = "";
  try {
    await writeFile(file, "again", { flag: "wx" });
  } catch (e) {
    existsCode = e.code;
  }
  same(existsCode, "EEXIST", "writeFile wx throws EEXIST on existing");

  // writeFile with hex and base64 encodings
  const hexFile = join(dir, "hex.txt");
  await writeFile(hexFile, "68656c6c6f", "hex");
  same(readFileSync(hexFile, "utf8"), "hello", "writeFile hex string option");
  same(await readFileText(hexFile, "hex"), "68656c6c6f", "readFileText hex");
  same(
    await readFileText(hexFile, { encoding: "base64", flag: "r" }),
    "aGVsbG8=",
    "readFileText base64 + flag",
  );

  // readFile with flag option returns bytes
  const raw = await readFile(hexFile, { flag: "r" });
  same(`${raw.length}`, "5", "readFile with flag r");

  // readFile with invalid flag throws ERR_INVALID_ARG_VALUE
  let badFlag = "";
  try {
    const _b = await readFile(hexFile, { flag: "nope" });
  } catch (e) {
    badFlag = e.code;
  }
  same(badFlag, "ERR_INVALID_ARG_VALUE", "readFile invalid flag");

  // Aborted signal rejects before I/O
  let ac = new AbortController();
  ac.abort();
  let readAbort = "";
  try {
    const _b = await readFile(hexFile, { signal: ac.signal });
  } catch (e) {
    readAbort = e.code;
  }
  same(readAbort, "ABORT_ERR", "readFile respects aborted signal");

  let writeAbort = "";
  try {
    await writeFile(hexFile, "x", { signal: ac.signal });
  } catch (e) {
    writeAbort = e.code;
  }
  same(writeAbort, "ABORT_ERR", "writeFile respects aborted signal");

  // appendFile with encoding, flag: "a", flag: "ax", flush
  const logFile = join(dir, "log.txt");
  await appendFile(logFile, "6869", { encoding: "hex", flag: "ax", flush: true });
  same(readFileSync(logFile, "utf8"), "hi", "appendFile hex + ax");

  let axExists = "";
  try {
    await appendFile(logFile, "!", { flag: "ax" });
  } catch (e) {
    axExists = e.code;
  }
  same(axExists, "EEXIST", "appendFile ax throws EEXIST on existing");

  await appendFile(logFile, " there", { encoding: "utf8", flag: "a" });
  same(readFileSync(logFile, "utf8"), "hi there", "appendFile utf8 + a");

  removed(dir);
  });
});

test("mkdtemp, readlink, and realpath accept Node encoding options", async () => {
  await run(async () => {
  const dir = scratch("fish-fsp-pathopts-");

  // mkdtemp with string and object options
  const d1 = await mkdtemp(join(dir, "a-"), "utf8");
  assert(existsSync(d1), "mkdtemp utf8 created dir");
  const d2 = await mkdtemp(join(dir, "b-"), { encoding: "utf8" });
  assert(existsSync(d2), "mkdtemp { encoding: utf8 } created dir");
  const d3Hex = await mkdtemp(join(dir, "c-"), { encoding: "hex" });
  const d3Decoded = Buffer.from(d3Hex, "hex").toString("utf8");
  assert(existsSync(d3Decoded), "mkdtemp { encoding: hex } matches created dir");

  // readlink with string and object options
  const target = join(dir, "t.txt");
  const link = join(dir, "l.txt");
  writeFileSync(target, "ok");
  symlinkSync("t.txt", link);
  same(await readlink(link), "t.txt", "readlink default");
  same(await readlink(link, "utf8"), "t.txt", "readlink utf8");
  same(
    await readlink(link, { encoding: "hex" }),
    Buffer.from("t.txt", "utf8").toString("hex"),
    "readlink hex",
  );

  // realpath with string and object options
  const rpDefault = await realpath(link);
  const rpUtf8 = await realpath(link, "utf8");
  const rpObj = await realpath(link, { encoding: "utf8" });
  const rpB64 = await realpath(link, { encoding: "base64" });
  same(rpUtf8, rpDefault, "realpath utf8 matches default");
  same(rpObj, rpDefault, "realpath { encoding: utf8 } matches default");
  same(
    rpB64,
    Buffer.from(rpDefault, "utf8").toString("base64"),
    "realpath base64 matches default",
  );

  // Invalid encoding rejected
  let badEnc = "";
  try {
    const _r = await realpath(link, "not-an-encoding");
  } catch (e) {
    badEnc = e.code;
  }
  same(badEnc, "ERR_INVALID_ARG_VALUE", "invalid encoding rejected");

  removed(dir);
  });
});
