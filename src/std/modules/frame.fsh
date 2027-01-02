// Columnar data frames (std:frame) with typed arrays (i64[], f64[], string[], boolean[]),
// optional validity bitmaps, SIMD-accelerated numeric aggregations and filtering, relational
// operations (select, filter, sortBy, groupBy/agg, inner/left join, head/tail), CSV, JSON Lines,
// pure-Fish Parquet v1 reader/writer (with UNCOMPRESSED, SNAPPY, GZIP, ZSTD, BROTLI, and LZ4_RAW
// codecs), and formatted table/HTML display.

import {
  formatRecords,
  parseRecords,
  type CsvOptions,
} from "std:csv";
import { readFileSync, writeFileSync } from "std:fs";
import {
  brotliCompressSync,
  brotliDecompressSync,
  gunzipSync,
  gzipSync,
  zstdCompressSync,
  zstdDecompressSync,
} from "std:zlib";

export class FrameError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "FrameError";
  }
}

export type ColumnType = "i64" | "f64" | "string" | "boolean";

export type Columns<Row> = { [K in keyof Row]: Row[K][] };

export type ColumnSchema = {
  name: string;
  kind: ColumnType;
  nullable: boolean;
};

export type CmpOp = "eq" | "ne" | "lt" | "le" | "gt" | "ge";

export type AggOp = "sum" | "mean" | "min" | "max" | "count";

export type AggSpec = {
  column: string;
  op: AggOp;
  as?: string;
};

export type JoinType = "inner" | "left";

export type JoinOptions = {
  on?: string;
  leftOn?: string;
  rightOn?: string;
  how?: JoinType;
  suffix?: string;
};

export type FrameCsvOptions = {
  separator?: string;
  bom?: boolean;
  hasHeader?: boolean;
  schema?: Record<string, ColumnType>;
  nullValues?: string[];
};

export type FrameJsonlOptions = {
  schema?: Record<string, ColumnType>;
};

export type ParquetCodec =
  | "uncompressed"
  | "snappy"
  | "gzip"
  | "zstd"
  | "brotli"
  | "lz4_raw";

export type ParquetWriteOptions = {
  codec?: ParquetCodec;
};

export type TableFormatOptions = {
  maxRows?: i64;
  maxColWidth?: i64;
  showTypes?: boolean;
  style?: "ascii" | "unicode" | "markdown";
};

export type DictEncoding = {
  codes: i32[];
  values: string[];
};

// Maximum decompressed page size allowed by the Parquet reader (128 MiB).
const __PARQUET_MAX_PAGE_BYTES: i64 = 134217728;
const __PARQUET_MAX_COLUMNS: i64 = 4096;
const __PARQUET_MAX_ROWS: i64 = 100000000;

// ---------------------------------------------------------------------------
// Validity bitmap helpers (1 bit per row: 1 = valid, 0 = null)
// ---------------------------------------------------------------------------

function validityWordCount(len: i64): i64 {
  if (len <= 0) return 0;
  return (len + 63) >> 6;
}

function makeAllValidBitmap(len: i64): u64[] {
  const words = validityWordCount(len);
  let bits: u64[] = [];
  for (let w: i64 = 0; w < words; w++) {
    bits.push((-1 as i64) as u64);
  }
  const rem = len & 63;
  if (words > 0 && rem > 0) {
    const mask: u64 = ((1 as u64) << (rem as u64)) - (1 as u64);
    bits[(words - 1) as usize] = mask;
  }
  return bits;
}

function bitmapGet(bits: Ref<u64[]>, idx: i64): boolean {
  const word = (idx >> 6) as usize;
  const bit = (idx & 63) as u64;
  return ((bits[word] >> bit) & (1 as u64)) !== (0 as u64);
}

function bitmapSet(bits: Mut<u64[]>, idx: i64, valid: boolean): void {
  const word = (idx >> 6) as usize;
  const bit = (idx & 63) as u64;
  const mask: u64 = (1 as u64) << bit;
  if (valid) {
    bits[word] = bits[word] | mask;
  } else {
    bits[word] = bits[word] & ~mask;
  }
}

function bitmapCountNulls(bits: Ref<u64[]>, len: i64): i64 {
  let nulls: i64 = 0;
  for (let i: i64 = 0; i < len; i++) {
    if (!bitmapGet(bits, i)) nulls += 1;
  }
  return nulls;
}

function cloneBitmap(bits: Ref<u64[]>): u64[] {
  let out: u64[] = [];
  for (let i: usize = 0; i < bits.length; i++) {
    out.push(bits[i]);
  }
  return out;
}

// ---------------------------------------------------------------------------
// SIMD and branchless numeric kernels
// ---------------------------------------------------------------------------

function simdSumF64(data: Ref<f64[]>): f64 {
  const n = data.length as i64;
  let acc = f64x4.splat(0.0);
  let i: i64 = 0;
  const limit = n - (n & 3);
  while (i < limit) {
    acc = acc + f64x4.load(data, i as usize);
    i += 4;
  }
  let total = acc.sum();
  while (i < n) {
    total += data[i as usize];
    i += 1;
  }
  return total;
}

function simdMinF64(data: Ref<f64[]>): f64 | null {
  const n = data.length as i64;
  if (n === 0) return null;
  let i: i64 = 0;
  let found = false;
  let best: f64 = 0.0;
  // Find first non-NaN value to seed vector accumulator
  while (i < n) {
    const v = data[i as usize];
    if (!Number.isNaN(v)) {
      best = v;
      found = true;
      i += 1;
      break;
    }
    i += 1;
  }
  if (!found) return null;

  let vec = f64x4.splat(best);
  while (i + 4 <= n) {
    const chunk = f64x4.load(data, i as usize);
    // Replace any NaN lane with current best via self-equality check
    const valid = chunk.eq(chunk);
    const clean = valid.select(chunk, vec);
    const lt = clean.lt(vec);
    vec = lt.select(clean, vec);
    i += 4;
  }
  best = vec.min();
  while (i < n) {
    const v = data[i as usize];
    if (!Number.isNaN(v) && v < best) best = v;
    i += 1;
  }
  return best;
}

function simdMaxF64(data: Ref<f64[]>): f64 | null {
  const n = data.length as i64;
  if (n === 0) return null;
  let i: i64 = 0;
  let found = false;
  let best: f64 = 0.0;
  while (i < n) {
    const v = data[i as usize];
    if (!Number.isNaN(v)) {
      best = v;
      found = true;
      i += 1;
      break;
    }
    i += 1;
  }
  if (!found) return null;

  let vec = f64x4.splat(best);
  while (i + 4 <= n) {
    const chunk = f64x4.load(data, i as usize);
    const valid = chunk.eq(chunk);
    const clean = valid.select(chunk, vec);
    const gt = clean.gt(vec);
    vec = gt.select(clean, vec);
    i += 4;
  }
  best = vec.max();
  while (i < n) {
    const v = data[i as usize];
    if (!Number.isNaN(v) && v > best) best = v;
    i += 1;
  }
  return best;
}

function simdSumI64(data: Ref<i64[]>): i64 {
  const n = data.length as i64;
  let acc = i64x2.splat(0);
  let i: i64 = 0;
  const limit = n - (n & 1);
  while (i < limit) {
    acc = acc + i64x2.load(data, i as usize);
    i += 2;
  }
  let total = acc.sum();
  while (i < n) {
    total += data[i as usize];
    i += 1;
  }
  return total;
}

function simdMinI64(data: Ref<i64[]>): i64 | null {
  const n = data.length as i64;
  if (n === 0) return null;
  let best = data[0];
  let vec = i64x2.splat(best);
  let i: i64 = 1;
  while (i + 2 <= n) {
    const chunk = i64x2.load(data, i as usize);
    vec = chunk.lt(vec).select(chunk, vec);
    i += 2;
  }
  best = vec.min();
  while (i < n) {
    const v = data[i as usize];
    if (v < best) best = v;
    i += 1;
  }
  return best;
}

function simdMaxI64(data: Ref<i64[]>): i64 | null {
  const n = data.length as i64;
  if (n === 0) return null;
  let best = data[0];
  let vec = i64x2.splat(best);
  let i: i64 = 1;
  while (i + 2 <= n) {
    const chunk = i64x2.load(data, i as usize);
    vec = chunk.gt(vec).select(chunk, vec);
    i += 2;
  }
  best = vec.max();
  while (i < n) {
    const v = data[i as usize];
    if (v > best) best = v;
    i += 1;
  }
  return best;
}

function simdCmpMaskF64(data: Ref<f64[]>, op: CmpOp, value: f64): u8[] {
  const n = data.length as i64;
  let mask: u8[] = [];
  const rhs = f64x4.splat(value);
  let i: i64 = 0;
  const limit = n - (n & 3);
  while (i < limit) {
    const v = f64x4.load(data, i as usize);
    let m = v.eq(rhs);
    if (op === "ne") m = !v.eq(rhs);
    else if (op === "lt") m = v.lt(rhs);
    else if (op === "le") m = v.le(rhs);
    else if (op === "gt") m = v.gt(rhs);
    else if (op === "ge") m = v.ge(rhs);
    mask.push(m[0] ? (1 as u8) : (0 as u8));
    mask.push(m[1] ? (1 as u8) : (0 as u8));
    mask.push(m[2] ? (1 as u8) : (0 as u8));
    mask.push(m[3] ? (1 as u8) : (0 as u8));
    i += 4;
  }
  while (i < n) {
    const v = data[i as usize];
    const ok =
      op === "eq"
        ? v === value
        : op === "ne"
          ? v !== value
          : op === "lt"
            ? v < value
            : op === "le"
              ? v <= value
              : op === "gt"
                ? v > value
                : v >= value;
    mask.push(ok ? (1 as u8) : (0 as u8));
    i += 1;
  }
  return mask;
}

function simdCmpMaskI64(data: Ref<i64[]>, op: CmpOp, value: i64): u8[] {
  const n = data.length as i64;
  let mask: u8[] = [];
  const rhs = i64x2.splat(value);
  let i: i64 = 0;
  const limit = n - (n & 1);
  while (i < limit) {
    const v = i64x2.load(data, i as usize);
    let m = v.eq(rhs);
    if (op === "ne") m = !v.eq(rhs);
    else if (op === "lt") m = v.lt(rhs);
    else if (op === "le") m = v.le(rhs);
    else if (op === "gt") m = v.gt(rhs);
    else if (op === "ge") m = v.ge(rhs);
    mask.push(m[0] ? (1 as u8) : (0 as u8));
    mask.push(m[1] ? (1 as u8) : (0 as u8));
    i += 2;
  }
  while (i < n) {
    const v = data[i as usize];
    const ok =
      op === "eq"
        ? v === value
        : op === "ne"
          ? v !== value
          : op === "lt"
            ? v < value
            : op === "le"
              ? v <= value
              : op === "gt"
                ? v > value
                : v >= value;
    mask.push(ok ? (1 as u8) : (0 as u8));
    i += 1;
  }
  return mask;
}

