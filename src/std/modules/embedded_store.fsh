import {
  closeSync,
  constants,
  existsSync,
  fstatSync,
  fsyncSync,
  ftruncateSync,
  openSync,
  readFileSync,
  readSync,
  writeSync,
} from "std:fs";

// Pure-Fish durable page-based B-tree with SQLite-format write-ahead log (WAL)
// and a read-only SQLite3 database + WAL reader. Zero C FFI and zero unsafe blocks.

export class StoreError extends Error {
  constructor(message: string) {
    super(message);
  }
}

export type EmbeddedStoreOptions = {
  pageSize?: i64;
  autoCheckpointFrames?: i64;
  readOnly?: boolean;
};

export type ScanOptions = {
  start?: string | u8[];
  end?: string | u8[];
  prefix?: string | u8[];
  reverse?: boolean;
  limit?: i64;
};

export type StoreEntry = {
  key: u8[];
  value: u8[];
};

export type TextStoreEntry = {
  key: string;
  value: string;
};

export type CheckpointStats = {
  framesCheckpointed: i64;
  dbPages: i64;
  checkpointSeq: i64;
};

// ============================================================================
// Constants
// ============================================================================

const DEFAULT_PAGE_SIZE: i64 = 4096;
const MIN_PAGE_SIZE: i64 = 512;
const MAX_PAGE_SIZE: i64 = 65536;
const DEFAULT_AUTO_CHECKPOINT: i64 = 1000;

const SQLITE_HEADER_MAGIC = "SQLite format 3\0";
const STORE_META_MAGIC = "FSBT";
const STORE_META_OFFSET: i64 = 100;
const STORE_APP_ID: u64 = 0x46534831; // "FSH1"

const WAL_MAGIC_LE: u64 = 0x377f0682;
const WAL_MAGIC_BE: u64 = 0x377f0683;
const WAL_FORMAT_VERSION: u64 = 3007000;
const WAL_HEADER_SIZE: i64 = 32;
const WAL_FRAME_HEADER_SIZE: i64 = 24;

// EmbeddedStore B-tree page kinds
const PAGE_INTERIOR: u8 = 0x05;
const PAGE_LEAF: u8 = 0x0d;
const PAGE_FREE: u8 = 0x0e;
const PAGE_OVERFLOW: u8 = 0x0f;
const PAGE_HEADER_SIZE: i64 = 12;

const CELL_FLAG_INLINE: u8 = 0;
const CELL_FLAG_OVERFLOW: u8 = 1;

// SQLite B-tree page kinds
const SQLITE_INDEX_INTERIOR: u8 = 0x02;
const SQLITE_TABLE_INTERIOR: u8 = 0x05;
const SQLITE_INDEX_LEAF: u8 = 0x0a;
const SQLITE_TABLE_LEAF: u8 = 0x0d;

const MAX_BTREE_DEPTH: i64 = 64;

// ============================================================================
// Binary helpers (pure Fish)
// ============================================================================

function bytesOf(input: string | u8[]): u8[] {
  if (typeof input === "string") return new TextEncoder().encode(input);
  return input.slice();
}

function decodeUtf8(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes.slice());
}

function readU16BE(buf: Ref<u8[]>, off: i64): i64 {
  return (
    ((buf[off as usize] as i64) << 8) |
    (buf[(off + 1) as usize] as i64)
  );
}

function writeU16BE(buf: Mut<u8[]>, off: i64, val: i64): void {
  buf[off as usize] = ((val >> 8) & 0xff) as u8;
  buf[(off + 1) as usize] = (val & 0xff) as u8;
}

function readU32BE(buf: Ref<u8[]>, off: i64): u64 {
  return (
    (((buf[off as usize] as u64) << 24) |
      ((buf[(off + 1) as usize] as u64) << 16) |
      ((buf[(off + 2) as usize] as u64) << 8) |
      (buf[(off + 3) as usize] as u64)) &
    0xffffffff
  );
}

function writeU32BE(buf: Mut<u8[]>, off: i64, val: u64): void {
  buf[off as usize] = ((val >> 24) & 0xff) as u8;
  buf[(off + 1) as usize] = ((val >> 16) & 0xff) as u8;
  buf[(off + 2) as usize] = ((val >> 8) & 0xff) as u8;
  buf[(off + 3) as usize] = (val & 0xff) as u8;
}

function readU32LE(buf: Ref<u8[]>, off: i64): u64 {
  return (
    ((buf[off as usize] as u64) |
      ((buf[(off + 1) as usize] as u64) << 8) |
      ((buf[(off + 2) as usize] as u64) << 16) |
      ((buf[(off + 3) as usize] as u64) << 24)) &
    0xffffffff
  );
}

function readU64BE(buf: Ref<u8[]>, off: i64): u64 {
  let v: u64 = 0;
  for (let i: i64 = 0; i < 8; i++) {
    v = (v << 8) | (buf[(off + i) as usize] as u64);
  }
  return v;
}

function writeU64BE(buf: Mut<u8[]>, off: i64, val: u64): void {
  for (let i: i64 = 0; i < 8; i++) {
    const shift = ((7 - i) * 8) as u64;
    buf[(off + i) as usize] = ((val >> shift) & 0xff) as u8;
  }
}

function readSignedBE(buf: Ref<u8[]>, off: i64, width: i64): i64 {
  let v: u64 = 0;
  for (let i: i64 = 0; i < width; i++) {
    v = (v << 8) | (buf[(off + i) as usize] as u64);
  }
  if (width < 8) {
    const signBit: u64 = (1 as u64) << ((width * 8 - 1) as u64);
    if ((v & signBit) !== 0) {
      const mask: u64 = ~((((1 as u64) << ((width * 8) as u64)) - 1) as u64);
      v = v | mask;
    }
  }
  return v as i64;
}

function readF64BE(buf: Ref<u8[]>, off: i64): f64 {
  let tmp: u8[] = new Array(8).fill(0 as u8);
  for (let i: i64 = 0; i < 8; i++) {
    tmp[i as usize] = buf[(off + i) as usize];
  }
  const dv = new DataView(tmp);
  return dv.getFloat64(0, false);
}

function compareBytes(a: Ref<u8[]>, b: Ref<u8[]>): i64 {
  const alen = a.length as i64;
  const blen = b.length as i64;
  const minLen = alen < blen ? alen : blen;
  for (let i: i64 = 0; i < minLen; i++) {
    const av = a[i as usize] as i64;
    const bv = b[i as usize] as i64;
    if (av !== bv) return av < bv ? -1 : 1;
  }
  if (alen === blen) return 0;
  return alen < blen ? -1 : 1;
}

function hasPrefixBytes(key: Ref<u8[]>, prefix: Ref<u8[]>): boolean {
  const plen = prefix.length as i64;
  if ((key.length as i64) < plen) return false;
  for (let i: i64 = 0; i < plen; i++) {
    if (key[i as usize] !== prefix[i as usize]) return false;
  }
  return true;
}

function copySlice(
  dst: Mut<u8[]>,
  dstOff: i64,
  src: Ref<u8[]>,
  srcOff: i64,
  len: i64,
): void {
  for (let i: i64 = 0; i < len; i++) {
    dst[(dstOff + i) as usize] = src[(srcOff + i) as usize];
  }
}

function sliceCopy(src: Ref<u8[]>, start: i64, len: i64): u8[] {
  let out: u8[] = new Array(len as usize).fill(0 as u8);
  for (let i: i64 = 0; i < len; i++) {
    out[i as usize] = src[(start + i) as usize];
  }
  return out;
}

// SQLite WAL cumulative 64-bit checksum over an 8-byte aligned slice.
function walChecksum(
  buf: Ref<u8[]>,
  offset: i64,
  length: i64,
  inS0: u64,
  inS1: u64,
  bigEndian: boolean,
): { s0: u64; s1: u64 } {
  let s0: u64 = inS0 & 0xffffffff;
  let s1: u64 = inS1 & 0xffffffff;
  const end = offset + length;
  let pos = offset;
  while (pos + 8 <= end) {
    const x0 = bigEndian ? readU32BE(buf, pos) : readU32LE(buf, pos);
    const x1 = bigEndian ? readU32BE(buf, pos + 4) : readU32LE(buf, pos + 4);
    s0 = (s0 + x0 + s1) & 0xffffffff;
    s1 = (s1 + x1 + s0) & 0xffffffff;
    pos += 8;
  }
  return { s0, s1 };
}

// SQLite 9-byte big-endian varint decoder.
function readVarint(
  buf: Ref<u8[]>,
  offset: i64,
): { value: i64; nextOffset: i64 } {
  let v: u64 = 0;
  let pos = offset;
  const limit = buf.length as i64;
  for (let i: i64 = 0; i < 8; i++) {
    if (pos >= limit) {
      return { value: v as i64, nextOffset: pos };
    }
    const b = buf[pos as usize] as u64;
    pos += 1;
    v = (v << 7) | (b & 0x7f);
    if ((b & 0x80) === 0) {
      return { value: v as i64, nextOffset: pos };
    }
  }
  if (pos < limit) {
    const b = buf[pos as usize] as u64;
    pos += 1;
    v = (v << 8) | b;
  }
  return { value: v as i64, nextOffset: pos };
}

function readExact(
  fd: i64,
  buf: Mut<u8[]>,
  len: i64,
  position: i64,
): i64 throws IoError {
  let total: i64 = 0;
  while (total < len) {
    const n = readSync(fd, buf, total, len - total, position + total);
    if (n <= 0) break;
    total += n;
  }
  return total;
}

function writeExact(
  fd: i64,
  buf: Ref<u8[]>,
  len: i64,
  position: i64,
): void throws StoreError | IoError {
  let total: i64 = 0;
  while (total < len) {
    const n = writeSync(fd, buf, total, len - total, position + total);
    if (n <= 0) {
      throw new StoreError(
        `short write: writeSync returned ${n} after ${total} of ${len} bytes`,
      );
    }
    total += n;
  }
  if (total !== len) {
    throw new StoreError(`short write: wrote ${total} of ${len} bytes`);
  }
}

function isValidPageSize(ps: i64): boolean {
  if (ps < MIN_PAGE_SIZE || ps > MAX_PAGE_SIZE) return false;
  return (ps & (ps - 1)) === 0;
}

// ============================================================================
// Layer 1: Durable B-tree + SQLite-format WAL Store
// ============================================================================

class LeafCell {
  key: u8[];
  flags: u8;
  valLen: i64;
  inlineVal: u8[];
  overflowPage: i64;

  constructor(
    key: u8[],
    flags: u8,
    valLen: i64,
    inlineVal: u8[],
    overflowPage: i64,
  ) {
    this.key = key;
    this.flags = flags;
    this.valLen = valLen;
    this.inlineVal = inlineVal;
    this.overflowPage = overflowPage;
  }

  byteSize(this: Ref<this>): i64 {
    const bodyLen =
      this.flags === CELL_FLAG_OVERFLOW ? 4 : (this.inlineVal.length as i64);
    return 7 + (this.key.length as i64) + bodyLen;
  }

  clone(this: Ref<this>): LeafCell {
    return new LeafCell(
      this.key.slice(),
      this.flags,
      this.valLen,
      this.inlineVal.slice(),
      this.overflowPage,
    );
  }
}

class LeafPage {
  cells: LeafCell[];

  constructor(cells: LeafCell[]) {
    this.cells = cells;
  }

  serializedSize(this: Ref<this>): i64 {
    let total = PAGE_HEADER_SIZE;
    for (let i: usize = 0; i < this.cells.length; i++) {
      total += this.cells[i]!.byteSize();
    }
    return total;
  }
}

class InteriorPage {
  keys: u8[][];
  children: i64[];

  constructor(keys: u8[][], children: i64[]) {
    this.keys = keys;
    this.children = children;
  }

  serializedSize(this: Ref<this>): i64 {
    let total = PAGE_HEADER_SIZE;
    for (let i: usize = 0; i < this.keys.length; i++) {
      total += 6 + (this.keys[i]!.length as i64);
    }
    return total;
  }
}

class TxSnapshot {
  totalPages: i64;
  rootPage: i64;
  freelistHead: i64;
  freelistCount: i64;
  entryCount: i64;
  fileChangeCounter: u64;

  constructor(
    totalPages: i64,
    rootPage: i64,
    freelistHead: i64,
    freelistCount: i64,
    entryCount: i64,
    fileChangeCounter: u64,
  ) {
    this.totalPages = totalPages;
    this.rootPage = rootPage;
    this.freelistHead = freelistHead;
    this.freelistCount = freelistCount;
    this.entryCount = entryCount;
    this.fileChangeCounter = fileChangeCounter;
  }
}

class SplitResult {
  didSplit: boolean;
  sepKey: u8[];
  rightPage: i64;
  insertedNew: boolean;

  constructor(
    didSplit: boolean,
    sepKey: u8[],
    rightPage: i64,
    insertedNew: boolean,
  ) {
    this.didSplit = didSplit;
    this.sepKey = sepKey;
    this.rightPage = rightPage;
    this.insertedNew = insertedNew;
  }
}

class DeleteResult {
  deleted: boolean;
  underfull: boolean;

