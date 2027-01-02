// Content-addressed on-disk cache for comptime evaluation results.
// Stores serialized comptime `Value`s alongside their recorded dynamic dependencies
// (transitive callee digests, `[comptime] reads` file SHA-256 hashes, and `comptimeNotes`)
// under `<cacheDir>/comptime/` using atomic temp-file + `renameSync` writes.
// Any missing, unreadable, corrupt, truncated, or mismatched entry is a clean miss.
import { createHash, randomUUID } from "std:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import { bodyOf, type InstanceId, type LocalId } from "./arenas.fsh";
import type {
  BuildInfo,
  BytecodeChunk,
  CachedNote,
  ComptimeDeps,
  Items,
  Member,
  Record,
  Session,
  Tables,
  Value,
} from "./compilation.fsh";
import { MEMORY } from "./modules.fsh";
import { stdModuleAt } from "./program.fsh";
import { sizeOf } from "./sizes.fsh";
import { STD_BASE } from "./std.fsh";
import { cacheDir } from "./target.fsh";
import {
  tupleElements,
  type ArrayType,
  type ClassType,
  type LiteralType,
  type ObjectType,
  type Type,
  type Typing,
  type UnionType,
  type VariantType,
} from "./typing.fsh";

export type { CachedNote, ComptimeDeps };

export const COMPTIME_CACHE_FORMAT: usize = 1;
const MAGIC = "fshct";
const MAX_DECODE_DEPTH: usize = 64;

export type CachedFileDep = { path: string; sha256: string };
export type CachedCalleeDep = { symbol: string; hash: string };

export type ComptimeCacheHit = {
  value: Value;
  notes: CachedNote[];
  files: CachedFileDep[];
  calleeIds: InstanceId[];
};

export function newComptimeDeps(): ComptimeDeps {
  return {
    files: new Map<string, string>(),
    callees: new Set<InstanceId>(),
    notes: [],
    uncacheable: false,
  };
}

export function mergeComptimeDeps(
  into: Mut<ComptimeDeps>,
  from: Ref<ComptimeDeps>,
): void {
  if (from.uncacheable) into.uncacheable = true;
  for (const [p, h] of from.files) into.files.set(p, h);
  for (const c of from.callees) into.callees.add(c);
}

export function cloneComptimeDeps(from: Ref<ComptimeDeps>): ComptimeDeps {
  let out = newComptimeDeps();
  out.uncacheable = from.uncacheable;
  for (const [p, h] of from.files) out.files.set(p, h);
  for (const c of from.callees) out.callees.add(c);
  for (const n of from.notes)
    out.notes.push({ message: n.message, start: n.start, end: n.end });
  return out;
}

// Whether on-disk comptime caching is enabled for `session`.
// Defaults to true unless explicitly disabled via `--no-check-cache`, `FISH_NO_CHECK_CACHE`,
// or `session.comptimeCache = false`.
export function comptimeCacheEnabled(session: Ref<Session>): boolean {
  if (session.comptimeCache === false) return false;
  if (
    process.env.FISH_NO_CHECK_CACHE !== undefined &&
    session.comptimeCache !== true
  )
    return false;
  if (session.checkCache === false && session.comptimeCache !== true)
    return false;
  return true;
}

// Directory where on-disk comptime cache entries are stored.
export function comptimeCacheDir(session: Ref<Session>): string {
  if (session.comptimeCacheDir !== undefined) return session.comptimeCacheDir!;
  return join(cacheDir(), "comptime");
}

// Whether `offset` belongs to an in-memory synthetic source file (`<memory>/...`).
// Synthetic unit test sources skip the global `~/.cache/fish/comptime` directory unless
// `session.comptimeCacheDir` or `session.comptimeCache = true` is explicitly set.
export function isMemorySource(tables: Ref<Tables>, offset: usize): boolean {
  const f = tables.files.findLast((file) => offset >= file.base);
  if (f === undefined) return false;
  return (
    f.file.startsWith(MEMORY) ||
    (f.path !== null && f.path!.startsWith(MEMORY))
  );
}

export function shouldUseComptimeCache(
  tables: Ref<Tables>,
  offset: usize,
  forceTreeWalker: boolean,
): boolean {
  if (forceTreeWalker) return false;
  if (!comptimeCacheEnabled(tables.session)) return false;
  if (
    tables.session.comptimeCacheDir === undefined &&
    tables.session.comptimeCache !== true &&
    isMemorySource(tables, offset)
  )
    return false;
  return true;
}

