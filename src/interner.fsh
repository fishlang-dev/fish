// Deterministic per-compilation string interner for identifiers, field names, and symbols.
// Pre-seeds well-known compiler and builtin names at fixed NameIds (starting at 1; 0 is invalid),
// supports independent worker clones with deterministic merge remap tables, compact NameId-keyed
// maps and sets, and strict bounds-checked binary serialization.

import { IdSet } from "./idmap.fsh";

// Compact 32-bit identifier for an interned name. Valid ids start at 1; 0 is the empty sentinel.
export type NameId = u32;

export const NAME_NONE: NameId = 0;

// Fixed well-known names pre-seeded into every NameInterner in deterministic order.
// Index i in this array corresponds to NameId (i + 1).
export const WELL_KNOWN_NAMES: string[] = [
  "length",
  "push",
  "pop",
  "toString",
  "valueOf",
  "constructor",
  "prototype",
  "default",
  "main",
  "this",
  "super",
  "arguments",
  "undefined",
  "null",
  "true",
  "false",
  "clone",
  "equals",
  "hash",
  "value",
  "done",
  "next",
  "return",
  "throw",
  "error",
  "message",
  "name",
  "size",
  "get",
  "set",
  "has",
  "delete",
  "clear",
  "keys",
  "values",
  "entries",
  "slice",
  "map",
  "filter",
  "join",
  "index",
  "input",
  "groups",
  "then",
  "catch",
  "finally",
  "new.target",
  "...",
];

export const NAME_LENGTH: NameId = 1;
export const NAME_PUSH: NameId = 2;
export const NAME_POP: NameId = 3;
export const NAME_TO_STRING: NameId = 4;
export const NAME_VALUE_OF: NameId = 5;
export const NAME_CONSTRUCTOR: NameId = 6;
export const NAME_PROTOTYPE: NameId = 7;
export const NAME_DEFAULT: NameId = 8;
export const NAME_MAIN: NameId = 9;
export const NAME_THIS: NameId = 10;
export const NAME_SUPER: NameId = 11;
export const NAME_ARGUMENTS: NameId = 12;
export const NAME_UNDEFINED: NameId = 13;
export const NAME_NULL: NameId = 14;
export const NAME_TRUE: NameId = 15;
export const NAME_FALSE: NameId = 16;
export const NAME_CLONE: NameId = 17;
export const NAME_EQUALS: NameId = 18;
export const NAME_HASH: NameId = 19;
export const NAME_VALUE: NameId = 20;
export const NAME_DONE: NameId = 21;
export const NAME_NEXT: NameId = 22;
export const NAME_RETURN: NameId = 23;
export const NAME_THROW: NameId = 24;
export const NAME_ERROR: NameId = 25;
export const NAME_MESSAGE: NameId = 26;
export const NAME_NAME: NameId = 27;
export const NAME_SIZE: NameId = 28;
export const NAME_GET: NameId = 29;
export const NAME_SET: NameId = 30;
export const NAME_HAS: NameId = 31;
export const NAME_DELETE: NameId = 32;
export const NAME_CLEAR: NameId = 33;
export const NAME_KEYS: NameId = 34;
export const NAME_VALUES: NameId = 35;
export const NAME_ENTRIES: NameId = 36;
export const NAME_SLICE: NameId = 37;
export const NAME_MAP: NameId = 38;
export const NAME_FILTER: NameId = 39;
export const NAME_JOIN: NameId = 40;
export const NAME_INDEX: NameId = 41;
export const NAME_INPUT: NameId = 42;
export const NAME_GROUPS: NameId = 43;
export const NAME_THEN: NameId = 44;
export const NAME_CATCH: NameId = 45;
export const NAME_FINALLY: NameId = 46;
export const NAME_NEW_TARGET: NameId = 47;
export const NAME_REST: NameId = 48;

export const WELL_KNOWN_COUNT: usize = WELL_KNOWN_NAMES.length;

// Per-compilation interner mapping strings <-> compact 1-based NameIds.
export class NameInterner {
  private texts: string[] = [];
  private byText: Map<string, NameId> = new Map<string, NameId>();
  private internCalls: usize = 0;

  constructor() {
    for (let i: usize = 0; i < WELL_KNOWN_NAMES.length; i++) {
      const s = WELL_KNOWN_NAMES[i]!;
      this.texts.push(s);
      this.byText.set(s, (i + 1) as NameId);
    }
  }

  // Interns `name` and returns its stable NameId (1-based).
  intern(this: Mut<this>, name: string): NameId {
    this.internCalls++;
    const existing = this.byText.get(name);
    if (existing !== undefined) return existing!;
    this.texts.push(name);
    const id = this.texts.length as NameId;
    this.byText.set(name, id);
    return id;
  }