  constructor(deleted: boolean, underfull: boolean) {
    this.deleted = deleted;
    this.underfull = underfull;
  }
}

function encodeLeafPage(leaf: Ref<LeafPage>, pageSize: i64): u8[] {
  let buf: u8[] = new Array(pageSize as usize).fill(0 as u8);
  buf[0] = PAGE_LEAF;
  writeU16BE(buf, 1, leaf.cells.length as i64);
  let off = PAGE_HEADER_SIZE;
  for (let i: usize = 0; i < leaf.cells.length; i++) {
    const c: Ref<LeafCell> = leaf.cells[i]!;
    const klen = c.key.length as i64;
    writeU16BE(buf, off, klen);
    writeU32BE(buf, off + 2, c.valLen as u64);
    buf[(off + 6) as usize] = c.flags;
    off += 7;
    copySlice(buf, off, c.key, 0, klen);
    off += klen;
    if (c.flags === CELL_FLAG_OVERFLOW) {
      writeU32BE(buf, off, c.overflowPage as u64);
      off += 4;
    } else {
      const vlen = c.inlineVal.length as i64;
      copySlice(buf, off, c.inlineVal, 0, vlen);
      off += vlen;
    }
  }
  writeU32BE(buf, 8, off as u64);
  return buf;
}

function decodeLeafPage(buf: Ref<u8[]>): LeafPage throws StoreError {
  if (buf[0] !== PAGE_LEAF) {
    throw new StoreError(`expected leaf page (0x0d), got ${buf[0]}`);
  }
  const count = readU16BE(buf, 1);
  let cells: LeafCell[] = [];
  let off = PAGE_HEADER_SIZE;
  const limit = buf.length as i64;
  for (let i: i64 = 0; i < count; i++) {
    if (off + 7 > limit) {
      throw new StoreError("corrupted leaf page: truncated cell header");
    }
    const klen = readU16BE(buf, off);
    const valLen = readU32BE(buf, off + 2) as i64;
    const flags = buf[(off + 6) as usize];
    off += 7;
    if (off + klen > limit) {
      throw new StoreError("corrupted leaf page: truncated key");
    }
    const key = sliceCopy(buf, off, klen);
    off += klen;
    if (flags === CELL_FLAG_OVERFLOW) {
      if (off + 4 > limit) {
        throw new StoreError("corrupted leaf page: truncated overflow pointer");
      }
      const ovPage = readU32BE(buf, off) as i64;
      off += 4;
      cells.push(new LeafCell(key, flags, valLen, [], ovPage));
    } else {
      if (off + valLen > limit) {
        throw new StoreError("corrupted leaf page: truncated inline value");
      }
      const val = sliceCopy(buf, off, valLen);
      off += valLen;
      cells.push(new LeafCell(key, flags, valLen, val, 0));
    }
  }
  return new LeafPage(cells);
}

function encodeInteriorPage(node: Ref<InteriorPage>, pageSize: i64): u8[] {
  let buf: u8[] = new Array(pageSize as usize).fill(0 as u8);
  buf[0] = PAGE_INTERIOR;
  const n = node.keys.length as i64;
  writeU16BE(buf, 1, n);
  const rightChild = node.children[n as usize]!;
  writeU32BE(buf, 4, rightChild as u64);
  let off = PAGE_HEADER_SIZE;
  for (let i: i64 = 0; i < n; i++) {
    const child = node.children[i as usize]!;
    const key: Ref<u8[]> = node.keys[i as usize]!;
    const klen = key.length as i64;
    writeU32BE(buf, off, child as u64);
    writeU16BE(buf, off + 4, klen);
    off += 6;
    copySlice(buf, off, key, 0, klen);
    off += klen;
  }
  writeU32BE(buf, 8, off as u64);
  return buf;
}

function decodeInteriorPage(buf: Ref<u8[]>): InteriorPage throws StoreError {
  if (buf[0] !== PAGE_INTERIOR) {
    throw new StoreError(`expected interior page (0x05), got ${buf[0]}`);
  }
  const n = readU16BE(buf, 1);
  const rightChild = readU32BE(buf, 4) as i64;
  let keys: u8[][] = [];
  let children: i64[] = [];
  let off = PAGE_HEADER_SIZE;
  const limit = buf.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    if (off + 6 > limit) {
      throw new StoreError("corrupted interior page: truncated entry header");
    }
    const child = readU32BE(buf, off) as i64;
    const klen = readU16BE(buf, off + 4);
    off += 6;
    if (off + klen > limit) {
      throw new StoreError("corrupted interior page: truncated separator key");
    }
    const key = sliceCopy(buf, off, klen);
    off += klen;
    children.push(child);
    keys.push(key);
  }
  children.push(rightChild);
  return new InteriorPage(keys, children);
}

function findLeafIndex(
  cells: Ref<LeafCell[]>,
  key: Ref<u8[]>,
): { index: i64; found: boolean } {
  let lo: i64 = 0;
  let hi: i64 = cells.length as i64;
  while (lo < hi) {
    const mid = lo + ((hi - lo) >> 1);
    const cmp = compareBytes(cells[mid as usize]!.key, key);
    if (cmp === 0) return { index: mid, found: true };
    if (cmp < 0) lo = mid + 1;
    else hi = mid;
  }
  return { index: lo, found: false };
}

function findChildIndex(keys: Ref<u8[][]>, key: Ref<u8[]>): i64 {
  let lo: i64 = 0;
  let hi: i64 = keys.length as i64;
  while (lo < hi) {
    const mid = lo + ((hi - lo) >> 1);
    const cmp = compareBytes(key, keys[mid as usize]!);
    if (cmp < 0) hi = mid;
    else lo = mid + 1;
  }
  return lo;
}

export class EmbeddedStore {
  #path: string;
  #walPath: string;
  #dbFd: i64;
  #walFd: i64;
  #readOnly: boolean;
  #closed: boolean = false;

  #pageSize: i64;
  #autoCheckpointFrames: i64;
  #maxInlineBytes: i64;
  #maxKeyBytes: i64;
  #minPageBytes: i64;

  // Persistent header fields (page 1)
  #totalPages: i64 = 0;
  #rootPage: i64 = 0;
  #freelistHead: i64 = 0;
  #freelistCount: i64 = 0;
  #entryCount: i64 = 0;
  #fileChangeCounter: u64 = 1;

  // WAL state (SQLite v3007000 format)
  #walCheckpointSeq: i64 = 0;
  #walSalt1: u64 = 0x51a7b2c3;
  #walSalt2: u64 = 0x9e3779b9;
  #walCsum0: u64 = 0;
  #walCsum1: u64 = 0;
  #walFileSize: i64 = 0;
  #walFrameCount: i64 = 0;
  #walBigEndian: boolean = false;

  // Committed WAL overlay: pageNo -> byte offset in WAL file of the page image
  #walPages: Map<i64, i64> = new Map();

  // Active transaction state
  #inTx: boolean = false;
  #txSnapshot: TxSnapshot | null = null;
  #dirtyPages: Map<i64, u8[]> = new Map();

  private constructor(
    path: string,
    walPath: string,
    dbFd: i64,
    walFd: i64,
    pageSize: i64,
    autoCheckpointFrames: i64,
    readOnly: boolean,
  ) {
    this.#path = path;
    this.#walPath = walPath;
    this.#dbFd = dbFd;
    this.#walFd = walFd;
    this.#pageSize = pageSize;
    this.#autoCheckpointFrames = autoCheckpointFrames;
    this.#readOnly = readOnly;
    this.#maxInlineBytes = (pageSize - 64) / 4;
    this.#maxKeyBytes = (pageSize - 64) / 4;
    this.#minPageBytes = (pageSize - PAGE_HEADER_SIZE) / 3;
  }

  static open(
    path: string,
    options: EmbeddedStoreOptions = {},
  ): EmbeddedStore throws StoreError | IoError {
    const readOnly = options.readOnly ?? false;
    const requestedPageSize = options.pageSize ?? DEFAULT_PAGE_SIZE;
    if (!isValidPageSize(requestedPageSize)) {
      throw new StoreError(
        `invalid pageSize ${requestedPageSize}: must be a power of 2 in [${MIN_PAGE_SIZE}, ${MAX_PAGE_SIZE}]`,
      );
    }
    const autoCheckpoint =
      options.autoCheckpointFrames ?? DEFAULT_AUTO_CHECKPOINT;
    const walPath = `${path}-wal`;

    const dbFlags = readOnly
      ? constants.O_RDONLY
      : constants.O_RDWR | constants.O_CREAT;
    const dbFd = openSync(path, dbFlags, 0o666);

    let walFd: i64 = -1;
    try {
      if (!readOnly) {
        walFd = openSync(walPath, constants.O_RDWR | constants.O_CREAT, 0o666);
      } else if (existsSync(walPath)) {
        walFd = openSync(walPath, constants.O_RDONLY, 0o666);
      }
    } catch (e) {
      try {
        closeSync(dbFd);
      } catch (_c) {}
      throw e;
    }

    let store = new EmbeddedStore(
      path,
      walPath,
      dbFd,
      walFd,
      requestedPageSize,
      autoCheckpoint,
      readOnly,
    );
    try {
      store.#initializeOrRecover();
      return store;
    } catch (e) {
      store.#closeFdsQuietly();
      throw e;
    }
  }

  #closeFdsQuietly(this: Mut<this>): void {
    if (this.#walFd >= 0) {
      try {
        closeSync(this.#walFd);
      } catch (_e) {}
      this.#walFd = -1;
    }
    if (this.#dbFd >= 0) {
      try {
        closeSync(this.#dbFd);
      } catch (_e) {}
      this.#dbFd = -1;
    }
    this.#closed = true;
  }

  #ensureOpen(this: Ref<this>): void throws StoreError {
    if (this.#closed) {
      throw new StoreError("embedded store is closed");
    }
  }