function compactSelection(mask: Ref<u8[]>): i64[] {
  let out: i64[] = [];
  const n = mask.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    if (mask[i as usize] !== (0 as u8)) out.push(i);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Column: typed columnar storage with optional validity bitmap
// ---------------------------------------------------------------------------

export class Column {
  readonly name: string;
  readonly kind: ColumnType;
  i64Data: i64[];
  f64Data: f64[];
  strData: string[];
  boolData: boolean[];
  validity: u64[] | null;
  nullCount: i64;

  constructor(
    name: string,
    kind: ColumnType,
    i64Data: i64[],
    f64Data: f64[],
    strData: string[],
    boolData: boolean[],
    validity: u64[] | null,
    nullCount: i64,
  ) {
    this.name = name;
    this.kind = kind;
    this.i64Data = i64Data;
    this.f64Data = f64Data;
    this.strData = strData;
    this.boolData = boolData;
    this.validity = validity;
    this.nullCount = nullCount;
  }

  static i64(
    name: string,
    values: i64[],
    validity: u64[] | null = null,
  ): Column throws FrameError {
    const len = values.length as i64;
    let nc: i64 = 0;
    let val = validity;
    if (val !== null) {
      const need = validityWordCount(len);
      if ((val.length as i64) < need) {
        throw new FrameError(
          `validity bitmap for '${name}' has ${val.length} words, needs at least ${need}`,
        );
      }
      nc = bitmapCountNulls(val, len);
      if (nc === 0) val = null;
    }
    return new Column(name, "i64", values, [], [], [], val, nc);
  }

  static f64(
    name: string,
    values: f64[],
    validity: u64[] | null = null,
  ): Column throws FrameError {
    const len = values.length as i64;
    let nc: i64 = 0;
    let val = validity;
    if (val !== null) {
      const need = validityWordCount(len);
      if ((val.length as i64) < need) {
        throw new FrameError(
          `validity bitmap for '${name}' has ${val.length} words, needs at least ${need}`,
        );
      }
      nc = bitmapCountNulls(val, len);
      if (nc === 0) val = null;
    }
    return new Column(name, "f64", [], values, [], [], val, nc);
  }

  static string(
    name: string,
    values: string[],
    validity: u64[] | null = null,
  ): Column throws FrameError {
    const len = values.length as i64;
    let nc: i64 = 0;
    let val = validity;
    if (val !== null) {
      const need = validityWordCount(len);
      if ((val.length as i64) < need) {
        throw new FrameError(
          `validity bitmap for '${name}' has ${val.length} words, needs at least ${need}`,
        );
      }
      nc = bitmapCountNulls(val, len);
      if (nc === 0) val = null;
    }
    return new Column(name, "string", [], [], values, [], val, nc);
  }

  static boolean(
    name: string,
    values: boolean[],
    validity: u64[] | null = null,
  ): Column throws FrameError {
    const len = values.length as i64;
    let nc: i64 = 0;
    let val = validity;
    if (val !== null) {
      const need = validityWordCount(len);
      if ((val.length as i64) < need) {
        throw new FrameError(
          `validity bitmap for '${name}' has ${val.length} words, needs at least ${need}`,
        );
      }
      nc = bitmapCountNulls(val, len);
      if (nc === 0) val = null;
    }
    return new Column(name, "boolean", [], [], [], values, val, nc);
  }

  static i64Nullable(name: string, values: Ref<(i64 | null)[]>): Column {
    const n = values.length as i64;
    let data: i64[] = [];
    let bits = makeAllValidBitmap(n);
    let nulls: i64 = 0;
    for (let i: i64 = 0; i < n; i++) {
      const v = values[i as usize];
      if (v === null) {
        data.push(0);
        bitmapSet(bits, i, false);
        nulls += 1;
      } else {
        data.push(v);
      }
    }
    return new Column(
      name,
      "i64",
      data,
      [],
      [],
      [],
      nulls > 0 ? bits : null,
      nulls,
    );
  }

  static f64Nullable(name: string, values: Ref<(f64 | null)[]>): Column {
    const n = values.length as i64;
    let data: f64[] = [];
    let bits = makeAllValidBitmap(n);
    let nulls: i64 = 0;
    for (let i: i64 = 0; i < n; i++) {
      const v = values[i as usize];
      if (v === null) {
        data.push(0.0);
        bitmapSet(bits, i, false);
        nulls += 1;
      } else {
        data.push(v);
      }
    }
    return new Column(
      name,
      "f64",
      [],
      data,
      [],
      [],
      nulls > 0 ? bits : null,
      nulls,
    );
  }

  static stringNullable(name: string, values: Ref<(string | null)[]>): Column {
    const n = values.length as i64;
    let data: string[] = [];
    let bits = makeAllValidBitmap(n);
    let nulls: i64 = 0;
    for (let i: i64 = 0; i < n; i++) {
      const v = values[i as usize];
      if (v === null) {
        data.push("");
        bitmapSet(bits, i, false);
        nulls += 1;
      } else {
        data.push(v.clone());
      }
    }
    return new Column(
      name,
      "string",
      [],
      [],
      data,
      [],
      nulls > 0 ? bits : null,
      nulls,
    );
  }

  static booleanNullable(
    name: string,
    values: Ref<(boolean | null)[]>,
  ): Column {
    const n = values.length as i64;
    let data: boolean[] = [];
    let bits = makeAllValidBitmap(n);
    let nulls: i64 = 0;
    for (let i: i64 = 0; i < n; i++) {
      const v = values[i as usize];
      if (v === null) {
        data.push(false);
        bitmapSet(bits, i, false);
        nulls += 1;
      } else {
        data.push(v);
      }
    }
    return new Column(
      name,
      "boolean",
      [],
      [],
      [],
      data,
      nulls > 0 ? bits : null,
      nulls,
    );
  }

  length(this: Ref<this>): i64 {
    if (this.kind === "i64") return this.i64Data.length as i64;
    if (this.kind === "f64") return this.f64Data.length as i64;
    if (this.kind === "string") return this.strData.length as i64;
    return this.boolData.length as i64;
  }

  hasNulls(this: Ref<this>): boolean {
    return this.nullCount > 0 && this.validity !== null;
  }

  isNull(this: Ref<this>, row: i64): boolean {
    if (this.validity === null) return false;
    return !bitmapGet(this.validity, row);
  }

  getI64(this: Ref<this>, row: i64): i64 | null throws FrameError {
    if (this.kind !== "i64") {
      throw new FrameError(
        `column '${this.name}' has type ${this.kind}, not i64`,
      );
    }
    const len = this.i64Data.length as i64;
    if (row < 0 || row >= len) {
      throw new FrameError(`row index ${row} out of bounds for length ${len}`);
    }
    if (this.isNull(row)) return null;
    return this.i64Data[row as usize];
  }

  getF64(this: Ref<this>, row: i64): f64 | null throws FrameError {
    if (this.kind !== "f64") {
      throw new FrameError(
        `column '${this.name}' has type ${this.kind}, not f64`,
      );
    }
    const len = this.f64Data.length as i64;
    if (row < 0 || row >= len) {
      throw new FrameError(`row index ${row} out of bounds for length ${len}`);
    }
    if (this.isNull(row)) return null;
    return this.f64Data[row as usize];
  }

  getString(this: Ref<this>, row: i64): string | null throws FrameError {
    if (this.kind !== "string") {
      throw new FrameError(
        `column '${this.name}' has type ${this.kind}, not string`,
      );
    }
    const len = this.strData.length as i64;
    if (row < 0 || row >= len) {
      throw new FrameError(`row index ${row} out of bounds for length ${len}`);
    }
    if (this.isNull(row)) return null;
    return this.strData[row as usize].clone();
  }

  getBoolean(this: Ref<this>, row: i64): boolean | null throws FrameError {
    if (this.kind !== "boolean") {
      throw new FrameError(
        `column '${this.name}' has type ${this.kind}, not boolean`,
      );
    }
    const len = this.boolData.length as i64;
    if (row < 0 || row >= len) {
      throw new FrameError(`row index ${row} out of bounds for length ${len}`);
    }
    if (this.isNull(row)) return null;
    return this.boolData[row as usize];
  }

  formatValue(this: Ref<this>, row: i64): string {
    if (this.isNull(row)) return "null";
    if (this.kind === "i64") return String(this.i64Data[row as usize]);
    if (this.kind === "f64") return String(this.f64Data[row as usize]);
    if (this.kind === "string") return this.strData[row as usize].clone();
    return this.boolData[row as usize] ? "true" : "false";
  }

  clone(this: Ref<this>): Column {
    return this.withName(this.name.clone());
  }

  withName(this: Ref<this>, newName: string): Column {
    let i64Copy: i64[] = [];
    for (let i: usize = 0; i < this.i64Data.length; i++) {
      i64Copy.push(this.i64Data[i]);
    }
    let f64Copy: f64[] = [];
    for (let i: usize = 0; i < this.f64Data.length; i++) {
      f64Copy.push(this.f64Data[i]);
    }
    let strCopy: string[] = [];
    for (let i: usize = 0; i < this.strData.length; i++) {
      strCopy.push(this.strData[i].clone());
    }
    let boolCopy: boolean[] = [];
    for (let i: usize = 0; i < this.boolData.length; i++) {
      boolCopy.push(this.boolData[i]);
    }
    let valCopy: u64[] | null = null;
    if (this.validity !== null) {
      valCopy = cloneBitmap(this.validity);
    }
    return new Column(
      newName,
      this.kind,
      i64Copy,
      f64Copy,
      strCopy,
      boolCopy,
      valCopy,
      this.nullCount,
    );
  }

  // Gather rows by selection indices. An index of -1 produces a null entry.
  take(this: Ref<this>, indices: Ref<i64[]>): Column {
    const outLen = indices.length as i64;
    let hasNull = false;
    let bits: u64[] = [];
    let nulls: i64 = 0;
    const srcHasNulls = this.validity !== null;

    if (this.kind === "i64") {
      let out: i64[] = [];
      for (let i: i64 = 0; i < outLen; i++) {
        const idx = indices[i as usize];
        if (idx < 0 || (srcHasNulls && this.isNull(idx))) {
          if (!hasNull) {
            bits = makeAllValidBitmap(outLen);
            hasNull = true;
          }
          bitmapSet(bits, i, false);
          nulls += 1;
          out.push(0);
        } else {
          out.push(this.i64Data[idx as usize]);
        }
      }
      return new Column(
        this.name.clone(),
        "i64",
        out,
        [],
        [],
        [],
        hasNull ? bits : null,
        nulls,
      );
    }
    if (this.kind === "f64") {
      let out: f64[] = [];
      for (let i: i64 = 0; i < outLen; i++) {
        const idx = indices[i as usize];
        if (idx < 0 || (srcHasNulls && this.isNull(idx))) {
          if (!hasNull) {
            bits = makeAllValidBitmap(outLen);
            hasNull = true;
          }
          bitmapSet(bits, i, false);
          nulls += 1;
          out.push(0.0);
        } else {
          out.push(this.f64Data[idx as usize]);
        }
      }
      return new Column(
        this.name.clone(),
        "f64",
        [],
        out,
        [],
        [],
        hasNull ? bits : null,
        nulls,
      );
    }
    if (this.kind === "string") {
      let out: string[] = [];
      for (let i: i64 = 0; i < outLen; i++) {
        const idx = indices[i as usize];
        if (idx < 0 || (srcHasNulls && this.isNull(idx))) {
          if (!hasNull) {
            bits = makeAllValidBitmap(outLen);
            hasNull = true;
          }
          bitmapSet(bits, i, false);
          nulls += 1;
          out.push("");
        } else {
          out.push(this.strData[idx as usize].clone());
        }
      }
      return new Column(
        this.name.clone(),
        "string",
        [],
        [],
        out,
        [],
        hasNull ? bits : null,
        nulls,
      );
    }
    let out: boolean[] = [];
    for (let i: i64 = 0; i < outLen; i++) {
      const idx = indices[i as usize];
      if (idx < 0 || (srcHasNulls && this.isNull(idx))) {
        if (!hasNull) {
          bits = makeAllValidBitmap(outLen);
          hasNull = true;
        }
        bitmapSet(bits, i, false);
        nulls += 1;
        out.push(false);
      } else {
        out.push(this.boolData[idx as usize]);
      }
    }
    return new Column(
      this.name.clone(),
      "boolean",
      [],
      [],
      [],
      out,
      hasNull ? bits : null,
      nulls,
    );
  }

  slice(this: Ref<this>, start: i64, end: i64): Column {
    const len = this.length();
    const s = start < 0 ? 0 : start > len ? len : start;
    const e = end < s ? s : end > len ? len : end;
    let idxs: i64[] = [];
    for (let i: i64 = s; i < e; i++) {
      idxs.push(i);
    }
    return this.take(idxs);
  }

  count(this: Ref<this>): i64 {
    return this.length() - this.nullCount;
  }

  sum(this: Ref<this>): f64 throws FrameError {
    if (this.kind === "f64") {
      if (!this.hasNulls()) return simdSumF64(this.f64Data);
      let total: f64 = 0.0;
      const n = this.f64Data.length as i64;
      for (let i: i64 = 0; i < n; i++) {
        if (!this.isNull(i)) total += this.f64Data[i as usize];
      }
      return total;
    }
    if (this.kind === "i64") {
      return this.sumI64() as f64;
    }
    throw new FrameError(
      `sum() requires a numeric column, got ${this.kind} for '${this.name}'`,
    );
  }

  sumI64(this: Ref<this>): i64 throws FrameError {
    if (this.kind !== "i64") {
      throw new FrameError(
        `sumI64() requires an i64 column, got ${this.kind} for '${this.name}'`,
      );
    }
    if (!this.hasNulls()) return simdSumI64(this.i64Data);
    let total: i64 = 0;
    const n = this.i64Data.length as i64;
    for (let i: i64 = 0; i < n; i++) {
      if (!this.isNull(i)) total += this.i64Data[i as usize];
    }
    return total;
  }

  mean(this: Ref<this>): f64 | null throws FrameError {
    if (this.kind !== "f64" && this.kind !== "i64") {
      throw new FrameError(
        `mean() requires a numeric column, got ${this.kind} for '${this.name}'`,
      );
    }
    const c = this.count();
    if (c === 0) return null;
    return this.sum() / (c as f64);
  }

  min(this: Ref<this>): f64 | null throws FrameError {
    if (this.kind === "f64") {
      if (!this.hasNulls()) return simdMinF64(this.f64Data);
      let found = false;
      let best: f64 = 0.0;
      const n = this.f64Data.length as i64;
      for (let i: i64 = 0; i < n; i++) {
        if (this.isNull(i)) continue;
        const v = this.f64Data[i as usize];
        if (Number.isNaN(v)) continue;
        if (!found || v < best) {
          best = v;
          found = true;
        }
      }
      return found ? best : null;
    }
    if (this.kind === "i64") {
      if (!this.hasNulls()) {
        const m = simdMinI64(this.i64Data);
        return m === null ? null : (m as f64);
      }
      let found = false;
      let best: i64 = 0;
      const n = this.i64Data.length as i64;
      for (let i: i64 = 0; i < n; i++) {
        if (this.isNull(i)) continue;
        const v = this.i64Data[i as usize];
        if (!found || v < best) {
          best = v;
          found = true;
        }
      }
      return found ? (best as f64) : null;
    }
    throw new FrameError(
      `min() requires a numeric column, got ${this.kind} for '${this.name}'`,
    );
  }

  max(this: Ref<this>): f64 | null throws FrameError {
    if (this.kind === "f64") {
      if (!this.hasNulls()) return simdMaxF64(this.f64Data);
      let found = false;
      let best: f64 = 0.0;
      const n = this.f64Data.length as i64;
      for (let i: i64 = 0; i < n; i++) {
        if (this.isNull(i)) continue;
        const v = this.f64Data[i as usize];
        if (Number.isNaN(v)) continue;
        if (!found || v > best) {
          best = v;
          found = true;
        }
      }
      return found ? best : null;
    }
    if (this.kind === "i64") {
      if (!this.hasNulls()) {
        const m = simdMaxI64(this.i64Data);
        return m === null ? null : (m as f64);
      }
      let found = false;
      let best: i64 = 0;
      const n = this.i64Data.length as i64;
      for (let i: i64 = 0; i < n; i++) {
        if (this.isNull(i)) continue;
        const v = this.i64Data[i as usize];
        if (!found || v > best) {
          best = v;
          found = true;
        }
      }
      return found ? (best as f64) : null;
    }
    throw new FrameError(
      `max() requires a numeric column, got ${this.kind} for '${this.name}'`,
    );
  }

  // Dictionary-encode a string column to compact integer codes (0..k-1, -1 for null).
  encodeDict(this: Ref<this>): DictEncoding throws FrameError {
    if (this.kind !== "string") {
      throw new FrameError(
        `encodeDict() requires a string column, got ${this.kind} for '${this.name}'`,
      );
    }
    const n = this.strData.length as i64;
    let map = new Map<string, i32>();
    let values: string[] = [];
    let codes: i32[] = [];
    for (let i: i64 = 0; i < n; i++) {
      if (this.isNull(i)) {
        codes.push(-1 as i32);
        continue;
      }
      const s = this.strData[i as usize];
      const existing = map.get(s);
      if (existing !== undefined) {
        codes.push(existing);
      } else {
        const code = values.length as i32;
        values.push(s.clone());
        map.set(s.clone(), code);
        codes.push(code);
      }
    }
    return { codes, values };
  }

  // Comparison mask (1 = match, 0 = no match or null), using SIMD for dense f64/i64 columns.
  cmpMaskNum(this: Ref<this>, op: CmpOp, value: f64): u8[] throws FrameError {
    const n = this.length();
    if (this.kind === "f64") {
      let mask = simdCmpMaskF64(this.f64Data, op, value);
      if (this.hasNulls()) {
        for (let i: i64 = 0; i < n; i++) {
          if (this.isNull(i)) mask[i as usize] = 0 as u8;
        }
      }
      return mask;
    }
    if (this.kind === "i64") {
      if (value >= 9223372036854775808.0) {
        // Every i64 is strictly less than 2^63.
        const match = op === "lt" || op === "le" || op === "ne";
        let mask: u8[] = [];
        for (let i: i64 = 0; i < n; i++) {
          mask.push(!this.isNull(i) && match ? (1 as u8) : (0 as u8));
        }
        return mask;
      }
      if (value < -9223372036854775808.0) {
        // Every i64 is strictly greater than any f64 below -2^63.
        const match = op === "gt" || op === "ge" || op === "ne";
        let mask: u8[] = [];
        for (let i: i64 = 0; i < n; i++) {
          mask.push(!this.isNull(i) && match ? (1 as u8) : (0 as u8));
        }
        return mask;
      }
      if (!Number.isNaN(value)) {
        const iv = value as i64;
        if ((iv as f64) === value) {
          let mask = simdCmpMaskI64(this.i64Data, op, iv);
          if (this.hasNulls()) {
            for (let i: i64 = 0; i < n; i++) {
              if (this.isNull(i)) mask[i as usize] = 0 as u8;
            }
          }
          return mask;
        }
      }
      let mask: u8[] = [];
      for (let i: i64 = 0; i < n; i++) {
        if (this.isNull(i)) {
          mask.push(0 as u8);
          continue;
        }
        const v = this.i64Data[i as usize] as f64;
        const ok =
          op === "eq"
            ? v === value
            : op === "ne"
              ? v !== value
              : op === "lt"
                ? v < value
                : op === "le"
                  ? v <= value
                  : op === "gt"
                    ? v > value
                    : v >= value;
        mask.push(ok ? (1 as u8) : (0 as u8));
      }
      return mask;
    }
    throw new FrameError(
      `numeric comparison requires i64 or f64 column, got ${this.kind} for '${this.name}'`,
    );
  }

  cmpMaskStr(this: Ref<this>, op: CmpOp, value: string): u8[] throws FrameError {
    if (this.kind !== "string") {
      throw new FrameError(
        `string comparison requires string column, got ${this.kind} for '${this.name}'`,
      );
    }
    const n = this.strData.length as i64;
    let mask: u8[] = [];
    for (let i: i64 = 0; i < n; i++) {
      if (this.isNull(i)) {
        mask.push(0 as u8);
        continue;
      }
      const v = this.strData[i as usize];
      const ok =
        op === "eq"
          ? v === value
          : op === "ne"
            ? v !== value
            : op === "lt"
              ? v < value
              : op === "le"
                ? v <= value
                : op === "gt"
                  ? v > value
                  : v >= value;
      mask.push(ok ? (1 as u8) : (0 as u8));
    }
    return mask;
  }

  cmpMaskBool(
    this: Ref<this>,
    op: CmpOp,
    value: boolean,
  ): u8[] throws FrameError {
    if (this.kind !== "boolean") {
      throw new FrameError(
        `boolean comparison requires boolean column, got ${this.kind} for '${this.name}'`,
      );
    }
    const n = this.boolData.length as i64;
    let mask: u8[] = [];
    for (let i: i64 = 0; i < n; i++) {
      if (this.isNull(i)) {
        mask.push(0 as u8);
        continue;
      }
      const v = this.boolData[i as usize];
      const vi = v ? 1 : 0;
      const ri = value ? 1 : 0;
      const ok =
        op === "eq"
          ? vi === ri
          : op === "ne"
            ? vi !== ri
            : op === "lt"
              ? vi < ri
              : op === "le"
                ? vi <= ri
                : op === "gt"
                  ? vi > ri
                  : vi >= ri;
      mask.push(ok ? (1 as u8) : (0 as u8));
    }
    return mask;
  }
}

// ---------------------------------------------------------------------------
// Sorting helper (stable merge sort over row indices; nulls always sort last)
// ---------------------------------------------------------------------------

function compareColumnRows(
  col: Ref<Column>,
  a: i64,
  b: i64,
  ascending: boolean,
): i64 {
  const na = col.isNull(a);
  const nb = col.isNull(b);
  if (na && nb) return 0;
  if (na) return 1;
  if (nb) return -1;
  let cmp: i64;
  if (col.kind === "i64") {
    const va = col.i64Data[a as usize];
    const vb = col.i64Data[b as usize];
    cmp = va < vb ? -1 : va > vb ? 1 : 0;
  } else if (col.kind === "f64") {
    const va = col.f64Data[a as usize];
    const vb = col.f64Data[b as usize];
    const nanA = Number.isNaN(va);
    const nanB = Number.isNaN(vb);
    if (nanA && nanB) return 0;
    if (nanA) return 1;
    if (nanB) return -1;
    cmp = va < vb ? -1 : va > vb ? 1 : 0;
  } else if (col.kind === "string") {
    const va = col.strData[a as usize];
    const vb = col.strData[b as usize];
    cmp = va < vb ? -1 : va > vb ? 1 : 0;
  } else {
    const va = col.boolData[a as usize] ? 1 : 0;
    const vb = col.boolData[b as usize] ? 1 : 0;
    cmp = va < vb ? -1 : va > vb ? 1 : 0;
  }
  return ascending ? cmp : -cmp;
}

function stableSortIndices(
  col: Ref<Column>,
  ascending: boolean,
): i64[] {
  const n = col.length();
  let idx: i64[] = [];
  let tmp: i64[] = [];
  for (let i: i64 = 0; i < n; i++) {
    idx.push(i);
    tmp.push(0);
  }
  if (n <= 1) return idx;
  let width: i64 = 1;
  while (width < n) {
    let left: i64 = 0;
    while (left < n) {
      const mid = left + width < n ? left + width : n;
      const right = left + 2 * width < n ? left + 2 * width : n;
      let i = left;
      let j = mid;
      let k = left;
      while (i < mid && j < right) {
        if (compareColumnRows(col, idx[i as usize], idx[j as usize], ascending) <= 0) {
          tmp[k as usize] = idx[i as usize];
          i += 1;
        } else {
          tmp[k as usize] = idx[j as usize];
          j += 1;
        }
        k += 1;
      }
      while (i < mid) {
        tmp[k as usize] = idx[i as usize];
        i += 1;
        k += 1;
      }
      while (j < right) {
        tmp[k as usize] = idx[j as usize];
        j += 1;
        k += 1;
      }
      for (let m: i64 = left; m < right; m++) {
        idx[m as usize] = tmp[m as usize];
      }
      left += 2 * width;
    }
    width *= 2;
  }
  return idx;
}

// ---------------------------------------------------------------------------
// GroupedFrame: relational groupBy + agg
// ---------------------------------------------------------------------------

export class GroupedFrame {
  private source: DataFrame;
  private keyNames: string[];
  private groupFirstRow: i64[];
  private groupRows: i64[][];

  constructor(
    source: DataFrame,
    keyNames: string[],
    groupFirstRow: i64[],
    groupRows: i64[][],
  ) {
    this.source = source;
    this.keyNames = keyNames;
    this.groupFirstRow = groupFirstRow;
    this.groupRows = groupRows;
  }

  groupCount(this: Ref<this>): i64 {
    return this.groupRows.length as i64;
  }

  agg(this: Ref<this>, specs: Ref<AggSpec[]>): DataFrame throws FrameError {
    const ng = this.groupRows.length as i64;
    let outCols: Column[] = [];
    let usedNames = new Map<string, boolean>();

    // Key columns: take representative first row of each group.
    for (let k: usize = 0; k < this.keyNames.length; k++) {
      const kname = this.keyNames[k];
      const keyCol = this.source.column(kname).take(this.groupFirstRow);
      usedNames.set(kname.clone(), true);
      outCols.push(keyCol);
    }

    // Aggregate columns
    for (let s: usize = 0; s < specs.length; s++) {
      const spec: Ref<AggSpec> = specs[s];
      const srcCol = this.source.column(spec.column);
      const outName =
        spec.as !== undefined ? spec.as.clone() : `${spec.column}_${spec.op}`;
      if (usedNames.get(outName) === true) {
        throw new FrameError(`duplicate output column name '${outName}' in agg()`);
      }
      usedNames.set(outName.clone(), true);

      if (spec.op === "count") {
        let counts: i64[] = [];
        for (let g: i64 = 0; g < ng; g++) {
          const rows: Ref<i64[]> = this.groupRows[g as usize];
          if (!srcCol.hasNulls()) {
            counts.push(rows.length as i64);
          } else {
            let c: i64 = 0;
            for (let r: usize = 0; r < rows.length; r++) {
              if (!srcCol.isNull(rows[r])) c += 1;
            }
            counts.push(c);
          }
        }
        outCols.push(Column.i64(outName, counts));
        continue;
      }

      if (srcCol.kind !== "i64" && srcCol.kind !== "f64") {
        throw new FrameError(
          `aggregation '${spec.op}' requires a numeric column, got ${srcCol.kind} for '${srcCol.name}'`,
        );
      }

      if (spec.op === "sum" && srcCol.kind === "i64") {
        let sums: i64[] = [];
        for (let g: i64 = 0; g < ng; g++) {
          const rows: Ref<i64[]> = this.groupRows[g as usize];
          let acc: i64 = 0;
          if (!srcCol.hasNulls() && rows.length >= 8) {
            let gathered: i64[] = [];
            for (let r: usize = 0; r < rows.length; r++) {
              gathered.push(srcCol.i64Data[rows[r] as usize]);
            }
            acc = simdSumI64(gathered);
          } else {
            for (let r: usize = 0; r < rows.length; r++) {
              const rowIdx = rows[r];
              if (!srcCol.isNull(rowIdx)) acc += srcCol.i64Data[rowIdx as usize];
            }
          }
          sums.push(acc);
        }
        outCols.push(Column.i64(outName, sums));
        continue;
      }

      // sum (f64), mean, min, max -> f64 column (nullable if group has no valid values for mean/min/max)
      let vals: f64[] = [];
      let bits = makeAllValidBitmap(ng);
      let nulls: i64 = 0;

      for (let g: i64 = 0; g < ng; g++) {
        const rows: Ref<i64[]> = this.groupRows[g as usize];
        if (spec.op === "sum") {
          let acc: f64 = 0.0;
          if (srcCol.kind === "f64" && !srcCol.hasNulls() && rows.length >= 8) {
            let gathered: f64[] = [];
            for (let r: usize = 0; r < rows.length; r++) {
              gathered.push(srcCol.f64Data[rows[r] as usize]);
            }
            acc = simdSumF64(gathered);
          } else if (srcCol.kind === "f64") {
            for (let r: usize = 0; r < rows.length; r++) {
              const rowIdx = rows[r];
              if (!srcCol.isNull(rowIdx)) acc += srcCol.f64Data[rowIdx as usize];
            }
          } else {
            for (let r: usize = 0; r < rows.length; r++) {
              const rowIdx = rows[r];
              if (!srcCol.isNull(rowIdx))
                acc += srcCol.i64Data[rowIdx as usize] as f64;
            }
          }
          vals.push(acc);
        } else if (spec.op === "mean") {
          let acc: f64 = 0.0;
          let cnt: i64 = 0;
          if (srcCol.kind === "f64" && !srcCol.hasNulls() && rows.length >= 8) {
            let gathered: f64[] = [];
            for (let r: usize = 0; r < rows.length; r++) {
              gathered.push(srcCol.f64Data[rows[r] as usize]);
            }
            acc = simdSumF64(gathered);
            cnt = rows.length as i64;
          } else if (srcCol.kind === "f64") {
            for (let r: usize = 0; r < rows.length; r++) {
              const rowIdx = rows[r];
              if (!srcCol.isNull(rowIdx)) {
                acc += srcCol.f64Data[rowIdx as usize];
                cnt += 1;
              }
            }
          } else {
            for (let r: usize = 0; r < rows.length; r++) {
              const rowIdx = rows[r];
              if (!srcCol.isNull(rowIdx)) {
                acc += srcCol.i64Data[rowIdx as usize] as f64;
                cnt += 1;
              }
            }
          }
          if (cnt === 0) {
            vals.push(0.0);
            bitmapSet(bits, g, false);
            nulls += 1;
          } else {
            vals.push(acc / (cnt as f64));
          }
        } else if (spec.op === "min") {
          let found = false;
          let best: f64 = 0.0;
          if (srcCol.kind === "f64" && !srcCol.hasNulls() && rows.length >= 8) {
            let gathered: f64[] = [];
            for (let r: usize = 0; r < rows.length; r++) {
              gathered.push(srcCol.f64Data[rows[r] as usize]);
            }
            const m = simdMinF64(gathered);
            if (m !== null) {
              best = m;
              found = true;
            }
          } else {
            for (let r: usize = 0; r < rows.length; r++) {
              const rowIdx = rows[r];
              if (srcCol.isNull(rowIdx)) continue;
              const v =
                srcCol.kind === "f64"
                  ? srcCol.f64Data[rowIdx as usize]
                  : (srcCol.i64Data[rowIdx as usize] as f64);
              if (Number.isNaN(v)) continue;
              if (!found || v < best) {
                best = v;
                found = true;
              }
            }
          }
          if (!found) {
            vals.push(0.0);
            bitmapSet(bits, g, false);
            nulls += 1;
          } else {
            vals.push(best);
          }
        } else {
          // max
          let found = false;
          let best: f64 = 0.0;
          if (srcCol.kind === "f64" && !srcCol.hasNulls() && rows.length >= 8) {
            let gathered: f64[] = [];
            for (let r: usize = 0; r < rows.length; r++) {
              gathered.push(srcCol.f64Data[rows[r] as usize]);
            }
            const m = simdMaxF64(gathered);
            if (m !== null) {
              best = m;
              found = true;
            }
          } else {
            for (let r: usize = 0; r < rows.length; r++) {
              const rowIdx = rows[r];
              if (srcCol.isNull(rowIdx)) continue;
              const v =
                srcCol.kind === "f64"
                  ? srcCol.f64Data[rowIdx as usize]
                  : (srcCol.i64Data[rowIdx as usize] as f64);
              if (Number.isNaN(v)) continue;
              if (!found || v > best) {
                best = v;
                found = true;
              }
            }
          }
          if (!found) {
            vals.push(0.0);
            bitmapSet(bits, g, false);
            nulls += 1;
          } else {
            vals.push(best);
          }
        }
      }

      outCols.push(
        new Column(
          outName,
          "f64",
          [],
          vals,
          [],
          [],
          nulls > 0 ? bits : null,
          nulls,
        ),
      );
    }

    return new DataFrame(outCols);
  }
}

// ---------------------------------------------------------------------------
// DataFrame: columnar table
// ---------------------------------------------------------------------------

export class DataFrame {
  private cols: Column[];
  private colIndex: Map<string, i64>;
  private nrows: i64;

  constructor(columns: Column[]) throws FrameError {
    let idx = new Map<string, i64>();
    let n: i64 = 0;
    for (let i: usize = 0; i < columns.length; i++) {
      const name = columns[i].name;
      if (idx.get(name) !== undefined) {
        throw new FrameError(`duplicate column name '${name}'`);
      }
      const len = columns[i].length();
      if (i === 0) {
        n = len;
      } else if (len !== n) {
        throw new FrameError(
          `column '${name}' has ${len} rows, expected ${n}`,
        );
      }
      idx.set(name.clone(), i as i64);
    }
    this.cols = columns;
    this.colIndex = idx;
    this.nrows = n;
  }

  static empty(): DataFrame throws FrameError {
    return new DataFrame([]);
  }

  static fromColumns(columns: Column[]): DataFrame throws FrameError {
    return new DataFrame(columns);
  }

  rowCount(this: Ref<this>): i64 {
    return this.nrows;
  }

  colCount(this: Ref<this>): i64 {
    return this.cols.length as i64;
  }

  columnNames(this: Ref<this>): string[] {
    let out: string[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      out.push(this.cols[i].name.clone());
    }
    return out;
  }

  schema(this: Ref<this>): ColumnSchema[] {
    let out: ColumnSchema[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      out.push({
        name: this.cols[i].name.clone(),
        kind: this.cols[i].kind,
        nullable: this.cols[i].hasNulls(),
      });
    }
    return out;
  }

  hasColumn(this: Ref<this>, name: string): boolean {
    return this.colIndex.get(name) !== undefined;
  }

  column(this: Ref<this>, name: string): Ref<Column> throws FrameError {
    const idx = this.colIndex.get(name);
    if (idx === undefined) {
      throw new FrameError(`unknown column '${name}'`);
    }
    return this.cols[idx as usize];
  }

  columnAt(this: Ref<this>, index: i64): Ref<Column> throws FrameError {
    const n = this.cols.length as i64;
    if (index < 0 || index >= n) {
      throw new FrameError(`column index ${index} out of bounds for ${n} columns`);
    }
    return this.cols[index as usize];
  }

  i64Column(this: Ref<this>, name: string): Ref<i64[]> throws FrameError {
    const col = this.column(name);
    if (col.kind !== "i64") {
      throw new FrameError(`column '${name}' has type ${col.kind}, not i64`);
    }
    return col.i64Data;
  }

  f64Column(this: Ref<this>, name: string): Ref<f64[]> throws FrameError {
    const col = this.column(name);
    if (col.kind !== "f64") {
      throw new FrameError(`column '${name}' has type ${col.kind}, not f64`);
    }
    return col.f64Data;
  }

  stringColumn(this: Ref<this>, name: string): Ref<string[]> throws FrameError {
    const col = this.column(name);
    if (col.kind !== "string") {
      throw new FrameError(`column '${name}' has type ${col.kind}, not string`);
    }
    return col.strData;
  }

  booleanColumn(
    this: Ref<this>,
    name: string,
  ): Ref<boolean[]> throws FrameError {
    const col = this.column(name);
    if (col.kind !== "boolean") {
      throw new FrameError(
        `column '${name}' has type ${col.kind}, not boolean`,
      );
    }
    return col.boolData;
  }

  clone(this: Ref<this>): DataFrame throws FrameError {
    let copied: Column[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      copied.push(this.cols[i].clone());
    }
    return new DataFrame(copied);
  }

  select(this: Ref<this>, names: Ref<string[]>): DataFrame throws FrameError {
    let out: Column[] = [];
    for (let i: usize = 0; i < names.length; i++) {
      out.push(this.column(names[i]).clone());
    }
    return new DataFrame(out);
  }

  drop(this: Ref<this>, names: Ref<string[]>): DataFrame throws FrameError {
    let dropSet = new Map<string, boolean>();
    for (let i: usize = 0; i < names.length; i++) {
      dropSet.set(names[i].clone(), true);
    }
    let out: Column[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      if (dropSet.get(this.cols[i].name) !== true) {
        out.push(this.cols[i].clone());
      }
    }
    return new DataFrame(out);
  }

  withColumn(this: Ref<this>, col: Column): DataFrame throws FrameError {
    if (this.cols.length > 0 && col.length() !== this.nrows) {
      throw new FrameError(
        `column '${col.name}' has ${col.length()} rows, expected ${this.nrows}`,
      );
    }
    let out: Column[] = [];
    let replaced = false;
    for (let i: usize = 0; i < this.cols.length; i++) {
      if (this.cols[i].name === col.name) {
        out.push(col.clone());
        replaced = true;
      } else {
        out.push(this.cols[i].clone());
      }
    }
    if (!replaced) {
      out.push(col);
    }
    return new DataFrame(out);
  }

  rename(
    this: Ref<this>,
    oldName: string,
    newName: string,
  ): DataFrame throws FrameError {
    if (!this.hasColumn(oldName)) {
      throw new FrameError(`unknown column '${oldName}'`);
    }
    let out: Column[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      if (this.cols[i].name === oldName) {
        out.push(this.cols[i].withName(newName.clone()));
      } else {
        out.push(this.cols[i].clone());
      }
    }
    return new DataFrame(out);
  }

  take(this: Ref<this>, indices: Ref<i64[]>): DataFrame throws FrameError {
    let out: Column[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      out.push(this.cols[i].take(indices));
    }
    return new DataFrame(out);
  }

  filterMask(this: Ref<this>, mask: Ref<u8[]>): DataFrame throws FrameError {
    if ((mask.length as i64) !== this.nrows) {
      throw new FrameError(
        `filterMask length ${mask.length} does not match row count ${this.nrows}`,
      );
    }
    const sel = compactSelection(mask);
    return this.take(sel);
  }

  filter(
    this: Ref<this>,
    predicate: (row: i64, df: Ref<DataFrame>) => boolean,
  ): DataFrame throws FrameError {
    let mask: u8[] = [];
    for (let i: i64 = 0; i < this.nrows; i++) {
      mask.push(predicate(i, this) ? (1 as u8) : (0 as u8));
    }
    const sel = compactSelection(mask);
    return this.take(sel);
  }

  filterNum(
    this: Ref<this>,
    colName: string,
    op: CmpOp,
    value: f64,
  ): DataFrame throws FrameError {
    const mask = this.column(colName).cmpMaskNum(op, value);
    return this.filterMask(mask);
  }

  filterStr(
    this: Ref<this>,
    colName: string,
    op: CmpOp,
    value: string,
  ): DataFrame throws FrameError {
    const mask = this.column(colName).cmpMaskStr(op, value);
    return this.filterMask(mask);
  }

  filterBool(
    this: Ref<this>,
    colName: string,
    op: CmpOp,
    value: boolean,
  ): DataFrame throws FrameError {
    const mask = this.column(colName).cmpMaskBool(op, value);
    return this.filterMask(mask);
  }

  head(this: Ref<this>, n: i64 = 5): DataFrame throws FrameError {
    const end = n < 0 ? 0 : n > this.nrows ? this.nrows : n;
    return this.slice(0, end);
  }

  tail(this: Ref<this>, n: i64 = 5): DataFrame throws FrameError {
    const count = n < 0 ? 0 : n > this.nrows ? this.nrows : n;
    return this.slice(this.nrows - count, this.nrows);
  }

  slice(this: Ref<this>, start: i64, end?: i64): DataFrame throws FrameError {
    const e = end ?? this.nrows;
    let out: Column[] = [];
    for (let i: usize = 0; i < this.cols.length; i++) {
      out.push(this.cols[i].slice(start, e));
    }
    return new DataFrame(out);
  }

  sortBy(
    this: Ref<this>,
    colName: string,
    ascending: boolean = true,
  ): DataFrame throws FrameError {
    const col = this.column(colName);
    const order = stableSortIndices(col, ascending);
    return this.take(order);
  }

  // Whole-frame 1-row aggregation using SIMD numeric reductions.
  agg(this: Ref<this>, specs: Ref<AggSpec[]>): DataFrame throws FrameError {
    let outCols: Column[] = [];
    let used = new Map<string, boolean>();
    for (let s: usize = 0; s < specs.length; s++) {
      const spec: Ref<AggSpec> = specs[s];
      const col = this.column(spec.column);
      const outName =
        spec.as !== undefined ? spec.as.clone() : `${spec.column}_${spec.op}`;
      if (used.get(outName) === true) {
        throw new FrameError(`duplicate output column name '${outName}' in agg()`);
      }
      used.set(outName.clone(), true);

      if (spec.op === "count") {
        outCols.push(Column.i64(outName, [col.count()]));
      } else if (spec.op === "sum") {
        if (col.kind === "i64") {
          outCols.push(Column.i64(outName, [col.sumI64()]));
        } else {
          outCols.push(Column.f64(outName, [col.sum()]));
        }
      } else if (spec.op === "mean") {
        const m = col.mean();
        outCols.push(Column.f64Nullable(outName, [m]));
      } else if (spec.op === "min") {
        const m = col.min();
        outCols.push(Column.f64Nullable(outName, [m]));
      } else {
        const m = col.max();
        outCols.push(Column.f64Nullable(outName, [m]));
      }
    }
    return new DataFrame(outCols);
  }

  groupBy(
    this: Ref<this>,
    keys: string | string[],
  ): GroupedFrame throws FrameError {
    let keyNames: string[] = [];
    if (typeof keys === "string") {
      keyNames.push(keys);
    } else {
      for (let i: usize = 0; i < keys.length; i++) {
        keyNames.push(keys[i].clone());
      }
    }
    if (keyNames.length === 0) {
      throw new FrameError("groupBy() requires at least one key column");
    }
    // Validate all keys exist
    for (let i: usize = 0; i < keyNames.length; i++) {
      this.column(keyNames[i]);
    }

    let groupFirstRow: i64[] = [];
    let groupRows: i64[][] = [];

    if (keyNames.length === 1) {
      const col = this.column(keyNames[0]);
      if (col.kind === "string") {
        // Dictionary-encoded fast path: group by dense integer codes.
        const dict = col.encodeDict();
        const k = dict.values.length as i64;
        // Map code -> group index (-1 if not yet seen); slot k is for null.
        let codeToGroup: i64[] = [];
        for (let c: i64 = 0; c <= k; c++) {
          codeToGroup.push(-1);
        }
        for (let i: i64 = 0; i < this.nrows; i++) {
          const code = dict.codes[i as usize];
          const slot = code < 0 ? k : (code as i64);
          let gi = codeToGroup[slot as usize];
          if (gi < 0) {
            gi = groupRows.length as i64;
            codeToGroup[slot as usize] = gi;
            groupFirstRow.push(i);
            groupRows.push([i]);
          } else {
            groupRows[gi as usize].push(i);
          }
        }
      } else if (col.kind === "i64") {
        let map = new Map<i64, i64>();
        let nullGroup: i64 = -1;
        for (let i: i64 = 0; i < this.nrows; i++) {
          if (col.isNull(i)) {
            if (nullGroup < 0) {
              nullGroup = groupRows.length as i64;
              groupFirstRow.push(i);
              groupRows.push([i]);
            } else {
              groupRows[nullGroup as usize].push(i);
            }
          } else {
            const v = col.i64Data[i as usize];
            const existing = map.get(v);
            if (existing === undefined) {
              const gi = groupRows.length as i64;
              map.set(v, gi);
              groupFirstRow.push(i);
              groupRows.push([i]);
            } else {
              groupRows[existing as usize].push(i);
            }
          }
        }
      } else if (col.kind === "boolean") {
        let buckets: i64[] = [-1, -1, -1];
        for (let i: i64 = 0; i < this.nrows; i++) {
          const slot: usize = col.isNull(i)
            ? 2
            : col.boolData[i as usize]
              ? 1
              : 0;
          let gi = buckets[slot];
          if (gi < 0) {
            gi = groupRows.length as i64;
            buckets[slot] = gi;
            groupFirstRow.push(i);
            groupRows.push([i]);
          } else {
            groupRows[gi as usize].push(i);
          }
        }
      } else {
        // f64 single key
        let map = new Map<string, i64>();
        for (let i: i64 = 0; i < this.nrows; i++) {
          const kstr = col.isNull(i)
            ? "\x00NULL"
            : String(col.f64Data[i as usize]);
          const existing = map.get(kstr);
          if (existing === undefined) {
            const gi = groupRows.length as i64;
            map.set(kstr, gi);
            groupFirstRow.push(i);
            groupRows.push([i]);
          } else {
            groupRows[existing as usize].push(i);
          }
        }
      }
    } else {
      // Multi-column composite key
      let map = new Map<string, i64>();
      for (let i: i64 = 0; i < this.nrows; i++) {
        let parts: string[] = [];
        for (let k: usize = 0; k < keyNames.length; k++) {
          const c = this.column(keyNames[k]);
          if (c.isNull(i)) {
            parts.push("\x00N");
          } else {
            const fv = c.formatValue(i);
            parts.push(`${fv.length}:${fv}`);
          }
        }
        const composite = parts.join("\x1f");
        const existing = map.get(composite);
        if (existing === undefined) {
          const gi = groupRows.length as i64;
          map.set(composite, gi);
          groupFirstRow.push(i);
          groupRows.push([i]);
        } else {
          groupRows[existing as usize].push(i);
        }
      }
    }

    return new GroupedFrame(this.clone(), keyNames, groupFirstRow, groupRows);
  }

  join(
    this: Ref<this>,
    other: Ref<DataFrame>,
    onOrOptions: string | JoinOptions,
  ): DataFrame throws FrameError {
    let leftKey: string;
    let rightKey: string;
    let how: JoinType = "inner";
    let suffix = "_right";
    if (typeof onOrOptions === "string") {
      leftKey = onOrOptions;
      rightKey = onOrOptions.clone();
    } else {
      if (onOrOptions.on !== undefined) {
        leftKey = onOrOptions.on.clone();
        rightKey = onOrOptions.on.clone();
      } else {
        if (
          onOrOptions.leftOn === undefined ||
          onOrOptions.rightOn === undefined
        ) {
          throw new FrameError(
            "join() requires either 'on' or both 'leftOn' and 'rightOn'",
          );
        }
        leftKey = onOrOptions.leftOn.clone();
        rightKey = onOrOptions.rightOn.clone();
      }
      if (onOrOptions.how !== undefined) how = onOrOptions.how;
      if (onOrOptions.suffix !== undefined) suffix = onOrOptions.suffix.clone();
    }

    const lcol = this.column(leftKey);
    const rcol = other.column(rightKey);
    if (lcol.kind !== rcol.kind) {
      throw new FrameError(
        `join key type mismatch: '${leftKey}' is ${lcol.kind}, '${rightKey}' is ${rcol.kind}`,
      );
    }

    let leftIdxs: i64[] = [];
    let rightIdxs: i64[] = [];

    // Build hash table on right key column
    if (lcol.kind === "i64") {
      let rmap = new Map<i64, i64[]>();
      const rn = other.rowCount();
      for (let r: i64 = 0; r < rn; r++) {
        if (rcol.isNull(r)) continue;
        const v = rcol.i64Data[r as usize];
        const bucket = rmap.get(v);
        if (bucket === undefined) {
          rmap.set(v, [r]);
        } else {
          let next = bucket;
          next.push(r);
          rmap.set(v, next);
        }
      }
      for (let l: i64 = 0; l < this.nrows; l++) {
        if (lcol.isNull(l)) {
          if (how === "left") {
            leftIdxs.push(l);
            rightIdxs.push(-1);
          }
          continue;
        }
        const v = lcol.i64Data[l as usize];
        const matches = rmap.get(v);
        if (matches !== undefined) {
          for (let m: usize = 0; m < matches.length; m++) {
            leftIdxs.push(l);
            rightIdxs.push(matches[m]);
          }
        } else if (how === "left") {
          leftIdxs.push(l);
          rightIdxs.push(-1);
        }
      }
    } else {
      // string, f64, boolean: hash by formatted string key
      let rmap = new Map<string, i64[]>();
      const rn = other.rowCount();
      for (let r: i64 = 0; r < rn; r++) {
        if (rcol.isNull(r)) continue;
        const k = rcol.formatValue(r);
        const bucket = rmap.get(k);
        if (bucket === undefined) {
          rmap.set(k, [r]);
        } else {
          let next = bucket;
          next.push(r);
          rmap.set(k, next);
        }
      }
      for (let l: i64 = 0; l < this.nrows; l++) {
        if (lcol.isNull(l)) {
          if (how === "left") {
            leftIdxs.push(l);
            rightIdxs.push(-1);
          }
          continue;
        }
        const k = lcol.formatValue(l);
        const matches = rmap.get(k);
        if (matches !== undefined) {
          for (let m: usize = 0; m < matches.length; m++) {
            leftIdxs.push(l);
            rightIdxs.push(matches[m]);
          }
        } else if (how === "left") {
          leftIdxs.push(l);
          rightIdxs.push(-1);
        }
      }
    }

    // Assemble output columns
    let outCols: Column[] = [];
    let seen = new Map<string, boolean>();
    for (let i: usize = 0; i < this.cols.length; i++) {
      const taken = this.cols[i].take(leftIdxs);
      seen.set(taken.name.clone(), true);
      outCols.push(taken);
    }
    const rcount = other.colCount();
    for (let i: i64 = 0; i < rcount; i++) {
      const rc = other.columnAt(i);
      // Omit duplicate join key column when joining on the same name
      if (leftKey === rightKey && rc.name === rightKey) continue;
      let outName = rc.name.clone();
      if (seen.get(outName) === true) {
        outName = `${outName}${suffix}`;
      }
      seen.set(outName.clone(), true);
      outCols.push(rc.take(rightIdxs).withName(outName));
    }

    return new DataFrame(outCols);
  }

  // -------------------------------------------------------------------------
  // Formatted table and notebook-friendly HTML display
  // -------------------------------------------------------------------------

  toTable(this: Ref<this>, options: TableFormatOptions = {}): string {
    const maxRows = options.maxRows ?? 20;
    const maxColWidth = options.maxColWidth ?? 32;
    const showTypes = options.showTypes !== false;
    const style = options.style ?? "ascii";
    const ncols = this.cols.length as i64;
    if (ncols === 0) {
      return "(empty DataFrame: 0 rows x 0 cols)";
    }

    // Determine which rows to show (with "..." ellipsis row if truncated)
    let showIndices: i64[] = [];
    let truncated = false;
    if (this.nrows <= maxRows || maxRows <= 0) {
      for (let r: i64 = 0; r < this.nrows; r++) showIndices.push(r);
    } else {
      truncated = true;
      const top = (maxRows + 1) >> 1;
      const bot = maxRows - top;
      for (let r: i64 = 0; r < top; r++) showIndices.push(r);
      showIndices.push(-1);
      for (let r: i64 = this.nrows - bot; r < this.nrows; r++) {
        showIndices.push(r);
      }
    }

    // Prepare cell strings and column widths
    let widths: i64[] = [];
    let headers: string[] = [];
    let types: string[] = [];
    let grid: string[][] = [];

    for (let c: i64 = 0; c < ncols; c++) {
      const col: Ref<Column> = this.cols[c as usize];
      const h = truncateCell(col.name, maxColWidth);
      const t = col.kind as string;
      let w = h.length as i64;
      if (showTypes && (t.length as i64) > w) w = t.length as i64;
      headers.push(h);
      types.push(t);
      widths.push(w);
    }

    for (let r: usize = 0; r < showIndices.length; r++) {
      const rowIdx = showIndices[r];
      let rowCells: string[] = [];
      for (let c: i64 = 0; c < ncols; c++) {
        const text =
          rowIdx < 0
            ? "..."
            : truncateCell(this.cols[c as usize].formatValue(rowIdx), maxColWidth);
        if ((text.length as i64) > widths[c as usize]) {
          widths[c as usize] = text.length as i64;
        }
        rowCells.push(text);
      }
      grid.push(rowCells);
    }

    let lines: string[] = [];
    if (style === "markdown") {
      lines.push(formatMarkdownRow(headers, widths, this.cols, true));
      let sepCells: string[] = [];
      for (let c: i64 = 0; c < ncols; c++) {
        const w = widths[c as usize];
        const isNum =
          this.cols[c as usize].kind === "i64" ||
          this.cols[c as usize].kind === "f64";
        if (isNum) {
          sepCells.push(repeatChar("-", w > 1 ? w - 1 : 1) + ":");
        } else {
          sepCells.push(repeatChar("-", w > 1 ? w : 1));
        }
      }
      lines.push("| " + sepCells.join(" | ") + " |");
      for (let r: usize = 0; r < grid.length; r++) {
        lines.push(formatMarkdownRow(grid[r], widths, this.cols, false));
      }
    } else {
      const isUni = style === "unicode";
      const hBar = isUni ? "\u2500" : "-";
      const vBar = isUni ? "\u2502" : "|";
      const topBorder = makeBorder(
        widths,
        isUni ? "\u250C" : "+",
        isUni ? "\u252C" : "+",
        isUni ? "\u2510" : "+",
        hBar,
      );
      const midBorder = makeBorder(
        widths,
        isUni ? "\u251C" : "+",
        isUni ? "\u253C" : "+",
        isUni ? "\u2524" : "+",
        hBar,
      );
      const botBorder = makeBorder(
        widths,
        isUni ? "\u2514" : "+",
        isUni ? "\u2534" : "+",
        isUni ? "\u2518" : "+",
        hBar,
      );

      lines.push(topBorder);
      lines.push(formatBoxRow(headers, widths, this.cols, vBar, true));
      if (showTypes) {
        lines.push(formatBoxRow(types, widths, this.cols, vBar, true));
      }
      lines.push(midBorder);
      for (let r: usize = 0; r < grid.length; r++) {
        lines.push(formatBoxRow(grid[r], widths, this.cols, vBar, false));
      }
      lines.push(botBorder);
    }

    const shape = truncated
      ? `(${this.nrows} rows x ${ncols} cols, showing ${maxRows})`
      : `(${this.nrows} rows x ${ncols} cols)`;
    lines.push(shape);
    return lines.join("\n");
  }

  toHtml(this: Ref<this>, options: TableFormatOptions = {}): string {
    const maxRows = options.maxRows ?? 20;
    const maxColWidth = options.maxColWidth ?? 64;
    const showTypes = options.showTypes !== false;
    const ncols = this.cols.length as i64;
    let out: string[] = [];
    out.push('<table class="fish-dataframe">');
    out.push("<thead><tr>");
    for (let c: i64 = 0; c < ncols; c++) {
      const col: Ref<Column> = this.cols[c as usize];
      const label = escapeHtml(truncateCell(col.name, maxColWidth));
      if (showTypes) {
        out.push(`<th>${label}<br><small>${col.kind}</small></th>`);
      } else {
        out.push(`<th>${label}</th>`);
      }
    }
    out.push("</tr></thead>");
    out.push("<tbody>");
    const limit =
      this.nrows <= maxRows || maxRows <= 0 ? this.nrows : maxRows;
    for (let r: i64 = 0; r < limit; r++) {
      out.push("<tr>");
      for (let c: i64 = 0; c < ncols; c++) {
        const val = escapeHtml(
          truncateCell(this.cols[c as usize].formatValue(r), maxColWidth),
        );
        out.push(`<td>${val}</td>`);
      }
      out.push("</tr>");
    }
    if (limit < this.nrows) {
      out.push(`<tr><td colspan="${ncols}">... (${this.nrows} rows x ${ncols} cols)</td></tr>`);
    }
    out.push("</tbody></table>");
    return out.join("");
  }

  // -------------------------------------------------------------------------
  // CSV serialization and deserialization
  // -------------------------------------------------------------------------

  static fromCsv(
    text: string,
    options: FrameCsvOptions = {},
  ): DataFrame throws FrameError {
    const csvOpts: CsvOptions = {
      separator: options.separator,
      bom: options.bom,
    };
    let records: string[][];
    try {
      records = parseRecords(text, csvOpts);
    } catch (e) {
      throw new FrameError(`CSV parse error: ${e.message}`);
    }
    if (records.length === 0) return DataFrame.empty();

    const hasHeader = options.hasHeader !== false;
    let headers: string[] = [];
    let dataStart: usize = 0;
    if (hasHeader) {
      const hrow: Ref<string[]> = records[0];
      for (let i: usize = 0; i < hrow.length; i++) {
        headers.push(hrow[i].clone());
      }
      dataStart = 1;
    } else {
      const width = records[0].length as i64;
      for (let i: i64 = 0; i < width; i++) {
        headers.push(`col_${i}`);
      }
    }

    const ncols = headers.length as i64;
    const nrows = (records.length as i64) - (dataStart as i64);
    let nullSet = new Map<string, boolean>();
    if (options.nullValues !== undefined) {
      for (let i: usize = 0; i < options.nullValues.length; i++) {
        nullSet.set(options.nullValues[i].clone(), true);
      }
    } else {
      nullSet.set("", true);
      nullSet.set("null", true);
      nullSet.set("NULL", true);
      nullSet.set("NA", true);
    }

    // Collect raw strings per column
    let rawCols: string[][] = [];
    let nullFlags: boolean[][] = [];
    for (let c: i64 = 0; c < ncols; c++) {
      rawCols.push([]);
      nullFlags.push([]);
    }

    for (let r: i64 = 0; r < nrows; r++) {
      const rec: Ref<string[]> = records[(r + (dataStart as i64)) as usize];
      if ((rec.length as i64) !== ncols) {
        throw new FrameError(
          `CSV row ${r + 1} has ${rec.length} fields, expected ${ncols}`,
        );
      }
      for (let c: i64 = 0; c < ncols; c++) {
        const cell = rec[c as usize];
        const isNull = nullSet.get(cell) === true;
        rawCols[c as usize].push(cell.clone());
        nullFlags[c as usize].push(isNull);
      }
    }

    let cols: Column[] = [];
    for (let c: i64 = 0; c < ncols; c++) {
      const name = headers[c as usize].clone();
      const forced =
        options.schema !== undefined ? options.schema[name] : undefined;
      const kind: ColumnType =
        forced !== undefined
          ? forced
          : inferColumnTypeFromStrings(rawCols[c as usize], nullFlags[c as usize]);
      cols.push(
        buildColumnFromStrings(
          name,
          kind,
          rawCols[c as usize],
          nullFlags[c as usize],
        ),
      );
    }

    return new DataFrame(cols);
  }

  toCsv(this: Ref<this>, options: CsvOptions = {}): string {
    if (this.cols.length === 0) return "";
    let records: string[][] = [];
    records.push(this.columnNames());
    for (let r: i64 = 0; r < this.nrows; r++) {
      let row: string[] = [];
      for (let c: usize = 0; c < this.cols.length; c++) {
        if (this.cols[c].isNull(r)) {
          row.push("");
        } else {
          row.push(this.cols[c].formatValue(r));
        }
      }
      records.push(row);
    }
    return formatRecords(records, options);
  }

  static readCsv(
    path: string,
    options: FrameCsvOptions = {},
  ): DataFrame throws FrameError {
    let content: string;
    try {
      content = readFileSync(path, "utf8");
    } catch (e) {
      throw new FrameError(`failed to read CSV '${path}': ${e.message}`);
    }
    return DataFrame.fromCsv(content, options);
  }

  writeCsv(
    this: Ref<this>,
    path: string,
    options: CsvOptions = {},
  ): void throws FrameError {
    try {
      writeFileSync(path, this.toCsv(options));
    } catch (e) {
      throw new FrameError(`failed to write CSV '${path}': ${e.message}`);
    }
  }

  // -------------------------------------------------------------------------
  // JSON Lines (JSONL / NDJSON) serialization and deserialization
  // -------------------------------------------------------------------------

  static fromJsonl(
    text: string,
    options: FrameJsonlOptions = {},
  ): DataFrame throws FrameError {
    const rawLines = text.split("\n");
    let rows: Map<string, Json>[] = [];
    let colOrder: string[] = [];
    let seenCols = new Map<string, boolean>();

    if (options.schema !== undefined) {
      for (const k of Object.keys(options.schema)) {
        colOrder.push(k.clone());
        seenCols.set(k.clone(), true);
      }
    }

    for (let i: usize = 0; i < rawLines.length; i++) {
      const line = rawLines[i].trim();
      if (line === "") continue;
      let parsed: Json;
      try {
        parsed = JSON.parse(line);
      } catch (e) {
        throw new FrameError(`JSONL line ${i + 1}: ${e.message}`);
      }
      if (!(parsed instanceof Map)) {
        throw new FrameError(
          `JSONL line ${i + 1}: expected a JSON object`,
        );
      }
      for (const k of parsed.keys()) {
        if (seenCols.get(k) !== true) {
          seenCols.set(k.clone(), true);
          colOrder.push(k.clone());
        }
      }
      rows.push(parsed);
    }

    if (colOrder.length === 0) return DataFrame.empty();

    const nrows = rows.length as i64;
    let cols: Column[] = [];
    for (let c: usize = 0; c < colOrder.length; c++) {
      const name = colOrder[c].clone();
      const forced =
        options.schema !== undefined ? options.schema[name] : undefined;
      let kind: ColumnType = forced ?? "string";
      if (forced === undefined) {
        kind = inferColumnTypeFromJson(rows, name);
      }
      cols.push(buildColumnFromJson(name, kind, rows, nrows));
    }

    return new DataFrame(cols);
  }

  toJsonl(this: Ref<this>): string {
    if (this.nrows === 0 || this.cols.length === 0) return "";
    let lines: string[] = [];
    for (let r: i64 = 0; r < this.nrows; r++) {
      let parts: string[] = [];
      for (let c: usize = 0; c < this.cols.length; c++) {
        const col: Ref<Column> = this.cols[c];
        const key = JSON.stringify(col.name);
        if (col.isNull(r)) {
          parts.push(`${key}:null`);
        } else if (col.kind === "i64") {
          parts.push(`${key}:${col.i64Data[r as usize]}`);
        } else if (col.kind === "f64") {
          const v = col.f64Data[r as usize];
          if (Number.isNaN(v) || !Number.isFinite(v)) {
            parts.push(`${key}:null`);
          } else {
            parts.push(`${key}:${v}`);
          }
        } else if (col.kind === "boolean") {
          parts.push(`${key}:${col.boolData[r as usize] ? "true" : "false"}`);
        } else {
          parts.push(`${key}:${JSON.stringify(col.strData[r as usize])}`);
        }
      }
      lines.push("{" + parts.join(",") + "}");
    }
    return lines.join("\n") + "\n";
  }

  static readJsonl(
    path: string,
    options: FrameJsonlOptions = {},
  ): DataFrame throws FrameError {
    let content: string;
    try {
      content = readFileSync(path, "utf8");
    } catch (e) {
      throw new FrameError(`failed to read JSONL '${path}': ${e.message}`);
    }
    return DataFrame.fromJsonl(content, options);
  }

  writeJsonl(this: Ref<this>, path: string): void throws FrameError {
    try {
      writeFileSync(path, this.toJsonl());
    } catch (e) {
      throw new FrameError(`failed to write JSONL '${path}': ${e.message}`);
    }
  }

  // -------------------------------------------------------------------------
  // Parquet v1 serialization and deserialization (pure Fish)
  // -------------------------------------------------------------------------

  static fromParquet(bytes: Ref<u8[]>): DataFrame throws FrameError {
    return readParquetBytes(bytes);
  }

  toParquet(
    this: Ref<this>,
    options: ParquetWriteOptions = {},
  ): u8[] throws FrameError {
    return writeParquetBytes(this, options.codec ?? "uncompressed");
  }

  static readParquet(path: string): DataFrame throws FrameError {
    let bytes: u8[];
    try {
      bytes = readFileSync(path);
    } catch (e) {
      throw new FrameError(`failed to read Parquet '${path}': ${e.message}`);
    }
    return readParquetBytes(bytes);
  }

  writeParquet(
    this: Ref<this>,
    path: string,
    options: ParquetWriteOptions = {},
  ): void throws FrameError {
    const bytes = writeParquetBytes(this, options.codec ?? "uncompressed");
    try {
      writeFileSync(path, bytes);
    } catch (e) {
      throw new FrameError(`failed to write Parquet '${path}': ${e.message}`);
    }
  }
}

export type Frame = DataFrame;

// ---------------------------------------------------------------------------
// Table & HTML formatting helpers
// ---------------------------------------------------------------------------

function repeatChar(ch: string, count: i64): string {
  if (count <= 0) return "";
  let out = "";
  for (let i: i64 = 0; i < count; i++) out += ch;
  return out;
}

function truncateCell(text: string, maxWidth: i64): string {
  const clean = text.replaceAll("\r\n", " ").replaceAll("\n", " ").replaceAll("\r", " ");
  if (maxWidth <= 0 || (clean.length as i64) <= maxWidth) return clean;
  if (maxWidth <= 3) return clean.slice(0, maxWidth);
  return clean.slice(0, maxWidth - 3) + "...";
}

function padCell(text: string, width: i64, rightAlign: boolean): string {
  const pad = width - (text.length as i64);
  if (pad <= 0) return text;
  if (rightAlign) return repeatChar(" ", pad) + text;
  return text + repeatChar(" ", pad);
}

function makeBorder(
  widths: Ref<i64[]>,
  left: string,
  mid: string,
  right: string,
  hBar: string,
): string {
  let parts: string[] = [];
  for (let i: usize = 0; i < widths.length; i++) {
    parts.push(repeatChar(hBar, widths[i] + 2));
  }
  return left + parts.join(mid) + right;
}

function formatBoxRow(
  cells: Ref<string[]>,
  widths: Ref<i64[]>,
  cols: Ref<Column[]>,
  vBar: string,
  isHeader: boolean,
): string {
  let parts: string[] = [];
  for (let i: usize = 0; i < cells.length; i++) {
    const isNum =
      !isHeader && (cols[i].kind === "i64" || cols[i].kind === "f64");
    parts.push(" " + padCell(cells[i].clone(), widths[i], isNum) + " ");
  }
  return vBar + parts.join(vBar) + vBar;
}

function formatMarkdownRow(
  cells: Ref<string[]>,
  widths: Ref<i64[]>,
  cols: Ref<Column[]>,
  isHeader: boolean,
): string {
  let parts: string[] = [];
  for (let i: usize = 0; i < cells.length; i++) {
    const isNum =
      !isHeader && (cols[i].kind === "i64" || cols[i].kind === "f64");
    parts.push(
      padCell(cells[i].replaceAll("|", "\\|"), widths[i], isNum),
    );
  }
  return "| " + parts.join(" | ") + " |";
}

function escapeHtml(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

// ---------------------------------------------------------------------------
// Type inference and parsing helpers for CSV and JSONL
// ---------------------------------------------------------------------------

function parseStrictI64(s: string): i64 | null {
  const t = s.trim();
  if (t.length === 0) return null;
  let i: i64 = 0;
  let neg = false;
  if (t.charAt(0) === "-") {
    neg = true;
    i = 1;
  } else if (t.charAt(0) === "+") {
    i = 1;
  }
  const n = t.length as i64;
  if (i >= n) return null;
  // Reject leading zero on multi-digit numbers? No, CSV integers like "007" are valid integers.
  let acc: i64 = 0;
  while (i < n) {
    const code = t.charCodeAt(i as usize);
    if (code < 48 || code > 57) return null;
    const digit = (code - 48) as i64;
    if (!neg) {
      if (acc > 922337203685477580 || (acc === 922337203685477580 && digit > 7)) {
        return null;
      }
      acc = acc * 10 + digit;
    } else {
      if (acc < -922337203685477580 || (acc === -922337203685477580 && digit > 8)) {
        return null;
      }
      acc = acc * 10 - digit;
    }
    i += 1;
  }
  return acc;
}

function parseStrictF64(s: string): f64 | null {
  const t = s.trim();
  if (t.length === 0) return null;
  const v = Number(t);
  if (v === null || Number.isNaN(v)) return null;
  return v;
}

function parseStrictBool(s: string): boolean | null {
  const t = s.trim().toLowerCase();
  if (t === "true") return true;
  if (t === "false") return false;
  return null;
}

function inferColumnTypeFromStrings(
  raw: Ref<string[]>,
  nulls: Ref<boolean[]>,
): ColumnType {
  let allBool = true;
  let allI64 = true;
  let allF64 = true;
  let sawValue = false;

  for (let i: usize = 0; i < raw.length; i++) {
    if (nulls[i]) continue;
    sawValue = true;
    const cell = raw[i];
    if (allBool && parseStrictBool(cell) === null) allBool = false;
    if (allI64 && parseStrictI64(cell) === null) allI64 = false;
    if (allF64 && parseStrictF64(cell) === null) allF64 = false;
    if (!allBool && !allI64 && !allF64) return "string";
  }
  if (!sawValue) return "string";
  if (allBool) return "boolean";
  if (allI64) return "i64";
  if (allF64) return "f64";
  return "string";
}

function buildColumnFromStrings(
  name: string,
  kind: ColumnType,
  raw: Ref<string[]>,
  nulls: Ref<boolean[]>,
): Column throws FrameError {
  const n = raw.length as i64;
  let bits = makeAllValidBitmap(n);
  let nullCount: i64 = 0;

  if (kind === "i64") {
    let data: i64[] = [];
    for (let i: i64 = 0; i < n; i++) {
      if (nulls[i as usize]) {
        data.push(0);
        bitmapSet(bits, i, false);
        nullCount += 1;
      } else {
        const parsed = parseStrictI64(raw[i as usize]);
        if (parsed === null) {
          throw new FrameError(
            `column '${name}' row ${i}: cannot parse '${raw[i as usize]}' as i64`,
          );
        }
        data.push(parsed);
      }
    }
    return new Column(
      name,
      "i64",
      data,
      [],
      [],
      [],
      nullCount > 0 ? bits : null,
      nullCount,
    );
  }

  if (kind === "f64") {
    let data: f64[] = [];
    for (let i: i64 = 0; i < n; i++) {
      if (nulls[i as usize]) {
        data.push(0.0);
        bitmapSet(bits, i, false);
        nullCount += 1;
      } else {
        const parsed = parseStrictF64(raw[i as usize]);
        if (parsed === null) {
          throw new FrameError(
            `column '${name}' row ${i}: cannot parse '${raw[i as usize]}' as f64`,
          );
        }
        data.push(parsed);
      }
    }
    return new Column(
      name,
      "f64",
      [],
      data,
      [],
      [],
      nullCount > 0 ? bits : null,
      nullCount,
    );
  }

  if (kind === "boolean") {
    let data: boolean[] = [];
    for (let i: i64 = 0; i < n; i++) {
      if (nulls[i as usize]) {
        data.push(false);
        bitmapSet(bits, i, false);
        nullCount += 1;
      } else {
        const parsed = parseStrictBool(raw[i as usize]);
        if (parsed === null) {
          throw new FrameError(
            `column '${name}' row ${i}: cannot parse '${raw[i as usize]}' as boolean`,
          );
        }
        data.push(parsed);
      }
    }
    return new Column(
      name,
      "boolean",
      [],
      [],
      [],
      data,
      nullCount > 0 ? bits : null,
      nullCount,
    );
  }

  let data: string[] = [];
  for (let i: i64 = 0; i < n; i++) {
    if (nulls[i as usize]) {
      data.push("");
      bitmapSet(bits, i, false);
      nullCount += 1;
    } else {
      data.push(raw[i as usize].clone());
    }
  }
  return new Column(
    name,
    "string",
    [],
    [],
    data,
    [],
    nullCount > 0 ? bits : null,
    nullCount,
  );
}

function inferColumnTypeFromJson(
  rows: Ref<Map<string, Json>[]>,
  name: string,
): ColumnType {
  let allBool = true;
  let allI64 = true;
  let allF64 = true;
  let sawValue = false;

  for (let i: usize = 0; i < rows.length; i++) {
    const v = rows[i].get(name);
    if (v === undefined || v === null) continue;
    sawValue = true;
    if (typeof v === "boolean") {
      allI64 = false;
      allF64 = false;
    } else if (typeof v === "number") {
      allBool = false;
      if (
        !Number.isFinite(v) ||
        Math.floor(v) !== v ||
        v < -9007199254740991.0 ||
        v > 9007199254740991.0
      ) {
        allI64 = false;
      }
    } else {
      return "string";
    }
  }
  if (!sawValue) return "string";
  if (allBool) return "boolean";
  if (allI64) return "i64";
  if (allF64) return "f64";
  return "string";
}

function buildColumnFromJson(
  name: string,
  kind: ColumnType,
  rows: Ref<Map<string, Json>[]>,
  nrows: i64,
): Column throws FrameError {
  let bits = makeAllValidBitmap(nrows);
  let nullCount: i64 = 0;

  if (kind === "i64") {
    let data: i64[] = [];
    for (let i: i64 = 0; i < nrows; i++) {
      const v = rows[i as usize].get(name);
      if (v === undefined || v === null) {
        data.push(0);
        bitmapSet(bits, i, false);
        nullCount += 1;
      } else if (typeof v === "number") {
        data.push(v as i64);
      } else {
        throw new FrameError(
          `JSONL column '${name}' row ${i}: expected integer`,
        );
      }
    }
    return new Column(
      name,
      "i64",
      data,
      [],
      [],
      [],
      nullCount > 0 ? bits : null,
      nullCount,
    );
  }

  if (kind === "f64") {
    let data: f64[] = [];
    for (let i: i64 = 0; i < nrows; i++) {
      const v = rows[i as usize].get(name);
      if (v === undefined || v === null) {
        data.push(0.0);
        bitmapSet(bits, i, false);
        nullCount += 1;
      } else if (typeof v === "number") {
        data.push(v);
      } else {
        throw new FrameError(
          `JSONL column '${name}' row ${i}: expected number`,
        );
      }
    }
    return new Column(
      name,
      "f64",
      [],
      data,
      [],
      [],
      nullCount > 0 ? bits : null,
      nullCount,
    );
  }

  if (kind === "boolean") {
    let data: boolean[] = [];
    for (let i: i64 = 0; i < nrows; i++) {
      const v = rows[i as usize].get(name);
      if (v === undefined || v === null) {
        data.push(false);
        bitmapSet(bits, i, false);
        nullCount += 1;
      } else if (typeof v === "boolean") {
        data.push(v);
      } else {
        throw new FrameError(
          `JSONL column '${name}' row ${i}: expected boolean`,
        );
      }
    }
    return new Column(
      name,
      "boolean",
      [],
      [],
      [],
      data,
      nullCount > 0 ? bits : null,
      nullCount,
    );
  }

  let data: string[] = [];
  for (let i: i64 = 0; i < nrows; i++) {
    const v = rows[i as usize].get(name);
    if (v === undefined || v === null) {
      data.push("");
      bitmapSet(bits, i, false);
      nullCount += 1;
    } else if (typeof v === "string") {
      data.push(v.clone());
    } else {
      data.push(JSON.stringify(v));
    }
  }
  return new Column(
    name,
    "string",
    [],
    [],
    data,
    [],
    nullCount > 0 ? bits : null,
    nullCount,
  );
}

// ---------------------------------------------------------------------------
// Little-endian binary helpers
// ---------------------------------------------------------------------------

function readU32LE(bytes: Ref<u8[]>, offset: i64): i64 throws FrameError {
  if (offset < 0 || offset + 4 > (bytes.length as i64)) {
    throw new FrameError(`unexpected EOF reading u32 at offset ${offset}`);
  }
  const b0 = bytes[offset as usize] as i64;
  const b1 = bytes[(offset + 1) as usize] as i64;
  const b2 = bytes[(offset + 2) as usize] as i64;
  const b3 = bytes[(offset + 3) as usize] as i64;
  return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

function readI32LE(bytes: Ref<u8[]>, offset: i64): i32 throws FrameError {
  const u = readU32LE(bytes, offset);
  return u as i32;
}

function readI64LE(bytes: Ref<u8[]>, offset: i64): i64 throws FrameError {
  if (offset < 0 || offset + 8 > (bytes.length as i64)) {
    throw new FrameError(`unexpected EOF reading i64 at offset ${offset}`);
  }
  let v: u64 = 0;
  for (let i: i64 = 0; i < 8; i++) {
    v = v | ((bytes[(offset + i) as usize] as u64) << ((i * 8) as u64));
  }
  return v as i64;
}

function readF32LE(bytes: Ref<u8[]>, offset: i64): f64 throws FrameError {
  if (offset < 0 || offset + 4 > (bytes.length as i64)) {
    throw new FrameError(`unexpected EOF reading f32 at offset ${offset}`);
  }
  let buf: u8[] = [
    bytes[offset as usize],
    bytes[(offset + 1) as usize],
    bytes[(offset + 2) as usize],
    bytes[(offset + 3) as usize],
  ];
  const dv = new DataView(buf);
  return dv.getFloat32(0, true);
}

function readF64LE(bytes: Ref<u8[]>, offset: i64): f64 throws FrameError {
  if (offset < 0 || offset + 8 > (bytes.length as i64)) {
    throw new FrameError(`unexpected EOF reading f64 at offset ${offset}`);
  }
  let buf: u8[] = [
    bytes[offset as usize],
    bytes[(offset + 1) as usize],
    bytes[(offset + 2) as usize],
    bytes[(offset + 3) as usize],
    bytes[(offset + 4) as usize],
    bytes[(offset + 5) as usize],
    bytes[(offset + 6) as usize],
    bytes[(offset + 7) as usize],
  ];
  const dv = new DataView(buf);
  return dv.getFloat64(0, true);
}

function writeU32LE(out: Mut<u8[]>, v: i64): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 24) & 0xff) as u8);
}

