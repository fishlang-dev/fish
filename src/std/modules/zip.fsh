import {
  closeSync,
  lstatSync,
  openSync,
  readSync,
  statSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  rmSync,
  symlinkSync,
  utimesSync,
  chmodSync,
  writeFileSync,
} from "std:fs";
import { dirname, isAbsolute, join, relative, resolve } from "std:path";
import { deflateRawSync, inflateRawSync, ZlibError } from "zlib";
import { open } from "fs/promises";

// What reading, extracting or writing an archive refuses, naming the entry where it can.
export class ZipError extends Error {
  path: string;
  constructor(message: string, path: string = "") {
    super(message);
    this.path = path;
  }
}

export type ZipEntryType = "file" | "directory" | "symlink";
// As std:tar's: an entry's path, what it is, its unpacked size, its mode's permission bits, its
// time in seconds since the epoch, and a symlink's target.
export type ZipHeader = {
  path: string;
  type: ZipEntryType;
  size: i64;
  mode: i64;
  mtime: i64;
  target: string;
};
export type ZipEntry = {
  path: string;
  type: ZipEntryType;
  size: i64;
  mode: i64;
  mtime: i64;
  target: string;
  data: u8[];
};
export type ZipSource = string | u8[] | ReadableStream<u8[]>;
export type ZipLimits = { maxEntries?: i64; maxBytes?: i64; maxRatio?: i64 };
// As std:tar's, with level the deflate level, 0 to 9.
export type ZipPackOptions = {
  cwd?: string;
  level?: i64;
  filter?: (path: string) => boolean;
};
export type ZipPackEntry = {
  path: string;
  data: u8[];
  mode?: i64;
  mtime?: i64;
};

const MAX_ENTRIES = 10000;
const MAX_BYTES = 1073741824;
const MAX_RATIO = 100;
const ALL32 = 4294967295;
const MAX_I64 = 9223372036854775807;

// A little-endian number, or -1 for one past i64, which every caller refuses.
function le(b: Ref<u8[]>, at: i64, size: i64): i64 {
  let n = 0;
  for (let i = size - 1; i >= 0; i--) {
    if (n > MAX_I64 / 256) return -1;
    n = n * 256 + (b[(at + i) as usize]! as i64);
  }
  return n;
}

function put(out: Mut<u8[]>, n: i64, size: i64) {
  let left = n;
  for (let i = 0; i < size; i++) {
    out.push((left % 256) as u8);
    left = left / 256;
  }
}

// CRC-32 as zip and gzip compute it, over the reflected polynomial 0xEDB88320.
export function crc32(data: Ref<u8[]>): i64 {
  let table: i64[] = [];
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++)
      c = (c & 1) !== 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    table.push(c);
  }
  let crc = ALL32;
  for (const b of data)
    crc = table[((crc ^ (b as i64)) & 255) as usize]! ^ (crc >> 8);
  return crc ^ ALL32;
}

// A source's bytes, whole, refused past maxBytes.
async function whole(
  source: ZipSource,
  maxBytes: i64,
): Promise<u8[]> throws IoError | ZipError {
  if (typeof source === "string") {
    const path = source.clone();
    return await spawnBlocking((): u8[] => {
      const st = statSync(path);
      if (st.size > maxBytes)
        throw new ZipError(
          "this zip archive is larger than " +
            String(maxBytes) +
            " bytes; raise maxBytes if it is trusted",
        );
      return readFileSync(path);
    });
  }
  if (Array.isArray(source)) return source;
  let out: u8[] = [];
  const origin = source.__origin();
  for await (const chunk of source.__values()) {
    for (const b of chunk) out.push(b);
    if ((out.length as i64) > maxBytes)
      throw new ZipError(
        "this zip archive is larger than " +
          String(maxBytes) +
          " bytes; raise maxBytes if it is trusted",
      );
  }
  const broken = __streamBroken(origin);
  if (broken !== null)
    throw new IoError("the archive's stream failed: " + broken);
  return out;
}