export function recordComptimeHit(session: Mut<Session>): void {
  session.comptimeCacheHits = (session.comptimeCacheHits ?? 0) + 1;
}

export function recordComptimeMiss(session: Mut<Session>): void {
  session.comptimeCacheMisses = (session.comptimeCacheMisses ?? 0) + 1;
}

export function sha256Bytes(bytes: Ref<u8[]>): string {
  return createHash("sha256").update(bytes.slice()).digest("hex");
}

function compilerIdentity(): string {
  const path = process.execPath;
  try {
    const { size, mtimeMs } = statSync(path);
    return `${path}:${size}:${mtimeMs}`;
  } catch (_e) {
    return "unknown";
  }
}

function writeAtomic(path: string, text: string): boolean {
  let temp = "";
  try {
    mkdirSync(dirname(path), { recursive: true });
    temp = `${path}.${randomUUID()}`;
    writeFileSync(temp, text);
    renameSync(temp, path);
    return true;
  } catch (_e) {
    if (temp !== "") {
      try {
        rmSync(temp, { force: true });
      } catch (_removing) {}
    }
    return false;
  }
}

export function comptimeEntryPath(session: Ref<Session>, key: string): string {
  return join(comptimeCacheDir(session), `${key.slice(0, 32)}.fshct`);
}

// Hashes `std:build` target, release mode, flags, and layout seed.
export function buildInfoDigest(
  build: Ref<BuildInfo | undefined>,
  layoutSeed: u64 | undefined,
): string {
  let hash = createHash("sha256");
  if (build === undefined) {
    hash.update("default\0");
  } else {
    hash.update(
      `${build.triple}\0${build.release ? "1" : "0"}\0${build.dev === true ? "1" : "0"}\0${build.overflowChecks === true ? "1" : build.overflowChecks === false ? "0" : "d"}\0${build.fuzzRoutes === true ? "1" : "0"}\0${build.proxy === true ? "1" : "0"}\0`,
    );
    let flagStrs: string[] = [];
    for (const f of build.flags) {
      flagStrs.push(f.value === null ? f.name : `${f.name}=${f.value!}`);
    }
    flagStrs.sort();
    for (const s of flagStrs) {
      hash.update(s);
      hash.update("\0");
    }
  }
  hash.update(layoutSeed !== undefined ? `${layoutSeed!}` : "noseed");
  return hash.digest("hex");
}

// Hashes a concrete type's name and structural layout (fields/variants/size/align) so edits
// to structs/classes/enums referenced by a comptime function invalidate cached entries.
function hashTypeStructure(
  typing: Mut<Typing>,
  t: Type,
  hash: Mut<ReturnType<typeof createHash>>,
  seen: Mut<Set<string>>,
): void {
  const lowered = typing.lower(t);
  const shown = typing.show(lowered);
  hash.update(shown);
  hash.update("\0");
  if (typeof lowered === "string") return;
  if (seen.has(shown)) return;
  seen.add(shown);
  const kind = typing.kindOf(lowered);
  if (kind === "object" || kind === "class") {
    const [sz, al] = sizeOf(typing, lowered);
    hash.update(`${sz}:${al}\0`);
    const fields =
      kind === "class"
        ? typing.allFields(lowered as ClassType)
        : typing.fieldsOf(lowered as ObjectType);
    for (const f of fields) {
      hash.update(f.name);
      hash.update(":");
      hash.update(f.optional !== undefined ? "?" : "");
      hashTypeStructure(typing, f.type, hash, seen);
    }
  } else if (kind === "array") {
    const elem = typing.rec(lowered as ArrayType).element;
    hashTypeStructure(typing, elem, hash, seen);
  } else if (kind === "union") {
    const members = typing.rec(lowered as UnionType).members;
    for (const m of members) {
      hashTypeStructure(typing, m, hash, seen);
    }
  }
}