function writeI64LE(out: Mut<u8[]>, v: i64): void {
  const u = v as u64;
  for (let i: i64 = 0; i < 8; i++) {
    out.push(((u >> ((i * 8) as u64)) & (0xff as u64)) as u8);
  }
}

function writeF64LE(out: Mut<u8[]>, v: f64): void {
  let buf: u8[] = [0, 0, 0, 0, 0, 0, 0, 0];
  let dv = new DataView(buf);
  dv.setFloat64(0, v, true);
  for (let i: usize = 0; i < 8; i++) {
    out.push(dv.buffer[i]);
  }
}

// ---------------------------------------------------------------------------
// Pure-Fish Snappy block codec (Parquet codec 1)
// ---------------------------------------------------------------------------

function snappyCompress(src: Ref<u8[]>): u8[] {
  const n = src.length as i64;
  let out: u8[] = [];
  // Uncompressed length as unsigned varint
  let rem = n as u64;
  while (rem >= (0x80 as u64)) {
    out.push(((rem & (0x7f as u64)) | (0x80 as u64)) as u8);
    rem = rem >> (7 as u64);
  }
  out.push(rem as u8);
  if (n === 0) return out;

  // Hash table for 4-byte matches (4096 entries)
  const TABLE_BITS: i64 = 12;
  const TABLE_SIZE: i64 = 1 << TABLE_BITS;
  let table: i64[] = [];
  for (let t: i64 = 0; t < TABLE_SIZE; t++) table.push(-1);

  let ip: i64 = 0;
  let nextEmit: i64 = 0;

  while (ip + 4 <= n) {
    const h =
      ((((src[ip as usize] as i64) |
        ((src[(ip + 1) as usize] as i64) << 8) |
        ((src[(ip + 2) as usize] as i64) << 16) |
        ((src[(ip + 3) as usize] as i64) << 24)) *
        0x1e35a7bd) >>
        (32 - TABLE_BITS)) &
      (TABLE_SIZE - 1);
    const candidate = table[h as usize];
    table[h as usize] = ip;

    if (
      candidate >= 0 &&
      ip - candidate <= 65535 &&
      src[candidate as usize] === src[ip as usize] &&
      src[(candidate + 1) as usize] === src[(ip + 1) as usize] &&
      src[(candidate + 2) as usize] === src[(ip + 2) as usize] &&
      src[(candidate + 3) as usize] === src[(ip + 3) as usize]
    ) {
      // Emit pending literal
      if (ip > nextEmit) {
        snappyEmitLiteral(out, src, nextEmit, ip - nextEmit);
      }
      // Extend match
      let matchLen: i64 = 4;
      while (
        ip + matchLen < n &&
        matchLen < 64 &&
        src[(candidate + matchLen) as usize] === src[(ip + matchLen) as usize]
      ) {
        matchLen += 1;
      }
      const offset = ip - candidate;
      snappyEmitCopy(out, offset, matchLen);
      ip += matchLen;
      nextEmit = ip;
    } else {
      ip += 1;
    }
  }

  if (nextEmit < n) {
    snappyEmitLiteral(out, src, nextEmit, n - nextEmit);
  }
  return out;
}

