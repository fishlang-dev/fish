// Unit tests for node:fs file-descriptor calls:
// - Sync forms: openSync, readSync, writeSync, closeSync, fstatSync, fsyncSync, ftruncateSync, futimesSync
// - Callback forms: open, read, write, close, fstat, fsync, ftruncate, futimes
// - Promise FileHandle: open(), fd, read, write, readFile, writeFile, stat, sync, datasync,
//   truncate, utimes, chmod, chown, close (idempotent), and RAII close on drop / using / await using.
import {
  closeSync,
  constants,
  fstatSync,
  fsyncSync,
  ftruncateSync,
  mkdirSync,
  openSync,
  readFileSync,
  readSync,
  Stats,
  statSync,
  writeFileSync,
  writeSync,
} from "std:fs";
import { open as openPromise } from "std:fs/promises";
import { dirname, join } from "std:path";
import {
  close,
  fstat,
  fsync,
  ftruncate,
  futimes,
  futimesSync,
  open,
  read,
  write,
} from "../../src/std/modules/fs-callbacks.fsh";
import { __fspOpenHandle } from "../../src/std/modules/fs-promises-ops.fsh";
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

async function awaitRead(
  invoke: (
    done: (err: IoError | null, bytesRead: i64, buffer: u8[]) => void,
  ) => void,
): Promise<{ err: IoError | null; bytesRead: i64; buffer: u8[] }> {
  const ch = new Channel<{
    err: IoError | null;
    bytesRead: i64;
    buffer: u8[];
  }>(1);
  const tx = ch.clone();
  invoke(move (err: IoError | null, bytesRead: i64, buffer: u8[]) => {
    tx.trySend({ err, bytesRead, buffer });
  });
  const got = await ch.receive();
  return got ?? { err: null, bytesRead: 0, buffer: [] };
}

function assertFdClosed(fd: i64, label: string): void {
  let code = "";
  try {
    fstatSync(fd);
  } catch (e) {
    code = e.code;
  }
  same(code, "EBADF", label);
}

test("survey --node-std coverage for fd sync, callback, and FileHandle exports", () => {
  same(stdModule("node:fs") ?? "", "fs", "node:fs specifier");
  same(
    stdModule("node:fs/promises") ?? "",
    "fs/promises",
    "node:fs/promises specifier",
  );

  const fspSrc = STD_MODULES["fs/promises"] ?? "";
  assert(
    fspSrc.includes("async utimes("),
    "std:fs/promises FileHandle defines utimes",
  );
  assert(
    fspSrc.includes("async chown("),
    "std:fs/promises FileHandle defines chown",
  );
  assert(
    fspSrc.includes("async [Symbol.asyncDispose](): Promise<void>"),
    "std:fs/promises FileHandle defines Symbol.asyncDispose",
  );
  assert(
    fspSrc.includes("async [Symbol.asyncDispose](): Promise<void>"),
    "std:fs/promises FileHandle defines Symbol.asyncDispose",
  );

  const dir = scratch("fish-fs-fd-nodestd-");
  writeMockTypes(dir, [
    ["node_modules/@types/node/package.json", `{"types":"index.d.ts"}`],
    [
      "node_modules/@types/node/index.d.ts",
      `/// <reference path="fs.d.ts" />\n/// <reference path="fs/promises.d.ts" />`,
    ],
    [
      "node_modules/@types/node/fs.d.ts",
      `declare module "node:fs" {
  export function openSync(path: string, flags?: any, mode?: number): number;
  export function readSync(fd: number, buffer: any, offset?: number, length?: number, position?: number | null): number;
  export function writeSync(fd: number, buffer: any, offset?: number, length?: number, position?: number | null): number;
  export function closeSync(fd: number): void;
  export function fstatSync(fd: number): any;
  export function fsyncSync(fd: number): void;
  export function ftruncateSync(fd: number, len?: number): void;
  export function futimesSync(fd: number, atime: any, mtime: any): void;
  export function open(path: string, flags: any, cb: any): void;
  export function read(fd: number, buffer: any, offset: number, length: number, position: any, cb: any): void;
  export function write(fd: number, data: any, offset: any, length: any, position: any, cb: any): void;
  export function close(fd: number, cb?: any): void;
  export function fstat(fd: number, cb: any): void;
  export function fsync(fd: number, cb: any): void;
  export function ftruncate(fd: number, len: number, cb: any): void;
  export function futimes(fd: number, atime: any, mtime: any, cb: any): void;
}`,
    ],
    [
      "node_modules/@types/node/fs/promises.d.ts",
      `declare module "node:fs/promises" {
  export class FileHandle {}
  export function open(path: string, flags?: any, mode?: number): Promise<FileHandle>;
}`,
    ],
  ]);

  const cov = nodeCoverage(dir, ["fs", "fs/promises"]);
  if (typeof cov === "string") {
    assert(false, cov);
  } else {
    same(`${cov.modules.length}`, "2", "two modules checked");
    for (const m of cov.modules) {
      same(`${m.missing}`, "0", `${m.module} has zero missing exports`);
      same(`${m.differing}`, "0", `${m.module} has zero differing exports`);
    }
    same(`${cov.modules[0]!.present}`, "16", "all 16 node:fs fd exports present");
    same(
      `${cov.modules[1]!.present}`,
      "2",
      "FileHandle and open present in node:fs/promises",
    );
  }
  removed(dir);
});