function hashBytecodeChunk(
  chunk: Ref<BytecodeChunk>,
  hash: Mut<ReturnType<typeof createHash>>,
): void {
  hash.update(
    `bc:${chunk.paramCount}:${chunk.numLocals}:${chunk.numRegs}:${chunk.code.length}\0`,
  );
  for (const w of chunk.code) {
    hash.update(`${w},`);
  }
  hash.update("\0");
  for (const c of chunk.intConsts) {
    hash.update(`${c},`);
  }
  hash.update("\0");
  for (const f of chunk.floatConsts) {
    hash.update(encodeFloatText(f));
    hash.update(",");
  }
  hash.update("\0");
  for (const s of chunk.strConsts) {
    hash.update(`${s.length}:${s}\0`);
  }
  for (const h of chunk.handlers) {
    hash.update(`${h.tryStart}:${h.tryEnd}:${h.catchPc}:${h.catchReg}\0`);
  }
}

// Canonical digest of an `InstanceId`: body source slice (offset-independent), symbol,
// return type, and generic bindings (with structural layouts). Falls back to compiled
// bytecode when no source slice is available, keeping the digest identical before and after
// execution.
export function instanceDigest(
  tables: Mut<Tables>,
  id: InstanceId,
): string | undefined {
  const inst = tables.arenas.instanceOf(id);
  const body = bodyOf(tables.arenas, inst);
  const symbol = inst.symbol;
  const bodyName = body.name;
  const bodyStart = body.start;
  const paramCount = body.params.length;
  const returnsType = inst.returns;
  let bindEntries: [string, Type][] = [];
  for (const [k, v] of inst.bindings) bindEntries.push([k, v]);

  // Collect resolved call/const targets by relative offset within `body`.
  let callEntries: string[] = [];
  const callIds = inst.calls.ids();
  for (const nid of callIds) {
    const targetId = inst.calls.getById(nid);
    if (targetId === undefined) continue;
    const sp = inst.calls.spanById(nid);
    const relStart: usize =
      sp !== undefined && sp!.start >= bodyStart ? sp!.start - bodyStart : 0;
    const relEnd: usize =
      sp !== undefined && sp!.end >= bodyStart ? sp!.end - bodyStart : 0;
    const targetSym = tables.arenas.instanceOf(targetId!).symbol;
    callEntries.push(`${relStart}:${relEnd}:${targetSym}`);
  }
  callEntries.sort();

  // Collect enum-owned literal types and variant types referenced in `inst.types`.
  let enumEntries: string[] = [];
  const typeIds = inst.types.ids();
  for (const nid of typeIds) {
    const ty = inst.types.getById(nid);
    if (ty === undefined || typeof ty! === "string") continue;
    const kind = tables.typing.kindOf(ty!);
    if (kind === "literal") {
      const lit = tables.typing.rec(ty! as LiteralType);
      if (lit.owner === undefined) continue;
      const sp = inst.types.spanById(nid);
      const relStart: usize =
        sp !== undefined && sp!.start >= bodyStart ? sp!.start - bodyStart : 0;
      const relEnd: usize =
        sp !== undefined && sp!.end >= bodyStart ? sp!.end - bodyStart : 0;
      const valStr =
        typeof lit.value === "bigint"
          ? `I:${lit.value.toString()}`
          : typeof lit.value === "boolean"
            ? lit.value
              ? "B:1"
              : "B:0"
            : `S:${lit.value}`;
      enumEntries.push(
        `${relStart}:${relEnd}:enum:${lit.owner!.enum}.${lit.owner!.member}=${valStr}`,
      );
    } else if (kind === "variant") {
      const vr = tables.typing.rec(ty! as VariantType);
      const sp = inst.types.spanById(nid);
      const relStart: usize =
        sp !== undefined && sp!.start >= bodyStart ? sp!.start - bodyStart : 0;
      const relEnd: usize =
        sp !== undefined && sp!.end >= bodyStart ? sp!.end - bodyStart : 0;
      enumEntries.push(
        `${relStart}:${relEnd}:var:${vr.enum}.${vr.member}:${vr.name}`,
      );
    }
  }
  enumEntries.sort();

  let srcSlice: string | undefined = undefined;
  if (body.start < body.end) {
    const f = tables.files.findLast((file) => body.start >= file.base);
    if (f !== undefined && body.end - f.base <= f.src.length) {
      srcSlice = f.src.slice(
        (body.start - f.base) as i64,
        (body.end - f.base) as i64,
      );
    }
  }
  const bcEntry =
    srcSlice === undefined
      ? tables.comptimeBytecode.entries.get(id)
      : undefined;
  const hasBc = bcEntry !== undefined && bcEntry!.kind === "compiled";
  if (srcSlice === undefined && !hasBc) return undefined;

  let hash = createHash("sha256");
  hash.update(`inst\0${symbol}\0${bodyName}\0${paramCount}\0`);
  if (srcSlice !== undefined) {
    hash.update(`src:${srcSlice!.length}\0`);
    hash.update(srcSlice!);
    hash.update("\0");
  } else if (bcEntry !== undefined) {
    const entry = bcEntry!;
    if (entry.kind === "compiled") hashBytecodeChunk(entry.chunk, hash);
  }
  hash.update(`calls:${callEntries.length}\0`);
  for (const ce of callEntries) {
    hash.update(ce);
    hash.update("\0");
  }
  hash.update(`enums:${enumEntries.length}\0`);
  for (const ee of enumEntries) {
    hash.update(ee);
    hash.update("\0");
  }
  let seen = new Set<string>();
  hashTypeStructure(tables.typing, returnsType, hash, seen);
  bindEntries.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  for (const [k, v] of bindEntries) {
    hash.update(`bind:${k}\0`);
    hashTypeStructure(tables.typing, v, hash, seen);
  }
  return hash.digest("hex");
}

