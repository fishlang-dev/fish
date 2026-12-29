// case: zip_list_system_archives
// expect: a.txt file 5 | sub/ directory 0 | sub/b.txt file 3000
// expect: a.txt hello
// expect: stream: 3 entries
// Archives the system's zip made, listed from a path and read from a stream, a deflated file's
// data read back.
import { entries, list, ZipError } from "std:zip";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// Text that deflates at well under the default 100:1 limit, unlike a run of one letter.
function varied(size: i64): string {
  let t = "";
  for (let i = 0; (t.length as i64) < size; i++) t += String(i * 7919 % 10007) + ",";
  return t.slice(0, size);
}

async function* chunked(bytes: u8[]): AsyncGenerator<u8[]> {
  for (let at = 0; at < (bytes.length as i64); at += 300) yield bytes.slice(at, at + 300);
}

async function main(): Promise<void> throws IoError | Error | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  mkdirSync(join(dir, "src", "sub"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  writeFileSync(join(dir, "src", "sub", "b.txt"), varied(3000));
  spawnSync("zip", ["-q", "-r", join(dir, "x.zip"), "a.txt", "sub"], { cwd: join(dir, "src") });
  const headers = await list(join(dir, "x.zip"));
  let parts: string[] = [];
  for (const h of headers) parts.push(h.path + " " + h.type + " " + String(h.size));
  parts.sort();
  console.log(parts.join(" | "));
  let all = entries(ReadableStream.from(chunked(readFileSync(join(dir, "x.zip")))));
  let count = 0;
  for await (const e of all) {
    count++;
    if (e.path === "a.txt") console.log("a.txt", new TextDecoder().decode(e.data));
  }
  console.log("stream:", count, "entries");
  rmSync(dir, { recursive: true });
}
// case: zip_refusals
// expect: crc: true
// expect: encrypted: 'a.txt' is encrypted, which isn't read
// expect: entries: this zip archive holds more than 1 entries; raise maxEntries if it is trusted
// expect: bytes: true
// expect: ratio: 'z.txt' unpacks more than 2 bytes per byte packed; raise maxRatio if it is trusted
// expect: not zip: this isn't a zip archive: it has no end of central directory record
// A corrupt entry, an encrypted one, each limit and bytes that aren't zip are refused.
import { entries, ZipError } from "std:zip";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function attempt(source: u8[], limits: { maxEntries?: i64; maxBytes?: i64; maxRatio?: i64 }): Promise<string> {
  try {
    let all = entries(source, limits);
    let n = 0;
    for await (const _e of all) n++;
    return "read " + String(n);
  } catch (e) {
    return e.message;
  }
}

async function main(): Promise<void> throws IoError | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  writeFileSync(join(dir, "a.txt"), "hello");
  writeFileSync(join(dir, "z.txt"), "0".repeat(100000));
  spawnSync("zip", ["-q", "-0", join(dir, "a.zip"), "a.txt"], { cwd: dir });
  spawnSync("zip", ["-q", "-P", "secret", join(dir, "e.zip"), "a.txt"], { cwd: dir });
  spawnSync("zip", ["-q", join(dir, "z.zip"), "a.txt", "z.txt"], { cwd: dir });
  let stored = readFileSync(join(dir, "a.zip"));
  // The stored entry's data is the file's text as it is, so a byte of "hello" is flipped.
  let corrupt = stored.clone();
  for (let i = 0; i + 5 <= (corrupt.length as i64); i++) {
    if (new TextDecoder().decode(corrupt.slice(i, i + 5)) === "hello") {
      corrupt[i as usize] = 88;
      break;
    }
  }
  const crc = await attempt(corrupt, {});
  console.log("crc:", crc.includes("fails its CRC-32 check"));
  const encrypted = await attempt(readFileSync(join(dir, "e.zip")), {});
  console.log("encrypted:", encrypted);
  const many = await attempt(readFileSync(join(dir, "z.zip")), { maxEntries: 1 });
  console.log("entries:", many);
  const bytes = await attempt(readFileSync(join(dir, "z.zip")), { maxBytes: 1000 });
  console.log("bytes:", bytes.includes("raise maxBytes"));
  const ratio = await attempt(readFileSync(join(dir, "z.zip")), { maxRatio: 2 });
  console.log("ratio:", ratio);
  const notZip = await attempt(new TextEncoder().encode("just text"), {});
  console.log("not zip:", notZip);
  rmSync(dir, { recursive: true });
}
// case: zip_extract_and_refusals
// expect: a.txt hello
// expect: link -> a.txt
// expect: climbing: '../evil.txt' climbs out of the target, which extract refuses
// expect: absolute link: 'up' is a symlink to the absolute path '/tmp', which extract refuses
// expect: through a link: 'hop/x.txt' would be written through the symlink 'hop', which extract refuses
// expect: nothing outside: true
// An archive the system's zip made extracted and read back, and archives with each escaping
// entry refused with nothing written outside the target.
import { extract, pack, ZipError } from "std:zip";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readlinkSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function archive(paths: string[], cwd: string): Promise<u8[]> throws IoError | ZlibError {
  let out: u8[] = [];
  let chunks = pack(paths, { cwd });
  for await (const chunk of chunks) for (const b of chunk) out.push(b);
  return out;
}

