import {
  closeSync,
  lstatSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  readSync,
  rmSync,
  symlinkSync,
  linkSync,
  utimesSync,
  chmodSync,
  writeFileSync,
} from "std:fs";
import {
  dirname,
  isAbsolute,
  join,
  normalize,
  relative,
  resolve,
} from "std:path";
import { gunzipSync, gzipSync, ZlibError } from "zlib";
import { open } from "fs/promises";

// What reading, extracting or writing an archive refuses, naming the entry where it can.
export class TarError extends Error {
  path: string;
  constructor(message: string, path: string = "") {
    super(message);
    this.path = path;
  }
}

export type TarEntryType = "file" | "directory" | "symlink" | "link";
// An entry's header: its path inside the archive, what it is, its data's size, its mode's
// permission bits, its time in seconds since the epoch, and a link's target.
export type TarHeader = {
  path: string;
  type: TarEntryType;
  size: i64;
  mode: i64;
  mtime: i64;
  target: string;
};
export type TarEntry = {
  path: string;
  type: TarEntryType;
  size: i64;
  mode: i64;
  mtime: i64;
  target: string;
  data: u8[];
};
// An archive given as a path, its bytes, or a stream of its chunks.
export type TarSource = string | u8[] | ReadableStream<u8[]>;
// How much an archive may hold before it is refused: entries, bytes of entry data in all, and
// for a gzip archive bytes unpacked per byte packed.
export type TarLimits = { maxEntries?: i64; maxBytes?: i64; maxRatio?: i64 };

const MAX_ENTRIES = 10000;
const MAX_BYTES = 1073741824;
const MAX_RATIO = 100;
const MAX_I64 = 9223372036854775807;

// a + b for sizes, held at the largest i64 rather than wrapping.
function plus(a: i64, b: i64): i64 {
  return a > MAX_I64 - b ? MAX_I64 : a + b;
}

// A source's bytes as chunks, read a block at a time from a path.
async function* chunksOf(
  source: TarSource,
): AsyncGenerator<u8[]> throws IoError {
  if (typeof source === "string") {
    // ponytail: a generator can't yield inside try...finally yet, so a reader that stops early
    // leaves the descriptor open until the program ends.
    const path = source.clone();
    const fd = await spawnBlocking(() => openSync(path, "r"));
    while (true) {
      const chunk = await spawnBlocking((): u8[] => {
        let buffer: u8[] = new Array<u8>(65536).fill(0);
        const n = readSync(fd, buffer, 0, 65536, null);
        return buffer.slice(0, n);
      });
      if (chunk.length === 0) break;
      yield chunk;
    }
    await spawnBlocking(() => closeSync(fd));
  } else if (Array.isArray(source)) yield source;
  else {
    const origin = source.__origin();
    for await (const chunk of source.__values()) yield chunk;
    const broken = __streamBroken(origin);
    if (broken !== null)
      throw new IoError("the archive's stream failed: " + broken);
  }
}

// A field of a header: ASCII up to its first NUL.
function text(block: Ref<u8[]>, at: i64, length: i64): string {
  let end = at;
  while (end < at + length && block[end as usize]! !== 0) end++;
  return new TextDecoder().decode(block.slice(at, end));
}

// A numeric field: octal digits, or, with its top bit set, a big-endian binary number, as GNU
// tar writes sizes past octal's reach.
function number(block: Ref<u8[]>, at: i64, length: i64): i64 {
  if (((block[at as usize]! as i64) & 0x80) !== 0) {
    let n = 0;
    for (let i = at + 1; i < at + length; i++) {
      // Past i64, given as -1 for the caller to refuse.
      if (n > MAX_I64 / 256) return -1;
      n = n * 256 + (block[i as usize]! as i64);
    }
    return n;
  }
  let n = 0;
  for (let i = at; i < at + length; i++) {
    const c = block[i as usize]! as i64;
    if (c >= 48 && c <= 55) n = n * 8 + (c - 48);
    else if (n > 0 || (c !== 32 && c !== 0)) break;
  }
  return n;
}