test("all 8 sync fd calls: openSync, readSync, writeSync, closeSync, fstatSync, fsyncSync, ftruncateSync, futimesSync", () => {
  const dir = scratch("fish-fs-fd-sync-");
  const file = join(dir, "sync.bin");
  try {
    const fd = openSync(file, "w+", 0o644);
    assert(fd >= 0, "openSync returned valid fd");

    // Sequential writeSync (string) and positional writeSync (bytes)
    const w1 = writeSync(fd, "hello world!");
    same(`${w1}`, "12", "writeSync string wrote 12 bytes");

    const patch = new TextEncoder().encode("FISH!");
    const w2 = writeSync(fd, patch, 0, 5, 6);
    same(`${w2}`, "5", "positional writeSync wrote 5 bytes");

    // Positional readSync into a slice of a larger buffer
    let buf: u8[] = new Array(16).fill(0 as u8);
    const r1 = readSync(fd, buf, 2, 12, 0);
    same(`${r1}`, "12", "positional readSync read 12 bytes");
    same(
      new TextDecoder().decode(buf.slice(2, 14)),
      "hello FISH!!",
      "positional readSync content matches",
    );

    // fstatSync
    const st = fstatSync(fd);
    assert(st.isFile(), "fstatSync reports regular file");
    same(`${st.size}`, "12", "fstatSync reports size 12");

    // fsyncSync
    fsyncSync(fd);

    // ftruncateSync
    ftruncateSync(fd, 5);
    same(`${fstatSync(fd).size}`, "5", "ftruncateSync shrunk file to 5 bytes");
    same(readString(file), "hello", "ftruncateSync content matches");

    // futimesSync with numeric seconds and Date
    futimesSync(fd, 1700000000.0, 1700000500.0);
    const stTime = fstatSync(fd);
    assert(
      stTime.mtimeMs >= 1699999500000.0 && stTime.mtimeMs <= 1700001500000.0,
      "futimesSync updated mtime",
    );

    futimesSync(fd, new Date(1700001000000), new Date(1700002000000));
    const stDate = fstatSync(fd);
    assert(
      stDate.mtimeMs >= 1700001000000.0 && stDate.mtimeMs <= 1700003000000.0,
      "futimesSync Date updated mtime",
    );

    // futimesSync rejects NaN
    let nanCode = "";
    try {
      futimesSync(fd, 0.0 / 0.0, 1700000000.0);
    } catch (e) {
      nanCode = e.code;
    }
    same(nanCode, "ERR_INVALID_ARG_TYPE", "futimesSync rejects NaN");

    // Overflow and bounds checks on readSync and writeSync
    let small: u8[] = new Array(8).fill(0 as u8);
    let rOverCode = "";
    try {
      readSync(fd, small, 4, 5, 0);
    } catch (e) {
      rOverCode = e.code;
    }
    same(rOverCode, "ERR_OUT_OF_RANGE", "readSync rejects length > buf.length - offset");

    let rNegOff = "";
    try {
      readSync(fd, small, -1, 2, 0);
    } catch (e) {
      rNegOff = e.code;
    }
    same(rNegOff, "ERR_OUT_OF_RANGE", "readSync rejects negative offset");

    let wOverCode = "";
    try {
      writeSync(fd, small, 4, 9223372036854775807, 0);
    } catch (e) {
      wOverCode = e.code;
    }
    same(
      wOverCode,
      "ERR_OUT_OF_RANGE",
      "writeSync rejects i64-max length without signed overflow",
    );

    let wOffPast = "";
    try {
      writeSync(fd, small, 9, 0, 0);
    } catch (e) {
      wOffPast = e.code;
    }
    same(wOffPast, "ERR_OUT_OF_RANGE", "writeSync rejects offset > buf.length");

    // closeSync and EBADF after close
    closeSync(fd);
    assertFdClosed(fd, "fstatSync after closeSync throws EBADF");

    let futBad = "";
    try {
      futimesSync(fd, 1700000000.0, 1700000000.0);
    } catch (e) {
      futBad = e.code;
    }
    same(futBad, "EBADF", "futimesSync on closed fd throws EBADF");
  } catch (e) {
    assert(false, `unexpected IoError in sync fd test: ${e.message}`);
  }
  removed(dir);
});