  // Looks up the NameId for `name` without inserting it.
  lookup(this: Ref<this>, name: string): NameId | undefined {
    return this.byText.get(name);
  }

  // Returns the string for `id`, or "" if `id` is out of range.
  text(this: Ref<this>, id: NameId): string {
    if (id === 0 || (id as usize) > this.texts.length) return "";
    return this.texts[(id as usize) - 1]!;
  }

  // Returns the string for `id`, or undefined if `id` is out of range.
  tryText(this: Ref<this>, id: NameId): string | undefined {
    if (id === 0 || (id as usize) > this.texts.length) return undefined;
    return this.texts[(id as usize) - 1]!;
  }

  // Whether `name` is present in the interner.
  has(this: Ref<this>, name: string): boolean {
    return this.byText.has(name);
  }

  // Whether `id` is a valid interned NameId in this table.
  hasId(this: Ref<this>, id: NameId): boolean {
    return id > 0 && (id as usize) <= this.texts.length;
  }

  // Total number of distinct interned names (including well-known names).
  size(this: Ref<this>): usize {
    return this.texts.length;
  }

  // Total number of `intern()` calls processed by this interner.
  totalInterns(this: Ref<this>): usize {
    return this.internCalls;
  }

  // Number of dynamically interned names beyond the pre-seeded well-known set.
  uniqueDynamic(this: Ref<this>): usize {
    return this.texts.length - WELL_KNOWN_NAMES.length;
  }

  // Returns a copy of all interned strings in NameId order (1..size).
  allNames(this: Ref<this>): string[] {
    let out: string[] = [];
    for (let i: usize = 0; i < this.texts.length; i++)
      out.push(this.texts[i]!);
    return out;
  }

  // Independent copy preserving all existing NameIds for worker-thread isolation.
  clone(this: Ref<this>): NameInterner {
    let copy = new NameInterner();
    for (let i: usize = WELL_KNOWN_NAMES.length; i < this.texts.length; i++) {
      const s = this.texts[i]!;
      copy.texts.push(s);
      copy.byText.set(s, (i + 1) as NameId);
    }
    copy.internCalls = this.internCalls;
    return copy;
  }

  // Deterministically merges `other` into `this` in ascending NameId order and returns a remap
  // table `remap` of length `other.size() + 1` where `remap[otherId]` is the corresponding NameId
  // in `this` (with `remap[0] = NAME_NONE`).
  merge(this: Mut<this>, other: Ref<NameInterner>): NameId[] {
    const otherSize = other.size();
    let remap = new Array<NameId>(otherSize + 1).fill(NAME_NONE);
    for (let i: usize = 1; i <= otherSize; i++) {
      const name = other.text(i as NameId);
      remap[i] = this.intern(name);
    }
    return remap;
  }
}

// Compact set of NameIds backed by dense 32-bit open-addressed indexing.
export class NameSet {
  private table = new IdSet();

  get size(): usize {
    return this.table.size;
  }

  has(this: Ref<this>, id: NameId): boolean {
    if (id === 0) return false;
    return this.table.has(id as usize);
  }

  // Adds `id` to the set. Returns true if it was not already present.
  add(this: Mut<this>, id: NameId): boolean {
    if (id === 0) return false;
    const before = this.table.size;
    this.table.add(id as usize);
    return this.table.size > before;
  }

  delete(this: Mut<this>, id: NameId): boolean {
    if (id === 0) return false;
    return this.table.remove(id as usize) > 0;
  }

  clear(this: Mut<this>): void {
    this.table = new IdSet();
  }

  ids(this: Ref<this>): NameId[] {
    const raw = this.table.ids();
    let out: NameId[] = [];
    for (let i: usize = 0; i < raw.length; i++) out.push(raw[i]! as NameId);
    return out;
  }

  clone(this: Ref<this>): NameSet {
    let copy = new NameSet();
    const raw = this.table.ids();
    for (let i: usize = 0; i < raw.length; i++) copy.table.add(raw[i]!);
    return copy;
  }
}

// O(1) integer-keyed map from NameId to V for scope, field, and symbol tables.
export class NameMap<V> {
  private inner: Map<NameId, V> = new Map<NameId, V>();

  get size(): usize {
    return this.inner.size;
  }

  get(this: Ref<this>, id: NameId): V | undefined {
    const found = this.inner.get(id);
    if (found === undefined) return undefined;
    return found!.clone() as V;
  }