function snappyEmitLiteral(
  out: Mut<u8[]>,
  src: Ref<u8[]>,
  start: i64,
  len: i64,
): void {
  const n = len - 1;
  if (n < 60) {
    out.push((n << 2) as u8);
  } else if (n < 256) {
    out.push((60 << 2) as u8);
    out.push(n as u8);
  } else if (n < 65536) {
    out.push((61 << 2) as u8);
    out.push((n & 0xff) as u8);
    out.push(((n >> 8) & 0xff) as u8);
  } else if (n < 16777216) {
    out.push((62 << 2) as u8);
    out.push((n & 0xff) as u8);
    out.push(((n >> 8) & 0xff) as u8);
    out.push(((n >> 16) & 0xff) as u8);
  } else {
    out.push((63 << 2) as u8);
    writeU32LE(out, n);
  }
  for (let i: i64 = 0; i < len; i++) {
    out.push(src[(start + i) as usize]);
  }
}

function snappyEmitCopy(out: Mut<u8[]>, offset: i64, len: i64): void {
  if (len <= 11 && offset < 2048) {
    // 1-byte offset copy (tag type 1)
    const tag = 1 | ((len - 4) << 2) | (((offset >> 8) & 7) << 5);
    out.push(tag as u8);
    out.push((offset & 0xff) as u8);
  } else {
    // 2-byte offset copy (tag type 2)
    const tag = 2 | ((len - 1) << 2);
    out.push(tag as u8);
    out.push((offset & 0xff) as u8);
    out.push(((offset >> 8) & 0xff) as u8);
  }
}