// Whether a block's checksum, its bytes summed with the checksum field read as spaces, matches.
function checked(block: Ref<u8[]>): boolean {
  let sum = 0;
  for (let i = 0; i < 512; i++)
    sum += i >= 148 && i < 156 ? 32 : (block[i as usize]! as i64);
  return sum === number(block, 148, 8);
}

function zeros(block: Ref<u8[]>): boolean {
  for (const b of block) if (b !== 0) return false;
  return true;
}

// A PAX header's records, "length key=value\n" each, as their keys and values.
function paxRecords(data: Ref<u8[]>): Map<string, string> {
  let out = new Map<string, string>();
  // A record's length counts bytes, so records are found in the bytes and decoded one by one.
  const end = data.length as i64;
  let at = 0;
  while (at < end) {
    const space = data.indexOf(0x20, at);
    if (space < 0) break;
    const length =
      parseInt(new TextDecoder().decode(data.slice(at, space))) ?? 0;
    if (length <= space - at || length > end - at) break;
    const record = new TextDecoder().decode(
      data.slice(space + 1, at + length - 1),
    );
    const eq = record.indexOf("=");
    if (eq > 0)
      out.set(record.slice(0, eq), record.slice(eq + 1, record.length as i64));
    at += length;
  }
  return out;
}

function typeOf(flag: i64, path: string): TarEntryType | null {
  // '0' and NUL are files, as is '7', a contiguous file; '5' a directory, '2' a symlink and '1'
  // a hard link. A name ending in '/' is an old-style directory.
  if (flag === 48 || flag === 0 || flag === 55)
    return path.endsWith("/") ? "directory" : "file";
  if (flag === 53) return "directory";
  if (flag === 50) return "symlink";
  if (flag === 49) return "link";
  return null;
}

// The archive's raw chunks, inflated first when they start as gzip does, within the limits.
async function* inflated(
  source: TarSource,
  maxBytes: i64,
  maxEntries: i64,
  ratio: i64,
): AsyncGenerator<u8[]> throws IoError | TarError {
  let decided = false;
  let head: u8[] = [];
  let packed: u8[] = [];
  let gzip = false;
  // The headers come on top of the entries' data, up to three blocks an entry with long names.
  const headers =
    maxEntries > (MAX_I64 - maxBytes) / 1536
      ? MAX_I64
      : maxBytes + 1536 * maxEntries;
  // Deflate's stored blocks add a few bytes in every 64 KiB, so packed can pass unpacked slightly.
  const packedCap = plus(headers, headers / 1024 + 1024);
  let chunks = chunksOf(source);
  for await (const chunk of chunks) {
    if (!decided) {
      if (head.length === 0) head = chunk;
      else for (const b of chunk) head.push(b);
      if (head.length < 2) continue;
      decided = true;
      gzip = head[0]! === 0x1f && head[1]! === 0x8b;
      if (!gzip) {
        yield head;
        head = [];
        continue;
      }
      packed = head;
      head = [];
      if ((packed.length as i64) > packedCap)
        throw new TarError(
          "this gzip archive is larger than its limits allow; raise maxBytes or maxEntries if it is trusted",
        );
      continue;
    }
    if (!gzip) {
      yield chunk;
      continue;
    }
    // ponytail: zlib in std inflates whole buffers, so a gzip archive is held packed and then
    // unpacked; a streaming inflate would hold a window instead.
    for (const b of chunk) packed.push(b);
    if ((packed.length as i64) > packedCap)
      throw new TarError(
        "this gzip archive is larger than its limits allow; raise maxBytes or maxEntries if it is trusted",
      );
  }
  if (!decided) {
    if (head.length > 0) yield head;
    return;
  }
  if (!gzip) return;
  const n = packed.length as i64;
  const most = n === 0 || ratio > headers / n ? headers : n * ratio;
  // zlib takes a cap of 1 to 2 ** 53 - 1; limits past that mean no cap at all.
  const cap = most > 9007199254740991 ? 9007199254740991 : most < 1 ? 1 : most;
  let unpacked: u8[] = [];
  try {
    unpacked = await spawnBlocking(() =>
      gunzipSync(packed, { maxOutputLength: cap }),
    );
  } catch (e) {
    throw new TarError(
      "this gzip archive unpacks past its limits, or isn't gzip: " +
        e.message +
        "; raise maxBytes or maxRatio if it is trusted",
    );
  }
  yield unpacked;
}