  has(this: Ref<this>, id: NameId): boolean {
    return this.inner.has(id);
  }

  set(this: Mut<this>, id: NameId, value: V): void {
    this.inner.set(id, value);
  }

  delete(this: Mut<this>, id: NameId): boolean {
    return this.inner.delete(id);
  }

  clear(this: Mut<this>): void {
    this.inner.clear();
  }

  keys(this: Ref<this>): NameId[] {
    let out: NameId[] = [];
    for (const k of this.inner.keys()) out.push(k);
    return out;
  }

  values(this: Ref<this>): V[] {
    let out: V[] = [];
    for (const v of this.inner.values()) out.push(v.clone() as V);
    return out;
  }

  entries(this: Ref<this>): [NameId, V][] {
    let out: [NameId, V][] = [];
    for (const [k, v] of this.inner) out.push([k, v.clone() as V]);
    return out;
  }

  clone(this: Ref<this>): NameMap<V> {
    let copy = new NameMap<V>();
    for (const [k, v] of this.inner) copy.inner.set(k, v.clone() as V);
    return copy;
  }
}

// Binary serialization constants for NameInterner.
const INTERNER_MAGIC_0: u8 = 0x46; // 'F'
const INTERNER_MAGIC_1: u8 = 0x4e; // 'N'
const INTERNER_MAGIC_2: u8 = 0x41; // 'A'
const INTERNER_MAGIC_3: u8 = 0x4d; // 'M'
const INTERNER_FORMAT_VERSION: u32 = 1;
const INTERNER_HEADER_BYTES: usize = 12;
const INTERNER_MAX_ENTRIES: u32 = 16777216;

function writeU32LE(buf: Mut<Uint8Array>, offset: usize, value: u32): void {
  buf[offset] = (value & 0xff) as u8;
  buf[offset + 1] = ((value >> 8) & 0xff) as u8;
  buf[offset + 2] = ((value >> 16) & 0xff) as u8;
  buf[offset + 3] = ((value >> 24) & 0xff) as u8;
}

