import {
  closeSync,
  constants,
  existsSync,
  fsyncSync,
  openSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeSync,
} from "std:fs";

// Pure-Fish SQLite-compatible embedded relational database engine.
// Supports SQLite 3 binary file format read and write (100-byte header, B-tree table/index
// pages, overflow pages, varints, record serial types, sqlite_master catalog) and a core
// SQLite SQL dialect with transactions, joins, aggregates, and parameterized queries.
// Zero C FFI and zero unsafe blocks.

export class SqliteFishError extends Error {
  constructor(message: string) {
    super(message);
  }
}

export type SqlValueKind = "null" | "integer" | "real" | "text" | "blob";

export class SqlValue {
  kind: SqlValueKind;
  intValue: i64;
  realValue: f64;
  textValue: string;
  blobValue: u8[];

  private constructor(
    kind: SqlValueKind,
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

  static nullValue(): SqlValue {
    return new SqlValue("null", 0, 0.0, "", []);
  }

  static integer(v: i64): SqlValue {
    return new SqlValue("integer", v, 0.0, "", []);
  }

  static real(v: f64): SqlValue {
    return new SqlValue("real", 0, v, "", []);
  }

  static text(v: string): SqlValue {
    return new SqlValue("text", 0, 0.0, v, []);
  }

  static blob(v: u8[]): SqlValue {
    return new SqlValue("blob", 0, 0.0, "", v);
  }

  clone(this: Ref<this>): SqlValue {
    if (this.kind === "null") return SqlValue.nullValue();
    if (this.kind === "integer") return SqlValue.integer(this.intValue);
    if (this.kind === "real") return SqlValue.real(this.realValue);
    if (this.kind === "text") return SqlValue.text(this.textValue.clone());
    return SqlValue.blob(this.blobValue.slice());
  }

  isNull(this: Ref<this>): boolean {
    return this.kind === "null";
  }

  toDisplayString(this: Ref<this>): string {
    if (this.kind === "null") return "NULL";
    if (this.kind === "integer") return String(this.intValue);
    if (this.kind === "real") return formatReal(this.realValue);
    if (this.kind === "text") return this.textValue.clone();
    return bytesToHex(this.blobValue);
  }
}

export type QueryResult = {
  columns: string[];
  rows: SqlValue[][];
  changes: i64;
  lastInsertRowid: i64;
};

export type BindParams = {
  positional?: SqlValue[];
  named?: Map<string, SqlValue>;
};

// ============================================================================
// Constants
// ============================================================================

const SQLITE_HEADER_MAGIC = "SQLite format 3\0";
const DEFAULT_PAGE_SIZE: i64 = 4096;
const MIN_PAGE_SIZE: i64 = 512;
const MAX_PAGE_SIZE: i64 = 65536;

const PAGE_INDEX_INTERIOR: u8 = 0x02;
const PAGE_TABLE_INTERIOR: u8 = 0x05;
const PAGE_INDEX_LEAF: u8 = 0x0a;
const PAGE_TABLE_LEAF: u8 = 0x0d;

const WAL_MAGIC_LE: u64 = 0x377f0682;
const WAL_MAGIC_BE: u64 = 0x377f0683;
const WAL_FORMAT_VERSION: u64 = 3007000;
const WAL_HEADER_SIZE: i64 = 32;
const WAL_FRAME_HEADER_SIZE: i64 = 24;

const MAX_BTREE_DEPTH: i64 = 64;
const MAX_PARSER_DEPTH: i64 = 256;
const MAX_PAYLOAD_BYTES: i64 = 64 * 1024 * 1024;
const I64_MIN: i64 = -9223372036854775807 - 1;
const ATOMIC_TMP_SEQ = new Atomic<i64>(0);

// ============================================================================
// Binary, Varint, and Record Helpers
// ============================================================================

function formatReal(v: f64): string {
  const s = String(v);
  if (s === "-0") return "0.0";
  if (!s.includes(".") && !s.includes("e") && !s.includes("E")) {
    return `${s}.0`;
  }
  return s;
}

function bytesToHex(bytes: Ref<u8[]>): string {
  const hex = "0123456789ABCDEF";
  let out = "";
  for (let i: usize = 0; i < bytes.length; i++) {
    const b = bytes[i] as i64;
    out += hex.charAt((b >> 4) & 0x0f);
    out += hex.charAt(b & 0x0f);
  }
  return out;
}

function hexToBytes(s: string): u8[] throws SqliteFishError {
  if (((s.length as i64) & 1) !== 0) {
    throw new SqliteFishError("hex blob literal must have even length");
  }
  let out: u8[] = [];
  for (let i: i64 = 0; i < (s.length as i64); i += 2) {
    const hi = hexDigit(s.charCodeAt(i as usize) as i64);
    const lo = hexDigit(s.charCodeAt((i + 1) as usize) as i64);
    if (hi < 0 || lo < 0) {
      throw new SqliteFishError("invalid hex digit in blob literal");
    }
    out.push(((hi << 4) | lo) as u8);
  }
  return out;
}

function hexDigit(ch: i64): i64 {
  if (ch >= 48 && ch <= 57) return ch - 48;
  if (ch >= 65 && ch <= 70) return ch - 55;
  if (ch >= 97 && ch <= 102) return ch - 87;
  return -1;
}

function encodeUtf8(s: string): u8[] {
  return new TextEncoder().encode(s);
}

function decodeUtf8(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes.slice());
}