// Days since 1970-01-01 for a civil date, and back, as Howard Hinnant's algorithms give them.
function daysFrom(y: i64, m: i64, d: i64): i64 {
  const year = m <= 2 ? y - 1 : y;
  const era = (year >= 0 ? year : year - 399) / 400;
  const yoe = year - era * 400;
  const doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1;
  const doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  return era * 146097 + doe - 719468;
}

function civil(days: i64): [i64, i64, i64] {
  const z = days + 719468;
  const era = (z >= 0 ? z : z - 146096) / 146097;
  const doe = z - era * 146097;
  const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  const mp = (5 * doy + 2) / 153;
  const d = doy - (153 * mp + 2) / 5 + 1;
  const m = mp < 10 ? mp + 3 : mp - 9;
  return [m <= 2 ? yoe + era * 400 + 1 : yoe + era * 400, m, d];
}

// A DOS date and time, read as UTC, in seconds since the epoch.
function dosTime(date: i64, time: i64): i64 {
  const days = daysFrom((date >> 9) + 1980, (date >> 5) & 15, date & 31);
  return (
    days * 86400 +
    (time >> 11) * 3600 +
    ((time >> 5) & 63) * 60 +
    (time & 31) * 2
  );
}

// An archive read a range at a time, from its bytes or, for list and readEntry given a path, from
// its file, so they read the central directory and what they unpack rather than every byte.
class __ZipReader {
  fd: i64;
  bytes: u8[];
  size: i64;
  constructor(fd: i64, bytes: u8[], size: i64) {
    this.fd = fd;
    this.bytes = bytes;
    this.size = size;
  }
  // Up to n bytes from at, fewer only past the end.
  read(at: i64, n: i64): u8[] throws IoError {
    if (this.fd < 0) return this.bytes.slice(at, at + n);
    let out: u8[] = new Array<u8>(n).fill(0);
    let got = 0;
    while (got < n) {
      const k = readSync(this.fd, out, got, n - got, at + got);
      if (k === 0) break;
      got += k;
    }
    return out.slice(0, got);
  }
  close(): void throws IoError {
    if (this.fd >= 0) closeSync(this.fd);
  }
}

// A reader of the source: its file left open for a path, its bytes otherwise.
async function opened(
  source: ZipSource,
  maxBytes: i64,
): Promise<__ZipReader> throws IoError | ZipError {
  const none: u8[] = [];
  if (typeof source === "string") {
    const path = source.clone();
    return await spawnBlocking((): __ZipReader => {
      const size = statSync(path).size;
      const empty: u8[] = [];
      return new __ZipReader(openSync(path, "r"), empty, size);
    });
  }
  const bytes = await whole(source, maxBytes);
  const size = bytes.length as i64;
  return new __ZipReader(-1, bytes, size);
}

// An entry as the central directory gives it, its data not yet read.
type __zipItem = {
  path: string;
  type: ZipEntryType;
  method: i64;
  crc: i64;
  packed: i64;
  unpacked: i64;
  mode: i64;
  mtime: i64;
  local: i64;
};

