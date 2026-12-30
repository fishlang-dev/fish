// Unit tests for node:fs file streams (createReadStream, createWriteStream, ReadStream,
// WriteStream) and async/sync helpers (copyFile, cp, access, appendFile, glob, globSync).
import {
  chmodSync,
  constants,
  existsSync,
  fstatSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  readlinkSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import {
  access,
  appendFile,
  copyFile,
  cp,
  createReadStream,
  createWriteStream,
  glob,
  globSync,
  ReadStream,
  WriteStream,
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

async function run(body: () => Promise<void> throws IoError): Promise<void> {
  try {
    await body();
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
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

test("node:fs registration and survey --node-std coverage for streams and helpers", () => {
  const src = STD_MODULES["fs"];
  assert(src !== undefined, "STD_MODULES entry for fs");
  const text = src!;
  assert(
    text.indexOf('from "std:path";') === text.lastIndexOf('from "std:path";'),
    "concatenated std:fs should strip standalone fs-streams.fsh import header",
  );
  same(stdModule("node:fs") ?? "", "fs", "node:fs specifier");
  same(stdModule("std:fs") ?? "", "fs", "std:fs specifier");
  same(stdModule("fs") ?? "", "fs", "bare fs specifier");

  const dir = scratch("fish-fs-streams-nodestd-");
  writeMockTypes(dir, [
    ["node_modules/@types/node/package.json", `{"types":"index.d.ts"}`],
    [
      "node_modules/@types/node/index.d.ts",
      `/// <reference path="fs.d.ts" />`,
    ],
    [
      "node_modules/@types/node/fs.d.ts",
      `declare module "node:fs" {
  export class ReadStream {}
  export class WriteStream {}
  export function createReadStream(path: string, options?: any): ReadStream;
  export function createWriteStream(path: string, options?: any): WriteStream;
  export function copyFile(src: string, dest: string, mode?: number): Promise<void>;
  export function cp(src: string, dest: string, options?: any): Promise<void>;
  export function access(path: string, mode?: number): Promise<void>;
  export function appendFile(path: string, data: any, options?: any): Promise<void>;
  export function glob(pattern: string | string[], options?: any): AsyncGenerator<string>;
  export function globSync(pattern: string | string[], options?: any): string[];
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
    same(`${m.present}`, "10", "all 10 checked exports present");
  }
  removed(dir);
});

test("createReadStream for await, highWaterMark, start/end range, and encoding", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-readstream-");
    const file = join(dir, "alphabet.txt");
    writeFileSync(file, "abcdefghijklmnopqrstuvwxyz");

    // Full read with small highWaterMark to verify chunking.
    const rs = createReadStream(file, { highWaterMark: 10 });
    assert(rs instanceof ReadStream, "returns ReadStream");
    let chunks: string[] = [];
    for await (const chunk of rs) {
      chunks.push(new TextDecoder().decode(chunk));
    }
    same(`${chunks.length}`, "3", "26 bytes at hwm 10 yields 3 chunks");
    same(chunks[0]!, "abcdefghij", "first chunk");
    same(chunks[1]!, "klmnopqrst", "second chunk");
    same(chunks[2]!, "uvwxyz", "third chunk");
    same(`${rs.bytesRead}`, "26", "bytesRead matches total");
    assert(rs.closed, "stream closed after EOF");
    same(`${rs.fd}`, "-1", "fd cleared after close");

    // start/end inclusive byte range.
    const ranged = createReadStream(file, { start: 2, end: 7, highWaterMark: 4 });
    let rangedText = "";
    let rangedCount: i64 = 0;
    for await (const chunk of ranged) {
      rangedText += new TextDecoder().decode(chunk);
      rangedCount++;
    }
    same(rangedText, "cdefgh", "start=2, end=7 inclusive reads 6 bytes");
    same(`${rangedCount}`, "2", "6 bytes at hwm 4 yields 2 chunks");
    same(`${ranged.bytesRead}`, "6", "ranged bytesRead");

    // encoding option and text() async iterator.
    const hexStream = createReadStream(file, {
      start: 0,
      end: 3,
      encoding: "hex",
      highWaterMark: 2,
    });
    same(hexStream.encoding ?? "", "hex", "encoding stored");
    let hexOut = "";
    for await (const part of hexStream.text()) {
      hexOut += part;
    }
    same(hexOut, "61626364", "text() decodes with configured encoding");

    // end === i64::MAX must not overflow remaining-byte arithmetic.
    const maxEnd = createReadStream(file, {
      start: 0,
      end: 9223372036854775807,
      highWaterMark: 10,
    });
    let maxEndText = "";
    for await (const chunk of maxEnd) {
      maxEndText += new TextDecoder().decode(chunk);
    }
    same(
      maxEndText,
      "abcdefghijklmnopqrstuvwxyz",
      "end: i64::MAX reads full file without overflow",
    );

    // Invalid ranges and negative sentinels throw ERR_OUT_OF_RANGE.
    let badRange = "";
    try {
      const _bad = createReadStream(file, { start: 10, end: 5 });
    } catch (e) {
      badRange = e.code;
    }
    same(badRange, "ERR_OUT_OF_RANGE", "start > end throws ERR_OUT_OF_RANGE");

    let negEnd = "";
    try {
      const _bad = createReadStream(file, { end: -1 });
    } catch (e) {
      negEnd = e.code;
    }
    same(negEnd, "ERR_OUT_OF_RANGE", "negative end throws ERR_OUT_OF_RANGE");

    let negReadStart = "";
    try {
      const _bad = createReadStream(file, { start: -1 });
    } catch (e) {
      negReadStart = e.code;
    }
    same(
      negReadStart,
      "ERR_OUT_OF_RANGE",
      "negative ReadStream start throws ERR_OUT_OF_RANGE",
    );

    let negReadFd = "";
    try {
      const _bad = createReadStream(file, { fd: -1 });
    } catch (e) {
      negReadFd = e.code;
    }
    same(
      negReadFd,
      "ERR_OUT_OF_RANGE",
      "negative ReadStream fd throws ERR_OUT_OF_RANGE",
    );

    let negWriteStart = "";
    try {
      const _bad = createWriteStream(join(dir, "bad-ws.txt"), { start: -1 });
    } catch (e) {
      negWriteStart = e.code;
    }
    same(
      negWriteStart,
      "ERR_OUT_OF_RANGE",
      "negative WriteStream start throws ERR_OUT_OF_RANGE",
    );

    let negWriteFd = "";
    try {
      const _bad = createWriteStream(join(dir, "bad-ws2.txt"), { fd: -1 });
    } catch (e) {
      negWriteFd = e.code;
    }
    same(
      negWriteFd,
      "ERR_OUT_OF_RANGE",
      "negative WriteStream fd throws ERR_OUT_OF_RANGE",
    );

    removed(dir);
  });
});

test("createReadStream early break closes fd cleanly (RAII)", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-readstream-break-");
    const file = join(dir, "big.txt");
    writeFileSync(file, "0123456789abcdefghijklmnopqrstuvwxyz");

    const rs = createReadStream(file, { highWaterMark: 4 });
    const rawFd = rs.fd;
    assert(rawFd >= 0, "fd is open before iteration");

    let seen: i64 = 0;
    for await (const _chunk of rs) {
      seen++;
      if (seen === 2) break;
    }
    same(`${seen}`, "2", "loop broke after 2 chunks");
    assert(rs.closed, "ReadStream closed on early break");
    same(`${rs.fd}`, "-1", "fd reset to -1 on early break");

    let closedErr = "";
    try {
      fstatSync(rawFd);
    } catch (e) {
      closedErr = e.code;
    }
    same(closedErr, "EBADF", "underlying OS fd is actually closed");

    // Scoped `using` closes fd even if never iterated.
    let scopedFd: i64 = -1;
    {
      using s = createReadStream(file);
      scopedFd = s.fd;
      assert(scopedFd >= 0, "scoped fd open");
    }
    let scopedErr = "";
    try {
      fstatSync(scopedFd);
    } catch (e) {
      scopedErr = e.code;
    }
    same(scopedErr, "EBADF", "using disposal closes uniterated fd");

    removed(dir);
  });
});

test("createWriteStream write, end, flags append, start offset, and pipe", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-writestream-");
    const out = join(dir, "out.txt");

    // Basic write + end with small highWaterMark to exercise buffering + flushing.
    const ws = createWriteStream(out, { highWaterMark: 4 });
    assert(ws instanceof WriteStream, "returns WriteStream");
    await ws.write("hello");
    await ws.write(new TextEncoder().encode(", "));
    await ws.end("world!");
    assert(ws.writableEnded, "writableEnded after end()");
    assert(ws.closed, "closed after end()");
    same(`${ws.bytesWritten}`, "13", "bytesWritten matches");
    same(readString(out), "hello, world!", "written contents match");

    // Write after end throws ERR_STREAM_WRITE_AFTER_END.
    let afterEnd = "";
    try {
      await ws.write("more");
    } catch (e) {
      afterEnd = e.code;
    }
    same(afterEnd, "ERR_STREAM_WRITE_AFTER_END", "write after end rejected");

    // Append mode (`flags: "a"`).
    const appender = createWriteStream(out, { flags: "a" });
    await appender.write(" + appended");
    await appender.end();
    same(readString(out), "hello, world! + appended", "flags: a appends");

    // Overwrite at explicit `start` offset (`flags: "r+"`).
    const patcher = createWriteStream(out, { flags: "r+", start: 7 });
    await patcher.end("FISH!");
    same(readString(out), "hello, FISH!! + appended", "start offset writes in place");

    // Pipe ReadStream into WriteStream.
    const piped = join(dir, "piped.txt");
    const srcStream = createReadStream(out, { highWaterMark: 5 });
    const dstStream = createWriteStream(piped, { highWaterMark: 7 });
    await srcStream.pipe(dstStream);
    assert(srcStream.closed, "source closed after pipe");
    assert(dstStream.closed, "dest closed after pipe");
    same(readString(piped), "hello, FISH!! + appended", "piped file matches source");

    // Pipe with `{ end: false }` keeps dest open for trailing write.
    const piped2 = join(dir, "piped2.txt");
    const src2 = createReadStream(out, { start: 0, end: 4 });
    const dst2 = createWriteStream(piped2);
    await src2.pipe(dst2, { end: false });
    assert(!dst2.closed, "dest stays open with end: false");
    await dst2.end(" tail");
    same(readString(piped2), "hello tail", "trailing write after pipe(end: false)");

    // Pipe via std's ReadableStream.pipeTo(WritableStream).
    const piped3 = join(dir, "piped3.txt");
    const src3 = createReadStream(out, { start: 0, end: 4 });
    const dst3 = createWriteStream(piped3);
    const readable3 = src3.readable();
    const sink3 = dst3.writable();
    try {
      await readable3.pipeTo(sink3);
    } catch (e) {
      assert(false, `pipeTo failed: ${e.message}`);
    }
    same(readString(piped3), "hello", "readable().pipeTo(writable()) works");

    removed(dir);
  });
});

test("ReadStream and WriteStream refuse Node event methods with a clear reason", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-events-");
    const file = join(dir, "ev.txt");
    writeFileSync(file, "abc");

    using rs = createReadStream(file);
    let rsOnMsg = "";
    try {
      rs.on("data", () => {});
    } catch (e) {
      rsOnMsg = e.message;
    }
    assert(
      rsOnMsg.includes("for await") && rsOnMsg.includes("pipe"),
      `ReadStream.on should point to for await / pipe, got: ${rsOnMsg}`,
    );

    let rsOnceMsg = "";
    try {
      rs.once("end");
    } catch (e) {
      rsOnceMsg = e.message;
    }
    assert(
      rsOnceMsg.includes("for await") && rsOnceMsg.includes("pipe"),
      `ReadStream.once should point to for await / pipe, got: ${rsOnceMsg}`,
    );

    using ws = createWriteStream(join(dir, "ev-out.txt"));
    let wsOnMsg = "";
    try {
      ws.on("finish", () => {});
    } catch (e) {
      wsOnMsg = e.message;
    }
    assert(
      wsOnMsg.includes("write") && wsOnMsg.includes("pipe"),
      `WriteStream.on should explain alternative, got: ${wsOnMsg}`,
    );

    let wsOnceMsg = "";
    try {
      ws.once("drain");
    } catch (e) {
      wsOnceMsg = e.message;
    }
    assert(
      wsOnceMsg.includes("write") && wsOnceMsg.includes("pipe"),
      `WriteStream.once should explain alternative, got: ${wsOnceMsg}`,
    );

    removed(dir);
  });
});

test("copyFile, cp (file, recursive, force/errorOnExist, symlink cycle safety)", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-copy-");
    const a = join(dir, "a.txt");
    const b = join(dir, "b.txt");
    writeFileSync(a, "alpha");

    await copyFile(a, b);
    same(readString(b), "alpha", "copyFile copies contents");

    let exclCode = "";
    try {
      await copyFile(a, b, constants.COPYFILE_EXCL);
    } catch (e) {
      exclCode = e.code;
    }
    same(exclCode, "EEXIST", "COPYFILE_EXCL fails when dest exists");

    // cp single file + force / errorOnExist.
    const c = join(dir, "c.txt");
    await cp(a, c);
    same(readString(c), "alpha", "cp single file");

    writeFileSync(a, "updated");
    await cp(a, c, { force: false });
    same(readString(c), "alpha", "cp force: false preserves existing");

    let existCode = "";
    try {
      await cp(a, c, { force: false, errorOnExist: true });
    } catch (e) {
      existCode = e.code;
    }
    same(existCode, "ERR_FS_CP_EEXIST", "errorOnExist throws ERR_FS_CP_EEXIST");

    await cp(a, c, { force: true });
    same(readString(c), "updated", "cp force: true overwrites");

    // Recursive directory copy with nested directory and a symlink cycle.
    const srcDir = join(dir, "tree");
    const subDir = join(srcDir, "sub");
    mkdirSync(subDir, { recursive: true });
    writeFileSync(join(srcDir, "root.txt"), "root");
    writeFileSync(join(subDir, "leaf.txt"), "leaf");
    symlinkSync("..", join(subDir, "loop"));

    // Without recursive: true, copying a directory throws ERR_FS_EISDIR.
    let noRecCode = "";
    try {
      await cp(srcDir, join(dir, "no-rec"));
    } catch (e) {
      noRecCode = e.code;
    }
    same(noRecCode, "ERR_FS_EISDIR", "dir copy without recursive throws");

    // Default (dereference: false) copies the symlink as a symlink without recursing.
    const dstDir = join(dir, "tree-copy");
    await cp(srcDir, dstDir, { recursive: true });
    same(readString(join(dstDir, "root.txt")), "root", "copied root.txt");
    same(readString(join(dstDir, "sub", "leaf.txt")), "leaf", "copied leaf.txt");
    const copiedLink = lstatSync(join(dstDir, "sub", "loop"));
    assert(copiedLink.isSymbolicLink(), "cyclic symlink preserved as symlink");
    assert(
      readlinkSync(join(dstDir, "sub", "loop")).length > 0,
      "copied symlink has target",
    );

    // With dereference: true, symlink cycle is detected and throws instead of recursing infinitely.
    let cycleCode = "";
    try {
      await cp(srcDir, join(dir, "tree-deref"), {
        recursive: true,
        dereference: true,
      });
    } catch (e) {
      cycleCode = e.code;
    }
    same(cycleCode, "ERR_FS_CP_EINVAL", "dereference detects symlink cycle");

    // Symlink-mediated copy-into-self: cp("real", "link/sub", { recursive: true }) where link -> real.
    const realDir = join(dir, "real");
    mkdirSync(realDir);
    writeFileSync(join(realDir, "item.txt"), "data");
    const linkToReal = join(dir, "link");
    symlinkSync(realDir, linkToReal);

    let symlinkSubCode = "";
    try {
      await cp(realDir, join(linkToReal, "sub"), { recursive: true });
    } catch (e) {
      symlinkSubCode = e.code;
    }
    same(
      symlinkSubCode,
      "ERR_FS_CP_EINVAL",
      "symlink-mediated copy into self throws ERR_FS_CP_EINVAL",
    );

    let symlinkSameCode = "";
    try {
      await cp(realDir, linkToReal, { recursive: true });
    } catch (e) {
      symlinkSameCode = e.code;
    }
    same(
      symlinkSameCode,
      "ERR_FS_CP_EINVAL",
      "symlink-mediated copy onto self throws ERR_FS_CP_EINVAL",
    );

    removed(dir);
  });
});

test("access and appendFile", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-access-append-");
    const file = join(dir, "log.txt");

    // Missing file fails access with ENOENT.
    let missingCode = "";
    try {
      await access(file, constants.F_OK);
    } catch (e) {
      missingCode = e.code;
    }
    same(missingCode, "ENOENT", "access on missing file throws ENOENT");

    // appendFile creates missing file, then appends string, bytes, and hex.
    await appendFile(file, "first\n");
    await access(file, constants.F_OK);
    await access(file, constants.R_OK);
    await access(file, constants.W_OK);

    await appendFile(file, new TextEncoder().encode("second\n"));
    await appendFile(file, "6869", { encoding: "hex" });
    same(readString(file), "first\nsecond\nhi", "appendFile accumulates writes");

    // Read-only file fails W_OK (unless running as root).
    chmodSync(file, 0o444);
    await access(file, constants.R_OK);
    chmodSync(file, 0o644);

    removed(dir);
  });
});

test("glob and globSync match patterns, cwd, exclude, and skip symlink cycles", async () => {
  await run(async () => {
    const dir = scratch("fish-fs-glob-");
    mkdirSync(join(dir, "src", "nested"), { recursive: true });
    mkdirSync(join(dir, "dist"), { recursive: true });
    writeFileSync(join(dir, "README.md"), "hi");
    writeFileSync(join(dir, "src", "a.fsh"), "");
    writeFileSync(join(dir, "src", "nested", "b.fsh"), "");
    writeFileSync(join(dir, "dist", "out.fsh"), "");
    // Symlink cycle inside src should never cause infinite recursion.
    symlinkSync("..", join(dir, "src", "nested", "cycle"));

    let asyncFound: string[] = [];
    for await (const p of glob("**/*.fsh", { cwd: dir, exclude: ["dist/**"] })) {
      asyncFound.push(p);
    }
    asyncFound.sort();
    same(
      asyncFound.join(","),
      "src/a.fsh,src/nested/b.fsh",
      "async glob matches and excludes dist",
    );

    let syncFound = globSync(["**/*.fsh", "*.md", "src/a.fsh"], {
      cwd: dir,
      exclude: ["dist/**"],
    });
    syncFound.sort();
    same(
      syncFound.join(","),
      "README.md,src/a.fsh,src/nested/b.fsh",
      "globSync deduplicates and respects exclude",
    );

    removed(dir);
  });
});