// Canonical digest for a `comptime expr` site inside `instance`.
export function exprDigest(
  tables: Mut<Tables>,
  instance: InstanceId,
  exprStart: usize,
  exprEnd: usize,
  seededLocals: Ref<Map<LocalId, Value>>,
): string | undefined {
  if (exprStart >= exprEnd) return undefined;
  const f = tables.files.findLast((file) => exprStart >= file.base);
  if (f === undefined || exprEnd - f.base > f.src.length) return undefined;
  const slice = f.src.slice(
    (exprStart - f.base) as i64,
    (exprEnd - f.base) as i64,
  );
  const hostDigest = instanceDigest(tables, instance);
  if (hostDigest === undefined) return undefined;

  let hash = createHash("sha256");
  hash.update(`expr\0${hostDigest!}\0${slice.length}\0${slice}\0`);
  let localIds: usize[] = [];
  for (const lid of seededLocals.keys()) localIds.push(lid as usize);
  localIds.sort();
  for (const lid of localIds) {
    const val = seededLocals.get(lid as LocalId)!;
    const enc = encodeValue(tables.typing, val);
    if (enc === undefined) return undefined;
    hash.update(`loc:${lid}\0${enc!}\0`);
  }
  return hash.digest("hex");
}

// Static content-addressed key for a comptime evaluation.
export function comptimeCacheKey(
  session: Ref<Session>,
  rootDigest: string,
  argsEncoded: string,
): string {
  let hash = createHash("sha256");
  hash.update(
    `${COMPTIME_CACHE_FORMAT}\0${compilerIdentity()}\0${buildInfoDigest(session.build, session.layoutSeed)}\0${rootDigest}\0${argsEncoded}`,
  );
  return hash.digest("hex");
}

// --- Value serialization and deserialization ---

const field = (text: string) => `${text.length}\n${text}`;

function encodeFloatText(v: f64): string {
  if (Number.isNaN(v)) return "NaN";
  if (v === 1.0 / 0.0) return "Inf";
  if (v === -1.0 / 0.0) return "-Inf";
  if (v === 0.0 && 1.0 / v < 0.0) return "-0";
  return `${v}`;
}

function decodeFloatText(text: string): f64 | undefined {
  if (text === "NaN") return 0.0 / 0.0;
  if (text === "Inf") return 1.0 / 0.0;
  if (text === "-Inf") return -1.0 / 0.0;
  if (text === "-0") return -0.0;
  return Number(text);
}

function parseBigIntText(text: string): bigint | undefined {
  if (text.length === 0) return undefined;
  let i: usize = 0;
  let neg = false;
  if (text.charCodeAt(0) === 45) {
    neg = true;
    i = 1;
    if (text.length === 1) return undefined;
  }
  let n: bigint = 0n;
  for (; i < text.length; i++) {
    const ch = text.charCodeAt(i);
    if (ch < 48 || ch > 57) return undefined;
    n = n * 10n + BigInt(ch - 48);
  }
  return neg ? -n : n;
}

const HEX_CHARS = "0123456789abcdef";