function snappyDecompress(
  src: Ref<u8[]>,
  maxOut: i64,
): u8[] throws FrameError {
  const n = src.length as i64;
  let pos: i64 = 0;
  let expected: i64 = 0;
  let shift: i64 = 0;
  while (true) {
    if (pos >= n) throw new FrameError("snappy: truncated length varint");
    const b = src[pos as usize] as i64;
    pos += 1;
    expected |= (b & 0x7f) << shift;
    if ((b & 0x80) === 0) break;
    shift += 7;
    if (shift > 35) throw new FrameError("snappy: length varint overflow");
  }
  if (expected < 0 || expected > maxOut) {
    throw new FrameError(
      `snappy: uncompressed length ${expected} exceeds limit ${maxOut}`,
    );
  }

  let out: u8[] = [];
  while (pos < n) {
    const tag = src[pos as usize] as i64;
    pos += 1;
    const tagType = tag & 3;
    if (tagType === 0) {
      let litLen = (tag >> 2) + 1;
      if (litLen > 60) {
        const extra = litLen - 60;
        if (pos + extra > n) throw new FrameError("snappy: truncated literal length");
        litLen = 0;
        for (let i: i64 = 0; i < extra; i++) {
          litLen |= (src[(pos + i) as usize] as i64) << (i * 8);
        }
        pos += extra;
        litLen += 1;
      }
      if (pos + litLen > n) throw new FrameError("snappy: truncated literal bytes");
      if ((out.length as i64) + litLen > expected) {
        throw new FrameError("snappy: literal overflows expected length");
      }
      for (let i: i64 = 0; i < litLen; i++) {
        out.push(src[(pos + i) as usize]);
      }
      pos += litLen;
    } else {
      let copyLen: i64;
      let offset: i64;
      if (tagType === 1) {
        if (pos >= n) throw new FrameError("snappy: truncated copy1");
        copyLen = ((tag >> 2) & 7) + 4;
        offset = ((tag & 0xe0) << 3) | (src[pos as usize] as i64);
        pos += 1;
      } else if (tagType === 2) {
        if (pos + 2 > n) throw new FrameError("snappy: truncated copy2");
        copyLen = (tag >> 2) + 1;
        offset =
          (src[pos as usize] as i64) | ((src[(pos + 1) as usize] as i64) << 8);
        pos += 2;
      } else {
        if (pos + 4 > n) throw new FrameError("snappy: truncated copy4");
        copyLen = (tag >> 2) + 1;
        offset = readU32LE(src, pos);
        pos += 4;
      }
      const curLen = out.length as i64;
      if (offset <= 0 || offset > curLen) {
        throw new FrameError(`snappy: invalid copy offset ${offset}`);
      }
      if (curLen + copyLen > expected) {
        throw new FrameError("snappy: copy overflows expected length");
      }
      for (let i: i64 = 0; i < copyLen; i++) {
        const srcIdx = (out.length as i64) - offset;
        out.push(out[srcIdx as usize]);
      }
    }
  }
  if ((out.length as i64) !== expected) {
    throw new FrameError(
      `snappy: decoded ${out.length} bytes, expected ${expected}`,
    );
  }
  return out;
}