// The archive's entries, one at a time, each read whole. Throws TarError on a corrupt header or
// past a limit.
export async function* entries(
  source: TarSource,
  limits: TarLimits = {},
): AsyncGenerator<TarEntry> throws IoError | TarError {
  // A limit below 0 refuses as 0 does, and is held there so no sum below can overflow.
  const maxEntries =
    (limits.maxEntries ?? MAX_ENTRIES) < 0
      ? 0
      : (limits.maxEntries ?? MAX_ENTRIES);
  const maxBytes =
    (limits.maxBytes ?? MAX_BYTES) < 0 ? 0 : (limits.maxBytes ?? MAX_BYTES);
  const maxRatio =
    (limits.maxRatio ?? MAX_RATIO) < 0 ? 0 : (limits.maxRatio ?? MAX_RATIO);
  let chunks = inflated(source, maxBytes, maxEntries, maxRatio);
  // What has arrived, where reading has reached in it, and whether the input has ended.
  let held: u8[] = [];
  let offset = 0;
  let ended = false;
  let count = 0;
  let total = 0;
  // Long-name and PAX headers since the last entry; a real entry has at most one of each kind.
  let meta = 0;
  // A GNU long name or PAX header before an entry, for that entry alone.
  let longPath = "";
  let longTarget = "";
  let paxSize = -1;
  while (true) {
    // Dropping what has been read only once it is most of held keeps the copying linear.
    if (offset >= 65536 && offset * 2 >= (held.length as i64)) {
      held = held.slice(offset, held.length as i64);
      offset = 0;
    }
    while ((held.length as i64) - offset < 512 && !ended) {
      const step = await chunks.next();
      if (step.done === true) ended = true;
      else for (const b of step.value) held.push(b);
    }
    const block = held.slice(offset, offset + 512);
    offset += block.length as i64;
    if (block.length === 0 || zeros(block)) return;
    if (block.length < 512)
      throw new TarError("this tar archive ends inside a header");
    if (!checked(block))
      throw new TarError(
        "a tar header's checksum doesn't match; the archive is corrupt or isn't tar",
      );
    const name = text(block, 0, 100);
    const prefix = text(block, 345, 155);
    const magic = text(block, 257, 6);
    let path =
      magic.startsWith("ustar") && prefix.length > 0
        ? prefix + "/" + name
        : name;
    const flag = block[156]! as i64;
    let size = number(block, 124, 12);
    if (paxSize >= 0) size = paxSize;
    if (size < 0 || size > maxBytes - total || size > MAX_I64 - 511)
      throw new TarError(
        "this tar archive holds more than " +
          String(maxBytes) +
          " bytes; raise maxBytes if it is trusted",
        path,
      );
    total += size;
    const padded = ((size + 511) / 512) * 512;
    while ((held.length as i64) - offset < padded && !ended) {
      const step = await chunks.next();
      if (step.done === true) ended = true;
      else for (const b of step.value) held.push(b);
    }
    const data = held.slice(offset, plus(offset, padded));
    offset += data.length as i64;
    if ((data.length as i64) < size)
      throw new TarError("this tar archive ends inside an entry's data", path);
    const body = data.slice(0, size);
    if (flag === 76 || flag === 75 || flag === 120 || flag === 103) {
      meta++;
      if (meta > 4)
        throw new TarError(
          "this tar archive has more than four long-name or PAX headers in a row; the archive is corrupt",
          path,
        );
    } else meta = 0;
    // 'L' and 'K' are GNU's long name and long link target; 'x' a PAX header for the next
    // entry, 'g' one for every entry, which nothing here reads.
    if (flag === 76) {
      longPath = text(body, 0, size);
      continue;
    }
    if (flag === 75) {
      longTarget = text(body, 0, size);
      continue;
    }
    if (flag === 120) {
      const records = paxRecords(body);
      longPath = records.get("path") ?? longPath;
      longTarget = records.get("linkpath") ?? longTarget;
      const s = records.get("size");
      if (s !== undefined) paxSize = parseInt(s) ?? -1;
      continue;
    }
    if (flag === 103) continue;
    if (longPath.length > 0) path = longPath;
    const target = longTarget.length > 0 ? longTarget : text(block, 157, 100);
    longPath = "";
    longTarget = "";
    paxSize = -1;
    const type = typeOf(flag, path);
    if (type === null)
      throw new TarError(
        "'" +
          path +
          "' is a device, FIFO or another special entry, which isn't read",
        path,
      );
    count++;
    if (count > maxEntries)
      throw new TarError(
        "this tar archive holds more than " +
          String(maxEntries) +
          " entries; raise maxEntries if it is trusted",
        path,
      );
    const none: u8[] = [];
    yield {
      path,
      type,
      size: type === "file" ? size : 0,
      mode: number(block, 100, 8) & 0o7777,
      mtime: number(block, 136, 12),
      target,
      data: type === "file" ? body : none,
    };
  }
}