// The entries the central directory lists, each refused as entries() would refuse it short of
// reading its data. With all, the limits on what every entry unpacks to in total apply too.
function directory(
  r: Ref<__ZipReader>,
  maxEntries: i64,
  maxBytes: i64,
  maxRatio: i64,
  all: boolean,
): __zipItem[] throws IoError | ZipError {
  const size = r.size;
  // The end of central directory record is the last 22 bytes, before a comment of up to 65535,
  // and a ZIP64 locator may sit in the 20 bytes before it.
  const tailAt = size > 22 + 65535 + 20 ? size - 22 - 65535 - 20 : 0;
  const tail = r.read(tailAt, size - tailAt);
  const tailSize = tail.length as i64;
  let end = -1;
  for (let at = tailSize - 22; at >= 0 && at >= tailSize - 22 - 65535; at--) {
    if (le(tail, at, 4) === 0x06054b50) {
      end = at;
      break;
    }
  }
  if (end < 0)
    throw new ZipError(
      "this isn't a zip archive: it has no end of central directory record",
    );
  let count = le(tail, end + 10, 2);
  let cdSize = le(tail, end + 12, 4);
  let cdAt = le(tail, end + 16, 4);
  // ZIP64 keeps the counts and offsets that overflow in a record its locator points at.
  if (end >= 20 && le(tail, end - 20, 4) === 0x07064b50) {
    const at = le(tail, end - 12, 8);
    const none: u8[] = [];
    const record = at < 0 || at > size - 56 ? none : r.read(at, 56);
    if ((record.length as i64) < 56 || le(record, 0, 4) !== 0x06064b50)
      throw new ZipError(
        "this zip archive's ZIP64 end record is missing or corrupt",
      );
    count = le(record, 32, 8);
    cdSize = le(record, 40, 8);
    cdAt = le(record, 48, 8);
  }
  if (count > maxEntries)
    throw new ZipError(
      "this zip archive holds more than " +
        String(maxEntries) +
        " entries; raise maxEntries if it is trusted",
    );
  if (count < 0 || cdAt < 0 || cdSize < 0 || cdAt > size - cdSize)
    throw new ZipError(
      "this zip archive's central directory runs past its end",
    );
  // What the whole archive may unpack to, so entries sharing one body can't multiply it.
  const expands =
    maxRatio <= 0 ? 0 : maxRatio > MAX_I64 / size ? MAX_I64 : size * maxRatio;
  const z = r.read(cdAt, cdSize);
  let at = 0;
  let total = 0;
  let out: __zipItem[] = [];
  for (let n = 0; n < count; n++) {
    if (at + 46 > cdSize || le(z, at, 4) !== 0x02014b50)
      throw new ZipError("this zip archive's central directory is corrupt");
    const madeBy = le(z, at + 4, 2);
    const flags = le(z, at + 8, 2);
    const method = le(z, at + 10, 2);
    const time = le(z, at + 12, 2);
    const date = le(z, at + 14, 2);
    const crc = le(z, at + 16, 4);
    let packed = le(z, at + 20, 4);
    let unpacked = le(z, at + 24, 4);
    const nameLength = le(z, at + 28, 2);
    const extraLength = le(z, at + 30, 2);
    const commentLength = le(z, at + 32, 2);
    const external = le(z, at + 38, 4);
    let local = le(z, at + 42, 4);
    const path = new TextDecoder().decode(
      z.slice(at + 46, at + 46 + nameLength),
    );
    let mtime = dosTime(date, time);
    // Extra fields: ZIP64's sizes and offset where the 32-bit fields are all ones, and the
    // extended timestamp's modification time.
    let e = at + 46 + nameLength;
    const extraEnd = e + extraLength;
    if (extraEnd > cdSize)
      throw new ZipError("this zip archive's central directory is corrupt");
    while (e + 4 <= extraEnd) {
      const id = le(z, e, 2);
      const length = le(z, e + 2, 2);
      const fieldEnd = e + 4 + length;
      if (fieldEnd > extraEnd)
        throw new ZipError("this zip archive's central directory is corrupt");
      let v = e + 4;
      if (id === 1) {
        if (unpacked === ALL32 && v + 8 <= fieldEnd) {
          unpacked = le(z, v, 8);
          v += 8;
        }
        if (packed === ALL32 && v + 8 <= fieldEnd) {
          packed = le(z, v, 8);
          v += 8;
        }
        if (local === ALL32 && v + 8 <= fieldEnd) local = le(z, v, 8);
      } else if (id === 0x5455 && length >= 5 && (le(z, v, 1) & 1) !== 0)
        mtime = le(z, v + 1, 4);
      e = fieldEnd;
    }
    if (packed < 0 || unpacked < 0 || local < 0)
      throw new ZipError("this zip archive's central directory is corrupt");
    at = extraEnd + commentLength;
    if ((flags & 1) !== 0)
      throw new ZipError("'" + path + "' is encrypted, which isn't read", path);
    if (method !== 0 && method !== 8)
      throw new ZipError(
        "'" +
          path +
          "' uses compression method " +
          String(method) +
          "; only stored and deflate are read",
        path,
      );
    if (method === 0 && packed !== unpacked)
      throw new ZipError(
        "'" +
          path +
          "' unpacks to " +
          String(packed) +
          " bytes where its header says " +
          String(unpacked),
        path,
      );
    if (unpacked > maxBytes - (all ? total : 0))
      throw new ZipError(
        "this zip archive unpacks to more than " +
          String(maxBytes) +
          " bytes; raise maxBytes if it is trusted",
        path,
      );
    // unpacked > packed * maxRatio, without the product; a ratio below 1 refuses anything unpacked.
    if (
      packed > 0 &&
      unpacked > 0 &&
      (maxRatio <= 0 || (unpacked - 1) / maxRatio >= packed)
    )
      throw new ZipError(
        "'" +
          path +
          "' unpacks more than " +
          String(maxRatio) +
          " bytes per byte packed; raise maxRatio if it is trusted",
        path,
      );
    if (all && unpacked > expands - total)
      throw new ZipError(
        "this zip archive unpacks more than " +
          String(maxRatio) +
          " bytes per byte of the archive; raise maxRatio if it is trusted",
        path,
      );
    total += unpacked;
    // A Unix maker keeps the mode in the external attributes' top half.
    const mode = madeBy >> 8 === 3 ? external >> 16 : 0;
    const kind = mode & 0o170000;
    const type: ZipEntryType =
      path.endsWith("/") || kind === 0o040000
        ? "directory"
        : kind === 0o120000
          ? "symlink"
          : "file";
    if (
      kind !== 0 &&
      kind !== 0o100000 &&
      kind !== 0o040000 &&
      kind !== 0o120000
    )
      throw new ZipError(
        "'" +
          path +
          "' is a device, FIFO or another special entry, which isn't read",
        path,
      );
    out.push({
      path,
      type,
      method,
      crc,
      packed,
      unpacked,
      mode: mode & 0o7777,
      mtime,
      local,
    });
  }
  return out;
}