async function attempt(what: string, bytes: u8[], to: string): Promise<void> {
  try {
    const _w = await extract(bytes, to);
    console.log(what + ": extracted");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function main(): Promise<void> throws IoError | ZlibError | Error | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  mkdirSync(join(dir, "src"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  symlinkSync("a.txt", join(dir, "src", "link"));
  spawnSync("zip", ["-q", "-y", join(dir, "x.zip"), "a.txt", "link"], { cwd: join(dir, "src") });
  const out = join(dir, "out");
  const _w = await extract(join(dir, "x.zip"), out);
  console.log("a.txt", new TextDecoder().decode(readFileSync(join(out, "a.txt"))));
  console.log("link ->", readlinkSync(join(out, "link")));
  const inner = join(dir, "a", "inner");
  mkdirSync(join(inner, "real"), { recursive: true });
  writeFileSync(join(dir, "a", "evil.txt"), "x");
  writeFileSync(join(inner, "real", "x.txt"), "x");
  symlinkSync("/tmp", join(inner, "up"));
  symlinkSync("real", join(inner, "hop"));
  const climbing = await archive(["../evil.txt"], inner);
  await attempt("climbing", climbing, join(dir, "t1"));
  const absolute = await archive(["up"], inner);
  await attempt("absolute link", absolute, join(dir, "t2"));
  const through = await archive(["hop", "hop/x.txt"], inner);
  await attempt("through a link", through, join(dir, "t3"));
  console.log("nothing outside:", !existsSync(join(dir, "evil.txt")));
  rmSync(dir, { recursive: true });
}
// case: zip_create_round_trip
// expect: entries: a.txt file 5 hello | big.txt file 50000 | sub/ directory 0 | sub/b.txt file 3 bye
// expect: unzip -t: No errors detected in compressed data
// expect: unzip -l: a.txt big.txt sub/ sub/b.txt
// An archive create writes reads back through entries() and through the system's unzip, which
// tests every entry's CRC.
import { create, entries, ZipError } from "std:zip";

function varied(size: i64): string {
  let t = "";
  for (let i = 0; (t.length as i64) < size; i++) t += String(i * 7919 % 10007) + ",";
  return t.slice(0, size);
}
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function main(): Promise<void> throws IoError | ZlibError | Error | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  mkdirSync(join(dir, "src", "sub"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  writeFileSync(join(dir, "src", "big.txt"), varied(50000));
  writeFileSync(join(dir, "src", "sub", "b.txt"), "bye");
  await create(join(dir, "x.zip"), ["a.txt", "big.txt", "sub"], { cwd: join(dir, "src") });
  let parts: string[] = [];
  let all = entries(join(dir, "x.zip"));
  for await (const e of all) parts.push(e.path + " " + e.type + " " + String(e.size) + (e.type === "file" && e.size < 10 ? " " + new TextDecoder().decode(e.data) : ""));
  console.log("entries:", parts.join(" | "));
  const tested = new TextDecoder().decode(spawnSync("unzip", ["-t", join(dir, "x.zip")]).stdout);
  console.log("unzip -t:", tested.includes("No errors detected in compressed data") ? "No errors detected in compressed data" : tested);
  const listed = new TextDecoder().decode(spawnSync("unzip", ["-Z1", join(dir, "x.zip")]).stdout);
  console.log("unzip -l:", listed.trim().split("\n").join(" "));
  rmSync(dir, { recursive: true });
}
// case: zip_extract_refuses_symlink_chains
// expect: forward: 'a/b/c/s2' follows symlinks out of the target, which extract refuses
// expect: forward clean: true
// expect: reverse: 'a/b/c/s2' follows symlinks out of the target, which extract refuses
// expect: reverse clean: true
// expect: three-hop: 'a/b/c/t3' follows symlinks out of the target, which extract refuses
// expect: three-hop clean: true
// expect: ro dir: 'ro/b/c/a2' follows symlinks out of the target, which extract refuses
// expect: ro dir clean: true
// expect: mixed-case: true
// expect: self loop: 'a/loop' follows too many symlinks, which extract refuses
// expect: self loop clean: true
// expect: mutual loop: 'a/x' follows too many symlinks, which extract refuses
// expect: mutual loop clean: true
// expect: safe chain: ok
// Multi-hop symlink chains (forward, reverse, 3-hop, read-only dir, mixed-case) and loops are refused (F-2394).
import { extract, pack, ZipError } from "std:zip";
import { chmodSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function archive(paths: string[], cwd: string): Promise<u8[]> throws IoError | ZlibError {
  let out: u8[] = [];
  let chunks = pack(paths, { cwd });
  for await (const chunk of chunks) for (const b of chunk) out.push(b);
  return out;
}

async function attempt(what: string, bytes: u8[], to: string): Promise<void> {
  try {
    const _w = await extract(bytes, to);
    console.log(what + ": extracted");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function main(): Promise<void> throws IoError | ZlibError | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-chain-"));
  const src = join(dir, "src");
  mkdirSync(join(src, "a", "b", "c"), { recursive: true });
  mkdirSync(join(src, "ro", "b", "c"), { recursive: true });
  symlinkSync("../../..", join(src, "a", "b", "c", "s1"));
  symlinkSync("s1/../../..", join(src, "a", "b", "c", "s2"));
  symlinkSync("S1/../../..", join(src, "a", "b", "c", "s2_ci"));
  symlinkSync("../../..", join(src, "ro", "b", "c", "z1"));
  symlinkSync("z1/../../..", join(src, "ro", "b", "c", "a2"));
  chmodSync(join(src, "ro", "b", "c"), 0o555);
  symlinkSync("../../..", join(src, "a", "b", "c", "t1"));
  symlinkSync("t1/a", join(src, "a", "b", "c", "t2"));
  symlinkSync("t2/../..", join(src, "a", "b", "c", "t3"));
  symlinkSync("loop", join(src, "a", "loop"));
  symlinkSync("y", join(src, "a", "x"));
  symlinkSync("x", join(src, "a", "y"));
  writeFileSync(join(src, "a", "ok.txt"), "ok");
  symlinkSync("..", join(src, "a", "b", "up1"));
  symlinkSync("up1/ok.txt", join(src, "a", "b", "to_ok"));

  const fwd = await archive(["a/b/c/s1", "a/b/c/s2"], src);
  const outFwd = join(dir, "fwd");
  await attempt("forward", fwd, outFwd);
  console.log("forward clean:", lstatSync(join(outFwd, "a", "b", "c", "s1"), { throwIfNoEntry: false }) === undefined && lstatSync(join(outFwd, "a", "b", "c", "s2"), { throwIfNoEntry: false }) === undefined);

  const rev = await archive(["a/b/c/s2", "a/b/c/s1"], src);
  const outRev = join(dir, "rev");
  await attempt("reverse", rev, outRev);
  console.log("reverse clean:", lstatSync(join(outRev, "a", "b", "c", "s1"), { throwIfNoEntry: false }) === undefined && lstatSync(join(outRev, "a", "b", "c", "s2"), { throwIfNoEntry: false }) === undefined);

  const three = await archive(["a/b/c/t3", "a/b/c/t2", "a/b/c/t1"], src);
  const outThree = join(dir, "three");
  await attempt("three-hop", three, outThree);
  console.log("three-hop clean:", lstatSync(join(outThree, "a", "b", "c", "t1"), { throwIfNoEntry: false }) === undefined && lstatSync(join(outThree, "a", "b", "c", "t2"), { throwIfNoEntry: false }) === undefined && lstatSync(join(outThree, "a", "b", "c", "t3"), { throwIfNoEntry: false }) === undefined);

  const roDir = await archive(["ro/b/c"], src);
  const outRo = join(dir, "ro");
  await attempt("ro dir", roDir, outRo);
  console.log("ro dir clean:", lstatSync(join(outRo, "ro", "b", "c", "z1"), { throwIfNoEntry: false }) === undefined && lstatSync(join(outRo, "ro", "b", "c", "a2"), { throwIfNoEntry: false }) === undefined);

  writeFileSync(join(dir, "case_probe"), "x");
  const caseInsensitive = lstatSync(join(dir, "CASE_PROBE"), { throwIfNoEntry: false }) !== undefined;
  if (caseInsensitive) {
    const revCi = await archive(["a/b/c/s2_ci", "a/b/c/s1"], src);
    const outCi = join(dir, "ci");
    let refused = false;
    try {
      const _w = await extract(revCi, outCi);
    } catch (e) {
      refused = e.message.includes("follows symlinks out of the target");
    }
    const clean = lstatSync(join(outCi, "a", "b", "c", "s1"), { throwIfNoEntry: false }) === undefined && lstatSync(join(outCi, "a", "b", "c", "s2_ci"), { throwIfNoEntry: false }) === undefined;
    console.log("mixed-case:", refused && clean);
  } else {
    console.log("mixed-case:", true);
  }

  const selfLoop = await archive(["a/loop"], src);
  const outSelf = join(dir, "self");
  await attempt("self loop", selfLoop, outSelf);
  console.log("self loop clean:", lstatSync(join(outSelf, "a", "loop"), { throwIfNoEntry: false }) === undefined);

  const mutLoop = await archive(["a/x", "a/y"], src);
  const outMut = join(dir, "mut");
  await attempt("mutual loop", mutLoop, outMut);
  console.log("mutual loop clean:", lstatSync(join(outMut, "a", "x"), { throwIfNoEntry: false }) === undefined && lstatSync(join(outMut, "a", "y"), { throwIfNoEntry: false }) === undefined);

  const safe = await archive(["a/ok.txt", "a/b/up1", "a/b/to_ok"], src);
  const outSafe = join(dir, "safe");
  const _w = await extract(safe, outSafe);
  console.log("safe chain:", new TextDecoder().decode(readFileSync(join(outSafe, "a", "b", "to_ok"))));
  chmodSync(join(src, "ro", "b", "c"), 0o755);
  rmSync(dir, { recursive: true });
}
// case: zip_bounds
// expect: zip64 locator: this zip archive's ZIP64 end record is missing or corrupt
// expect: zip64 sizes: this zip archive's central directory is corrupt
// expect: extra past the end: this zip archive's central directory is corrupt
// expect: overlapping entries: true
// expect: through a symlink: this zip archive is larger than 1050 bytes; raise maxBytes if it is trusted
// Archives built by hand: a ZIP64 locator and ZIP64 sizes past i64, an extra field running past
// the archive, entries sharing one deflated body, and an archive reached through a symlink.
import { crc32, entries, ZipError } from "std:zip";
import { deflateRawSync, ZlibError } from "node:zlib";
import { mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function put(out: Mut<u8[]>, n: i64, size: i64) {
  let left = n;
  for (let i = 0; i < size; i++) {
    out.push((left % 256) as u8);
    left = left / 256;
  }
}

function bytes(out: Mut<u8[]>, from: Ref<u8[]>) {
  for (const b of from) out.push(b);
}

// A zip of one body under every name in names, each central entry pointing at the one local
// header, its sizes the given ones and its extra field extra, said to be extraLength long.
function archive(names: string[], method: i64, body: Ref<u8[]>, crc: i64, packed: i64, unpacked: i64, extra: Ref<u8[]>, extraLength: i64): u8[] {
  let out: u8[] = [];
  const name = new TextEncoder().encode(names[0]!);
  put(out, 0x04034b50, 4);
  put(out, 20, 2);
  put(out, 0, 2);
  put(out, method, 2);
  put(out, 0, 2);
  put(out, 0x21, 2);
  put(out, crc, 4);
  put(out, body.length as i64, 4);
  put(out, unpacked, 4);
  put(out, name.length as i64, 2);
  put(out, 0, 2);
  bytes(out, name);
  bytes(out, body);
  const cdAt = out.length as i64;
  for (const n of names) {
    const each = new TextEncoder().encode(n);
    put(out, 0x02014b50, 4);
    put(out, 20, 2);
    put(out, 20, 2);
    put(out, 0, 2);
    put(out, method, 2);
    put(out, 0, 2);
    put(out, 0x21, 2);
    put(out, crc, 4);
    put(out, packed, 4);
    put(out, unpacked, 4);
    put(out, each.length as i64, 2);
    put(out, extraLength, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 4);
    put(out, 0, 4);
    bytes(out, each);
    bytes(out, extra);
  }
  const cdSize = (out.length as i64) - cdAt;
  put(out, 0x06054b50, 4);
  put(out, 0, 4);
  put(out, names.length as i64, 2);
  put(out, names.length as i64, 2);
  put(out, cdSize, 4);
  put(out, cdAt, 4);
  put(out, 0, 2);
  return out;
}

async function attempt(what: string, source: string | u8[], limits: { maxBytes?: i64; maxRatio?: i64 }): Promise<string> {
  try {
    let all = entries(source, limits);
    let n = 0;
    for await (const _e of all) n++;
    return what + ": read " + String(n);
  } catch (e) {
    return what + ": " + e.message;
  }
}

async function main(): Promise<void> throws IoError | ZlibError {
  const hi = new TextEncoder().encode("hi");
  const none: u8[] = [];
  let located = archive(["a"], 0, hi, crc32(hi), 2, 2, none, 0);
  // A ZIP64 locator before the end record, its record's offset all ones.
  let end = located.slice((located.length as i64) - 22, located.length as i64);
  let withLocator = located.slice(0, (located.length as i64) - 22);
  put(withLocator, 0x07064b50, 4);
  put(withLocator, 0, 4);
  for (let i = 0; i < 8; i++) withLocator.push(0xff);
  put(withLocator, 1, 4);
  bytes(withLocator, end);
  const said1 = await attempt("zip64 locator", withLocator, {});
  console.log(said1);
  let zip64: u8[] = [];
  put(zip64, 1, 2);
  put(zip64, 16, 2);
  for (let i = 0; i < 16; i++) zip64.push(0xff);
  const said2 = await attempt("zip64 sizes", archive(["a"], 0, hi, crc32(hi), 4294967295, 4294967295, zip64, 20), {});
  console.log(said2);
  const said3 = await attempt("extra past the end", archive(["a"], 0, hi, crc32(hi), 2, 2, none, 1000), {});
  console.log(said3);
  const zeros = new TextEncoder().encode("0".repeat(100000));
  const deflated = deflateRawSync(zeros.clone());
  let names: string[] = [];
  for (let i = 0; i < 200; i++) names.push("z" + String(i));
  const ratio = 100000 / (deflated.length as i64) + 1;
  const overlapping = await attempt("overlapping entries", archive(names, 8, deflated, crc32(zeros), deflated.length as i64, 100000, none, 0), { maxRatio: ratio });
  console.log("overlapping entries:", overlapping.includes("per byte of the archive"));
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  const thousand = new TextEncoder().encode("x".repeat(1000));
  writeFileSync(join(dir, "big.zip"), archive(["big.txt"], 0, thousand, crc32(thousand), 1000, 1000, none, 0));
  symlinkSync("big.zip", join(dir, "link.zip"));
  const said4 = await attempt("through a symlink", join(dir, "link.zip"), { maxBytes: 1050 });
  console.log(said4);
  rmSync(dir, { recursive: true });
}
// case: zip_ratio_below_one
// expect: maxRatio 0: 'a.txt' unpacks more than 0 bytes per byte packed; raise maxRatio if it is trusted
// expect: maxRatio min: 'a.txt' unpacks more than -9223372036854775808 bytes per byte packed; raise maxRatio if it is trusted
// A ratio below 1 refuses any entry that unpacks to something, as it did before the limits were
// checked without products.
import { list, pack, ZipError } from "std:zip";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function attempt(what: string, source: u8[], ratio: i64): Promise<void> {
  try {
    const _h = await list(source, { maxRatio: ratio });
    console.log(what + ": listed");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function main(): Promise<void> throws IoError | ZlibError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  writeFileSync(join(dir, "a.txt"), "hello hello hello hello hello hello hello");
  let z: u8[] = [];
  let chunks = pack(["a.txt"], { cwd: dir });
  for await (const c of chunks) for (const b of c) z.push(b);
  await attempt("maxRatio 0", z.clone(), 0);
  await attempt("maxRatio min", z.clone(), -9223372036854775807 - 1);
  rmSync(dir, { recursive: true });
}
// case: zip_hand_built_refusals
// expect: absolute entry: '/abs.txt' is an absolute path, which extract refuses; an entry lands inside the target
// expect: method: 'a' uses compression method 12; only stored and deflate are read
// expect: fifo: 'p' is a device, FIFO or another special entry, which isn't read
// expect: central directory: this zip archive's central directory is corrupt
// expect: local header: 'a' has no local header where the central directory says
// expect: stored size: 'a' unpacks to 2 bytes where its header says 5
// expect: deflated size: true
// expect: zip64 read: a file 2 hi
// expect: nothing outside: true
// Archives built by hand: an absolute entry path, an unsupported method, a FIFO, a broken central
// directory or local header, and sizes that lie are refused; sizes and an offset kept in ZIP64's
// extra field and end record are read.
import { crc32, entries, extract, ZipError } from "std:zip";
import { deflateRawSync, ZlibError } from "node:zlib";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const ALL32 = 4294967295;

type Item = { name: string; method: i64; madeBy: i64; external: i64; body: u8[]; crc: i64; unpacked: i64 };

function put(out: Mut<u8[]>, n: i64, size: i64) {
  let left = n;
  for (let i = 0; i < size; i++) {
    out.push((left % 256) as u8);
    left = left / 256;
  }
}

function item(name: string, text: string): Item {
  const body = new TextEncoder().encode(text);
  return { name, method: 0, madeBy: 20, external: 0, body: body.clone(), crc: crc32(body), unpacked: body.length as i64 };
}

// Each item's local header and body, then the central directory; with zip64, every central
// entry keeps its sizes and offset in ZIP64's extra field and the counts sit in ZIP64's end record.
function archive(items: Ref<Item[]>, zip64: boolean): u8[] {
  let out: u8[] = [];
  let offsets: i64[] = [];
  for (const it of items) {
    offsets.push(out.length as i64);
    const name = new TextEncoder().encode(it.name);
    put(out, 0x04034b50, 4);
    put(out, 20, 2);
    put(out, 0, 2);
    put(out, it.method, 2);
    put(out, 0, 2);
    put(out, 0x21, 2);
    put(out, it.crc, 4);
    put(out, it.body.length as i64, 4);
    put(out, it.unpacked, 4);
    put(out, name.length as i64, 2);
    put(out, 0, 2);
    for (const b of name) out.push(b);
    for (const b of it.body) out.push(b);
  }
  const cdAt = out.length as i64;
  let n = 0;
  for (const it of items) {
    const name = new TextEncoder().encode(it.name);
    put(out, 0x02014b50, 4);
    put(out, it.madeBy, 2);
    put(out, 20, 2);
    put(out, 0, 2);
    put(out, it.method, 2);
    put(out, 0, 2);
    put(out, 0x21, 2);
    put(out, it.crc, 4);
    put(out, zip64 ? ALL32 : it.body.length as i64, 4);
    put(out, zip64 ? ALL32 : it.unpacked, 4);
    put(out, name.length as i64, 2);
    put(out, zip64 ? 28 : 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, it.external, 4);
    put(out, zip64 ? ALL32 : offsets[n as usize]!, 4);
    for (const b of name) out.push(b);
    if (zip64) {
      put(out, 1, 2);
      put(out, 24, 2);
      put(out, it.unpacked, 8);
      put(out, it.body.length as i64, 8);
      put(out, offsets[n as usize]!, 8);
    }
    n++;
  }
  const cdSize = (out.length as i64) - cdAt;
  const count = items.length as i64;
  if (zip64) {
    const at = out.length as i64;
    put(out, 0x06064b50, 4);
    put(out, 44, 8);
    put(out, 45, 2);
    put(out, 45, 2);
    put(out, 0, 4);
    put(out, 0, 4);
    put(out, count, 8);
    put(out, count, 8);
    put(out, cdSize, 8);
    put(out, cdAt, 8);
    put(out, 0x07064b50, 4);
    put(out, 0, 4);
    put(out, at, 8);
    put(out, 1, 4);
  }
  put(out, 0x06054b50, 4);
  put(out, 0, 4);
  put(out, zip64 ? 65535 : count, 2);
  put(out, zip64 ? 65535 : count, 2);
  put(out, zip64 ? ALL32 : cdSize, 4);
  put(out, zip64 ? ALL32 : cdAt, 4);
  put(out, 0, 2);
  return out;
}

async function attempt(what: string, source: u8[]): Promise<string> {
  try {
    let all = entries(source);
    let n = 0;
    for await (const _e of all) n++;
    return what + ": read " + String(n);
  } catch (e) {
    return what + ": " + e.message;
  }
}

async function show(what: string, source: u8[]): Promise<void> {
  const said = await attempt(what, source);
  console.log(said);
}

async function main(): Promise<void> throws IoError | ZlibError | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  try {
    const _w = await extract(archive([item("/abs.txt", "x")], false), join(dir, "t1"));
    console.log("absolute entry: extracted");
  } catch (e) {
    console.log("absolute entry: " + e.message);
  }
  let method = item("a", "hi");
  method.method = 12;
  await show("method", archive([method], false));
  let fifo = item("p", "");
  fifo.madeBy = 3 * 256 + 20;
  fifo.external = 0o010644 * 65536;
  await show("fifo", archive([fifo], false));
  // The central entry's signature sits right after the one local header and its 1-byte name and 2-byte body.
  let central = archive([item("a", "hi")], false);
  central[33] = 0;
  await show("central directory", central);
  let local = archive([item("a", "hi")], false);
  local[0] = 0;
  await show("local header", local);
  let stored = item("a", "hi");
  stored.unpacked = 5;
  await show("stored size", archive([stored], false));
  const text = new TextEncoder().encode("hello ".repeat(100));
  let deflated = item("a", "");
  deflated.method = 8;
  deflated.body = deflateRawSync(text.clone());
  deflated.crc = crc32(text);
  deflated.unpacked = 3;
  const said = await attempt("deflated size", archive([deflated], false));
  console.log("deflated size:", said.includes("'a' doesn't inflate to the size its header gives"));
  let all = entries(archive([item("a", "hi")], true));
  for await (const e of all) console.log("zip64 read:", e.path, e.type, e.size, new TextDecoder().decode(e.data));
  console.log("nothing outside:", !existsSync("/abs.txt"));
  rmSync(dir, { recursive: true });
}
// case: zip_extract_refuses_relative_link_out
// expect: link out: '../../outside' climbs out of the target, which extract refuses
// expect: nothing outside: true
// A symlink whose relative target climbs out of the target is refused and removed.
import { extract, pack, ZipError } from "std:zip";
import { lstatSync, mkdtempSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function main(): Promise<void> throws IoError | ZlibError | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  symlinkSync("../../outside", join(dir, "out"));
  let bytes: u8[] = [];
  let chunks = pack(["out"], { cwd: dir });
  for await (const chunk of chunks) for (const b of chunk) bytes.push(b);
  const to = join(dir, "t");
  try {
    const _w = await extract(bytes, to);
    console.log("link out: extracted");
  } catch (e) {
    console.log("link out: " + e.message);
  }
  console.log("nothing outside:", lstatSync(join(to, "out"), { throwIfNoEntry: false }) === undefined);
  rmSync(dir, { recursive: true });
}
// case: zip64_round_trip
// mode: release
// timeout: 60
// expect: entries: 65535 true
// expect: zip64 locator: true
// expect: unzip -t: No errors detected in compressed data
// An archive of 65535 entries, as many as the classic end record can't count, is written with
// ZIP64's end record and its locator, and read back through list() and the system's unzip.
import { create, list, ZipError } from "std:zip";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function main(): Promise<void> throws IoError | ZlibError | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  writeFileSync(join(dir, "a.txt"), "a");
  // One file named again and again, so the count needs no directory of 65535 files.
  let paths: string[] = [];
  for (let i = 0; i < 65535; i++) paths.push("a.txt");
  await create(join(dir, "x.zip"), paths, { cwd: dir });
  const headers = await list(join(dir, "x.zip"), { maxEntries: 70000 });
  console.log("entries:", headers.length, headers[65534]!.path === "a.txt");
  const z = readFileSync(join(dir, "x.zip"));
  // The locator's signature, 50 4b 06 07, sits just before the classic 22-byte end record.
  const at = (z.length as i64) - 42;
  console.log("zip64 locator:", z[at as usize]! === 0x50 && z[(at + 1) as usize]! === 0x4b && z[(at + 2) as usize]! === 6 && z[(at + 3) as usize]! === 7);
  const tested = new TextDecoder().decode(spawnSync("unzip", ["-t", join(dir, "x.zip")]).stdout);
  console.log("unzip -t:", tested.includes("No errors detected in compressed data") ? "No errors detected in compressed data" : tested.slice(0, 500));
  rmSync(dir, { recursive: true });
}
// case: zip_extract_strip_and_filter
// expect: written: a.txt | sub | sub/b.txt
// expect: a.txt hello
// expect: notes.md false
// expect: climbing: '../evil.txt' climbs out of the target, which extract refuses
// expect: unstripped: true
// expect: too short: 0
// strip drops the archive's top folder, filter sees each path as archived, and a path strip
// makes climb out is refused, where unstripped it lands inside.
import { extract, pack, ZipError, type ZipHeader } from "std:zip";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join, relative } from "node:path";

async function archive(paths: string[], cwd: string): Promise<u8[]> throws IoError | ZlibError {
  let out: u8[] = [];
  let chunks = pack(paths, { cwd });
  for await (const chunk of chunks) for (const b of chunk) out.push(b);
  return out;
}

async function main(): Promise<void> throws IoError | ZlibError | Error | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-strip-"));
  const src = join(dir, "src");
  mkdirSync(join(src, "pkg", "sub"), { recursive: true });
  writeFileSync(join(src, "pkg", "a.txt"), "hello");
  writeFileSync(join(src, "pkg", "notes.md"), "skip");
  writeFileSync(join(src, "pkg", "sub", "b.txt"), "bye");
  const bytes = await archive(["pkg"], src);
  const out = join(dir, "out");
  const written = await extract(bytes.clone(), out, { strip: 1, filter: (path: string, header: ZipHeader) => path.startsWith("pkg/") && !header.path.endsWith(".md") });
  let shown: string[] = [];
  for (const w of written) shown.push(relative(out, w));
  shown.sort();
  console.log("written:", shown.join(" | "));
  console.log("a.txt", new TextDecoder().decode(readFileSync(join(out, "a.txt"))));
  console.log("notes.md", existsSync(join(out, "notes.md")));
  const inner = join(dir, "a", "inner");
  mkdirSync(inner, { recursive: true });
  writeFileSync(join(inner, "evil.txt"), "x");
  const climbing = await archive(["x/../evil.txt"], inner);
  try {
    const _w = await extract(climbing.clone(), join(dir, "t1"), { strip: 1 });
    console.log("climbing: extracted");
  } catch (e) {
    console.log("climbing: " + e.message);
  }
  const _u = await extract(climbing, join(dir, "t2"));
  console.log("unstripped:", existsSync(join(dir, "t2", "evil.txt")));
  const none = await extract(bytes, join(dir, "t3"), { strip: 5 });
  console.log("too short:", none.length);
  rmSync(dir, { recursive: true });
}
// case: zip_list_and_read_entry
// expect: listed: a.txt file 5 | big.txt file 14667 | sub/ directory 0 | sub/b.txt file 3
// expect: read: bye
// expect: missing: true
// expect: directory: 0
// expect: list skips data: 4
// expect: entries reads data: true
// expect: the rest still reads: hello
// expect: one entry too big: 'big.txt' this zip archive unpacks to more than 100 bytes; raise maxBytes if it is trusted
// list reads only the central directory, so a corrupt payload doesn't stop it where entries()
// refuses it, and readEntry unpacks the one entry asked for, from a path or bytes.
import { entries, list, pack, readEntry, ZipError, type ZipHeader } from "std:zip";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

function shown(headers: Ref<ZipHeader[]>): string {
  let parts: string[] = [];
  for (const h of headers) parts.push(h.path + " " + h.type + " " + String(h.size));
  parts.sort();
  return parts.join(" | ");
}

async function main(): Promise<void> throws IoError | ZlibError | Error | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-read-"));
  mkdirSync(join(dir, "src", "sub"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  let numbers: string[] = [];
  for (let i = 0; i < 3000; i++) numbers.push(String(i * 7919 % 10007));
  writeFileSync(join(dir, "src", "big.txt"), numbers.join(","));
  writeFileSync(join(dir, "src", "sub", "b.txt"), "bye");
  let bytes: u8[] = [];
  let chunks = pack(["a.txt", "big.txt", "sub"], { cwd: join(dir, "src") });
  for await (const chunk of chunks) for (const b of chunk) bytes.push(b);
  writeFileSync(join(dir, "x.zip"), bytes.clone());
  const headers = await list(join(dir, "x.zip"));
  console.log("listed:", shown(headers));
  const b = await readEntry(join(dir, "x.zip"), "sub/b.txt");
  console.log("read:", b !== undefined ? new TextDecoder().decode(b) : "missing");
  const missing = await readEntry(bytes.clone(), "nope.txt");
  console.log("missing:", missing === undefined);
  const d = await readEntry(bytes.clone(), "sub/");
  console.log("directory:", d !== undefined ? String(d.length) : "missing");
  // big.txt's deflated body follows its name and its 9-byte extended timestamp in its local
  // header, the name's first appearance; zeroing a few of its bytes leaves every header whole.
  let corrupt = bytes.clone();
  const name = new TextEncoder().encode("big.txt");
  let body = 0;
  for (let i = 0; i + 7 <= (corrupt.length as i64); i++) {
    if (new TextDecoder().decode(corrupt.slice(i, i + 7)) === "big.txt") {
      body = i + (name.length as i64) + 9;
      break;
    }
  }
  for (let i = body; i < body + 6; i++) corrupt[i as usize] = 0;
  const skipped = await list(corrupt.clone());
  console.log("list skips data:", skipped.length);
  let refused = false;
  try {
    let all = entries(corrupt.clone());
    let n = 0;
    for await (const _e of all) n++;
  } catch (e) {
    refused = e instanceof ZipError;
  }
  console.log("entries reads data:", refused);
  const rest = await readEntry(corrupt, "a.txt");
  console.log("the rest still reads:", rest !== undefined ? new TextDecoder().decode(rest) : "missing");
  try {
    const _big = await readEntry(join(dir, "x.zip"), "big.txt", { maxBytes: 100 });
    console.log("one entry too big: read");
  } catch (e) {
    if (e instanceof ZipError) console.log("one entry too big: '" + e.path + "'", e.message);
  }
  rmSync(dir, { recursive: true });
}
// case: zip_pack_filter_and_entries
// expect: filtered: pkg/ | pkg/a.txt | pkg/sub/ | pkg/sub/b.txt
// expect: entries: x/ directory 0 493 0 | x/a.txt file 2 493 1700000000 hi | x/c.txt file 300 420 0 cab
// expect: unzip -t: No errors detected in compressed data
// expect: unzip -l: x/ x/a.txt x/c.txt
// expect: same bytes: true
// pack's filter drops a file and a whole directory, and packEntries builds an archive from
// entries made in memory, filtered, that entries() and the system's unzip read back.
import { entries, list, pack, packEntries, ZipError, type ZipHeader } from "std:zip";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

function shown(headers: Ref<ZipHeader[]>): string {
  let parts: string[] = [];
  for (const h of headers) parts.push(h.path);
  parts.sort();
  return parts.join(" | ");
}

function made(): { path: string; data: u8[]; mode?: i64; mtime?: i64 }[] {
  const none: u8[] = [];
  return [
    { path: "x/", data: none.clone() },
    { path: "x/a.txt", data: new TextEncoder().encode("hi"), mode: 0o755, mtime: 1700000000 },
    { path: "x/b.md", data: new TextEncoder().encode("no") },
    { path: "skip/", data: none.clone() },
    { path: "skip/in.txt", data: new TextEncoder().encode("no") },
    { path: "x/c.txt", data: new TextEncoder().encode("cab".repeat(100)) },
  ];
}

async function main(): Promise<void> throws IoError | ZlibError | Error | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-entries-"));
  const src = join(dir, "src");
  mkdirSync(join(src, "pkg", "sub"), { recursive: true });
  mkdirSync(join(src, "pkg", "skip"), { recursive: true });
  writeFileSync(join(src, "pkg", "a.txt"), "hello");
  writeFileSync(join(src, "pkg", "notes.md"), "no");
  writeFileSync(join(src, "pkg", "sub", "b.txt"), "bye");
  writeFileSync(join(src, "pkg", "skip", "in.txt"), "no");
  let packed: u8[] = [];
  let chunks = pack(["pkg"], { cwd: src, filter: (path: string) => !path.endsWith(".md") && path !== "pkg/skip" });
  for await (const chunk of chunks) for (const b of chunk) packed.push(b);
  const filtered = await list(packed);
  console.log("filtered:", shown(filtered));
  const bytes = packEntries(made(), { filter: (path: string) => !path.endsWith(".md") && path !== "skip/" });
  let parts: string[] = [];
  let all = entries(bytes.clone());
  for await (const e of all) parts.push(e.path + " " + e.type + " " + String(e.size) + " " + String(e.mode) + " " + String(e.mtime) + (e.type === "file" ? " " + new TextDecoder().decode(e.data).slice(0, 3) : ""));
  console.log("entries:", parts.join(" | "));
  writeFileSync(join(dir, "x.zip"), bytes.clone());
  const tested = new TextDecoder().decode(spawnSync("unzip", ["-t", join(dir, "x.zip")]).stdout);
  console.log("unzip -t:", tested.includes("No errors detected in compressed data") ? "No errors detected in compressed data" : tested);
  const listed = new TextDecoder().decode(spawnSync("unzip", ["-Z1", join(dir, "x.zip")]).stdout);
  console.log("unzip -l:", listed.trim().split("\n").join(" "));
  const again = packEntries(made(), { filter: (path: string) => !path.endsWith(".md") && path !== "skip/" });
  let same = again.length === bytes.length;
  for (let i = 0; same && i < (bytes.length as i64); i++) same = again[i as usize]! === bytes[i as usize]!;
  console.log("same bytes:", same);
  rmSync(dir, { recursive: true });
}
// case: zip_strips_special_mode_bits
// Setuid and setgid bits in Unix external attributes are masked off on extract.
// expect: dir-special 0 dir-perm 493
// expect: file-special 0 file-perm 493
import { crc32, extract, ZipError } from "std:zip";
import { lstatSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function put(out: Mut<u8[]>, n: i64, size: i64) {
  let left = n;
  for (let i = 0; i < size; i++) {
    out.push((left % 256) as u8);
    left = left / 256;
  }
}

function appendBytes(out: Mut<u8[]>, src: Ref<u8[]>) {
  for (const b of src) out.push(b);
}

async function main(): Promise<void> throws IoError | ZipError {
  const dir = mkdtempSync(join(tmpdir(), "fish-zip-"));
  const items: { name: string; body: u8[]; ext: i64 }[] = [
    { name: "sub/", body: [], ext: (0o042755 << 16) },
    { name: "sub/tool", body: new TextEncoder().encode("hi"), ext: (0o104755 << 16) },
  ];
  let out: u8[] = [];
  let offsets: i64[] = [];
  for (const it of items) {
    offsets.push(out.length as i64);
    const name = new TextEncoder().encode(it.name);
    const sum = crc32(it.body.clone());
    put(out, 0x04034b50, 4);
    put(out, 20, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0x21, 2);
    put(out, sum, 4);
    put(out, it.body.length as i64, 4);
    put(out, it.body.length as i64, 4);
    put(out, name.length as i64, 2);
    put(out, 0, 2);
    appendBytes(out, name);
    appendBytes(out, it.body);
  }
  const cdAt = out.length as i64;
  for (let i: usize = 0; i < items.length; i++) {
    const it = items[i]!.clone();
    const name = new TextEncoder().encode(it.name);
    const sum = crc32(it.body.clone());
    put(out, 0x02014b50, 4);
    put(out, (3 << 8) | 20, 2);
    put(out, 20, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0x21, 2);
    put(out, sum, 4);
    put(out, it.body.length as i64, 4);
    put(out, it.body.length as i64, 4);
    put(out, name.length as i64, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, it.ext, 4);
    put(out, offsets[i]!, 4);
    appendBytes(out, name);
  }
  const cdSize = (out.length as i64) - cdAt;
  put(out, 0x06054b50, 4);
  put(out, 0, 4);
  put(out, items.length as i64, 2);
  put(out, items.length as i64, 2);
  put(out, cdSize, 4);
  put(out, cdAt, 4);
  put(out, 0, 2);
  const dest = join(dir, "out");
  await extract(out, dest);
  const dm = lstatSync(join(dest, "sub")).mode;
  const fm = lstatSync(join(dest, "sub", "tool")).mode;
  console.log("dir-special", dm & 0o7000, "dir-perm", dm & 0o777);
  console.log("file-special", fm & 0o7000, "file-perm", fm & 0o777);
  rmSync(dir, { recursive: true });
}