function hexNibble(ch: i64): i64 {
  if (ch >= 48 && ch <= 57) return ch - 48;
  if (ch >= 97 && ch <= 102) return ch - 87;
  if (ch >= 65 && ch <= 70) return ch - 55;
  return -1;
}

function isByteArray(items: Ref<Value[]>): boolean {
  if (items.length === 0) return false;
  for (const x of items) {
    if (typeof x !== "bigint") return false;
    if (x < 0n || x > 255n) return false;
  }
  return true;
}

function encodeValueInto(
  typing: Ref<Typing>,
  v: Ref<Value>,
  out: Mut<string[]>,
): boolean {
  if (v === null) {
    out.push("N\n");
    return true;
  }
  if (v === undefined) {
    out.push("U\n");
    return true;
  }
  if (typeof v === "boolean") {
    out.push(v ? "B1\n" : "B0\n");
    return true;
  }
  if (typeof v === "bigint") {
    out.push(`I${field(v.toString())}`);
    return true;
  }
  if (typeof v === "number") {
    out.push(`F${field(encodeFloatText(v))}`);
    return true;
  }
  if (typeof v === "string") {
    out.push(`S${field(v)}`);
    return true;
  }
  if (v.kind === "array") {
    const arr: Ref<Items> = v;
    if (arr.quote !== undefined || arr.storage !== undefined) return false;
    if (isByteArray(arr.items)) {
      let hex: string[] = [];
      for (const x of arr.items) {
        if (typeof x !== "bigint") return false;
        const b = Number(x.toString())! as i64;
        const hi = (b >> 4) & 15;
        const lo = b & 15;
        hex.push(HEX_CHARS.slice(hi, hi + 1));
        hex.push(HEX_CHARS.slice(lo, lo + 1));
      }
      out.push(`Y${field(hex.join(""))}`);
      return true;
    }
    out.push(`A${arr.items.length}\n`);
    for (const item of arr.items) {
      if (!encodeValueInto(typing, item, out)) return false;
    }
    return true;
  }
  if (v.kind === "record") {
    const rec: Ref<Record> = v;
    if (rec.quote !== undefined) return false;
    let keys: string[] = [];
    for (const k of rec.fields.keys()) keys.push(k);
    keys.sort();
    out.push(`R${keys.length}\n`);
    for (const k of keys) {
      out.push(field(k));
      if (!encodeValueInto(typing, rec.fields.get(k)!, out)) return false;
    }
    return true;
  }
  if (v.kind === "member") {
    const mem: Ref<Member> = v;
    out.push(`M${field(typing.show(mem.type))}`);
    return encodeValueInto(typing, mem.value, out);
  }
  // Variant, Interior, Table, Place, Pointer: not serialized to disk cache.
  return false;
}

export function encodeValue(
  typing: Ref<Typing>,
  v: Ref<Value>,
): string | undefined {
  let out: string[] = [];
  if (!encodeValueInto(typing, v, out)) return undefined;
  return out.join("");
}

export function encodeArgs(
  typing: Ref<Typing>,
  args: Ref<Value[]>,
): string | undefined {
  let out: string[] = [`${args.length}\n`];
  for (const a of args) {
    if (!encodeValueInto(typing, a, out)) return undefined;
  }
  return out.join("");
}

type Cursor = { text: string; at: usize };

function nextLine(c: Mut<Cursor>): string | undefined {
  const end = c.text.indexOf("\n", c.at as i64);
  if (end < 0) return undefined;
  const s = c.text.slice(c.at as i64, end);
  c.at = (end + 1) as usize;
  return s;
}

function nextField(c: Mut<Cursor>): string | undefined {
  const lenText = nextLine(c);
  if (lenText === undefined) return undefined;
  const length = parseInt(lenText!);
  if (length === undefined || length! < 0) return undefined;
  const n = length! as usize;
  if (c.at + n > c.text.length) return undefined;
  const s = c.text.slice(c.at as i64, (c.at + n) as i64);
  c.at += n;
  return s;
}

export type DecodeResult = { kind: "ok"; value: Value } | { kind: "err" };