// An entry's data, read from past its local header, unpacked and checked against its size and
// CRC-32.
function unpack(
  r: Ref<__ZipReader>,
  item: Ref<__zipItem>,
): u8[] throws IoError | ZipError {
  const size = r.size;
  const path = item.path;
  const none: u8[] = [];
  const head = item.local > size - 30 ? none : r.read(item.local, 30);
  if ((head.length as i64) < 30 || le(head, 0, 4) !== 0x04034b50)
    throw new ZipError(
      "'" + path + "' has no local header where the central directory says",
      path,
    );
  const dataAt = item.local + 30 + le(head, 26, 2) + le(head, 28, 2);
  if (item.packed > size - dataAt)
    throw new ZipError("'" + path + "' runs past the archive's end", path);
  const raw = r.read(dataAt, item.packed);
  let data: u8[] = [];
  if (item.method === 0) data = raw;
  else {
    const unpacked = item.unpacked;
    try {
      data = inflateRawSync(raw, {
        maxOutputLength:
          unpacked > 9007199254740991
            ? 9007199254740991
            : unpacked > 0
              ? unpacked
              : 1,
      });
    } catch (err) {
      throw new ZipError(
        "'" +
          path +
          "' doesn't inflate to the size its header gives: " +
          err.message,
        path,
      );
    }
  }
  if ((data.length as i64) !== item.unpacked)
    throw new ZipError(
      "'" +
        path +
        "' unpacks to " +
        String(data.length) +
        " bytes where its header says " +
        String(item.unpacked),
      path,
    );
  if (crc32(data) !== item.crc)
    throw new ZipError(
      "'" + path + "' fails its CRC-32 check; the archive is corrupt",
      path,
    );
  return data;
}