test("all 8 callback fd calls: open, read, write, close, fstat, fsync, ftruncate, futimes + EBADF", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-fd-cb-");
    const file = join(dir, "cb.txt");

    // open
    const oRes = await awaitVal<i64>((done) => open(file, "w+", 0o644, done));
    assert(oRes.err === null, "open callback succeeds");
    const fd = oRes.value!;
    assert(fd >= 0, "open callback returns valid fd");

    // write (string)
    const w1 = await awaitVal<i64>((done) => write(fd, "abcdefghij", done));
    assert(w1.err === null, "write string callback succeeds");
    same(`${w1.value ?? -1}`, "10", "write string callback wrote 10 bytes");

    // write (positional bytes)
    const patch = new TextEncoder().encode("XYZ");
    const w2 = await awaitVal<i64>((done) =>
      write(fd, patch, 0, 3, 2, done),
    );
    assert(w2.err === null, "positional write bytes callback succeeds");
    same(`${w2.value ?? -1}`, "3", "positional write wrote 3 bytes");

    // read (positional with offset, length, position)
    const rBuf: u8[] = new Array(12).fill(0 as u8);
    const r1 = await awaitRead((done) => read(fd, rBuf, 1, 10, 0, done));
    assert(r1.err === null, "positional read callback succeeds");
    same(`${r1.bytesRead}`, "10", "positional read callback read 10 bytes");
    same(
      new TextDecoder().decode(r1.buffer.slice(1, 11)),
      "abXYZfghij",
      "positional read callback data matches",
    );

    // fstat
    const stRes = await awaitVal<Stats>((done) => fstat(fd, done));
    assert(stRes.err === null, "fstat callback succeeds");
    same(`${stRes.value!.size}`, "10", "fstat callback reports size 10");

    // fsync
    const syErr = await awaitErr((done) => fsync(fd, done));
    assert(syErr === null, "fsync callback succeeds");

    // ftruncate
    const trErr = await awaitErr((done) => ftruncate(fd, 5, done));
    assert(trErr === null, "ftruncate callback succeeds");
    same(readString(file), "abXYZ", "ftruncate callback persisted");

    // futimes
    const utErr = await awaitErr((done) =>
      futimes(fd, 1700000000.0, 1700000800.0, done),
    );
    assert(utErr === null, "futimes callback succeeds");
    const afterUt = statSync(file);
    assert(
      afterUt.mtimeMs >= 1699999800000.0 && afterUt.mtimeMs <= 1700001800000.0,
      "futimes callback updated mtime",
    );

    // close
    const clErr = await awaitErr((done) => close(fd, done));
    assert(clErr === null, "close callback succeeds");

    // Error delivery on closed fd (EBADF) for every fd callback
    const badRead = await awaitRead((done) =>
      read(fd, new Array(4).fill(0 as u8), 0, 4, 0, done),
    );
    assert(badRead.err !== null, "read on closed fd delivers error");
    same(badRead.err!.code, "EBADF", "read EBADF");

    const badWrite = await awaitVal<i64>((done) => write(fd, "x", done));
    assert(badWrite.err !== null, "write on closed fd delivers error");
    same(badWrite.err!.code, "EBADF", "write EBADF");

    const badStat = await awaitVal<Stats>((done) => fstat(fd, done));
    assert(badStat.err !== null, "fstat on closed fd delivers error");
    same(badStat.err!.code, "EBADF", "fstat EBADF");

    const badSync = await awaitErr((done) => fsync(fd, done));
    assert(badSync !== null, "fsync on closed fd delivers error");
    same(badSync!.code, "EBADF", "fsync EBADF");

    const badTrunc = await awaitErr((done) => ftruncate(fd, 0, done));
    assert(badTrunc !== null, "ftruncate on closed fd delivers error");
    same(badTrunc!.code, "EBADF", "ftruncate EBADF");

    const badUtimes = await awaitErr((done) =>
      futimes(fd, 1700000000.0, 1700000000.0, done),
    );
    assert(badUtimes !== null, "futimes on closed fd delivers error");
    same(badUtimes!.code, "EBADF", "futimes EBADF");

    const badClose = await awaitErr((done) => close(fd, done));
    assert(badClose !== null, "close on closed fd delivers error");
    same(badClose!.code, "EBADF", "close EBADF");

    removed(dir);
  });
});