function decodeValueAt(
  typing: Mut<Typing>,
  c: Mut<Cursor>,
  expectedType: Type | undefined,
  depth: usize,
): DecodeResult {
  if (depth > MAX_DECODE_DEPTH) return { kind: "err" };
  if (c.at >= c.text.length) return { kind: "err" };
  const tag = c.text.slice(c.at as i64, (c.at + 1) as i64);
  c.at++;
  if (tag === "N") {
    const rest = nextLine(c);
    if (rest !== "") return { kind: "err" };
    return { kind: "ok", value: null };
  }
  if (tag === "U") {
    const rest = nextLine(c);
    if (rest !== "") return { kind: "err" };
    return { kind: "ok", value: undefined };
  }
  if (tag === "B") {
    const rest = nextLine(c);
    if (rest === "1") return { kind: "ok", value: true };
    if (rest === "0") return { kind: "ok", value: false };
    return { kind: "err" };
  }
  if (tag === "I") {
    const raw = nextField(c);
    if (raw === undefined) return { kind: "err" };
    const n = parseBigIntText(raw!);
    if (n === undefined) return { kind: "err" };
    return { kind: "ok", value: n! };
  }
  if (tag === "F") {
    const raw = nextField(c);
    if (raw === undefined) return { kind: "err" };
    const n = decodeFloatText(raw!);
    if (n === undefined) return { kind: "err" };
    return { kind: "ok", value: n! };
  }
  if (tag === "S") {
    const raw = nextField(c);
    if (raw === undefined) return { kind: "err" };
    return { kind: "ok", value: raw! };
  }
  if (tag === "Y") {
    const hex = nextField(c);
    if (hex === undefined) return { kind: "err" };
    const s = hex!;
    if (s.length % 2 !== 0) return { kind: "err" };
    let items: Value[] = [];
    for (let i: usize = 0; i < s.length; i += 2) {
      const hi = hexNibble(s.charCodeAt(i) as i64);
      const lo = hexNibble(s.charCodeAt(i + 1) as i64);
      if (hi < 0 || lo < 0) return { kind: "err" };
      const byteVal: i64 = (hi << 4) | lo;
      items.push(BigInt(byteVal));
    }
    return { kind: "ok", value: { kind: "array", items } };
  }
  if (tag === "A") {
    const countLine = nextLine(c);
    if (countLine === undefined) return { kind: "err" };
    const countVal = parseInt(countLine!);
    if (countVal === undefined || countVal! < 0) return { kind: "err" };
    const count = countVal! as usize;
    let elemType: Type | undefined = undefined;
    let tupleElems: Type[] | undefined = undefined;
    if (expectedType !== undefined) {
      const lowered = typing.lower(expectedType!);
      const k = typing.kindOf(lowered);
      if (k === "array") {
        elemType = typing.rec(lowered as ArrayType).element;
      } else if (k === "object") {
        const rec = typing.rec(lowered as ObjectType);
        if (rec.tuple === true) tupleElems = tupleElements(rec.fields);
      }
    }
    let items: Value[] = [];
    for (let i: usize = 0; i < count; i++) {
      const itemExpected: Type | undefined =
        tupleElems !== undefined && i < tupleElems!.length
          ? tupleElems![i]
          : elemType;
      const decoded = decodeValueAt(typing, c, itemExpected, depth + 1);
      if (decoded.kind !== "ok") return { kind: "err" };
      items.push(decoded.value);
    }
    return { kind: "ok", value: { kind: "array", items } };
  }
  if (tag === "R") {
    const countLine = nextLine(c);
    if (countLine === undefined) return { kind: "err" };
    const countVal = parseInt(countLine!);
    if (countVal === undefined || countVal! < 0) return { kind: "err" };
    const count = countVal! as usize;
    if (expectedType === undefined) return { kind: "err" };
    const lowered = typing.lower(expectedType!);
    const k = typing.kindOf(lowered);
    if (k !== "object" && k !== "class") return { kind: "err" };
    const fieldList =
      k === "class"
        ? typing.allFields(lowered as ClassType)
        : typing.fieldsOf(lowered as ObjectType);
    let fieldTypes = new Map<string, Type>();
    for (const f of fieldList) fieldTypes.set(f.name, f.type);
    if (count > fieldTypes.size) return { kind: "err" };
    let fields = new Map<string, Value>();
    for (let i: usize = 0; i < count; i++) {
      const key = nextField(c);
      if (key === undefined) return { kind: "err" };
      const ft = fieldTypes.get(key!);
      if (ft === undefined || fields.has(key!)) return { kind: "err" };
      const decoded = decodeValueAt(typing, c, ft, depth + 1);
      if (decoded.kind !== "ok") return { kind: "err" };
      fields.set(key!, decoded.value);
    }
    for (const f of fieldList) {
      if (f.optional === undefined && !fields.has(f.name))
        return { kind: "err" };
    }
    return {
      kind: "ok",
      value: {
        kind: "record",
        type: lowered as ObjectType | ClassType,
        fields,
      },
    };
  }
  if (tag === "M") {
    const memberTypeName = nextField(c);
    if (memberTypeName === undefined) return { kind: "err" };
    let memberType: Type | undefined = undefined;
    if (memberTypeName! === "null") {
      memberType = "null";
    } else if (expectedType !== undefined) {
      const lowered = typing.lower(expectedType!);
      if (typing.kindOf(lowered) === "union") {
        const members = typing.rec(lowered as UnionType).members;
        for (const m of members) {
          if (typing.show(m) === memberTypeName!) {
            memberType = m;
            break;
          }
        }
      } else if (typing.show(lowered) === memberTypeName!) {
        memberType = lowered;
      }
    }
    if (memberType === undefined) return { kind: "err" };
    const inner = decodeValueAt(typing, c, memberType, depth + 1);
    if (inner.kind !== "ok") return { kind: "err" };
    return {
      kind: "ok",
      value: { kind: "member", type: memberType!, value: inner.value },
    };
  }
  return { kind: "err" };
}