function readU32LE(buf: Ref<Uint8Array>, offset: usize): u32 {
  const b0 = buf[offset]! as u32;
  const b1 = buf[offset + 1]! as u32;
  const b2 = buf[offset + 2]! as u32;
  const b3 = buf[offset + 3]! as u32;
  return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

// Strict RFC 3629 UTF-8 validation over `bytes[start .. start + len]`.
// Rejects overlong encodings, UTF-16 surrogates, code points above U+10FFFF,
// lone continuation bytes, and truncated multibyte sequences.
export function isValidUtf8(
  bytes: Ref<Uint8Array>,
  start: usize,
  len: usize,
): boolean {
  const end = start + len;
  if (end > bytes.length) return false;
  let i = start;
  while (i < end) {
    const b0 = bytes[i]!;
    if (b0 <= 0x7f) {
      i += 1;
    } else if (b0 >= 0xc2 && b0 <= 0xdf) {
      if (i + 1 >= end) return false;
      const b1 = bytes[i + 1]!;
      if (b1 < 0x80 || b1 > 0xbf) return false;
      i += 2;
    } else if (b0 === 0xe0) {
      if (i + 2 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      if (b1 < 0xa0 || b1 > 0xbf || b2 < 0x80 || b2 > 0xbf) return false;
      i += 3;
    } else if ((b0 >= 0xe1 && b0 <= 0xec) || b0 === 0xee || b0 === 0xef) {
      if (i + 2 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      if (b1 < 0x80 || b1 > 0xbf || b2 < 0x80 || b2 > 0xbf) return false;
      i += 3;
    } else if (b0 === 0xed) {
      if (i + 2 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      if (b1 < 0x80 || b1 > 0x9f || b2 < 0x80 || b2 > 0xbf) return false;
      i += 3;
    } else if (b0 === 0xf0) {
      if (i + 3 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      const b3 = bytes[i + 3]!;
      if (
        b1 < 0x90 ||
        b1 > 0xbf ||
        b2 < 0x80 ||
        b2 > 0xbf ||
        b3 < 0x80 ||
        b3 > 0xbf
      )
        return false;
      i += 4;
    } else if (b0 >= 0xf1 && b0 <= 0xf3) {
      if (i + 3 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      const b3 = bytes[i + 3]!;
      if (
        b1 < 0x80 ||
        b1 > 0xbf ||
        b2 < 0x80 ||
        b2 > 0xbf ||
        b3 < 0x80 ||
        b3 > 0xbf
      )
        return false;
      i += 4;
    } else if (b0 === 0xf4) {
      if (i + 3 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      const b3 = bytes[i + 3]!;
      if (
        b1 < 0x80 ||
        b1 > 0x8f ||
        b2 < 0x80 ||
        b2 > 0xbf ||
        b3 < 0x80 ||
        b3 > 0xbf
      )
        return false;
      i += 4;
    } else {
      return false;
    }
  }
  return true;
}

// Encodes `interner` into a deterministic binary buffer:
//   [0..4)  magic "FNAM"
//   [4..8)  version (u32 LE = 1)
//   [8..12) entry count (u32 LE)
//   followed by `count` entries of: byteLen (u32 LE) + UTF-8 bytes
export function encodeInterner(interner: Ref<NameInterner>): Uint8Array {
  const count = interner.size();
  const encoder = new TextEncoder();
  let encoded: Uint8Array[] = [];
  let totalBytes: usize = INTERNER_HEADER_BYTES;
  for (let i: usize = 1; i <= count; i++) {
    const chunk = encoder.encode(interner.text(i as NameId));
    totalBytes += 4 + chunk.length;
    encoded.push(chunk);
  }
  let out = new Uint8Array(totalBytes);
  out[0] = INTERNER_MAGIC_0;
  out[1] = INTERNER_MAGIC_1;
  out[2] = INTERNER_MAGIC_2;
  out[3] = INTERNER_MAGIC_3;
  writeU32LE(out, 4, INTERNER_FORMAT_VERSION);
  writeU32LE(out, 8, count as u32);
  let offset: usize = INTERNER_HEADER_BYTES;
  for (let i: usize = 0; i < encoded.length; i++) {
    const chunk: Ref<Uint8Array> = encoded[i]!;
    writeU32LE(out, offset, chunk.length as u32);
    offset += 4;
    for (let j: usize = 0; j < chunk.length; j++) {
      out[offset + j] = chunk[j]!;
    }
    offset += chunk.length;
  }
  return out;
}

// Decodes a binary buffer produced by `encodeInterner` with strict header, bounds,
// UTF-8, well-known prefix, duplicate, and trailing-byte validation.
export function decodeInterner(
  bytes: Ref<Uint8Array>,
): NameInterner throws Error {
  if (bytes.length < INTERNER_HEADER_BYTES) {
    throw new Error("interner buffer truncated: missing header");
  }
  if (
    bytes[0]! !== INTERNER_MAGIC_0 ||
    bytes[1]! !== INTERNER_MAGIC_1 ||
    bytes[2]! !== INTERNER_MAGIC_2 ||
    bytes[3]! !== INTERNER_MAGIC_3
  ) {
    throw new Error("interner buffer has invalid magic bytes");
  }
  const version = readU32LE(bytes, 4);
  if (version !== INTERNER_FORMAT_VERSION) {
    throw new Error(`unsupported interner format version: ${version}`);
  }
  const count = readU32LE(bytes, 8);
  if ((count as usize) < WELL_KNOWN_NAMES.length) {
    throw new Error("interner buffer missing well-known name prefix");
  }
  if (count > INTERNER_MAX_ENTRIES) {
    throw new Error(`interner entry count exceeds limit: ${count}`);
  }
  const decoder = new TextDecoder();
  let out = new NameInterner();
  let offset: usize = INTERNER_HEADER_BYTES;
  for (let i: usize = 0; i < (count as usize); i++) {
    if (offset + 4 > bytes.length) {
      throw new Error("interner buffer truncated: missing entry length");
    }
    const byteLen = readU32LE(bytes, offset) as usize;
    offset += 4;
    if (byteLen > bytes.length - offset) {
      throw new Error("interner buffer truncated: entry exceeds buffer bounds");
    }
    if (!isValidUtf8(bytes, offset, byteLen)) {
      throw new Error("interner buffer contains invalid UTF-8");
    }
    let slice = new Uint8Array(byteLen);
    for (let j: usize = 0; j < byteLen; j++) {
      slice[j] = bytes[offset + j]!;
    }
    offset += byteLen;
    const text = decoder.decode(slice);
    if (i < WELL_KNOWN_NAMES.length) {
      if (text !== WELL_KNOWN_NAMES[i]!) {
        throw new Error(
          `interner well-known entry mismatch at index ${i}: expected '${WELL_KNOWN_NAMES[i]!}', got '${text}'`,
        );
      }
    } else {
      if (out.has(text)) {
        throw new Error(`interner buffer contains duplicate name: '${text}'`);
      }
      out.intern(text);
    }
  }
  if (offset !== bytes.length) {
    throw new Error("interner buffer has unexpected trailing bytes");
  }
  return out;
}