// The archive's entries from its central directory, each read and checked whole. Throws
// ZipError on a corrupt archive, an entry it can't read, or past a limit.
export async function* entries(
  source: ZipSource,
  limits: ZipLimits = {},
): AsyncGenerator<ZipEntry> throws IoError | ZipError {
  const maxBytes = limits.maxBytes ?? MAX_BYTES;
  const bytes = await whole(source, maxBytes);
  const size = bytes.length as i64;
  const r = new __ZipReader(-1, bytes, size);
  const items = directory(
    r,
    limits.maxEntries ?? MAX_ENTRIES,
    maxBytes,
    limits.maxRatio ?? MAX_RATIO,
    true,
  );
  for (const item of items) {
    const data = await unpackAsync(r, item);
    const target =
      item.type === "symlink" ? new TextDecoder().decode(data) : "";
    const none: u8[] = [];
    yield {
      path: item.path,
      type: item.type,
      size: item.type === "file" ? item.unpacked : 0,
      mode: item.mode,
      mtime: item.mtime,
      target,
      data: item.type === "file" ? data : none,
    };
  }
}

async function unpackAsync(
  r: Ref<__ZipReader>,
  item: Ref<__zipItem>,
): Promise<u8[]> throws IoError | ZipError {
  const path = item.path;
  const size = r.size;
  const none: u8[] = [];
  const head = item.local > size - 30 ? none : r.read(item.local, 30);
  if ((head.length as i64) < 30 || le(head, 0, 4) !== 0x04034b50)
    throw new ZipError(
      "'" + path + "' has no local header where the central directory says",
      path,
    );
  const dataAt = item.local + 30 + le(head, 26, 2) + le(head, 28, 2);
  if (item.packed > size - dataAt)
    throw new ZipError("'" + path + "' runs past the archive's end", path);
  const raw = r.read(dataAt, item.packed);
  let data: u8[] = [];
  if (item.method === 0) data = raw;
  else {
    const unpacked = item.unpacked;
    const cap =
      unpacked > 9007199254740991
        ? 9007199254740991
        : unpacked > 0
          ? unpacked
          : 1;
    try {
      data = await spawnBlocking(() =>
        inflateRawSync(raw, { maxOutputLength: cap }),
      );
    } catch (err) {
      throw new ZipError(
        "'" +
          path +
          "' doesn't inflate to the size its header gives: " +
          err.message,
        path,
      );
    }
  }
  if ((data.length as i64) !== item.unpacked)
    throw new ZipError(
      "'" +
        path +
        "' unpacked to " +
        String(data.length) +
        " bytes, not the " +
        String(item.unpacked) +
        " its header gives",
      path,
    );
  if (crc32(data) !== item.crc)
    throw new ZipError(
      "'" + path + "' fails its CRC-32 check; the archive is corrupt",
      path,
    );
  return data;
}

// The headers of the archive's entries, from its central directory: only a symlink's data, its
// target, is unpacked, and given a path only the directory is read from the file.
export async function list(
  source: ZipSource,
  limits: ZipLimits = {},
): Promise<ZipHeader[]> throws IoError | ZipError {
  const maxEntries = limits.maxEntries ?? MAX_ENTRIES;
  const maxBytes = limits.maxBytes ?? MAX_BYTES;
  const maxRatio = limits.maxRatio ?? MAX_RATIO;
  let r = await opened(source, maxBytes);
  return await spawnBlocking((): ZipHeader[] => {
    let out: ZipHeader[] = [];
    try {
      const items = directory(r, maxEntries, maxBytes, maxRatio, true);
      for (const item of items) {
        const target =
          item.type === "symlink"
            ? new TextDecoder().decode(unpack(r, item))
            : "";
        out.push({
          path: item.path,
          type: item.type,
          size: item.type === "file" ? item.unpacked : 0,
          mode: item.mode,
          mtime: item.mtime,
          target,
        });
      }
    } catch (e) {
      r.close();
      throw e;
    }
    r.close();
    return out;
  });
}

// The data of the entry at path, as entries() gives it, found in the central directory and
// unpacked alone, or undefined when the archive has no entry there. maxBytes bounds that entry.
export async function readEntry(
  source: ZipSource,
  path: string,
  limits: ZipLimits = {},
): Promise<u8[] | undefined> throws IoError | ZipError {
  const maxEntries = limits.maxEntries ?? MAX_ENTRIES;
  const maxBytes = limits.maxBytes ?? MAX_BYTES;
  const maxRatio = limits.maxRatio ?? MAX_RATIO;
  let r = await opened(source, maxBytes);
  return await spawnBlocking((): u8[] | undefined => {
    let found: u8[] | undefined = undefined;
    try {
      const items = directory(r, maxEntries, maxBytes, maxRatio, false);
      for (const item of items) {
        if (item.path !== path) continue;
        const none: u8[] = [];
        found = item.type === "file" ? unpack(r, item) : none;
        break;
      }
    } catch (e) {
      r.close();
      throw e;
    }
    r.close();
    return found;
  });
}