export function decodeValue(
  typing: Mut<Typing>,
  text: string,
  expectedType: Type | undefined,
): DecodeResult {
  let c: Cursor = { text, at: 0 };
  const res = decodeValueAt(typing, c, expectedType, 0);
  if (res.kind !== "ok") return { kind: "err" };
  if (c.at !== text.length) return { kind: "err" };
  return res;
}

// --- Cache lookup and store ---

function refreshSymbolIndex(
  tables: Ref<Tables>,
  symbolIndex: Mut<Map<string, InstanceId>>,
  indexedCount: Mut<{ n: usize }>,
): void {
  const total = tables.arenas.instanceCount();
  while (indexedCount.n < total) {
    indexedCount.n++;
    const id = indexedCount.n as InstanceId;
    const sym = tables.arenas.instanceOf(id).symbol;
    symbolIndex.set(sym, id);
  }
}

// Looks up `key` on disk, validates all recorded callee digests and `[comptime] reads` file
// SHA-256 hashes, and decodes the cached `Value` against `expectedType`.
export function lookupComptimeCache(
  tables: Mut<Tables>,
  symbolIndex: Mut<Map<string, InstanceId>>,
  indexedCount: Mut<{ n: usize }>,
  key: string,
  expectedType: Type | undefined,
): ComptimeCacheHit | undefined {
  const path = comptimeEntryPath(tables.session, key);
  let text: string;
  try {
    if (!existsSync(path)) return undefined;
    text = readFileSync(path, "utf8");
  } catch (_e) {
    return undefined;
  }
  const header = `${MAGIC} ${COMPTIME_CACHE_FORMAT} ${key}\n`;
  if (!text.startsWith(header)) return undefined;
  let c: Cursor = { text, at: header.length };

  // 1. Transitive callees
  const calleeCountLine = nextLine(c);
  if (calleeCountLine === undefined) return undefined;
  const calleeCountVal = parseInt(calleeCountLine!);
  if (calleeCountVal === undefined || calleeCountVal! < 0) return undefined;
  let callees: CachedCalleeDep[] = [];
  for (let i: usize = 0; i < (calleeCountVal! as usize); i++) {
    const sym = nextField(c);
    const hash = nextField(c);
    if (sym === undefined || hash === undefined) return undefined;
    callees.push({ symbol: sym!, hash: hash! });
  }

  // 2. Recorded `[comptime] reads` files
  const fileCountLine = nextLine(c);
  if (fileCountLine === undefined) return undefined;
  const fileCountVal = parseInt(fileCountLine!);
  if (fileCountVal === undefined || fileCountVal! < 0) return undefined;
  let files: CachedFileDep[] = [];
  for (let i: usize = 0; i < (fileCountVal! as usize); i++) {
    const fpath = nextField(c);
    const sha = nextField(c);
    if (fpath === undefined || sha === undefined) return undefined;
    files.push({ path: fpath!, sha256: sha! });
  }

  // 3. Recorded `comptimeNotes`
  const noteCountLine = nextLine(c);
  if (noteCountLine === undefined) return undefined;
  const noteCountVal = parseInt(noteCountLine!);
  if (noteCountVal === undefined || noteCountVal! < 0) return undefined;
  let notes: CachedNote[] = [];
  for (let i: usize = 0; i < (noteCountVal! as usize); i++) {
    const msg = nextField(c);
    const spanLine = nextLine(c);
    if (msg === undefined || spanLine === undefined) return undefined;
    const parts = spanLine!.split(" ");
    if (parts.length !== 2) return undefined;
    const st = parseInt(parts[0]!);
    const en = parseInt(parts[1]!);
    if (st === undefined || en === undefined || st! < 0 || en! < 0)
      return undefined;
    notes.push({ message: msg!, start: st! as usize, end: en! as usize });
  }

  // 4. Encoded Value payload
  const valuePayload = nextField(c);
  if (valuePayload === undefined) return undefined;
  if (c.at !== text.length) return undefined;

  // Validate all transitive callees in the current compilation.
  let calleeIds: InstanceId[] = [];
  if (callees.length > 0) {
    refreshSymbolIndex(tables, symbolIndex, indexedCount);
    for (const dep of callees) {
      const id = symbolIndex.get(dep.symbol);
      if (id === undefined) return undefined;
      const curHash = instanceDigest(tables, id!);
      if (curHash === undefined || curHash! !== dep.hash) return undefined;
      calleeIds.push(id!);
    }
  }

  // Validate all recorded `[comptime] reads` file hashes on disk.
  for (const dep of files) {
    try {
      if (!existsSync(dep.path)) return undefined;
      const bytes = readFileSync(dep.path);
      if (sha256Bytes(bytes) !== dep.sha256) return undefined;
    } catch (_e) {
      return undefined;
    }
  }

  // Decode the cached value against the current compilation's expected type.
  const decoded = decodeValue(tables.typing, valuePayload!, expectedType);
  if (decoded.kind !== "ok") return undefined;

  return { value: decoded.value, notes, files, calleeIds };
}