// The headers of the archive's entries, its data read past.
export async function list(
  source: TarSource,
  limits: TarLimits = {},
): Promise<TarHeader[]> throws IoError | TarError {
  let out: TarHeader[] = [];
  let all = entries(source, limits);
  for await (const e of all)
    out.push({
      path: e.path,
      type: e.type,
      size: e.size,
      mode: e.mode,
      mtime: e.mtime,
      target: e.target,
    });
  return out;
}

// The data of the entry at path, as entries() gives it, read up to that entry, or undefined when
// the archive has no entry there.
export async function readEntry(
  source: TarSource,
  path: string,
  limits: TarLimits = {},
): Promise<u8[] | undefined> throws IoError | TarError {
  let all = entries(source, limits);
  for await (const e of all) if (e.path === path) return e.data;
  return undefined;
}

// Where an entry's path lands under root, refusing an absolute path or one that climbs out.
function landing(root: string, path: string): string throws TarError {
  if (isAbsolute(path))
    throw new TarError(
      "'" +
        path +
        "' is an absolute path, which extract refuses; an entry lands inside the target",
      path,
    );
  const to = resolve(root, path);
  const rel = relative(root, to);
  if (rel === ".." || rel.startsWith("../") || isAbsolute(rel))
    throw new TarError(
      "'" + path + "' climbs out of the target, which extract refuses",
      path,
    );
  return to;
}

// Refuses a landing reached through a symlink, which an earlier entry may have made to point
// anywhere: every directory between root and the landing, and the landing itself, must be real.
function throughLinks(
  root: string,
  to: string,
  path: string,
): void throws IoError | TarError {
  let at = to;
  while (at !== root && at.length > root.length) {
    const st = lstatSync(at, { throwIfNoEntry: false });
    if (st !== undefined && st.isSymbolicLink())
      throw new TarError(
        "'" +
          path +
          "' would be written through the symlink '" +
          relative(root, at) +
          "', which extract refuses",
        path,
      );
    at = dirname(at);
  }
}

// Validates a symlink target's lexical constraints before creating it on disk.
function checkLinkEntry(
  root: string,
  to: string,
  path: string,
  target: string,
): void throws TarError {
  if (to === root)
    throw new TarError(
      "'" + path + "' cannot replace the target directory with a symlink",
      path,
    );
  if (isAbsolute(target))
    throw new TarError(
      "'" +
        path +
        "' is a symlink to the absolute path '" +
        target +
        "', which extract refuses",
      path,
    );
  if (target.length > 4096)
    throw new TarError(
      "'" +
        path +
        "' has a symlink target that is too long, which extract refuses",
      path,
    );
  landing(root, join(dirname(relative(root, to)), target));
}