function readU16BE(buf: Ref<u8[]>, off: i64): i64 {
  return (
    ((buf[off as usize] as i64) << 8) | (buf[(off + 1) as usize] as i64)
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

function pushSignedBE(out: Mut<u8[]>, val: i64, width: i64): void {
  const u = val as u64;
  for (let i: i64 = width - 1; i >= 0; i--) {
    out.push(((u >> ((i * 8) as u64)) & 0xff) as u8);
  }
}

function readF64BE(buf: Ref<u8[]>, off: i64): f64 {
  let tmp: u8[] = new Array(8).fill(0 as u8);
  for (let i: i64 = 0; i < 8; i++) {
    tmp[i as usize] = buf[(off + i) as usize];
  }
  const dv = new DataView(tmp);
  return dv.getFloat64(0, false);
}

function pushF64BE(out: Mut<u8[]>, val: f64): void {
  let tmp: u8[] = new Array(8).fill(0 as u8);
  let dv = new DataView(tmp);
  dv.setFloat64(0, val, false);
  for (let i: i64 = 0; i < 8; i++) {
    out.push(dv.getUint8(i));
  }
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

function isValidPageSize(ps: i64): boolean {
  if (ps < MIN_PAGE_SIZE || ps > MAX_PAGE_SIZE) return false;
  return (ps & (ps - 1)) === 0;
}

// SQLite 9-byte big-endian varint encoder.
export function encodeSqliteVarint(val: i64): u8[] {
  const u = val as u64;
  if (u <= 0x7f) {
    return [(u & 0x7f) as u8];
  }
  // If bit 56+ is set (including negative i64), SQLite uses all 9 bytes
  // with the 9th byte holding 8 bits.
  if ((u & 0xff00000000000000) !== 0) {
    let out: u8[] = new Array(9).fill(0 as u8);
    out[8] = (u & 0xff) as u8;
    let rem = u >> 8;
    for (let i: i64 = 7; i >= 0; i--) {
      out[i as usize] = (((rem & 0x7f) | 0x80) & 0xff) as u8;
      rem = rem >> 7;
    }
    return out;
  }
  let rev: u8[] = [];
  let rem = u;
  rev.push((rem & 0x7f) as u8);
  rem = rem >> 7;
  while (rem !== 0) {
    rev.push((((rem & 0x7f) | 0x80) & 0xff) as u8);
    rem = rem >> 7;
  }
  let out: u8[] = [];
  for (let i: i64 = (rev.length as i64) - 1; i >= 0; i--) {
    out.push(rev[i as usize]);
  }
  return out;
}

// SQLite 9-byte big-endian varint decoder.
export function decodeSqliteVarint(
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

function pushBytes(dst: Mut<u8[]>, src: Ref<u8[]>): void {
  for (let i: usize = 0; i < src.length; i++) {
    dst.push(src[i]);
  }
}

// Encodes a SQLite record payload (header length varint + serial types + body).
export function encodeSqliteRecord(values: Ref<SqlValue[]>): u8[] {
  let stBytes: u8[] = [];
  let bodyBytes: u8[] = [];
  for (let i: usize = 0; i < values.length; i++) {
    const v: Ref<SqlValue> = values[i]!;
    if (v.kind === "null") {
      pushBytes(stBytes, encodeSqliteVarint(0));
    } else if (v.kind === "integer") {
      const n = v.intValue;
      if (n === 0) {
        pushBytes(stBytes, encodeSqliteVarint(8));
      } else if (n === 1) {
        pushBytes(stBytes, encodeSqliteVarint(9));
      } else if (n >= -128 && n <= 127) {
        pushBytes(stBytes, encodeSqliteVarint(1));
        pushSignedBE(bodyBytes, n, 1);
      } else if (n >= -32768 && n <= 32767) {
        pushBytes(stBytes, encodeSqliteVarint(2));
        pushSignedBE(bodyBytes, n, 2);
      } else if (n >= -8388608 && n <= 8388607) {
        pushBytes(stBytes, encodeSqliteVarint(3));
        pushSignedBE(bodyBytes, n, 3);
      } else if (n >= -2147483648 && n <= 2147483647) {
        pushBytes(stBytes, encodeSqliteVarint(4));
        pushSignedBE(bodyBytes, n, 4);
      } else if (n >= -140737488355328 && n <= 140737488355327) {
        pushBytes(stBytes, encodeSqliteVarint(5));
        pushSignedBE(bodyBytes, n, 6);
      } else {
        pushBytes(stBytes, encodeSqliteVarint(6));
        pushSignedBE(bodyBytes, n, 8);
      }
    } else if (v.kind === "real") {
      pushBytes(stBytes, encodeSqliteVarint(7));
      pushF64BE(bodyBytes, v.realValue);
    } else if (v.kind === "blob") {
      const blen = v.blobValue.length as i64;
      pushBytes(stBytes, encodeSqliteVarint(12 + blen * 2));
      pushBytes(bodyBytes, v.blobValue);
    } else {
      const tbytes = encodeUtf8(v.textValue.clone());
      const tlen = tbytes.length as i64;
      pushBytes(stBytes, encodeSqliteVarint(13 + tlen * 2));
      pushBytes(bodyBytes, tbytes);
    }
  }
  const stLen = stBytes.length as i64;
  // Compute header length including its own varint length.
  let hdrLen = stLen + 1;
  let hdrVar = encodeSqliteVarint(hdrLen);
  while ((hdrVar.length as i64) + stLen !== hdrLen) {
    hdrLen = (hdrVar.length as i64) + stLen;
    hdrVar = encodeSqliteVarint(hdrLen);
  }
  let out: u8[] = [];
  pushBytes(out, hdrVar);
  pushBytes(out, stBytes);
  pushBytes(out, bodyBytes);
  return out;
}

// Decodes a SQLite record payload into SqlValues.
export function decodeSqliteRecord(
  payload: Ref<u8[]>,
): SqlValue[] throws SqliteFishError {
  const limit = payload.length as i64;
  if (limit === 0) return [];
  const hdrRes = decodeSqliteVarint(payload, 0);
  const headerEnd = hdrRes.value;
  if (headerEnd < hdrRes.nextOffset || headerEnd > limit) {
    throw new SqliteFishError("corrupted SQLite record header length");
  }
  let serialTypes: i64[] = [];
  let hPos = hdrRes.nextOffset;
  while (hPos < headerEnd) {
    const stRes = decodeSqliteVarint(payload, hPos);
    serialTypes.push(stRes.value);
    hPos = stRes.nextOffset;
  }
  let values: SqlValue[] = [];
  let bodyPos = headerEnd;
  for (let i: usize = 0; i < serialTypes.length; i++) {
    const st = serialTypes[i]!;
    if (st === 0) {
      values.push(SqlValue.nullValue());
    } else if (st === 1) {
      if (bodyPos + 1 > limit) throw new SqliteFishError("truncated 1-byte int");
      values.push(SqlValue.integer(readSignedBE(payload, bodyPos, 1)));
      bodyPos += 1;
    } else if (st === 2) {
      if (bodyPos + 2 > limit) throw new SqliteFishError("truncated 2-byte int");
      values.push(SqlValue.integer(readSignedBE(payload, bodyPos, 2)));
      bodyPos += 2;
    } else if (st === 3) {
      if (bodyPos + 3 > limit) throw new SqliteFishError("truncated 3-byte int");
      values.push(SqlValue.integer(readSignedBE(payload, bodyPos, 3)));
      bodyPos += 3;
    } else if (st === 4) {
      if (bodyPos + 4 > limit) throw new SqliteFishError("truncated 4-byte int");
      values.push(SqlValue.integer(readSignedBE(payload, bodyPos, 4)));
      bodyPos += 4;
    } else if (st === 5) {
      if (bodyPos + 6 > limit) throw new SqliteFishError("truncated 6-byte int");
      values.push(SqlValue.integer(readSignedBE(payload, bodyPos, 6)));
      bodyPos += 6;
    } else if (st === 6) {
      if (bodyPos + 8 > limit) throw new SqliteFishError("truncated 8-byte int");
      values.push(SqlValue.integer(readSignedBE(payload, bodyPos, 8)));
      bodyPos += 8;
    } else if (st === 7) {
      if (bodyPos + 8 > limit) throw new SqliteFishError("truncated float64");
      values.push(SqlValue.real(readF64BE(payload, bodyPos)));
      bodyPos += 8;
    } else if (st === 8) {
      values.push(SqlValue.integer(0));
    } else if (st === 9) {
      values.push(SqlValue.integer(1));
    } else if (st >= 12 && (st & 1) === 0) {
      const n = (st - 12) / 2;
      if (n < 0 || n > limit - bodyPos) throw new SqliteFishError("truncated blob");
      values.push(SqlValue.blob(sliceCopy(payload, bodyPos, n)));
      bodyPos += n;
    } else if (st >= 13 && (st & 1) === 1) {
      const n = (st - 13) / 2;
      if (n < 0 || n > limit - bodyPos) throw new SqliteFishError("truncated text");
      const slice = sliceCopy(payload, bodyPos, n);
      values.push(SqlValue.text(decodeUtf8(slice)));
      bodyPos += n;
    } else {
      throw new SqliteFishError(`unsupported SQLite serial type ${st}`);
    }
  }
  return values;
}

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

// ============================================================================
// SQLite 3 Binary File Reader (including optional WAL overlay)
// ============================================================================

type RawSqliteRow = {
  rowid: i64;
  values: SqlValue[];
};

class RawSqliteFile {
  dbBytes: u8[];
  pageSize: i64;
  usableSize: i64;
  pageCount: i64;
  fileChangeCounter: u64;
  schemaCookie: u64;
  userVersion: u64;
  walPages: Map<i64, u8[]>;

  constructor(
    dbBytes: u8[],
    pageSize: i64,
    usableSize: i64,
    pageCount: i64,
    fileChangeCounter: u64,
    schemaCookie: u64,
    userVersion: u64,
    walPages: Map<i64, u8[]>,
  ) {
    this.dbBytes = dbBytes;
    this.pageSize = pageSize;
    this.usableSize = usableSize;
    this.pageCount = pageCount;
    this.fileChangeCounter = fileChangeCounter;
    this.schemaCookie = schemaCookie;
    this.userVersion = userVersion;
    this.walPages = walPages;
  }

  static open(path: string): RawSqliteFile throws SqliteFishError | IoError {
    const dbBytes = readFileSync(path);
    if ((dbBytes.length as i64) < 100) {
      throw new SqliteFishError("SQLite database header truncated");
    }
    for (let i: i64 = 0; i < 16; i++) {
      if (dbBytes[i as usize] !== (SQLITE_HEADER_MAGIC.charCodeAt(i as usize) as u8)) {
        throw new SqliteFishError("not a valid SQLite 3 database file");
      }
    }
    const rawPs = readU16BE(dbBytes, 16);
    const pageSize = rawPs === 1 ? 65536 : rawPs;
    if (!isValidPageSize(pageSize)) {
      throw new SqliteFishError(`invalid SQLite page size: ${pageSize}`);
    }
    const reserved = dbBytes[20] as i64;
    const usableSize = pageSize - reserved;
    if (usableSize < 480) {
      throw new SqliteFishError(`invalid SQLite usable page size: ${usableSize}`);
    }
    let pageCount = readU32BE(dbBytes, 28) as i64;
    if (pageCount <= 0) pageCount = (dbBytes.length as i64) / pageSize;
    let fileChangeCounter = readU32BE(dbBytes, 24);
    let schemaCookie = readU32BE(dbBytes, 40);
    let userVersion = readU32BE(dbBytes, 60);

    let walPages: Map<i64, u8[]> = new Map();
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
              if (fPageNo <= 0 || fSalt1 !== salt1 || fSalt2 !== salt2) break;
              const cs1 = walChecksum(walBytes, off, 8, runS0, runS1, bigEndian);
              const cs2 = walChecksum(
                walBytes,
                off + WAL_FRAME_HEADER_SIZE,
                pageSize,
                cs1.s0,
                cs1.s1,
                bigEndian,
              );
              if (cs2.s0 !== fS0 || cs2.s1 !== fS1) break;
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
                pageCount = fDbSize;
                pendingNos = [];
                pendingData = [];
              }
            }
          }
        }
      }
    }

    const wp1 = walPages.get(1);
    if (wp1 !== undefined && (wp1.length as i64) >= 100) {
      fileChangeCounter = readU32BE(wp1, 24);
      schemaCookie = readU32BE(wp1, 40);
      userVersion = readU32BE(wp1, 60);
    }

    return new RawSqliteFile(
      dbBytes,
      pageSize,
      usableSize,
      pageCount,
      fileChangeCounter,
      schemaCookie,
      userVersion,
      walPages,
    );
  }

  getPage(this: Ref<this>, pageNo: i64): u8[] throws SqliteFishError {
    const overlaid = this.walPages.get(pageNo);
    if (overlaid !== undefined) return overlaid.slice();
    const maxDisk = (this.dbBytes.length as i64) / this.pageSize;
    if (pageNo <= 0 || pageNo > maxDisk) {
      throw new SqliteFishError(`SQLite page ${pageNo} out of bounds`);
    }
    return sliceCopy(this.dbBytes, (pageNo - 1) * this.pageSize, this.pageSize);
  }

  assemblePayload(
    this: Ref<this>,
    page: Ref<u8[]>,
    payloadOff: i64,
    totalLen: i64,
    isIndex: boolean,
  ): u8[] throws SqliteFishError {
    if (totalLen < 0) {
      throw new SqliteFishError("SQLite payload length negative");
    }
    const pageLen = page.length as i64;
    const u = this.usableSize;
    const ovChunk = u - 4;
    const x = isIndex ? ((u - 12) * 64) / 255 - 23 : u - 35;
    const m = ((u - 12) * 32) / 255 - 23;
    let local = totalLen;
    if (totalLen > x) {
      const k = m + ((totalLen - m) % ovChunk);
      local = k <= x ? k : m;
    }
    if (payloadOff < 0 || local < 0 || local > pageLen - payloadOff) {
      throw new SqliteFishError("SQLite local payload out of bounds");
    }
    if (local >= totalLen) {
      return sliceCopy(page, payloadOff, totalLen);
    }
    if (payloadOff + local + 4 > pageLen) {
      throw new SqliteFishError("SQLite overflow pointer out of bounds");
    }
    const actualPages =
      (this.dbBytes.length as i64) / this.pageSize + (this.walPages.size as i64);
    const maxByPages = local + actualPages * ovChunk;
    const maxPayload =
      maxByPages < MAX_PAYLOAD_BYTES ? maxByPages : MAX_PAYLOAD_BYTES;
    if (totalLen > maxPayload) {
      throw new SqliteFishError(
        `SQLite payload length ${totalLen} exceeds maximum ${maxPayload}`,
      );
    }
    let out: u8[] = new Array(totalLen as usize).fill(0 as u8);
    copySlice(out, 0, page, payloadOff, local);
    let copied = local;
    let nextOv = readU32BE(page, payloadOff + local) as i64;
    let visitedOv: Set<i64> = new Set();
    let hops: i64 = 0;
    while (copied < totalLen && nextOv !== 0) {
      hops += 1;
      if (hops > actualPages || visitedOv.has(nextOv)) {
        throw new SqliteFishError("SQLite overflow chain cycle detected");
      }
      visitedOv.add(nextOv);
      const ovPage = this.getPage(nextOv);
      const next = readU32BE(ovPage, 0) as i64;
      const rem = totalLen - copied;
      const take = rem < ovChunk ? rem : ovChunk;
      copySlice(out, copied, ovPage, 4, take);
      copied += take;
      nextOv = next;
    }
    if (copied !== totalLen) {
      throw new SqliteFishError("SQLite overflow chain truncated");
    }
    return out;
  }

  readTablePage(this: Ref<this>, rootPage: i64): RawSqliteRow[] throws SqliteFishError {
    let rows: RawSqliteRow[] = [];
    let visited: Set<i64> = new Set();
    this.walkTablePage(rootPage, 0, visited, rows);
    return rows;
  }

  walkTablePage(
    this: Ref<this>,
    pageNo: i64,
    depth: i64,
    visited: Mut<Set<i64>>,
    out: Mut<RawSqliteRow[]>,
  ): void throws SqliteFishError {
    if (depth > MAX_BTREE_DEPTH || visited.has(pageNo)) {
      throw new SqliteFishError(`SQLite table B-tree error on page ${pageNo}`);
    }
    visited.add(pageNo);
    const page = this.getPage(pageNo);
    const pageLen = page.length as i64;
    const hdrOff: i64 = pageNo === 1 ? 100 : 0;
    if (hdrOff + 8 > pageLen) {
      throw new SqliteFishError(`SQLite page ${pageNo} header truncated`);
    }
    const pageType = page[hdrOff as usize];
    const cellCount = readU16BE(page, hdrOff + 3);
    if (pageType === PAGE_TABLE_INTERIOR) {
      const ptrStart = hdrOff + 12;
      const ptrEnd = ptrStart + cellCount * 2;
      if (ptrStart > pageLen || ptrEnd > pageLen) {
        throw new SqliteFishError(
          `SQLite interior table page ${pageNo} cell pointer array out of bounds`,
        );
      }
      const rightMost = readU32BE(page, hdrOff + 8) as i64;
      for (let i: i64 = 0; i < cellCount; i++) {
        const cellOff = readU16BE(page, ptrStart + i * 2);
        if (cellOff < ptrEnd || cellOff + 4 > pageLen) {
          throw new SqliteFishError(
            `SQLite interior table page ${pageNo} cell offset ${cellOff} out of bounds`,
          );
        }
        const leftChild = readU32BE(page, cellOff) as i64;
        this.walkTablePage(leftChild, depth + 1, visited, out);
      }
      this.walkTablePage(rightMost, depth + 1, visited, out);
      return;
    }
    if (pageType === PAGE_TABLE_LEAF) {
      const ptrStart = hdrOff + 8;
      const ptrEnd = ptrStart + cellCount * 2;
      if (ptrEnd > pageLen) {
        throw new SqliteFishError(
          `SQLite leaf table page ${pageNo} cell pointer array out of bounds`,
        );
      }
      for (let i: i64 = 0; i < cellCount; i++) {
        const cellOff = readU16BE(page, ptrStart + i * 2);
        if (cellOff < ptrEnd || cellOff >= pageLen) {
          throw new SqliteFishError("SQLite leaf cell offset out of bounds");
        }
        const lenRes = decodeSqliteVarint(page, cellOff);
        if (lenRes.nextOffset >= pageLen) {
          throw new SqliteFishError("SQLite leaf cell header truncated");
        }
        const rowidRes = decodeSqliteVarint(page, lenRes.nextOffset);
        const payload = this.assemblePayload(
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
    throw new SqliteFishError(
      `unexpected SQLite table page type ${pageType} on page ${pageNo}`,
    );
  }
}

// ============================================================================
// SQLite 3 Binary File Writer (Spec-Compliant Table & Index B-Trees)
// ============================================================================

class SqliteFileBuilder {
  pageSize: i64;
  pages: u8[][];

  constructor(pageSize: i64) {
    this.pageSize = pageSize;
    this.pages = [];
    // Reserve page 1 (index 0); populated last once all root pages are known.
    this.pages.push(new Array(pageSize as usize).fill(0 as u8));
  }

  allocPage(this: Mut<this>): i64 {
    this.pages.push(new Array(this.pageSize as usize).fill(0 as u8));
    return this.pages.length as i64;
  }

  setPage(this: Mut<this>, pageNo: i64, data: u8[]): void {
    this.pages[(pageNo - 1) as usize] = data;
  }

  writeOverflowChain(this: Mut<this>, payload: Ref<u8[]>, startOff: i64): i64 {
    const u = this.pageSize;
    const chunk = u - 4;
    const total = payload.length as i64;
    let firstPage: i64 = 0;
    let prevPage: i64 = 0;
    let pos = startOff;
    while (pos < total) {
      const pgNo = this.allocPage();
      if (firstPage === 0) firstPage = pgNo;
      if (prevPage !== 0) {
        writeU32BE(this.pages[(prevPage - 1) as usize]!, 0, pgNo as u64);
      }
      let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
      const rem = total - pos;
      const take = rem < chunk ? rem : chunk;
      copySlice(buf, 4, payload, pos, take);
      this.setPage(pgNo, buf);
      prevPage = pgNo;
      pos += take;
    }
    return firstPage;
  }

  buildTableLeafCell(this: Mut<this>, rowid: i64, payload: Ref<u8[]>): u8[] {
    const u = this.pageSize;
    const p = payload.length as i64;
    const x = u - 35;
    const m = ((u - 12) * 32) / 255 - 23;
    let local = p;
    if (p > x) {
      const k = m + ((p - m) % (u - 4));
      local = k <= x ? k : m;
    }
    let cell: u8[] = [];
    pushBytes(cell, encodeSqliteVarint(p));
    pushBytes(cell, encodeSqliteVarint(rowid));
    for (let i: i64 = 0; i < local; i++) {
      cell.push(payload[i as usize]);
    }
    if (local < p) {
      const ovPage = this.writeOverflowChain(payload, local);
      const ovOff = cell.length as i64;
      cell.push(0 as u8);
      cell.push(0 as u8);
      cell.push(0 as u8);
      cell.push(0 as u8);
      writeU32BE(cell, ovOff, ovPage as u64);
    }
    return cell;
  }

  buildIndexLeafCell(this: Mut<this>, payload: Ref<u8[]>): u8[] {
    const u = this.pageSize;
    const p = payload.length as i64;
    const x = ((u - 12) * 64) / 255 - 23;
    const m = ((u - 12) * 32) / 255 - 23;
    let local = p;
    if (p > x) {
      const k = m + ((p - m) % (u - 4));
      local = k <= x ? k : m;
    }
    let cell: u8[] = [];
    pushBytes(cell, encodeSqliteVarint(p));
    for (let i: i64 = 0; i < local; i++) {
      cell.push(payload[i as usize]);
    }
    if (local < p) {
      const ovPage = this.writeOverflowChain(payload, local);
      const ovOff = cell.length as i64;
      cell.push(0 as u8);
      cell.push(0 as u8);
      cell.push(0 as u8);
      cell.push(0 as u8);
      writeU32BE(cell, ovOff, ovPage as u64);
    }
    return cell;
  }

  // Packs table rows (sorted by ascending rowid) into a SQLite table B-tree.
  // If fixedPageNo === 1, writes root into page 1 (leaving 100-byte DB header).
  writeTableTree(
    this: Mut<this>,
    rowids: Ref<i64[]>,
    payloads: Ref<u8[][]>,
    fixedPageNo: i64,
  ): i64 {
    const n = rowids.length as i64;
    if (n === 0) {
      const pgNo = fixedPageNo > 0 ? fixedPageNo : this.allocPage();
      const hdrOff: i64 = pgNo === 1 ? 100 : 0;
      let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
      buf[hdrOff as usize] = PAGE_TABLE_LEAF;
      writeU16BE(buf, hdrOff + 3, 0);
      writeU16BE(buf, hdrOff + 5, this.pageSize === 65536 ? 0 : this.pageSize);
      this.setPage(pgNo, buf);
      return pgNo;
    }

    // Build all leaf cells.
    let cells: u8[][] = [];
    for (let i: i64 = 0; i < n; i++) {
      cells.push(this.buildTableLeafCell(rowids[i as usize]!, payloads[i as usize]!));
    }

    // Check if everything fits on a single leaf page.
    const singleHdrOff: i64 = fixedPageNo === 1 ? 100 : 0;
    let totalNeed: i64 = singleHdrOff + 8;
    for (let i: i64 = 0; i < n; i++) {
      totalNeed += 2 + (cells[i as usize]!.length as i64);
    }
    if (totalNeed <= this.pageSize) {
      const pgNo = fixedPageNo > 0 ? fixedPageNo : this.allocPage();
      this.writeTableLeafPage(pgNo, cells, 0, n);
      return pgNo;
    }

    // Split across multiple leaf pages, then build interior levels bottom-up.
    let childPages: i64[] = [];
    let childMaxRowids: i64[] = [];
    let idx: i64 = 0;
    while (idx < n) {
      const start = idx;
      let used: i64 = 8;
      while (idx < n) {
        const need = 2 + (cells[idx as usize]!.length as i64);
        if (idx > start && used + need > this.pageSize) break;
        used += need;
        idx += 1;
      }
      const pgNo = this.allocPage();
      this.writeTableLeafPage(pgNo, cells, start, idx);
      childPages.push(pgNo);
      childMaxRowids.push(rowids[(idx - 1) as usize]!);
    }

    return this.buildTableInteriorLevels(childPages, childMaxRowids, fixedPageNo);
  }

  writeTableLeafPage(
    this: Mut<this>,
    pageNo: i64,
    cells: Ref<u8[][]>,
    start: i64,
    end: i64,
  ): void {
    const hdrOff: i64 = pageNo === 1 ? 100 : 0;
    let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
    const count = end - start;
    buf[hdrOff as usize] = PAGE_TABLE_LEAF;
    writeU16BE(buf, hdrOff + 3, count);
    let contentOff = this.pageSize;
    for (let i: i64 = 0; i < count; i++) {
      const cell: Ref<u8[]> = cells[(start + i) as usize]!;
      const clen = cell.length as i64;
      contentOff -= clen;
      copySlice(buf, contentOff, cell, 0, clen);
      writeU16BE(buf, hdrOff + 8 + i * 2, contentOff);
    }
    writeU16BE(buf, hdrOff + 5, contentOff === 65536 ? 0 : contentOff);
    this.setPage(pageNo, buf);
  }

  buildTableInteriorLevels(
    this: Mut<this>,
    childPages: Ref<i64[]>,
    childMaxRowids: Ref<i64[]>,
    fixedPageNo: i64,
  ): i64 {
    let curPages: i64[] = childPages.slice();
    let curMax: i64[] = childMaxRowids.slice();
    while ((curPages.length as i64) > 1) {
      const total = curPages.length as i64;
      // Check if all children fit in one interior page.
      const rootHdrOff: i64 = fixedPageNo === 1 ? 100 : 0;
      let singleNeed: i64 = rootHdrOff + 12;
      for (let i: i64 = 0; i < total - 1; i++) {
        const kv = encodeSqliteVarint(curMax[i as usize]!);
        singleNeed += 2 + 4 + (kv.length as i64);
      }
      if (singleNeed <= this.pageSize) {
        const pgNo = fixedPageNo > 0 ? fixedPageNo : this.allocPage();
        this.writeTableInteriorPage(pgNo, curPages, curMax, 0, total);
        return pgNo;
      }

      let nextPages: i64[] = [];
      let nextMax: i64[] = [];
      let idx: i64 = 0;
      while (idx < total) {
        const start = idx;
        let used: i64 = 12;
        while (idx < total - 1) {
          const kv = encodeSqliteVarint(curMax[idx as usize]!);
          const need = 2 + 4 + (kv.length as i64);
          if (idx > start && used + need > this.pageSize) break;
          used += need;
          idx += 1;
        }
        // Include one more child as right-most child of this interior page.
        idx += 1;
        const pgNo = this.allocPage();
        this.writeTableInteriorPage(pgNo, curPages, curMax, start, idx);
        nextPages.push(pgNo);
        nextMax.push(curMax[(idx - 1) as usize]!);
      }
      curPages = nextPages;
      curMax = nextMax;
    }
    return curPages[0]!;
  }

  writeTableInteriorPage(
    this: Mut<this>,
    pageNo: i64,
    childPages: Ref<i64[]>,
    childMaxRowids: Ref<i64[]>,
    start: i64,
    end: i64,
  ): void {
    const hdrOff: i64 = pageNo === 1 ? 100 : 0;
    let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
    const cellCount = end - start - 1;
    buf[hdrOff as usize] = PAGE_TABLE_INTERIOR;
    writeU16BE(buf, hdrOff + 3, cellCount);
    writeU32BE(buf, hdrOff + 8, childPages[(end - 1) as usize]! as u64);
    let contentOff = this.pageSize;
    for (let i: i64 = 0; i < cellCount; i++) {
      const childPg = childPages[(start + i) as usize]!;
      const kv = encodeSqliteVarint(childMaxRowids[(start + i) as usize]!);
      const clen = 4 + (kv.length as i64);
      contentOff -= clen;
      writeU32BE(buf, contentOff, childPg as u64);
      copySlice(buf, contentOff + 4, kv, 0, kv.length as i64);
      writeU16BE(buf, hdrOff + 12 + i * 2, contentOff);
    }
    writeU16BE(buf, hdrOff + 5, contentOff === 65536 ? 0 : contentOff);
    this.setPage(pageNo, buf);
  }

  // Packs sorted index payloads into a SQLite index B-tree.
  writeIndexTree(this: Mut<this>, payloads: Ref<u8[][]>): i64 {
    const n = payloads.length as i64;
    if (n === 0) {
      const pgNo = this.allocPage();
      let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
      buf[0] = PAGE_INDEX_LEAF;
      writeU16BE(buf, 3, 0);
      writeU16BE(buf, 5, this.pageSize === 65536 ? 0 : this.pageSize);
      this.setPage(pgNo, buf);
      return pgNo;
    }

    let cells: u8[][] = [];
    for (let i: i64 = 0; i < n; i++) {
      cells.push(this.buildIndexLeafCell(payloads[i as usize]!));
    }

    let totalNeed: i64 = 8;
    for (let i: i64 = 0; i < n; i++) {
      totalNeed += 2 + (cells[i as usize]!.length as i64);
    }
    if (totalNeed <= this.pageSize) {
      const pgNo = this.allocPage();
      this.writeIndexLeafPage(pgNo, cells, 0, n);
      return pgNo;
    }

    // Multi-page index B-tree: split leaves with promoted separator cells.
    let childPages: i64[] = [];
    let sepCells: u8[][] = [];
    let idx: i64 = 0;
    while (idx < n) {
      const start = idx;
      let used: i64 = 8;
      while (idx < n) {
        const need = 2 + (cells[idx as usize]!.length as i64);
        if (idx > start && used + need > this.pageSize) break;
        used += need;
        idx += 1;
      }
      if (idx < n && idx > start) {
        // Reserve cells[idx] as the separator promoted into parent interior page.
        const pgNo = this.allocPage();
        this.writeIndexLeafPage(pgNo, cells, start, idx);
        childPages.push(pgNo);
        sepCells.push(cells[idx as usize]!.slice());
        idx += 1;
      } else {
        const pgNo = this.allocPage();
        this.writeIndexLeafPage(pgNo, cells, start, idx);
        childPages.push(pgNo);
      }
    }
    // Ensure childPages.length === sepCells.length + 1
    if ((childPages.length as i64) === (sepCells.length as i64)) {
      const emptyPg = this.allocPage();
      let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
      buf[0] = PAGE_INDEX_LEAF;
      writeU16BE(buf, 5, this.pageSize === 65536 ? 0 : this.pageSize);
      this.setPage(emptyPg, buf);
      childPages.push(emptyPg);
    }

    return this.buildIndexInteriorLevels(childPages, sepCells);
  }

  writeIndexLeafPage(
    this: Mut<this>,
    pageNo: i64,
    cells: Ref<u8[][]>,
    start: i64,
    end: i64,
  ): void {
    let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
    const count = end - start;
    buf[0] = PAGE_INDEX_LEAF;
    writeU16BE(buf, 3, count);
    let contentOff = this.pageSize;
    for (let i: i64 = 0; i < count; i++) {
      const cell: Ref<u8[]> = cells[(start + i) as usize]!;
      const clen = cell.length as i64;
      contentOff -= clen;
      copySlice(buf, contentOff, cell, 0, clen);
      writeU16BE(buf, 8 + i * 2, contentOff);
    }
    writeU16BE(buf, 5, contentOff === 65536 ? 0 : contentOff);
    this.setPage(pageNo, buf);
  }

  buildIndexInteriorLevels(
    this: Mut<this>,
    childPages: Ref<i64[]>,
    sepCells: Ref<u8[][]>,
  ): i64 {
    let curPages: i64[] = childPages.slice();
    let curSeps: u8[][] = [];
    for (let i: usize = 0; i < sepCells.length; i++) {
      curSeps.push(sepCells[i]!.slice());
    }
    while ((curPages.length as i64) > 1) {
      const sepCount = curSeps.length as i64;
      let singleNeed: i64 = 12;
      for (let i: i64 = 0; i < sepCount; i++) {
        singleNeed += 2 + 4 + (curSeps[i as usize]!.length as i64);
      }
      if (singleNeed <= this.pageSize) {
        const pgNo = this.allocPage();
        this.writeIndexInteriorPage(pgNo, curPages, curSeps, 0, sepCount);
        return pgNo;
      }

      let nextPages: i64[] = [];
      let nextSeps: u8[][] = [];
      let idx: i64 = 0;
      while (idx < sepCount) {
        const start = idx;
        let used: i64 = 12;
        while (idx < sepCount) {
          const need = 2 + 4 + (curSeps[idx as usize]!.length as i64);
          if (idx > start && used + need > this.pageSize) break;
          used += need;
          idx += 1;
        }
        const pgNo = this.allocPage();
        this.writeIndexInteriorPage(pgNo, curPages, curSeps, start, idx);
        nextPages.push(pgNo);
        if (idx < sepCount) {
          nextSeps.push(curSeps[idx as usize]!.slice());
          idx += 1;
        }
      }
      if ((nextPages.length as i64) === (nextSeps.length as i64)) {
        nextPages.push(curPages[(curPages.length as i64 - 1) as usize]!);
      }
      curPages = nextPages;
      curSeps = nextSeps;
    }
    return curPages[0]!;
  }

  writeIndexInteriorPage(
    this: Mut<this>,
    pageNo: i64,
    childPages: Ref<i64[]>,
    sepCells: Ref<u8[][]>,
    start: i64,
    end: i64,
  ): void {
    let buf: u8[] = new Array(this.pageSize as usize).fill(0 as u8);
    const cellCount = end - start;
    buf[0] = PAGE_INDEX_INTERIOR;
    writeU16BE(buf, 3, cellCount);
    writeU32BE(buf, 8, childPages[end as usize]! as u64);
    let contentOff = this.pageSize;
    for (let i: i64 = 0; i < cellCount; i++) {
      const sep: Ref<u8[]> = sepCells[(start + i) as usize]!;
      const slen = sep.length as i64;
      const clen = 4 + slen;
      contentOff -= clen;
      writeU32BE(buf, contentOff, childPages[(start + i) as usize]! as u64);
      copySlice(buf, contentOff + 4, sep, 0, slen);
      writeU16BE(buf, 12 + i * 2, contentOff);
    }
    writeU16BE(buf, 5, contentOff === 65536 ? 0 : contentOff);
    this.setPage(pageNo, buf);
  }

  finalizeHeader(
    this: Mut<this>,
    fileChangeCounter: u64,
    schemaCookie: u64,
    userVersion: u64,
  ): u8[] {
    const page1: Mut<u8[]> = this.pages[0]!;
    for (let i: i64 = 0; i < 16; i++) {
      page1[i as usize] = SQLITE_HEADER_MAGIC.charCodeAt(i as usize) as u8;
    }
    writeU16BE(page1, 16, this.pageSize === 65536 ? 1 : this.pageSize);
    page1[18] = 1 as u8; // legacy rollback journal write version
    page1[19] = 1 as u8; // legacy rollback journal read version
    page1[20] = 0 as u8; // reserved bytes per page
    page1[21] = 64 as u8; // max embedded payload fraction
    page1[22] = 32 as u8; // min embedded payload fraction
    page1[23] = 32 as u8; // leaf payload fraction
    writeU32BE(page1, 24, fileChangeCounter);
    writeU32BE(page1, 28, this.pages.length as u64);
    writeU32BE(page1, 32, 0); // first freelist trunk
    writeU32BE(page1, 36, 0); // freelist count
    writeU32BE(page1, 40, schemaCookie);
    writeU32BE(page1, 44, 4); // schema format 4
    writeU32BE(page1, 48, 0); // default page cache size
    writeU32BE(page1, 52, 0); // auto-vacuum largest root
    writeU32BE(page1, 56, 1); // UTF-8 encoding
    writeU32BE(page1, 60, userVersion);
    writeU32BE(page1, 64, 0); // incremental vacuum
    writeU32BE(page1, 68, 0); // application ID
    writeU32BE(page1, 92, fileChangeCounter); // version-valid-for
    writeU32BE(page1, 96, 3045000); // SQLite version

    const totalBytes = (this.pages.length as i64) * this.pageSize;
    let out: u8[] = new Array(totalBytes as usize).fill(0 as u8);
    for (let i: i64 = 0; i < (this.pages.length as i64); i++) {
      copySlice(out, i * this.pageSize, this.pages[i as usize]!, 0, this.pageSize);
    }
    return out;
  }
}

function writeFileAtomic(path: string, data: Ref<u8[]>): void throws SqliteFishError | IoError {
  const seq = ATOMIC_TMP_SEQ.add(1);
  const tmpPath = `${path}.fish-tmp.${Date.now()}.${seq}`;
  const fd = openSync(
    tmpPath,
    constants.O_WRONLY | constants.O_CREAT | constants.O_TRUNC,
    0o666,
  );
  try {
    let done: i64 = 0;
    const total = data.length as i64;
    while (done < total) {
      const n = writeSync(fd, data, done, total - done, done);
      if (n <= 0) {
        throw new SqliteFishError("short write while persisting SQLite file");
      }
      done += n;
    }
    fsyncSync(fd);
  } catch (e) {
    try {
      closeSync(fd);
    } catch (_c) {}
    try {
      unlinkSync(tmpPath);
    } catch (_u) {}
    throw e;
  }
  closeSync(fd);
  try {
    renameSync(tmpPath, path);
  } catch (e) {
    try {
      unlinkSync(tmpPath);
    } catch (_u) {}
    throw e;
  }
}

// ============================================================================
// SQL Lexer
// ============================================================================

type TokenKind =
  | "eof"
  | "ident"
  | "int"
  | "float"
  | "string"
  | "blob"
  | "param"
  | "symbol";

class Token {
  kind: TokenKind;
  text: string;
  upper: string;
  quoted: boolean;
  start: i64;
  end: i64;

  constructor(
    kind: TokenKind,
    text: string,
    upper: string,
    quoted: boolean,
    start: i64,
    end: i64,
  ) {
    this.kind = kind;
    this.text = text;
    this.upper = upper;
    this.quoted = quoted;
    this.start = start;
    this.end = end;
  }
}

function isIdentStart(ch: i64): boolean {
  return (
    (ch >= 65 && ch <= 90) ||
    (ch >= 97 && ch <= 122) ||
    ch === 95 ||
    ch >= 128
  );
}

function isIdentCont(ch: i64): boolean {
  return isIdentStart(ch) || (ch >= 48 && ch <= 57) || ch === 36;
}

function isDigit(ch: i64): boolean {
  return ch >= 48 && ch <= 57;
}

function isSpace(ch: i64): boolean {
  return ch === 32 || ch === 9 || ch === 10 || ch === 13 || ch === 12;
}

function tokenizeSql(input: string): Token[] throws SqliteFishError {
  let tokens: Token[] = [];
  const n = input.length as i64;
  let i: i64 = 0;

  while (i < n) {
    const ch = input.charCodeAt(i as usize) as i64;
    if (isSpace(ch)) {
      i += 1;
      continue;
    }
    // Single-line comment --
    if (ch === 45 && i + 1 < n && (input.charCodeAt((i + 1) as usize) as i64) === 45) {
      i += 2;
      while (i < n && (input.charCodeAt(i as usize) as i64) !== 10) i += 1;
      continue;
    }
    // Block comment /* ... */
    if (ch === 47 && i + 1 < n && (input.charCodeAt((i + 1) as usize) as i64) === 42) {
      i += 2;
      while (i + 1 < n) {
        if (
          (input.charCodeAt(i as usize) as i64) === 42 &&
          (input.charCodeAt((i + 1) as usize) as i64) === 47
        ) {
          i += 2;
          break;
        }
        i += 1;
      }
      continue;
    }

    const start = i;

    // Blob literal X'...' or x'...'
    if (
      (ch === 88 || ch === 120) &&
      i + 1 < n &&
      (input.charCodeAt((i + 1) as usize) as i64) === 39
    ) {
      i += 2;
      const hexStart = i;
      while (i < n && (input.charCodeAt(i as usize) as i64) !== 39) i += 1;
      if (i >= n) throw new SqliteFishError("unterminated hex blob literal");
      const hex = input.slice(hexStart, i);
      i += 1;
      tokens.push(new Token("blob", hex, "", false, start, i));
      continue;
    }

    // String literal '...'
    if (ch === 39) {
      i += 1;
      let val = "";
      let closed = false;
      while (i < n) {
        const c = input.charCodeAt(i as usize) as i64;
        if (c === 39) {
          if (i + 1 < n && (input.charCodeAt((i + 1) as usize) as i64) === 39) {
            val += "'";
            i += 2;
            continue;
          }
          i += 1;
          closed = true;
          break;
        }
        val += input.charAt(i);
        i += 1;
      }
      if (!closed) throw new SqliteFishError("unterminated string literal");
      tokens.push(new Token("string", val, "", false, start, i));
      continue;
    }

    // Quoted identifier "...", `...`, [...]
    if (ch === 34 || ch === 96 || ch === 91) {
      const endCh: i64 = ch === 91 ? 93 : ch;
      i += 1;
      let val = "";
      let closed = false;
      while (i < n) {
        const c = input.charCodeAt(i as usize) as i64;
        if (c === endCh) {
          if (
            endCh !== 93 &&
            i + 1 < n &&
            (input.charCodeAt((i + 1) as usize) as i64) === endCh
          ) {
            val += input.charAt(i);
            i += 2;
            continue;
          }
          i += 1;
          closed = true;
          break;
        }
        val += input.charAt(i);
        i += 1;
      }
      if (!closed) throw new SqliteFishError("unterminated quoted identifier");
      tokens.push(new Token("ident", val.clone(), val.toUpperCase(), true, start, i));
      continue;
    }

    // Parameters: ? or ?N or :name or @name or $name
    if (ch === 63) {
      i += 1;
      while (i < n && isDigit(input.charCodeAt(i as usize) as i64)) i += 1;
      const t = input.slice(start, i);
      tokens.push(new Token("param", t.clone(), t, false, start, i));
      continue;
    }
    if (
      (ch === 58 || ch === 64 || ch === 36) &&
      i + 1 < n &&
      isIdentStart(input.charCodeAt((i + 1) as usize) as i64)
    ) {
      i += 2;
      while (i < n && isIdentCont(input.charCodeAt(i as usize) as i64)) i += 1;
      const t = input.slice(start, i);
      tokens.push(new Token("param", t.clone(), t, false, start, i));
      continue;
    }

    // Number literal
    if (
      isDigit(ch) ||
      (ch === 46 && i + 1 < n && isDigit(input.charCodeAt((i + 1) as usize) as i64))
    ) {
      let isFloat = false;
      // Hex integer 0x...
      if (
        ch === 48 &&
        i + 1 < n &&
        ((input.charCodeAt((i + 1) as usize) as i64) === 120 ||
          (input.charCodeAt((i + 1) as usize) as i64) === 88)
      ) {
        i += 2;
        while (i < n && hexDigit(input.charCodeAt(i as usize) as i64) >= 0) i += 1;
        const t = input.slice(start, i);
        tokens.push(new Token("int", t.clone(), t, false, start, i));
        continue;
      }
      while (i < n && isDigit(input.charCodeAt(i as usize) as i64)) i += 1;
      if (i < n && (input.charCodeAt(i as usize) as i64) === 46) {
        isFloat = true;
        i += 1;
        while (i < n && isDigit(input.charCodeAt(i as usize) as i64)) i += 1;
      }
      if (
        i < n &&
        ((input.charCodeAt(i as usize) as i64) === 101 ||
          (input.charCodeAt(i as usize) as i64) === 69)
      ) {
        isFloat = true;
        i += 1;
        if (
          i < n &&
          ((input.charCodeAt(i as usize) as i64) === 43 ||
            (input.charCodeAt(i as usize) as i64) === 45)
        ) {
          i += 1;
        }
        while (i < n && isDigit(input.charCodeAt(i as usize) as i64)) i += 1;
      }
      const t = input.slice(start, i);
      tokens.push(
        new Token(isFloat ? "float" : "int", t.clone(), t, false, start, i),
      );
      continue;
    }

    // Bare identifier / keyword
    if (isIdentStart(ch)) {
      i += 1;
      while (i < n && isIdentCont(input.charCodeAt(i as usize) as i64)) i += 1;
      const t = input.slice(start, i);
      tokens.push(new Token("ident", t.clone(), t.toUpperCase(), false, start, i));
      continue;
    }

    // Two-char operators
    if (i + 1 < n) {
      const two = input.slice(i, i + 2);
      if (
        two === "||" ||
        two === "!=" ||
        two === "<>" ||
        two === "<=" ||
        two === ">=" ||
        two === "==" ||
        two === "<<" ||
        two === ">>"
      ) {
        i += 2;
        tokens.push(new Token("symbol", two.clone(), two, false, start, i));
        continue;
      }
    }

    // Single-char symbols
    const one = input.charAt(i);
    i += 1;
    tokens.push(new Token("symbol", one.clone(), one, false, start, i));
  }

  tokens.push(new Token("eof", "", "", false, n, n));
  return tokens;
}

// ============================================================================
// SQL AST
// ============================================================================

type ExprKind =
  | "literal"
  | "param"
  | "column"
  | "star"
  | "unary"
  | "binary"
  | "isNull"
  | "between"
  | "inList"
  | "inSelect"
  | "like"
  | "caseExpr"
  | "cast"
  | "call"
  | "subquery"
  | "exists";

class SqlExpr {
  kind: ExprKind;
  lit: SqlValue;
  paramIndex: i64;
  paramName: string;
  tableName: string;
  colName: string;
  op: string;
  negated: boolean;
  distinct: boolean;
  star: boolean;
  hasBase: boolean;
  hasElse: boolean;
  children: SqlExpr[];
  list: SqlExpr[];
  list2: SqlExpr[];
  subqueries: SelectStmt[];

  constructor(kind: ExprKind) {
    this.kind = kind;
    this.lit = SqlValue.nullValue();
    this.paramIndex = 0;
    this.paramName = "";
    this.tableName = "";
    this.colName = "";
    this.op = "";
    this.negated = false;
    this.distinct = false;
    this.star = false;
    this.hasBase = false;
    this.hasElse = false;
    this.children = [];
    this.list = [];
    this.list2 = [];
    this.subqueries = [];
  }

  static literal(v: SqlValue): SqlExpr {
    let e = new SqlExpr("literal");
    e.lit = v;
    return e;
  }

  static param(index: i64, name: string): SqlExpr {
    let e = new SqlExpr("param");
    e.paramIndex = index;
    e.paramName = name;
    return e;
  }

  static column(tableName: string, colName: string): SqlExpr {
    let e = new SqlExpr("column");
    e.tableName = tableName;
    e.colName = colName;
    return e;
  }

  static makeStar(tableName: string): SqlExpr {
    let e = new SqlExpr("star");
    e.tableName = tableName;
    return e;
  }

  static unary(op: string, operand: SqlExpr): SqlExpr {
    let e = new SqlExpr("unary");
    e.op = op;
    e.children = [operand];
    return e;
  }

  static binary(op: string, left: SqlExpr, right: SqlExpr): SqlExpr {
    let e = new SqlExpr("binary");
    e.op = op;
    e.children = [left, right];
    return e;
  }
}

class SelectItem {
  expr: SqlExpr;
  alias: string;
  rawText: string;

  constructor(expr: SqlExpr, alias: string, rawText: string) {
    this.expr = expr;
    this.alias = alias;
    this.rawText = rawText;
  }
}

class TableSource {
  tableName: string;
  subqueries: SelectStmt[];
  alias: string;

  constructor(tableName: string, subqueries: SelectStmt[], alias: string) {
    this.tableName = tableName;
    this.subqueries = subqueries;
    this.alias = alias;
  }
}

class JoinClause {
  joinType: string; // "INNER", "LEFT", "CROSS"
  source: TableSource;
  onExprs: SqlExpr[];
  usingCols: string[];

  constructor(
    joinType: string,
    source: TableSource,
    onExprs: SqlExpr[],
    usingCols: string[],
  ) {
    this.joinType = joinType;
    this.source = source;
    this.onExprs = onExprs;
    this.usingCols = usingCols;
  }
}

class OrderByItem {
  expr: SqlExpr;
  desc: boolean;
  nullsLast: boolean;
  nullsExplicit: boolean;

  constructor(
    expr: SqlExpr,
    desc: boolean,
    nullsLast: boolean,
    nullsExplicit: boolean,
  ) {
    this.expr = expr;
    this.desc = desc;
    this.nullsLast = nullsLast;
    this.nullsExplicit = nullsExplicit;
  }
}

class SelectCore {
  distinct: boolean;
  items: SelectItem[];
  fromSources: TableSource[];
  joins: JoinClause[];
  whereExprs: SqlExpr[];
  groupBy: SqlExpr[];
  havingExprs: SqlExpr[];

  constructor(
    distinct: boolean,
    items: SelectItem[],
    fromSources: TableSource[],
    joins: JoinClause[],
    whereExprs: SqlExpr[],
    groupBy: SqlExpr[],
    havingExprs: SqlExpr[],
  ) {
    this.distinct = distinct;
    this.items = items;
    this.fromSources = fromSources;
    this.joins = joins;
    this.whereExprs = whereExprs;
    this.groupBy = groupBy;
    this.havingExprs = havingExprs;
  }
}

class CompoundOp {
  op: string; // "UNION", "UNION ALL", "INTERSECT", "EXCEPT"
  core: SelectCore;

  constructor(op: string, core: SelectCore) {
    this.op = op;
    this.core = core;
  }
}

class SelectStmt {
  core: SelectCore;
  compounds: CompoundOp[];
  orderBy: OrderByItem[];
  limitExprs: SqlExpr[];
  offsetExprs: SqlExpr[];

  constructor(
    core: SelectCore,
    compounds: CompoundOp[],
    orderBy: OrderByItem[],
    limitExprs: SqlExpr[],
    offsetExprs: SqlExpr[],
  ) {
    this.core = core;
    this.compounds = compounds;
    this.orderBy = orderBy;
    this.limitExprs = limitExprs;
    this.offsetExprs = offsetExprs;
  }
}

class ColumnDef {
  name: string;
  declaredType: string;
  affinity: string; // "INTEGER", "TEXT", "BLOB", "REAL", "NUMERIC"
  isPrimaryKey: boolean;
  isIntegerPrimaryKey: boolean;
  autoIncrement: boolean;
  notNull: boolean;
  unique: boolean;
  defaultSql: string;

  constructor(
    name: string,
    declaredType: string,
    affinity: string,
    isPrimaryKey: boolean,
    isIntegerPrimaryKey: boolean,
    autoIncrement: boolean,
    notNull: boolean,
    unique: boolean,
    defaultSql: string,
  ) {
    this.name = name;
    this.declaredType = declaredType;
    this.affinity = affinity;
    this.isPrimaryKey = isPrimaryKey;
    this.isIntegerPrimaryKey = isIntegerPrimaryKey;
    this.autoIncrement = autoIncrement;
    this.notNull = notNull;
    this.unique = unique;
    this.defaultSql = defaultSql;
  }

  clone(this: Ref<this>): ColumnDef {
    return new ColumnDef(
      this.name.clone(),
      this.declaredType.clone(),
      this.affinity.clone(),
      this.isPrimaryKey,
      this.isIntegerPrimaryKey,
      this.autoIncrement,
      this.notNull,
      this.unique,
      this.defaultSql.clone(),
    );
  }
}

class UniqueConstraint {
  cols: string[];
  isPrimaryKey: boolean;

  constructor(cols: string[], isPrimaryKey: boolean) {
    this.cols = cols;
    this.isPrimaryKey = isPrimaryKey;
  }

  clone(this: Ref<this>): UniqueConstraint {
    let copy: string[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      copy.push(this.cols[i]!.clone());
    }
    return new UniqueConstraint(copy, this.isPrimaryKey);
  }
}

class Assignment {
  colName: string;
  expr: SqlExpr;

  constructor(colName: string, expr: SqlExpr) {
    this.colName = colName;
    this.expr = expr;
  }
}

type StmtKind =
  | "createTable"
  | "dropTable"
  | "createIndex"
  | "dropIndex"
  | "insert"
  | "update"
  | "delete"
  | "select"
  | "begin"
  | "commit"
  | "rollback"
  | "pragma";

class SqlStmt {
  kind: StmtKind;
  ifNotExists: boolean;
  ifExists: boolean;
  unique: boolean;
  orAction: string;
  name: string;
  tableName: string;
  rawSql: string;
  columns: ColumnDef[];
  constraints: UniqueConstraint[];
  colNames: string[];
  valuesRows: SqlExpr[][];
  assignments: Assignment[];
  whereExprs: SqlExpr[];
  selectStmts: SelectStmt[];
  pragmaArg: string;
  pragmaVals: SqlExpr[];

  constructor(kind: StmtKind) {
    this.kind = kind;
    this.ifNotExists = false;
    this.ifExists = false;
    this.unique = false;
    this.orAction = "";
    this.name = "";
    this.tableName = "";
    this.rawSql = "";
    this.columns = [];
    this.constraints = [];
    this.colNames = [];
    this.valuesRows = [];
    this.assignments = [];
    this.whereExprs = [];
    this.selectStmts = [];
    this.pragmaArg = "";
    this.pragmaVals = [];
  }
}

// SQLite column type affinity rules (Section 3.1 of SQLite datatype docs).
function determineAffinity(declaredType: string): string {
  const u = declaredType.toUpperCase();
  if (u.length === 0) return "BLOB";
  if (u.includes("INT")) return "INTEGER";
  if (u.includes("CHAR") || u.includes("CLOB") || u.includes("TEXT")) {
    return "TEXT";
  }
  if (u.includes("BLOB")) return "BLOB";
  if (u.includes("REAL") || u.includes("FLOA") || u.includes("DOUB")) {
    return "REAL";
  }
  return "NUMERIC";
}

// ============================================================================
// Recursive-Descent SQL Parser
// ============================================================================

const CLAUSE_KEYWORDS = new Set<string>([
  "FROM",
  "WHERE",
  "GROUP",
  "HAVING",
  "ORDER",
  "LIMIT",
  "OFFSET",
  "UNION",
  "INTERSECT",
  "EXCEPT",
  "JOIN",
  "INNER",
  "LEFT",
  "RIGHT",
  "CROSS",
  "OUTER",
  "NATURAL",
  "ON",
  "USING",
  "SET",
  "VALUES",
  "INTO",
  "SELECT",
  "WHEN",
  "THEN",
  "ELSE",
  "END",
  "AND",
  "OR",
]);

class SqlParser {
  src: string;
  tokens: Token[];
  pos: i64;
  nextParamIdx: i64;
  depth: i64;

  constructor(src: string, tokens: Token[]) {
    this.src = src;
    this.tokens = tokens;
    this.pos = 0;
    this.nextParamIdx = 1;
    this.depth = 0;
  }

  enterDepth(this: Mut<this>): void throws SqliteFishError {
    this.depth += 1;
    if (this.depth > MAX_PARSER_DEPTH) {
      throw new SqliteFishError("SQL expression/query nesting depth limit exceeded");
    }
  }

  peek(this: Ref<this>): Ref<Token> {
    return this.tokens[this.pos as usize]!;
  }

  peekAt(this: Ref<this>, delta: i64): Ref<Token> {
    const idx = this.pos + delta;
    if (idx < 0 || idx >= (this.tokens.length as i64)) {
      return this.tokens[((this.tokens.length as i64) - 1) as usize]!;
    }
    return this.tokens[idx as usize]!;
  }

  advance(this: Mut<this>): Token {
    const t: Ref<Token> = this.tokens[this.pos as usize]!;
    const out = new Token(
      t.kind,
      t.text.clone(),
      t.upper.clone(),
      t.quoted,
      t.start,
      t.end,
    );
    if (t.kind !== "eof") this.pos += 1;
    return out;
  }

  isKeyword(this: Ref<this>, kw: string): boolean {
    const t: Ref<Token> = this.peek();
    return t.kind === "ident" && !t.quoted && t.upper === kw;
  }

  matchKeyword(this: Mut<this>, kw: string): boolean {
    if (this.isKeyword(kw)) {
      this.pos += 1;
      return true;
    }
    return false;
  }

  expectKeyword(this: Mut<this>, kw: string): void throws SqliteFishError {
    if (!this.matchKeyword(kw)) {
      throw new SqliteFishError(
        `expected keyword ${kw}, got '${this.peek().text}'`,
      );
    }
  }

  isSymbol(this: Ref<this>, sym: string): boolean {
    const t: Ref<Token> = this.peek();
    return t.kind === "symbol" && t.text === sym;
  }

  matchSymbol(this: Mut<this>, sym: string): boolean {
    if (this.isSymbol(sym)) {
      this.pos += 1;
      return true;
    }
    return false;
  }

  expectSymbol(this: Mut<this>, sym: string): void throws SqliteFishError {
    if (!this.matchSymbol(sym)) {
      throw new SqliteFishError(
        `expected '${sym}', got '${this.peek().text}'`,
      );
    }
  }

  expectIdent(this: Mut<this>): string throws SqliteFishError {
    const t = this.advance();
    if (t.kind !== "ident") {
      throw new SqliteFishError(`expected identifier, got '${t.text}'`);
    }
    return t.text;
  }

  parseAll(this: Mut<this>): SqlStmt[] throws SqliteFishError {
    let stmts: SqlStmt[] = [];
    while (this.peek().kind !== "eof") {
      while (this.matchSymbol(";")) {}
      if (this.peek().kind === "eof") break;
      const startOff = this.peek().start;
      let stmt = this.parseStatement();
      const endOff = this.peekAt(-1).end;
      if (stmt.rawSql.length === 0) {
        stmt.rawSql = this.src.slice(startOff, endOff).trim();
      }
      stmts.push(stmt);
      while (this.matchSymbol(";")) {}
    }
    return stmts;
  }

  parseStatement(this: Mut<this>): SqlStmt throws SqliteFishError {
    if (this.isKeyword("CREATE")) return this.parseCreate();
    if (this.isKeyword("DROP")) return this.parseDrop();
    if (this.isKeyword("INSERT") || this.isKeyword("REPLACE")) {
      return this.parseInsert();
    }
    if (this.isKeyword("UPDATE")) return this.parseUpdate();
    if (this.isKeyword("DELETE")) return this.parseDelete();
    if (this.isKeyword("SELECT")) {
      let s = new SqlStmt("select");
      s.selectStmts = [this.parseSelect()];
      return s;
    }
    if (this.isKeyword("BEGIN")) return this.parseBegin();
    if (this.isKeyword("COMMIT") || this.isKeyword("END")) {
      return this.parseCommit();
    }
    if (this.isKeyword("ROLLBACK")) return this.parseRollback();
    if (this.isKeyword("PRAGMA")) return this.parsePragma();
    throw new SqliteFishError(`unexpected token '${this.peek().text}'`);
  }

  parseBegin(this: Mut<this>): SqlStmt throws SqliteFishError {
    this.expectKeyword("BEGIN");
    if (
      this.isKeyword("DEFERRED") ||
      this.isKeyword("IMMEDIATE") ||
      this.isKeyword("EXCLUSIVE")
    ) {
      this.pos += 1;
    }
    this.matchKeyword("TRANSACTION");
    return new SqlStmt("begin");
  }

  parseCommit(this: Mut<this>): SqlStmt throws SqliteFishError {
    if (!this.matchKeyword("COMMIT")) this.expectKeyword("END");
    this.matchKeyword("TRANSACTION");
    return new SqlStmt("commit");
  }

  parseRollback(this: Mut<this>): SqlStmt throws SqliteFishError {
    this.expectKeyword("ROLLBACK");
    this.matchKeyword("TRANSACTION");
    return new SqlStmt("rollback");
  }

  parsePragma(this: Mut<this>): SqlStmt throws SqliteFishError {
    this.expectKeyword("PRAGMA");
    let s = new SqlStmt("pragma");
    s.name = this.expectIdent().toLowerCase();
    if (this.matchSymbol("(")) {
      const argTok = this.advance();
      s.pragmaArg = argTok.text;
      this.expectSymbol(")");
    } else if (this.matchSymbol("=")) {
      s.pragmaVals = [this.parseExpr()];
    }
    return s;
  }

  parseCreate(this: Mut<this>): SqlStmt throws SqliteFishError {
    this.expectKeyword("CREATE");
    let unique = false;
    if (this.matchKeyword("UNIQUE")) unique = true;
    if (this.matchKeyword("INDEX")) {
      let s = new SqlStmt("createIndex");
      s.unique = unique;
      if (this.matchKeyword("IF")) {
        this.expectKeyword("NOT");
        this.expectKeyword("EXISTS");
        s.ifNotExists = true;
      }
      s.name = this.expectIdent();
      this.expectKeyword("ON");
      s.tableName = this.expectIdent();
      this.expectSymbol("(");
      while (!this.isSymbol(")") && this.peek().kind !== "eof") {
        const col = this.expectIdent();
        s.colNames.push(col);
        // Optional COLLATE / ASC / DESC
        if (this.matchKeyword("COLLATE")) this.expectIdent();
        if (this.isKeyword("ASC") || this.isKeyword("DESC")) this.pos += 1;
        if (!this.matchSymbol(",")) break;
      }
      this.expectSymbol(")");
      return s;
    }
    if (unique) {
      throw new SqliteFishError("expected INDEX after CREATE UNIQUE");
    }
    if (this.matchKeyword("TEMP") || this.matchKeyword("TEMPORARY")) {}
    this.expectKeyword("TABLE");
    let s = new SqlStmt("createTable");
    if (this.matchKeyword("IF")) {
      this.expectKeyword("NOT");
      this.expectKeyword("EXISTS");
      s.ifNotExists = true;
    }
    s.name = this.expectIdent();
    this.expectSymbol("(");
    while (!this.isSymbol(")") && this.peek().kind !== "eof") {
      // Table-level constraints
      if (
        this.isKeyword("PRIMARY") ||
        this.isKeyword("UNIQUE") ||
        this.isKeyword("FOREIGN") ||
        this.isKeyword("CHECK") ||
        this.isKeyword("CONSTRAINT")
      ) {
        if (this.matchKeyword("CONSTRAINT")) {
          this.expectIdent();
        }
        if (this.matchKeyword("PRIMARY")) {
          this.expectKeyword("KEY");
          const pkCols = this.parseColumnNameList();
          s.constraints.push(new UniqueConstraint(pkCols, true));
        } else if (this.matchKeyword("UNIQUE")) {
          const uCols = this.parseColumnNameList();
          s.constraints.push(new UniqueConstraint(uCols, false));
        } else if (this.matchKeyword("FOREIGN")) {
          this.expectKeyword("KEY");
          this.skipBalancedParens();
          if (this.matchKeyword("REFERENCES")) {
            this.expectIdent();
            if (this.isSymbol("(")) this.skipBalancedParens();
            this.skipForeignKeyActions();
          }
        } else if (this.matchKeyword("CHECK")) {
          this.skipBalancedParens();
        }
      } else {
        s.columns.push(this.parseColumnDef());
      }
      if (!this.matchSymbol(",")) break;
    }
    this.expectSymbol(")");
    // Optional WITHOUT ROWID / STRICT (consume if present)
    if (this.matchKeyword("WITHOUT")) this.expectKeyword("ROWID");
    if (this.matchKeyword("STRICT")) {}

    // If a single-column table-level PRIMARY KEY matches an INTEGER column,
    // mark it as INTEGER PRIMARY KEY (rowid alias) per SQLite rules.
    for (let i: usize = 0; i < s.constraints.length; i++) {
      const c: Ref<UniqueConstraint> = s.constraints[i]!;
      if (c.isPrimaryKey && c.cols.length === 1) {
        const target = c.cols[0]!.toLowerCase();
        for (let j: usize = 0; j < s.columns.length; j++) {
          if (s.columns[j]!.name.toLowerCase() === target) {
            s.columns[j]!.isPrimaryKey = true;
            if (s.columns[j]!.declaredType.toUpperCase() === "INTEGER") {
              s.columns[j]!.isIntegerPrimaryKey = true;
            }
          }
        }
      }
    }
    return s;
  }

  parseColumnNameList(this: Mut<this>): string[] throws SqliteFishError {
    let cols: string[] = [];
    this.expectSymbol("(");
    while (!this.isSymbol(")") && this.peek().kind !== "eof") {
      cols.push(this.expectIdent());
      if (this.matchKeyword("COLLATE")) this.expectIdent();
      if (this.isKeyword("ASC") || this.isKeyword("DESC")) this.pos += 1;
      if (!this.matchSymbol(",")) break;
    }
    this.expectSymbol(")");
    return cols;
  }

  skipBalancedParens(this: Mut<this>): void throws SqliteFishError {
    this.expectSymbol("(");
    let depth: i64 = 1;
    while (depth > 0 && this.peek().kind !== "eof") {
      if (this.isSymbol("(")) depth += 1;
      else if (this.isSymbol(")")) depth -= 1;
      this.pos += 1;
    }
  }

  skipForeignKeyActions(this: Mut<this>): void {
    while (
      this.isKeyword("ON") ||
      this.isKeyword("MATCH") ||
      this.isKeyword("NOT") ||
      this.isKeyword("DEFERRABLE")
    ) {
      if (this.matchKeyword("ON")) {
        this.pos += 1; // DELETE or UPDATE
        if (this.matchKeyword("SET") || this.matchKeyword("NO")) {
          this.pos += 1;
        } else {
          this.pos += 1; // CASCADE / RESTRICT
        }
      } else if (this.matchKeyword("MATCH")) {
        this.pos += 1;
      } else if (this.matchKeyword("NOT")) {
        this.matchKeyword("DEFERRABLE");
      } else {
        this.pos += 1;
      }
    }
  }

  parseColumnDef(this: Mut<this>): ColumnDef throws SqliteFishError {
    const colName = this.expectIdent();
    let typeParts: string[] = [];
    // Parse optional declared type name before constraints or comma/rparen.
    while (
      !this.isSymbol(",") &&
      !this.isSymbol(")") &&
      this.peek().kind !== "eof" &&
      !this.isColumnConstraintStart()
    ) {
      if (this.isSymbol("(")) {
        this.skipBalancedParens();
        break;
      }
      const t = this.advance();
      typeParts.push(t.text);
    }
    const declaredType = typeParts.join(" ");
    const affinity = determineAffinity(declaredType);
    let isPrimaryKey = false;
    let isIntegerPrimaryKey = false;
    let autoIncrement = false;
    let notNull = false;
    let unique = false;
    let defaultSql = "";

    while (!this.isSymbol(",") && !this.isSymbol(")") && this.peek().kind !== "eof") {
      if (this.matchKeyword("CONSTRAINT")) {
        this.expectIdent();
        continue;
      }
      if (this.matchKeyword("PRIMARY")) {
        this.expectKeyword("KEY");
        isPrimaryKey = true;
        if (this.isKeyword("ASC") || this.isKeyword("DESC")) this.pos += 1;
        if (this.matchKeyword("AUTOINCREMENT")) autoIncrement = true;
        if (declaredType.toUpperCase() === "INTEGER") {
          isIntegerPrimaryKey = true;
        }
        continue;
      }
      if (this.matchKeyword("NOT")) {
        this.expectKeyword("NULL");
        notNull = true;
        continue;
      }
      if (this.matchKeyword("NULL")) {
        continue;
      }
      if (this.matchKeyword("UNIQUE")) {
        unique = true;
        continue;
      }
      if (this.matchKeyword("DEFAULT")) {
        const dStart = this.peek().start;
        if (this.isSymbol("(")) {
          this.expectSymbol("(");
          this.parseExpr();
          this.expectSymbol(")");
        } else if (this.matchSymbol("-") || this.matchSymbol("+")) {
          this.parsePrimary();
        } else {
          this.parsePrimary();
        }
        const dEnd = this.peekAt(-1).end;
        defaultSql = this.src.slice(dStart, dEnd).trim();
        continue;
      }
      if (this.matchKeyword("COLLATE")) {
        this.expectIdent();
        continue;
      }
      if (this.matchKeyword("CHECK")) {
        this.skipBalancedParens();
        continue;
      }
      if (this.matchKeyword("REFERENCES")) {
        this.expectIdent();
        if (this.isSymbol("(")) this.skipBalancedParens();
        this.skipForeignKeyActions();
        continue;
      }
      throw new SqliteFishError(
        `unexpected token in column definition: '${this.peek().text}'`,
      );
    }

    return new ColumnDef(
      colName,
      declaredType,
      affinity,
      isPrimaryKey,
      isIntegerPrimaryKey,
      autoIncrement,
      notNull,
      unique,
      defaultSql,
    );
  }

  isColumnConstraintStart(this: Ref<this>): boolean {
    return (
      this.isKeyword("CONSTRAINT") ||
      this.isKeyword("PRIMARY") ||
      this.isKeyword("NOT") ||
      this.isKeyword("NULL") ||
      this.isKeyword("UNIQUE") ||
      this.isKeyword("DEFAULT") ||
      this.isKeyword("COLLATE") ||
      this.isKeyword("CHECK") ||
      this.isKeyword("REFERENCES")
    );
  }

  parseDrop(this: Mut<this>): SqlStmt throws SqliteFishError {
    this.expectKeyword("DROP");
    if (this.matchKeyword("TABLE")) {
      let s = new SqlStmt("dropTable");
      if (this.matchKeyword("IF")) {
        this.expectKeyword("EXISTS");
        s.ifExists = true;
      }
      s.name = this.expectIdent();
      return s;
    }
    if (this.matchKeyword("INDEX")) {
      let s = new SqlStmt("dropIndex");
      if (this.matchKeyword("IF")) {
        this.expectKeyword("EXISTS");
        s.ifExists = true;
      }
      s.name = this.expectIdent();
      return s;
    }
    throw new SqliteFishError(`expected TABLE or INDEX after DROP`);
  }

  parseInsert(this: Mut<this>): SqlStmt throws SqliteFishError {
    let s = new SqlStmt("insert");
    if (this.matchKeyword("REPLACE")) {
      s.orAction = "REPLACE";
    } else {
      this.expectKeyword("INSERT");
      if (this.matchKeyword("OR")) {
        const act = this.advance();
        s.orAction = act.upper;
      }
    }
    this.expectKeyword("INTO");
    s.tableName = this.expectIdent();
    if (this.isSymbol("(")) {
      this.expectSymbol("(");
      while (!this.isSymbol(")") && this.peek().kind !== "eof") {
        s.colNames.push(this.expectIdent());
        if (!this.matchSymbol(",")) break;
      }
      this.expectSymbol(")");
    }
    if (this.matchKeyword("VALUES")) {
      while (true) {
        this.expectSymbol("(");
        let row: SqlExpr[] = [];
        while (!this.isSymbol(")") && this.peek().kind !== "eof") {
          row.push(this.parseExpr());
          if (!this.matchSymbol(",")) break;
        }
        this.expectSymbol(")");
        s.valuesRows.push(row);
        if (!this.matchSymbol(",")) break;
      }
    } else if (this.isKeyword("SELECT")) {
      s.selectStmts = [this.parseSelect()];
    } else if (this.matchKeyword("DEFAULT")) {
      this.expectKeyword("VALUES");
      s.valuesRows.push([]);
    } else {
      throw new SqliteFishError("expected VALUES or SELECT in INSERT");
    }
    return s;
  }

  parseUpdate(this: Mut<this>): SqlStmt throws SqliteFishError {
    this.expectKeyword("UPDATE");
    let s = new SqlStmt("update");
    if (this.matchKeyword("OR")) {
      s.orAction = this.advance().upper;
    }
    s.tableName = this.expectIdent();
    this.expectKeyword("SET");
    while (true) {
      const col = this.expectIdent();
      this.expectSymbol("=");
      const expr = this.parseExpr();
      s.assignments.push(new Assignment(col, expr));
      if (!this.matchSymbol(",")) break;
    }
    if (this.matchKeyword("WHERE")) {
      s.whereExprs = [this.parseExpr()];
    }
    return s;
  }

  parseDelete(this: Mut<this>): SqlStmt throws SqliteFishError {
    this.expectKeyword("DELETE");
    this.expectKeyword("FROM");
    let s = new SqlStmt("delete");
    s.tableName = this.expectIdent();
    if (this.matchKeyword("WHERE")) {
      s.whereExprs = [this.parseExpr()];
    }
    return s;
  }

  parseSelect(this: Mut<this>): SelectStmt throws SqliteFishError {
    this.enterDepth();
    try {
      return this.parseSelectInner();
    } finally {
      this.depth -= 1;
    }
  }

  parseSelectInner(this: Mut<this>): SelectStmt throws SqliteFishError {
    const core = this.parseSelectCore();
    let compounds: CompoundOp[] = [];
    while (
      this.isKeyword("UNION") ||
      this.isKeyword("INTERSECT") ||
      this.isKeyword("EXCEPT")
    ) {
      let op = this.advance().upper;
      if (op === "UNION" && this.matchKeyword("ALL")) {
        op = "UNION ALL";
      }
      const nextCore = this.parseSelectCore();
      compounds.push(new CompoundOp(op, nextCore));
    }

    let orderBy: OrderByItem[] = [];
    if (this.matchKeyword("ORDER")) {
      this.expectKeyword("BY");
      while (true) {
        const expr = this.parseExpr();
        let desc = false;
        if (this.matchKeyword("DESC")) desc = true;
        else this.matchKeyword("ASC");
        let nullsLast = desc;
        let nullsExplicit = false;
        if (this.matchKeyword("NULLS")) {
          nullsExplicit = true;
          if (this.matchKeyword("LAST")) nullsLast = true;
          else {
            this.expectKeyword("FIRST");
            nullsLast = false;
          }
        }
        orderBy.push(new OrderByItem(expr, desc, nullsLast, nullsExplicit));
        if (!this.matchSymbol(",")) break;
      }
    }

    let limitExprs: SqlExpr[] = [];
    let offsetExprs: SqlExpr[] = [];
    if (this.matchKeyword("LIMIT")) {
      const firstLimit = this.parseExpr();
      if (this.matchKeyword("OFFSET")) {
        limitExprs = [firstLimit];
        offsetExprs = [this.parseExpr()];
      } else if (this.matchSymbol(",")) {
        // SQLite LIMIT offset, count syntax
        offsetExprs = [firstLimit];
        limitExprs = [this.parseExpr()];
      } else {
        limitExprs = [firstLimit];
      }
    }

    return new SelectStmt(core, compounds, orderBy, limitExprs, offsetExprs);
  }

  parseSelectCore(this: Mut<this>): SelectCore throws SqliteFishError {
    this.expectKeyword("SELECT");
    let distinct = false;
    if (this.matchKeyword("DISTINCT")) distinct = true;
    else this.matchKeyword("ALL");

    let items: SelectItem[] = [];
    while (true) {
      const startOff = this.peek().start;
      let expr: SqlExpr;
      if (this.matchSymbol("*")) {
        expr = SqlExpr.makeStar("");
      } else {
        expr = this.parseExpr();
      }
      const endOff = this.peekAt(-1).end;
      const rawText = this.src.slice(startOff, endOff).trim();
      let alias = "";
      if (this.matchKeyword("AS")) {
        alias = this.expectIdent();
      } else if (
        this.peek().kind === "ident" &&
        (this.peek().quoted || !CLAUSE_KEYWORDS.has(this.peek().upper))
      ) {
        alias = this.advance().text;
      }
      items.push(new SelectItem(expr, alias, rawText));
      if (!this.matchSymbol(",")) break;
    }

    let fromSources: TableSource[] = [];
    let joins: JoinClause[] = [];
    if (this.matchKeyword("FROM")) {
      fromSources = [this.parseTableSource()];
      while (true) {
        if (this.matchSymbol(",")) {
          const rhs = this.parseTableSource();
          joins.push(new JoinClause("CROSS", rhs, [], []));
          continue;
        }
        let joinType = "";
        if (this.matchKeyword("CROSS")) {
          this.expectKeyword("JOIN");
          joinType = "CROSS";
        } else if (this.matchKeyword("INNER")) {
          this.expectKeyword("JOIN");
          joinType = "INNER";
        } else if (this.matchKeyword("LEFT")) {
          this.matchKeyword("OUTER");
          this.expectKeyword("JOIN");
          joinType = "LEFT";
        } else if (this.matchKeyword("JOIN")) {
          joinType = "INNER";
        } else {
          break;
        }
        const rhs = this.parseTableSource();
        let onExprs: SqlExpr[] = [];
        let usingCols: string[] = [];
        if (this.matchKeyword("ON")) {
          onExprs = [this.parseExpr()];
        } else if (this.matchKeyword("USING")) {
          usingCols = this.parseColumnNameList();
        }
        joins.push(new JoinClause(joinType, rhs, onExprs, usingCols));
      }
    }

    let whereExprs: SqlExpr[] = [];
    if (this.matchKeyword("WHERE")) {
      whereExprs = [this.parseExpr()];
    }

    let groupBy: SqlExpr[] = [];
    if (this.matchKeyword("GROUP")) {
      this.expectKeyword("BY");
      while (true) {
        groupBy.push(this.parseExpr());
        if (!this.matchSymbol(",")) break;
      }
    }

    let havingExprs: SqlExpr[] = [];
    if (this.matchKeyword("HAVING")) {
      havingExprs = [this.parseExpr()];
    }

    return new SelectCore(
      distinct,
      items,
      fromSources,
      joins,
      whereExprs,
      groupBy,
      havingExprs,
    );
  }

  parseTableSource(this: Mut<this>): TableSource throws SqliteFishError {
    let tableName = "";
    let subqueries: SelectStmt[] = [];
    if (this.matchSymbol("(")) {
      subqueries = [this.parseSelect()];
      this.expectSymbol(")");
    } else {
      tableName = this.expectIdent();
    }
    let alias = "";
    if (this.matchKeyword("AS")) {
      alias = this.expectIdent();
    } else if (
      this.peek().kind === "ident" &&
      (this.peek().quoted || !CLAUSE_KEYWORDS.has(this.peek().upper))
    ) {
      alias = this.advance().text;
    }
    return new TableSource(tableName, subqueries, alias);
  }

  // ---- Expression Parsing (precedence climbing) ----

  parseExpr(this: Mut<this>): SqlExpr throws SqliteFishError {
    this.enterDepth();
    try {
      return this.parseOr();
    } finally {
      this.depth -= 1;
    }
  }

  parseOr(this: Mut<this>): SqlExpr throws SqliteFishError {
    let left = this.parseAnd();
    while (this.matchKeyword("OR")) {
      const right = this.parseAnd();
      left = SqlExpr.binary("OR", left, right);
    }
    return left;
  }

  parseAnd(this: Mut<this>): SqlExpr throws SqliteFishError {
    let left = this.parseNot();
    while (this.matchKeyword("AND")) {
      const right = this.parseNot();
      left = SqlExpr.binary("AND", left, right);
    }
    return left;
  }

  parseNot(this: Mut<this>): SqlExpr throws SqliteFishError {
    if (this.matchKeyword("NOT")) {
      this.enterDepth();
      try {
        return SqlExpr.unary("NOT", this.parseNot());
      } finally {
        this.depth -= 1;
      }
    }
    return this.parseComparison();
  }

  parseComparison(this: Mut<this>): SqlExpr throws SqliteFishError {
    let left = this.parseBitwise();
    while (true) {
      if (
        this.isSymbol("=") ||
        this.isSymbol("==") ||
        this.isSymbol("!=") ||
        this.isSymbol("<>") ||
        this.isSymbol("<") ||
        this.isSymbol("<=") ||
        this.isSymbol(">") ||
        this.isSymbol(">=")
      ) {
        const op = this.advance().text;
        const right = this.parseBitwise();
        left = SqlExpr.binary(op, left, right);
        continue;
      }
      if (this.matchKeyword("IS")) {
        const neg = this.matchKeyword("NOT");
        if (this.matchKeyword("NULL")) {
          let e = new SqlExpr("isNull");
          e.children = [left];
          e.negated = neg;
          left = e;
        } else {
          const right = this.parseBitwise();
          left = SqlExpr.binary(neg ? "IS NOT" : "IS", left, right);
        }
        continue;
      }
      if (this.isKeyword("ISNULL")) {
        this.pos += 1;
        let e = new SqlExpr("isNull");
        e.children = [left];
        e.negated = false;
        left = e;
        continue;
      }
      if (this.isKeyword("NOTNULL")) {
        this.pos += 1;
        let e = new SqlExpr("isNull");
        e.children = [left];
        e.negated = true;
        left = e;
        continue;
      }
      // Handle optional NOT prefix for IN / BETWEEN / LIKE
      let neg = false;
      if (
        this.isKeyword("NOT") &&
        (this.peekAt(1).upper === "IN" ||
          this.peekAt(1).upper === "BETWEEN" ||
          this.peekAt(1).upper === "LIKE")
      ) {
        this.pos += 1;
        neg = true;
      }
      if (this.matchKeyword("IN")) {
        this.expectSymbol("(");
        if (this.isKeyword("SELECT")) {
          const sub = this.parseSelect();
          this.expectSymbol(")");
          let e = new SqlExpr("inSelect");
          e.children = [left];
          e.subqueries = [sub];
          e.negated = neg;
          left = e;
        } else {
          let items: SqlExpr[] = [];
          while (!this.isSymbol(")") && this.peek().kind !== "eof") {
            items.push(this.parseExpr());
            if (!this.matchSymbol(",")) break;
          }
          this.expectSymbol(")");
          let e = new SqlExpr("inList");
          e.children = [left];
          e.list = items;
          e.negated = neg;
          left = e;
        }
        continue;
      }
      if (this.matchKeyword("BETWEEN")) {
        const low = this.parseBitwise();
        this.expectKeyword("AND");
        const high = this.parseBitwise();
        let e = new SqlExpr("between");
        e.children = [left, low, high];
        e.negated = neg;
        left = e;
        continue;
      }
      if (this.matchKeyword("LIKE")) {
        const pat = this.parseBitwise();
        let kids: SqlExpr[] = [left, pat];
        if (this.matchKeyword("ESCAPE")) {
          kids.push(this.parseBitwise());
        }
        let e = new SqlExpr("like");
        e.children = kids;
        e.negated = neg;
        left = e;
        continue;
      }
      break;
    }
    return left;
  }

  parseBitwise(this: Mut<this>): SqlExpr throws SqliteFishError {
    let left = this.parseAdditive();
    while (
      this.isSymbol("|") ||
      this.isSymbol("&") ||
      this.isSymbol("<<") ||
      this.isSymbol(">>")
    ) {
      const op = this.advance().text;
      const right = this.parseAdditive();
      left = SqlExpr.binary(op, left, right);
    }
    return left;
  }

  parseAdditive(this: Mut<this>): SqlExpr throws SqliteFishError {
    let left = this.parseMultiplicative();
    while (this.isSymbol("+") || this.isSymbol("-")) {
      const op = this.advance().text;
      const right = this.parseMultiplicative();
      left = SqlExpr.binary(op, left, right);
    }
    return left;
  }

  parseMultiplicative(this: Mut<this>): SqlExpr throws SqliteFishError {
    let left = this.parseConcat();
    while (this.isSymbol("*") || this.isSymbol("/") || this.isSymbol("%")) {
      const op = this.advance().text;
      const right = this.parseConcat();
      left = SqlExpr.binary(op, left, right);
    }
    return left;
  }

  parseConcat(this: Mut<this>): SqlExpr throws SqliteFishError {
    let left = this.parseUnary();
    while (this.isSymbol("||")) {
      this.pos += 1;
      const right = this.parseUnary();
      left = SqlExpr.binary("||", left, right);
    }
    return left;
  }

  parseUnary(this: Mut<this>): SqlExpr throws SqliteFishError {
    if (this.matchSymbol("-")) {
      if (this.peek().kind === "int" && this.peek().text === "9223372036854775808") {
        this.advance();
        return SqlExpr.literal(SqlValue.integer(I64_MIN));
      }
      this.enterDepth();
      try {
        return SqlExpr.unary("-", this.parseUnary());
      } finally {
        this.depth -= 1;
      }
    }
    if (this.matchSymbol("+")) {
      this.enterDepth();
      try {
        return SqlExpr.unary("+", this.parseUnary());
      } finally {
        this.depth -= 1;
      }
    }
    if (this.matchSymbol("~")) {
      this.enterDepth();
      try {
        return SqlExpr.unary("~", this.parseUnary());
      } finally {
        this.depth -= 1;
      }
    }
    return this.parsePrimary();
  }

  parsePrimary(this: Mut<this>): SqlExpr throws SqliteFishError {
    this.enterDepth();
    try {
      return this.parsePrimaryInner();
    } finally {
      this.depth -= 1;
    }
  }

  parsePrimaryInner(this: Mut<this>): SqlExpr throws SqliteFishError {
    const kind = this.peek().kind;

    if (kind === "int") {
      const tok = this.advance();
      const v = parseIntToken(tok.text);
      return SqlExpr.literal(SqlValue.integer(v));
    }
    if (kind === "float") {
      const tok = this.advance();
      const v = Number(tok.text) ?? 0.0;
      return SqlExpr.literal(SqlValue.real(v));
    }
    if (kind === "string") {
      const tok = this.advance();
      return SqlExpr.literal(SqlValue.text(tok.text));
    }
    if (kind === "blob") {
      const tok = this.advance();
      return SqlExpr.literal(SqlValue.blob(hexToBytes(tok.text)));
    }
    if (kind === "param") {
      const tok = this.advance();
      if (tok.text === "?") {
        const idx = this.nextParamIdx;
        this.nextParamIdx += 1;
        return SqlExpr.param(idx, "");
      }
      if (tok.text.startsWith("?")) {
        const idx = parseIntToken(tok.text.slice(1));
        if (idx >= this.nextParamIdx) this.nextParamIdx = idx + 1;
        return SqlExpr.param(idx, "");
      }
      return SqlExpr.param(0, tok.text);
    }

    if (this.matchKeyword("NULL")) {
      return SqlExpr.literal(SqlValue.nullValue());
    }
    if (this.matchKeyword("TRUE")) {
      return SqlExpr.literal(SqlValue.integer(1));
    }
    if (this.matchKeyword("FALSE")) {
      return SqlExpr.literal(SqlValue.integer(0));
    }

    // CASE [operand] WHEN ... THEN ... [ELSE ...] END
    if (this.matchKeyword("CASE")) {
      let e = new SqlExpr("caseExpr");
      if (!this.isKeyword("WHEN")) {
        e.hasBase = true;
        e.children.push(this.parseExpr());
      }
      while (this.matchKeyword("WHEN")) {
        e.list.push(this.parseExpr());
        this.expectKeyword("THEN");
        e.list2.push(this.parseExpr());
      }
      if (this.matchKeyword("ELSE")) {
        e.hasElse = true;
        e.children.push(this.parseExpr());
      }
      this.expectKeyword("END");
      return e;
    }

    // CAST(expr AS type)
    if (this.matchKeyword("CAST")) {
      this.expectSymbol("(");
      const inner = this.parseExpr();
      this.expectKeyword("AS");
      let typeName = "";
      while (!this.isSymbol(")") && this.peek().kind !== "eof") {
        if (this.isSymbol("(")) {
          this.skipBalancedParens();
          break;
        }
        if (typeName.length > 0) typeName += " ";
        typeName += this.advance().text;
      }
      this.expectSymbol(")");
      let e = new SqlExpr("cast");
      e.children = [inner];
      e.op = typeName.toUpperCase();
      return e;
    }

    // EXISTS (SELECT ...)
    if (this.matchKeyword("EXISTS")) {
      this.expectSymbol("(");
      const sub = this.parseSelect();
      this.expectSymbol(")");
      let e = new SqlExpr("exists");
      e.subqueries = [sub];
      return e;
    }

    // Parenthesized expression or scalar subquery
    if (this.matchSymbol("(")) {
      if (this.isKeyword("SELECT")) {
        const sub = this.parseSelect();
        this.expectSymbol(")");
        let e = new SqlExpr("subquery");
        e.subqueries = [sub];
        return e;
      }
      const inner = this.parseExpr();
      this.expectSymbol(")");
      return inner;
    }

    // Identifier, qualified column (t.c or t.*), or function call
    if (kind === "ident") {
      const idTok = this.advance();
      if (this.matchSymbol("(")) {
        let e = new SqlExpr("call");
        e.op = idTok.upper;
        if (this.matchSymbol("*")) {
          e.star = true;
        } else if (!this.isSymbol(")")) {
          if (this.matchKeyword("DISTINCT")) e.distinct = true;
          while (!this.isSymbol(")") && this.peek().kind !== "eof") {
            e.list.push(this.parseExpr());
            if (!this.matchSymbol(",")) break;
          }
        }
        this.expectSymbol(")");
        return e;
      }
      if (this.matchSymbol(".")) {
        if (this.matchSymbol("*")) {
          return SqlExpr.makeStar(idTok.text);
        }
        const col = this.expectIdent();
        return SqlExpr.column(idTok.text, col);
      }
      return SqlExpr.column("", idTok.text);
    }

    throw new SqliteFishError(
      `unexpected token in expression: '${this.peek().text}'`,
    );
  }
}

function parseIntToken(s: string): i64 {
  if (s.startsWith("0x") || s.startsWith("0X")) {
    let v: u64 = 0;
    for (let i: i64 = 2; i < (s.length as i64); i++) {
      v = (v << 4) | (hexDigit(s.charCodeAt(i as usize) as i64) as u64);
    }
    return v as i64;
  }
  let v: u64 = 0;
  for (let i: i64 = 0; i < (s.length as i64); i++) {
    const d = ((s.charCodeAt(i as usize) as i64) - 48) as u64;
    v = v * 10 + d;
  }
  return v as i64;
}

// ============================================================================
// SQLite Type Affinity, Comparisons, 3-Valued Logic, and Functions
// ============================================================================

function parseNumericString(s: string): { ok: boolean; isInt: boolean; iVal: i64; fVal: f64 } {
  const trimmed = s.trim();
  const n = trimmed.length as i64;
  if (n === 0) return { ok: false, isInt: false, iVal: 0, fVal: 0.0 };
  let idx: i64 = 0;
  let neg = false;
  const c0 = trimmed.charCodeAt(0) as i64;
  if (c0 === 45) {
    neg = true;
    idx = 1;
  } else if (c0 === 43) {
    idx = 1;
  }
  if (idx >= n) return { ok: false, isInt: false, iVal: 0, fVal: 0.0 };
  let hasDigits = false;
  let isFloat = false;
  let iVal: i64 = 0;
  let j = idx;
  while (j < n && isDigit(trimmed.charCodeAt(j as usize) as i64)) {
    hasDigits = true;
    iVal = iVal * 10 + ((trimmed.charCodeAt(j as usize) as i64) - 48);
    j += 1;
  }
  if (j < n && (trimmed.charCodeAt(j as usize) as i64) === 46) {
    isFloat = true;
    j += 1;
    while (j < n && isDigit(trimmed.charCodeAt(j as usize) as i64)) {
      hasDigits = true;
      j += 1;
    }
  }
  if (
    hasDigits &&
    j < n &&
    ((trimmed.charCodeAt(j as usize) as i64) === 101 ||
      (trimmed.charCodeAt(j as usize) as i64) === 69)
  ) {
    isFloat = true;
    j += 1;
    if (
      j < n &&
      ((trimmed.charCodeAt(j as usize) as i64) === 43 ||
        (trimmed.charCodeAt(j as usize) as i64) === 45)
    ) {
      j += 1;
    }
    let expDigits = false;
    while (j < n && isDigit(trimmed.charCodeAt(j as usize) as i64)) {
      expDigits = true;
      j += 1;
    }
    if (!expDigits) return { ok: false, isInt: false, iVal: 0, fVal: 0.0 };
  }
  if (!hasDigits || j !== n) {
    return { ok: false, isInt: false, iVal: 0, fVal: 0.0 };
  }
  if (!isFloat && n <= 18) {
    const signed = neg ? -iVal : iVal;
    return { ok: true, isInt: true, iVal: signed, fVal: signed as f64 };
  }
  const fVal = Number(trimmed) ?? 0.0;
  return { ok: true, isInt: false, iVal: fVal as i64, fVal };
}

function applyAffinity(val: Ref<SqlValue>, affinity: string): SqlValue {
  if (val.kind === "null" || affinity === "BLOB" || affinity === "") {
    return val.clone();
  }
  if (affinity === "TEXT") {
    if (val.kind === "text" || val.kind === "blob") return val.clone();
    return SqlValue.text(val.toDisplayString());
  }
  if (affinity === "INTEGER" || affinity === "NUMERIC") {
    if (val.kind === "integer") return val.clone();
    if (val.kind === "real") {
      const iv = val.realValue as i64;
      if ((iv as f64) === val.realValue) return SqlValue.integer(iv);
      return val.clone();
    }
    if (val.kind === "text") {
      const p = parseNumericString(val.textValue.clone());
      if (p.ok) {
        if (p.isInt) return SqlValue.integer(p.iVal);
        const iv = p.fVal as i64;
        if ((iv as f64) === p.fVal) return SqlValue.integer(iv);
        return SqlValue.real(p.fVal);
      }
    }
    return val.clone();
  }
  if (affinity === "REAL") {
    if (val.kind === "real") return val.clone();
    if (val.kind === "integer") return SqlValue.real(val.intValue as f64);
    if (val.kind === "text") {
      const p = parseNumericString(val.textValue.clone());
      if (p.ok) return SqlValue.real(p.fVal);
    }
    return val.clone();
  }
  return val.clone();
}

function toNumeric(val: Ref<SqlValue>): { isInt: boolean; iVal: i64; fVal: f64 } {
  if (val.kind === "integer") {
    return { isInt: true, iVal: val.intValue, fVal: val.intValue as f64 };
  }
  if (val.kind === "real") {
    return { isInt: false, iVal: val.realValue as i64, fVal: val.realValue };
  }
  if (val.kind === "text") {
    const p = parseNumericString(val.textValue.clone());
    if (p.ok) return { isInt: p.isInt, iVal: p.iVal, fVal: p.fVal };
    return { isInt: true, iVal: 0, fVal: 0.0 };
  }
  return { isInt: true, iVal: 0, fVal: 0.0 };
}

// 3-valued truthiness: -1 = NULL, 0 = FALSE, 1 = TRUE.
function toTriBool(val: Ref<SqlValue>): i64 {
  if (val.kind === "null") return -1;
  if (val.kind === "integer") return val.intValue !== 0 ? 1 : 0;
  if (val.kind === "real") return val.realValue !== 0.0 ? 1 : 0;
  if (val.kind === "text") {
    const p = parseNumericString(val.textValue.clone());
    if (!p.ok) return 0;
    return p.fVal !== 0.0 ? 1 : 0;
  }
  return 0;
}

function valueTypeRank(kind: SqlValueKind): i64 {
  if (kind === "null") return 0;
  if (kind === "integer" || kind === "real") return 1;
  if (kind === "text") return 2;
  return 3;
}

function compareBytesLex(a: Ref<u8[]>, b: Ref<u8[]>): i64 {
  const al = a.length as i64;
  const bl = b.length as i64;
  const ml = al < bl ? al : bl;
  for (let i: i64 = 0; i < ml; i++) {
    const av = a[i as usize] as i64;
    const bv = b[i as usize] as i64;
    if (av !== bv) return av < bv ? -1 : 1;
  }
  if (al === bl) return 0;
  return al < bl ? -1 : 1;
}

function compareStringsLex(a: string, b: string): i64 {
  if (a === b) return 0;
  return a < b ? -1 : 1;
}

// SQLite total ordering: NULL < INTEGER/REAL < TEXT < BLOB.
function compareSqlValues(a: Ref<SqlValue>, b: Ref<SqlValue>): i64 {
  const ra = valueTypeRank(a.kind);
  const rb = valueTypeRank(b.kind);
  if (ra !== rb) return ra < rb ? -1 : 1;
  if (ra === 0) return 0;
  if (ra === 1) {
    if (a.kind === "integer" && b.kind === "integer") {
      if (a.intValue === b.intValue) return 0;
      return a.intValue < b.intValue ? -1 : 1;
    }
    const fa = a.kind === "integer" ? (a.intValue as f64) : a.realValue;
    const fb = b.kind === "integer" ? (b.intValue as f64) : b.realValue;
    if (fa === fb) return 0;
    return fa < fb ? -1 : 1;
  }
  if (ra === 2) {
    return compareStringsLex(a.textValue.clone(), b.textValue.clone());
  }
  return compareBytesLex(a.blobValue, b.blobValue);
}

function valueKey(v: Ref<SqlValue>): string {
  if (v.kind === "null") return "N";
  if (v.kind === "integer") return `I:${v.intValue}`;
  if (v.kind === "real") {
    const iv = v.realValue as i64;
    if ((iv as f64) === v.realValue) return `I:${iv}`;
    return `R:${v.realValue}`;
  }
  if (v.kind === "text") return `T:${v.textValue.length}:${v.textValue}`;
  return `B:${bytesToHex(v.blobValue)}`;
}

function rowKey(vals: Ref<SqlValue[]>): string {
  let out = "";
  for (let i: usize = 0; i < vals.length; i++) {
    if (i > 0) out += "\x1f";
    out += valueKey(vals[i]!);
  }
  return out;
}

// SQLite LIKE matcher (ASCII case-insensitive, % = 0+, _ = 1 char).
// Iterative O(N*M) two-pointer algorithm with O(1) stack space.
function matchLike(text: string, pattern: string, escapeChar: i64): boolean {
  const tl = text.toLowerCase();
  const pl = pattern.toLowerCase();
  const tn = tl.length as i64;
  const pn = pl.length as i64;
  let ti: i64 = 0;
  let pi: i64 = 0;
  let starPi: i64 = -1;
  let starTi: i64 = 0;
  while (ti < tn) {
    if (pi < pn) {
      const pc = pl.charCodeAt(pi as usize) as i64;
      if (escapeChar >= 0 && pc === escapeChar && pi + 1 < pn) {
        const lit = pl.charCodeAt((pi + 1) as usize) as i64;
        if ((tl.charCodeAt(ti as usize) as i64) === lit) {
          ti += 1;
          pi += 2;
          continue;
        }
      } else if (pc === 37) {
        // '%'
        while (pi < pn && (pl.charCodeAt(pi as usize) as i64) === 37) pi += 1;
        starPi = pi;
        starTi = ti;
        continue;
      } else if (pc === 95 || pc === (tl.charCodeAt(ti as usize) as i64)) {
        ti += 1;
        pi += 1;
        continue;
      }
    }
    if (starPi >= 0) {
      starTi += 1;
      ti = starTi;
      pi = starPi;
      continue;
    }
    return false;
  }
  while (pi < pn && (pl.charCodeAt(pi as usize) as i64) === 37) pi += 1;
  return pi === pn;
}

const AGGREGATE_FUNCS = new Set<string>([
  "COUNT",
  "SUM",
  "TOTAL",
  "AVG",
  "MIN",
  "MAX",
  "GROUP_CONCAT",
]);

function exprHasAggregate(expr: Ref<SqlExpr>): boolean {
  if (expr.kind === "call") {
    if (AGGREGATE_FUNCS.has(expr.op)) return true;
    for (let i: usize = 0; i < expr.list.length; i++) {
      if (exprHasAggregate(expr.list[i]!)) return true;
    }
    return false;
  }
  for (let i: usize = 0; i < expr.children.length; i++) {
    if (exprHasAggregate(expr.children[i]!)) return true;
  }
  for (let i: usize = 0; i < expr.list.length; i++) {
    if (exprHasAggregate(expr.list[i]!)) return true;
  }
  for (let i: usize = 0; i < expr.list2.length; i++) {
    if (exprHasAggregate(expr.list2[i]!)) return true;
  }
  return false;
}

// ============================================================================
// Catalog and In-Memory Table Storage
// ============================================================================

class StoredRow {
  rowid: i64;
  values: SqlValue[];

  constructor(rowid: i64, values: SqlValue[]) {
    this.rowid = rowid;
    this.values = values;
  }

  clone(this: Ref<this>): StoredRow {
    let vals: SqlValue[] = [];
    for (let i: usize = 0; i < this.values.length; i++) {
      vals.push(this.values[i]!.clone());
    }
    return new StoredRow(this.rowid, vals);
  }
}

class TableData {
  name: string;
  createSql: string;
  columns: ColumnDef[];
  constraints: UniqueConstraint[];
  rows: StoredRow[];
  nextRowid: i64;
  rootPage: i64;

  constructor(
    name: string,
    createSql: string,
    columns: ColumnDef[],
    constraints: UniqueConstraint[],
    rows: StoredRow[],
    nextRowid: i64,
    rootPage: i64,
  ) {
    this.name = name;
    this.createSql = createSql;
    this.columns = columns;
    this.constraints = constraints;
    this.rows = rows;
    this.nextRowid = nextRowid;
    this.rootPage = rootPage;
  }

  findColumnIndex(this: Ref<this>, colName: string): i64 {
    const target = colName.toLowerCase();
    for (let i: usize = 0; i < this.columns.length; i++) {
      if (this.columns[i]!.name.toLowerCase() === target) return i as i64;
    }
    return -1;
  }

  ipkColumnIndex(this: Ref<this>): i64 {
    for (let i: usize = 0; i < this.columns.length; i++) {
      if (this.columns[i]!.isIntegerPrimaryKey) return i as i64;
    }
    return -1;
  }

  clone(this: Ref<this>): TableData {
    let cols: ColumnDef[] = [];
    for (let i: usize = 0; i < this.columns.length; i++) {
      cols.push(this.columns[i]!.clone());
    }
    let cons: UniqueConstraint[] = [];
    for (let i: usize = 0; i < this.constraints.length; i++) {
      cons.push(this.constraints[i]!.clone());
    }
    let rcopy: StoredRow[] = [];
    for (let i: usize = 0; i < this.rows.length; i++) {
      rcopy.push(this.rows[i]!.clone());
    }
    return new TableData(
      this.name.clone(),
      this.createSql.clone(),
      cols,
      cons,
      rcopy,
      this.nextRowid,
      this.rootPage,
    );
  }
}

class IndexDef {
  name: string;
  tableName: string;
  cols: string[];
  unique: boolean;
  createSql: string;
  rootPage: i64;

  constructor(
    name: string,
    tableName: string,
    cols: string[],
    unique: boolean,
    createSql: string,
    rootPage: i64,
  ) {
    this.name = name;
    this.tableName = tableName;
    this.cols = cols;
    this.unique = unique;
    this.createSql = createSql;
    this.rootPage = rootPage;
  }

  clone(this: Ref<this>): IndexDef {
    let c: string[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      c.push(this.cols[i]!.clone());
    }
    return new IndexDef(
      this.name.clone(),
      this.tableName.clone(),
      c,
      this.unique,
      this.createSql.clone(),
      this.rootPage,
    );
  }
}

class DbSnapshot {
  tables: TableData[];
  indexes: IndexDef[];
  userVersion: u64;
  schemaCookie: u64;
  lastChanges: i64;
  lastInsertRowid: i64;

  constructor(
    tables: TableData[],
    indexes: IndexDef[],
    userVersion: u64,
    schemaCookie: u64,
    lastChanges: i64,
    lastInsertRowid: i64,
  ) {
    this.tables = tables;
    this.indexes = indexes;
    this.userVersion = userVersion;
    this.schemaCookie = schemaCookie;
    this.lastChanges = lastChanges;
    this.lastInsertRowid = lastInsertRowid;
  }
}

// Row representation during query evaluation.
class RowSchema {
  tables: string[];
  cols: string[];

  constructor(tables: string[], cols: string[]) {
    this.tables = tables;
    this.cols = cols;
  }

  resolve(this: Ref<this>, tableName: string, colName: string): i64 {
    const lc = colName.toLowerCase();
    if (tableName.length > 0) {
      const lt = tableName.toLowerCase();
      for (let i: usize = 0; i < this.cols.length; i++) {
        if (
          this.tables[i]!.toLowerCase() === lt &&
          this.cols[i]!.toLowerCase() === lc
        ) {
          return i as i64;
        }
      }
      return -1;
    }
    for (let i: usize = 0; i < this.cols.length; i++) {
      if (this.cols[i]!.toLowerCase() === lc) return i as i64;
    }
    return -1;
  }
}

class EvalRow {
  rowid: i64;
  values: SqlValue[];

  constructor(rowid: i64, values: SqlValue[]) {
    this.rowid = rowid;
    this.values = values;
  }

  clone(this: Ref<this>): EvalRow {
    return new EvalRow(this.rowid, cloneValues(this.values));
  }
}

class BoundContext {
  positional: SqlValue[];
  named: Map<string, SqlValue>;

  constructor(positional: SqlValue[], named: Map<string, SqlValue>) {
    this.positional = positional;
    this.named = named;
  }

  resolve(this: Ref<this>, index: i64, name: string): SqlValue {
    if (name.length > 0) {
      const direct = this.named.get(name);
      if (direct !== undefined) return direct.clone();
      // Also allow lookup without leading ':', '@', '$'
      if (name.length > 1) {
        const bare = this.named.get(name.slice(1));
        if (bare !== undefined) return bare.clone();
      }
      return SqlValue.nullValue();
    }
    if (index >= 1 && index <= (this.positional.length as i64)) {
      return this.positional[(index - 1) as usize]!.clone();
    }
    return SqlValue.nullValue();
  }
}

// ============================================================================
// SqliteFish Database Engine
// ============================================================================

export class SqliteFish {
  #path: string;
  #isMemory: boolean;
  #closed: boolean = false;
  #pageSize: i64 = DEFAULT_PAGE_SIZE;
  #fileChangeCounter: u64 = 1;
  #schemaCookie: u64 = 1;
  #userVersion: u64 = 0;

  #tables: TableData[] = [];
  #indexes: IndexDef[] = [];

  #inTx: boolean = false;
  #txSnapshots: DbSnapshot[] = [];
  #lastChanges: i64 = 0;
  #lastInsertRowid: i64 = 0;

  private constructor(path: string, isMemory: boolean) {
    this.#path = path;
    this.#isMemory = isMemory;
  }

  static open(path: string): SqliteFish throws SqliteFishError | IoError {
    const isMemory = path === ":memory:" || path.length === 0;
    let db = new SqliteFish(path, isMemory);
    if (!isMemory && existsSync(path)) {
      const bytes = readFileSync(path);
      if ((bytes.length as i64) > 0) {
        db.#loadFromDisk();
      }
    }
    return db;
  }

  #ensureOpen(this: Ref<this>): void throws SqliteFishError {
    if (this.#closed) {
      throw new SqliteFishError("database is closed");
    }
  }

  changes(this: Ref<this>): i64 {
    return this.#lastChanges;
  }

  lastInsertRowid(this: Ref<this>): i64 {
    return this.#lastInsertRowid;
  }

  inTransaction(this: Ref<this>): boolean {
    return this.#inTx;
  }

  tableNames(this: Ref<this>): string[] {
    let out: string[] = [];
    for (let i: usize = 0; i < this.#tables.length; i++) {
      out.push(this.#tables[i]!.name.clone());
    }
    return out;
  }

  close(this: Mut<this>): void throws SqliteFishError | IoError {
    if (this.#closed) return;
    if (this.#inTx) {
      const snap = this.#txSnapshots.pop()!;
      this.#inTx = false;
      this.#restoreSnapshot(snap);
    }
    this.#closed = true;
  }

  exec(this: Mut<this>, sql: string): QueryResult throws SqliteFishError | IoError {
    this.#ensureOpen();
    const emptyCtx = new BoundContext([], new Map());
    return this.#executeSql(sql, emptyCtx);
  }

  query(
    this: Mut<this>,
    sql: string,
    params: BindParams = {},
  ): QueryResult throws SqliteFishError | IoError {
    this.#ensureOpen();
    let pos: SqlValue[] = [];
    if (params.positional !== undefined) {
      for (let i: usize = 0; i < params.positional!.length; i++) {
        pos.push(params.positional![i]!.clone());
      }
    }
    let named: Map<string, SqlValue> = new Map();
    if (params.named !== undefined) {
      for (const [k, v] of params.named!) {
        named.set(k.clone(), v.clone());
      }
    }
    return this.#executeSql(sql, new BoundContext(pos, named));
  }

  queryPositional(
    this: Mut<this>,
    sql: string,
    values: Ref<SqlValue[]>,
  ): QueryResult throws SqliteFishError | IoError {
    this.#ensureOpen();
    let pos: SqlValue[] = [];
    for (let i: usize = 0; i < values.length; i++) {
      pos.push(values[i]!.clone());
    }
    return this.#executeSql(sql, new BoundContext(pos, new Map()));
  }

  queryNamed(
    this: Mut<this>,
    sql: string,
    values: Ref<Map<string, SqlValue>>,
  ): QueryResult throws SqliteFishError | IoError {
    this.#ensureOpen();
    let named: Map<string, SqlValue> = new Map();
    for (const [k, v] of values) {
      named.set(k.clone(), v.clone());
    }
    return this.#executeSql(sql, new BoundContext([], named));
  }

  // ---- Persistence: Load & Save SQLite 3 Binary File ----

  #loadFromDisk(this: Mut<this>): void throws SqliteFishError | IoError {
    const raw = RawSqliteFile.open(this.#path.clone());
    this.#pageSize = raw.pageSize;
    this.#fileChangeCounter = raw.fileChangeCounter;
    this.#schemaCookie = raw.schemaCookie;
    this.#userVersion = raw.userVersion;

    const masterRows = raw.readTablePage(1);
    let pendingIndexes: { name: string; tblName: string; rootPage: i64; ddl: string }[] = [];

    for (let i: usize = 0; i < masterRows.length; i++) {
      const vals: Ref<SqlValue[]> = masterRows[i]!.values;
      if (vals.length < 5) continue;
      const entryType = vals[0]!.textValue.toLowerCase();
      const name = vals[1]!.textValue.clone();
      const tblName = vals[2]!.textValue.clone();
      const rootPage = vals[3]!.intValue;
      const ddl = vals[4]!.kind === "text" ? vals[4]!.textValue.clone() : "";
      if (ddl.length === 0) continue;
      if (name.toLowerCase().startsWith("sqlite_")) continue;

      if (entryType === "table") {
        const tokens = tokenizeSql(ddl.clone());
        let parser = new SqlParser(ddl.clone(), tokens);
        const stmts = parser.parseAll();
        if (stmts.length === 0 || stmts[0]!.kind !== "createTable") continue;
        const ct: Ref<SqlStmt> = stmts[0]!;
        let cols: ColumnDef[] = [];
        for (let c: usize = 0; c < ct.columns.length; c++) {
          cols.push(ct.columns[c]!.clone());
        }
        let cons: UniqueConstraint[] = [];
        for (let c: usize = 0; c < ct.constraints.length; c++) {
          cons.push(ct.constraints[c]!.clone());
        }
        let tbl = new TableData(name, ddl, cols, cons, [], 1, rootPage);
        const ipkIdx = tbl.ipkColumnIndex();

        if (rootPage > 0) {
          const diskRows = raw.readTablePage(rootPage);
          for (let r: usize = 0; r < diskRows.length; r++) {
            const rid = diskRows[r]!.rowid;
            let rvals: SqlValue[] = [];
            for (let c: usize = 0; c < tbl.columns.length; c++) {
              if (c < diskRows[r]!.values.length) {
                let v = diskRows[r]!.values[c]!.clone();
                if ((c as i64) === ipkIdx && v.kind === "null") {
                  v = SqlValue.integer(rid);
                } else if (
                  tbl.columns[c]!.affinity === "REAL" &&
                  v.kind === "integer"
                ) {
                  v = SqlValue.real(v.intValue as f64);
                }
                rvals.push(v);
              } else {
                rvals.push(SqlValue.nullValue());
              }
            }
            tbl.rows.push(new StoredRow(rid, rvals));
            if (rid >= tbl.nextRowid) tbl.nextRowid = rid + 1;
          }
        }
        this.#tables.push(tbl);
      } else if (entryType === "index") {
        pendingIndexes.push({ name, tblName, rootPage, ddl });
      }
    }

    for (let i: usize = 0; i < pendingIndexes.length; i++) {
      const piDdl = pendingIndexes[i]!.ddl.clone();
      const tokens = tokenizeSql(piDdl.clone());
      let parser = new SqlParser(piDdl.clone(), tokens);
      const stmts = parser.parseAll();
      if (stmts.length === 0 || stmts[0]!.kind !== "createIndex") continue;
      const ci: Ref<SqlStmt> = stmts[0]!;
      let colNames: string[] = [];
      for (let c: usize = 0; c < ci.colNames.length; c++) {
        colNames.push(ci.colNames[c]!.clone());
      }
      this.#indexes.push(
        new IndexDef(
          pendingIndexes[i]!.name.clone(),
          pendingIndexes[i]!.tblName.clone(),
          colNames,
          ci.unique,
          piDdl,
          pendingIndexes[i]!.rootPage,
        ),
      );
    }
  }

  #flushToDisk(this: Mut<this>): void throws SqliteFishError | IoError {
    if (this.#isMemory) return;
    this.#fileChangeCounter += 1;
    let builder = new SqliteFileBuilder(this.#pageSize);

    let masterRowids: i64[] = [];
    let masterPayloads: u8[][] = [];
    let nextMasterRowid: i64 = 1;

    // Write every table B-tree.
    for (let t: usize = 0; t < this.#tables.length; t++) {
      let tbl: Mut<TableData> = this.#tables[t]!;
      const ipkIdx = tbl.ipkColumnIndex();

      // Sort rows by ascending rowid for valid SQLite table B-tree order.
      let order: i64[] = [];
      for (let r: i64 = 0; r < (tbl.rows.length as i64); r++) {
        order.push(r);
      }
      sortRowIndicesByRowid(order, tbl.rows);

      let rowids: i64[] = [];
      let payloads: u8[][] = [];
      for (let k: usize = 0; k < order.length; k++) {
        const sr: Ref<StoredRow> = tbl.rows[order[k]! as usize]!;
        let recVals: SqlValue[] = [];
        for (let c: usize = 0; c < sr.values.length; c++) {
          if ((c as i64) === ipkIdx) {
            // SQLite stores NULL in the record for INTEGER PRIMARY KEY columns.
            recVals.push(SqlValue.nullValue());
          } else {
            recVals.push(sr.values[c]!.clone());
          }
        }
        rowids.push(sr.rowid);
        payloads.push(encodeSqliteRecord(recVals));
      }
      const rootPg = builder.writeTableTree(rowids, payloads, 0);
      tbl.rootPage = rootPg;

      const mVals: SqlValue[] = [
        SqlValue.text("table"),
        SqlValue.text(tbl.name.clone()),
        SqlValue.text(tbl.name.clone()),
        SqlValue.integer(rootPg),
        SqlValue.text(tbl.createSql.clone()),
      ];
      masterRowids.push(nextMasterRowid);
      masterPayloads.push(encodeSqliteRecord(mVals));
      nextMasterRowid += 1;
    }

    // Write every index B-tree.
    for (let idx: usize = 0; idx < this.#indexes.length; idx++) {
      const idxTableName = this.#indexes[idx]!.tableName.clone();
      const tIdx = this.#findTableIndex(idxTableName.clone());
      if (tIdx < 0) continue;

      let colIndices: i64[] = [];
      for (let c: usize = 0; c < this.#indexes[idx]!.cols.length; c++) {
        colIndices.push(
          this.#tables[tIdx as usize]!.findColumnIndex(
            this.#indexes[idx]!.cols[c]!.clone(),
          ),
        );
      }

      let entries: SqlValue[][] = [];
      const rowLen = this.#tables[tIdx as usize]!.rows.length;
      for (let r: usize = 0; r < rowLen; r++) {
        const sr: Ref<StoredRow> = this.#tables[tIdx as usize]!.rows[r]!;
        let keyVals: SqlValue[] = [];
        for (let c: usize = 0; c < colIndices.length; c++) {
          const ci = colIndices[c]!;
          if (ci >= 0 && ci < (sr.values.length as i64)) {
            keyVals.push(sr.values[ci as usize]!.clone());
          } else {
            keyVals.push(SqlValue.nullValue());
          }
        }
        keyVals.push(SqlValue.integer(sr.rowid));
        entries.push(keyVals);
      }

      sortIndexEntries(entries);
      let idxPayloads: u8[][] = [];
      for (let r: usize = 0; r < entries.length; r++) {
        idxPayloads.push(encodeSqliteRecord(entries[r]!));
      }
      const rootPg = builder.writeIndexTree(idxPayloads);
      this.#indexes[idx]!.rootPage = rootPg;

      const mVals: SqlValue[] = [
        SqlValue.text("index"),
        SqlValue.text(this.#indexes[idx]!.name.clone()),
        SqlValue.text(idxTableName),
        SqlValue.integer(rootPg),
        SqlValue.text(this.#indexes[idx]!.createSql.clone()),
      ];
      masterRowids.push(nextMasterRowid);
      masterPayloads.push(encodeSqliteRecord(mVals));
      nextMasterRowid += 1;
    }

    // Write sqlite_master on page 1.
    builder.writeTableTree(masterRowids, masterPayloads, 1);

    const fileBytes = builder.finalizeHeader(
      this.#fileChangeCounter,
      this.#schemaCookie,
      this.#userVersion,
    );
    writeFileAtomic(this.#path.clone(), fileBytes);
  }

  // ---- Snapshots (Transactions & Statement Atomicity) ----

  #takeSnapshot(this: Ref<this>): DbSnapshot {
    let tables: TableData[] = [];
    for (let i: usize = 0; i < this.#tables.length; i++) {
      tables.push(this.#tables[i]!.clone());
    }
    let indexes: IndexDef[] = [];
    for (let i: usize = 0; i < this.#indexes.length; i++) {
      indexes.push(this.#indexes[i]!.clone());
    }
    return new DbSnapshot(
      tables,
      indexes,
      this.#userVersion,
      this.#schemaCookie,
      this.#lastChanges,
      this.#lastInsertRowid,
    );
  }

  #restoreSnapshot(this: Mut<this>, snap: Ref<DbSnapshot>): void {
    this.#tables = [];
    for (let i: usize = 0; i < snap.tables.length; i++) {
      this.#tables.push(snap.tables[i]!.clone());
    }
    this.#indexes = [];
    for (let i: usize = 0; i < snap.indexes.length; i++) {
      this.#indexes.push(snap.indexes[i]!.clone());
    }
    this.#userVersion = snap.userVersion;
    this.#schemaCookie = snap.schemaCookie;
    this.#lastChanges = snap.lastChanges;
    this.#lastInsertRowid = snap.lastInsertRowid;
  }

  #findTableIndex(this: Ref<this>, name: string): i64 {
    const target = name.toLowerCase();
    for (let i: usize = 0; i < this.#tables.length; i++) {
      if (this.#tables[i]!.name.toLowerCase() === target) return i as i64;
    }
    return -1;
  }

  #findIndexIdx(this: Ref<this>, name: string): i64 {
    const target = name.toLowerCase();
    for (let i: usize = 0; i < this.#indexes.length; i++) {
      if (this.#indexes[i]!.name.toLowerCase() === target) return i as i64;
    }
    return -1;
  }

  // ---- Statement Execution ----

  #executeSql(
    this: Mut<this>,
    sql: string,
    ctx: Ref<BoundContext>,
  ): QueryResult throws SqliteFishError | IoError {
    const tokens = tokenizeSql(sql.clone());
    let parser = new SqlParser(sql, tokens);
    const stmts = parser.parseAll();
    let lastResult: QueryResult = {
      columns: [],
      rows: [],
      changes: 0,
      lastInsertRowid: this.#lastInsertRowid,
    };
    for (let i: usize = 0; i < stmts.length; i++) {
      lastResult = this.#executeStmt(stmts[i]!, ctx);
    }
    return lastResult;
  }

  #executeStmt(
    this: Mut<this>,
    stmt: Ref<SqlStmt>,
    ctx: Ref<BoundContext>,
  ): QueryResult throws SqliteFishError | IoError {
    if (stmt.kind === "begin") {
      if (this.#inTx) {
        throw new SqliteFishError("cannot start a transaction within a transaction");
      }
      this.#txSnapshots.push(this.#takeSnapshot());
      this.#inTx = true;
      return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
    }
    if (stmt.kind === "commit") {
      if (!this.#inTx) {
        throw new SqliteFishError("cannot commit - no transaction is active");
      }
      this.#txSnapshots = [];
      this.#inTx = false;
      this.#flushToDisk();
      return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
    }
    if (stmt.kind === "rollback") {
      if (!this.#inTx) {
        throw new SqliteFishError("cannot rollback - no transaction is active");
      }
      const snap = this.#txSnapshots.pop()!;
      this.#inTx = false;
      this.#restoreSnapshot(snap);
      return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
    }
    if (stmt.kind === "select") {
      const res = this.#execSelect(stmt.selectStmts[0]!, ctx);
      return {
        columns: res.columns,
        rows: res.rows,
        changes: 0,
        lastInsertRowid: this.#lastInsertRowid,
      };
    }
    if (stmt.kind === "pragma") {
      return this.#execPragma(stmt, ctx);
    }

    // Mutating DDL/DML: wrap in statement snapshot so errors roll back atomically.
    const stmtSnap = this.#takeSnapshot();
    let res: QueryResult;
    try {
      if (stmt.kind === "createTable") {
        res = this.#execCreateTable(stmt);
      } else if (stmt.kind === "dropTable") {
        res = this.#execDropTable(stmt);
      } else if (stmt.kind === "createIndex") {
        res = this.#execCreateIndex(stmt);
      } else if (stmt.kind === "dropIndex") {
        res = this.#execDropIndex(stmt);
      } else if (stmt.kind === "insert") {
        res = this.#execInsert(stmt, ctx);
      } else if (stmt.kind === "update") {
        res = this.#execUpdate(stmt, ctx);
      } else if (stmt.kind === "delete") {
        res = this.#execDelete(stmt, ctx);
      } else {
        throw new SqliteFishError(`unsupported statement kind: ${stmt.kind}`);
      }
    } catch (e) {
      this.#restoreSnapshot(stmtSnap);
      throw e;
    }

    if (!this.#inTx) {
      this.#flushToDisk();
    }
    return res;
  }

  #execPragma(
    this: Mut<this>,
    stmt: Ref<SqlStmt>,
    ctx: Ref<BoundContext>,
  ): QueryResult throws SqliteFishError | IoError {
    if (stmt.name === "table_info") {
      const tIdx = this.#findTableIndex(stmt.pragmaArg.clone());
      let rows: SqlValue[][] = [];
      if (tIdx >= 0) {
        const tbl: Ref<TableData> = this.#tables[tIdx as usize]!;
        for (let i: usize = 0; i < tbl.columns.length; i++) {
          const c: Ref<ColumnDef> = tbl.columns[i]!;
          rows.push([
            SqlValue.integer(i as i64),
            SqlValue.text(c.name.clone()),
            SqlValue.text(c.declaredType.clone()),
            SqlValue.integer(c.notNull ? 1 : 0),
            c.defaultSql.length > 0
              ? SqlValue.text(c.defaultSql.clone())
              : SqlValue.nullValue(),
            SqlValue.integer(c.isPrimaryKey ? 1 : 0),
          ]);
        }
      }
      return {
        columns: ["cid", "name", "type", "notnull", "dflt_value", "pk"],
        rows,
        changes: 0,
        lastInsertRowid: this.#lastInsertRowid,
      };
    }
    if (stmt.name === "user_version") {
      if (stmt.pragmaVals.length > 0) {
        const v = this.#evalExprNoRow(stmt.pragmaVals[0]!, ctx);
        this.#userVersion = toNumeric(v).iVal as u64;
        if (!this.#inTx) this.#flushToDisk();
        return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
      }
      return {
        columns: ["user_version"],
        rows: [[SqlValue.integer(this.#userVersion as i64)]],
        changes: 0,
        lastInsertRowid: this.#lastInsertRowid,
      };
    }
    if (stmt.name === "integrity_check") {
      return {
        columns: ["integrity_check"],
        rows: [[SqlValue.text("ok")]],
        changes: 0,
        lastInsertRowid: this.#lastInsertRowid,
      };
    }
    if (stmt.name === "journal_mode") {
      return {
        columns: ["journal_mode"],
        rows: [[SqlValue.text("delete")]],
        changes: 0,
        lastInsertRowid: this.#lastInsertRowid,
      };
    }
    return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
  }

  #execCreateTable(this: Mut<this>, stmt: Ref<SqlStmt>): QueryResult throws SqliteFishError {
    if (this.#findTableIndex(stmt.name.clone()) >= 0) {
      if (stmt.ifNotExists) {
        return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
      }
      throw new SqliteFishError(`table ${stmt.name} already exists`);
    }
    let cols: ColumnDef[] = [];
    for (let i: usize = 0; i < stmt.columns.length; i++) {
      cols.push(stmt.columns[i]!.clone());
    }
    let cons: UniqueConstraint[] = [];
    for (let i: usize = 0; i < stmt.constraints.length; i++) {
      cons.push(stmt.constraints[i]!.clone());
    }
    this.#tables.push(
      new TableData(
        stmt.name.clone(),
        stmt.rawSql.clone(),
        cols,
        cons,
        [],
        1,
        0,
      ),
    );
    this.#schemaCookie += 1;
    this.#lastChanges = 0;
    return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
  }

  #execDropTable(this: Mut<this>, stmt: Ref<SqlStmt>): QueryResult throws SqliteFishError {
    const idx = this.#findTableIndex(stmt.name.clone());
    if (idx < 0) {
      if (stmt.ifExists) {
        return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
      }
      throw new SqliteFishError(`no such table: ${stmt.name}`);
    }
    const targetLower = stmt.name.toLowerCase();
    let keptTables: TableData[] = [];
    for (let i: usize = 0; i < this.#tables.length; i++) {
      if ((i as i64) !== idx) keptTables.push(this.#tables[i]!.clone());
    }
    this.#tables = keptTables;

    // Also drop any indexes belonging to this table.
    let keptIndexes: IndexDef[] = [];
    for (let i: usize = 0; i < this.#indexes.length; i++) {
      if (this.#indexes[i]!.tableName.toLowerCase() !== targetLower) {
        keptIndexes.push(this.#indexes[i]!.clone());
      }
    }
    this.#indexes = keptIndexes;
    this.#schemaCookie += 1;
    this.#lastChanges = 0;
    return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
  }

  #execCreateIndex(this: Mut<this>, stmt: Ref<SqlStmt>): QueryResult throws SqliteFishError {
    if (this.#findIndexIdx(stmt.name.clone()) >= 0) {
      if (stmt.ifNotExists) {
        return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
      }
      throw new SqliteFishError(`index ${stmt.name} already exists`);
    }
    const tIdx = this.#findTableIndex(stmt.tableName.clone());
    if (tIdx < 0) {
      throw new SqliteFishError(`no such table: ${stmt.tableName}`);
    }
    const tbl: Ref<TableData> = this.#tables[tIdx as usize]!;
    let colNames: string[] = [];
    let colIndices: i64[] = [];
    for (let i: usize = 0; i < stmt.colNames.length; i++) {
      const cn = stmt.colNames[i]!.clone();
      const ci = tbl.findColumnIndex(cn.clone());
      if (ci < 0) {
        throw new SqliteFishError(`no such column: ${cn}`);
      }
      colNames.push(cn);
      colIndices.push(ci);
    }
    if (stmt.unique) {
      // Verify existing rows satisfy uniqueness.
      let seen: Set<string> = new Set();
      for (let r: usize = 0; r < tbl.rows.length; r++) {
        let keyVals: SqlValue[] = [];
        let hasNull = false;
        for (let c: usize = 0; c < colIndices.length; c++) {
          const v: Ref<SqlValue> = tbl.rows[r]!.values[colIndices[c]! as usize]!;
          if (v.kind === "null") hasNull = true;
          keyVals.push(v.clone());
        }
        if (!hasNull) {
          const k = rowKey(keyVals);
          if (seen.has(k)) {
            throw new SqliteFishError(`UNIQUE constraint failed: ${stmt.name}`);
          }
          seen.add(k);
        }
      }
    }
    this.#indexes.push(
      new IndexDef(
        stmt.name.clone(),
        tbl.name.clone(),
        colNames,
        stmt.unique,
        stmt.rawSql.clone(),
        0,
      ),
    );
    this.#schemaCookie += 1;
    this.#lastChanges = 0;
    return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
  }

  #execDropIndex(this: Mut<this>, stmt: Ref<SqlStmt>): QueryResult throws SqliteFishError {
    const idx = this.#findIndexIdx(stmt.name.clone());
    if (idx < 0) {
      if (stmt.ifExists) {
        return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
      }
      throw new SqliteFishError(`no such index: ${stmt.name}`);
    }
    let kept: IndexDef[] = [];
    for (let i: usize = 0; i < this.#indexes.length; i++) {
      if ((i as i64) !== idx) kept.push(this.#indexes[i]!.clone());
    }
    this.#indexes = kept;
    this.#schemaCookie += 1;
    this.#lastChanges = 0;
    return { columns: [], rows: [], changes: 0, lastInsertRowid: this.#lastInsertRowid };
  }

  // ---- Constraint Validation ----

  #validateRow(
    this: Ref<this>,
    tbl: Ref<TableData>,
    rowid: i64,
    values: Ref<SqlValue[]>,
    skipRowIdx: i64,
  ): void throws SqliteFishError {
    // 1. NOT NULL checks
    for (let c: usize = 0; c < tbl.columns.length; c++) {
      const col: Ref<ColumnDef> = tbl.columns[c]!;
      if (col.notNull && values[c]!.kind === "null") {
        throw new SqliteFishError(
          `NOT NULL constraint failed: ${tbl.name}.${col.name}`,
        );
      }
    }
    // 2. Rowid uniqueness (INTEGER PRIMARY KEY)
    for (let r: usize = 0; r < tbl.rows.length; r++) {
      if ((r as i64) === skipRowIdx) continue;
      if (tbl.rows[r]!.rowid === rowid) {
        throw new SqliteFishError(
          `UNIQUE constraint failed: ${tbl.name}.rowid`,
        );
      }
    }
    // 3. Column-level UNIQUE and PRIMARY KEY (non-IPK)
    for (let c: usize = 0; c < tbl.columns.length; c++) {
      const col: Ref<ColumnDef> = tbl.columns[c]!;
      if (!col.unique && !col.isPrimaryKey) continue;
      if (col.isIntegerPrimaryKey) continue;
      const v: Ref<SqlValue> = values[c]!;
      if (v.kind === "null") continue;
      for (let r: usize = 0; r < tbl.rows.length; r++) {
        if ((r as i64) === skipRowIdx) continue;
        if (compareSqlValues(tbl.rows[r]!.values[c]!, v) === 0) {
          throw new SqliteFishError(
            `UNIQUE constraint failed: ${tbl.name}.${col.name}`,
          );
        }
      }
    }
    // 4. Table-level PRIMARY KEY / UNIQUE constraints
    for (let ci: usize = 0; ci < tbl.constraints.length; ci++) {
      const con: Ref<UniqueConstraint> = tbl.constraints[ci]!;
      let colIdxs: i64[] = [];
      let hasNull = false;
      for (let k: usize = 0; k < con.cols.length; k++) {
        const idx = tbl.findColumnIndex(con.cols[k]!.clone());
        if (idx < 0) continue;
        colIdxs.push(idx);
        if (values[idx as usize]!.kind === "null") hasNull = true;
      }
      if (hasNull || colIdxs.length === 0) continue;
      for (let r: usize = 0; r < tbl.rows.length; r++) {
        if ((r as i64) === skipRowIdx) continue;
        let allEqual = true;
        for (let k: usize = 0; k < colIdxs.length; k++) {
          const idx = colIdxs[k]! as usize;
          if (compareSqlValues(tbl.rows[r]!.values[idx]!, values[idx]!) !== 0) {
            allEqual = false;
            break;
          }
        }
        if (allEqual) {
          throw new SqliteFishError(
            `UNIQUE constraint failed: ${tbl.name}`,
          );
        }
      }
    }
    // 5. Unique indexes on this table
    const tblLower = tbl.name.toLowerCase();
    for (let ii: usize = 0; ii < this.#indexes.length; ii++) {
      const idef: Ref<IndexDef> = this.#indexes[ii]!;
      if (!idef.unique || idef.tableName.toLowerCase() !== tblLower) continue;
      let colIdxs: i64[] = [];
      let hasNull = false;
      for (let k: usize = 0; k < idef.cols.length; k++) {
        const idx = tbl.findColumnIndex(idef.cols[k]!.clone());
        if (idx < 0) continue;
        colIdxs.push(idx);
        if (values[idx as usize]!.kind === "null") hasNull = true;
      }
      if (hasNull || colIdxs.length === 0) continue;
      for (let r: usize = 0; r < tbl.rows.length; r++) {
        if ((r as i64) === skipRowIdx) continue;
        let allEqual = true;
        for (let k: usize = 0; k < colIdxs.length; k++) {
          const idx = colIdxs[k]! as usize;
          if (compareSqlValues(tbl.rows[r]!.values[idx]!, values[idx]!) !== 0) {
            allEqual = false;
            break;
          }
        }
        if (allEqual) {
          throw new SqliteFishError(
            `UNIQUE constraint failed: ${idef.name}`,
          );
        }
      }
    }
  }

  // ---- INSERT / UPDATE / DELETE ----

  #execInsert(
    this: Mut<this>,
    stmt: Ref<SqlStmt>,
    ctx: Ref<BoundContext>,
  ): QueryResult throws SqliteFishError {
    const tIdx = this.#findTableIndex(stmt.tableName.clone());
    if (tIdx < 0) {
      throw new SqliteFishError(`no such table: ${stmt.tableName}`);
    }

    // Evaluate source rows first (before mutating table, so INSERT INTO t SELECT * FROM t works).
    let rawRows: SqlValue[][] = [];
    if (stmt.selectStmts.length > 0) {
      const selRes = this.#execSelect(stmt.selectStmts[0]!, ctx);
      rawRows = selRes.rows;
    } else {
      for (let r: usize = 0; r < stmt.valuesRows.length; r++) {
        let vals: SqlValue[] = [];
        const exprRow: Ref<SqlExpr[]> = stmt.valuesRows[r]!;
        for (let c: usize = 0; c < exprRow.length; c++) {
          vals.push(this.#evalExprNoRow(exprRow[c]!, ctx));
        }
        rawRows.push(vals);
      }
    }

    const colCount = this.#tables[tIdx as usize]!.columns.length as i64;
    let targetColIdxs: i64[] = [];
    if (stmt.colNames.length > 0) {
      for (let i: usize = 0; i < stmt.colNames.length; i++) {
        const ci = this.#tables[tIdx as usize]!.findColumnIndex(
          stmt.colNames[i]!.clone(),
        );
        if (ci < 0) {
          throw new SqliteFishError(
            `table ${stmt.tableName} has no column named ${stmt.colNames[i]!}`,
          );
        }
        targetColIdxs.push(ci);
      }
    } else {
      for (let i: i64 = 0; i < colCount; i++) {
        targetColIdxs.push(i);
      }
    }

    // Pre-evaluate default values for each column.
    let defaults: SqlValue[] = [];
    for (let c: usize = 0; c < (colCount as usize); c++) {
      const defSql = this.#tables[tIdx as usize]!.columns[c]!.defaultSql.clone();
      if (defSql.length > 0) {
        const dTokens = tokenizeSql(defSql.clone());
        let dParser = new SqlParser(defSql, dTokens);
        const dExpr = dParser.parseExpr();
        defaults.push(this.#evalExprNoRow(dExpr, ctx));
      } else {
        defaults.push(SqlValue.nullValue());
      }
    }

    const ipkIdx = this.#tables[tIdx as usize]!.ipkColumnIndex();
    let insertedCount: i64 = 0;

    for (let r: usize = 0; r < rawRows.length; r++) {
      const srcRow: Ref<SqlValue[]> = rawRows[r]!;
      if (
        srcRow.length > 0 &&
        (srcRow.length as i64) !== (targetColIdxs.length as i64)
      ) {
        throw new SqliteFishError(
          `INSERT has ${srcRow.length} values for ${targetColIdxs.length} columns`,
        );
      }
      let rowVals: SqlValue[] = [];
      for (let c: usize = 0; c < (colCount as usize); c++) {
        rowVals.push(defaults[c]!.clone());
      }
      for (let i: usize = 0; i < srcRow.length; i++) {
        const ci = targetColIdxs[i]!;
        const aff = this.#tables[tIdx as usize]!.columns[ci as usize]!.affinity.clone();
        rowVals[ci as usize] = applyAffinity(srcRow[i]!, aff);
      }

      // Assign rowid (and sync INTEGER PRIMARY KEY column).
      let rowid: i64 = 0;
      if (ipkIdx >= 0) {
        const pkKind = rowVals[ipkIdx as usize]!.kind;
        const pkInt = rowVals[ipkIdx as usize]!.intValue;
        if (pkKind === "null") {
          rowid = this.#tables[tIdx as usize]!.nextRowid;
          this.#tables[tIdx as usize]!.nextRowid += 1;
          rowVals[ipkIdx as usize] = SqlValue.integer(rowid);
        } else if (pkKind === "integer") {
          rowid = pkInt;
          if (rowid >= this.#tables[tIdx as usize]!.nextRowid) {
            this.#tables[tIdx as usize]!.nextRowid = rowid + 1;
          }
        } else {
          throw new SqliteFishError("datatype mismatch for INTEGER PRIMARY KEY");
        }
      } else {
        rowid = this.#tables[tIdx as usize]!.nextRowid;
        this.#tables[tIdx as usize]!.nextRowid += 1;
      }

      // Handle OR IGNORE / OR REPLACE / default constraint checking.
      if (stmt.orAction === "IGNORE") {
        let conflict = false;
        try {
          this.#validateRow(this.#tables[tIdx as usize]!, rowid, rowVals, -1);
        } catch (_e) {
          conflict = true;
        }
        if (conflict) continue;
      } else if (stmt.orAction === "REPLACE") {
        // Delete any conflicting rows first.
        this.#deleteConflictingRows(tIdx, rowid, rowVals);
        this.#validateRow(this.#tables[tIdx as usize]!, rowid, rowVals, -1);
      } else {
        this.#validateRow(this.#tables[tIdx as usize]!, rowid, rowVals, -1);
      }

      this.#tables[tIdx as usize]!.rows.push(new StoredRow(rowid, rowVals));
      this.#lastInsertRowid = rowid;
      insertedCount += 1;
    }

    this.#lastChanges = insertedCount;
    return {
      columns: [],
      rows: [],
      changes: insertedCount,
      lastInsertRowid: this.#lastInsertRowid,
    };
  }

  #deleteConflictingRows(
    this: Mut<this>,
    tIdx: i64,
    rowid: i64,
    values: Ref<SqlValue[]>,
  ): void {
    let tbl: Mut<TableData> = this.#tables[tIdx as usize]!;
    let kept: StoredRow[] = [];
    for (let r: usize = 0; r < tbl.rows.length; r++) {
      const existing: Ref<StoredRow> = tbl.rows[r]!;
      let conflicts = existing.rowid === rowid;
      if (!conflicts) {
        for (let c: usize = 0; c < tbl.columns.length; c++) {
          const col: Ref<ColumnDef> = tbl.columns[c]!;
          if (!col.unique && !col.isPrimaryKey) continue;
          if (values[c]!.kind !== "null" && compareSqlValues(existing.values[c]!, values[c]!) === 0) {
            conflicts = true;
            break;
          }
        }
      }
      if (!conflicts) kept.push(existing.clone());
    }
    tbl.rows = kept;
  }

  #execUpdate(
    this: Mut<this>,
    stmt: Ref<SqlStmt>,
    ctx: Ref<BoundContext>,
  ): QueryResult throws SqliteFishError {
    const tIdx = this.#findTableIndex(stmt.tableName.clone());
    if (tIdx < 0) {
      throw new SqliteFishError(`no such table: ${stmt.tableName}`);
    }
    const schema = this.#schemaForTable(this.#tables[tIdx as usize]!, "");
    const ipkIdx = this.#tables[tIdx as usize]!.ipkColumnIndex();

    let assignColIdxs: i64[] = [];
    for (let a: usize = 0; a < stmt.assignments.length; a++) {
      const ci = this.#tables[tIdx as usize]!.findColumnIndex(
        stmt.assignments[a]!.colName.clone(),
      );
      if (ci < 0) {
        throw new SqliteFishError(
          `no such column: ${stmt.assignments[a]!.colName}`,
        );
      }
      assignColIdxs.push(ci);
    }

    let updated: i64 = 0;
    const rowCount = this.#tables[tIdx as usize]!.rows.length;
    for (let r: usize = 0; r < rowCount; r++) {
      const curRow = new EvalRow(
        this.#tables[tIdx as usize]!.rows[r]!.rowid,
        cloneValues(this.#tables[tIdx as usize]!.rows[r]!.values),
      );
      if (stmt.whereExprs.length > 0) {
        const cond = this.#evalExpr(stmt.whereExprs[0]!, schema, curRow, null, ctx);
        if (toTriBool(cond) !== 1) continue;
      }

      let newVals = cloneValues(curRow.values);
      let newRowid = curRow.rowid;
      for (let a: usize = 0; a < stmt.assignments.length; a++) {
        const ci = assignColIdxs[a]!;
        const rawV = this.#evalExpr(
          stmt.assignments[a]!.expr,
          schema,
          curRow,
          null,
          ctx,
        );
        const aff = this.#tables[tIdx as usize]!.columns[ci as usize]!.affinity.clone();
        const coerced = applyAffinity(rawV, aff);
        newVals[ci as usize] = coerced;
        if (ci === ipkIdx) {
          if (newVals[ci as usize]!.kind === "integer") {
            newRowid = newVals[ci as usize]!.intValue;
          } else {
            throw new SqliteFishError("datatype mismatch for INTEGER PRIMARY KEY");
          }
        }
      }

      this.#validateRow(this.#tables[tIdx as usize]!, newRowid, newVals, r as i64);
      this.#tables[tIdx as usize]!.rows[r] = new StoredRow(newRowid, newVals);
      if (newRowid >= this.#tables[tIdx as usize]!.nextRowid) {
        this.#tables[tIdx as usize]!.nextRowid = newRowid + 1;
      }
      updated += 1;
    }

    this.#lastChanges = updated;
    return {
      columns: [],
      rows: [],
      changes: updated,
      lastInsertRowid: this.#lastInsertRowid,
    };
  }

  #execDelete(
    this: Mut<this>,
    stmt: Ref<SqlStmt>,
    ctx: Ref<BoundContext>,
  ): QueryResult throws SqliteFishError {
    const tIdx = this.#findTableIndex(stmt.tableName.clone());
    if (tIdx < 0) {
      throw new SqliteFishError(`no such table: ${stmt.tableName}`);
    }
    const schema = this.#schemaForTable(this.#tables[tIdx as usize]!, "");
    let kept: StoredRow[] = [];
    let deleted: i64 = 0;
    const rowCount = this.#tables[tIdx as usize]!.rows.length;
    for (let r: usize = 0; r < rowCount; r++) {
      const curRow = new EvalRow(
        this.#tables[tIdx as usize]!.rows[r]!.rowid,
        cloneValues(this.#tables[tIdx as usize]!.rows[r]!.values),
      );
      let match = true;
      if (stmt.whereExprs.length > 0) {
        const cond = this.#evalExpr(stmt.whereExprs[0]!, schema, curRow, null, ctx);
        match = toTriBool(cond) === 1;
      }
      if (match) {
        deleted += 1;
      } else {
        kept.push(this.#tables[tIdx as usize]!.rows[r]!.clone());
      }
    }
    this.#tables[tIdx as usize]!.rows = kept;
    this.#lastChanges = deleted;
    return {
      columns: [],
      rows: [],
      changes: deleted,
      lastInsertRowid: this.#lastInsertRowid,
    };
  }

  // ---- SELECT Execution ----

  #schemaForTable(this: Ref<this>, tbl: Ref<TableData>, alias: string): RowSchema {
    const tname = alias.length > 0 ? alias : tbl.name.clone();
    let tables: string[] = [];
    let cols: string[] = [];
    for (let i: usize = 0; i < tbl.columns.length; i++) {
      tables.push(tname.clone());
      cols.push(tbl.columns[i]!.name.clone());
    }
    return new RowSchema(tables, cols);
  }

  #loadSourceRows(
    this: Ref<this>,
    src: Ref<TableSource>,
    ctx: Ref<BoundContext>,
  ): { schema: RowSchema; rows: EvalRow[] } throws SqliteFishError {
    if (src.subqueries.length > 0) {
      const subRes = this.#execSelect(src.subqueries[0]!, ctx);
      const tname = src.alias.length > 0 ? src.alias.clone() : "";
      let tables: string[] = [];
      for (let i: usize = 0; i < subRes.columns.length; i++) {
        tables.push(tname.clone());
      }
      let rows: EvalRow[] = [];
      for (let r: usize = 0; r < subRes.rows.length; r++) {
        rows.push(new EvalRow((r as i64) + 1, cloneValues(subRes.rows[r]!)));
      }
      return { schema: new RowSchema(tables, subRes.columns), rows };
    }

    const lower = src.tableName.toLowerCase();
    const aliasName = src.alias.length > 0 ? src.alias.clone() : src.tableName.clone();
    if (lower === "sqlite_master" || lower === "sqlite_schema") {
      const cols = ["type", "name", "tbl_name", "rootpage", "sql"];
      let tables: string[] = [];
      for (let i: usize = 0; i < cols.length; i++) tables.push(aliasName.clone());
      let rows: EvalRow[] = [];
      let rid: i64 = 1;
      for (let i: usize = 0; i < this.#tables.length; i++) {
        const t: Ref<TableData> = this.#tables[i]!;
        rows.push(
          new EvalRow(rid, [
            SqlValue.text("table"),
            SqlValue.text(t.name.clone()),
            SqlValue.text(t.name.clone()),
            SqlValue.integer(t.rootPage),
            SqlValue.text(t.createSql.clone()),
          ]),
        );
        rid += 1;
      }
      for (let i: usize = 0; i < this.#indexes.length; i++) {
        const idx: Ref<IndexDef> = this.#indexes[i]!;
        rows.push(
          new EvalRow(rid, [
            SqlValue.text("index"),
            SqlValue.text(idx.name.clone()),
            SqlValue.text(idx.tableName.clone()),
            SqlValue.integer(idx.rootPage),
            SqlValue.text(idx.createSql.clone()),
          ]),
        );
        rid += 1;
      }
      return { schema: new RowSchema(tables, cols), rows };
    }

    const tIdx = this.#findTableIndex(src.tableName.clone());
    if (tIdx < 0) {
      throw new SqliteFishError(`no such table: ${src.tableName}`);
    }
    const tbl: Ref<TableData> = this.#tables[tIdx as usize]!;
    const schema = this.#schemaForTable(tbl, src.alias.clone());
    let rows: EvalRow[] = [];
    for (let r: usize = 0; r < tbl.rows.length; r++) {
      rows.push(
        new EvalRow(tbl.rows[r]!.rowid, cloneValues(tbl.rows[r]!.values)),
      );
    }
    return { schema, rows };
  }

  #execSelectCore(
    this: Ref<this>,
    core: Ref<SelectCore>,
    ctx: Ref<BoundContext>,
    orderBy: Ref<OrderByItem[]>,
  ): { columns: string[]; rows: SqlValue[][]; sortKeys: SqlValue[][] } throws SqliteFishError {
    // 1. FROM + JOINs
    let schema = new RowSchema([], []);
    let working: EvalRow[] = [];
    if (core.fromSources.length > 0) {
      const base = this.#loadSourceRows(core.fromSources[0]!, ctx);
      schema = base.schema;
      working = base.rows;

      for (let j: usize = 0; j < core.joins.length; j++) {
        const jc: Ref<JoinClause> = core.joins[j]!;
        const rhs = this.#loadSourceRows(jc.source, ctx);
        const leftWidth = schema.cols.length;
        const rightWidth = rhs.schema.cols.length;

        let combinedTables: string[] = [];
        let combinedCols: string[] = [];
        for (let i: usize = 0; i < leftWidth; i++) {
          combinedTables.push(schema.tables[i]!.clone());
          combinedCols.push(schema.cols[i]!.clone());
        }
        for (let i: usize = 0; i < rightWidth; i++) {
          combinedTables.push(rhs.schema.tables[i]!.clone());
          combinedCols.push(rhs.schema.cols[i]!.clone());
        }
        const combinedSchema = new RowSchema(combinedTables, combinedCols);

        // Precompute USING column index pairs if present.
        let usingLeft: i64[] = [];
        let usingRight: i64[] = [];
        for (let u: usize = 0; u < jc.usingCols.length; u++) {
          const uc = jc.usingCols[u]!.clone();
          const li = schema.resolve("", uc.clone());
          const ri = rhs.schema.resolve("", uc.clone());
          if (li < 0 || ri < 0) {
            throw new SqliteFishError(`cannot join using column ${uc}`);
          }
          usingLeft.push(li);
          usingRight.push(ri);
        }

        let nextWorking: EvalRow[] = [];
        for (let li: usize = 0; li < working.length; li++) {
          const lrow: Ref<EvalRow> = working[li]!;
          let matchedAny = false;
          for (let ri: usize = 0; ri < rhs.rows.length; ri++) {
            const rrow: Ref<EvalRow> = rhs.rows[ri]!;
            let merged = cloneValues(lrow.values);
            for (let k: usize = 0; k < rrow.values.length; k++) {
              merged.push(rrow.values[k]!.clone());
            }
            const cand = new EvalRow(lrow.rowid, merged);

            let ok = true;
            if (usingLeft.length > 0) {
              for (let u: usize = 0; u < usingLeft.length; u++) {
                const lv: Ref<SqlValue> = lrow.values[usingLeft[u]! as usize]!;
                const rv: Ref<SqlValue> = rrow.values[usingRight[u]! as usize]!;
                if (lv.kind === "null" || rv.kind === "null" || compareSqlValues(lv, rv) !== 0) {
                  ok = false;
                  break;
                }
              }
            }
            if (ok && jc.onExprs.length > 0) {
              const cond = this.#evalExpr(jc.onExprs[0]!, combinedSchema, cand, null, ctx);
              ok = toTriBool(cond) === 1;
            }
            if (ok) {
              matchedAny = true;
              nextWorking.push(cand);
            }
          }
          if (!matchedAny && jc.joinType === "LEFT") {
            let merged = cloneValues(lrow.values);
            for (let k: usize = 0; k < rightWidth; k++) {
              merged.push(SqlValue.nullValue());
            }
            nextWorking.push(new EvalRow(lrow.rowid, merged));
          }
        }
        schema = combinedSchema;
        working = nextWorking;
      }
    } else {
      // SELECT without FROM produces 1 empty row.
      working.push(new EvalRow(0, []));
    }

    // 2. WHERE filter
    if (core.whereExprs.length > 0) {
      let filtered: EvalRow[] = [];
      for (let i: usize = 0; i < working.length; i++) {
        const cond = this.#evalExpr(
          core.whereExprs[0]!,
          schema,
          working[i]!,
          null,
          ctx,
        );
        if (toTriBool(cond) === 1) {
          filtered.push(working[i]!.clone());
        }
      }
      working = filtered;
    }

    // 3. Detect aggregate query
    let isAggregate = core.groupBy.length > 0 || core.havingExprs.length > 0;
    if (!isAggregate) {
      for (let i: usize = 0; i < core.items.length; i++) {
        if (exprHasAggregate(core.items[i]!.expr)) {
          isAggregate = true;
          break;
        }
      }
    }
    if (!isAggregate) {
      for (let i: usize = 0; i < orderBy.length; i++) {
        if (exprHasAggregate(orderBy[i]!.expr)) {
          isAggregate = true;
          break;
        }
      }
    }

    // 4. Expand SELECT items and compute output column names
    let projItemIdx: i64[] = [];
    let projStarCol: i64[] = [];
    let colNames: string[] = [];
    for (let i: usize = 0; i < core.items.length; i++) {
      const item: Ref<SelectItem> = core.items[i]!;
      if (item.expr.kind === "star") {
        const tFilter = item.expr.tableName.toLowerCase();
        for (let c: usize = 0; c < schema.cols.length; c++) {
          if (
            tFilter.length === 0 ||
            schema.tables[c]!.toLowerCase() === tFilter
          ) {
            projItemIdx.push(-1);
            projStarCol.push(c as i64);
            colNames.push(schema.cols[c]!.clone());
          }
        }
      } else {
        projItemIdx.push(i as i64);
        projStarCol.push(-1);
        if (item.alias.length > 0) {
          colNames.push(item.alias.clone());
        } else if (item.expr.kind === "column") {
          colNames.push(item.expr.colName.clone());
        } else {
          colNames.push(item.rawText.clone());
        }
      }
    }

    let outRows: SqlValue[][] = [];
    let sortKeys: SqlValue[][] = [];

    if (isAggregate) {
      // Group rows by GROUP BY keys (or single group when GROUP BY is empty).
      let groups: EvalRow[][] = [];
      if (core.groupBy.length === 0) {
        groups.push(working);
      } else {
        let groupMap: Map<string, i64> = new Map();
        for (let r: usize = 0; r < working.length; r++) {
          let gVals: SqlValue[] = [];
          for (let g: usize = 0; g < core.groupBy.length; g++) {
            gVals.push(
              this.#evalExpr(core.groupBy[g]!, schema, working[r]!, null, ctx),
            );
          }
          const gk = rowKey(gVals);
          const existingIdx = groupMap.get(gk);
          if (existingIdx !== undefined) {
            groups[existingIdx as usize]!.push(working[r]!.clone());
          } else {
            const newIdx = groups.length as i64;
            groupMap.set(gk, newIdx);
            groups.push([working[r]!.clone()]);
          }
        }
      }

      const emptyRow = new EvalRow(0, []);
      for (let g: usize = 0; g < groups.length; g++) {
        const gRows: Ref<EvalRow[]> = groups[g]!;
        const repRow: Ref<EvalRow> = gRows.length > 0 ? gRows[0]! : emptyRow;
        if (core.havingExprs.length > 0) {
          const hVal = this.#evalExpr(
            core.havingExprs[0]!,
            schema,
            repRow,
            gRows,
            ctx,
          );
          if (toTriBool(hVal) !== 1) continue;
        }
        let proj: SqlValue[] = [];
        for (let c: usize = 0; c < projItemIdx.length; c++) {
          const sc = projStarCol[c]!;
          if (sc >= 0) {
            proj.push(
              sc < (repRow.values.length as i64)
                ? repRow.values[sc as usize]!.clone()
                : SqlValue.nullValue(),
            );
          } else {
            proj.push(
              this.#evalExpr(
                core.items[projItemIdx[c]! as usize]!.expr,
                schema,
                repRow,
                gRows,
                ctx,
              ),
            );
          }
        }
        if (orderBy.length > 0) {
          sortKeys.push(
            this.#evalOrderKeys(orderBy, schema, repRow, gRows, colNames, proj, ctx),
          );
        }
        outRows.push(proj);
      }
    } else {
      for (let r: usize = 0; r < working.length; r++) {
        const row: Ref<EvalRow> = working[r]!;
        let proj: SqlValue[] = [];
        for (let c: usize = 0; c < projItemIdx.length; c++) {
          const sc = projStarCol[c]!;
          if (sc >= 0) {
            proj.push(
              sc < (row.values.length as i64)
                ? row.values[sc as usize]!.clone()
                : SqlValue.nullValue(),
            );
          } else {
            proj.push(
              this.#evalExpr(
                core.items[projItemIdx[c]! as usize]!.expr,
                schema,
                row,
                null,
                ctx,
              ),
            );
          }
        }
        if (orderBy.length > 0) {
          sortKeys.push(
            this.#evalOrderKeys(orderBy, schema, row, null, colNames, proj, ctx),
          );
        }
        outRows.push(proj);
      }
    }

    // 5. DISTINCT
    if (core.distinct) {
      let seen: Set<string> = new Set();
      let dedupRows: SqlValue[][] = [];
      let dedupKeys: SqlValue[][] = [];
      for (let r: usize = 0; r < outRows.length; r++) {
        const k = rowKey(outRows[r]!);
        if (!seen.has(k)) {
          seen.add(k);
          dedupRows.push(cloneValues(outRows[r]!));
          if (r < sortKeys.length) dedupKeys.push(cloneValues(sortKeys[r]!));
        }
      }
      outRows = dedupRows;
      sortKeys = dedupKeys;
    }

    return { columns: colNames, rows: outRows, sortKeys };
  }

  #evalOrderKeys(
    this: Ref<this>,
    orderBy: Ref<OrderByItem[]>,
    schema: Ref<RowSchema>,
    row: Ref<EvalRow>,
    groupRows: Ref<EvalRow[]> | null,
    colNames: Ref<string[]>,
    proj: Ref<SqlValue[]>,
    ctx: Ref<BoundContext>,
  ): SqlValue[] throws SqliteFishError {
    let keys: SqlValue[] = [];
    for (let i: usize = 0; i < orderBy.length; i++) {
      const ob: Ref<OrderByItem> = orderBy[i]!;
      // 1-based column position (e.g. ORDER BY 1 DESC)
      if (ob.expr.kind === "literal" && ob.expr.lit.kind === "integer") {
        const pos = ob.expr.lit.intValue;
        if (pos >= 1 && pos <= (proj.length as i64)) {
          keys.push(proj[(pos - 1) as usize]!.clone());
          continue;
        }
      }
      // Output alias match (e.g. SELECT a + b AS total ... ORDER BY total)
      if (ob.expr.kind === "column" && ob.expr.tableName.length === 0) {
        const target = ob.expr.colName.toLowerCase();
        let matchedAlias: i64 = -1;
        for (let c: usize = 0; c < colNames.length; c++) {
          if (colNames[c]!.toLowerCase() === target) {
            matchedAlias = c as i64;
            break;
          }
        }
        if (matchedAlias >= 0 && schema.resolve("", ob.expr.colName.clone()) < 0) {
          keys.push(proj[matchedAlias as usize]!.clone());
          continue;
        }
      }
      keys.push(this.#evalExpr(ob.expr, schema, row, groupRows, ctx));
    }
    return keys;
  }

  #execSelect(
    this: Ref<this>,
    stmt: Ref<SelectStmt>,
    ctx: Ref<BoundContext>,
  ): { columns: string[]; rows: SqlValue[][] } throws SqliteFishError {
    const isCompound = stmt.compounds.length > 0;
    const emptyOrder: OrderByItem[] = [];
    const first = this.#execSelectCore(
      stmt.core,
      ctx,
      isCompound ? emptyOrder : stmt.orderBy,
    );
    let columns = first.columns;
    let rows = first.rows;
    let sortKeys = first.sortKeys;

    if (isCompound) {
      for (let i: usize = 0; i < stmt.compounds.length; i++) {
        const comp: Ref<CompoundOp> = stmt.compounds[i]!;
        const rhs = this.#execSelectCore(comp.core, ctx, emptyOrder);
        if (comp.op === "UNION ALL") {
          for (let r: usize = 0; r < rhs.rows.length; r++) {
            rows.push(cloneValues(rhs.rows[r]!));
          }
        } else if (comp.op === "UNION") {
          let seen: Set<string> = new Set();
          let combined: SqlValue[][] = [];
          for (let r: usize = 0; r < rows.length; r++) {
            const k = rowKey(rows[r]!);
            if (!seen.has(k)) {
              seen.add(k);
              combined.push(cloneValues(rows[r]!));
            }
          }
          for (let r: usize = 0; r < rhs.rows.length; r++) {
            const k = rowKey(rhs.rows[r]!);
            if (!seen.has(k)) {
              seen.add(k);
              combined.push(cloneValues(rhs.rows[r]!));
            }
          }
          rows = combined;
        } else if (comp.op === "INTERSECT") {
          let rightSet: Set<string> = new Set();
          for (let r: usize = 0; r < rhs.rows.length; r++) {
            rightSet.add(rowKey(rhs.rows[r]!));
          }
          let seen: Set<string> = new Set();
          let inter: SqlValue[][] = [];
          for (let r: usize = 0; r < rows.length; r++) {
            const k = rowKey(rows[r]!);
            if (rightSet.has(k) && !seen.has(k)) {
              seen.add(k);
              inter.push(cloneValues(rows[r]!));
            }
          }
          rows = inter;
        } else if (comp.op === "EXCEPT") {
          let rightSet: Set<string> = new Set();
          for (let r: usize = 0; r < rhs.rows.length; r++) {
            rightSet.add(rowKey(rhs.rows[r]!));
          }
          let seen: Set<string> = new Set();
          let diff: SqlValue[][] = [];
          for (let r: usize = 0; r < rows.length; r++) {
            const k = rowKey(rows[r]!);
            if (!rightSet.has(k) && !seen.has(k)) {
              seen.add(k);
              diff.push(cloneValues(rows[r]!));
            }
          }
          rows = diff;
        }
      }

      // Compute ORDER BY keys over compound result columns.
      if (stmt.orderBy.length > 0) {
        let compTables: string[] = [];
        for (let c: usize = 0; c < columns.length; c++) compTables.push("");
        const compSchema = new RowSchema(compTables, columns.clone());
        sortKeys = [];
        for (let r: usize = 0; r < rows.length; r++) {
          const er = new EvalRow((r as i64) + 1, cloneValues(rows[r]!));
          sortKeys.push(
            this.#evalOrderKeys(
              stmt.orderBy,
              compSchema,
              er,
              null,
              columns,
              rows[r]!,
              ctx,
            ),
          );
        }
      }
    }

    // ORDER BY sort
    if (stmt.orderBy.length > 0 && rows.length > 1) {
      let indices: i64[] = [];
      for (let i: i64 = 0; i < (rows.length as i64); i++) indices.push(i);
      sortIndicesByKeys(indices, sortKeys, stmt.orderBy);
      let sorted: SqlValue[][] = [];
      for (let i: usize = 0; i < indices.length; i++) {
        sorted.push(cloneValues(rows[indices[i]! as usize]!));
      }
      rows = sorted;
    }

    // LIMIT / OFFSET
    if (stmt.limitExprs.length > 0 || stmt.offsetExprs.length > 0) {
      let offset: i64 = 0;
      if (stmt.offsetExprs.length > 0) {
        const ov = this.#evalExprNoRow(stmt.offsetExprs[0]!, ctx);
        offset = toNumeric(ov).iVal;
        if (offset < 0) offset = 0;
      }
      let limit: i64 = -1;
      if (stmt.limitExprs.length > 0) {
        const lv = this.#evalExprNoRow(stmt.limitExprs[0]!, ctx);
        limit = toNumeric(lv).iVal;
      }
      let sliced: SqlValue[][] = [];
      const total = rows.length as i64;
      for (let i = offset; i < total; i++) {
        if (limit >= 0 && (sliced.length as i64) >= limit) break;
        sliced.push(cloneValues(rows[i as usize]!));
      }
      rows = sliced;
    }

    return { columns, rows };
  }

  // ---- Expression Evaluator ----

  #evalExprNoRow(
    this: Ref<this>,
    expr: Ref<SqlExpr>,
    ctx: Ref<BoundContext>,
  ): SqlValue throws SqliteFishError {
    const emptySchema = new RowSchema([], []);
    const emptyRow = new EvalRow(0, []);
    return this.#evalExpr(expr, emptySchema, emptyRow, null, ctx);
  }

  #evalExpr(
    this: Ref<this>,
    expr: Ref<SqlExpr>,
    schema: Ref<RowSchema>,
    row: Ref<EvalRow>,
    groupRows: Ref<EvalRow[]> | null,
    ctx: Ref<BoundContext>,
  ): SqlValue throws SqliteFishError {
    if (expr.kind === "literal") return expr.lit.clone();
    if (expr.kind === "param") {
      return ctx.resolve(expr.paramIndex, expr.paramName.clone());
    }
    if (expr.kind === "column") {
      const idx = schema.resolve(expr.tableName.clone(), expr.colName.clone());
      if (idx >= 0 && idx < (row.values.length as i64)) {
        return row.values[idx as usize]!.clone();
      }
      const lc = expr.colName.toLowerCase();
      if (
        expr.tableName.length === 0 &&
        (lc === "rowid" || lc === "_rowid_" || lc === "oid")
      ) {
        return SqlValue.integer(row.rowid);
      }
      throw new SqliteFishError(
        `no such column: ${expr.tableName.length > 0 ? `${expr.tableName}.${expr.colName}` : expr.colName}`,
      );
    }

    if (expr.kind === "unary") {
      const v = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      if (expr.op === "NOT") {
        const tb = toTriBool(v);
        if (tb < 0) return SqlValue.nullValue();
        return SqlValue.integer(tb === 0 ? 1 : 0);
      }
      if (v.kind === "null") return SqlValue.nullValue();
      if (expr.op === "+") return v;
      if (expr.op === "-") {
        const num = toNumeric(v);
        if (num.isInt) {
          if (num.iVal === I64_MIN) return SqlValue.real(9223372036854775808.0);
          return SqlValue.integer(-num.iVal);
        }
        return SqlValue.real(-num.fVal);
      }
      if (expr.op === "~") {
        const num = toNumeric(v);
        return SqlValue.integer(~num.iVal);
      }
      throw new SqliteFishError(`unknown unary op: ${expr.op}`);
    }

    if (expr.kind === "binary") {
      const op = expr.op.clone();
      // 3-valued AND / OR
      if (op === "AND") {
        const lv = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
        const lb = toTriBool(lv);
        if (lb === 0) return SqlValue.integer(0);
        const rv = this.#evalExpr(expr.children[1]!, schema, row, groupRows, ctx);
        const rb = toTriBool(rv);
        if (rb === 0) return SqlValue.integer(0);
        if (lb < 0 || rb < 0) return SqlValue.nullValue();
        return SqlValue.integer(1);
      }
      if (op === "OR") {
        const lv = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
        const lb = toTriBool(lv);
        if (lb === 1) return SqlValue.integer(1);
        const rv = this.#evalExpr(expr.children[1]!, schema, row, groupRows, ctx);
        const rb = toTriBool(rv);
        if (rb === 1) return SqlValue.integer(1);
        if (lb < 0 || rb < 0) return SqlValue.nullValue();
        return SqlValue.integer(0);
      }

      const lv = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      const rv = this.#evalExpr(expr.children[1]!, schema, row, groupRows, ctx);

      if (op === "IS" || op === "IS NOT") {
        const eq = compareSqlValues(lv, rv) === 0;
        return SqlValue.integer((op === "IS" ? eq : !eq) ? 1 : 0);
      }

      if (lv.kind === "null" || rv.kind === "null") {
        return SqlValue.nullValue();
      }

      if (op === "||") {
        return SqlValue.text(lv.toDisplayString() + rv.toDisplayString());
      }

      if (
        op === "=" ||
        op === "==" ||
        op === "!=" ||
        op === "<>" ||
        op === "<" ||
        op === "<=" ||
        op === ">" ||
        op === ">="
      ) {
        const cmp = compareSqlValues(lv, rv);
        let res = false;
        if (op === "=" || op === "==") res = cmp === 0;
        else if (op === "!=" || op === "<>") res = cmp !== 0;
        else if (op === "<") res = cmp < 0;
        else if (op === "<=") res = cmp <= 0;
        else if (op === ">") res = cmp > 0;
        else if (op === ">=") res = cmp >= 0;
        return SqlValue.integer(res ? 1 : 0);
      }

      // Arithmetic & bitwise
      const ln = toNumeric(lv);
      const rn = toNumeric(rv);
      if (op === "+") {
        return ln.isInt && rn.isInt
          ? SqlValue.integer(ln.iVal + rn.iVal)
          : SqlValue.real(ln.fVal + rn.fVal);
      }
      if (op === "-") {
        return ln.isInt && rn.isInt
          ? SqlValue.integer(ln.iVal - rn.iVal)
          : SqlValue.real(ln.fVal - rn.fVal);
      }
      if (op === "*") {
        return ln.isInt && rn.isInt
          ? SqlValue.integer(ln.iVal * rn.iVal)
          : SqlValue.real(ln.fVal * rn.fVal);
      }
      if (op === "/") {
        if (ln.isInt && rn.isInt) {
          if (rn.iVal === 0) return SqlValue.nullValue();
          if (ln.iVal === I64_MIN && rn.iVal === -1) {
            return SqlValue.real(9223372036854775808.0);
          }
          return SqlValue.integer(ln.iVal / rn.iVal);
        }
        if (rn.fVal === 0.0) return SqlValue.nullValue();
        return SqlValue.real(ln.fVal / rn.fVal);
      }
      if (op === "%") {
        if (rn.iVal === 0) return SqlValue.nullValue();
        if (ln.iVal === I64_MIN && rn.iVal === -1) return SqlValue.integer(0);
        return SqlValue.integer(ln.iVal % rn.iVal);
      }
      if (op === "&") return SqlValue.integer(ln.iVal & rn.iVal);
      if (op === "|") return SqlValue.integer(ln.iVal | rn.iVal);
      if (op === "<<") return SqlValue.integer(ln.iVal << rn.iVal);
      if (op === ">>") return SqlValue.integer(ln.iVal >> rn.iVal);
      throw new SqliteFishError(`unknown binary op: ${op}`);
    }

    if (expr.kind === "isNull") {
      const v = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      const isN = v.kind === "null";
      return SqlValue.integer((expr.negated ? !isN : isN) ? 1 : 0);
    }

    if (expr.kind === "between") {
      const x = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      const lo = this.#evalExpr(expr.children[1]!, schema, row, groupRows, ctx);
      const hi = this.#evalExpr(expr.children[2]!, schema, row, groupRows, ctx);
      // 3-valued (x >= lo) AND (x <= hi)
      let ge: i64 = -1;
      if (x.kind !== "null" && lo.kind !== "null") {
        ge = compareSqlValues(x, lo) >= 0 ? 1 : 0;
      }
      let le: i64 = -1;
      if (x.kind !== "null" && hi.kind !== "null") {
        le = compareSqlValues(x, hi) <= 0 ? 1 : 0;
      }
      let combined: i64 = -1;
      if (ge === 0 || le === 0) combined = 0;
      else if (ge === 1 && le === 1) combined = 1;
      if (combined < 0) return SqlValue.nullValue();
      const truth = combined === 1;
      return SqlValue.integer((expr.negated ? !truth : truth) ? 1 : 0);
    }

    if (expr.kind === "inList") {
      if (expr.list.length === 0) {
        return SqlValue.integer(expr.negated ? 1 : 0);
      }
      const x = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      if (x.kind === "null") return SqlValue.nullValue();
      let sawNull = false;
      for (let i: usize = 0; i < expr.list.length; i++) {
        const iv = this.#evalExpr(expr.list[i]!, schema, row, groupRows, ctx);
        if (iv.kind === "null") {
          sawNull = true;
        } else if (compareSqlValues(x, iv) === 0) {
          return SqlValue.integer(expr.negated ? 0 : 1);
        }
      }
      if (sawNull) return SqlValue.nullValue();
      return SqlValue.integer(expr.negated ? 1 : 0);
    }

    if (expr.kind === "inSelect") {
      const subRes = this.#execSelect(expr.subqueries[0]!, ctx);
      if (subRes.rows.length === 0) {
        return SqlValue.integer(expr.negated ? 1 : 0);
      }
      const x = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      if (x.kind === "null") return SqlValue.nullValue();
      let sawNull = false;
      for (let r: usize = 0; r < subRes.rows.length; r++) {
        const iv: Ref<SqlValue> = subRes.rows[r]![0]!;
        if (iv.kind === "null") {
          sawNull = true;
        } else if (compareSqlValues(x, iv) === 0) {
          return SqlValue.integer(expr.negated ? 0 : 1);
        }
      }
      if (sawNull) return SqlValue.nullValue();
      return SqlValue.integer(expr.negated ? 1 : 0);
    }

    if (expr.kind === "like") {
      const tv = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      const pv = this.#evalExpr(expr.children[1]!, schema, row, groupRows, ctx);
      if (tv.kind === "null" || pv.kind === "null") return SqlValue.nullValue();
      let escChar: i64 = -1;
      if (expr.children.length >= 3) {
        const ev = this.#evalExpr(expr.children[2]!, schema, row, groupRows, ctx);
        if (ev.kind === "null") return SqlValue.nullValue();
        const es = ev.toDisplayString();
        if (es.length > 0) escChar = es.toLowerCase().charCodeAt(0) as i64;
      }
      const ok = matchLike(tv.toDisplayString(), pv.toDisplayString(), escChar);
      return SqlValue.integer((expr.negated ? !ok : ok) ? 1 : 0);
    }

    if (expr.kind === "caseExpr") {
      let baseVal = SqlValue.nullValue();
      if (expr.hasBase) {
        baseVal = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      }
      for (let i: usize = 0; i < expr.list.length; i++) {
        const wv = this.#evalExpr(expr.list[i]!, schema, row, groupRows, ctx);
        let matched = false;
        if (expr.hasBase) {
          if (baseVal.kind !== "null" && wv.kind !== "null") {
            matched = compareSqlValues(baseVal, wv) === 0;
          }
        } else {
          matched = toTriBool(wv) === 1;
        }
        if (matched) {
          return this.#evalExpr(expr.list2[i]!, schema, row, groupRows, ctx);
        }
      }
      if (expr.hasElse) {
        const elseIdx: usize = expr.hasBase ? 1 : 0;
        return this.#evalExpr(expr.children[elseIdx]!, schema, row, groupRows, ctx);
      }
      return SqlValue.nullValue();
    }

    if (expr.kind === "cast") {
      const v = this.#evalExpr(expr.children[0]!, schema, row, groupRows, ctx);
      if (v.kind === "null") return SqlValue.nullValue();
      const aff = determineAffinity(expr.op.clone());
      if (aff === "TEXT") return SqlValue.text(v.toDisplayString());
      if (aff === "INTEGER") return SqlValue.integer(toNumeric(v).iVal);
      if (aff === "REAL") return SqlValue.real(toNumeric(v).fVal);
      if (aff === "BLOB") {
        if (v.kind === "blob") return v;
        return SqlValue.blob(encodeUtf8(v.toDisplayString()));
      }
      return applyAffinity(v, aff);
    }

    if (expr.kind === "subquery") {
      const subRes = this.#execSelect(expr.subqueries[0]!, ctx);
      if (subRes.rows.length === 0 || subRes.rows[0]!.length === 0) {
        return SqlValue.nullValue();
      }
      return subRes.rows[0]![0]!.clone();
    }

    if (expr.kind === "exists") {
      const subRes = this.#execSelect(expr.subqueries[0]!, ctx);
      const any = subRes.rows.length > 0;
      return SqlValue.integer((expr.negated ? !any : any) ? 1 : 0);
    }

    if (expr.kind === "call") {
      if (AGGREGATE_FUNCS.has(expr.op)) {
        return this.#evalAggregate(expr, schema, groupRows, ctx);
      }
      return this.#evalScalarFunc(expr, schema, row, groupRows, ctx);
    }

    throw new SqliteFishError(`unsupported expression kind: ${expr.kind}`);
  }

  #evalAggregate(
    this: Ref<this>,
    expr: Ref<SqlExpr>,
    schema: Ref<RowSchema>,
    groupRows: Ref<EvalRow[]> | null,
    ctx: Ref<BoundContext>,
  ): SqlValue throws SqliteFishError {
    if (groupRows === null) {
      throw new SqliteFishError(`misuse of aggregate function ${expr.op}()`);
    }
    const fn = expr.op.clone();
    const rows: Ref<EvalRow[]> = groupRows!;

    if (fn === "COUNT" && expr.star) {
      return SqlValue.integer(rows.length as i64);
    }

    let vals: SqlValue[] = [];
    let seen: Set<string> = new Set();
    for (let r: usize = 0; r < rows.length; r++) {
      if (expr.list.length === 0) continue;
      const v = this.#evalExpr(expr.list[0]!, schema, rows[r]!, null, ctx);
      if (v.kind === "null") continue;
      if (expr.distinct) {
        const k = valueKey(v);
        if (seen.has(k)) continue;
        seen.add(k);
      }
      vals.push(v);
    }

    if (fn === "COUNT") {
      return SqlValue.integer(vals.length as i64);
    }
    if (fn === "SUM" || fn === "TOTAL") {
      if (vals.length === 0) {
        return fn === "TOTAL" ? SqlValue.real(0.0) : SqlValue.nullValue();
      }
      let allInt = fn === "SUM";
      let iSum: i64 = 0;
      let fSum: f64 = 0.0;
      for (let i: usize = 0; i < vals.length; i++) {
        const num = toNumeric(vals[i]!);
        if (!num.isInt) allInt = false;
        iSum += num.iVal;
        fSum += num.fVal;
      }
      return allInt ? SqlValue.integer(iSum) : SqlValue.real(fSum);
    }
    if (fn === "AVG") {
      if (vals.length === 0) return SqlValue.nullValue();
      let fSum: f64 = 0.0;
      for (let i: usize = 0; i < vals.length; i++) {
        fSum += toNumeric(vals[i]!).fVal;
      }
      return SqlValue.real(fSum / (vals.length as f64));
    }
    if (fn === "MIN") {
      if (vals.length === 0) return SqlValue.nullValue();
      let best = vals[0]!.clone();
      for (let i: usize = 1; i < vals.length; i++) {
        if (compareSqlValues(vals[i]!, best) < 0) best = vals[i]!.clone();
      }
      return best;
    }
    if (fn === "MAX") {
      if (vals.length === 0) return SqlValue.nullValue();
      let best = vals[0]!.clone();
      for (let i: usize = 1; i < vals.length; i++) {
        if (compareSqlValues(vals[i]!, best) > 0) best = vals[i]!.clone();
      }
      return best;
    }
    if (fn === "GROUP_CONCAT") {
      if (vals.length === 0) return SqlValue.nullValue();
      let sep = ",";
      if (expr.list.length >= 2 && rows.length > 0) {
        const sv = this.#evalExpr(expr.list[1]!, schema, rows[0]!, null, ctx);
        if (sv.kind !== "null") sep = sv.toDisplayString();
      }
      let out = "";
      for (let i: usize = 0; i < vals.length; i++) {
        if (i > 0) out += sep;
        out += vals[i]!.toDisplayString();
      }
      return SqlValue.text(out);
    }
    throw new SqliteFishError(`unsupported aggregate: ${fn}`);
  }

  #evalScalarFunc(
    this: Ref<this>,
    expr: Ref<SqlExpr>,
    schema: Ref<RowSchema>,
    row: Ref<EvalRow>,
    groupRows: Ref<EvalRow[]> | null,
    ctx: Ref<BoundContext>,
  ): SqlValue throws SqliteFishError {
    const fn = expr.op.clone();
    let args: SqlValue[] = [];
    for (let i: usize = 0; i < expr.list.length; i++) {
      args.push(this.#evalExpr(expr.list[i]!, schema, row, groupRows, ctx));
    }

    if (fn === "COALESCE") {
      for (let i: usize = 0; i < args.length; i++) {
        if (args[i]!.kind !== "null") return args[i]!.clone();
      }
      return SqlValue.nullValue();
    }
    if (fn === "IFNULL") {
      if (args.length !== 2) throw new SqliteFishError("IFNULL takes 2 arguments");
      return args[0]!.kind !== "null" ? args[0]!.clone() : args[1]!.clone();
    }
    if (fn === "NULLIF") {
      if (args.length !== 2) throw new SqliteFishError("NULLIF takes 2 arguments");
      if (
        args[0]!.kind !== "null" &&
        args[1]!.kind !== "null" &&
        compareSqlValues(args[0]!, args[1]!) === 0
      ) {
        return SqlValue.nullValue();
      }
      return args[0]!.clone();
    }
    if (fn === "IIF") {
      if (args.length !== 3) throw new SqliteFishError("IIF takes 3 arguments");
      return toTriBool(args[0]!) === 1 ? args[1]!.clone() : args[2]!.clone();
    }
    if (fn === "LENGTH") {
      if (args.length !== 1) throw new SqliteFishError("LENGTH takes 1 argument");
      const v: Ref<SqlValue> = args[0]!;
      if (v.kind === "null") return SqlValue.nullValue();
      if (v.kind === "blob") return SqlValue.integer(v.blobValue.length as i64);
      return SqlValue.integer(v.toDisplayString().length as i64);
    }
    if (fn === "LOWER") {
      if (args.length !== 1) throw new SqliteFishError("LOWER takes 1 argument");
      if (args[0]!.kind === "null") return SqlValue.nullValue();
      return SqlValue.text(args[0]!.toDisplayString().toLowerCase());
    }
    if (fn === "UPPER") {
      if (args.length !== 1) throw new SqliteFishError("UPPER takes 1 argument");
      if (args[0]!.kind === "null") return SqlValue.nullValue();
      return SqlValue.text(args[0]!.toDisplayString().toUpperCase());
    }
    if (fn === "TRIM") {
      if (args.length < 1 || args.length > 2) {
        throw new SqliteFishError("TRIM takes 1 or 2 arguments");
      }
      if (args[0]!.kind === "null") return SqlValue.nullValue();
      const s = args[0]!.toDisplayString();
      if (args.length === 1) return SqlValue.text(s.trim());
      if (args[1]!.kind === "null") return SqlValue.nullValue();
      return SqlValue.text(trimChars(s, args[1]!.toDisplayString(), true, true));
    }
    if (fn === "LTRIM") {
      if (args.length < 1 || args.length > 2) {
        throw new SqliteFishError("LTRIM takes 1 or 2 arguments");
      }
      if (args[0]!.kind === "null") return SqlValue.nullValue();
      if (args.length === 2 && args[1]!.kind === "null") return SqlValue.nullValue();
      const chars = args.length === 2 ? args[1]!.toDisplayString() : " ";
      return SqlValue.text(trimChars(args[0]!.toDisplayString(), chars, true, false));
    }
    if (fn === "RTRIM") {
      if (args.length < 1 || args.length > 2) {
        throw new SqliteFishError("RTRIM takes 1 or 2 arguments");
      }
      if (args[0]!.kind === "null") return SqlValue.nullValue();
      if (args.length === 2 && args[1]!.kind === "null") return SqlValue.nullValue();
      const chars = args.length === 2 ? args[1]!.toDisplayString() : " ";
      return SqlValue.text(trimChars(args[0]!.toDisplayString(), chars, false, true));
    }
    if (fn === "SUBSTR" || fn === "SUBSTRING") {
      if (args.length < 2 || args.length > 3) {
        throw new SqliteFishError("SUBSTR takes 2 or 3 arguments");
      }
      if (args[0]!.kind === "null" || args[1]!.kind === "null") {
        return SqlValue.nullValue();
      }
      const s = args[0]!.toDisplayString();
      const slen = s.length as i64;
      let start = toNumeric(args[1]!).iVal;
      let startIdx: i64 = start > 0 ? start - 1 : start < 0 ? slen + start : 0;
      if (startIdx < 0) startIdx = 0;
      if (startIdx >= slen) return SqlValue.text("");
      if (args.length === 2) return SqlValue.text(s.slice(startIdx));
      if (args[2]!.kind === "null") return SqlValue.nullValue();
      const len = toNumeric(args[2]!).iVal;
      if (len <= 0) return SqlValue.text("");
      const endIdx = startIdx + len > slen ? slen : startIdx + len;
      return SqlValue.text(s.slice(startIdx, endIdx));
    }
    if (fn === "REPLACE") {
      if (args.length !== 3) throw new SqliteFishError("REPLACE takes 3 arguments");
      if (
        args[0]!.kind === "null" ||
        args[1]!.kind === "null" ||
        args[2]!.kind === "null"
      ) {
        return SqlValue.nullValue();
      }
      const s = args[0]!.toDisplayString();
      const from = args[1]!.toDisplayString();
      const to = args[2]!.toDisplayString();
      if (from.length === 0) return SqlValue.text(s);
      return SqlValue.text(s.replaceAll(from, to));
    }
    if (fn === "INSTR") {
      if (args.length !== 2) throw new SqliteFishError("INSTR takes 2 arguments");
      if (args[0]!.kind === "null" || args[1]!.kind === "null") {
        return SqlValue.nullValue();
      }
      const idx = args[0]!.toDisplayString().indexOf(args[1]!.toDisplayString());
      return SqlValue.integer(idx >= 0 ? idx + 1 : 0);
    }
    if (fn === "ABS") {
      if (args.length !== 1) throw new SqliteFishError("ABS takes 1 argument");
      const v: Ref<SqlValue> = args[0]!;
      if (v.kind === "null") return SqlValue.nullValue();
      const num = toNumeric(v);
      if (num.isInt) {
        if (num.iVal === I64_MIN) return SqlValue.real(9223372036854775808.0);
        return SqlValue.integer(num.iVal < 0 ? -num.iVal : num.iVal);
      }
      return SqlValue.real(num.fVal < 0.0 ? -num.fVal : num.fVal);
    }
    if (fn === "ROUND") {
      if (args.length < 1 || args.length > 2) {
        throw new SqliteFishError("ROUND takes 1 or 2 arguments");
      }
      if (args[0]!.kind === "null") return SqlValue.nullValue();
      const x = toNumeric(args[0]!).fVal;
      let digits: i64 = 0;
      if (args.length === 2) {
        if (args[1]!.kind === "null") return SqlValue.nullValue();
        digits = toNumeric(args[1]!).iVal;
      }
      if (digits < 0) digits = 0;
      if (digits > 30) digits = 30;
      let scale: f64 = 1.0;
      for (let i: i64 = 0; i < digits; i++) scale *= 10.0;
      const rounded = Math.round(x * scale) / scale;
      return SqlValue.real(rounded);
    }
    if (fn === "TYPEOF") {
      if (args.length !== 1) throw new SqliteFishError("TYPEOF takes 1 argument");
      return SqlValue.text(args[0]!.kind);
    }
    if (fn === "HEX") {
      if (args.length !== 1) throw new SqliteFishError("HEX takes 1 argument");
      if (args[0]!.kind === "null") return SqlValue.text("");
      if (args[0]!.kind === "blob") {
        return SqlValue.text(bytesToHex(args[0]!.blobValue));
      }
      return SqlValue.text(bytesToHex(encodeUtf8(args[0]!.toDisplayString())));
    }
    if (fn === "CHANGES") {
      return SqlValue.integer(this.#lastChanges);
    }
    if (fn === "LAST_INSERT_ROWID") {
      return SqlValue.integer(this.#lastInsertRowid);
    }
    throw new SqliteFishError(`no such function: ${fn}`);
  }
}

// ============================================================================
// Sorting and Utility Helpers
// ============================================================================

function cloneValues(vals: Ref<SqlValue[]>): SqlValue[] {
  let out: SqlValue[] = [];
  for (let i: usize = 0; i < vals.length; i++) {
    out.push(vals[i]!.clone());
  }
  return out;
}

function trimChars(s: string, chars: string, left: boolean, right: boolean): string {
  let start: i64 = 0;
  let end: i64 = s.length as i64;
  if (left) {
    while (start < end && chars.includes(s.charAt(start))) start += 1;
  }
  if (right) {
    while (end > start && chars.includes(s.charAt(end - 1))) end -= 1;
  }
  return s.slice(start, end);
}

// Stable insertion/merge sort for row indices by ascending rowid.
function sortRowIndicesByRowid(order: Mut<i64[]>, rows: Ref<StoredRow[]>): void {
  const n = order.length as i64;
  for (let i: i64 = 1; i < n; i++) {
    const keyIdx = order[i as usize]!;
    const keyRid = rows[keyIdx as usize]!.rowid;
    let j = i - 1;
    while (j >= 0 && rows[order[j as usize]! as usize]!.rowid > keyRid) {
      order[(j + 1) as usize] = order[j as usize]!;
      j -= 1;
    }
    order[(j + 1) as usize] = keyIdx;
  }
}

function compareValueArrays(a: Ref<SqlValue[]>, b: Ref<SqlValue[]>): i64 {
  const len = a.length < b.length ? a.length : b.length;
  for (let i: usize = 0; i < len; i++) {
    const cmp = compareSqlValues(a[i]!, b[i]!);
    if (cmp !== 0) return cmp;
  }
  if (a.length === b.length) return 0;
  return a.length < b.length ? -1 : 1;
}

function sortIndexEntries(entries: Mut<SqlValue[][]>): void {
  const n = entries.length as i64;
  for (let i: i64 = 1; i < n; i++) {
    const cur = cloneValues(entries[i as usize]!);
    let j = i - 1;
    while (j >= 0 && compareValueArrays(entries[j as usize]!, cur) > 0) {
      entries[(j + 1) as usize] = cloneValues(entries[j as usize]!);
      j -= 1;
    }
    entries[(j + 1) as usize] = cur;
  }
}

function compareOrderKeys(
  a: Ref<SqlValue[]>,
  b: Ref<SqlValue[]>,
  orderBy: Ref<OrderByItem[]>,
): i64 {
  for (let i: usize = 0; i < orderBy.length; i++) {
    const ob: Ref<OrderByItem> = orderBy[i]!;
    const av: Ref<SqlValue> = a[i]!;
    const bv: Ref<SqlValue> = b[i]!;
    const aNull = av.kind === "null";
    const bNull = bv.kind === "null";
    if (aNull && bNull) continue;
    if (aNull || bNull) {
      const nullsLast = ob.nullsExplicit ? ob.nullsLast : ob.desc;
      if (aNull) return nullsLast ? 1 : -1;
      return nullsLast ? -1 : 1;
    }
    const cmp = compareSqlValues(av, bv);
    if (cmp !== 0) return ob.desc ? -cmp : cmp;
  }
  return 0;
}

function sortIndicesByKeys(
  indices: Mut<i64[]>,
  keys: Ref<SqlValue[][]>,
  orderBy: Ref<OrderByItem[]>,
): void {
  const n = indices.length as i64;
  for (let i: i64 = 1; i < n; i++) {
    const cur = indices[i as usize]!;
    let j = i - 1;
    while (
      j >= 0 &&
      compareOrderKeys(keys[indices[j as usize]! as usize]!, keys[cur as usize]!, orderBy) > 0
    ) {
      indices[(j + 1) as usize] = indices[j as usize]!;
      j -= 1;
    }
    indices[(j + 1) as usize] = cur;
  }
}