  #ensureWritable(this: Ref<this>): void throws StoreError {
    this.#ensureOpen();
    if (this.#readOnly) {
      throw new StoreError("embedded store is opened read-only");
    }
  }

  #initializeOrRecover(this: Mut<this>): void throws StoreError | IoError {
    const dbSize = fstatSync(this.#dbFd).size;
    const walSize = this.#walFd >= 0 ? fstatSync(this.#walFd).size : 0;

    if (dbSize === 0 && walSize < WAL_HEADER_SIZE) {
      if (this.#readOnly) {
        throw new StoreError("cannot open empty store in read-only mode");
      }
      // Fresh database: page 1 = header, page 2 = empty root leaf.
      this.#totalPages = 2;
      this.#rootPage = 2;
      this.#freelistHead = 0;
      this.#freelistCount = 0;
      this.#entryCount = 0;
      this.#fileChangeCounter = 1;

      const headerPage = this.#encodeHeaderPage();
      const emptyRoot = encodeLeafPage(new LeafPage([]), this.#pageSize);
      writeExact(this.#dbFd, headerPage, this.#pageSize, 0);
      writeExact(this.#dbFd, emptyRoot, this.#pageSize, this.#pageSize);
      fsyncSync(this.#dbFd);

      this.#walCheckpointSeq = 0;
      this.#initFreshWalHeader();
      return;
    }

    // Read base page 1 if present to discover page size.
    if (dbSize >= 100) {
      let headPrefix: u8[] = new Array(100).fill(0 as u8);
      const got = readExact(this.#dbFd, headPrefix, 100, 0);
      if (got === 100 && this.#hasSqliteMagic(headPrefix)) {
        const rawPs = readU16BE(headPrefix, 16);
        const diskPs = rawPs === 1 ? 65536 : rawPs;
        if (isValidPageSize(diskPs)) {
          this.#pageSize = diskPs;
          this.#maxInlineBytes = (diskPs - 64) / 4;
          this.#maxKeyBytes = (diskPs - 64) / 4;
          this.#minPageBytes = (diskPs - PAGE_HEADER_SIZE) / 3;
        }
      }
    }

    // Recover committed WAL frames if WAL exists and has a valid header.
    let walValid = false;
    if (this.#walFd >= 0 && walSize >= WAL_HEADER_SIZE) {
      walValid = this.#recoverWal(walSize);
    }

    if (!walValid && !this.#readOnly) {
      this.#walCheckpointSeq = 0;
      this.#initFreshWalHeader();
    }

    // Load page 1 (which may have been overlaid by WAL recovery).
    const page1 = this.#readRawPage(1);
    this.#decodeHeaderPage(page1);
  }

  #hasSqliteMagic(this: Ref<this>, buf: Ref<u8[]>): boolean {
    if ((buf.length as i64) < 16) return false;
    for (let i: i64 = 0; i < 16; i++) {
      if (buf[i as usize] !== (SQLITE_HEADER_MAGIC.charCodeAt(i as usize) as u8)) {
        return false;
      }
    }
    return true;
  }

  #encodeHeaderPage(this: Ref<this>): u8[] {
    let page: u8[] = new Array(this.#pageSize as usize).fill(0 as u8);
    for (let i: i64 = 0; i < 16; i++) {
      page[i as usize] = SQLITE_HEADER_MAGIC.charCodeAt(i as usize) as u8;
    }
    const encodedPs = this.#pageSize === 65536 ? 1 : this.#pageSize;
    writeU16BE(page, 16, encodedPs);
    page[18] = 2 as u8; // WAL write version
    page[19] = 2 as u8; // WAL read version
    page[20] = 0 as u8; // reserved bytes per page
    page[21] = 64 as u8; // max embedded payload fraction
    page[22] = 32 as u8; // min embedded payload fraction
    page[23] = 32 as u8; // leaf payload fraction
    writeU32BE(page, 24, this.#fileChangeCounter);
    writeU32BE(page, 28, this.#totalPages as u64);
    writeU32BE(page, 32, this.#freelistHead as u64);
    writeU32BE(page, 36, this.#freelistCount as u64);
    writeU32BE(page, 40, 1); // schema cookie
    writeU32BE(page, 44, 4); // schema format 4
    writeU32BE(page, 56, 1); // UTF-8 text encoding
    writeU32BE(page, 68, STORE_APP_ID);
    writeU32BE(page, 92, this.#fileChangeCounter);
    writeU32BE(page, 96, 3045000);

    // Embedded store B-tree metadata block at offset 100
    for (let i: i64 = 0; i < 4; i++) {
      page[(STORE_META_OFFSET + i) as usize] =
        STORE_META_MAGIC.charCodeAt(i as usize) as u8;
    }
    writeU32BE(page, STORE_META_OFFSET + 4, this.#rootPage as u64);
    writeU64BE(page, STORE_META_OFFSET + 8, this.#entryCount as u64);
    writeU32BE(page, STORE_META_OFFSET + 16, this.#walCheckpointSeq as u64);
    return page;
  }

  #decodeHeaderPage(this: Mut<this>, page: Ref<u8[]>): void throws StoreError {
    if (!this.#hasSqliteMagic(page)) {
      throw new StoreError("invalid database file header magic");
    }
    const rawPs = readU16BE(page, 16);
    const ps = rawPs === 1 ? 65536 : rawPs;
    if (ps !== this.#pageSize) {
      throw new StoreError(
        `database page size mismatch: header=${ps}, pager=${this.#pageSize}`,
      );
    }
    for (let i: i64 = 0; i < 4; i++) {
      if (
        page[(STORE_META_OFFSET + i) as usize] !==
        (STORE_META_MAGIC.charCodeAt(i as usize) as u8)
      ) {
        throw new StoreError("missing embedded store metadata header");
      }
    }
    this.#fileChangeCounter = readU32BE(page, 24);
    this.#totalPages = readU32BE(page, 28) as i64;
    this.#freelistHead = readU32BE(page, 32) as i64;
    this.#freelistCount = readU32BE(page, 36) as i64;
    this.#rootPage = readU32BE(page, STORE_META_OFFSET + 4) as i64;
    this.#entryCount = readU64BE(page, STORE_META_OFFSET + 8) as i64;
  }

  #initFreshWalHeader(this: Mut<this>): void throws StoreError | IoError {
    this.#walSalt1 = (this.#walSalt1 + 1) & 0xffffffff;
    this.#walSalt2 = ((this.#walSalt2 * 1103515245) + 12345) & 0xffffffff;
    this.#walBigEndian = false;

    let hdr: u8[] = new Array(WAL_HEADER_SIZE as usize).fill(0 as u8);
    writeU32BE(hdr, 0, WAL_MAGIC_LE);
    writeU32BE(hdr, 4, WAL_FORMAT_VERSION);
    writeU32BE(hdr, 8, this.#pageSize as u64);
    writeU32BE(hdr, 12, this.#walCheckpointSeq as u64);
    writeU32BE(hdr, 16, this.#walSalt1);
    writeU32BE(hdr, 20, this.#walSalt2);
    const cs = walChecksum(hdr, 0, 24, 0, 0, false);
    writeU32BE(hdr, 24, cs.s0);
    writeU32BE(hdr, 28, cs.s1);

    ftruncateSync(this.#walFd, 0);
    writeExact(this.#walFd, hdr, WAL_HEADER_SIZE, 0);
    fsyncSync(this.#walFd);

    this.#walCsum0 = cs.s0;
    this.#walCsum1 = cs.s1;
    this.#walFileSize = WAL_HEADER_SIZE;
    this.#walFrameCount = 0;
    this.#walPages.clear();
  }

  #recoverWal(this: Mut<this>, walSize: i64): boolean throws IoError {
    let hdr: u8[] = new Array(WAL_HEADER_SIZE as usize).fill(0 as u8);
    const gotHdr = readExact(this.#walFd, hdr, WAL_HEADER_SIZE, 0);
    if (gotHdr < WAL_HEADER_SIZE) return false;

    const magic = readU32BE(hdr, 0);
    let bigEndian = false;
    if (magic === WAL_MAGIC_LE) {
      bigEndian = false;
    } else if (magic === WAL_MAGIC_BE) {
      bigEndian = true;
    } else {
      return false;
    }

    const fmt = readU32BE(hdr, 4);
    if (fmt !== WAL_FORMAT_VERSION) return false;

    const walPs = readU32BE(hdr, 8) as i64;
    if (walPs !== this.#pageSize) return false;

    const expectedCs = walChecksum(hdr, 0, 24, 0, 0, bigEndian);
    const storedS0 = readU32BE(hdr, 24);
    const storedS1 = readU32BE(hdr, 28);
    if (expectedCs.s0 !== storedS0 || expectedCs.s1 !== storedS1) {
      return false;
    }

    const checkpointSeq = readU32BE(hdr, 12) as i64;
    const salt1 = readU32BE(hdr, 16);
    const salt2 = readU32BE(hdr, 20);

    const frameSize = WAL_FRAME_HEADER_SIZE + this.#pageSize;
    let frameBuf: u8[] = new Array(frameSize as usize).fill(0 as u8);

    let runS0 = storedS0;
    let runS1 = storedS1;
    let lastValidS0 = storedS0;
    let lastValidS1 = storedS1;
    let lastCommittedEnd = WAL_HEADER_SIZE;
    let committedFrames: i64 = 0;
    let framesInTx: i64 = 0;

    let pendingPageNos: i64[] = [];
    let pendingOffsets: i64[] = [];
    let committedMap: Map<i64, i64> = new Map();

    let offset = WAL_HEADER_SIZE;
    while (offset + frameSize <= walSize) {
      const got = readExact(this.#walFd, frameBuf, frameSize, offset);
      if (got < frameSize) break;

      const fPageNo = readU32BE(frameBuf, 0) as i64;
      const fDbSize = readU32BE(frameBuf, 4) as i64;
      const fSalt1 = readU32BE(frameBuf, 8);
      const fSalt2 = readU32BE(frameBuf, 12);
      const fS0 = readU32BE(frameBuf, 16);
      const fS1 = readU32BE(frameBuf, 20);

      if (fPageNo <= 0 || fSalt1 !== salt1 || fSalt2 !== salt2) {
        break;
      }

      const cs1 = walChecksum(frameBuf, 0, 8, runS0, runS1, bigEndian);
      const cs2 = walChecksum(
        frameBuf,
        WAL_FRAME_HEADER_SIZE,
        this.#pageSize,
        cs1.s0,
        cs1.s1,
        bigEndian,
      );
      if (cs2.s0 !== fS0 || cs2.s1 !== fS1) {
        break;
      }

      runS0 = cs2.s0;
      runS1 = cs2.s1;
      pendingPageNos.push(fPageNo);
      pendingOffsets.push(offset + WAL_FRAME_HEADER_SIZE);
      framesInTx += 1;
      offset += frameSize;

      if (fDbSize > 0) {
        for (let i: usize = 0; i < pendingPageNos.length; i++) {
          committedMap.set(pendingPageNos[i]!, pendingOffsets[i]!);
        }
        pendingPageNos = [];
        pendingOffsets = [];
        committedFrames += framesInTx;
        framesInTx = 0;
        lastCommittedEnd = offset;
        lastValidS0 = runS0;
        lastValidS1 = runS1;
      }
    }

    // Truncate any uncommitted or corrupted trailing tail when writable.
    if (!this.#readOnly && lastCommittedEnd < walSize) {
      ftruncateSync(this.#walFd, lastCommittedEnd);
      fsyncSync(this.#walFd);
    }

    this.#walCheckpointSeq = checkpointSeq;
    this.#walSalt1 = salt1;
    this.#walSalt2 = salt2;
    this.#walBigEndian = bigEndian;
    this.#walCsum0 = lastValidS0;
    this.#walCsum1 = lastValidS1;
    this.#walFileSize = lastCommittedEnd;
    this.#walFrameCount = committedFrames;
    this.#walPages = committedMap;
    return true;
  }

  #readRawPage(this: Ref<this>, pageNo: i64): u8[] throws StoreError | IoError {
    const dirty = this.#dirtyPages.get(pageNo);
    if (dirty !== undefined) {
      return dirty.slice();
    }
    const walOffset = this.#walPages.get(pageNo);
    if (walOffset !== undefined && this.#walFd >= 0) {
      let buf: u8[] = new Array(this.#pageSize as usize).fill(0 as u8);
      const got = readExact(this.#walFd, buf, this.#pageSize, walOffset);
      if (got < this.#pageSize) {
        throw new StoreError(`short WAL read for page ${pageNo}`);
      }
      return buf;
    }
    let buf: u8[] = new Array(this.#pageSize as usize).fill(0 as u8);
    const dbOffset = (pageNo - 1) * this.#pageSize;
    const got = readExact(this.#dbFd, buf, this.#pageSize, dbOffset);
    if (got < this.#pageSize) {
      throw new StoreError(`short DB read for page ${pageNo}`);
    }
    return buf;
  }

  #writeDirtyPage(this: Mut<this>, pageNo: i64, data: u8[]): void {
    this.#dirtyPages.set(pageNo, data);
  }

  #allocatePage(this: Mut<this>): i64 throws StoreError | IoError {
    if (this.#freelistHead !== 0) {
      const pageNo = this.#freelistHead;
      const freePage = this.#readRawPage(pageNo);
      const nextFree = readU32BE(freePage, 4) as i64;
      this.#freelistHead = nextFree;
      if (this.#freelistCount > 0) this.#freelistCount -= 1;
      return pageNo;
    }
    this.#totalPages += 1;
    return this.#totalPages;
  }

  #freePage(this: Mut<this>, pageNo: i64): void {
    if (pageNo <= 1) return;
    let buf: u8[] = new Array(this.#pageSize as usize).fill(0 as u8);
    buf[0] = PAGE_FREE;
    writeU32BE(buf, 4, this.#freelistHead as u64);
    this.#writeDirtyPage(pageNo, buf);
    this.#freelistHead = pageNo;
    this.#freelistCount += 1;
  }

  #writeOverflowChain(
    this: Mut<this>,
    val: Ref<u8[]>,
  ): i64 throws StoreError | IoError {
    const chunkCap = this.#pageSize - PAGE_HEADER_SIZE;
    const totalLen = val.length as i64;
    const numPages = (totalLen + chunkCap - 1) / chunkCap;
    let pageNos: i64[] = [];
    for (let i: i64 = 0; i < numPages; i++) {
      pageNos.push(this.#allocatePage());
    }
    let pos: i64 = 0;
    for (let i: i64 = 0; i < numPages; i++) {
      const pno = pageNos[i as usize]!;
      const nextPno = i + 1 < numPages ? pageNos[(i + 1) as usize]! : 0;
      const rem = totalLen - pos;
      const take = rem < chunkCap ? rem : chunkCap;
      let buf: u8[] = new Array(this.#pageSize as usize).fill(0 as u8);
      buf[0] = PAGE_OVERFLOW;
      writeU32BE(buf, 4, nextPno as u64);
      writeU32BE(buf, 8, take as u64);
      copySlice(buf, PAGE_HEADER_SIZE, val, pos, take);
      this.#writeDirtyPage(pno, buf);
      pos += take;
    }
    return pageNos[0]!;
  }

  #readOverflowChain(
    this: Ref<this>,
    firstPage: i64,
    totalLen: i64,
  ): u8[] throws StoreError | IoError {
    let out: u8[] = new Array(totalLen as usize).fill(0 as u8);
    const chunkCap = this.#pageSize - PAGE_HEADER_SIZE;
    let cur = firstPage;
    let pos: i64 = 0;
    let hops: i64 = 0;
    while (pos < totalLen && cur !== 0) {
      hops += 1;
      if (hops > this.#totalPages + 1) {
        throw new StoreError("corrupted overflow chain: cycle detected");
      }
      const page = this.#readRawPage(cur);
      if (page[0] !== PAGE_OVERFLOW) {
        throw new StoreError(`expected overflow page (0x0f), got ${page[0]}`);
      }
      const next = readU32BE(page, 4) as i64;
      const rem = totalLen - pos;
      const take = rem < chunkCap ? rem : chunkCap;
      copySlice(out, pos, page, PAGE_HEADER_SIZE, take);
      pos += take;
      cur = next;
    }
    if (pos !== totalLen) {
      throw new StoreError(
        `truncated overflow chain: read ${pos} of ${totalLen} bytes`,
      );
    }
    return out;
  }

  #freeOverflowChain(
    this: Mut<this>,
    firstPage: i64,
  ): void throws StoreError | IoError {
    let cur = firstPage;
    let hops: i64 = 0;
    while (cur !== 0) {
      hops += 1;
      if (hops > this.#totalPages + 1) break;
      const page = this.#readRawPage(cur);
      const next = readU32BE(page, 4) as i64;
      this.#freePage(cur);
      cur = next;
    }
  }

  #makeCell(
    this: Mut<this>,
    key: u8[],
    val: Ref<u8[]>,
  ): LeafCell throws StoreError | IoError {
    const vlen = val.length as i64;
    if (vlen <= this.#maxInlineBytes) {
      return new LeafCell(key, CELL_FLAG_INLINE, vlen, val.slice(), 0);
    }
    const ovPage = this.#writeOverflowChain(val);
    return new LeafCell(key, CELL_FLAG_OVERFLOW, vlen, [], ovPage);
  }

  #readCellValue(
    this: Ref<this>,
    cell: Ref<LeafCell>,
  ): u8[] throws StoreError | IoError {
    if (cell.flags === CELL_FLAG_OVERFLOW) {
      return this.#readOverflowChain(cell.overflowPage, cell.valLen);
    }
    return cell.inlineVal.slice();
  }

  // ==========================================================================
  // Transactions & WAL Commit / Checkpoint
  // ==========================================================================

  inTransaction(this: Ref<this>): boolean {
    return this.#inTx;
  }

  begin(this: Mut<this>): void throws StoreError {
    this.#ensureWritable();
    if (this.#inTx) {
      throw new StoreError("transaction already active");
    }
    this.#txSnapshot = new TxSnapshot(
      this.#totalPages,
      this.#rootPage,
      this.#freelistHead,
      this.#freelistCount,
      this.#entryCount,
      this.#fileChangeCounter,
    );
    this.#dirtyPages.clear();
    this.#inTx = true;
  }

  commit(this: Mut<this>): void throws StoreError | IoError {
    this.#ensureWritable();
    if (!this.#inTx) {
      throw new StoreError("no active transaction to commit");
    }
    if (this.#dirtyPages.size === 0) {
      this.#inTx = false;
      this.#txSnapshot = null;
      return;
    }

    // Update page 1 header with latest metadata.
    this.#fileChangeCounter = (this.#fileChangeCounter + 1) & 0xffffffff;
    this.#dirtyPages.set(1, this.#encodeHeaderPage());

    // Collect dirty page numbers in sorted order for deterministic WAL frames.
    let dirtyPageNos: i64[] = [];
    for (const pno of this.#dirtyPages.keys()) {
      dirtyPageNos.push(pno);
    }
    dirtyPageNos.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

    const frameSize = WAL_FRAME_HEADER_SIZE + this.#pageSize;
    const nFrames = dirtyPageNos.length as i64;
    let runS0 = this.#walCsum0;
    let runS1 = this.#walCsum1;
    let writePos = this.#walFileSize;
    let newOffsets: i64[] = [];

    try {
      for (let i: i64 = 0; i < nFrames; i++) {
        const pno = dirtyPageNos[i as usize]!;
        const pageData = this.#dirtyPages.get(pno)!;
        const dbSizeField = i === nFrames - 1 ? (this.#totalPages as u64) : 0;

        let frame: u8[] = new Array(frameSize as usize).fill(0 as u8);
        writeU32BE(frame, 0, pno as u64);
        writeU32BE(frame, 4, dbSizeField);
        writeU32BE(frame, 8, this.#walSalt1);
        writeU32BE(frame, 12, this.#walSalt2);
        copySlice(frame, WAL_FRAME_HEADER_SIZE, pageData, 0, this.#pageSize);

        const cs1 = walChecksum(frame, 0, 8, runS0, runS1, this.#walBigEndian);
        const cs2 = walChecksum(
          frame,
          WAL_FRAME_HEADER_SIZE,
          this.#pageSize,
          cs1.s0,
          cs1.s1,
          this.#walBigEndian,
        );
        writeU32BE(frame, 16, cs2.s0);
        writeU32BE(frame, 20, cs2.s1);

        writeExact(this.#walFd, frame, frameSize, writePos);
        newOffsets.push(writePos + WAL_FRAME_HEADER_SIZE);
        writePos += frameSize;
        runS0 = cs2.s0;
        runS1 = cs2.s1;
      }

      fsyncSync(this.#walFd);
    } catch (e) {
      try {
        ftruncateSync(this.#walFd, this.#walFileSize);
      } catch (_t) {}
      throw e;
    }

    for (let i: i64 = 0; i < nFrames; i++) {
      this.#walPages.set(dirtyPageNos[i as usize]!, newOffsets[i as usize]!);
    }
    this.#walCsum0 = runS0;
    this.#walCsum1 = runS1;
    this.#walFileSize = writePos;
    this.#walFrameCount += nFrames;

    this.#dirtyPages.clear();
    this.#inTx = false;
    this.#txSnapshot = null;

    if (
      this.#autoCheckpointFrames > 0 &&
      this.#walFrameCount >= this.#autoCheckpointFrames
    ) {
      this.checkpoint();
    }
  }

  rollback(this: Mut<this>): void throws StoreError {
    this.#ensureOpen();
    if (!this.#inTx) {
      throw new StoreError("no active transaction to rollback");
    }
    if (this.#txSnapshot !== null) {
      this.#totalPages = this.#txSnapshot.totalPages;
      this.#rootPage = this.#txSnapshot.rootPage;
      this.#freelistHead = this.#txSnapshot.freelistHead;
      this.#freelistCount = this.#txSnapshot.freelistCount;
      this.#entryCount = this.#txSnapshot.entryCount;
      this.#fileChangeCounter = this.#txSnapshot.fileChangeCounter;
    }
    this.#dirtyPages.clear();
    this.#inTx = false;
    this.#txSnapshot = null;
  }

  checkpoint(this: Mut<this>): CheckpointStats throws StoreError | IoError {
    this.#ensureWritable();
    if (this.#inTx) {
      throw new StoreError("cannot checkpoint while a transaction is active");
    }

    const framesBefore = this.#walFrameCount;
    let pageNos: i64[] = [];
    for (const pno of this.#walPages.keys()) {
      pageNos.push(pno);
    }
    pageNos.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

    let buf: u8[] = new Array(this.#pageSize as usize).fill(0 as u8);
    for (let i: usize = 0; i < pageNos.length; i++) {
      const pno = pageNos[i]!;
      const walOff = this.#walPages.get(pno)!;
      const got = readExact(this.#walFd, buf, this.#pageSize, walOff);
      if (got < this.#pageSize) {
        throw new StoreError(`short WAL read during checkpoint of page ${pno}`);
      }
      const dbOff = (pno - 1) * this.#pageSize;
      writeExact(this.#dbFd, buf, this.#pageSize, dbOff);
    }

    const targetDbSize = this.#totalPages * this.#pageSize;
    if (fstatSync(this.#dbFd).size > targetDbSize) {
      ftruncateSync(this.#dbFd, targetDbSize);
    }
    fsyncSync(this.#dbFd);

    this.#walCheckpointSeq += 1;
    this.#initFreshWalHeader();

    return {
      framesCheckpointed: framesBefore,
      dbPages: this.#totalPages,
      checkpointSeq: this.#walCheckpointSeq,
    };
  }

  // ==========================================================================
  // B-tree Operations: get / set / put / delete / scan
  // ==========================================================================

  get(this: Ref<this>, key: string | u8[]): u8[] | null throws StoreError | IoError {
    this.#ensureOpen();
    const k = bytesOf(key);
    let cur = this.#rootPage;
    let visited: Set<i64> = new Set();
    let depth: i64 = 0;
    while (true) {
      if (depth > MAX_BTREE_DEPTH) {
        throw new StoreError("B-tree exceeds maximum depth during lookup");
      }
      if (visited.has(cur)) {
        throw new StoreError(`B-tree cycle detected on page ${cur}`);
      }
      visited.add(cur);
      depth += 1;
      const raw = this.#readRawPage(cur);
      if (raw[0] === PAGE_LEAF) {
        const leaf = decodeLeafPage(raw);
        const found = findLeafIndex(leaf.cells, k);
        if (!found.found) return null;
        return this.#readCellValue(leaf.cells[found.index as usize]!);
      }
      const interior = decodeInteriorPage(raw);
      const childIdx = findChildIndex(interior.keys, k);
      cur = interior.children[childIdx as usize]!;
    }
    return null;
  }

  getText(
    this: Ref<this>,
    key: string | u8[],
  ): string | null throws StoreError | IoError {
    const v = this.get(key);
    if (v === null) return null;
    return decodeUtf8(v);
  }

  has(this: Ref<this>, key: string | u8[]): boolean throws StoreError | IoError {
    return this.get(key) !== null;
  }

  set(
    this: Mut<this>,
    key: string | u8[],
    value: string | u8[],
  ): void throws StoreError | IoError {
    this.#ensureWritable();
    const k = bytesOf(key);
    if ((k.length as i64) > this.#maxKeyBytes) {
      throw new StoreError(
        `key too large (${k.length} bytes, max ${this.#maxKeyBytes})`,
      );
    }
    const v = bytesOf(value);

    const implicit = !this.#inTx;
    if (implicit) this.begin();
    try {
      const res = this.#insertRecursive(this.#rootPage, k, v);
      if (res.insertedNew) {
        this.#entryCount += 1;
      }
      if (res.didSplit) {
        const newRoot = this.#allocatePage();
        const rootNode = new InteriorPage(
          [res.sepKey],
          [this.#rootPage, res.rightPage],
        );
        this.#writeDirtyPage(
          newRoot,
          encodeInteriorPage(rootNode, this.#pageSize),
        );
        this.#rootPage = newRoot;
      }
      if (implicit) this.commit();
    } catch (e) {
      if (implicit && this.#inTx) {
        try {
          this.rollback();
        } catch (_rb) {}
      }
      throw e;
    }
  }

  put(
    this: Mut<this>,
    key: string | u8[],
    value: string | u8[],
  ): void throws StoreError | IoError {
    this.set(key, value);
  }

  #insertRecursive(
    this: Mut<this>,
    pageNo: i64,
    key: u8[],
    val: Ref<u8[]>,
  ): SplitResult throws StoreError | IoError {
    const raw = this.#readRawPage(pageNo);
    if (raw[0] === PAGE_LEAF) {
      let leaf = decodeLeafPage(raw);
      const pos = findLeafIndex(leaf.cells, key);
      let insertedNew = false;
      if (pos.found) {
        const oldFlags = leaf.cells[pos.index as usize]!.flags;
        const oldOv = leaf.cells[pos.index as usize]!.overflowPage;
        if (oldFlags === CELL_FLAG_OVERFLOW) {
          this.#freeOverflowChain(oldOv);
        }
        leaf.cells[pos.index as usize] = this.#makeCell(key, val);
      } else {
        const cell = this.#makeCell(key, val);
        let nextCells: LeafCell[] = [];
        for (let i: i64 = 0; i < pos.index; i++) {
          nextCells.push(leaf.cells[i as usize]!.clone());
        }
        nextCells.push(cell);
        for (let i: i64 = pos.index; i < (leaf.cells.length as i64); i++) {
          nextCells.push(leaf.cells[i as usize]!.clone());
        }
        leaf.cells = nextCells;
        insertedNew = true;
      }

      if (leaf.serializedSize() <= this.#pageSize) {
        this.#writeDirtyPage(pageNo, encodeLeafPage(leaf, this.#pageSize));
        return new SplitResult(false, [], 0, insertedNew);
      }

      // Split leaf by cumulative byte size so BOTH halves fit within pageSize.
      const totalPayloadBytes = leaf.serializedSize() - PAGE_HEADER_SIZE;
      const n = leaf.cells.length as i64;
      let leftPayload: i64 = 0;
      let bestMid: i64 = -1;
      let bestDiff: i64 = totalPayloadBytes + this.#pageSize;
      for (let i: i64 = 0; i < n - 1; i++) {
        leftPayload += leaf.cells[i as usize]!.byteSize();
        const rightPayload = totalPayloadBytes - leftPayload;
        const leftBytes = PAGE_HEADER_SIZE + leftPayload;
        const rightBytes = PAGE_HEADER_SIZE + rightPayload;
        if (leftBytes <= this.#pageSize && rightBytes <= this.#pageSize) {
          const diff =
            leftBytes >= rightBytes
              ? leftBytes - rightBytes
              : rightBytes - leftBytes;
          if (diff < bestDiff) {
            bestDiff = diff;
            bestMid = i + 1;
          }
        }
      }
      if (bestMid < 1) {
        throw new StoreError(
          "leaf page cannot be split into two pages within pageSize",
        );
      }
      const mid = bestMid;

      let leftCells: LeafCell[] = [];
      let rightCells: LeafCell[] = [];
      for (let i: i64 = 0; i < mid; i++) {
        leftCells.push(leaf.cells[i as usize]!.clone());
      }
      for (let i: i64 = mid; i < n; i++) {
        rightCells.push(leaf.cells[i as usize]!.clone());
      }

      const leftLeaf = new LeafPage(leftCells);
      const rightLeaf = new LeafPage(rightCells);
      const sepKey = rightLeaf.cells[0]!.key.slice();
      const rightPage = this.#allocatePage();

      this.#writeDirtyPage(pageNo, encodeLeafPage(leftLeaf, this.#pageSize));
      this.#writeDirtyPage(
        rightPage,
        encodeLeafPage(rightLeaf, this.#pageSize),
      );
      return new SplitResult(true, sepKey, rightPage, insertedNew);
    }

    let node = decodeInteriorPage(raw);
    const childIdx = findChildIndex(node.keys, key);
    const childPage = node.children[childIdx as usize]!;
    const childRes = this.#insertRecursive(childPage, key, val);
    if (!childRes.didSplit) {
      return new SplitResult(false, [], 0, childRes.insertedNew);
    }

    // Insert separator key and rightPage into interior node.
    const nKeys = node.keys.length as i64;
    let nextKeys: u8[][] = [];
    for (let i: i64 = 0; i < childIdx; i++) {
      nextKeys.push(node.keys[i as usize]!.slice());
    }
    nextKeys.push(childRes.sepKey);
    for (let i: i64 = childIdx; i < nKeys; i++) {
      nextKeys.push(node.keys[i as usize]!.slice());
    }

    let nextChildren: i64[] = [];
    for (let i: i64 = 0; i <= childIdx; i++) {
      nextChildren.push(node.children[i as usize]!);
    }
    nextChildren.push(childRes.rightPage);
    for (let i: i64 = childIdx + 1; i <= nKeys; i++) {
      nextChildren.push(node.children[i as usize]!);
    }

    node.keys = nextKeys;
    node.children = nextChildren;

    if (node.serializedSize() <= this.#pageSize) {
      this.#writeDirtyPage(pageNo, encodeInteriorPage(node, this.#pageSize));
      return new SplitResult(false, [], 0, childRes.insertedNew);
    }

    // Split interior node by cumulative byte size so BOTH halves fit within pageSize.
    const totalKeys = node.keys.length as i64;
    const totalKeyBytes = node.serializedSize() - PAGE_HEADER_SIZE;
    let leftKeyBytes: i64 = 0;
    let bestMid: i64 = -1;
    let bestDiff: i64 = totalKeyBytes + this.#pageSize;
    const maxCandidate = totalKeys > 2 ? totalKeys - 2 : totalKeys - 1;
    for (let i: i64 = 0; i < totalKeys; i++) {
      const entryBytes = 6 + (node.keys[i as usize]!.length as i64);
      if (i >= 1 && i <= maxCandidate) {
        const rightKeyBytes = totalKeyBytes - leftKeyBytes - entryBytes;
        const leftBytes = PAGE_HEADER_SIZE + leftKeyBytes;
        const rightBytes = PAGE_HEADER_SIZE + rightKeyBytes;
        if (leftBytes <= this.#pageSize && rightBytes <= this.#pageSize) {
          const diff =
            leftBytes >= rightBytes
              ? leftBytes - rightBytes
              : rightBytes - leftBytes;
          if (diff < bestDiff) {
            bestDiff = diff;
            bestMid = i;
          }
        }
      }
      leftKeyBytes += entryBytes;
    }
    if (bestMid < 1) {
      throw new StoreError(
        "interior page cannot be split into two pages within pageSize",
      );
    }
    const mid = bestMid;

    const promotedKey = node.keys[mid as usize]!.slice();
    let leftKeys: u8[][] = [];
    let leftChildren: i64[] = [];
    for (let i: i64 = 0; i < mid; i++) {
      leftKeys.push(node.keys[i as usize]!.slice());
      leftChildren.push(node.children[i as usize]!);
    }
    leftChildren.push(node.children[mid as usize]!);

    let rightKeys: u8[][] = [];
    let rightChildren: i64[] = [];
    for (let i: i64 = mid + 1; i < totalKeys; i++) {
      rightKeys.push(node.keys[i as usize]!.slice());
      rightChildren.push(node.children[i as usize]!);
    }
    rightChildren.push(node.children[totalKeys as usize]!);

    const leftNode = new InteriorPage(leftKeys, leftChildren);
    const rightNode = new InteriorPage(rightKeys, rightChildren);
    const rightPage = this.#allocatePage();

    this.#writeDirtyPage(pageNo, encodeInteriorPage(leftNode, this.#pageSize));
    this.#writeDirtyPage(
      rightPage,
      encodeInteriorPage(rightNode, this.#pageSize),
    );
    return new SplitResult(true, promotedKey, rightPage, childRes.insertedNew);
  }

  delete(
    this: Mut<this>,
    key: string | u8[],
  ): boolean throws StoreError | IoError {
    this.#ensureWritable();
    const k = bytesOf(key);

    const implicit = !this.#inTx;
    if (implicit) this.begin();
    try {
      const res = this.#deleteRecursive(this.#rootPage, k, true);
      if (res.deleted) {
        if (this.#entryCount > 0) this.#entryCount -= 1;
        // Collapse root if it is an interior page with zero separator keys.
        const rootRaw = this.#readRawPage(this.#rootPage);
        if (rootRaw[0] === PAGE_INTERIOR) {
          const rootNode = decodeInteriorPage(rootRaw);
          if (rootNode.keys.length === 0) {
            const oldRoot = this.#rootPage;
            this.#rootPage = rootNode.children[0]!;
            this.#freePage(oldRoot);
          }
        }
      }
      if (implicit) this.commit();
      return res.deleted;
    } catch (e) {
      if (implicit && this.#inTx) {
        try {
          this.rollback();
        } catch (_rb) {}
      }
      throw e;
    }
  }

  #deleteRecursive(
    this: Mut<this>,
    pageNo: i64,
    key: Ref<u8[]>,
    isRoot: boolean,
  ): DeleteResult throws StoreError | IoError {
    const raw = this.#readRawPage(pageNo);
    if (raw[0] === PAGE_LEAF) {
      let leaf = decodeLeafPage(raw);
      const pos = findLeafIndex(leaf.cells, key);
      if (!pos.found) {
        return new DeleteResult(false, false);
      }
      const victimFlags = leaf.cells[pos.index as usize]!.flags;
      const victimOv = leaf.cells[pos.index as usize]!.overflowPage;
      if (victimFlags === CELL_FLAG_OVERFLOW) {
        this.#freeOverflowChain(victimOv);
      }
      let nextCells: LeafCell[] = [];
      for (let i: i64 = 0; i < (leaf.cells.length as i64); i++) {
        if (i !== pos.index) {
          nextCells.push(leaf.cells[i as usize]!.clone());
        }
      }
      leaf.cells = nextCells;
      this.#writeDirtyPage(pageNo, encodeLeafPage(leaf, this.#pageSize));
      const underfull =
        !isRoot &&
        (leaf.cells.length === 0 || leaf.serializedSize() < this.#minPageBytes);
      return new DeleteResult(true, underfull);
    }

    let node = decodeInteriorPage(raw);
    const childIdx = findChildIndex(node.keys, key);
    const childPage = node.children[childIdx as usize]!;
    const childRes = this.#deleteRecursive(childPage, key, false);
    if (!childRes.deleted) {
      return new DeleteResult(false, false);
    }

    if (childRes.underfull) {
      this.#rebalanceChild(node, childIdx);
      this.#writeDirtyPage(pageNo, encodeInteriorPage(node, this.#pageSize));
    }

    const underfull =
      !isRoot &&
      (node.keys.length === 0 || node.serializedSize() < this.#minPageBytes);
    return new DeleteResult(true, underfull);
  }

  #rebalanceChild(
    this: Mut<this>,
    parent: Mut<InteriorPage>,
    childIdx: i64,
  ): void throws StoreError | IoError {
    const childPageNo = parent.children[childIdx as usize]!;
    const childRaw = this.#readRawPage(childPageNo);
    const isLeaf = childRaw[0] === PAGE_LEAF;

    if (isLeaf) {
      let child = decodeLeafPage(childRaw);

      // 1. Try borrowing from left leaf sibling.
      if (childIdx > 0) {
        const leftPageNo = parent.children[(childIdx - 1) as usize]!;
        let left = decodeLeafPage(this.#readRawPage(leftPageNo));
        if (left.cells.length > 1) {
          const donorSize = left.cells[left.cells.length - 1]!.byteSize();
          if (
            left.serializedSize() - donorSize >= this.#minPageBytes &&
            child.serializedSize() + donorSize <= this.#pageSize
          ) {
            const donor = left.cells.pop()!;
            let nextChild: LeafCell[] = [donor];
            for (let i: usize = 0; i < child.cells.length; i++) {
              nextChild.push(child.cells[i]!.clone());
            }
            child.cells = nextChild;
            parent.keys[(childIdx - 1) as usize] = child.cells[0]!.key.slice();
            this.#writeDirtyPage(
              leftPageNo,
              encodeLeafPage(left, this.#pageSize),
            );
            this.#writeDirtyPage(
              childPageNo,
              encodeLeafPage(child, this.#pageSize),
            );
            return;
          }
        }
      }

      // 2. Try borrowing from right leaf sibling.
      if (childIdx < (parent.children.length as i64) - 1) {
        const rightPageNo = parent.children[(childIdx + 1) as usize]!;
        let right = decodeLeafPage(this.#readRawPage(rightPageNo));
        if (right.cells.length > 1) {
          const donorSize = right.cells[0]!.byteSize();
          if (
            right.serializedSize() - donorSize >= this.#minPageBytes &&
            child.serializedSize() + donorSize <= this.#pageSize
          ) {
            child.cells.push(right.cells[0]!.clone());
            let nextRight: LeafCell[] = [];
            for (let i: usize = 1; i < right.cells.length; i++) {
              nextRight.push(right.cells[i]!.clone());
            }
            right.cells = nextRight;
            parent.keys[childIdx as usize] = right.cells[0]!.key.slice();
            this.#writeDirtyPage(
              childPageNo,
              encodeLeafPage(child, this.#pageSize),
            );
            this.#writeDirtyPage(
              rightPageNo,
              encodeLeafPage(right, this.#pageSize),
            );
            return;
          }
        }
      }

      // 3. Try merging into left leaf sibling.
      if (childIdx > 0) {
        const leftPageNo = parent.children[(childIdx - 1) as usize]!;
        let left = decodeLeafPage(this.#readRawPage(leftPageNo));
        const mergedSize =
          left.serializedSize() + child.serializedSize() - PAGE_HEADER_SIZE;
        if (mergedSize <= this.#pageSize) {
          for (let i: usize = 0; i < child.cells.length; i++) {
            left.cells.push(child.cells[i]!.clone());
          }
          this.#writeDirtyPage(
            leftPageNo,
            encodeLeafPage(left, this.#pageSize),
          );
          this.#freePage(childPageNo);
          this.#removeParentSlot(parent, childIdx - 1, childIdx);
          return;
        }
      }

      // 4. Try merging right leaf sibling into child.
      if (childIdx < (parent.children.length as i64) - 1) {
        const rightPageNo = parent.children[(childIdx + 1) as usize]!;
        let right = decodeLeafPage(this.#readRawPage(rightPageNo));
        const mergedSize =
          child.serializedSize() + right.serializedSize() - PAGE_HEADER_SIZE;
        if (mergedSize <= this.#pageSize) {
          for (let i: usize = 0; i < right.cells.length; i++) {
            child.cells.push(right.cells[i]!.clone());
          }
          this.#writeDirtyPage(
            childPageNo,
            encodeLeafPage(child, this.#pageSize),
          );
          this.#freePage(rightPageNo);
          this.#removeParentSlot(parent, childIdx, childIdx + 1);
          return;
        }
      }
      return;
    }

    // Interior child rebalancing
    let child = decodeInteriorPage(childRaw);

    // 1. Try borrowing from left interior sibling.
    if (childIdx > 0) {
      const leftPageNo = parent.children[(childIdx - 1) as usize]!;
      let left = decodeInteriorPage(this.#readRawPage(leftPageNo));
      if (left.keys.length > 1) {
        const sepFromParent = parent.keys[(childIdx - 1) as usize]!.slice();
        const donorKeyLen = left.keys[left.keys.length - 1]!.length as i64;
        if (
          left.serializedSize() - (6 + donorKeyLen) >=
            this.#minPageBytes &&
          child.serializedSize() + (6 + (sepFromParent.length as i64)) <=
            this.#pageSize
        ) {
          const donorKey = left.keys.pop()!;
          const donorChild = left.children.pop()!;
          let nextKeys: u8[][] = [sepFromParent];
          for (let i: usize = 0; i < child.keys.length; i++) {
            nextKeys.push(child.keys[i]!.slice());
          }
          let nextChildren: i64[] = [donorChild];
          for (let i: usize = 0; i < child.children.length; i++) {
            nextChildren.push(child.children[i]!);
          }
          child.keys = nextKeys;
          child.children = nextChildren;
          parent.keys[(childIdx - 1) as usize] = donorKey;
          this.#writeDirtyPage(
            leftPageNo,
            encodeInteriorPage(left, this.#pageSize),
          );
          this.#writeDirtyPage(
            childPageNo,
            encodeInteriorPage(child, this.#pageSize),
          );
          return;
        }
      }
    }

    // 2. Try borrowing from right interior sibling.
    if (childIdx < (parent.children.length as i64) - 1) {
      const rightPageNo = parent.children[(childIdx + 1) as usize]!;
      let right = decodeInteriorPage(this.#readRawPage(rightPageNo));
      if (right.keys.length > 1) {
        const sepFromParent = parent.keys[childIdx as usize]!.slice();
        const donorKey = right.keys[0]!.slice();
        const donorChild = right.children[0]!;
        if (
          right.serializedSize() - (6 + (donorKey.length as i64)) >=
            this.#minPageBytes &&
          child.serializedSize() + (6 + (sepFromParent.length as i64)) <=
            this.#pageSize
        ) {
          child.keys.push(sepFromParent);
          child.children.push(donorChild);
          let nextKeys: u8[][] = [];
          for (let i: usize = 1; i < right.keys.length; i++) {
            nextKeys.push(right.keys[i]!.slice());
          }
          let nextChildren: i64[] = [];
          for (let i: usize = 1; i < right.children.length; i++) {
            nextChildren.push(right.children[i]!);
          }
          right.keys = nextKeys;
          right.children = nextChildren;
          parent.keys[childIdx as usize] = donorKey;
          this.#writeDirtyPage(
            childPageNo,
            encodeInteriorPage(child, this.#pageSize),
          );
          this.#writeDirtyPage(
            rightPageNo,
            encodeInteriorPage(right, this.#pageSize),
          );
          return;
        }
      }
    }

    // 3. Try merging into left interior sibling.
    if (childIdx > 0) {
      const leftPageNo = parent.children[(childIdx - 1) as usize]!;
      let left = decodeInteriorPage(this.#readRawPage(leftPageNo));
      const sep = parent.keys[(childIdx - 1) as usize]!.slice();
      const mergedSize =
        left.serializedSize() +
        child.serializedSize() -
        PAGE_HEADER_SIZE +
        6 +
        (sep.length as i64);
      if (mergedSize <= this.#pageSize) {
        left.keys.push(sep);
        for (let i: usize = 0; i < child.keys.length; i++) {
          left.keys.push(child.keys[i]!.slice());
        }
        for (let i: usize = 0; i < child.children.length; i++) {
          left.children.push(child.children[i]!);
        }
        this.#writeDirtyPage(
          leftPageNo,
          encodeInteriorPage(left, this.#pageSize),
        );
        this.#freePage(childPageNo);
        this.#removeParentSlot(parent, childIdx - 1, childIdx);
        return;
      }
    }

    // 4. Try merging right interior sibling into child.
    if (childIdx < (parent.children.length as i64) - 1) {
      const rightPageNo = parent.children[(childIdx + 1) as usize]!;
      let right = decodeInteriorPage(this.#readRawPage(rightPageNo));
      const sep = parent.keys[childIdx as usize]!.slice();
      const mergedSize =
        child.serializedSize() +
        right.serializedSize() -
        PAGE_HEADER_SIZE +
        6 +
        (sep.length as i64);
      if (mergedSize <= this.#pageSize) {
        child.keys.push(sep);
        for (let i: usize = 0; i < right.keys.length; i++) {
          child.keys.push(right.keys[i]!.slice());
        }
        for (let i: usize = 0; i < right.children.length; i++) {
          child.children.push(right.children[i]!);
        }
        this.#writeDirtyPage(
          childPageNo,
          encodeInteriorPage(child, this.#pageSize),
        );
        this.#freePage(rightPageNo);
        this.#removeParentSlot(parent, childIdx, childIdx + 1);
      }
    }
  }

  #removeParentSlot(
    this: Ref<this>,
    parent: Mut<InteriorPage>,
    keyIdx: i64,
    childIdx: i64,
  ): void {
    let nextKeys: u8[][] = [];
    for (let i: i64 = 0; i < (parent.keys.length as i64); i++) {
      if (i !== keyIdx) nextKeys.push(parent.keys[i as usize]!.slice());
    }
    let nextChildren: i64[] = [];
    for (let i: i64 = 0; i < (parent.children.length as i64); i++) {
      if (i !== childIdx) nextChildren.push(parent.children[i as usize]!);
    }
    parent.keys = nextKeys;
    parent.children = nextChildren;
  }

  scan(
    this: Ref<this>,
    options: ScanOptions = {},
  ): StoreEntry[] throws StoreError | IoError {
    this.#ensureOpen();
    const hasStart = options.start !== undefined;
    const startKey: u8[] =
      options.start !== undefined ? bytesOf(options.start) : [];
    const hasEnd = options.end !== undefined;
    const endKey: u8[] = options.end !== undefined ? bytesOf(options.end) : [];
    const hasPrefix = options.prefix !== undefined;
    const prefixKey: u8[] =
      options.prefix !== undefined ? bytesOf(options.prefix) : [];
    const reverse = options.reverse ?? false;
    const limit = options.limit ?? -1;

    let out: StoreEntry[] = [];
    if (limit === 0) return out;
    let visited: Set<i64> = new Set();

    this.#scanRecursive(
      this.#rootPage,
      hasStart,
      startKey,
      hasEnd,
      endKey,
      hasPrefix,
      prefixKey,
      reverse,
      limit,
      0,
      visited,
      out,
    );
    return out;
  }

  scanText(
    this: Ref<this>,
    options: ScanOptions = {},
  ): TextStoreEntry[] throws StoreError | IoError {
    const entries = this.scan(options);
    let out: TextStoreEntry[] = [];
    for (let i: usize = 0; i < entries.length; i++) {
      const e: Ref<StoreEntry> = entries[i]!;
      out.push({ key: decodeUtf8(e.key), value: decodeUtf8(e.value) });
    }
    return out;
  }

  #scanRecursive(
    this: Ref<this>,
    pageNo: i64,
    hasStart: boolean,
    startKey: Ref<u8[]>,
    hasEnd: boolean,
    endKey: Ref<u8[]>,
    hasPrefix: boolean,
    prefixKey: Ref<u8[]>,
    reverse: boolean,
    limit: i64,
    depth: i64,
    visited: Mut<Set<i64>>,
    out: Mut<StoreEntry[]>,
  ): void throws StoreError | IoError {
    if (limit > 0 && (out.length as i64) >= limit) return;
    if (depth > MAX_BTREE_DEPTH) {
      throw new StoreError("B-tree exceeds maximum depth during scan");
    }
    if (visited.has(pageNo)) {
      throw new StoreError(`B-tree cycle detected on page ${pageNo}`);
    }
    visited.add(pageNo);

    const raw = this.#readRawPage(pageNo);
    if (raw[0] === PAGE_LEAF) {
      const leaf = decodeLeafPage(raw);
      const n = leaf.cells.length as i64;
      if (!reverse) {
        for (let i: i64 = 0; i < n; i++) {
          if (limit > 0 && (out.length as i64) >= limit) return;
          const cell: Ref<LeafCell> = leaf.cells[i as usize]!;
          if (hasStart && compareBytes(cell.key, startKey) < 0) continue;
          if (hasEnd && compareBytes(cell.key, endKey) >= 0) return;
          if (hasPrefix) {
            if (!hasPrefixBytes(cell.key, prefixKey)) {
              if (compareBytes(cell.key, prefixKey) > 0) return;
              continue;
            }
          }
          out.push({
            key: cell.key.slice(),
            value: this.#readCellValue(cell),
          });
        }
      } else {
        for (let i: i64 = n - 1; i >= 0; i--) {
          if (limit > 0 && (out.length as i64) >= limit) return;
          const cell: Ref<LeafCell> = leaf.cells[i as usize]!;
          if (hasEnd && compareBytes(cell.key, endKey) >= 0) continue;
          if (hasStart && compareBytes(cell.key, startKey) < 0) return;
          if (hasPrefix) {
            if (!hasPrefixBytes(cell.key, prefixKey)) {
              if (compareBytes(cell.key, prefixKey) < 0) return;
              continue;
            }
          }
          out.push({
            key: cell.key.slice(),
            value: this.#readCellValue(cell),
          });
        }
      }
      return;
    }

    const node = decodeInteriorPage(raw);
    const nChildren = node.children.length as i64;
    if (!reverse) {
      let startIdx: i64 = 0;
      if (hasStart) {
        startIdx = findChildIndex(node.keys, startKey);
      } else if (hasPrefix && (prefixKey.length as i64) > 0) {
        startIdx = findChildIndex(node.keys, prefixKey);
      }
      for (let i: i64 = startIdx; i < nChildren; i++) {
        if (limit > 0 && (out.length as i64) >= limit) return;
        if (i > 0) {
          const lowerBound: Ref<u8[]> = node.keys[(i - 1) as usize]!;
          if (hasEnd && compareBytes(lowerBound, endKey) >= 0) return;
          if (
            hasPrefix &&
            !hasPrefixBytes(lowerBound, prefixKey) &&
            compareBytes(lowerBound, prefixKey) > 0
          ) {
            return;
          }
        }
        this.#scanRecursive(
          node.children[i as usize]!,
          hasStart,
          startKey,
          hasEnd,
          endKey,
          hasPrefix,
          prefixKey,
          reverse,
          limit,
          depth + 1,
          visited,
          out,
        );
      }
    } else {
      let startIdx = nChildren - 1;
      if (hasEnd) {
        startIdx = findChildIndex(node.keys, endKey);
      }
      for (let i: i64 = startIdx; i >= 0; i--) {
        if (limit > 0 && (out.length as i64) >= limit) return;
        if (i < nChildren - 1) {
          const upperBound: Ref<u8[]> = node.keys[i as usize]!;
          if (hasStart && compareBytes(upperBound, startKey) < 0) return;
          if (
            hasPrefix &&
            !hasPrefixBytes(upperBound, prefixKey) &&
            compareBytes(upperBound, prefixKey) < 0
          ) {
            return;
          }
        }
        this.#scanRecursive(
          node.children[i as usize]!,
          hasStart,
          startKey,
          hasEnd,
          endKey,
          hasPrefix,
          prefixKey,
          reverse,
          limit,
          depth + 1,
          visited,
          out,
        );
      }
    }
  }

  // ==========================================================================
  // Introspection & Lifecycle
  // ==========================================================================

  path(this: Ref<this>): string {
    return this.#path.clone();
  }

  walPath(this: Ref<this>): string {
    return this.#walPath.clone();
  }

  count(this: Ref<this>): i64 {
    return this.#entryCount;
  }

  pageSize(this: Ref<this>): i64 {
    return this.#pageSize;
  }

  pageCount(this: Ref<this>): i64 {
    return this.#totalPages;
  }

  freelistCount(this: Ref<this>): i64 {
    return this.#freelistCount;
  }

  walFrameCount(this: Ref<this>): i64 {
    return this.#walFrameCount;
  }

  treeHeight(this: Ref<this>): i64 throws StoreError | IoError {
    this.#ensureOpen();
    let h: i64 = 1;
    let cur = this.#rootPage;
    let visited: Set<i64> = new Set();
    while (true) {
      if (h > MAX_BTREE_DEPTH) {
        throw new StoreError("B-tree exceeds maximum depth");
      }
      if (visited.has(cur)) {
        throw new StoreError(`B-tree cycle detected on page ${cur}`);
      }
      visited.add(cur);
      const raw = this.#readRawPage(cur);
      if (raw[0] === PAGE_LEAF) return h;
      const node = decodeInteriorPage(raw);
      cur = node.children[0]!;
      h += 1;
    }
    return h;
  }

  close(this: Mut<this>): void {
    if (this.#closed) return;
    if (this.#inTx) {
      try {
        this.rollback();
      } catch (_e) {}
    }
    this.#dirtyPages.clear();
    this.#walPages.clear();
    this.#closeFdsQuietly();
  }
}

// ============================================================================
// Layer 2: Read-Only SQLite3 Database + WAL Reader
// ============================================================================

export type SqliteHeader = {
  pageSize: i64;
  writeVersion: i64;
  readVersion: i64;
  reservedBytes: i64;
  usableSize: i64;
  fileChangeCounter: u64;
  pageCount: i64;
  freelistTrunk: i64;
  freelistCount: i64;
  schemaCookie: u64;
  schemaFormat: i64;
  textEncoding: i64;
  userVersion: u64;
  applicationId: u64;
};

export type SqliteValueKind = "null" | "integer" | "real" | "text" | "blob";

export class SqliteValue {
  kind: SqliteValueKind;
  intValue: i64;
  realValue: f64;
  textValue: string;
  blobValue: u8[];

  private constructor(
    kind: SqliteValueKind,
    intValue: i64,
    realValue: f64,
    textValue: string,
    blobValue: u8[],
  ) {
    this.kind = kind;
    this.intValue = intValue;
    this.realValue = realValue;
    this.textValue = textValue;
    this.blobValue = blobValue;
  }

  static nullValue(): SqliteValue {
    return new SqliteValue("null", 0, 0.0, "", []);
  }

  static integer(v: i64): SqliteValue {
    return new SqliteValue("integer", v, 0.0, "", []);
  }

  static real(v: f64): SqliteValue {
    return new SqliteValue("real", 0, v, "", []);
  }

  static text(v: string): SqliteValue {
    return new SqliteValue("text", 0, 0.0, v, []);
  }

  static blob(v: u8[]): SqliteValue {
    return new SqliteValue("blob", 0, 0.0, "", v);
  }
}

export type SqliteSchemaEntry = {
  entryType: string;
  name: string;
  tblName: string;
  rootPage: i64;
  sql: string;
};

export type SqliteRow = {
  rowid: i64;
  values: SqliteValue[];
};

type ColumnMeta = {
  isIntegerPrimaryKey: boolean;
  isRealAffinity: boolean;
};

export function parseSqliteHeader(page1: Ref<u8[]>): SqliteHeader throws StoreError {
  if ((page1.length as i64) < 100) {
    throw new StoreError("SQLite database header truncated (< 100 bytes)");
  }
  for (let i: i64 = 0; i < 16; i++) {
    if (page1[i as usize] !== (SQLITE_HEADER_MAGIC.charCodeAt(i as usize) as u8)) {
      throw new StoreError("invalid SQLite3 header magic");
    }
  }
  const rawPs = readU16BE(page1, 16);
  const pageSize = rawPs === 1 ? 65536 : rawPs;
  if (!isValidPageSize(pageSize)) {
    throw new StoreError(`invalid SQLite page size: ${pageSize}`);
  }
  const writeVersion = page1[18] as i64;
  const readVersion = page1[19] as i64;
  const reservedBytes = page1[20] as i64;
  const usableSize = pageSize - reservedBytes;
  if (usableSize < 480) {
    throw new StoreError(`invalid SQLite usable page size: ${usableSize}`);
  }
  return {
    pageSize,
    writeVersion,
    readVersion,
    reservedBytes,
    usableSize,
    fileChangeCounter: readU32BE(page1, 24),
    pageCount: readU32BE(page1, 28) as i64,
    freelistTrunk: readU32BE(page1, 32) as i64,
    freelistCount: readU32BE(page1, 36) as i64,
    schemaCookie: readU32BE(page1, 40),
    schemaFormat: readU32BE(page1, 44) as i64,
    textEncoding: readU32BE(page1, 56) as i64,
    userVersion: readU32BE(page1, 60),
    applicationId: readU32BE(page1, 68),
  };
}

function decodeSqliteRecord(payload: Ref<u8[]>): SqliteValue[] throws StoreError {
  const limit = payload.length as i64;
  if (limit === 0) return [];
  const hdrRes = readVarint(payload, 0);
  const headerEnd = hdrRes.value;
  if (headerEnd < hdrRes.nextOffset || headerEnd > limit) {
    throw new StoreError("corrupted SQLite record header length");
  }

  let serialTypes: i64[] = [];
  let hPos = hdrRes.nextOffset;
  while (hPos < headerEnd) {
    const stRes = readVarint(payload, hPos);
    serialTypes.push(stRes.value);
    hPos = stRes.nextOffset;
  }

  let values: SqliteValue[] = [];
  let bodyPos = headerEnd;
  for (let i: usize = 0; i < serialTypes.length; i++) {
    const st = serialTypes[i]!;
    if (st === 0) {
      values.push(SqliteValue.nullValue());
    } else if (st === 1) {
      if (bodyPos + 1 > limit) {
        throw new StoreError("corrupted SQLite record: truncated 1-byte int");
      }
      values.push(SqliteValue.integer(readSignedBE(payload, bodyPos, 1)));
      bodyPos += 1;
    } else if (st === 2) {
      if (bodyPos + 2 > limit) {
        throw new StoreError("corrupted SQLite record: truncated 2-byte int");
      }
      values.push(SqliteValue.integer(readSignedBE(payload, bodyPos, 2)));
      bodyPos += 2;
    } else if (st === 3) {
      if (bodyPos + 3 > limit) {
        throw new StoreError("corrupted SQLite record: truncated 3-byte int");
      }
      values.push(SqliteValue.integer(readSignedBE(payload, bodyPos, 3)));
      bodyPos += 3;
    } else if (st === 4) {
      if (bodyPos + 4 > limit) {
        throw new StoreError("corrupted SQLite record: truncated 4-byte int");
      }
      values.push(SqliteValue.integer(readSignedBE(payload, bodyPos, 4)));
      bodyPos += 4;
    } else if (st === 5) {
      if (bodyPos + 6 > limit) {
        throw new StoreError("corrupted SQLite record: truncated 6-byte int");
      }
      values.push(SqliteValue.integer(readSignedBE(payload, bodyPos, 6)));
      bodyPos += 6;
    } else if (st === 6) {
      if (bodyPos + 8 > limit) {
        throw new StoreError("corrupted SQLite record: truncated 8-byte int");
      }
      values.push(SqliteValue.integer(readSignedBE(payload, bodyPos, 8)));
      bodyPos += 8;
    } else if (st === 7) {
      if (bodyPos + 8 > limit) {
        throw new StoreError("corrupted SQLite record: truncated float64");
      }
      values.push(SqliteValue.real(readF64BE(payload, bodyPos)));
      bodyPos += 8;
    } else if (st === 8) {
      values.push(SqliteValue.integer(0));
    } else if (st === 9) {
      values.push(SqliteValue.integer(1));
    } else if (st >= 12 && (st & 1) === 0) {
      const n = (st - 12) / 2;
      if (n < 0 || n > limit - bodyPos) {
        throw new StoreError("corrupted SQLite record: truncated blob");
      }
      values.push(SqliteValue.blob(sliceCopy(payload, bodyPos, n)));
      bodyPos += n;
    } else if (st >= 13 && (st & 1) === 1) {
      const n = (st - 13) / 2;
      if (n < 0 || n > limit - bodyPos) {
        throw new StoreError("corrupted SQLite record: truncated text");
      }
      const slice = sliceCopy(payload, bodyPos, n);
      values.push(SqliteValue.text(decodeUtf8(slice)));
      bodyPos += n;
    } else {
      throw new StoreError(`unsupported SQLite serial type ${st}`);
    }
  }
  return values;
}

// Parses column declarations inside a CREATE TABLE (...) statement to identify
// INTEGER PRIMARY KEY (rowid alias) and REAL affinity columns.
function parseTableColumnMeta(sql: string): ColumnMeta[] {
  const openIdx = sql.indexOf("(");
  const closeIdx = sql.lastIndexOf(")");
  if (openIdx < 0 || closeIdx <= openIdx) return [];
  const inner = sql.slice(openIdx + 1, closeIdx);

  // Split by top-level commas (respecting parentheses and single/double quotes).
  let parts: string[] = [];
  let depth: i64 = 0;
  let inSingle = false;
  let inDouble = false;
  let start: i64 = 0;
  const n = inner.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const ch = inner.charAt(i);
    if (inSingle) {
      if (ch === "'") inSingle = false;
    } else if (inDouble) {
      if (ch === '"') inDouble = false;
    } else if (ch === "'") {
      inSingle = true;
    } else if (ch === '"') {
      inDouble = true;
    } else if (ch === "(") {
      depth += 1;
    } else if (ch === ")") {
      if (depth > 0) depth -= 1;
    } else if (ch === "," && depth === 0) {
      parts.push(inner.slice(start, i).trim());
      start = i + 1;
    }
  }
  const tail = inner.slice(start).trim();
  if (tail.length > 0) parts.push(tail);

  let cols: ColumnMeta[] = [];
  for (let i: usize = 0; i < parts.length; i++) {
    const def = parts[i]!.clone();
    const upper = def.toUpperCase();
    // Skip table-level constraints.
    if (
      upper.startsWith("PRIMARY KEY") ||
      upper.startsWith("FOREIGN KEY") ||
      upper.startsWith("UNIQUE") ||
      upper.startsWith("CHECK") ||
      upper.startsWith("CONSTRAINT")
    ) {
      continue;
    }

    // Strip leading column name (quoted or bare identifier) to inspect declared type.
    let rest = def.trim();
    if (rest.startsWith('"') || rest.startsWith("`") || rest.startsWith("[")) {
      const endCh = rest.startsWith("[") ? "]" : rest.charAt(0);
      const endQ = rest.indexOf(endCh, 1);
      rest = endQ >= 0 ? rest.slice(endQ + 1).trim() : "";
    } else {
      const sp = rest.indexOf(" ");
      rest = sp >= 0 ? rest.slice(sp + 1).trim() : "";
    }
    const restUpper = rest.toUpperCase();
    const isIpk =
      restUpper.startsWith("INTEGER") && restUpper.includes("PRIMARY KEY");
    const isReal =
      restUpper.startsWith("REAL") ||
      restUpper.startsWith("FLOA") ||
      restUpper.startsWith("DOUB");
    cols.push({ isIntegerPrimaryKey: isIpk, isRealAffinity: isReal });
  }
  return cols;
}

export class SqliteReader {
  #dbBytes: u8[];
  #header: SqliteHeader;
  #walPages: Map<i64, u8[]>;
  #walCommittedFrames: i64;
  #effectivePageCount: i64;

  private constructor(
    dbBytes: u8[],
    header: SqliteHeader,
    walPages: Map<i64, u8[]>,
    walCommittedFrames: i64,
    effectivePageCount: i64,
  ) {
    this.#dbBytes = dbBytes;
    this.#header = header;
    this.#walPages = walPages;
    this.#walCommittedFrames = walCommittedFrames;
    this.#effectivePageCount = effectivePageCount;
  }

  static open(path: string): SqliteReader throws StoreError | IoError {
    const dbBytes = readFileSync(path);
    const baseHeader = parseSqliteHeader(dbBytes);
    const pageSize = baseHeader.pageSize;

    let walPages: Map<i64, u8[]> = new Map();
    let walCommittedFrames: i64 = 0;
    let effectivePageCount =
      baseHeader.pageCount > 0
        ? baseHeader.pageCount
        : (dbBytes.length as i64) / pageSize;

    const walPath = `${path}-wal`;
    if (existsSync(walPath)) {
      const walBytes = readFileSync(walPath);
      if ((walBytes.length as i64) >= WAL_HEADER_SIZE) {
        const magic = readU32BE(walBytes, 0);
        const validMagic = magic === WAL_MAGIC_LE || magic === WAL_MAGIC_BE;
        const bigEndian = magic === WAL_MAGIC_BE;
        const fmt = readU32BE(walBytes, 4);
        const walPs = readU32BE(walBytes, 8) as i64;
        if (validMagic && fmt === WAL_FORMAT_VERSION && walPs === pageSize) {
          const hdrCs = walChecksum(walBytes, 0, 24, 0, 0, bigEndian);
          const storedS0 = readU32BE(walBytes, 24);
          const storedS1 = readU32BE(walBytes, 28);
          if (hdrCs.s0 === storedS0 && hdrCs.s1 === storedS1) {
            const salt1 = readU32BE(walBytes, 16);
            const salt2 = readU32BE(walBytes, 20);
            const frameSize = WAL_FRAME_HEADER_SIZE + pageSize;
            let runS0 = storedS0;
            let runS1 = storedS1;
            let pendingNos: i64[] = [];
            let pendingData: u8[][] = [];
            let off = WAL_HEADER_SIZE;
            const walLen = walBytes.length as i64;

            while (off + frameSize <= walLen) {
              const fPageNo = readU32BE(walBytes, off) as i64;
              const fDbSize = readU32BE(walBytes, off + 4) as i64;
              const fSalt1 = readU32BE(walBytes, off + 8);
              const fSalt2 = readU32BE(walBytes, off + 12);
              const fS0 = readU32BE(walBytes, off + 16);
              const fS1 = readU32BE(walBytes, off + 20);

              if (fPageNo <= 0 || fSalt1 !== salt1 || fSalt2 !== salt2) {
                break;
              }
              const cs1 = walChecksum(
                walBytes,
                off,
                8,
                runS0,
                runS1,
                bigEndian,
              );
              const cs2 = walChecksum(
                walBytes,
                off + WAL_FRAME_HEADER_SIZE,
                pageSize,
                cs1.s0,
                cs1.s1,
                bigEndian,
              );
              if (cs2.s0 !== fS0 || cs2.s1 !== fS1) {
                break;
              }
              runS0 = cs2.s0;
              runS1 = cs2.s1;
              pendingNos.push(fPageNo);
              pendingData.push(
                sliceCopy(walBytes, off + WAL_FRAME_HEADER_SIZE, pageSize),
              );
              off += frameSize;

              if (fDbSize > 0) {
                for (let i: usize = 0; i < pendingNos.length; i++) {
                  walPages.set(pendingNos[i]!, pendingData[i]!.slice());
                }
                walCommittedFrames += pendingNos.length as i64;
                effectivePageCount = fDbSize;
                pendingNos = [];
                pendingData = [];
              }
            }
          }
        }
      }
    }

    // Re-parse header from page 1 if WAL overlaid page 1.
    let finalHeader = baseHeader;
    const walPage1 = walPages.get(1);
    if (walPage1 !== undefined) {
      finalHeader = parseSqliteHeader(walPage1);
    }

    return new SqliteReader(
      dbBytes,
      finalHeader,
      walPages,
      walCommittedFrames,
      effectivePageCount,
    );
  }

  header(this: Ref<this>): SqliteHeader {
    return {
      pageSize: this.#header.pageSize,
      writeVersion: this.#header.writeVersion,
      readVersion: this.#header.readVersion,
      reservedBytes: this.#header.reservedBytes,
      usableSize: this.#header.usableSize,
      fileChangeCounter: this.#header.fileChangeCounter,
      pageCount: this.#effectivePageCount,
      freelistTrunk: this.#header.freelistTrunk,
      freelistCount: this.#header.freelistCount,
      schemaCookie: this.#header.schemaCookie,
      schemaFormat: this.#header.schemaFormat,
      textEncoding: this.#header.textEncoding,
      userVersion: this.#header.userVersion,
      applicationId: this.#header.applicationId,
    };
  }

  walCommittedFrames(this: Ref<this>): i64 {
    return this.#walCommittedFrames;
  }

  #getPage(this: Ref<this>, pageNo: i64): u8[] throws StoreError {
    const overlaid = this.#walPages.get(pageNo);
    if (overlaid !== undefined) {
      return overlaid.slice();
    }
    const ps = this.#header.pageSize;
    const maxDiskPages = (this.#dbBytes.length as i64) / ps;
    if (pageNo <= 0 || pageNo > maxDiskPages) {
      throw new StoreError(`SQLite page ${pageNo} out of bounds`);
    }
    const off = (pageNo - 1) * ps;
    return sliceCopy(this.#dbBytes, off, ps);
  }

  #assemblePayload(
    this: Ref<this>,
    page: Ref<u8[]>,
    payloadOff: i64,
    totalLen: i64,
    isIndex: boolean,
  ): u8[] throws StoreError {
    const pageLen = page.length as i64;
    const diskBytes = this.#dbBytes.length as i64;
    const logicalBytes = this.#header.pageSize * this.#effectivePageCount;
    const maxPayload = logicalBytes > diskBytes ? logicalBytes : diskBytes;
    if (totalLen < 0 || totalLen > maxPayload) {
      throw new StoreError(
        `SQLite payload length ${totalLen} out of bounds (max ${maxPayload})`,
      );
    }

    const u = this.#header.usableSize;
    const x = isIndex ? ((u - 12) * 64) / 255 - 23 : u - 35;
    const m = ((u - 12) * 32) / 255 - 23;
    let local = totalLen;
    if (totalLen > x) {
      const k = m + ((totalLen - m) % (u - 4));
      local = k <= x ? k : m;
    }

    if (payloadOff < 0 || local < 0 || local > pageLen - payloadOff) {
      throw new StoreError("SQLite local payload extends past page end");
    }

    if (local >= totalLen) {
      return sliceCopy(page, payloadOff, totalLen);
    }

    if (payloadOff + local + 4 > pageLen) {
      throw new StoreError("SQLite overflow page pointer extends past page end");
    }

    let out: u8[] = new Array(totalLen as usize).fill(0 as u8);
    copySlice(out, 0, page, payloadOff, local);
    let copied = local;
    let nextOv = readU32BE(page, payloadOff + local) as i64;
    const ovChunk = u - 4;
    let hops: i64 = 0;

    while (copied < totalLen && nextOv !== 0) {
      hops += 1;
      if (hops > this.#effectivePageCount + 4) {
        throw new StoreError("SQLite overflow chain cycle detected");
      }
      const ovPage = this.#getPage(nextOv);
      const next = readU32BE(ovPage, 0) as i64;
      const rem = totalLen - copied;
      const take = rem < ovChunk ? rem : ovChunk;
      copySlice(out, copied, ovPage, 4, take);
      copied += take;
      nextOv = next;
    }
    if (copied !== totalLen) {
      throw new StoreError(
        `SQLite overflow chain truncated: got ${copied} of ${totalLen} bytes`,
      );
    }
    return out;
  }

  readTablePage(this: Ref<this>, rootPage: i64): SqliteRow[] throws StoreError {
    let rows: SqliteRow[] = [];
    let visited: Set<i64> = new Set();
    this.#walkTablePage(rootPage, 0, visited, rows);
    return rows;
  }

  #walkTablePage(
    this: Ref<this>,
    pageNo: i64,
    depth: i64,
    visited: Mut<Set<i64>>,
    out: Mut<SqliteRow[]>,
  ): void throws StoreError {
    if (depth > MAX_BTREE_DEPTH) {
      throw new StoreError("SQLite table B-tree exceeds maximum depth");
    }
    if (visited.has(pageNo)) {
      throw new StoreError(`SQLite table B-tree cycle detected on page ${pageNo}`);
    }
    visited.add(pageNo);

    const page = this.#getPage(pageNo);
    const pageLen = page.length as i64;
    const hdrOff: i64 = pageNo === 1 ? 100 : 0;
    if (hdrOff + 8 > pageLen) {
      throw new StoreError(`SQLite page ${pageNo} header truncated`);
    }
    const pageType = page[hdrOff as usize];
    const cellCount = readU16BE(page, hdrOff + 3);

    if (pageType === SQLITE_TABLE_INTERIOR) {
      const ptrStart = hdrOff + 12;
      if (ptrStart + cellCount * 2 > pageLen) {
        throw new StoreError(
          `SQLite interior table page ${pageNo} cell pointer array out of bounds`,
        );
      }
      const rightMost = readU32BE(page, hdrOff + 8) as i64;
      for (let i: i64 = 0; i < cellCount; i++) {
        const cellOff = readU16BE(page, ptrStart + i * 2);
        if (cellOff < ptrStart || cellOff + 4 > pageLen) {
          throw new StoreError(
            `SQLite interior table page ${pageNo} cell offset ${cellOff} out of bounds`,
          );
        }
        const leftChild = readU32BE(page, cellOff) as i64;
        this.#walkTablePage(leftChild, depth + 1, visited, out);
      }
      this.#walkTablePage(rightMost, depth + 1, visited, out);
      return;
    }

    if (pageType === SQLITE_TABLE_LEAF) {
      const ptrStart = hdrOff + 8;
      if (ptrStart + cellCount * 2 > pageLen) {
        throw new StoreError(
          `SQLite leaf table page ${pageNo} cell pointer array out of bounds`,
        );
      }
      for (let i: i64 = 0; i < cellCount; i++) {
        const cellOff = readU16BE(page, ptrStart + i * 2);
        if (cellOff < ptrStart || cellOff >= pageLen) {
          throw new StoreError(
            `SQLite leaf table page ${pageNo} cell offset ${cellOff} out of bounds`,
          );
        }
        const lenRes = readVarint(page, cellOff);
        if (lenRes.nextOffset >= pageLen) {
          throw new StoreError(
            `SQLite leaf table page ${pageNo} truncated cell header`,
          );
        }
        const rowidRes = readVarint(page, lenRes.nextOffset);
        const payload = this.#assemblePayload(
          page,
          rowidRes.nextOffset,
          lenRes.value,
          false,
        );
        const values = decodeSqliteRecord(payload);
        out.push({ rowid: rowidRes.value, values });
      }
      return;
    }

    throw new StoreError(
      `unexpected SQLite table B-tree page type ${pageType} on page ${pageNo}`,
    );
  }

  readIndexPage(
    this: Ref<this>,
    rootPage: i64,
  ): SqliteValue[][] throws StoreError {
    let entries: SqliteValue[][] = [];
    let visited: Set<i64> = new Set();
    this.#walkIndexPage(rootPage, 0, visited, entries);
    return entries;
  }

  #walkIndexPage(
    this: Ref<this>,
    pageNo: i64,
    depth: i64,
    visited: Mut<Set<i64>>,
    out: Mut<SqliteValue[][]>,
  ): void throws StoreError {
    if (depth > MAX_BTREE_DEPTH) {
      throw new StoreError("SQLite index B-tree exceeds maximum depth");
    }
    if (visited.has(pageNo)) {
      throw new StoreError(`SQLite index B-tree cycle detected on page ${pageNo}`);
    }
    visited.add(pageNo);

    const page = this.#getPage(pageNo);
    const pageLen = page.length as i64;
    const hdrOff: i64 = pageNo === 1 ? 100 : 0;
    if (hdrOff + 8 > pageLen) {
      throw new StoreError(`SQLite page ${pageNo} header truncated`);
    }
    const pageType = page[hdrOff as usize];
    const cellCount = readU16BE(page, hdrOff + 3);

    if (pageType === SQLITE_INDEX_INTERIOR) {
      const ptrStart = hdrOff + 12;
      if (ptrStart + cellCount * 2 > pageLen) {
        throw new StoreError(
          `SQLite interior index page ${pageNo} cell pointer array out of bounds`,
        );
      }
      const rightMost = readU32BE(page, hdrOff + 8) as i64;
      for (let i: i64 = 0; i < cellCount; i++) {
        const cellOff = readU16BE(page, ptrStart + i * 2);
        if (cellOff < ptrStart || cellOff + 4 >= pageLen) {
          throw new StoreError(
            `SQLite interior index page ${pageNo} cell offset ${cellOff} out of bounds`,
          );
        }
        const leftChild = readU32BE(page, cellOff) as i64;
        this.#walkIndexPage(leftChild, depth + 1, visited, out);
        const lenRes = readVarint(page, cellOff + 4);
        const payload = this.#assemblePayload(
          page,
          lenRes.nextOffset,
          lenRes.value,
          true,
        );
        out.push(decodeSqliteRecord(payload));
      }
      this.#walkIndexPage(rightMost, depth + 1, visited, out);
      return;
    }

    if (pageType === SQLITE_INDEX_LEAF) {
      const ptrStart = hdrOff + 8;
      if (ptrStart + cellCount * 2 > pageLen) {
        throw new StoreError(
          `SQLite leaf index page ${pageNo} cell pointer array out of bounds`,
        );
      }
      for (let i: i64 = 0; i < cellCount; i++) {
        const cellOff = readU16BE(page, ptrStart + i * 2);
        if (cellOff < ptrStart || cellOff >= pageLen) {
          throw new StoreError(
            `SQLite leaf index page ${pageNo} cell offset ${cellOff} out of bounds`,
          );
        }
        const lenRes = readVarint(page, cellOff);
        const payload = this.#assemblePayload(
          page,
          lenRes.nextOffset,
          lenRes.value,
          true,
        );
        out.push(decodeSqliteRecord(payload));
      }
      return;
    }

    throw new StoreError(
      `unexpected SQLite index B-tree page type ${pageType} on page ${pageNo}`,
    );
  }

  readSchema(this: Ref<this>): SqliteSchemaEntry[] throws StoreError {
    const rows = this.readTablePage(1);
    let out: SqliteSchemaEntry[] = [];
    for (let i: usize = 0; i < rows.length; i++) {
      const vals: Ref<SqliteValue[]> = rows[i]!.values;
      if (vals.length < 5) continue;
      out.push({
        entryType: vals[0]!.textValue.clone(),
        name: vals[1]!.textValue.clone(),
        tblName: vals[2]!.textValue.clone(),
        rootPage: vals[3]!.intValue,
        sql: vals[4]!.kind === "text" ? vals[4]!.textValue.clone() : "",
      });
    }
    return out;
  }

  readTable(this: Ref<this>, tableName: string): SqliteRow[] throws StoreError {
    const schema = this.readSchema();
    for (let i: usize = 0; i < schema.length; i++) {
      const entry: Ref<SqliteSchemaEntry> = schema[i]!;
      if (entry.entryType === "table" && entry.name === tableName) {
        const colMeta = parseTableColumnMeta(entry.sql.clone());
        let rows = this.readTablePage(entry.rootPage);
        for (let r: usize = 0; r < rows.length; r++) {
          const rowid = rows[r]!.rowid;
          for (
            let c: usize = 0;
            c < rows[r]!.values.length && c < colMeta.length;
            c++
          ) {
            const isIpk = colMeta[c]!.isIntegerPrimaryKey;
            const isReal = colMeta[c]!.isRealAffinity;
            const kind = rows[r]!.values[c]!.kind;
            const intVal = rows[r]!.values[c]!.intValue;
            if (isIpk && kind === "null") {
              rows[r]!.values[c] = SqliteValue.integer(rowid);
            } else if (isReal && kind === "integer") {
              rows[r]!.values[c] = SqliteValue.real(intVal as f64);
            }
          }
        }
        return rows;
      }
    }
    throw new StoreError(`SQLite table not found: ${tableName}`);
  }

  readIndex(
    this: Ref<this>,
    indexName: string,
  ): SqliteValue[][] throws StoreError {
    const schema = this.readSchema();
    for (let i: usize = 0; i < schema.length; i++) {
      const entry: Ref<SqliteSchemaEntry> = schema[i]!;
      if (entry.entryType === "index" && entry.name === indexName) {
        return this.readIndexPage(entry.rootPage);
      }
    }
    throw new StoreError(`SQLite index not found: ${indexName}`);
  }
}