// Walks a symlink's target component by component from its parent directory under root,
// expanding any existing symlinks along the way so symlink chains and loops cannot escape root.
// Returns the remaining path-step budget for this extract().
function checkLinkTarget(
  root: string,
  to: string,
  path: string,
  target: string,
  budget: i64,
): i64 throws IoError | TarError {
  checkLinkEntry(root, to, path, target);
  let cur = dirname(to);
  let stack: string[] = [];
  const initial = target.split("/");
  for (let i = (initial.length as i64) - 1; i >= 0; i--)
    stack.push(initial[i as usize]!);
  let hops: i64 = 0;
  let left = budget;
  while (stack.length > 0) {
    left--;
    if (left < 0)
      throw new TarError(
        "'" + path + "' follows too many symlinks, which extract refuses",
        path,
      );
    const seg = stack.pop()!;
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      if (cur === root)
        throw new TarError(
          "'" +
            path +
            "' follows symlinks out of the target, which extract refuses",
          path,
        );
      cur = dirname(cur);
      continue;
    }
    const next = join(cur, seg);
    const st = lstatSync(next, { throwIfNoEntry: false });
    if (st !== undefined && st.isSymbolicLink()) {
      hops++;
      if (hops > 40)
        throw new TarError(
          "'" + path + "' follows too many symlinks, which extract refuses",
          path,
        );
      const linkTarget = readlinkSync(next);
      if (isAbsolute(linkTarget))
        throw new TarError(
          "'" +
            path +
            "' follows a symlink to the absolute path '" +
            linkTarget +
            "', which extract refuses",
          path,
        );
      const parts = linkTarget.split("/");
      for (let i = (parts.length as i64) - 1; i >= 0; i--)
        stack.push(parts[i as usize]!);
    } else {
      cur = next;
    }
  }
  return left;
}

// The limits, plus strip, the leading path parts dropped from every entry before it is checked
// and written, and filter, given each entry's path as archived and its header, which writes only
// the entries it returns true for.
export type TarExtractOptions = {
  maxEntries?: i64;
  maxBytes?: i64;
  maxRatio?: i64;
  strip?: i64;
  filter?: (path: string, header: TarHeader) => boolean;
};

// path without its first strip parts, as node-tar's strip gives it, or "" when nothing is left.
function stripped(path: string, strip: i64): string {
  if (strip <= 0) return path;
  const parts = path.split("/");
  if ((parts.length as i64) <= strip) return "";
  return parts.slice(strip, parts.length as i64).join("/");
}