// ---------------------------------------------------------------------------
// Pure-Fish LZ4_RAW block codec (Parquet codec 7)
// ---------------------------------------------------------------------------

function lz4RawCompress(src: Ref<u8[]>): u8[] {
  const n = src.length as i64;
  let out: u8[] = [];
  if (n === 0) return out;
  // Emit a single literal-only block (valid LZ4 raw block) or match-compressed block
  const TABLE_BITS: i64 = 12;
  const TABLE_SIZE: i64 = 1 << TABLE_BITS;
  let table: i64[] = [];
  for (let t: i64 = 0; t < TABLE_SIZE; t++) table.push(-1);

  let ip: i64 = 0;
  let anchor: i64 = 0;
  const mflimit = n - 12;

  while (ip < mflimit) {
    const h =
      ((((src[ip as usize] as i64) |
        ((src[(ip + 1) as usize] as i64) << 8) |
        ((src[(ip + 2) as usize] as i64) << 16) |
        ((src[(ip + 3) as usize] as i64) << 24)) *
        0x9e3779b1) >>
        (32 - TABLE_BITS)) &
      (TABLE_SIZE - 1);
    const refPos = table[h as usize];
    table[h as usize] = ip;

    if (
      refPos >= 0 &&
      ip - refPos <= 65535 &&
      src[refPos as usize] === src[ip as usize] &&
      src[(refPos + 1) as usize] === src[(ip + 1) as usize] &&
      src[(refPos + 2) as usize] === src[(ip + 2) as usize] &&
      src[(refPos + 3) as usize] === src[(ip + 3) as usize]
    ) {
      const litLen = ip - anchor;
      let matchLen: i64 = 4;
      const matchLimit = n - 5;
      while (
        ip + matchLen < matchLimit &&
        src[(refPos + matchLen) as usize] === src[(ip + matchLen) as usize]
      ) {
        matchLen += 1;
      }
      const litCode = litLen >= 15 ? 15 : litLen;
      const matchCode = matchLen - 4 >= 15 ? 15 : matchLen - 4;
      out.push(((litCode << 4) | matchCode) as u8);
      if (litLen >= 15) {
        let r = litLen - 15;
        while (r >= 255) {
          out.push(255 as u8);
          r -= 255;
        }
        out.push(r as u8);
      }
      for (let i: i64 = 0; i < litLen; i++) {
        out.push(src[(anchor + i) as usize]);
      }
      const offset = ip - refPos;
      out.push((offset & 0xff) as u8);
      out.push(((offset >> 8) & 0xff) as u8);
      if (matchLen - 4 >= 15) {
        let r = matchLen - 4 - 15;
        while (r >= 255) {
          out.push(255 as u8);
          r -= 255;
        }
        out.push(r as u8);
      }
      ip += matchLen;
      anchor = ip;
    } else {
      ip += 1;
    }
  }

  // Last literals (no match)
  const lastLit = n - anchor;
  const litCode = lastLit >= 15 ? 15 : lastLit;
  out.push((litCode << 4) as u8);
  if (lastLit >= 15) {
    let r = lastLit - 15;
    while (r >= 255) {
      out.push(255 as u8);
      r -= 255;
    }
    out.push(r as u8);
  }
  for (let i: i64 = 0; i < lastLit; i++) {
    out.push(src[(anchor + i) as usize]);
  }
  return out;
}

function lz4RawDecompress(
  src: Ref<u8[]>,
  expectedLen: i64,
): u8[] throws FrameError {
  if (expectedLen < 0 || expectedLen > __PARQUET_MAX_PAGE_BYTES) {
    throw new FrameError(
      `lz4_raw: uncompressed length ${expectedLen} out of bounds`,
    );
  }
  const n = src.length as i64;
  let out: u8[] = [];
  if (expectedLen === 0) return out;
  let pos: i64 = 0;

  while (pos < n) {
    const token = src[pos as usize] as i64;
    pos += 1;
    let litLen = token >> 4;
    if (litLen === 15) {
      while (true) {
        if (pos >= n) throw new FrameError("lz4_raw: truncated literal length");
        const b = src[pos as usize] as i64;
        pos += 1;
        litLen += b;
        if (b !== 255) break;
      }
    }
    if (pos + litLen > n) throw new FrameError("lz4_raw: truncated literals");
    if ((out.length as i64) + litLen > expectedLen) {
      throw new FrameError("lz4_raw: literal overflows expected length");
    }
    for (let i: i64 = 0; i < litLen; i++) {
      out.push(src[(pos + i) as usize]);
    }
    pos += litLen;
    if (pos >= n) break;

    if (pos + 2 > n) throw new FrameError("lz4_raw: truncated match offset");
    const offset =
      (src[pos as usize] as i64) | ((src[(pos + 1) as usize] as i64) << 8);
    pos += 2;
    if (offset <= 0 || offset > (out.length as i64)) {
      throw new FrameError(`lz4_raw: invalid match offset ${offset}`);
    }
    let matchLen = (token & 15) + 4;
    if ((token & 15) === 15) {
      while (true) {
        if (pos >= n) throw new FrameError("lz4_raw: truncated match length");
        const b = src[pos as usize] as i64;
        pos += 1;
        matchLen += b;
        if (b !== 255) break;
      }
    }
    if ((out.length as i64) + matchLen > expectedLen) {
      throw new FrameError("lz4_raw: match overflows expected length");
    }
    for (let i: i64 = 0; i < matchLen; i++) {
      const idx = (out.length as i64) - offset;
      out.push(out[idx as usize]);
    }
  }
  if ((out.length as i64) !== expectedLen) {
    throw new FrameError(
      `lz4_raw: decoded ${out.length} bytes, expected ${expectedLen}`,
    );
  }
  return out;
}

// ---------------------------------------------------------------------------
// Thrift Compact Protocol Reader & Writer (pure Fish)
// ---------------------------------------------------------------------------

// Compact protocol wire types
const __CT_STOP: i64 = 0;
const __CT_BOOL_TRUE: i64 = 1;
const __CT_BOOL_FALSE: i64 = 2;
const __CT_BYTE: i64 = 3;
const __CT_I16: i64 = 4;
const __CT_I32: i64 = 5;
const __CT_I64: i64 = 6;
const __CT_DOUBLE: i64 = 7;
const __CT_BINARY: i64 = 8;
const __CT_LIST: i64 = 9;
const __CT_SET: i64 = 10;
const __CT_MAP: i64 = 11;
const __CT_STRUCT: i64 = 12;

type ThriftFieldHeader = {
  id: i64;
  kind: i64;
};

type ThriftListHeader = {
  elemKind: i64;
  size: i64;
};

class ThriftReader {
  bytes: u8[];
  pos: i64;
  end: i64;
  lastFieldStack: i64[];
  lastField: i64;

  constructor(bytes: u8[], start: i64, end: i64) {
    this.bytes = bytes;
    this.pos = start;
    this.end = end;
    this.lastFieldStack = [];
    this.lastField = 0;
  }

  readByte(this: Mut<this>): i64 throws FrameError {
    if (this.pos >= this.end) {
      throw new FrameError(`thrift: unexpected EOF at offset ${this.pos}`);
    }
    const b = this.bytes[this.pos as usize] as i64;
    this.pos += 1;
    return b;
  }

  readVarintU64(this: Mut<this>): u64 throws FrameError {
    let result: u64 = 0;
    let shift: u64 = 0;
    while (true) {
      const b = this.readByte() as u64;
      result = result | ((b & (0x7f as u64)) << shift);
      if ((b & (0x80 as u64)) === (0 as u64)) return result;
      shift += 7 as u64;
      if (shift > (63 as u64)) {
        throw new FrameError("thrift: varint overflow");
      }
    }
  }

  readZigzagI64(this: Mut<this>): i64 throws FrameError {
    const n = this.readVarintU64();
    const low = (n & (1 as u64)) as i64;
    return ((n >> (1 as u64)) ^ ((-low) as u64)) as i64;
  }

  readZigzagI32(this: Mut<this>): i64 throws FrameError {
    const v = this.readZigzagI64();
    if (v < -2147483648 || v > 2147483647) {
      throw new FrameError(`thrift: i32 value ${v} out of bounds`);
    }
    return v;
  }

  readBinary(this: Mut<this>): u8[] throws FrameError {
    const len = this.readVarintU64() as i64;
    if (len < 0 || len > this.end - this.pos) {
      throw new FrameError(`thrift: binary length ${len} out of bounds`);
    }
    let out: u8[] = [];
    for (let i: i64 = 0; i < len; i++) {
      out.push(this.bytes[(this.pos + i) as usize]);
    }
    this.pos += len;
    return out;
  }

  readString(this: Mut<this>): string throws FrameError {
    const raw = this.readBinary();
    return new TextDecoder().decode(raw);
  }

  beginStruct(this: Mut<this>): void {
    this.lastFieldStack.push(this.lastField);
    this.lastField = 0;
  }

  endStruct(this: Mut<this>): void throws FrameError {
    if (this.lastFieldStack.length === 0) {
      throw new FrameError("thrift: struct stack underflow");
    }
    this.lastField = this.lastFieldStack.pop()!;
  }

  readFieldHeader(this: Mut<this>): ThriftFieldHeader throws FrameError {
    const b = this.readByte();
    if (b === 0) return { id: 0, kind: __CT_STOP };
    const delta = (b >> 4) & 0x0f;
    const kind = b & 0x0f;
    let id: i64;
    if (delta === 0) {
      id = this.readZigzagI32();
    } else {
      id = this.lastField + delta;
    }
    this.lastField = id;
    return { id, kind };
  }

  readListHeader(this: Mut<this>): ThriftListHeader throws FrameError {
    const b = this.readByte();
    let size = (b >> 4) & 0x0f;
    const elemKind = b & 0x0f;
    if (size === 15) {
      size = this.readVarintU64() as i64;
    }
    if (size < 0 || size > 1000000) {
      throw new FrameError(`thrift: list size ${size} out of bounds`);
    }
    return { elemKind, size };
  }

  skip(
    this: Mut<this>,
    kind: i64,
    depth: i64 = 0,
    inContainer: boolean = false,
  ): void throws FrameError {
    if (depth > 32) throw new FrameError("thrift: nesting depth exceeded");
    if (kind === __CT_BOOL_TRUE || kind === __CT_BOOL_FALSE) {
      // In Thrift Compact Protocol, booleans in list/set/map containers occupy 1 byte each.
      if (inContainer) this.readByte();
      return;
    }
    if (kind === __CT_BYTE) {
      this.readByte();
      return;
    }
    if (kind === __CT_I16 || kind === __CT_I32 || kind === __CT_I64) {
      this.readVarintU64();
      return;
    }
    if (kind === __CT_DOUBLE) {
      if (8 > this.end - this.pos) throw new FrameError("thrift: EOF skipping double");
      this.pos += 8;
      return;
    }
    if (kind === __CT_BINARY) {
      const len = this.readVarintU64() as i64;
      if (len < 0 || len > this.end - this.pos) {
        throw new FrameError("thrift: EOF skipping binary");
      }
      this.pos += len;
      return;
    }
    if (kind === __CT_LIST || kind === __CT_SET) {
      const lh = this.readListHeader();
      for (let i: i64 = 0; i < lh.size; i++) {
        this.skip(lh.elemKind, depth + 1, true);
      }
      return;
    }
    if (kind === __CT_MAP) {
      const size = this.readVarintU64() as i64;
      if (size === 0) return;
      if (size < 0 || size > 1000000) {
        throw new FrameError(`thrift: map size ${size} out of bounds`);
      }
      const kv = this.readByte();
      const kKind = (kv >> 4) & 0x0f;
      const vKind = kv & 0x0f;
      for (let i: i64 = 0; i < size; i++) {
        this.skip(kKind, depth + 1, true);
        this.skip(vKind, depth + 1, true);
      }
      return;
    }
    if (kind === __CT_STRUCT) {
      this.beginStruct();
      while (true) {
        const fh = this.readFieldHeader();
        if (fh.kind === __CT_STOP) break;
        this.skip(fh.kind, depth + 1, false);
      }
      this.endStruct();
      return;
    }
    throw new FrameError(`thrift: unknown wire type ${kind}`);
  }
}

class ThriftWriter {
  out: u8[];
  lastFieldStack: i64[];
  lastField: i64;

  constructor() {
    this.out = [];
    this.lastFieldStack = [];
    this.lastField = 0;
  }

  writeVarintU64(this: Mut<this>, val: u64): void {
    let v = val;
    while (v >= (0x80 as u64)) {
      this.out.push(((v & (0x7f as u64)) | (0x80 as u64)) as u8);
      v = v >> (7 as u64);
    }
    this.out.push(v as u8);
  }

  writeZigzagI64(this: Mut<this>, v: i64): void {
    const zz: u64 = ((v << 1) ^ (v >> 63)) as u64;
    this.writeVarintU64(zz);
  }

  writeZigzagI32(this: Mut<this>, v: i64): void {
    const i32v = v as i32;
    const zz: u64 = (((i32v << 1) ^ (i32v >> 31)) as u32) as u64;
    this.writeVarintU64(zz);
  }

  beginStruct(this: Mut<this>): void {
    this.lastFieldStack.push(this.lastField);
    this.lastField = 0;
  }

  endStruct(this: Mut<this>): void {
    this.out.push(0 as u8);
    if (this.lastFieldStack.length > 0) {
      this.lastField = this.lastFieldStack.pop()!;
    }
  }

  writeFieldHeader(this: Mut<this>, id: i64, kind: i64): void {
    const delta = id - this.lastField;
    if (delta > 0 && delta <= 15) {
      this.out.push(((delta << 4) | (kind & 0x0f)) as u8);
    } else {
      this.out.push((kind & 0x0f) as u8);
      this.writeZigzagI32(id);
    }
    this.lastField = id;
  }

  writeI32Field(this: Mut<this>, id: i64, v: i64): void {
    this.writeFieldHeader(id, __CT_I32);
    this.writeZigzagI32(v);
  }

  writeI64Field(this: Mut<this>, id: i64, v: i64): void {
    this.writeFieldHeader(id, __CT_I64);
    this.writeZigzagI64(v);
  }

  writeStringField(this: Mut<this>, id: i64, s: string): void {
    this.writeFieldHeader(id, __CT_BINARY);
    const encoded = new TextEncoder().encode(s);
    this.writeVarintU64(encoded.length as u64);
    for (let i: usize = 0; i < encoded.length; i++) {
      this.out.push(encoded[i]);
    }
  }

  writeListHeader(this: Mut<this>, elemKind: i64, size: i64): void {
    if (size < 15) {
      this.out.push(((size << 4) | (elemKind & 0x0f)) as u8);
    } else {
      this.out.push((0xf0 | (elemKind & 0x0f)) as u8);
      this.writeVarintU64(size as u64);
    }
  }
}

// ---------------------------------------------------------------------------
// Parquet v1 physical types, codecs, encodings, and RLE/bit-packed hybrid
// ---------------------------------------------------------------------------

const __PQ_TYPE_BOOLEAN: i64 = 0;
const __PQ_TYPE_INT32: i64 = 1;
const __PQ_TYPE_INT64: i64 = 2;
const __PQ_TYPE_FLOAT: i64 = 4;
const __PQ_TYPE_DOUBLE: i64 = 5;
const __PQ_TYPE_BYTE_ARRAY: i64 = 6;

const __PQ_REP_REQUIRED: i64 = 0;
const __PQ_REP_OPTIONAL: i64 = 1;

const __PQ_ENC_PLAIN: i64 = 0;
const __PQ_ENC_PLAIN_DICTIONARY: i64 = 2;
const __PQ_ENC_RLE: i64 = 3;
const __PQ_ENC_RLE_DICTIONARY: i64 = 8;

const __PQ_CODEC_UNCOMPRESSED: i64 = 0;
const __PQ_CODEC_SNAPPY: i64 = 1;
const __PQ_CODEC_GZIP: i64 = 2;
const __PQ_CODEC_BROTLI: i64 = 4;
const __PQ_CODEC_ZSTD: i64 = 6;
const __PQ_CODEC_LZ4_RAW: i64 = 7;

const __PQ_PAGE_DATA: i64 = 0;
const __PQ_PAGE_DICTIONARY: i64 = 2;

function codecToId(codec: ParquetCodec): i64 {
  if (codec === "snappy") return __PQ_CODEC_SNAPPY;
  if (codec === "gzip") return __PQ_CODEC_GZIP;
  if (codec === "brotli") return __PQ_CODEC_BROTLI;
  if (codec === "zstd") return __PQ_CODEC_ZSTD;
  if (codec === "lz4_raw") return __PQ_CODEC_LZ4_RAW;
  return __PQ_CODEC_UNCOMPRESSED;
}

function compressParquetPage(
  data: Ref<u8[]>,
  codecId: i64,
): u8[] throws FrameError {
  if (codecId === __PQ_CODEC_UNCOMPRESSED) {
    let copy: u8[] = [];
    for (let i: usize = 0; i < data.length; i++) copy.push(data[i]);
    return copy;
  }
  if (codecId === __PQ_CODEC_SNAPPY) return snappyCompress(data);
  if (codecId === __PQ_CODEC_LZ4_RAW) return lz4RawCompress(data);
  try {
    let copy: u8[] = [];
    for (let i: usize = 0; i < data.length; i++) copy.push(data[i]);
    if (codecId === __PQ_CODEC_GZIP) return gzipSync(copy);
    if (codecId === __PQ_CODEC_BROTLI) return brotliCompressSync(copy);
    if (codecId === __PQ_CODEC_ZSTD) return zstdCompressSync(copy);
  } catch (e) {
    throw new FrameError(`parquet compress error: ${e.message}`);
  }
  throw new FrameError(`parquet: unsupported codec ${codecId}`);
}