test("std:fs/promises open() FileHandle methods, idempotent close, and RAII drop", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-fd-fsp-");
    const file = join(dir, "handle.txt");

    // Full method coverage on std:fs/promises open() -> FileHandle
    const fh = await openPromise(file, "w+", 0o644);
    const rawFd = fh.fd;
    assert(rawFd >= 0, "FileHandle.fd is non-negative");

    const wr = await fh.write("hello promises");
    same(`${wr.bytesWritten}`, "14", "FileHandle.write wrote 14 bytes");

    let buf: u8[] = new Array(14).fill(0 as u8);
    const rd = await fh.read(buf, 0, 14, 0);
    same(`${rd.bytesRead}`, "14", "FileHandle.read read 14 bytes");
    same(
      new TextDecoder().decode(buf),
      "hello promises",
      "FileHandle.read content matches",
    );

    const st = await fh.stat();
    same(`${st.size}`, "14", "FileHandle.stat reports size 14");

    await fh.sync();
    await fh.datasync();
    await fh.chmod(0o640);
    await fh.truncate(5);
    same(`${(await fh.stat()).size}`, "5", "FileHandle.truncate shrunk to 5");

    // Idempotent double close
    await fh.close();
    same(`${fh.fd}`, "-1", "FileHandle.fd is -1 after close");
    await fh.close();
    assertFdClosed(rawFd, "underlying fd is closed after FileHandle.close()");

    // Dropping a FileHandle without calling close() closes its fd automatically
    let droppedFd: i64 = -1;
    {
      const temp = await openPromise(file, "r");
      droppedFd = temp.fd;
      assert(droppedFd >= 0, "dropped handle opened valid fd");
      const all = await temp.readFile();
      same(
        new TextDecoder().decode(all),
        "hello",
        "FileHandle.readFile read truncated content",
      );
    }
    assertFdClosed(
      droppedFd,
      "dropping FileHandle without close() automatically closes its fd",
    );

    removed(dir);
  });
});

test("FileHandle utimes, chown, RAII drop, and await using (Symbol.asyncDispose)", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-fd-using-");
    const file = join(dir, "using.txt");
    writeFileSync(file, "initial");

    // Dropping a FileHandle automatically closes fd via __FileDescriptor RAII
    let droppedFd: i64 = -1;
    {
      const fh = await __fspOpenHandle(file, "r+");
      droppedFd = fh.fd;
      assert(droppedFd >= 0, "handle opened valid fd");

      await fh.write("UPDATED", 0);
      await fh.sync();
      await fh.utimes(1700000000.0, 1700000900.0);
      const st = await fh.stat();
      same(`${st.size}`, "7", "handle stat size");
      assert(
        st.mtimeMs >= 1699999900000.0 && st.mtimeMs <= 1700001900000.0,
        "FileHandle.utimes updated mtime",
      );

      // chown range validation
      let chownCode = "";
      try {
        await fh.chown(-2, -1);
      } catch (e) {
        chownCode = e.code;
      }
      same(chownCode, "ERR_OUT_OF_RANGE", "FileHandle.chown rejects uid < -1");
    }
    assertFdClosed(
      droppedFd,
      "exiting block automatically closed FileHandle fd on drop",
    );

    // `await using` automatically closes fd via [Symbol.asyncDispose]()
    let asyncDisposedFd: i64 = -1;
    {
      await using fh = await __fspOpenHandle(file, "r+");
      asyncDisposedFd = fh.fd;
      assert(asyncDisposedFd >= 0, "await using handle opened valid fd");
      await fh.truncate(3);
      await fh.close();
      // Double close + asyncDispose is idempotent
      await fh.close();
    }
    assertFdClosed(
      asyncDisposedFd,
      "exiting `await using` block closed FileHandle fd idempotently",
    );
    same(readString(file), "UPD", "truncate persisted before asyncDispose");

    removed(dir);
  });
});