// Writes the archive's entries under dir, made if it isn't there, and gives the paths written.
// Nothing lands outside dir: absolute paths, climbing paths, links pointing out and paths
// through symlinks are refused with TarError, as are devices and FIFOs.
export async function extract(
  source: TarSource,
  dir: string,
  options: TarExtractOptions = {},
): Promise<string[]> throws IoError | TarError {
  const root = resolve(dir);
  const rootInit = root.clone();
  await spawnBlocking(() => mkdirSync(rootInit, { recursive: true }));
  let written: string[] = [];
  let links: { to: string; path: string; target: string }[] = [];
  let dirModes: { to: string; mode: i64 }[] = [];
  const strip = options.strip ?? 0;
  let all = entries(source, {
    maxEntries: options.maxEntries ?? MAX_ENTRIES,
    maxBytes: options.maxBytes ?? MAX_BYTES,
    maxRatio: options.maxRatio ?? MAX_RATIO,
  });
  const filter = options.filter;
  try {
    for await (const e of all) {
      if (
        filter !== null &&
        !filter(e.path, {
          path: e.path,
          type: e.type,
          size: e.size,
          mode: e.mode,
          mtime: e.mtime,
          target: e.target,
        })
      )
        continue;
      const path = stripped(e.path, strip);
      // A hard link's target is a path in the archive too, so it loses the same parts.
      const linked = e.type === "link" ? stripped(e.target, strip) : "";
      if (path === "" || (e.type === "link" && linked === "")) continue;
      const to = landing(root, path);
      const r0 = root.clone();
      const t0 = to.clone();
      const p0 = path.clone();
      if (e.type === "directory") {
        await spawnBlocking(() => {
          throughLinks(r0, t0, p0);
          mkdirSync(t0, { recursive: true });
        });
        // An entry naming the target itself, as '.' does, leaves the target's mode as it was.
        if (e.mode !== 0 && to !== root)
          dirModes.push({ to: to.clone(), mode: e.mode & 0o777 });
        written.push(to);
        continue;
      }
      if (e.type === "symlink") {
        const target = e.target.clone();
        await spawnBlocking(() => {
          throughLinks(r0, t0, p0);
          mkdirSync(dirname(t0), { recursive: true });
          checkLinkEntry(r0, t0, p0, target);
          symlinkSync(target, t0);
        });
        links.push({ to: to.clone(), path, target: e.target });
      } else if (e.type === "link") {
        const from = landing(root, linked);
        await spawnBlocking(() => {
          throughLinks(r0, t0, p0);
          mkdirSync(dirname(t0), { recursive: true });
          throughLinks(r0, from, p0);
          linkSync(from, t0);
        });
      } else {
        const data = e.data;
        const mode = e.mode !== 0 ? e.mode & 0o777 : 0o644;
        const mtime = e.mtime as f64;
        await spawnBlocking(() => {
          throughLinks(r0, t0, p0);
          mkdirSync(dirname(t0), { recursive: true });
          writeFileSync(t0, data);
          chmodSync(t0, mode);
          utimesSync(t0, mtime, mtime);
        });
      }
      written.push(to);
    }
    // Validate every created symlink once all entries exist so forward and reverse chains
    // (including under case- or normalization-insensitive filesystems) cannot escape root.
    if (links.length > 0) {
      const checkLinks = links.clone();
      const rootCheck = root.clone();
      await spawnBlocking(() => {
        let budget: i64 = 200000;
        for (const l of checkLinks)
          budget = checkLinkTarget(rootCheck, l.to, l.path, l.target, budget);
      });
    }
  } catch (err) {
    if (links.length > 0) {
      const cleanup = links.clone();
      await spawnBlocking(() => {
        for (const l of cleanup) {
          try {
            rmSync(l.to, { force: true });
          } catch (_e) {}
        }
      });
    }
    throw err;
  }
  // Apply directory modes deepest-first after validation succeeds so read-only directories
  // cannot block child writes or symlink cleanup on failure.
  if (dirModes.length > 0) {
    dirModes.sort((a, b) => (b.to.length as i64) - (a.to.length as i64));
    await spawnBlocking(() => {
      for (const d of dirModes) chmodSync(d.to, d.mode);
    });
  }
  return written;
}

// What pack reads paths relative to, whether the archive is gzipped, and filter, given each path
// pack and packEntries would add, which adds only those it returns true for, and nothing under a
// directory it returns false for.
export type TarPackOptions = {
  cwd?: string;
  gzip?: boolean;
  filter?: (path: string) => boolean;
};
// A file made in memory for packEntries, or a directory when its path ends in '/'.
export type TarPackEntry = {
  path: string;
  data: u8[];
  mode?: i64;
  mtime?: i64;
};

// A field of a header written as ASCII, cut to its length.
function put(block: Mut<u8[]>, at: i64, length: i64, value: string) {
  const bytes = new TextEncoder().encode(value);
  // Cut where a character starts, so none is left half written.
  let n = length < (bytes.length as i64) ? length : (bytes.length as i64);
  while (
    n > 0 &&
    n < (bytes.length as i64) &&
    ((bytes[n as usize]! as i64) & 0xc0) === 0x80
  )
    n--;
  for (let i = 0; i < n; i++) block[(at + i) as usize] = bytes[i as usize]!;
}

function octalDigits(n: i64): string {
  if (n === 0) return "0";
  let digits = "";
  let left = n;
  while (left > 0) {
    digits = String(left % 8) + digits;
    left = left / 8;
  }
  return digits;
}

// A numeric field as zero-padded octal digits and a NUL.
function octal(block: Mut<u8[]>, at: i64, length: i64, n: i64) {
  let digits = octalDigits(n);
  while ((digits.length as i64) < length - 1) digits = "0" + digits;
  put(block, at, length - 1, digits);
}

