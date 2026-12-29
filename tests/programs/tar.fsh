// case: tar_list_system_archives
// expect: plain: a.txt file 5 | sub/ directory 0 | sub/b.txt file 3
// expect: gzip: a.txt file 5 | sub/ directory 0 | sub/b.txt file 3
// expect: long: 120 true
// expect: stream: 3 entries
// Archives the system's tar made, plain and gzipped, from a path, bytes and a stream, and a
// path past ustar's 100 bytes.
import { list, entries, TarError, type TarHeader } from "std:tar";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function shown(headers: Ref<TarHeader[]>): string {
  let parts: string[] = [];
  for (const h of headers) parts.push(h.path + " " + h.type + " " + String(h.size));
  parts.sort();
  return parts.join(" | ");
}

async function* chunked(bytes: u8[]): AsyncGenerator<u8[]> {
  for (let at = 0; at < (bytes.length as i64); at += 700) yield bytes.slice(at, at + 700);
}

async function main(): Promise<void> throws IoError | Error | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  mkdirSync(join(dir, "src", "sub"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  writeFileSync(join(dir, "src", "sub", "b.txt"), "bye");
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-cf", join(dir, "x.tar"), "-C", join(dir, "src"), "a.txt", "sub"]);
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-czf", join(dir, "x.tgz"), "-C", join(dir, "src"), "a.txt", "sub"]);
  const plain = await list(join(dir, "x.tar"));
  console.log("plain:", shown(plain));
  const gz = await list(readFileSync(join(dir, "x.tgz")));
  console.log("gzip:", shown(gz));
  const name = "d".repeat(60) + "/" + "f".repeat(59);
  mkdirSync(join(dir, "long", "d".repeat(60)), { recursive: true });
  writeFileSync(join(dir, "long", name), "x");
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-cf", join(dir, "long.tar"), "-C", join(dir, "long"), name]);
  const long = await list(join(dir, "long.tar"));
  console.log("long:", long[0]!.path.length, long[0]!.path === name);
  let count = 0;
  let all = entries(ReadableStream.from(chunked(readFileSync(join(dir, "x.tar")))));
  for await (const _e of all) count++;
  console.log("stream:", count, "entries");
  rmSync(dir, { recursive: true });
}
// case: tar_refusals
// expect: checksum: a tar header's checksum doesn't match; the archive is corrupt or isn't tar
// expect: entries: this tar archive holds more than 1 entries; raise maxEntries if it is trusted
// expect: bytes: this tar archive holds more than 4 bytes; raise maxBytes if it is trusted
// expect: ratio: true
// expect: fifo: true
// A corrupt header, each limit, and a FIFO are refused with TarError.
import { list, TarError } from "std:tar";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function attempt(what: string, source: u8[], limits: { maxEntries?: i64; maxBytes?: i64; maxRatio?: i64 }): Promise<string> {
  try {
    const _h = await list(source, limits);
    return what + ": listed";
  } catch (e) {
    return what + ": " + e.message;
  }
}

async function main(): Promise<void> throws IoError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  writeFileSync(join(dir, "a.txt"), "hello");
  writeFileSync(join(dir, "z.txt"), "0".repeat(100000));
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-cf", join(dir, "x.tar"), "-C", dir, "a.txt", "z.txt"]);
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-czf", join(dir, "z.tgz"), "-C", dir, "z.txt"]);
  let bytes = readFileSync(join(dir, "x.tar"));
  let corrupt = bytes.clone();
  // Whatever the first header's name is, as tar writes a pax header first only for some files.
  corrupt[3] = corrupt[3]! === 120 ? 121 : 120;
  const checksumSaid = await attempt("checksum", corrupt, {});
  console.log(checksumSaid);
  const entriesSaid = await attempt("entries", bytes.clone(), { maxEntries: 1 });
  console.log(entriesSaid);
  const bytesSaid = await attempt("bytes", bytes.clone(), { maxBytes: 4 });
  console.log(bytesSaid);
  const ratio = await attempt("ratio", readFileSync(join(dir, "z.tgz")), { maxRatio: 2 });
  console.log("ratio:", ratio.includes("unpacks past its limits"));
  spawnSync("mkfifo", [join(dir, "pipe")]);
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-cf", join(dir, "f.tar"), "-C", dir, "pipe"]);
  const fifo = await attempt("fifo", readFileSync(join(dir, "f.tar")), {});
  console.log("fifo:", fifo.includes("is a device, FIFO or another special entry"));
  rmSync(dir, { recursive: true });
}
// case: tar_extract_and_read_back
// expect: a.txt hello
// expect: sub/b.txt bye
// expect: link -> a.txt
// expect: mode 493
// An archive the system's tar made, extracted and read back: files, a directory, a symlink and
// a file's mode.
import { extract, TarError } from "std:tar";
import { spawnSync } from "node:child_process";
import { chmodSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readlinkSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function main(): Promise<void> throws IoError | Error | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  mkdirSync(join(dir, "src", "sub"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  writeFileSync(join(dir, "src", "sub", "b.txt"), "bye");
  chmodSync(join(dir, "src", "sub", "b.txt"), 0o755);
  symlinkSync("a.txt", join(dir, "src", "link"));
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-cf", join(dir, "x.tar"), "-C", join(dir, "src"), "a.txt", "sub", "link"]);
  const out = join(dir, "out");
  const _written = await extract(join(dir, "x.tar"), out);
  console.log("a.txt", new TextDecoder().decode(readFileSync(join(out, "a.txt"))));
  console.log("sub/b.txt", new TextDecoder().decode(readFileSync(join(out, "sub", "b.txt"))));
  console.log("link ->", readlinkSync(join(out, "link")));
  console.log("mode", lstatSync(join(out, "sub", "b.txt")).mode & 0o777);
  rmSync(dir, { recursive: true });
}
// case: tar_extract_refuses_escapes
// expect: climbing: '../evil.txt' climbs out of the target, which extract refuses
// expect: absolute link: 'up' is a symlink to the absolute path '/tmp', which extract refuses
// expect: link out: '../../outside' climbs out of the target, which extract refuses
// expect: through a link: 'hop/x.txt' would be written through the symlink 'hop', which extract refuses
// expect: nothing outside: true
// Archives made with each escaping entry are refused, and nothing lands outside the target.
import { extract, pack, TarError } from "std:tar";
import { existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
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

async function main(): Promise<void> throws IoError | ZlibError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  // The climbing entry is packed from beside inner, so extracting it into dir/t1 would write
  // dir/evil.txt, which nothing else makes.
  const inner = join(dir, "a", "inner");
  mkdirSync(join(inner, "real"), { recursive: true });
  writeFileSync(join(dir, "a", "evil.txt"), "x");
  writeFileSync(join(inner, "real", "x.txt"), "x");
  symlinkSync("/tmp", join(inner, "up"));
  symlinkSync("../../outside", join(inner, "out"));
  symlinkSync("real", join(inner, "hop"));
  const climbing = await archive(["../evil.txt"], inner);
  await attempt("climbing", climbing, join(dir, "t1"));
  const absolute = await archive(["up"], inner);
  await attempt("absolute link", absolute, join(dir, "t2"));
  const linkOut = await archive(["out"], inner);
  await attempt("link out", linkOut, join(dir, "t3"));
  const through = await archive(["hop", "hop/x.txt"], inner);
  await attempt("through a link", through, join(dir, "t4"));
  console.log("nothing outside:", !existsSync(join(dir, "evil.txt")));
  rmSync(dir, { recursive: true });
}
// case: tar_pack_round_trip
// expect: entries: a.txt file 5 hello | sub/ directory 0 | sub/b.txt file 3 bye
// expect: long: true
// expect: system: a.txt|sub/|sub/b.txt
// expect: system gzip: a.txt|sub/|sub/b.txt
// An archive pack writes reads back through entries() and through the system's tar, plain and
// gzipped, with a long path kept through a PAX header.
import { create, entries, list, TarError } from "std:tar";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function main(): Promise<void> throws IoError | ZlibError | Error | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  mkdirSync(join(dir, "src", "sub"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  writeFileSync(join(dir, "src", "sub", "b.txt"), "bye");
  await create(join(dir, "x.tar"), ["a.txt", "sub"], { cwd: join(dir, "src") });
  await create(join(dir, "x.tgz"), ["a.txt", "sub"], { cwd: join(dir, "src"), gzip: true });
  let parts: string[] = [];
  let all = entries(join(dir, "x.tar"));
  for await (const e of all) parts.push(e.path + " " + e.type + " " + String(e.size) + (e.type === "file" ? " " + new TextDecoder().decode(e.data) : ""));
  console.log("entries:", parts.join(" | "));
  const name = "d".repeat(150) + "/" + "f".repeat(120);
  mkdirSync(join(dir, "long", "d".repeat(150)), { recursive: true });
  writeFileSync(join(dir, "long", name), "x");
  await create(join(dir, "long.tar"), [name], { cwd: join(dir, "long") });
  const long = await list(join(dir, "long.tar"));
  console.log("long:", long[0]!.path === name);
  const t = spawnSync("tar", ["-tf", join(dir, "x.tar")]);
  console.log("system:", new TextDecoder().decode(t.stdout).trim().split("\n").join("|"));
  const z = spawnSync("tar", ["-tzf", join(dir, "x.tgz")]);
  console.log("system gzip:", new TextDecoder().decode(z.stdout).trim().split("\n").join("|"));
  rmSync(dir, { recursive: true });
}
// case: tar_extract_refuses_symlink_chains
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
import { extract, pack, TarError } from "std:tar";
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

async function main(): Promise<void> throws IoError | ZlibError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-chain-"));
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
// case: tar_bounds_and_metadata
// expect: wrapping size: this tar archive holds more than 1073741824 bytes; raise maxBytes if it is trusted
// expect: binary size past i64: this tar archive holds more than 1073741824 bytes; raise maxBytes if it is trusted
// expect: long names in a row: this tar archive has more than four long-name or PAX headers in a row; the archive is corrupt
// expect: metadata bytes: this tar archive holds more than 32 bytes; raise maxBytes if it is trusted
// expect: packed gzip: this gzip archive is larger than its limits allow; raise maxBytes or maxEntries if it is trusted
// Headers built by hand: a size that wraps the running total, a base-256 size past i64, metadata
// entries that must count against the limits, and a gzip archive too large to gather.
import { list, TarError } from "std:tar";
import { gzipSync, ZlibError } from "node:zlib";

function octalField(n: i64, length: i64): u8[] {
  let digits = n.toString(8);
  while ((digits.length as i64) < length - 1) digits = "0" + digits;
  let out = new TextEncoder().encode(digits);
  out.push(0);
  return out;
}

function header(name: string, flag: i64, size: u8[]): u8[] {
  let block: u8[] = new Array<u8>(512).fill(0);
  const fields: [i64, u8[]][] = [[0, new TextEncoder().encode(name)], [100, octalField(0o644, 8)], [124, size], [136, octalField(0, 12)], [257, new TextEncoder().encode("ustar")], [263, new TextEncoder().encode("00")]];
  for (const [at, bytes] of fields) for (let i = 0; i < (bytes.length as i64); i++) block[(at + i) as usize] = bytes[i as usize]!;
  block[156] = flag as u8;
  for (let i = 148; i < 156; i++) block[i as usize] = 32;
  let sum = 0;
  for (const b of block) sum += b as i64;
  const check = octalField(sum, 7);
  for (let i = 0; i < 7; i++) block[(148 + i) as usize] = check[i as usize]!;
  return block;
}

function entry(out: Mut<u8[]>, name: string, flag: i64, data: Ref<u8[]>) {
  for (const b of header(name, flag, octalField(data.length as i64, 12))) out.push(b);
  for (const b of data) out.push(b);
  for (let i = data.length as i64; i % 512 !== 0; i++) out.push(0);
}

function ending(out: Mut<u8[]>) {
  for (let i = 0; i < 1024; i++) out.push(0);
}

async function attempt(what: string, source: u8[], limits: { maxEntries?: i64; maxBytes?: i64 }): Promise<void> {
  try {
    const _h = await list(source, limits);
    console.log(what + ": listed");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function main(): Promise<void> throws ZlibError {
  const hello = new TextEncoder().encode("hello");
  let wrapping: u8[] = [];
  entry(wrapping, "a", 48, hello);
  let huge: u8[] = [0x80, 0, 0, 0, 0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff];
  for (const b of header("b", 48, huge)) wrapping.push(b);
  ending(wrapping);
  await attempt("wrapping size", wrapping, {});
  let past: u8[] = [];
  let over: u8[] = [0x80, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff];
  for (const b of header("c", 48, over)) past.push(b);
  ending(past);
  await attempt("binary size past i64", past, {});
  let names: u8[] = [];
  for (let i = 0; i < 6; i++) entry(names, "././@LongLink", 76, new TextEncoder().encode("abc"));
  entry(names, "a", 48, hello);
  ending(names);
  await attempt("long names in a row", names, {});
  let meta: u8[] = [];
  entry(meta, "././@LongLink", 75, new TextEncoder().encode("t".repeat(30)));
  entry(meta, "a", 48, hello);
  ending(meta);
  await attempt("metadata bytes", meta, { maxBytes: 32 });
  let noise: u8[] = [];
  let seed = 12345;
  for (let i = 0; i < 20000; i++) {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    noise.push((seed >> 16) as u8);
  }
  await attempt("packed gzip", gzipSync(noise), { maxBytes: 100, maxEntries: 1 });
}
// case: tar_extract_keeps_root_mode
// expect: root mode 488
// expect: sub mode 448
// A directory entry naming the target itself leaves the target's mode alone; one below it still
// gets its own.
import { extract, TarError } from "std:tar";
import { chmodSync, lstatSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function header(name: string, mode: string): u8[] {
  let block: u8[] = new Array<u8>(512).fill(0);
  const fields: [i64, string][] = [[0, name], [100, mode], [124, "00000000000"], [136, "00000000000"], [257, "ustar"], [263, "00"]];
  for (const [at, text] of fields) {
    const bytes = new TextEncoder().encode(text);
    for (let i = 0; i < (bytes.length as i64); i++) block[(at + i) as usize] = bytes[i as usize]!;
  }
  block[156] = 53;
  for (let i = 148; i < 156; i++) block[i as usize] = 32;
  let sum = 0;
  for (const b of block) sum += b as i64;
  let digits = sum.toString(8);
  while ((digits.length as i64) < 6) digits = "0" + digits;
  const check = new TextEncoder().encode(digits);
  for (let i = 0; i < 6; i++) block[(148 + i) as usize] = check[i as usize]!;
  block[154] = 0;
  return block;
}

async function main(): Promise<void> throws IoError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  const out = join(dir, "out");
  mkdirSync(out);
  chmodSync(out, 0o750);
  let bytes: u8[] = [];
  for (const b of header("./", "0000777")) bytes.push(b);
  for (const b of header("sub/", "0000700")) bytes.push(b);
  for (let i = 0; i < 1024; i++) bytes.push(0);
  const _w = await extract(bytes, out);
  console.log("root mode", lstatSync(out).mode & 0o777);
  console.log("sub mode", lstatSync(join(out, "sub")).mode & 0o777);
  rmSync(dir, { recursive: true });
}
// case: tar_negative_limits
// expect: maxBytes -1: this tar archive holds more than 0 bytes; raise maxBytes if it is trusted
// expect: maxEntries -1: this tar archive holds more than 0 entries; raise maxEntries if it is trusted
// Limits below 0 on a gzip archive refuse as 0 does rather than overflowing the limit sums.
import { list, pack, TarError } from "std:tar";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function attempt(what: string, source: u8[], limits: { maxEntries?: i64; maxBytes?: i64 }): Promise<void> {
  try {
    const _h = await list(source, limits);
    console.log(what + ": listed");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function main(): Promise<void> throws IoError | ZlibError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  writeFileSync(join(dir, "a.txt"), "hello hello hello");
  let gz: u8[] = [];
  let chunks = pack(["a.txt"], { cwd: dir, gzip: true });
  for await (const c of chunks) for (const b of c) gz.push(b);
  await attempt("maxBytes -1", gz.clone(), { maxBytes: -1 });
  await attempt("maxEntries -1", gz.clone(), { maxEntries: -1 });
  rmSync(dir, { recursive: true });
}
// case: tar_gzip_unlimited
// expect: a.txt 5 hello
// Limits as large as an i64 goes read a gzip archive as having no cap.
import { create, entries, TarError } from "std:tar";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

const MAX_I64 = 9223372036854775807;

async function main(): Promise<void> throws IoError | ZlibError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  mkdirSync(join(dir, "src"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  await create(join(dir, "x.tgz"), ["a.txt"], { cwd: join(dir, "src"), gzip: true });
  let all = entries(join(dir, "x.tgz"), { maxBytes: MAX_I64, maxRatio: MAX_I64, maxEntries: MAX_I64 });
  for await (const e of all) console.log(e.path, e.size, new TextDecoder().decode(e.data));
  rmSync(dir, { recursive: true });
}
// case: tar_multibyte_paths
// expect: accents: x ok
// expect: cjk: x ok
// expect: emoji: x ok
// expect: name of 100 bytes: 0 ok
// expect: prefix of 155 bytes: 0 ok
// expect: prefix of 156 bytes: x ok
// expect: long cjk: x ok
// Paths with multibyte characters, measured in UTF-8 bytes against ustar's 100-byte name and
// 155-byte prefix: a path that fits is split into them, one that doesn't gets a PAX header, and
// both read back the same through entries() and the system's tar. The first header's type is
// printed: 0 for a plain ustar entry, x for a PAX header.
import { create, list, TarError } from "std:tar";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { ZlibError } from "node:zlib";

async function main(): Promise<void> throws IoError | ZlibError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  const cases: [string, string][] = [
    ["accents", "café/" + "naïve-".repeat(20) + ".txt"],
    ["cjk", "文件/" + "数据".repeat(20) + ".txt"],
    ["emoji", "📦/" + "🐟".repeat(30)],
    ["name of 100 bytes", "é".repeat(50)],
    ["prefix of 155 bytes", "é".repeat(77) + "a/" + "ü".repeat(50)],
    ["prefix of 156 bytes", "é".repeat(78) + "/x"],
    ["long cjk", "数".repeat(40) + "/" + "据".repeat(40)],
  ];
  let n = 0;
  for (const [what, path] of cases) {
    n++;
    const src = join(dir, `src${n}`);
    mkdirSync(join(src, dirname(path)), { recursive: true });
    writeFileSync(join(src, path), "data of " + what);
    const archive = join(dir, `${n}.tar`);
    await create(archive, [path], { cwd: src });
    const type = String.fromCharCode(readFileSync(archive)[156]! as u16);
    const headers = await list(archive);
    const out = join(dir, `out${n}`);
    mkdirSync(out);
    const r = spawnSync("env", ["LC_ALL=C.UTF-8", "tar", "-xf", archive, "-C", out]);
    const back = r.status === 0 ? readFileSync(join(out, path), "utf8") : "";
    const ok = headers.length === 1 && headers[0]!.path === path && back === "data of " + what;
    console.log(`${what}:`, type, ok ? "ok" : "wrong: " + headers[0]!.path + " " + new TextDecoder().decode(r.stderr));
  }
  rmSync(dir, { recursive: true });
}
// case: tar_extract_hard_links_and_absolute_paths
// expect: hard link: hello true
// expect: link climbing: '../outside.txt' climbs out of the target, which extract refuses
// expect: link to an absolute path: '/etc/hosts' is an absolute path, which extract refuses; an entry lands inside the target
// expect: link through a symlink: 'b' would be written through the symlink 'hop', which extract refuses
// expect: link to a symlink: 'b' would be written through the symlink 'hop', which extract refuses
// expect: absolute entry: '/abs.txt' is an absolute path, which extract refuses; an entry lands inside the target
// expect: nothing outside: true
// Archives built by hand: a hard link extracted as one, and hard links climbing out, naming an
// absolute path or reached through a symlink refused, as is an entry with an absolute path.
import { extract, TarError } from "std:tar";
import { existsSync, lstatSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function octalField(n: i64, length: i64): u8[] {
  let digits = n.toString(8);
  while ((digits.length as i64) < length - 1) digits = "0" + digits;
  let out = new TextEncoder().encode(digits);
  out.push(0);
  return out;
}

function header(name: string, flag: i64, size: i64, target: string): u8[] {
  let block: u8[] = new Array<u8>(512).fill(0);
  const fields: [i64, u8[]][] = [[0, new TextEncoder().encode(name)], [100, octalField(0o644, 8)], [124, octalField(size, 12)], [136, octalField(0, 12)], [157, new TextEncoder().encode(target)], [257, new TextEncoder().encode("ustar")], [263, new TextEncoder().encode("00")]];
  for (const [at, bytes] of fields) for (let i = 0; i < (bytes.length as i64); i++) block[(at + i) as usize] = bytes[i as usize]!;
  block[156] = flag as u8;
  for (let i = 148; i < 156; i++) block[i as usize] = 32;
  let sum = 0;
  for (const b of block) sum += b as i64;
  const check = octalField(sum, 7);
  for (let i = 0; i < 7; i++) block[(148 + i) as usize] = check[i as usize]!;
  return block;
}

function file(out: Mut<u8[]>, name: string, text: string) {
  const data = new TextEncoder().encode(text);
  for (const b of header(name, 48, data.length as i64, "")) out.push(b);
  for (const b of data) out.push(b);
  for (let i = data.length as i64; i % 512 !== 0; i++) out.push(0);
}

function link(out: Mut<u8[]>, name: string, flag: i64, target: string) {
  for (const b of header(name, flag, 0, target)) out.push(b);
}

function ending(out: Mut<u8[]>) {
  for (let i = 0; i < 1024; i++) out.push(0);
}

async function attempt(what: string, bytes: u8[], to: string): Promise<void> {
  try {
    const _w = await extract(bytes, to);
    console.log(what + ": extracted");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function main(): Promise<void> throws IoError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  let linked: u8[] = [];
  file(linked, "a.txt", "hello");
  link(linked, "b", 49, "a.txt");
  ending(linked);
  const out = join(dir, "t1");
  const _w = await extract(linked, out);
  console.log("hard link:", new TextDecoder().decode(readFileSync(join(out, "b"))), lstatSync(join(out, "b")).ino === lstatSync(join(out, "a.txt")).ino);
  let climbing: u8[] = [];
  link(climbing, "b", 49, "../outside.txt");
  ending(climbing);
  await attempt("link climbing", climbing, join(dir, "t2"));
  let absolute: u8[] = [];
  link(absolute, "b", 49, "/etc/hosts");
  ending(absolute);
  await attempt("link to an absolute path", absolute, join(dir, "t3"));
  let through: u8[] = [];
  file(through, "real/x.txt", "x");
  link(through, "hop", 50, "real");
  link(through, "b", 49, "hop/x.txt");
  ending(through);
  await attempt("link through a symlink", through, join(dir, "t4"));
  let toLink: u8[] = [];
  link(toLink, "hop", 50, "real");
  link(toLink, "b", 49, "hop");
  ending(toLink);
  await attempt("link to a symlink", toLink, join(dir, "t5"));
  let rooted: u8[] = [];
  file(rooted, "/abs.txt", "x");
  ending(rooted);
  await attempt("absolute entry", rooted, join(dir, "t6"));
  console.log("nothing outside:", !existsSync(join(dir, "outside.txt")) && !existsSync("/abs.txt"));
  rmSync(dir, { recursive: true });
}
// case: tar_truncated_and_gnu_headers
// expect: truncated header: this tar archive ends inside a header
// expect: truncated data: this tar archive ends inside an entry's data
// expect: gnu long names: true symlink true
// expect: gnu binary size: bin.txt file 5 hello
// Archives built by hand: one cut inside a header and one inside an entry's data are refused, and
// GNU's long name and long link target headers and its base-256 size are read.
import { entries, list, TarError } from "std:tar";

function octalField(n: i64, length: i64): u8[] {
  let digits = n.toString(8);
  while ((digits.length as i64) < length - 1) digits = "0" + digits;
  let out = new TextEncoder().encode(digits);
  out.push(0);
  return out;
}

function header(name: string, flag: i64, size: u8[], target: string): u8[] {
  let block: u8[] = new Array<u8>(512).fill(0);
  const fields: [i64, u8[]][] = [[0, new TextEncoder().encode(name)], [100, octalField(0o644, 8)], [124, size], [136, octalField(0, 12)], [157, new TextEncoder().encode(target)], [257, new TextEncoder().encode("ustar")], [263, new TextEncoder().encode("00")]];
  for (const [at, bytes] of fields) for (let i = 0; i < (bytes.length as i64); i++) block[(at + i) as usize] = bytes[i as usize]!;
  block[156] = flag as u8;
  for (let i = 148; i < 156; i++) block[i as usize] = 32;
  let sum = 0;
  for (const b of block) sum += b as i64;
  const check = octalField(sum, 7);
  for (let i = 0; i < 7; i++) block[(148 + i) as usize] = check[i as usize]!;
  return block;
}

function entry(out: Mut<u8[]>, name: string, flag: i64, data: Ref<u8[]>, target: string) {
  for (const b of header(name, flag, octalField(data.length as i64, 12), target)) out.push(b);
  for (const b of data) out.push(b);
  for (let i = data.length as i64; i % 512 !== 0; i++) out.push(0);
}

function ending(out: Mut<u8[]>) {
  for (let i = 0; i < 1024; i++) out.push(0);
}

async function attempt(what: string, source: u8[]): Promise<void> {
  try {
    const _h = await list(source);
    console.log(what + ": listed");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function main(): Promise<void> throws IoError | TarError {
  const hello = new TextEncoder().encode("hello");
  const none: u8[] = [];
  let whole: u8[] = [];
  entry(whole, "a.txt", 48, hello, "");
  await attempt("truncated header", whole.slice(0, 300));
  let big: u8[] = [];
  entry(big, "big.txt", 48, new TextEncoder().encode("x".repeat(5000)), "");
  await attempt("truncated data", big.slice(0, 1200));
  const longPath = "d".repeat(150) + "/" + "l".repeat(80);
  const longTarget = "t".repeat(130) + "/" + "x".repeat(70);
  let gnu: u8[] = [];
  entry(gnu, "././@LongLink", 76, new TextEncoder().encode(longPath), "");
  entry(gnu, "././@LongLink", 75, new TextEncoder().encode(longTarget), "");
  entry(gnu, "short", 50, none, "cut");
  ending(gnu);
  const named = await list(gnu);
  console.log("gnu long names:", named.length === 1 && named[0]!.path === longPath, named[0]!.type, named[0]!.target === longTarget);
  let binary: u8[] = [];
  const size: u8[] = [0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5];
  for (const b of header("bin.txt", 48, size, "")) binary.push(b);
  for (const b of hello) binary.push(b);
  for (let i = 5; i < 512; i++) binary.push(0);
  ending(binary);
  let all = entries(binary);
  for await (const e of all) console.log("gnu binary size:", e.path, e.type, e.size, new TextDecoder().decode(e.data));
}
// case: tar_extract_strip_and_filter
// expect: written: a.txt | hard | sub | sub/b.txt
// expect: a.txt hello
// expect: hard hello
// expect: notes.md false
// expect: climbing: '../evil.txt' climbs out of the target, which extract refuses
// expect: unstripped: true
// expect: too short: 0
// strip drops the archive's top folder, a hard link's target included; filter sees each path as
// archived; and a path strip makes climb out is refused, where unstripped it lands inside.
import { extract, pack, TarError, type TarHeader } from "std:tar";
import { spawnSync } from "node:child_process";
import { existsSync, linkSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join, relative } from "node:path";

async function main(): Promise<void> throws IoError | ZlibError | Error | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-strip-"));
  const src = join(dir, "src");
  mkdirSync(join(src, "pkg", "sub"), { recursive: true });
  writeFileSync(join(src, "pkg", "a.txt"), "hello");
  writeFileSync(join(src, "pkg", "notes.md"), "skip");
  writeFileSync(join(src, "pkg", "sub", "b.txt"), "bye");
  linkSync(join(src, "pkg", "a.txt"), join(src, "pkg", "hard"));
  spawnSync("env", ["COPYFILE_DISABLE=1", "tar", "-cf", join(dir, "x.tar"), "-C", src, "pkg"]);
  const out = join(dir, "out");
  const written = await extract(join(dir, "x.tar"), out, { strip: 1, filter: (path: string, header: TarHeader) => path.startsWith("pkg/") && !header.path.endsWith(".md") });
  let shown: string[] = [];
  for (const w of written) shown.push(relative(out, w));
  shown.sort();
  console.log("written:", shown.join(" | "));
  console.log("a.txt", new TextDecoder().decode(readFileSync(join(out, "a.txt"))));
  console.log("hard", new TextDecoder().decode(readFileSync(join(out, "hard"))));
  console.log("notes.md", existsSync(join(out, "notes.md")));
  const inner = join(dir, "a", "inner");
  mkdirSync(inner, { recursive: true });
  writeFileSync(join(inner, "evil.txt"), "x");
  let climbing: u8[] = [];
  let chunks = pack(["x/../evil.txt"], { cwd: inner });
  for await (const chunk of chunks) for (const b of chunk) climbing.push(b);
  try {
    const _w = await extract(climbing.clone(), join(dir, "t1"), { strip: 1 });
    console.log("climbing: extracted");
  } catch (e) {
    console.log("climbing: " + e.message);
  }
  const _u = await extract(climbing, join(dir, "t2"));
  console.log("unstripped:", existsSync(join(dir, "t2", "evil.txt")));
  const none = await extract(join(dir, "x.tar"), join(dir, "t3"), { strip: 5 });
  console.log("too short:", none.length);
  rmSync(dir, { recursive: true });
}
// case: tar_read_entry
// expect: read: bye
// expect: gzip: hello
// expect: missing: true
// expect: directory: 0
// readEntry gives one entry's data, from a path or the bytes of a gzip archive, and undefined for
// a path the archive doesn't hold.
import { create, readEntry, TarError } from "std:tar";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

async function main(): Promise<void> throws IoError | ZlibError | Error | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-read-"));
  mkdirSync(join(dir, "src", "sub"), { recursive: true });
  writeFileSync(join(dir, "src", "a.txt"), "hello");
  writeFileSync(join(dir, "src", "sub", "b.txt"), "bye");
  await create(join(dir, "x.tar"), ["a.txt", "sub"], { cwd: join(dir, "src") });
  await create(join(dir, "x.tgz"), ["a.txt", "sub"], { cwd: join(dir, "src"), gzip: true });
  const b = await readEntry(join(dir, "x.tar"), "sub/b.txt");
  console.log("read:", b !== undefined ? new TextDecoder().decode(b) : "missing");
  const a = await readEntry(readFileSync(join(dir, "x.tgz")), "a.txt");
  console.log("gzip:", a !== undefined ? new TextDecoder().decode(a) : "missing");
  const missing = await readEntry(join(dir, "x.tar"), "nope.txt");
  console.log("missing:", missing === undefined);
  const d = await readEntry(join(dir, "x.tar"), "sub/");
  console.log("directory:", d !== undefined ? String(d.length) : "missing");
  rmSync(dir, { recursive: true });
}
// case: tar_pack_filter_and_entries
// expect: filtered: pkg/ | pkg/a.txt | pkg/sub/ | pkg/sub/b.txt
// expect: entries: x/ directory 0 493 0 | x/a.txt file 2 493 1700000000 hi | x/c.txt file 3 420 0 bye
// expect: system: x/|x/a.txt|x/c.txt
// expect: gzip: x/ | x/a.txt | x/c.txt
// expect: same bytes: true
// pack's filter drops a file and a whole directory, and packEntries builds archives from entries
// made in memory, filtered, plain and gzipped, that entries() and the system's tar read back.
import { entries, list, pack, packEntries, TarError, type TarHeader } from "std:tar";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { ZlibError } from "node:zlib";
import { join } from "node:path";

function shown(headers: Ref<TarHeader[]>): string {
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
    { path: "x/c.txt", data: new TextEncoder().encode("bye") },
  ];
}

async function main(): Promise<void> throws IoError | ZlibError | Error | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-entries-"));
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
  for await (const e of all) parts.push(e.path + " " + e.type + " " + String(e.size) + " " + String(e.mode) + " " + String(e.mtime) + (e.type === "file" ? " " + new TextDecoder().decode(e.data) : ""));
  console.log("entries:", parts.join(" | "));
  writeFileSync(join(dir, "x.tar"), bytes.clone());
  const t = spawnSync("tar", ["-tf", join(dir, "x.tar")]);
  console.log("system:", new TextDecoder().decode(t.stdout).trim().split("\n").join("|"));
  const gz = await list(packEntries(made(), { gzip: true, filter: (path: string) => !path.endsWith(".md") && !path.startsWith("skip") }));
  console.log("gzip:", shown(gz));
  const again = packEntries(made(), { filter: (path: string) => !path.endsWith(".md") && path !== "skip/" });
  let same = again.length === bytes.length;
  for (let i = 0; same && i < (bytes.length as i64); i++) same = again[i as usize]! === bytes[i as usize]!;
  console.log("same bytes:", same);
  rmSync(dir, { recursive: true });
}
// case: archive_stream_failed
// expect: tar: the archive's stream failed: the disk went
// expect: zip: the archive's stream failed: the disk went
// An archive read from a stream that fails throws its error, not one about a short archive.
import { list as listTar } from "std:tar";
import { list as listZip } from "std:zip";
function failing(): ReadableStream<u8[]> {
  return new ReadableStream<u8[]>({
    pull: (c: ReadableStreamDefaultController<u8[]>) => {
      c.error(new Error("the disk went"));
    },
  });
}
async function main(): Promise<void> {
  try {
    const all = await listTar(failing());
    console.log(all.length);
  } catch (e) {
    console.log("tar: " + e.message);
  }
  try {
    const all = await listZip(failing());
    console.log(all.length);
  } catch (e) {
    console.log("zip: " + e.message);
  }
}
// case: tar_strips_special_mode_bits
// Setuid, setgid and sticky bits on extracted files and directories are masked off.
// expect: dir-special 0 dir-perm 493
// expect: file-special 0 file-perm 493
import { extract, TarError } from "std:tar";
import { lstatSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function tarHeader(name: string, mode: string, flag: i64, size: i64): u8[] {
  let block: u8[] = new Array<u8>(512).fill(0);
  let sizeOct = size.toString(8);
  while ((sizeOct.length as i64) < 11) sizeOct = "0" + sizeOct;
  const fields: [i64, string][] = [[0, name], [100, mode], [124, sizeOct], [136, "00000000000"], [257, "ustar"], [263, "00"]];
  for (const [at, text] of fields) {
    const bytes = new TextEncoder().encode(text);
    for (let i = 0; i < (bytes.length as i64); i++) block[(at + i) as usize] = bytes[i as usize]!;
  }
  block[156] = flag as u8;
  for (let i = 148; i < 156; i++) block[i as usize] = 32;
  let sum = 0;
  for (const b of block) sum += b as i64;
  let digits = sum.toString(8);
  while ((digits.length as i64) < 6) digits = "0" + digits;
  const check = new TextEncoder().encode(digits);
  for (let i = 0; i < 6; i++) block[(148 + i) as usize] = check[i as usize]!;
  block[154] = 0;
  return block;
}

async function main(): Promise<void> throws IoError | TarError {
  const dir = mkdtempSync(join(tmpdir(), "fish-tar-"));
  let archive: u8[] = [];
  for (const b of tarHeader("sub/", "0006755", 53, 0)) archive.push(b);
  const body = new TextEncoder().encode("hi");
  for (const b of tarHeader("sub/tool", "0004755", 48, body.length as i64)) archive.push(b);
  for (const b of body) archive.push(b);
  for (let i = body.length as i64; i < 512; i++) archive.push(0);
  for (let i = 0; i < 1024; i++) archive.push(0);
  const out = join(dir, "out");
  await extract(archive, out);
  const dm = lstatSync(join(out, "sub")).mode;
  const fm = lstatSync(join(out, "sub", "tool")).mode;
  console.log("dir-special", dm & 0o7000, "dir-perm", dm & 0o777);
  console.log("file-special", fm & 0o7000, "file-perm", fm & 0o777);
  rmSync(dir, { recursive: true });
}
// case: tar_pax_huge_second_record
// mode: release
// A second PAX record whose length would wrap i64 when added to the current offset is ignored
// without panicking or corrupting the entry.
// expect: a
import { list, TarError } from "std:tar";

function tarHeader(name: string, flag: i64, size: i64): u8[] {
  let block: u8[] = new Array<u8>(512).fill(0);
  let sizeOct = size.toString(8);
  while ((sizeOct.length as i64) < 11) sizeOct = "0" + sizeOct;
  const fields: [i64, string][] = [[0, name], [100, "0000644"], [124, sizeOct], [136, "00000000000"], [257, "ustar"], [263, "00"]];
  for (const [at, text] of fields) {
    const bytes = new TextEncoder().encode(text);
    for (let i = 0; i < (bytes.length as i64); i++) block[(at + i) as usize] = bytes[i as usize]!;
  }
  block[156] = flag as u8;
  for (let i = 148; i < 156; i++) block[i as usize] = 32;
  let sum = 0;
  for (const b of block) sum += b as i64;
  let digits = sum.toString(8);
  while ((digits.length as i64) < 6) digits = "0" + digits;
  const check = new TextEncoder().encode(digits);
  for (let i = 0; i < 6; i++) block[(148 + i) as usize] = check[i as usize]!;
  block[154] = 0;
  return block;
}

function appendEntry(out: Mut<u8[]>, name: string, flag: i64, data: Ref<u8[]>) {
  for (const b of tarHeader(name, flag, data.length as i64)) out.push(b);
  for (const b of data) out.push(b);
  for (let i = data.length as i64; i % 512 !== 0; i++) out.push(0);
}

async function main(): Promise<void> throws IoError | TarError {
  const pax = new TextEncoder().encode("10 path=a\n9223372036854775807 path=b\n");
  const body = new TextEncoder().encode("hi");
  let archive: u8[] = [];
  appendEntry(archive, "pax", 120, pax);
  appendEntry(archive, "orig", 48, body);
  for (let i = 0; i < 1024; i++) archive.push(0);
  const found = await list(archive);
  console.log(found[0]!.path);
}