// Writes a comptime evaluation's serialized result and dependencies atomically to disk.
export function storeComptimeCache(
  tables: Mut<Tables>,
  key: string,
  valueEncoded: string,
  deps: Ref<ComptimeDeps>,
): boolean {
  if (deps.uncacheable) return false;
  let callees: CachedCalleeDep[] = [];
  let seenSyms = new Set<string>();
  for (const cid of deps.callees) {
    const inst = tables.arenas.instanceOf(cid);
    const body = bodyOf(tables.arenas, inst);
    // Non-generic std functions are pinned by `compilerIdentity()` and need not be re-hashed.
    if (
      inst.bindings.size === 0 &&
      (body.start >= STD_BASE ||
        stdModuleAt(tables.files, body.start) !== undefined)
    )
      continue;
    const sym = inst.symbol;
    if (seenSyms.has(sym)) continue;
    seenSyms.add(sym);
    const h = instanceDigest(tables, cid);
    if (h === undefined) return false;
    callees.push({ symbol: sym, hash: h! });
  }
  callees.sort((a, b) => (a.symbol < b.symbol ? -1 : a.symbol > b.symbol ? 1 : 0));

  let filePaths: string[] = [];
  for (const p of deps.files.keys()) filePaths.push(p);
  filePaths.sort();

  let parts: string[] = [`${MAGIC} ${COMPTIME_CACHE_FORMAT} ${key}\n`];
  parts.push(`${callees.length}\n`);
  for (const dep of callees) {
    parts.push(field(dep.symbol));
    parts.push(field(dep.hash));
  }
  parts.push(`${filePaths.length}\n`);
  for (const p of filePaths) {
    parts.push(field(p));
    parts.push(field(deps.files.get(p)!));
  }
  parts.push(`${deps.notes.length}\n`);
  for (const n of deps.notes) {
    parts.push(field(n.message));
    parts.push(`${n.start} ${n.end}\n`);
  }
  parts.push(field(valueEncoded));

  return writeAtomic(comptimeEntryPath(tables.session, key), parts.join(""));
}