function landing(root: string, path: string): string throws ZipError {
  if (isAbsolute(path))
    throw new ZipError(
      "'" +
        path +
        "' is an absolute path, which extract refuses; an entry lands inside the target",
      path,
    );
  const to = resolve(root, path);
  const rel = relative(root, to);
  if (rel === ".." || rel.startsWith("../") || isAbsolute(rel))
    throw new ZipError(
      "'" + path + "' climbs out of the target, which extract refuses",
      path,
    );
  return to;
}

function throughLinks(
  root: string,
  to: string,
  path: string,
): void throws IoError | ZipError {
  let at = to;
  while (at !== root && at.length > root.length) {
    const st = lstatSync(at, { throwIfNoEntry: false });
    if (st !== undefined && st.isSymbolicLink())
      throw new ZipError(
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

function checkLinkEntry(
  root: string,
  to: string,
  path: string,
  target: string,
): void throws ZipError {
  if (to === root)
    throw new ZipError(
      "'" + path + "' cannot replace the target directory with a symlink",
      path,
    );
  if (isAbsolute(target))
    throw new ZipError(
      "'" +
        path +
        "' is a symlink to the absolute path '" +
        target +
        "', which extract refuses",
      path,
    );
  if (target.length > 4096)
    throw new ZipError(
      "'" +
        path +
        "' has a symlink target that is too long, which extract refuses",
      path,
    );
  landing(root, join(dirname(relative(root, to)), target));
}

function checkLinkTarget(
  root: string,
  to: string,
  path: string,
  target: string,
  budget: i64,
): i64 throws IoError | ZipError {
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
      throw new ZipError(
        "'" + path + "' follows too many symlinks, which extract refuses",
        path,
      );
    const seg = stack.pop()!;
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      if (cur === root)
        throw new ZipError(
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
        throw new ZipError(
          "'" + path + "' follows too many symlinks, which extract refuses",
          path,
        );
      const linkTarget = readlinkSync(next);
      if (isAbsolute(linkTarget))
        throw new ZipError(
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

// As std:tar's: the limits, plus strip, the leading path parts dropped from every entry before it
// is checked and written, and filter, given each entry's path as archived and its header.
export type ZipExtractOptions = {
  maxEntries?: i64;
  maxBytes?: i64;
  maxRatio?: i64;
  strip?: i64;
  filter?: (path: string, header: ZipHeader) => boolean;
};

function stripped(path: string, strip: i64): string {
  if (strip <= 0) return path;
  const parts = path.split("/");
  if ((parts.length as i64) <= strip) return "";
  return parts.slice(strip, parts.length as i64).join("/");
}

// Writes the archive's entries under dir and gives the paths written, refusing as std:tar's
// extract does anything that would land outside dir.
export async function extract(
  source: ZipSource,
  dir: string,
  options: ZipExtractOptions = {},
): Promise<string[]> throws IoError | ZipError {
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
      if (path === "") continue;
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
      } else if (e.type === "symlink") {
        const target = e.target.clone();
        await spawnBlocking(() => {
          throughLinks(r0, t0, p0);
          mkdirSync(dirname(t0), { recursive: true });
          checkLinkEntry(r0, t0, p0, target);
          symlinkSync(target, t0);
        });
        links.push({ to: to.clone(), path, target: e.target });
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

// A time in seconds since the epoch as a DOS date and time, in UTC, clamped to DOS's 1980.
function dosParts(seconds: i64): [i64, i64] {
  const days = seconds / 86400;
  const left = seconds % 86400;
  const [y, m, d] = civil(days);
  if (y < 1980) return [(0 << 9) | (1 << 5) | 1, 0];
  return [
    ((y - 1980) << 9) | (m << 5) | d,
    ((left / 3600) << 11) | (((left % 3600) / 60) << 5) | ((left % 60) / 2),
  ];
}

type __zipRecord = {
  name: u8[];
  method: i64;
  crc: i64;
  packed: i64;
  unpacked: i64;
  date: i64;
  time: i64;
  mtime: i64;
  external: i64;
  offset: i64;
};

// One entry's local header and data, deflated at level when that is smaller, and its record for
// the central directory; kind is its file type bits, and offset where its header starts.
function entryBytes(
  path: string,
  raw: Ref<u8[]>,
  kind: i64,
  mode: i64,
  mtime: i64,
  level: i64,
  offset: i64,
): [u8[], __zipRecord] throws ZlibError {
  const name = new TextEncoder().encode(path);
  const crc = crc32(raw);
  const unpacked = raw.length as i64;
  let method = 0;
  let deflated: u8[] = [];
  if (kind === 0o100000 && unpacked > 0) {
    deflated = deflateRawSync(raw.clone(), { level });
    if ((deflated.length as i64) < unpacked) method = 8;
  }
  const packed = method === 8 ? (deflated.length as i64) : unpacked;
  const [date, time] = dosParts(mtime);
  const external =
    (kind | (mode & 0o7777)) * 65536 + (kind === 0o040000 ? 16 : 0);
  const big = unpacked >= ALL32 || packed >= ALL32;
  let out: u8[] = [];
  put(out, 0x04034b50, 4);
  put(out, big ? 45 : 20, 2);
  // Bit 11 marks names as UTF-8.
  put(out, 0x0800, 2);
  put(out, method, 2);
  put(out, time, 2);
  put(out, date, 2);
  put(out, crc, 4);
  put(out, big ? ALL32 : packed, 4);
  put(out, big ? ALL32 : unpacked, 4);
  put(out, name.length as i64, 2);
  put(out, big ? 29 : 9, 2);
  for (const b of name) out.push(b);
  if (big) {
    put(out, 1, 2);
    put(out, 16, 2);
    put(out, unpacked, 8);
    put(out, packed, 8);
  }
  // The extended timestamp: its modification time to the second.
  put(out, 0x5455, 2);
  put(out, 5, 2);
  out.push(1);
  put(out, mtime, 4);
  if (method === 8) for (const b of deflated) out.push(b);
  else for (const b of raw) out.push(b);
  return [
    out,
    {
      name,
      method,
      crc,
      packed,
      unpacked,
      date,
      time,
      mtime,
      external,
      offset,
    },
  ];
}

// The central directory of the records, and the end records after it, offset being where it starts.
function central(records: Ref<__zipRecord[]>, offset: i64): u8[] {
  let out: u8[] = [];
  for (const r of records) {
    const wide = r.unpacked >= ALL32 || r.packed >= ALL32 || r.offset >= ALL32;
    put(out, 0x02014b50, 4);
    // Made by Unix, so readers take the mode from the external attributes.
    put(out, 3 * 256 + (wide ? 45 : 20), 2);
    put(out, wide ? 45 : 20, 2);
    put(out, 0x0800, 2);
    put(out, r.method, 2);
    put(out, r.time, 2);
    put(out, r.date, 2);
    put(out, r.crc, 4);
    put(out, wide ? ALL32 : r.packed, 4);
    put(out, wide ? ALL32 : r.unpacked, 4);
    put(out, r.name.length as i64, 2);
    put(out, wide ? 37 : 9, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, 0, 2);
    put(out, r.external, 4);
    put(out, wide ? ALL32 : r.offset, 4);
    for (const b of r.name) out.push(b);
    if (wide) {
      put(out, 1, 2);
      put(out, 24, 2);
      put(out, r.unpacked, 8);
      put(out, r.packed, 8);
      put(out, r.offset, 8);
    }
    put(out, 0x5455, 2);
    put(out, 5, 2);
    out.push(1);
    put(out, r.mtime, 4);
  }
  const count = records.length as i64;
  const cdSize = out.length as i64;
  if (count >= 65535 || offset >= ALL32 || cdSize >= ALL32) {
    // ZIP64's end record, then its locator, before the classic record pointing past them.
    const at = offset + cdSize;
    put(out, 0x06064b50, 4);
    put(out, 44, 8);
    put(out, 3 * 256 + 45, 2);
    put(out, 45, 2);
    put(out, 0, 4);
    put(out, 0, 4);
    put(out, count, 8);
    put(out, count, 8);
    put(out, cdSize, 8);
    put(out, offset, 8);
    put(out, 0x07064b50, 4);
    put(out, 0, 4);
    put(out, at, 8);
    put(out, 1, 4);
  }
  put(out, 0x06054b50, 4);
  put(out, 0, 2);
  put(out, 0, 2);
  put(out, count >= 65535 ? 65535 : count, 2);
  put(out, count >= 65535 ? 65535 : count, 2);
  put(out, cdSize >= ALL32 ? ALL32 : cdSize, 4);
  put(out, offset >= ALL32 ? ALL32 : offset, 4);
  put(out, 0, 2);
  return out;
}

// A zip archive of the paths, each relative to cwd, and everything under each directory, as its
// chunks, each file deflated at level unless storing it is smaller.
export async function* pack(
  paths: string[],
  options: ZipPackOptions = {},
): AsyncGenerator<u8[]> throws IoError | ZlibError {
  const cwd = options.cwd ?? ".";
  const level = options.level ?? 6;
  const filter = options.filter;
  let records: __zipRecord[] = [];
  let offset = 0;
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
      const currentOffset = offset;
      const built = await spawnBlocking((): [u8[], __zipRecord] | null => {
        const st = lstatSync(full);
        const mtime = Math.floor(st.mtimeMs / 1000.0) as i64;
        const directory = st.isDirectory();
        const link = st.isSymbolicLink();
        if (!directory && !link && !st.isFile()) return null;
        const none: u8[] = [];
        const data = link
          ? new TextEncoder().encode(readlinkSync(full))
          : directory
            ? none
            : readFileSync(full);
        const kind = directory ? 0o040000 : link ? 0o120000 : 0o100000;
        return entryBytes(
          directory && !entryPath.endsWith("/") ? entryPath + "/" : entryPath,
          data,
          kind,
          st.mode,
          mtime,
          level,
          currentOffset,
        );
      });
      if (built === null) continue;
      const [out, record] = built;
      records.push(record);
      offset += out.length as i64;
      yield out;
    }
  }
  yield central(records, offset);
}

// An archive of entries made in memory, in their order, as its bytes: each a file, or a directory
// when its path ends in '/', with mode 0o644 or 0o755 for a directory and time 0 unless given, so
// the same entries make the same archive. cwd isn't read.
export function packEntries(
  items: ZipPackEntry[],
  options: ZipPackOptions = {},
): u8[] throws ZlibError {
  const level = options.level ?? 6;
  const filter = options.filter;
  let out: u8[] = [];
  let records: __zipRecord[] = [];
  let dropped: string[] = [];
  for (const e of items) {
    const directory = e.path.endsWith("/");
    if (dropped.some((d) => e.path.startsWith(d))) continue;
    if (filter !== null && !filter(e.path)) {
      if (directory) dropped.push(e.path);
      continue;
    }
    const mode = e.mode ?? (directory ? 0o755 : 0o644);
    const mtime = e.mtime ?? 0;
    const none: u8[] = [];
    const [bytes, record] = entryBytes(
      e.path,
      directory ? none : e.data,
      directory ? 0o040000 : 0o100000,
      mode,
      mtime,
      level,
      out.length as i64,
    );
    records.push(record);
    for (const b of bytes) out.push(b);
  }
  const end = central(records, out.length as i64);
  for (const b of end) out.push(b);
  return out;
}

// The archive pack makes, written to file.
export async function create(
  file: string,
  paths: string[],
  options: ZipPackOptions = {},
): Promise<void> throws IoError | ZlibError {
  let out = await open(file, "w");
  let chunks = pack(paths, options);
  for await (const chunk of chunks) {
    const _n = await out.write(chunk);
  }
  await out.close();
}