// A PAX record, "length key=value\n", whose length counts its own digits.
function paxRecord(key: string, value: string): string {
  // The record past its length's digits: a space, key=value, and a newline.
  const rest = (new TextEncoder().encode(key + "=" + value).length as i64) + 2;
  let length = rest + (String(rest).length as i64);
  if ((String(length).length as i64) !== (String(rest).length as i64))
    length = rest + (String(length).length as i64);
  return String(length) + " " + key + "=" + value + "\n";
}

// A header block for one entry, with a PAX header before it when its path, target or size don't
// fit ustar's fields.
function headerBlocks(
  path: string,
  flag: i64,
  size: i64,
  mode: i64,
  mtime: i64,
  target: string,
): u8[] {
  let out: u8[] = [];
  const encoded = new TextEncoder().encode(path);
  const pathBytes = encoded.length as i64;
  const targetBytes = new TextEncoder().encode(target).length as i64;
  let name = path;
  let prefix = "";
  if (pathBytes > 100) {
    // ustar splits a long path at a slash into a prefix of up to 155 bytes and a name of 100,
    // counted in UTF-8 bytes; a '/' byte is never part of a multibyte character.
    let slash = -1;
    for (let i = 0; i < pathBytes && i <= 155; i++)
      if (encoded[i as usize]! === 0x2f) slash = i;
    if (slash > 0 && pathBytes - slash - 1 <= 100) {
      prefix = new TextDecoder().decode(encoded.slice(0, slash));
      name = new TextDecoder().decode(encoded.slice(slash + 1, pathBytes));
    }
  }
  const big = size > 8589934591;
  const pax = (prefix === "" && pathBytes > 100) || targetBytes > 100 || big;
  if (pax) {
    let records = "";
    if (prefix === "" && pathBytes > 100) records += paxRecord("path", path);
    if (targetBytes > 100) records += paxRecord("linkpath", target);
    if (big) records += paxRecord("size", String(size));
    const data = new TextEncoder().encode(records);
    for (const b of ustarBlock(
      "PaxHeader",
      "",
      120,
      data.length as i64,
      0o644,
      mtime,
      "",
    ))
      out.push(b);
    for (const b of data) out.push(b);
    for (let i = data.length as i64; i % 512 !== 0; i++) out.push(0);
  }
  for (const b of ustarBlock(
    name,
    prefix,
    flag,
    big ? 0 : size,
    mode,
    mtime,
    target,
  ))
    out.push(b);
  return out;
}

function ustarBlock(
  name: string,
  prefix: string,
  flag: i64,
  size: i64,
  mode: i64,
  mtime: i64,
  target: string,
): u8[] {
  let block: u8[] = new Array<u8>(512).fill(0);
  put(block, 0, 100, name);
  octal(block, 100, 8, mode);
  octal(block, 108, 8, 0);
  octal(block, 116, 8, 0);
  octal(block, 124, 12, size);
  octal(block, 136, 12, mtime);
  put(block, 148, 8, "        ");
  block[156] = flag as u8;
  put(block, 157, 100, target);
  put(block, 257, 6, "ustar");
  put(block, 263, 2, "00");
  put(block, 345, 155, prefix);
  let sum = 0;
  for (const b of block) sum += b as i64;
  let digits = octalDigits(sum);
  while ((digits.length as i64) < 6) digits = "0" + digits;
  put(block, 148, 6, digits);
  block[154] = 0;
  block[155] = 32;
  return block;
}

// path and, for a directory, everything under it in sorted order, added to out.
function walked(
  cwd: string,
  path: string,
  out: Mut<string[]>,
): void throws IoError {
  out.push(path);
  const st = lstatSync(join(cwd, path));
  if (!st.isDirectory()) return;
  let names = readdirSync(join(cwd, path));
  names.sort();
  for (const n of names) walked(cwd, join(path, n), out);
}