function decompressParquetPage(
  data: Ref<u8[]>,
  codecId: i64,
  uncompressedSize: i64,
): u8[] throws FrameError {
  if (uncompressedSize < 0 || uncompressedSize > __PARQUET_MAX_PAGE_BYTES) {
    throw new FrameError(
      `parquet: uncompressed page size ${uncompressedSize} out of bounds`,
    );
  }
  if (codecId === __PQ_CODEC_UNCOMPRESSED) {
    if ((data.length as i64) !== uncompressedSize) {
      throw new FrameError(
        `parquet: uncompressed page length ${data.length} != header ${uncompressedSize}`,
      );
    }
    let copy: u8[] = [];
    for (let i: usize = 0; i < data.length; i++) copy.push(data[i]);
    return copy;
  }
  if (codecId === __PQ_CODEC_SNAPPY) {
    const out = snappyDecompress(data, uncompressedSize);
    if ((out.length as i64) !== uncompressedSize) {
      throw new FrameError(
        `parquet: snappy page length ${out.length} != header ${uncompressedSize}`,
      );
    }
    return out;
  }
  if (codecId === __PQ_CODEC_LZ4_RAW) {
    return lz4RawDecompress(data, uncompressedSize);
  }
  try {
    let copy: u8[] = [];
    for (let i: usize = 0; i < data.length; i++) copy.push(data[i]);
    if (codecId === __PQ_CODEC_GZIP) {
      const out = gunzipSync(copy, { maxOutputLength: uncompressedSize });
      if ((out.length as i64) !== uncompressedSize) {
        throw new FrameError(
          `parquet: gzip page length ${out.length} != header ${uncompressedSize}`,
        );
      }
      return out;
    }
    if (codecId === __PQ_CODEC_BROTLI) {
      const out = brotliDecompressSync(copy, {
        maxOutputLength: uncompressedSize,
      });
      if ((out.length as i64) !== uncompressedSize) {
        throw new FrameError(
          `parquet: brotli page length ${out.length} != header ${uncompressedSize}`,
        );
      }
      return out;
    }
    if (codecId === __PQ_CODEC_ZSTD) {
      const out = zstdDecompressSync(copy, {
        maxOutputLength: uncompressedSize,
      });
      if ((out.length as i64) !== uncompressedSize) {
        throw new FrameError(
          `parquet: zstd page length ${out.length} != header ${uncompressedSize}`,
        );
      }
      return out;
    }
  } catch (e) {
    if (e instanceof FrameError) throw e;
    throw new FrameError(`parquet decompress error: ${e.message}`);
  }
  throw new FrameError(`parquet: unsupported compression codec ${codecId}`);
}

// Decode Parquet RLE / bit-packed hybrid stream (bitWidth in 0..32).
function decodeRleHybrid(
  bytes: Ref<u8[]>,
  start: i64,
  end: i64,
  bitWidth: i64,
  count: i64,
): i64[] throws FrameError {
  if (bitWidth < 0 || bitWidth > 32) {
    throw new FrameError(`parquet: invalid RLE bit width ${bitWidth}`);
  }
  if (count < 0) {
    throw new FrameError(`parquet: negative RLE count ${count}`);
  }
  let out: i64[] = [];
  if (count === 0) return out;
  if (bitWidth === 0) {
    for (let i: i64 = 0; i < count; i++) out.push(0);
    return out;
  }
  let pos = start;
  const byteWidth = (bitWidth + 7) >> 3;
  const mask: u64 = ((1 as u64) << (bitWidth as u64)) - (1 as u64);

  while ((out.length as i64) < count) {
    if (pos >= end) {
      throw new FrameError("parquet: truncated RLE/bit-packed stream");
    }
    // Read unsigned varint header
    let header: u64 = 0;
    let shift: u64 = 0;
    while (true) {
      if (pos >= end) throw new FrameError("parquet: truncated RLE header");
      const b = bytes[pos as usize] as u64;
      pos += 1;
      header = header | ((b & (0x7f as u64)) << shift);
      if ((b & (0x80 as u64)) === (0 as u64)) break;
      shift += 7 as u64;
      if (shift > (35 as u64)) throw new FrameError("parquet: RLE header overflow");
    }
    if ((header & (1 as u64)) === (0 as u64)) {
      // RLE run
      const runLen = (header >> (1 as u64)) as i64;
      if (pos + byteWidth > end) {
        throw new FrameError("parquet: truncated RLE value");
      }
      let val: i64 = 0;
      for (let i: i64 = 0; i < byteWidth; i++) {
        val |= (bytes[(pos + i) as usize] as i64) << (i * 8);
      }
      pos += byteWidth;
      for (let i: i64 = 0; i < runLen && (out.length as i64) < count; i++) {
        out.push(val);
      }
    } else {
      // Bit-packed run of (groups * 8) values
      const groups = (header >> (1 as u64)) as i64;
      const totalValues = groups * 8;
      const bytesNeeded = (totalValues * bitWidth + 7) >> 3;
      if (pos + bytesNeeded > end) {
        throw new FrameError("parquet: truncated bit-packed run");
      }
      let bitPos: i64 = 0;
      for (let i: i64 = 0; i < totalValues && (out.length as i64) < count; i++) {
        let val: u64 = 0;
        let bitsRead: i64 = 0;
        while (bitsRead < bitWidth) {
          const byteIdx = pos + (bitPos >> 3);
          const bitOffset = bitPos & 7;
          const avail = 8 - bitOffset;
          const take = bitWidth - bitsRead < avail ? bitWidth - bitsRead : avail;
          const chunk =
            ((bytes[byteIdx as usize] as u64) >> (bitOffset as u64)) &
            (((1 as u64) << (take as u64)) - (1 as u64));
          val = val | (chunk << (bitsRead as u64));
          bitPos += take;
          bitsRead += take;
        }
        out.push((val & mask) as i64);
      }
      pos += bytesNeeded;
    }
  }
  return out;
}

// Encode 1-bit definition levels (0 or 1) using RLE runs, length-prefixed with 4-byte LE size.
function encodeDefLevelsRle1(col: Ref<Column>): u8[] {
  const n = col.length();
  let rle: u8[] = [];
  let i: i64 = 0;
  while (i < n) {
    const val: i64 = col.isNull(i) ? 0 : 1;
    let run: i64 = 1;
    while (i + run < n && (col.isNull(i + run) ? 0 : 1) === val) {
      run += 1;
    }
    // Header = run << 1 (LSB 0 = RLE)
    let hdr = (run as u64) << (1 as u64);
    while (hdr >= (0x80 as u64)) {
      rle.push(((hdr & (0x7f as u64)) | (0x80 as u64)) as u8);
      hdr = hdr >> (7 as u64);
    }
    rle.push(hdr as u8);
    rle.push(val as u8);
    i += run;
  }
  let out: u8[] = [];
  writeU32LE(out, rle.length as i64);
  for (let k: usize = 0; k < rle.length; k++) out.push(rle[k]);
  return out;
}

// ---------------------------------------------------------------------------
// Parquet metadata types and reader
// ---------------------------------------------------------------------------

type PqSchemaElem = {
  name: string;
  physType: i64;
  repType: i64;
  numChildren: i64;
};

type PqColumnChunkMeta = {
  physType: i64;
  path: string[];
  codec: i64;
  numValues: i64;
  totalUncompressedSize: i64;
  totalCompressedSize: i64;
  dataPageOffset: i64;
  dictPageOffset: i64;
  hasDictPageOffset: boolean;
};

type PqRowGroupMeta = {
  columns: PqColumnChunkMeta[];
  numRows: i64;
};

type PqFileMeta = {
  version: i64;
  schema: PqSchemaElem[];
  numRows: i64;
  rowGroups: PqRowGroupMeta[];
};

type PqPageHeader = {
  pageType: i64;
  uncompressedSize: i64;
  compressedSize: i64;
  numValues: i64;
  encoding: i64;
  defLevelEncoding: i64;
  repLevelEncoding: i64;
};

function parseSchemaElement(r: Mut<ThriftReader>): PqSchemaElem throws FrameError {
  r.beginStruct();
  let name = "";
  let physType: i64 = -1;
  let repType: i64 = __PQ_REP_REQUIRED;
  let numChildren: i64 = 0;
  while (true) {
    const fh = r.readFieldHeader();
    if (fh.kind === __CT_STOP) break;
    if (fh.id === 1 && fh.kind === __CT_I32) physType = r.readZigzagI32();
    else if (fh.id === 3 && fh.kind === __CT_I32) repType = r.readZigzagI32();
    else if (fh.id === 4 && fh.kind === __CT_BINARY) name = r.readString();
    else if (fh.id === 5 && fh.kind === __CT_I32) numChildren = r.readZigzagI32();
    else r.skip(fh.kind);
  }
  r.endStruct();
  return { name, physType, repType, numChildren };
}

function parseColumnMetaData(
  r: Mut<ThriftReader>,
): PqColumnChunkMeta throws FrameError {
  r.beginStruct();
  let physType: i64 = -1;
  let path: string[] = [];
  let codec: i64 = __PQ_CODEC_UNCOMPRESSED;
  let numValues: i64 = 0;
  let totalUncompressedSize: i64 = 0;
  let totalCompressedSize: i64 = 0;
  let dataPageOffset: i64 = 0;
  let dictPageOffset: i64 = 0;
  let hasDictPageOffset = false;

  while (true) {
    const fh = r.readFieldHeader();
    if (fh.kind === __CT_STOP) break;
    if (fh.id === 1 && fh.kind === __CT_I32) physType = r.readZigzagI32();
    else if (fh.id === 3 && fh.kind === __CT_LIST) {
      const lh = r.readListHeader();
      for (let i: i64 = 0; i < lh.size; i++) path.push(r.readString());
    } else if (fh.id === 4 && fh.kind === __CT_I32) codec = r.readZigzagI32();
    else if (fh.id === 5 && fh.kind === __CT_I64) numValues = r.readZigzagI64();
    else if (fh.id === 6 && fh.kind === __CT_I64)
      totalUncompressedSize = r.readZigzagI64();
    else if (fh.id === 7 && fh.kind === __CT_I64)
      totalCompressedSize = r.readZigzagI64();
    else if (fh.id === 9 && fh.kind === __CT_I64)
      dataPageOffset = r.readZigzagI64();
    else if (fh.id === 11 && fh.kind === __CT_I64) {
      dictPageOffset = r.readZigzagI64();
      hasDictPageOffset = true;
    } else r.skip(fh.kind);
  }
  r.endStruct();
  return {
    physType,
    path,
    codec,
    numValues,
    totalUncompressedSize,
    totalCompressedSize,
    dataPageOffset,
    dictPageOffset,
    hasDictPageOffset,
  };
}

function parseColumnChunk(
  r: Mut<ThriftReader>,
): PqColumnChunkMeta throws FrameError {
  r.beginStruct();
  let meta: PqColumnChunkMeta = {
    physType: -1,
    path: [],
    codec: __PQ_CODEC_UNCOMPRESSED,
    numValues: 0,
    totalUncompressedSize: 0,
    totalCompressedSize: 0,
    dataPageOffset: 0,
    dictPageOffset: 0,
    hasDictPageOffset: false,
  };
  let foundMeta = false;
  while (true) {
    const fh = r.readFieldHeader();
    if (fh.kind === __CT_STOP) break;
    if (fh.id === 3 && fh.kind === __CT_STRUCT) {
      meta = parseColumnMetaData(r);
      foundMeta = true;
    } else {
      r.skip(fh.kind);
    }
  }
  r.endStruct();
  if (!foundMeta) throw new FrameError("parquet: ColumnChunk missing meta_data");
  return meta;
}

function parseRowGroup(r: Mut<ThriftReader>): PqRowGroupMeta throws FrameError {
  r.beginStruct();
  let columns: PqColumnChunkMeta[] = [];
  let numRows: i64 = 0;
  while (true) {
    const fh = r.readFieldHeader();
    if (fh.kind === __CT_STOP) break;
    if (fh.id === 1 && fh.kind === __CT_LIST) {
      const lh = r.readListHeader();
      for (let i: i64 = 0; i < lh.size; i++) {
        columns.push(parseColumnChunk(r));
      }
    } else if (fh.id === 3 && fh.kind === __CT_I64) {
      numRows = r.readZigzagI64();
    } else {
      r.skip(fh.kind);
    }
  }
  r.endStruct();
  return { columns, numRows };
}

function parseFileMetaData(r: Mut<ThriftReader>): PqFileMeta throws FrameError {
  r.beginStruct();
  let version: i64 = 0;
  let schema: PqSchemaElem[] = [];
  let numRows: i64 = 0;
  let rowGroups: PqRowGroupMeta[] = [];
  while (true) {
    const fh = r.readFieldHeader();
    if (fh.kind === __CT_STOP) break;
    if (fh.id === 1 && fh.kind === __CT_I32) version = r.readZigzagI32();
    else if (fh.id === 2 && fh.kind === __CT_LIST) {
      const lh = r.readListHeader();
      if (lh.size > __PARQUET_MAX_COLUMNS + 1) {
        throw new FrameError(`parquet: schema column count ${lh.size} exceeds limit`);
      }
      for (let i: i64 = 0; i < lh.size; i++) {
        schema.push(parseSchemaElement(r));
      }
    } else if (fh.id === 3 && fh.kind === __CT_I64) {
      numRows = r.readZigzagI64();
    } else if (fh.id === 4 && fh.kind === __CT_LIST) {
      const lh = r.readListHeader();
      for (let i: i64 = 0; i < lh.size; i++) {
        rowGroups.push(parseRowGroup(r));
      }
    } else {
      r.skip(fh.kind);
    }
  }
  r.endStruct();
  return { version, schema, numRows, rowGroups };
}

function parsePageHeader(r: Mut<ThriftReader>): PqPageHeader throws FrameError {
  r.beginStruct();
  let pageType: i64 = -1;
  let uncompressedSize: i64 = 0;
  let compressedSize: i64 = 0;
  let numValues: i64 = 0;
  let encoding: i64 = __PQ_ENC_PLAIN;
  let defLevelEncoding: i64 = __PQ_ENC_RLE;
  let repLevelEncoding: i64 = __PQ_ENC_RLE;

  while (true) {
    const fh = r.readFieldHeader();
    if (fh.kind === __CT_STOP) break;
    if (fh.id === 1 && fh.kind === __CT_I32) pageType = r.readZigzagI32();
    else if (fh.id === 2 && fh.kind === __CT_I32)
      uncompressedSize = r.readZigzagI32();
    else if (fh.id === 3 && fh.kind === __CT_I32)
      compressedSize = r.readZigzagI32();
    else if (fh.id === 5 && fh.kind === __CT_STRUCT) {
      // DataPageHeader
      r.beginStruct();
      while (true) {
        const df = r.readFieldHeader();
        if (df.kind === __CT_STOP) break;
        if (df.id === 1 && df.kind === __CT_I32) numValues = r.readZigzagI32();
        else if (df.id === 2 && df.kind === __CT_I32)
          encoding = r.readZigzagI32();
        else if (df.id === 3 && df.kind === __CT_I32)
          defLevelEncoding = r.readZigzagI32();
        else if (df.id === 4 && df.kind === __CT_I32)
          repLevelEncoding = r.readZigzagI32();
        else r.skip(df.kind);
      }
      r.endStruct();
    } else if (fh.id === 7 && fh.kind === __CT_STRUCT) {
      // DictionaryPageHeader
      r.beginStruct();
      while (true) {
        const df = r.readFieldHeader();
        if (df.kind === __CT_STOP) break;
        if (df.id === 1 && df.kind === __CT_I32) numValues = r.readZigzagI32();
        else if (df.id === 2 && df.kind === __CT_I32)
          encoding = r.readZigzagI32();
        else r.skip(df.kind);
      }
      r.endStruct();
    } else {
      r.skip(fh.kind);
    }
  }
  r.endStruct();
  return {
    pageType,
    uncompressedSize,
    compressedSize,
    numValues,
    encoding,
    defLevelEncoding,
    repLevelEncoding,
  };
}

function parquetPhysToColumnType(physType: i64): ColumnType throws FrameError {
  if (physType === __PQ_TYPE_INT32 || physType === __PQ_TYPE_INT64) return "i64";
  if (physType === __PQ_TYPE_FLOAT || physType === __PQ_TYPE_DOUBLE) return "f64";
  if (physType === __PQ_TYPE_BOOLEAN) return "boolean";
  if (physType === __PQ_TYPE_BYTE_ARRAY) return "string";
  throw new FrameError(`parquet: unsupported physical type ${physType}`);
}