// An archive of the paths, each relative to cwd, and everything under each directory, as its
// chunks; gzipped with gzip.
export async function* pack(
  paths: string[],
  options: TarPackOptions = {},
): AsyncGenerator<u8[]> throws IoError | ZlibError {
  const cwd = options.cwd ?? ".";
  const gzip = options.gzip === true;
  const filter = options.filter;
  // ponytail: zlib in std deflates whole buffers, so a gzipped archive is gathered first.
  let gathered: u8[] = [];
  for (const given of paths) {
    const cwdWalk = cwd.clone();
    const givenWalk = given.clone();
    const found = await spawnBlocking((): string[] => {
      let out: string[] = [];
      walked(cwdWalk, givenWalk, out);
      return out;
    });
    let dropped: string[] = [];
    for (const path of found) {
      if (dropped.some((d) => path.startsWith(d + "/"))) continue;
      if (filter !== null && !filter(path)) {
        dropped.push(path);
        continue;
      }
      const full = join(cwd, path);
      const entryPath = path.clone();
      const out = await spawnBlocking((): u8[] | null => {
        const st = lstatSync(full);
        const mtime = Math.floor(st.mtimeMs / 1000.0) as i64;
        const mode = st.mode & 0o7777;
        if (st.isSymbolicLink())
          return headerBlocks(
            entryPath,
            50,
            0,
            mode,
            mtime,
            readlinkSync(full),
          );
        if (st.isDirectory())
          return headerBlocks(
            entryPath.endsWith("/") ? entryPath : entryPath + "/",
            53,
            0,
            mode,
            mtime,
            "",
          );
        if (st.isFile()) {
          const data = readFileSync(full);
          return fileBlocks(entryPath, data, mode, mtime);
        }
        return null;
      });
      if (out !== null) {
        if (gzip) for (const b of out) gathered.push(b);
        else yield out;
      }
    }
  }
  // Two zero blocks end an archive.
  const end = new Array<u8>(1024).fill(0);
  if (!gzip) {
    yield end;
    return;
  }
  for (const b of end) gathered.push(b);
  yield await spawnBlocking(() => gzipSync(gathered));
}

// A file's header, its data and the zeros padding it to a block.
function fileBlocks(
  path: string,
  data: Ref<u8[]>,
  mode: i64,
  mtime: i64,
): u8[] {
  let out = headerBlocks(path, 48, data.length as i64, mode, mtime, "");
  for (const b of data) out.push(b);
  for (let i = data.length as i64; i % 512 !== 0; i++) out.push(0);
  return out;
}

// An archive of entries made in memory, in their order, as its bytes: each a file, or a directory
// when its path ends in '/', with mode 0o644 or 0o755 for a directory and time 0 unless given, so
// the same entries make the same archive. cwd isn't read.
export function packEntries(
  items: TarPackEntry[],
  options: TarPackOptions = {},
): u8[] throws ZlibError {
  const gzip = options.gzip === true;
  const filter = options.filter;
  let out: u8[] = [];
  let dropped: string[] = [];
  for (const e of items) {
    const directory = e.path.endsWith("/");
    if (dropped.some((d) => e.path.startsWith(d))) continue;
    if (filter !== null && !filter(e.path)) {
      if (directory) dropped.push(e.path);
      continue;
    }
    const mode = (e.mode ?? (directory ? 0o755 : 0o644)) & 0o7777;
    const mtime = e.mtime ?? 0;
    const blocks = directory
      ? headerBlocks(e.path, 53, 0, mode, mtime, "")
      : fileBlocks(e.path, e.data, mode, mtime);
    for (const b of blocks) out.push(b);
  }
  // Two zero blocks end an archive.
  for (let i = 0; i < 1024; i++) out.push(0);
  return gzip ? gzipSync(out) : out;
}

// The archive pack makes, written to file.
export async function create(
  file: string,
  paths: string[],
  options: TarPackOptions = {},
): Promise<void> throws IoError | ZlibError {
  let out = await open(file, "w");
  let chunks = pack(paths, options);
  for await (const chunk of chunks) {
    const _n = await out.write(chunk);
  }
  await out.close();
}