function readParquetBytes(bytes: Ref<u8[]>): DataFrame throws FrameError {
  const totalLen = bytes.length as i64;
  if (totalLen < 12) {
    throw new FrameError("parquet: file too short (minimum 12 bytes)");
  }
  // Check leading and trailing PAR1 magic
  if (
    bytes[0] !== 80 ||
    bytes[1] !== 65 ||
    bytes[2] !== 82 ||
    bytes[3] !== 49
  ) {
    throw new FrameError("parquet: invalid header magic (expected PAR1)");
  }
  if (
    bytes[(totalLen - 4) as usize] !== 80 ||
    bytes[(totalLen - 3) as usize] !== 65 ||
    bytes[(totalLen - 2) as usize] !== 82 ||
    bytes[(totalLen - 1) as usize] !== 49
  ) {
    throw new FrameError("parquet: invalid footer magic (expected PAR1)");
  }

  const footerLen = readU32LE(bytes, totalLen - 8);
  if (footerLen <= 0 || footerLen > totalLen - 12) {
    throw new FrameError(
      `parquet: invalid footer length ${footerLen} for file size ${totalLen}`,
    );
  }
  const footerStart = totalLen - 8 - footerLen;
  let bytesCopy: u8[] = [];
  for (let i: usize = 0; i < bytes.length; i++) bytesCopy.push(bytes[i]);

  let footerReader = new ThriftReader(
    bytesCopy,
    footerStart,
    totalLen - 8,
  );
  const meta = parseFileMetaData(footerReader);
  if (meta.numRows < 0 || meta.numRows > __PARQUET_MAX_ROWS) {
    throw new FrameError(`parquet: num_rows ${meta.numRows} out of bounds`);
  }
  if (meta.schema.length === 0) {
    throw new FrameError("parquet: empty schema");
  }

  // Extract leaf columns (skip root schema element at index 0)
  let leafSchemas: PqSchemaElem[] = [];
  for (let i: usize = 1; i < meta.schema.length; i++) {
    if (meta.schema[i].physType >= 0) {
      leafSchemas.push({
        name: meta.schema[i].name.clone(),
        physType: meta.schema[i].physType,
        repType: meta.schema[i].repType,
        numChildren: meta.schema[i].numChildren,
      });
    }
  }
  const ncols = leafSchemas.length as i64;
  if (ncols === 0) return DataFrame.empty();

  // Validate row group row totals match FileMetaData.num_rows before allocating
  let totalRgRows: i64 = 0;
  for (let rgIdx: usize = 0; rgIdx < meta.rowGroups.length; rgIdx++) {
    const rgRows = meta.rowGroups[rgIdx].numRows;
    if (rgRows < 0) {
      throw new FrameError(
        `parquet: row group ${rgIdx} has negative num_rows ${rgRows}`,
      );
    }
    if (rgRows > meta.numRows - totalRgRows) {
      throw new FrameError(
        `parquet: row groups exceed file num_rows ${meta.numRows}`,
      );
    }
    totalRgRows += rgRows;
  }
  if (totalRgRows !== meta.numRows) {
    throw new FrameError(
      `parquet: row group total rows ${totalRgRows} != file num_rows ${meta.numRows}`,
    );
  }

  // Initialize output storage per column (validity bitmaps allocated lazily on first null)
  let i64Cols: i64[][] = [];
  let f64Cols: f64[][] = [];
  let strCols: string[][] = [];
  let boolCols: boolean[][] = [];
  let colKinds: ColumnType[] = [];
  let colValidity: u64[][] = [];
  let colNullCounts: i64[] = [];

  for (let c: i64 = 0; c < ncols; c++) {
    colKinds.push(parquetPhysToColumnType(leafSchemas[c as usize].physType));
    i64Cols.push([]);
    f64Cols.push([]);
    strCols.push([]);
    boolCols.push([]);
    colValidity.push([]);
    colNullCounts.push(0);
  }

  let rowOffset: i64 = 0;
  for (let rgIdx: usize = 0; rgIdx < meta.rowGroups.length; rgIdx++) {
    const rg: Ref<PqRowGroupMeta> = meta.rowGroups[rgIdx];
    if ((rg.columns.length as i64) !== ncols) {
      throw new FrameError(
        `parquet: row group ${rgIdx} has ${rg.columns.length} columns, expected ${ncols}`,
      );
    }
    if (rg.numRows < 0 || rg.numRows > meta.numRows - rowOffset) {
      throw new FrameError(
        `parquet: row group ${rgIdx} row range out of bounds`,
      );
    }
    for (let c: i64 = 0; c < ncols; c++) {
      const schemaElem: Ref<PqSchemaElem> = leafSchemas[c as usize];
      const chunk: Ref<PqColumnChunkMeta> = rg.columns[c as usize];
      const isOptional = schemaElem.repType === __PQ_REP_OPTIONAL;
      const phys = schemaElem.physType;

      if (chunk.numValues < 0 || chunk.numValues !== rg.numRows) {
        throw new FrameError(
          `parquet: column '${schemaElem.name}' num_values ${chunk.numValues} != row group num_rows ${rg.numRows}`,
        );
      }

      let pagePos =
        chunk.hasDictPageOffset && chunk.dictPageOffset < chunk.dataPageOffset
          ? chunk.dictPageOffset
          : chunk.dataPageOffset;
      if (pagePos < 4 || pagePos >= footerStart) {
        throw new FrameError(
          `parquet: column '${schemaElem.name}' page offset ${pagePos} out of bounds`,
        );
      }

      // Optional dictionary values for RLE_DICTIONARY / PLAIN_DICTIONARY
      let dictI64: i64[] = [];
      let dictF64: f64[] = [];
      let dictStr: string[] = [];
      let hasDict = false;

      let valuesRead: i64 = 0;
      const targetValues = chunk.numValues;
      footerReader.pos = pagePos;
      footerReader.end = footerStart;
      footerReader.lastFieldStack = [];
      footerReader.lastField = 0;

      while (valuesRead < targetValues) {
        if (footerReader.pos >= footerStart) {
          throw new FrameError(
            `parquet: truncated column '${schemaElem.name}' (read ${valuesRead}/${targetValues})`,
          );
        }
        const ph = parsePageHeader(footerReader);
        if (
          ph.compressedSize < 0 ||
          ph.compressedSize > footerStart - footerReader.pos
        ) {
          throw new FrameError(
            `parquet: page compressed size ${ph.compressedSize} out of bounds`,
          );
        }
        if (ph.numValues < 0) {
          throw new FrameError(
            `parquet: page has negative num_values ${ph.numValues}`,
          );
        }
        let compSlice: u8[] = [];
        for (let i: i64 = 0; i < ph.compressedSize; i++) {
          compSlice.push(footerReader.bytes[(footerReader.pos + i) as usize]);
        }
        footerReader.pos += ph.compressedSize;
        const pageBytes = decompressParquetPage(
          compSlice,
          chunk.codec,
          ph.uncompressedSize,
        );

        if (ph.pageType === __PQ_PAGE_DICTIONARY) {
          if (phys === __PQ_TYPE_BOOLEAN) {
            throw new FrameError(
              `parquet: dictionary page not supported for BOOLEAN column '${schemaElem.name}'`,
            );
          }
          let dpos: i64 = 0;
          const dictPageEnd = pageBytes.length as i64;
          for (let i: i64 = 0; i < ph.numValues; i++) {
            if (phys === __PQ_TYPE_INT32) {
              dictI64.push(readI32LE(pageBytes, dpos) as i64);
              dpos += 4;
            } else if (phys === __PQ_TYPE_INT64) {
              dictI64.push(readI64LE(pageBytes, dpos));
              dpos += 8;
            } else if (phys === __PQ_TYPE_FLOAT) {
              dictF64.push(readF32LE(pageBytes, dpos));
              dpos += 4;
            } else if (phys === __PQ_TYPE_DOUBLE) {
              dictF64.push(readF64LE(pageBytes, dpos));
              dpos += 8;
            } else if (phys === __PQ_TYPE_BYTE_ARRAY) {
              const slen = readU32LE(pageBytes, dpos);
              dpos += 4;
              if (slen < 0 || slen > dictPageEnd - dpos) {
                throw new FrameError("parquet: truncated dictionary string");
              }
              let sb: u8[] = [];
              for (let k: i64 = 0; k < slen; k++) {
                sb.push(pageBytes[(dpos + k) as usize]);
              }
              dpos += slen;
              dictStr.push(new TextDecoder().decode(sb));
            }
          }
          hasDict = true;
          continue;
        }

        if (ph.pageType !== __PQ_PAGE_DATA) {
          throw new FrameError(`parquet: unsupported page type ${ph.pageType}`);
        }
        if (ph.numValues > targetValues - valuesRead) {
          throw new FrameError(
            `parquet: data page num_values ${ph.numValues} exceeds remaining ${targetValues - valuesRead}`,
          );
        }

        let pos: i64 = 0;
        const pageEnd = pageBytes.length as i64;
        let defLevels: i64[] = [];
        let nonNullCount = ph.numValues;
        if (isOptional) {
          const defByteLen = readU32LE(pageBytes, pos);
          pos += 4;
          if (defByteLen < 0 || defByteLen > pageEnd - pos) {
            throw new FrameError("parquet: definition level length out of bounds");
          }
          defLevels = decodeRleHybrid(
            pageBytes,
            pos,
            pos + defByteLen,
            1,
            ph.numValues,
          );
          pos += defByteLen;
          nonNullCount = 0;
          for (let i: usize = 0; i < defLevels.length; i++) {
            if (defLevels[i] !== 0) nonNullCount += 1;
          }
        }

        // Decode non-null values from page payload
        const useDict =
          ph.encoding === __PQ_ENC_RLE_DICTIONARY ||
          ph.encoding === __PQ_ENC_PLAIN_DICTIONARY;
        let dictIndices: i64[] = [];
        if (useDict) {
          if (phys === __PQ_TYPE_BOOLEAN) {
            throw new FrameError(
              `parquet: dictionary encoding not supported for BOOLEAN column '${schemaElem.name}'`,
            );
          }
          if (!hasDict) {
            throw new FrameError(
              `parquet: dictionary-encoded page without dictionary page in '${schemaElem.name}'`,
            );
          }
          if (pos >= pageEnd) {
            throw new FrameError("parquet: missing dictionary index bit width");
          }
          const bitWidth = pageBytes[pos as usize] as i64;
          pos += 1;
          dictIndices = decodeRleHybrid(
            pageBytes,
            pos,
            pageEnd,
            bitWidth,
            nonNullCount,
          );
        }

        let nonNullIdx: i64 = 0;
        let boolBitIdx: i64 = 0;
        for (let i: i64 = 0; i < ph.numValues; i++) {
          const globalRow = rowOffset + valuesRead + i;
          if (globalRow < 0 || globalRow >= meta.numRows) {
            throw new FrameError(
              `parquet: row index ${globalRow} out of bounds for ${meta.numRows}`,
            );
          }
          const valid = !isOptional || defLevels[i as usize] !== 0;
          if (!valid) {
            if (colValidity[c as usize].length === 0) {
              colValidity[c as usize] = makeAllValidBitmap(meta.numRows);
            }
            bitmapSet(colValidity[c as usize], globalRow, false);
            colNullCounts[c as usize] += 1;
            if (colKinds[c as usize] === "i64") i64Cols[c as usize].push(0);
            else if (colKinds[c as usize] === "f64") f64Cols[c as usize].push(0.0);
            else if (colKinds[c as usize] === "string") strCols[c as usize].push("");
            else boolCols[c as usize].push(false);
            continue;
          }

          if (useDict) {
            const dIdx = dictIndices[nonNullIdx as usize];
            nonNullIdx += 1;
            if (colKinds[c as usize] === "i64") {
              if (dIdx < 0 || dIdx >= (dictI64.length as i64)) {
                throw new FrameError("parquet: dictionary index out of bounds");
              }
              i64Cols[c as usize].push(dictI64[dIdx as usize]);
            } else if (colKinds[c as usize] === "f64") {
              if (dIdx < 0 || dIdx >= (dictF64.length as i64)) {
                throw new FrameError("parquet: dictionary index out of bounds");
              }
              f64Cols[c as usize].push(dictF64[dIdx as usize]);
            } else if (colKinds[c as usize] === "string") {
              if (dIdx < 0 || dIdx >= (dictStr.length as i64)) {
                throw new FrameError("parquet: dictionary index out of bounds");
              }
              strCols[c as usize].push(dictStr[dIdx as usize].clone());
            }
          } else if (ph.encoding === __PQ_ENC_PLAIN) {
            if (phys === __PQ_TYPE_INT32) {
              i64Cols[c as usize].push(readI32LE(pageBytes, pos) as i64);
              pos += 4;
            } else if (phys === __PQ_TYPE_INT64) {
              i64Cols[c as usize].push(readI64LE(pageBytes, pos));
              pos += 8;
            } else if (phys === __PQ_TYPE_FLOAT) {
              f64Cols[c as usize].push(readF32LE(pageBytes, pos));
              pos += 4;
            } else if (phys === __PQ_TYPE_DOUBLE) {
              f64Cols[c as usize].push(readF64LE(pageBytes, pos));
              pos += 8;
            } else if (phys === __PQ_TYPE_BYTE_ARRAY) {
              const slen = readU32LE(pageBytes, pos);
              pos += 4;
              if (slen < 0 || slen > pageEnd - pos) {
                throw new FrameError("parquet: truncated BYTE_ARRAY value");
              }
              let sb: u8[] = [];
              for (let k: i64 = 0; k < slen; k++) {
                sb.push(pageBytes[(pos + k) as usize]);
              }
              pos += slen;
              strCols[c as usize].push(new TextDecoder().decode(sb));
            } else if (phys === __PQ_TYPE_BOOLEAN) {
              const byteIdx = pos + (boolBitIdx >> 3);
              if (byteIdx >= pageEnd) {
                throw new FrameError("parquet: truncated BOOLEAN value");
              }
              const bval =
                (((pageBytes[byteIdx as usize] as i64) >> (boolBitIdx & 7)) & 1) !== 0;
              boolCols[c as usize].push(bval);
              boolBitIdx += 1;
            }
          } else {
            throw new FrameError(`parquet: unsupported encoding ${ph.encoding}`);
          }
        }
        valuesRead += ph.numValues;
      }
    }
    rowOffset += rg.numRows;
  }

  let outCols: Column[] = [];
  for (let c: i64 = 0; c < ncols; c++) {
    const name = leafSchemas[c as usize].name.clone();
    const kind = colKinds[c as usize];
    const nc = colNullCounts[c as usize];
    const val: u64[] | null = nc > 0 ? colValidity[c as usize].clone() : null;
    if (kind === "i64") {
      outCols.push(new Column(name, "i64", i64Cols[c as usize].clone(), [], [], [], val, nc));
    } else if (kind === "f64") {
      outCols.push(new Column(name, "f64", [], f64Cols[c as usize].clone(), [], [], val, nc));
    } else if (kind === "string") {
      outCols.push(new Column(name, "string", [], [], strCols[c as usize].clone(), [], val, nc));
    } else {
      outCols.push(new Column(name, "boolean", [], [], [], boolCols[c as usize].clone(), val, nc));
    }
  }
  return new DataFrame(outCols);
}

// ---------------------------------------------------------------------------
// Parquet v1 writer (pure Fish)
// ---------------------------------------------------------------------------

function writeParquetBytes(
  df: Ref<DataFrame>,
  codec: ParquetCodec,
): u8[] throws FrameError {
  const codecId = codecToId(codec);
  const ncols = df.colCount();
  const nrows = df.rowCount();

  let fileBytes: u8[] = [80 as u8, 65 as u8, 82 as u8, 49 as u8]; // "PAR1"

  let colOffsets: i64[] = [];
  let colCompSizes: i64[] = [];
  let colUncompSizes: i64[] = [];
  let colPhysTypes: i64[] = [];

  for (let c: i64 = 0; c < ncols; c++) {
    const col = df.columnAt(c);
    const isOptional = col.hasNulls();
    let phys = __PQ_TYPE_INT64;
    if (col.kind === "f64") phys = __PQ_TYPE_DOUBLE;
    else if (col.kind === "string") phys = __PQ_TYPE_BYTE_ARRAY;
    else if (col.kind === "boolean") phys = __PQ_TYPE_BOOLEAN;
    colPhysTypes.push(phys);

    // Build uncompressed DataPage payload
    let payload: u8[] = [];
    if (isOptional) {
      const defBytes = encodeDefLevelsRle1(col);
      for (let i: usize = 0; i < defBytes.length; i++) payload.push(defBytes[i]);
    }
    if (col.kind === "i64") {
      for (let r: i64 = 0; r < nrows; r++) {
        if (isOptional && col.isNull(r)) continue;
        writeI64LE(payload, col.i64Data[r as usize]);
      }
    } else if (col.kind === "f64") {
      for (let r: i64 = 0; r < nrows; r++) {
        if (isOptional && col.isNull(r)) continue;
        writeF64LE(payload, col.f64Data[r as usize]);
      }
    } else if (col.kind === "string") {
      const enc = new TextEncoder();
      for (let r: i64 = 0; r < nrows; r++) {
        if (isOptional && col.isNull(r)) continue;
        const sb = enc.encode(col.strData[r as usize]);
        writeU32LE(payload, sb.length as i64);
        for (let k: usize = 0; k < sb.length; k++) payload.push(sb[k]);
      }
    } else {
      // PLAIN bit-packed booleans (LSB-first)
      let curByte: i64 = 0;
      let bitPos: i64 = 0;
      for (let r: i64 = 0; r < nrows; r++) {
        if (isOptional && col.isNull(r)) continue;
        if (col.boolData[r as usize]) curByte |= 1 << bitPos;
        bitPos += 1;
        if (bitPos === 8) {
          payload.push(curByte as u8);
          curByte = 0;
          bitPos = 0;
        }
      }
      if (bitPos > 0) payload.push(curByte as u8);
    }

    const compressed = compressParquetPage(payload, codecId);

    // Serialize PageHeader
    let phw = new ThriftWriter();
    phw.beginStruct();
    phw.writeI32Field(1, __PQ_PAGE_DATA);
    phw.writeI32Field(2, payload.length as i64);
    phw.writeI32Field(3, compressed.length as i64);
    // Field 5: DataPageHeader struct
    phw.writeFieldHeader(5, __CT_STRUCT);
    phw.beginStruct();
    phw.writeI32Field(1, nrows);
    phw.writeI32Field(2, __PQ_ENC_PLAIN);
    phw.writeI32Field(3, __PQ_ENC_RLE);
    phw.writeI32Field(4, __PQ_ENC_RLE);
    phw.endStruct();
    phw.endStruct();

    const pageStart = fileBytes.length as i64;
    colOffsets.push(pageStart);
    for (let i: usize = 0; i < phw.out.length; i++) fileBytes.push(phw.out[i]);
    for (let i: usize = 0; i < compressed.length; i++)
      fileBytes.push(compressed[i]);

    const chunkCompSize = (phw.out.length as i64) + (compressed.length as i64);
    const chunkUncompSize = (phw.out.length as i64) + (payload.length as i64);
    colCompSizes.push(chunkCompSize);
    colUncompSizes.push(chunkUncompSize);
  }

  // Serialize FileMetaData footer
  let fw = new ThriftWriter();
  fw.beginStruct();
  fw.writeI32Field(1, 1); // version = 1

  // Field 2: schema list (root + ncols leaf elements)
  fw.writeFieldHeader(2, __CT_LIST);
  fw.writeListHeader(__CT_STRUCT, ncols + 1);
  // Root element
  fw.beginStruct();
  fw.writeStringField(4, "schema");
  fw.writeI32Field(5, ncols);
  fw.endStruct();
  // Leaf elements
  for (let c: i64 = 0; c < ncols; c++) {
    const col = df.columnAt(c);
    fw.beginStruct();
    fw.writeI32Field(1, colPhysTypes[c as usize]);
    fw.writeI32Field(
      3,
      col.hasNulls() ? __PQ_REP_OPTIONAL : __PQ_REP_REQUIRED,
    );
    fw.writeStringField(4, col.name.clone());
    fw.endStruct();
  }

  fw.writeI64Field(3, nrows); // num_rows

  // Field 4: row_groups (1 row group if ncols > 0)
  fw.writeFieldHeader(4, __CT_LIST);
  if (ncols === 0) {
    fw.writeListHeader(__CT_STRUCT, 0);
  } else {
    fw.writeListHeader(__CT_STRUCT, 1);
    fw.beginStruct();
    // RowGroup.columns (field 1)
    fw.writeFieldHeader(1, __CT_LIST);
    fw.writeListHeader(__CT_STRUCT, ncols);
    let totalRgBytes: i64 = 0;
    for (let c: i64 = 0; c < ncols; c++) {
      const col = df.columnAt(c);
      totalRgBytes += colUncompSizes[c as usize];
      fw.beginStruct();
      fw.writeI64Field(2, colOffsets[c as usize]); // file_offset
      // ColumnChunk.meta_data (field 3)
      fw.writeFieldHeader(3, __CT_STRUCT);
      fw.beginStruct();
      fw.writeI32Field(1, colPhysTypes[c as usize]);
      // encodings (field 2)
      fw.writeFieldHeader(2, __CT_LIST);
      fw.writeListHeader(__CT_I32, 2);
      fw.writeZigzagI32(__PQ_ENC_PLAIN);
      fw.writeZigzagI32(__PQ_ENC_RLE);
      // path_in_schema (field 3)
      fw.writeFieldHeader(3, __CT_LIST);
      fw.writeListHeader(__CT_BINARY, 1);
      const nameBytes = new TextEncoder().encode(col.name);
      fw.writeVarintU64(nameBytes.length as u64);
      for (let k: usize = 0; k < nameBytes.length; k++)
        fw.out.push(nameBytes[k]);
      fw.writeI32Field(4, codecId);
      fw.writeI64Field(5, nrows);
      fw.writeI64Field(6, colUncompSizes[c as usize]);
      fw.writeI64Field(7, colCompSizes[c as usize]);
      fw.writeI64Field(9, colOffsets[c as usize]); // data_page_offset
      fw.endStruct();
      fw.endStruct();
    }
    fw.writeI64Field(2, totalRgBytes); // total_byte_size
    fw.writeI64Field(3, nrows); // num_rows
    fw.endStruct();
  }

  fw.endStruct();

  for (let i: usize = 0; i < fw.out.length; i++) fileBytes.push(fw.out[i]);
  writeU32LE(fileBytes, fw.out.length as i64);
  fileBytes.push(80 as u8);
  fileBytes.push(65 as u8);
  fileBytes.push(82 as u8);
  fileBytes.push(49 as u8);
  return fileBytes;
}
