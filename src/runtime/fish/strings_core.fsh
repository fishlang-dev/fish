// Core string, value, and Unicode case-mapping runtime implementation in Fish.
// Operates over the exact C `fsh_str` (tagged small string vs refcounted heap block) and
// `fsh_array` layouts with checked size arithmetic, zero NULL memcpy/memcmp/memchr UB,
// and heap-allocated NUL-terminated C string copies.
import { CASEMAP, CASEMAP_UNICODE } from "../../casemap.fsh";

export { CASEMAP_UNICODE };

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_panic(message: Ptr<u8>): void;
declare function fsh_rt_str_retain(s: MutPtr<u8>): void;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;
declare function fsh_rt_array_alloc(bytes: i64): MutPtr<u8>;
declare function fsh_rt_array_reserve(a: MutPtr<u8>, size: i64): void;
declare function memcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;
declare function memmove(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;
declare function memcmp(a: Ptr<u8>, b: Ptr<u8>, n: usize): i32;
declare function memchr(s: Ptr<u8>, c: i32, n: usize): Ptr<u8>;
declare function memset(dst: MutPtr<u8>, c: i32, n: usize): MutPtr<u8>;
declare function strlen(s: Ptr<u8>): usize;
declare function malloc(size: usize): MutPtr<u8>;
declare function realloc(ptr: MutPtr<u8>, size: usize): MutPtr<u8>;
declare function free(ptr: MutPtr<u8>): void;

// Maximum signed 64-bit integer value (2^63 - 1).
export const I64_MAX: i64 = 9223372036854775807;

// Maximum byte length allowed for repeated or padded strings (2^40).
export const FSH_MAX_BYTES: i64 = 1099511627776;

// Breadcrumb stride in UTF-16 code units.
export const FSH_STRIDE: i64 = 64;

// NUL-terminated panic messages stored without heap allocation.
const OVERFLOW_MSG: FixedArray<u8, 19> = [
  99, 97, 112, 97, 99, 105, 116, 121, 32, 111, 118, 101, 114, 102, 108, 111,
  119, 10, 0,
];

const INVALID_LEN_MSG: FixedArray<u8, 23> = [
  105, 110, 118, 97, 108, 105, 100, 32, 115, 116, 114, 105, 110, 103, 32, 108,
  101, 110, 103, 116, 104, 10, 0,
];

const INVALID_CP_MSG: FixedArray<u8, 20> = [
  105, 110, 118, 97, 108, 105, 100, 32, 99, 111, 100, 101, 32, 112, 111, 105,
  110, 116, 10, 0,
];

// C-compatible layout matching `struct fsh_str` in src/runtime/prelude.c.
@c
export class FshStr {
  count: i64 = 0;
  length: i64 = 0;
  bytes: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  base: MutPtr<u8> = unsafe { nullPtr<u8>() };
  units: i64 = -1;
  crumbs: MutPtr<i64> = unsafe { nullPtr<i64>() };
  capacity: i64 = 0;
}

// C-compatible layout matching `struct fsh_array`.
@c
export class FshArrayHeader {
  data: MutPtr<u8> = unsafe { nullPtr<u8>() };
  length: i64 = 0;
  capacity: i64 = 0;
}

// C-compatible layout matching `fsh_joining` in src/runtime/strings.c.
@c
class FshJoining {
  parts: MutPtr<MutPtr<u8>> = unsafe { nullPtr<MutPtr<u8>>() };
  count: i64 = 0;
  capacity: i64 = 0;
}

// View of an opened `fsh_str*` (pointing either into the heap block or a caller-owned stack buffer).
type OpenedStr = {
  ptr: Ptr<u8>;
  length: i64;
  isSmall: boolean;
};

// Target-accurate layout sizes and offsets for FshStr and FshArrayHeader.
export function strSmallMax(): i64 {
  return (sizeOf<MutPtr<u8>>() as i64) - 1;
}

export function strHeaderSize(): i64 {
  return sizeOf<FshStr>() as i64;
}

function ptrWidth(): i64 {
  return sizeOf<MutPtr<u8>>() as i64;
}

function strOffCount(): i64 {
  return 0;
}

function strOffLength(): i64 {
  return 8;
}

function strOffBytes(): i64 {
  return 16;
}

function strOffBase(): i64 {
  return 16 + ptrWidth();
}

function strOffUnits(): i64 {
  return 16 + ptrWidth() * 2;
}

function strOffCrumbs(): i64 {
  return 24 + ptrWidth() * 2;
}

function strOffCapacity(): i64 {
  return (sizeOf<FshStr>() as i64) - 8;
}

function arrOffLength(): i64 {
  return (sizeOf<FshArrayHeader>() as i64) - 16;
}

function arrOffCapacity(): i64 {
  return (sizeOf<FshArrayHeader>() as i64) - 8;
}

// Checked non-negative addition: returns undefined on negative operands or i64 overflow.
export function checkedAddSize(a: i64, b: i64): i64 | undefined {
  if (a < 0 || b < 0) return undefined;
  if (a > I64_MAX - b) return undefined;
  return a + b;
}

// Checked non-negative subtraction: returns undefined on negative operands or underflow.
export function checkedSubSize(a: i64, b: i64): i64 | undefined {
  if (a < 0 || b < 0 || b > a) return undefined;
  return a - b;
}

// Checked non-negative multiplication: returns undefined on negative operands or i64 overflow.
export function checkedMulSize(a: i64, b: i64): i64 | undefined {
  if (a < 0 || b < 0) return undefined;
  if (a === 0 || b === 0) return 0;
  if (a > I64_MAX / b) return undefined;
  return a * b;
}

function panicOverflow(): void {
  const msg = OVERFLOW_MSG;
  unsafe {
    fsh_rt_panic(ptrOf(msg[0]));
  }
}

function panicInvalidLength(at: Ptr<u8>): void {
  if (!unsafe { at.isNull() }) {
    unsafe {
      fsh_rt_panic(at);
    }
    return;
  }
  const msg = INVALID_LEN_MSG;
  unsafe {
    fsh_rt_panic(ptrOf(msg[0]));
  }
}

function panicInvalidCodePoint(where: Ptr<u8>): void {
  if (!unsafe { where.isNull() }) {
    unsafe {
      fsh_rt_panic(where);
    }
    return;
  }
  const msg = INVALID_CP_MSG;
  unsafe {
    fsh_rt_panic(ptrOf(msg[0]));
  }
}

function safeMemcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: i64): void {
  if (n > 0) {
    unsafe {
      memcpy(dst, src, n as usize);
    }
  }
}

function safeMemmove(dst: MutPtr<u8>, src: Ptr<u8>, n: i64): void {
  if (n > 0) {
    unsafe {
      memmove(dst, src, n as usize);
    }
  }
}

function safeMemcmp(a: Ptr<u8>, b: Ptr<u8>, n: i64): i32 {
  if (n <= 0) return 0;
  return unsafe { memcmp(a, b, n as usize) };
}

// Reinterprets a `fsh_str*` pointer value as its raw integer word.
export function strPtrWord(s: Ptr<u8>): u64 {
  const p = s;
  if (sizeOf<Ptr<u8>>() === 4) {
    return unsafe { (ptrOf(p) as Ptr<u32>).read() } as u64;
  }
  return unsafe { (ptrOf(p) as Ptr<u64>).read() };
}

// Reinterprets a raw tagged integer word as a `fsh_str*`.
export function wordToStrPtr(w: u64): MutPtr<u8> {
  if (sizeOf<MutPtr<u8>>() === 4) {
    const w32 = w as u32;
    return unsafe { (ptrOf(w32) as Ptr<MutPtr<u8>>).read() };
  }
  const w64 = w;
  return unsafe { (ptrOf(w64) as Ptr<MutPtr<u8>>).read() };
}

// Returns true when `s` is an inline tagged small string (low bit set).
export function strIsSmall(s: Ptr<u8>): boolean {
  return (strPtrWord(s) & 1) !== 0;
}

// Builds a tagged small string from `length` bytes (0 <= length <= strSmallMax()).
export function strSmallOf(bytes: Ptr<u8>, length: i64): MutPtr<u8> {
  let w: u64 = 1 | ((length as u64) << 1);
  for (let i: i64 = 0; i < length; i++) {
    const b = unsafe { bytes.offset(i).read() } as u64;
    w = w | (b << (8 * ((i as u64) + 1)));
  }
  return wordToStrPtr(w);
}

// Returns the empty small string (tagged word 0x1).
export function strEmpty(): MutPtr<u8> {
  return wordToStrPtr(1);
}

// Field accessors for heap-backed `fsh_str` blocks.
function strReadCount(s: Ptr<u8>): i64 {
  return unsafe { (s.offset(strOffCount()) as Ptr<i64>).read() };
}

function strWriteCount(s: MutPtr<u8>, v: i64): void {
  unsafe {
    (s.offset(strOffCount()) as MutPtr<i64>).write(v);
  }
}

function strReadLength(s: Ptr<u8>): i64 {
  return unsafe { (s.offset(strOffLength()) as Ptr<i64>).read() };
}

function strWriteLength(s: MutPtr<u8>, v: i64): void {
  unsafe {
    (s.offset(strOffLength()) as MutPtr<i64>).write(v);
  }
}

function strReadBytes(s: Ptr<u8>): Ptr<u8> {
  return unsafe { (s.offset(strOffBytes()) as Ptr<Ptr<u8>>).read() };
}

function strWriteBytes(s: MutPtr<u8>, p: Ptr<u8>): void {
  unsafe {
    (s.offset(strOffBytes()) as MutPtr<Ptr<u8>>).write(p);
  }
}

function strReadBase(s: Ptr<u8>): MutPtr<u8> {
  return unsafe { (s.offset(strOffBase()) as Ptr<MutPtr<u8>>).read() };
}

function strWriteBase(s: MutPtr<u8>, p: MutPtr<u8>): void {
  unsafe {
    (s.offset(strOffBase()) as MutPtr<MutPtr<u8>>).write(p);
  }
}

function strReadUnits(s: Ptr<u8>): i64 {
  return unsafe { (s.offset(strOffUnits()) as Ptr<i64>).read() };
}

function strWriteUnits(s: MutPtr<u8>, v: i64): void {
  unsafe {
    (s.offset(strOffUnits()) as MutPtr<i64>).write(v);
  }
}

function strReadCrumbs(s: Ptr<u8>): MutPtr<i64> {
  return unsafe { (s.offset(strOffCrumbs()) as Ptr<MutPtr<i64>>).read() };
}

function strWriteCrumbs(s: MutPtr<u8>, p: MutPtr<i64>): void {
  unsafe {
    (s.offset(strOffCrumbs()) as MutPtr<MutPtr<i64>>).write(p);
  }
}

function strReadCapacity(s: Ptr<u8>): i64 {
  return unsafe { (s.offset(strOffCapacity()) as Ptr<i64>).read() };
}

function strWriteCapacity(s: MutPtr<u8>, v: i64): void {
  unsafe {
    (s.offset(strOffCapacity()) as MutPtr<i64>).write(v);
  }
}

function strOwnPtr(s: MutPtr<u8>): MutPtr<u8> {
  return unsafe { s.offset(strHeaderSize()) };
}

// Returns the byte length of any `fsh_str*` (small, heap, or null).
export function strByteLen(s: Ptr<u8>): i64 {
  if (unsafe { s.isNull() }) return 0;
  const w = strPtrWord(s);
  if ((w & 1) !== 0) return ((w >> 1) & 7) as i64;
  return strReadLength(s);
}

// Unpacks a small string's bytes into a caller-owned 8-byte buffer.
function unpackSmall(w: u64, len: i64, buf: MutPtr<u8>): void {
  for (let i: i64 = 0; i < len; i++) {
    const b = ((w >> (8 * ((i as u64) + 1))) & 0xff) as u8;
    unsafe {
      buf.offset(i).write(b);
    }
  }
}

// Opens any `fsh_str*` into a pointer + byte length view backed either by the heap block or
// by `smallBuf` on the caller's stack frame.
function openStr(s: Ptr<u8>, smallBuf: MutPtr<u8>): OpenedStr {
  if (unsafe { s.isNull() }) {
    return {
      ptr: unsafe { nullPtr<u8>() as Ptr<u8> },
      length: 0,
      isSmall: false,
    };
  }
  const w = strPtrWord(s);
  if ((w & 1) !== 0) {
    const len = ((w >> 1) & 7) as i64;
    unpackSmall(w, len, smallBuf);
    return {
      ptr: unsafe { smallBuf as Ptr<u8> },
      length: len,
      isSmall: true,
    };
  }
  return {
    ptr: strReadBytes(s),
    length: strReadLength(s),
    isSmall: false,
  };
}

// Allocates a new refcounted heap `fsh_str` with room for `length` owned bytes.
export function strNew(length: i64): MutPtr<u8> {
  const total = checkedAddSize(length, strHeaderSize());
  if (total === undefined) {
    panicOverflow();
    return strEmpty();
  }
  const s = unsafe { fsh_rt_alloc(total!) };
  strWriteCount(s, 1);
  strWriteLength(s, length);
  strWriteBytes(s, unsafe { strOwnPtr(s) as Ptr<u8> });
  strWriteBase(s, unsafe { nullPtr<u8>() });
  strWriteUnits(s, -1);
  strWriteCrumbs(s, unsafe { nullPtr<i64>() });
  strWriteCapacity(s, length);
  return s;
}

// Creates a `fsh_str*` from `length` bytes: small when <= strSmallMax(), else heap-allocated.
export function strOf(bytes: Ptr<u8>, length: i64): MutPtr<u8> {
  if (length < 0) {
    panicOverflow();
    return strEmpty();
  }
  if (length === 0) return strEmpty();
  if (length <= strSmallMax()) return strSmallOf(bytes, length);
  const s = strNew(length);
  safeMemcpy(strOwnPtr(s), bytes, length);
  return s;
}

// Finalizes a newly filled heap block, shrinking it to a small string if short enough.
export function strDone(s: MutPtr<u8>): MutPtr<u8> {
  const len = strReadLength(unsafe { s as Ptr<u8> });
  if (len > strSmallMax()) return s;
  const small = strSmallOf(strReadBytes(unsafe { s as Ptr<u8> }), len);
  unsafe {
    fsh_rt_free(s);
  }
  return small;
}

// Creates a `fsh_str*` from a Fish byte array.
export function strFromBytes(bytes: Ref<u8[]>): MutPtr<u8> {
  const n = bytes.length as i64;
  if (n === 0) return strEmpty();
  return strOf(unsafe { ptrOf(bytes[0]) }, n);
}

// Reads a `fsh_str*` into a Fish byte array (WTF-8 bytes).
export function strToBytes(s: Ptr<u8>): u8[] {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(s, unsafe { mutPtrOf(smallBuf[0]) });
  let out: u8[] = [];
  for (let i: i64 = 0; i < view.length; i++) {
    out.push(unsafe { view.ptr.offset(i).read() });
  }
  return out;
}

// WTF-8 lone surrogate helpers:
// High surrogate (U+D800..U+DBFF): ED A0..AF 80..BF
// Low surrogate  (U+DC00..U+DFFF): ED B0..BF 80..BF
function isHighAt(p: Ptr<u8>, off: i64): boolean {
  const b0 = unsafe { p.offset(off).read() };
  if (b0 !== 0xed) return false;
  const b1 = unsafe { p.offset(off + 1).read() };
  return b1 >= 0xa0 && b1 <= 0xaf;
}

function isLowAt(p: Ptr<u8>, off: i64): boolean {
  const b0 = unsafe { p.offset(off).read() };
  if (b0 !== 0xed) return false;
  const b1 = unsafe { p.offset(off + 1).read() };
  return b1 >= 0xb0 && b1 <= 0xbf;
}

function decodeThree(p: Ptr<u8>, off: i64): u32 {
  const b0 = unsafe { p.offset(off).read() } as u32;
  const b1 = unsafe { p.offset(off + 1).read() } as u32;
  const b2 = unsafe { p.offset(off + 2).read() } as u32;
  return ((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f);
}

// Writes one UTF-16 unit (0..0xFFFF) as 1..3 bytes of WTF-8, returning bytes written.
function putUnit(out: MutPtr<u8>, u: u32): i64 {
  if (u < 0x80) {
    unsafe {
      out.offset(0).write(u as u8);
    }
    return 1;
  }
  if (u < 0x800) {
    unsafe {
      out.offset(0).write((0xc0 | (u >> 6)) as u8);
      out.offset(1).write((0x80 | (u & 0x3f)) as u8);
    }
    return 2;
  }
  unsafe {
    out.offset(0).write((0xe0 | (u >> 12)) as u8);
    out.offset(1).write((0x80 | ((u >> 6) & 0x3f)) as u8);
    out.offset(2).write((0x80 | (u & 0x3f)) as u8);
  }
  return 3;
}

// Writes one Unicode scalar or lone surrogate (0..0x10FFFF) as 1..4 bytes of WTF-8.
function putPoint(out: MutPtr<u8>, c: u32): i64 {
  if (c < 0x10000) return putUnit(out, c);
  unsafe {
    out.offset(0).write((0xf0 | (c >> 18)) as u8);
    out.offset(1).write((0x80 | ((c >> 12) & 0x3f)) as u8);
    out.offset(2).write((0x80 | ((c >> 6) & 0x3f)) as u8);
    out.offset(3).write((0x80 | (c & 0x3f)) as u8);
  }
  return 4;
}

// Mutable cursor for stepping through WTF-8 bytes one UTF-16 code unit at a time.
type Utf16Cursor = {
  at: i64;
  half: i32;
};

// Reads the UTF-16 unit at `cur.at`, advancing `cur` past it.
function nextUtf16(p: Ptr<u8>, cur: Mut<Utf16Cursor>): u32 {
  const off = cur.at;
  const c = unsafe { p.offset(off).read() } as u32;
  if (c < 0x80) {
    cur.at = off + 1;
    return c;
  }
  if (c < 0xe0) {
    const b1 = unsafe { p.offset(off + 1).read() } as u32;
    cur.at = off + 2;
    return ((c & 0x1f) << 6) | (b1 & 0x3f);
  }
  if (c < 0xf0) {
    cur.at = off + 3;
    return decodeThree(p, off);
  }
  const b1 = unsafe { p.offset(off + 1).read() } as u32;
  const b2 = unsafe { p.offset(off + 2).read() } as u32;
  const b3 = unsafe { p.offset(off + 3).read() } as u32;
  const code =
    ((c & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
  if (cur.half === 0) {
    cur.half = 1;
    return 0xd800 + ((code - 0x10000) >> 10);
  }
  cur.half = 0;
  cur.at = off + 4;
  return 0xdc00 + ((code - 0x10000) & 0x3ff);
}

// Synchronizes lazy metadata publication (cached UTF-16 unit counts and breadcrumbs) on shared
// heap `fsh_str` blocks across threads.
const STR_META_LOCK: Lock<i32> = new Lock<i32>(0);

// Known UTF-16 unit count without scanning, or -1 if uncached on a heap block.
function knownUnits(s: Ptr<u8>): i64 {
  if (strIsSmall(s)) return strUnits(unsafe { s as MutPtr<u8> });
  if (unsafe { s.isNull() }) return 0;
  return STR_META_LOCK.update((_) => strReadUnits(s));
}

// UTF-16 unit length, cached on heap blocks.
export function strUnits(s: MutPtr<u8>): i64 {
  if (unsafe { s.isNull() }) return 0;
  const sp = unsafe { s as Ptr<u8> };
  const w = strPtrWord(sp);
  if ((w & 1) !== 0) {
    const len = ((w >> 1) & 7) as i64;
    if ((w & 0x8080808080808000) === 0) return len;
    let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
    unpackSmall(w, len, unsafe { mutPtrOf(smallBuf[0]) });
    const p = unsafe { ptrOf(smallBuf[0]) };
    let cur: Utf16Cursor = { at: 0, half: 0 };
    let n: i64 = 0;
    while (cur.at < len) {
      nextUtf16(p, cur);
      n += 1;
    }
    return n;
  }
  const known = STR_META_LOCK.update((_) => strReadUnits(sp));
  if (known >= 0) return known;
  const len = strReadLength(sp);
  const p = strReadBytes(sp);
  let cur: Utf16Cursor = { at: 0, half: 0 };
  let n: i64 = 0;
  while (cur.at < len) {
    nextUtf16(p, cur);
    n += 1;
  }
  STR_META_LOCK.update((_) => {
    strWriteUnits(s, n);
  });
  return n;
}

// Builds breadcrumbs for every FSH_STRIDE-th UTF-16 unit on a heap block.
function ensureCrumbs(s: MutPtr<u8>, units: i64): MutPtr<i64> {
  const sp = unsafe { s as Ptr<u8> };
  const existing = STR_META_LOCK.update((_) => strReadCrumbs(sp));
  if (!unsafe { existing.isNull() }) return existing;
  if (strReadCount(sp) < 0 || units <= FSH_STRIDE) {
    return unsafe { nullPtr<i64>() };
  }
  const slots = units / FSH_STRIDE + 1;
  const bytes = checkedMulSize(slots, 8);
  if (bytes === undefined) {
    panicOverflow();
    return unsafe { nullPtr<i64>() };
  }
  const crumbs = unsafe { fsh_rt_alloc(bytes!) as MutPtr<i64> };
  const p = strReadBytes(sp);
  let cur: Utf16Cursor = { at: 0, half: 0 };
  for (let unit: i64 = 0; unit < units; unit++) {
    if (unit % FSH_STRIDE === 0) {
      unsafe {
        crumbs.offset(unit / FSH_STRIDE).write(cur.at * 2 + (cur.half as i64));
      }
    }
    nextUtf16(p, cur);
  }
  const winner = STR_META_LOCK.update((_) => {
    const curCrumbs = strReadCrumbs(sp);
    if (!unsafe { curCrumbs.isNull() }) return curCrumbs;
    strWriteCrumbs(s, crumbs);
    return crumbs;
  });
  if (
    strPtrWord(unsafe { winner as Ptr<u8> }) !==
    strPtrWord(unsafe { crumbs as Ptr<u8> })
  ) {
    unsafe {
      fsh_rt_free(crumbs as MutPtr<u8>);
    }
  }
  return winner;
}

// Seeks to UTF-16 unit `i` inside `s`, returning the byte offset and whether it is the second
// half of a surrogate pair.
function seekUnit(s: MutPtr<u8>, i: i64, out: Mut<Utf16Cursor>): void {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  out.at = 0;
  out.half = 0;
  const units = strUnits(s);
  if (units === view.length) {
    out.at = i;
    return;
  }
  if (i >= units) {
    out.at = view.length;
    return;
  }
  let unit: i64 = 0;
  if (!view.isSmall) {
    const crumbs = ensureCrumbs(s, units);
    if (!unsafe { crumbs.isNull() }) {
      const idx = i / FSH_STRIDE;
      const crumb = unsafe { crumbs.offset(idx).read() };
      out.at = crumb / 2;
      out.half = (crumb % 2) as i32;
      unit = idx * FSH_STRIDE;
    }
  }
  while (unit < i) {
    nextUtf16(view.ptr, out);
    unit += 1;
  }
}

// Code point iterator: returns the WTF-8 code point at `*at` and advances `*at`, or null at end.
export function strNext(s: MutPtr<u8>, at: MutPtr<i64>): MutPtr<u8> {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const pos = unsafe { at.read() };
  if (pos < 0 || pos >= view.length) return unsafe { nullPtr<u8>() };
  const lead = unsafe { view.ptr.offset(pos).read() };
  let step: i64 = lead < 0x80 ? 1 : lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;
  if (pos + step > view.length) step = view.length - pos;
  unsafe {
    at.write(pos + step);
  }
  return strOf(unsafe { view.ptr.offset(pos) }, step);
}

// Joins `n` strings, merging adjacent lone high + low surrogates into a 4-byte UTF-8 sequence.
export function strJoin(parts: Ptr<MutPtr<u8>>, n: i64): MutPtr<u8> {
  if (n <= 0 || unsafe { parts.isNull() }) return strEmpty();
  let totalLen: i64 = 0;
  let units: i64 = 0;
  for (let i: i64 = 0; i < n; i++) {
    const part = unsafe { parts.offset(i).read() };
    const nextLen = checkedAddSize(
      totalLen,
      strByteLen(unsafe { part as Ptr<u8> }),
    );
    if (nextLen === undefined) {
      panicOverflow();
      return strEmpty();
    }
    totalLen = nextLen!;
    const known = knownUnits(unsafe { part as Ptr<u8> });
    units = units < 0 || known < 0 ? -1 : units + known;
  }
  let smallOut: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const isSmallOut = totalLen <= strSmallMax();
  const heapStr = isSmallOut ? unsafe { nullPtr<u8>() } : strNew(totalLen);
  const outBase = isSmallOut
    ? unsafe { mutPtrOf(smallOut[0]) }
    : strOwnPtr(heapStr);
  let outPos: i64 = 0;
  let partBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  for (let i: i64 = 0; i < n; i++) {
    const part = unsafe { parts.offset(i).read() };
    const view = openStr(
      unsafe { part as Ptr<u8> },
      unsafe { mutPtrOf(partBuf[0]) },
    );
    let fromOff: i64 = 0;
    let size = view.length;
    if (
      size >= 3 &&
      outPos >= 3 &&
      isHighAt(unsafe { outBase as Ptr<u8> }, outPos - 3) &&
      isLowAt(view.ptr, 0)
    ) {
      const high = decodeThree(unsafe { outBase as Ptr<u8> }, outPos - 3);
      const low = decodeThree(view.ptr, 0);
      const code = 0x10000 + ((high - 0xd800) << 10) + (low - 0xdc00);
      outPos -= 3;
      outPos += putPoint(unsafe { outBase.offset(outPos) }, code);
      fromOff = 3;
      size -= 3;
    }
    if (size > 0) {
      safeMemcpy(
        unsafe { outBase.offset(outPos) },
        unsafe { view.ptr.offset(fromOff) },
        size,
      );
      outPos += size;
    }
  }
  if (isSmallOut) {
    return strSmallOf(unsafe { ptrOf(smallOut[0]) }, outPos);
  }
  strWriteLength(heapStr, outPos);
  strWriteUnits(heapStr, units);
  return strDone(heapStr);
}

// Concatenates two strings.
export function strConcat(a: MutPtr<u8>, b: MutPtr<u8>): MutPtr<u8> {
  let pair: FixedArray<MutPtr<u8>, 2> = [a, b];
  return strJoin(unsafe { ptrOf(pair[0]) }, 2);
}

// Appends `b` to `*slot` in place when `*slot` is uniquely owned and has no surrogate seam.
export function strAppend(
  slot: MutPtr<MutPtr<u8>>,
  read: MutPtr<u8>,
  b: MutPtr<u8>,
): void {
  const a = unsafe { slot.read() };
  if (!unsafe { read.isNull() }) {
    if (
      strPtrWord(unsafe { read as Ptr<u8> }) !==
      strPtrWord(unsafe { a as Ptr<u8> })
    ) {
      const joined = strConcat(read, b);
      unsafe {
        slot.write(joined);
        fsh_rt_str_release(read);
        fsh_rt_str_release(a);
      }
      return;
    }
    unsafe {
      fsh_rt_str_release(read);
    }
  }
  const bUnits = knownUnits(unsafe { b as Ptr<u8> });
  let bBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const bView = openStr(unsafe { b as Ptr<u8> }, unsafe { mutPtrOf(bBuf[0]) });
  const size = bView.length;
  const ap = unsafe { a as Ptr<u8> };
  const unique =
    !unsafe { a.isNull() } &&
    !strIsSmall(ap) &&
    unsafe { strReadBase(ap).isNull() } &&
    strReadCount(ap) === 1;
  const length = unique ? strReadLength(ap) : 0;
  const pair =
    unique &&
    size >= 3 &&
    length >= 3 &&
    isHighAt(unsafe { strOwnPtr(a) as Ptr<u8> }, length - 3) &&
    isLowAt(bView.ptr, 0);
  const need = unique ? checkedAddSize(length, size) : undefined;
  if (!unique || pair || need === undefined) {
    const joined = strConcat(a, b);
    unsafe {
      slot.write(joined);
      fsh_rt_str_release(a);
    }
    return;
  }
  const aUnits = strReadUnits(ap);
  const nextUnits = aUnits < 0 || bUnits < 0 ? -1 : aUnits + bUnits;
  const cap = strReadCapacity(ap);
  if (need! > cap) {
    let grownCap = need!;
    if (length > need! / 2) {
      const doubled = checkedMulSize(length, 2);
      if (doubled !== undefined) grownCap = doubled!;
    }
    const grown = strNew(grownCap);
    safeMemcpy(strOwnPtr(grown), unsafe { strOwnPtr(a) as Ptr<u8> }, length);
    safeMemcpy(unsafe { strOwnPtr(grown).offset(length) }, bView.ptr, size);
    strWriteLength(grown, need!);
    strWriteUnits(grown, nextUnits);
    unsafe {
      fsh_rt_str_release(a);
      slot.write(grown);
    }
    return;
  }
  // `b` may alias `a` itself; memmove is safe even if regions overlap.
  safeMemmove(unsafe { strOwnPtr(a).offset(length) }, bView.ptr, size);
  strWriteLength(a, need!);
  strWriteUnits(a, nextUnits);
  const crumbs = strReadCrumbs(ap);
  if (!unsafe { crumbs.isNull() }) {
    unsafe {
      fsh_rt_free(crumbs as MutPtr<u8>);
    }
    strWriteCrumbs(a, unsafe { nullPtr<i64>() });
  }
}

// Incremental string builder for Array.prototype.join.
export function joinStart(): MutPtr<u8> {
  const sz = sizeOf<FshJoining>() as i64;
  const p = unsafe { fsh_rt_alloc(sz) };
  unsafe {
    memset(p, 0, sz as usize);
  }
  return p;
}

export function joinPush(j: MutPtr<u8>, s: MutPtr<u8>): void {
  const ptrSize = sizeOf<MutPtr<u8>>() as i64;
  const countOff = (sizeOf<FshJoining>() as i64) - 16;
  const capOff = (sizeOf<FshJoining>() as i64) - 8;
  let parts = unsafe { (j as MutPtr<MutPtr<MutPtr<u8>>>).read() };
  const count = unsafe { (j.offset(countOff) as Ptr<i64>).read() };
  let cap = unsafe { (j.offset(capOff) as Ptr<i64>).read() };
  if (count === cap) {
    const nextCap = cap > 0 ? checkedMulSize(cap, 2) : 8;
    if (nextCap === undefined) {
      panicOverflow();
      return;
    }
    const allocBytes = checkedMulSize(nextCap!, ptrSize);
    if (allocBytes === undefined) {
      panicOverflow();
      return;
    }
    const nextParts = unsafe {
      fsh_rt_alloc(allocBytes!) as MutPtr<MutPtr<u8>>
    };
    if (count > 0) {
      safeMemcpy(
        unsafe { nextParts as MutPtr<u8> },
        unsafe { parts as Ptr<u8> },
        count * ptrSize,
      );
    }
    if (!unsafe { parts.isNull() }) {
      unsafe {
        fsh_rt_free(parts as MutPtr<u8>);
      }
    }
    parts = nextParts;
    cap = nextCap!;
    unsafe {
      (j as MutPtr<MutPtr<MutPtr<u8>>>).write(parts);
      (j.offset(capOff) as MutPtr<i64>).write(cap);
    }
  }
  unsafe {
    fsh_rt_str_retain(s);
    parts.offset(count).write(s);
    (j.offset(countOff) as MutPtr<i64>).write(count + 1);
  }
}

export function joinEnd(j: MutPtr<u8>): MutPtr<u8> {
  const countOff = (sizeOf<FshJoining>() as i64) - 16;
  const parts = unsafe { (j as Ptr<MutPtr<MutPtr<u8>>>).read() };
  const count = unsafe { (j.offset(countOff) as Ptr<i64>).read() };
  const joined = strJoin(unsafe { parts as Ptr<MutPtr<u8>> }, count);
  for (let i: i64 = 0; i < count; i++) {
    unsafe {
      fsh_rt_str_release(parts.offset(i).read());
    }
  }
  if (!unsafe { parts.isNull() }) {
    unsafe {
      fsh_rt_free(parts as MutPtr<u8>);
    }
  }
  unsafe {
    fsh_rt_free(j);
  }
  return joined;
}

// Returns the UTF-16 code unit at index `i`.
export function strUnit(s: MutPtr<u8>, i: i64): u16 {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  let cur: Utf16Cursor = { at: 0, half: 0 };
  seekUnit(s, i, cur);
  return nextUtf16(view.ptr, cur) as u16;
}

// Returns the one-unit string at UTF-16 index `i`.
export function strAt(s: MutPtr<u8>, i: i64): MutPtr<u8> {
  const u = strUnit(s, i) as u32;
  let buf: FixedArray<u8, 4> = [0, 0, 0, 0];
  const n = putUnit(unsafe { mutPtrOf(buf[0]) }, u);
  return strOf(unsafe { ptrOf(buf[0]) }, n);
}

// `s.at(i)`: negative `i` counts from the end; returns null if out of bounds.
export function strAtOrNull(s: MutPtr<u8>, i: i64): MutPtr<u8> {
  const n = strUnits(s);
  const idx = i < 0 ? i + n : i;
  if (idx < 0 || idx >= n) return unsafe { nullPtr<u8>() };
  return strAt(s, idx);
}

// `s.charAt(i)`: returns empty string if out of bounds.
export function strCharAt(s: MutPtr<u8>, i: i64): MutPtr<u8> {
  const n = strUnits(s);
  if (i < 0 || i >= n) return strEmpty();
  return strAt(s, i);
}

// `s.codePointAt(i)`: returns the code point at UTF-16 index `i`, or -1 if out of bounds.
export function strCodePointAt(s: MutPtr<u8>, i: i64): i64 {
  const n = strUnits(s);
  if (i < 0 || i >= n) return -1;
  const high = strUnit(s, i) as u32;
  if (high < 0xd800 || high > 0xdbff || i + 1 >= n) return high as i64;
  const low = strUnit(s, i + 1) as u32;
  if (low < 0xdc00 || low > 0xdfff) return high as i64;
  return (0x10000 + ((high - 0xd800) << 10) + (low - 0xdc00)) as i64;
}

// True if `s` contains any 3-byte WTF-8 lone surrogate (ED A0..BF xx).
function hasLoneSurrogate(s: Ptr<u8>): boolean {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(s, unsafe { mutPtrOf(smallBuf[0]) });
  for (let i: i64 = 0; i + 1 < view.length; i++) {
    if (
      unsafe { view.ptr.offset(i).read() } === 0xed &&
      unsafe { view.ptr.offset(i + 1).read() } >= 0xa0
    ) {
      return true;
    }
  }
  return false;
}

// Extracts all UTF-16 units of `s` into a Fish array.
function toUtf16Array(s: MutPtr<u8>): u16[] {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  let out: u16[] = [];
  let cur: Utf16Cursor = { at: 0, half: 0 };
  while (cur.at < view.length) {
    out.push(nextUtf16(view.ptr, cur) as u16);
  }
  return out;
}

function clampI64(i: i64, n: i64): i64 {
  return i < 0 ? 0 : i > n ? n : i;
}

function findUnits(s: MutPtr<u8>, needle: MutPtr<u8>, from: i64): i64 {
  const a = toUtf16Array(s);
  const b = toUtf16Array(needle);
  const n = a.length as i64;
  const m = b.length as i64;
  for (let i: i64 = from; i + m <= n; i++) {
    let matched = true;
    for (let j: i64 = 0; j < m; j++) {
      if (a[(i + j) as usize]! !== b[j as usize]!) {
        matched = false;
        break;
      }
    }
    if (matched) return i;
  }
  return -1;
}

// `s.indexOf(needle, from)` in UTF-16 code units.
export function strIndexOf(s: MutPtr<u8>, needle: MutPtr<u8>, from: i64): i64 {
  let sBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  let nBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const sView = openStr(unsafe { s as Ptr<u8> }, unsafe { mutPtrOf(sBuf[0]) });
  const nView = openStr(
    unsafe { needle as Ptr<u8> },
    unsafe { mutPtrOf(nBuf[0]) },
  );
  const n = strUnits(s);
  const startUnit = clampI64(from, n);
  if (nView.length === 0) return startUnit;
  if (hasLoneSurrogate(unsafe { needle as Ptr<u8> })) {
    return findUnits(s, needle, startUnit);
  }
  let cur: Utf16Cursor = { at: 0, half: 0 };
  seekUnit(s, startUnit, cur);
  let startByte = cur.at;
  let unit = startUnit;
  if (cur.half !== 0) {
    startByte += 4;
    unit += 1;
  }
  const firstByte = unsafe { nView.ptr.offset(0).read() } as i32;
  let at = startByte;
  while (at + nView.length <= sView.length) {
    const scanLen = sView.length - nView.length + 1 - at;
    if (scanLen <= 0) break;
    const hit = unsafe {
      memchr(sView.ptr.offset(at), firstByte, scanLen as usize)
    };
    if (unsafe { hit.isNull() }) break;
    const hitOff = (strPtrWord(hit) - strPtrWord(sView.ptr)) as i64;
    at = hitOff;
    if (
      safeMemcmp(unsafe { sView.ptr.offset(at) }, nView.ptr, nView.length) === 0
    ) {
      if (n === sView.length) return at;
      let walk: Utf16Cursor = { at: startByte, half: 0 };
      while (walk.at < at) {
        nextUtf16(sView.ptr, walk);
        unit += 1;
      }
      return unit;
    }
    at += 1;
  }
  return -1;
}

// `s.lastIndexOf(needle, from)` in UTF-16 code units.
export function strLastIndexOf(
  s: MutPtr<u8>,
  needle: MutPtr<u8>,
  from: i64,
): i64 {
  let sBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  let nBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const sView = openStr(unsafe { s as Ptr<u8> }, unsafe { mutPtrOf(sBuf[0]) });
  const nView = openStr(
    unsafe { needle as Ptr<u8> },
    unsafe { mutPtrOf(nBuf[0]) },
  );
  const n = strUnits(s);
  const m = strUnits(needle);
  let pos = clampI64(from, n);
  if (m > n) return -1;
  if (pos > n - m) pos = n - m;
  if (nView.length === 0) return pos;
  if (!hasLoneSurrogate(unsafe { needle as Ptr<u8> })) {
    let cur: Utf16Cursor = { at: 0, half: 0 };
    seekUnit(s, pos, cur);
    let at = cur.at;
    while (at >= 0) {
      if (
        at < sView.length &&
        (unsafe { sView.ptr.offset(at).read() } & 0xc0) === 0x80
      ) {
        at -= 1;
        continue;
      }
      if (
        at + nView.length <= sView.length &&
        safeMemcmp(unsafe { sView.ptr.offset(at) }, nView.ptr, nView.length) ===
          0
      ) {
        if (n === sView.length) return at;
        let walk: Utf16Cursor = { at: 0, half: 0 };
        let unit: i64 = 0;
        while (walk.at < at) {
          nextUtf16(sView.ptr, walk);
          unit += 1;
        }
        return unit;
      }
      at -= 1;
    }
    return -1;
  }
  const a = toUtf16Array(s);
  const b = toUtf16Array(needle);
  for (let i: i64 = pos; i >= 0; i--) {
    let matched = true;
    for (let j: i64 = 0; j < m; j++) {
      if (a[(i + j) as usize]! !== b[j as usize]!) {
        matched = false;
        break;
      }
    }
    if (matched) return i;
  }
  return -1;
}

// `s.startsWith(needle, position)` returning 1 or 0.
export function strStartsWith(
  s: MutPtr<u8>,
  needle: MutPtr<u8>,
  position: i64,
): i32 {
  let sBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  let nBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const sView = openStr(unsafe { s as Ptr<u8> }, unsafe { mutPtrOf(sBuf[0]) });
  const nView = openStr(
    unsafe { needle as Ptr<u8> },
    unsafe { mutPtrOf(nBuf[0]) },
  );
  const n = strUnits(s);
  const m = strUnits(needle);
  const pos = clampI64(position, n);
  if (m === 0) return 1;
  if (pos + m > n) return 0;
  if (hasLoneSurrogate(unsafe { needle as Ptr<u8> })) {
    return findUnits(s, needle, pos) === pos ? 1 : 0;
  }
  let cur: Utf16Cursor = { at: 0, half: 0 };
  seekUnit(s, pos, cur);
  if (cur.half !== 0 || cur.at + nView.length > sView.length) return 0;
  return safeMemcmp(
    unsafe { sView.ptr.offset(cur.at) },
    nView.ptr,
    nView.length,
  ) === 0
    ? 1
    : 0;
}

// `s.endsWith(needle, end)` returning 1 or 0.
export function strEndsWith(s: MutPtr<u8>, needle: MutPtr<u8>, end: i64): i32 {
  let sBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  let nBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const sView = openStr(unsafe { s as Ptr<u8> }, unsafe { mutPtrOf(sBuf[0]) });
  const nView = openStr(
    unsafe { needle as Ptr<u8> },
    unsafe { mutPtrOf(nBuf[0]) },
  );
  const n = strUnits(s);
  const m = strUnits(needle);
  const endPos = clampI64(end, n);
  if (m === 0) return 1;
  if (endPos - m < 0) return 0;
  if (hasLoneSurrogate(unsafe { needle as Ptr<u8> })) {
    return findUnits(s, needle, endPos - m) === endPos - m ? 1 : 0;
  }
  let cur: Utf16Cursor = { at: 0, half: 0 };
  seekUnit(s, endPos, cur);
  if (cur.half !== 0 || cur.at - nView.length < 0) return 0;
  return safeMemcmp(
    unsafe { sView.ptr.offset(cur.at - nView.length) },
    nView.ptr,
    nView.length,
  ) === 0
    ? 1
    : 0;
}

// Shares byte range [a, b) of `s`, or compacts when small or slicing a small part of a large heap parent.
function shareRange(s: MutPtr<u8>, a: i64, b: i64): MutPtr<u8> {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const len = b - a;
  if (len <= 0) return strEmpty();
  if (len <= strSmallMax()) {
    return strSmallOf(unsafe { view.ptr.offset(a) }, len);
  }
  const sp = unsafe { s as Ptr<u8> };
  const sBase = strReadBase(sp);
  const base = unsafe { sBase.isNull() } ? s : sBase;
  const bp = unsafe { base as Ptr<u8> };
  const baseCount = strReadCount(bp);
  const baseLen = strReadLength(bp);
  if (baseCount >= 0 && baseLen > 1024 && len <= baseLen / 4) {
    return strOf(unsafe { view.ptr.offset(a) }, len);
  }
  const slice = unsafe { fsh_rt_alloc(strHeaderSize()) };
  strWriteCount(slice, 1);
  strWriteLength(slice, len);
  strWriteBytes(slice, unsafe { view.ptr.offset(a) });
  strWriteBase(slice, base);
  unsafe {
    fsh_rt_str_retain(base);
  }
  strWriteUnits(slice, -1);
  strWriteCrumbs(slice, unsafe { nullPtr<i64>() });
  strWriteCapacity(slice, 0);
  return slice;
}

// Substring by UTF-16 unit range [from, to) with 0 <= from <= to <= units.
export function strSub(s: MutPtr<u8>, from: i64, to: i64): MutPtr<u8> {
  if (from >= to) return strEmpty();
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  let startCur: Utf16Cursor = { at: 0, half: 0 };
  let endCur: Utf16Cursor = { at: 0, half: 0 };
  seekUnit(s, from, startCur);
  seekUnit(s, to, endCur);
  let slice: MutPtr<u8>;
  if (startCur.half === 0 && endCur.half === 0) {
    slice = shareRange(s, startCur.at, endCur.at);
  } else {
    const startByte = startCur.half !== 0 ? startCur.at + 4 : startCur.at;
    const midLen = endCur.at > startByte ? endCur.at - startByte : 0;
    const bufLen = checkedAddSize(midLen, 6);
    if (bufLen === undefined) {
      panicOverflow();
      return strEmpty();
    }
    const built = strNew(bufLen!);
    const out = strOwnPtr(built);
    let outPos: i64 = 0;
    if (startCur.half !== 0) {
      let c1: Utf16Cursor = { at: startCur.at, half: 1 };
      outPos += putUnit(unsafe { out.offset(outPos) }, nextUtf16(view.ptr, c1));
    }
    if (midLen > 0) {
      safeMemcpy(
        unsafe { out.offset(outPos) },
        unsafe { view.ptr.offset(startByte) },
        midLen,
      );
      outPos += midLen;
    }
    if (endCur.half !== 0) {
      let c2: Utf16Cursor = { at: endCur.at, half: 0 };
      outPos += putUnit(unsafe { out.offset(outPos) }, nextUtf16(view.ptr, c2));
    }
    strWriteLength(built, outPos);
    slice = strDone(built);
  }
  if (!strIsSmall(unsafe { slice as Ptr<u8> })) {
    strWriteUnits(slice, to - from);
  }
  return slice;
}

// `s.slice(start, end)` with JavaScript clamping and negative-index semantics.
export function strSlice(
  s: MutPtr<u8>,
  start: i64,
  end: i64,
  ended: i32,
): MutPtr<u8> {
  const n = strUnits(s);
  const rawEnd = ended !== 0 ? end : n;
  const a = start < 0 ? (start + n < 0 ? 0 : start + n) : start > n ? n : start;
  const b =
    rawEnd < 0 ? (rawEnd + n < 0 ? 0 : rawEnd + n) : rawEnd > n ? n : rawEnd;
  return strSub(s, a, a < b ? b : a);
}

// `s.substring(start, end)` with JavaScript clamping and swap semantics.
export function strSubstring(
  s: MutPtr<u8>,
  start: i64,
  end: i64,
  ended: i32,
): MutPtr<u8> {
  const n = strUnits(s);
  const rawEnd = ended !== 0 ? end : n;
  const a = clampI64(start, n);
  const b = clampI64(rawEnd, n);
  return a < b ? strSub(s, a, b) : strSub(s, b, a);
}

// JavaScript whitespace and line terminators removed by trim.
function isJsSpace(c: u32): boolean {
  return (
    (c >= 0x09 && c <= 0x0d) ||
    c === 0x20 ||
    c === 0xa0 ||
    c === 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) ||
    c === 0x2028 ||
    c === 0x2029 ||
    c === 0x202f ||
    c === 0x205f ||
    c === 0x3000 ||
    c === 0xfeff
  );
}

// `s.trim()` (sides=3), `trimStart()` (sides=1), `trimEnd()` (sides=2).
export function strTrim(s: MutPtr<u8>, sides: i32): MutPtr<u8> {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  let a: i64 = 0;
  let b = view.length;
  while ((sides & 1) !== 0 && a < b) {
    let cur: Utf16Cursor = { at: a, half: 0 };
    const u = nextUtf16(view.ptr, cur);
    if (!isJsSpace(u) || cur.half !== 0) break;
    a = cur.at;
  }
  while ((sides & 2) !== 0 && b > a) {
    let start = b - 1;
    while (
      start > a &&
      (unsafe { view.ptr.offset(start).read() } & 0xc0) === 0x80
    ) {
      start -= 1;
    }
    let cur: Utf16Cursor = { at: start, half: 0 };
    const u = nextUtf16(view.ptr, cur);
    if (!isJsSpace(u) || cur.half !== 0) break;
    b = start;
  }
  return shareRange(s, a, b);
}

// Joins owned parts and releases each part afterward.
function joinAndReleaseParts(parts: Mut<MutPtr<u8>[]>): MutPtr<u8> {
  const n = parts.length as i64;
  const joined = n === 0 ? strEmpty() : strJoin(unsafe { ptrOf(parts[0]) }, n);
  for (let i: usize = 0; i < parts.length; i++) {
    unsafe {
      fsh_rt_str_release(parts[i]!);
    }
  }
  return joined;
}

// Appends JavaScript replacement pattern expansions (`$$`, `$&`, `` $` ``, `$'`) to `parts`.
function appendReplacement(
  parts: Mut<MutPtr<u8>[]>,
  s: MutPtr<u8>,
  replacement: MutPtr<u8>,
  at: i64,
  end: i64,
  n: i64,
): void {
  let rBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const rView = openStr(
    unsafe { replacement as Ptr<u8> },
    unsafe { mutPtrOf(rBuf[0]) },
  );
  let from: i64 = 0;
  let i: i64 = 0;
  while (i + 1 < rView.length) {
    const b0 = unsafe { rView.ptr.offset(i).read() };
    const b1 = unsafe { rView.ptr.offset(i + 1).read() };
    if (b0 !== 36 || (b1 !== 36 && b1 !== 38 && b1 !== 96 && b1 !== 39)) {
      i += 1;
      continue;
    }
    parts.push(shareRange(replacement, from, b1 === 36 ? i + 1 : i));
    if (b1 === 38) {
      parts.push(strSub(s, at, end));
    } else if (b1 === 96) {
      parts.push(strSub(s, 0, at));
    } else if (b1 === 39) {
      parts.push(strSub(s, end, n));
    }
    from = i + 2;
    i += 2;
  }
  parts.push(shareRange(replacement, from, rView.length));
}

// `s.replace(pattern, replacement)` (first match).
export function strReplace(
  s: MutPtr<u8>,
  pattern: MutPtr<u8>,
  replacement: MutPtr<u8>,
): MutPtr<u8> {
  const at = strIndexOf(s, pattern, 0);
  if (at < 0) {
    unsafe {
      fsh_rt_str_retain(s);
    }
    return s;
  }
  const n = strUnits(s);
  const end = at + strUnits(pattern);
  let parts: MutPtr<u8>[] = [];
  parts.push(strSub(s, 0, at));
  appendReplacement(parts, s, replacement, at, end, n);
  parts.push(strSub(s, end, n));
  return joinAndReleaseParts(parts);
}

// `s.replaceAll(pattern, replacement)` (non-overlapping left-to-right).
export function strReplaceAll(
  s: MutPtr<u8>,
  pattern: MutPtr<u8>,
  replacement: MutPtr<u8>,
): MutPtr<u8> {
  const n = strUnits(s);
  const m = strUnits(pattern);
  let parts: MutPtr<u8>[] = [];
  let last: i64 = 0;
  if (m > 0 && hasLoneSurrogate(unsafe { pattern as Ptr<u8> })) {
    const a = toUtf16Array(s);
    const b = toUtf16Array(pattern);
    let i: i64 = 0;
    while (i + m <= n) {
      let matched = true;
      for (let j: i64 = 0; j < m; j++) {
        if (a[(i + j) as usize]! !== b[j as usize]!) {
          matched = false;
          break;
        }
      }
      if (matched) {
        parts.push(strSub(s, last, i));
        appendReplacement(parts, s, replacement, i, i + m, n);
        i += m;
        last = i;
      } else {
        i += 1;
      }
    }
  } else {
    let at = strIndexOf(s, pattern, 0);
    while (at >= 0 && at <= n) {
      parts.push(strSub(s, last, at));
      appendReplacement(parts, s, replacement, at, at + m, n);
      last = at + m;
      if (m === 0 && at === n) break;
      at = strIndexOf(s, pattern, m === 0 ? at + 1 : at + m);
    }
  }
  parts.push(strSub(s, last, n));
  return joinAndReleaseParts(parts);
}

// `s.split(separator, limit)` writing `fsh_str*` elements into `out` (`fsh_array*`).
export function strSplit(
  out: MutPtr<u8>,
  s: MutPtr<u8>,
  separator: MutPtr<u8>,
  limit: i64,
): void {
  const lenOff = arrOffLength();
  const capOff = arrOffCapacity();
  unsafe {
    (out as MutPtr<MutPtr<u8>>).write(nullPtr<u8>());
    (out.offset(lenOff) as MutPtr<i64>).write(0);
    (out.offset(capOff) as MutPtr<i64>).write(0);
  }
  const most = ((limit as u64) & 0xffffffff) as i64;
  if (most === 0) return;
  const elemSize = sizeOf<MutPtr<u8>>() as i64;
  const pushStr = (item: MutPtr<u8>): void => {
    unsafe {
      fsh_rt_array_reserve(out, elemSize);
      const data = (out as Ptr<MutPtr<u8>>).read() as MutPtr<MutPtr<u8>>;
      const curLen = (out.offset(lenOff) as Ptr<i64>).read();
      data.offset(curLen).write(item);
      (out.offset(lenOff) as MutPtr<i64>).write(curLen + 1);
    }
  };
  const n = strUnits(s);
  if (unsafe { separator.isNull() }) {
    unsafe {
      fsh_rt_str_retain(s);
    }
    pushStr(s);
    return;
  }
  const m = strUnits(separator);
  if (m === 0) {
    for (let i: i64 = 0; i < n; i++) {
      const curLen = unsafe { (out.offset(lenOff) as Ptr<i64>).read() };
      if (curLen >= most) break;
      pushStr(strSub(s, i, i + 1));
    }
    return;
  }
  let from: i64 = 0;
  if (hasLoneSurrogate(unsafe { separator as Ptr<u8> })) {
    const a = toUtf16Array(s);
    const b = toUtf16Array(separator);
    let i: i64 = 0;
    while (i + m <= n) {
      const curLen = unsafe { (out.offset(lenOff) as Ptr<i64>).read() };
      if (curLen >= most) break;
      let matched = true;
      for (let j: i64 = 0; j < m; j++) {
        if (a[(i + j) as usize]! !== b[j as usize]!) {
          matched = false;
          break;
        }
      }
      if (!matched) {
        i += 1;
        continue;
      }
      pushStr(strSub(s, from, i));
      i += m;
      from = i;
    }
  } else {
    while (true) {
      const curLen = unsafe { (out.offset(lenOff) as Ptr<i64>).read() };
      if (curLen >= most) break;
      const at = strIndexOf(s, separator, from);
      if (at < 0) break;
      pushStr(strSub(s, from, at));
      from = at + m;
    }
  }
  const finalLen = unsafe { (out.offset(lenOff) as Ptr<i64>).read() };
  if (finalLen < most) {
    pushStr(strSub(s, from, n));
  }
}

// Encodes code points as WTF-8, merging adjacent high + low surrogate pairs.
function fromPointsRaw(points: Ptr<u32>, n: i64): MutPtr<u8> {
  if (n <= 0 || unsafe { points.isNull() }) return strEmpty();
  let byteLen: i64 = 0;
  let units: i64 = 0;
  let i: i64 = 0;
  while (i < n) {
    let c = unsafe { points.offset(i).read() };
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < n) {
      const next = unsafe { points.offset(i + 1).read() };
      if (next >= 0xdc00 && next <= 0xdfff) {
        c = 0x10000 + ((c - 0xd800) << 10) + (next - 0xdc00);
        i += 1;
      }
    }
    units += c >= 0x10000 ? 2 : 1;
    const step: i64 = c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
    const nextByteLen = checkedAddSize(byteLen, step);
    if (nextByteLen === undefined) {
      panicOverflow();
      return strEmpty();
    }
    byteLen = nextByteLen!;
    i += 1;
  }
  const s = strNew(byteLen);
  const out = strOwnPtr(s);
  let outPos: i64 = 0;
  i = 0;
  while (i < n) {
    let c = unsafe { points.offset(i).read() };
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < n) {
      const next = unsafe { points.offset(i + 1).read() };
      if (next >= 0xdc00 && next <= 0xdfff) {
        c = 0x10000 + ((c - 0xd800) << 10) + (next - 0xdc00);
        i += 1;
      }
    }
    outPos += putPoint(unsafe { out.offset(outPos) }, c);
    i += 1;
  }
  strWriteLength(s, outPos);
  strWriteUnits(s, units);
  return strDone(s);
}

// `String.fromCharCode` over UTF-16 units.
export function strFromUnits(units: Ptr<u16>, n: i64): MutPtr<u8> {
  if (n <= 0 || unsafe { units.isNull() }) return strEmpty();
  let pts: u32[] = [];
  for (let i: i64 = 0; i < n; i++) {
    pts.push(unsafe { units.offset(i).read() } as u32);
  }
  return fromPointsRaw(unsafe { ptrOf(pts[0]) }, n);
}

// `String.fromCodePoint` over Unicode scalar values (panics if > 0x10FFFF).
export function strFromPoints(
  points: Ptr<u32>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8> {
  if (n <= 0 || unsafe { points.isNull() }) return strEmpty();
  for (let i: i64 = 0; i < n; i++) {
    if (unsafe { points.offset(i).read() } > 0x10ffff) {
      panicInvalidCodePoint(where);
      return strEmpty();
    }
  }
  return fromPointsRaw(points, n);
}

// `s.repeat(count)`.
export function strRepeat(s: MutPtr<u8>, count: i64, at: Ptr<u8>): MutPtr<u8> {
  if (count < 0) {
    panicInvalidLength(at);
    return strEmpty();
  }
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  if (count === 0 || view.length === 0) return strEmpty();
  if (count > FSH_MAX_BYTES / view.length) {
    panicInvalidLength(at);
    return strEmpty();
  }
  if (
    view.length >= 6 &&
    isHighAt(view.ptr, view.length - 3) &&
    isLowAt(view.ptr, 0)
  ) {
    let parts: MutPtr<u8>[] = [];
    for (let i: i64 = 0; i < count; i++) {
      unsafe {
        fsh_rt_str_retain(s);
      }
      parts.push(s);
    }
    return joinAndReleaseParts(parts);
  }
  const totalBytes = checkedMulSize(view.length, count);
  if (totalBytes === undefined) {
    panicInvalidLength(at);
    return strEmpty();
  }
  const result = strNew(totalBytes!);
  const out = strOwnPtr(result);
  for (let i: i64 = 0; i < count; i++) {
    safeMemcpy(unsafe { out.offset(i * view.length) }, view.ptr, view.length);
  }
  const known = knownUnits(unsafe { s as Ptr<u8> });
  strWriteUnits(result, known >= 0 ? known * count : -1);
  return strDone(result);
}

// `s.padStart(length, fill)` (`start !== 0`) or `s.padEnd(length, fill)`.
export function strPad(
  s: MutPtr<u8>,
  length: i64,
  fill: MutPtr<u8>,
  start: i32,
  at: Ptr<u8>,
): MutPtr<u8> {
  const n = strUnits(s);
  const spaceByte: u8 = 32;
  const hasFill = !unsafe { fill.isNull() };
  const space = hasFill
    ? unsafe { nullPtr<u8>() }
    : strOf(unsafe { ptrOf(spaceByte) }, 1);
  const actualFill = hasFill ? fill : space;
  const m = strUnits(actualFill);
  const fillBytes = strByteLen(unsafe { actualFill as Ptr<u8> });
  if (
    m > 0 &&
    (length < 0 ||
      (length > n &&
        fillBytes > 0 &&
        (length - n) / m > FSH_MAX_BYTES / fillBytes))
  ) {
    if (!hasFill) {
      unsafe {
        fsh_rt_str_release(space);
      }
    }
    panicInvalidLength(at);
    return strEmpty();
  }
  if (length <= n || m === 0) {
    if (!hasFill) {
      unsafe {
        fsh_rt_str_release(space);
      }
    }
    unsafe {
      fsh_rt_str_retain(s);
    }
    return s;
  }
  const missing = length - n;
  unsafe {
    fsh_rt_str_retain(s);
  }
  const body = strRepeat(actualFill, missing / m, at);
  const rest = strSub(actualFill, 0, missing % m);
  let parts: MutPtr<u8>[] = start !== 0 ? [body, rest, s] : [s, body, rest];
  const result = joinAndReleaseParts(parts);
  if (!hasFill) {
    unsafe {
      fsh_rt_str_release(space);
    }
  }
  return result;
}

// Value comparison by UTF-16 code units (-1, 0, 1).
export function strCompare(a: MutPtr<u8>, b: MutPtr<u8>): i32 {
  const ap = unsafe { a as Ptr<u8> };
  const bp = unsafe { b as Ptr<u8> };
  if (strPtrWord(ap) === strPtrWord(bp)) return 0;
  let aBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  let bBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const aView = openStr(ap, unsafe { mutPtrOf(aBuf[0]) });
  const bView = openStr(bp, unsafe { mutPtrOf(bBuf[0]) });
  const minLen = aView.length < bView.length ? aView.length : bView.length;
  let i: i64 = 0;
  while (
    i < minLen &&
    unsafe { aView.ptr.offset(i).read() } ===
      unsafe { bView.ptr.offset(i).read() }
  ) {
    i += 1;
  }
  while (
    i > 0 &&
    i < minLen &&
    (unsafe { aView.ptr.offset(i).read() } & 0xc0) === 0x80
  ) {
    i -= 1;
  }
  let x: Utf16Cursor = { at: i, half: 0 };
  let y: Utf16Cursor = { at: i, half: 0 };
  while (x.at < aView.length && y.at < bView.length) {
    const u = nextUtf16(aView.ptr, x);
    const v = nextUtf16(bView.ptr, y);
    if (u !== v) return u < v ? -1 : 1;
  }
  if (x.at < aView.length) return 1;
  if (y.at < bView.length) return -1;
  return 0;
}

// Fast value equality for two `fsh_str*` values.
export function strEquals(a: MutPtr<u8>, b: MutPtr<u8>): boolean {
  const ap = unsafe { a as Ptr<u8> };
  const bp = unsafe { b as Ptr<u8> };
  if (strPtrWord(ap) === strPtrWord(bp)) return true;
  if (strIsSmall(ap) || strIsSmall(bp)) return false;
  const lenA = strByteLen(ap);
  const lenB = strByteLen(bp);
  if (lenA !== lenB) return false;
  if (lenA === 0) return true;
  return safeMemcmp(strReadBytes(ap), strReadBytes(bp), lenA) === 0;
}

// FNV-1a 32-bit hash over the first 16 UTF-16 code units from `seed` (matching `fsh_rt_str_hash`).
export function strHash(s: MutPtr<u8>, seed: u32): u32 {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  let h: u32 = 2166136261 ^ seed;
  let cur: Utf16Cursor = { at: 0, half: 0 };
  let count: i32 = 0;
  while (count < 16 && cur.at < view.length) {
    const u = nextUtf16(view.ptr, cur);
    h = ((((h ^ u) as u64) * 16777619) & 0xffffffff) as u32;
    count += 1;
  }
  return h;
}

// 64-bit FNV-1a hash over raw bytes.
export function fnv1a64Bytes(p: Ptr<u8>, len: i64): u64 {
  let h: u64 = 14695981039346656037;
  for (let i: i64 = 0; i < len; i++) {
    const b = unsafe { p.offset(i).read() } as u64;
    h = ((((h ^ b) as u128) * 1099511628211) & 0xffffffffffffffff) as u64;
  }
  return h;
}

// Wyhash 64-bit mixing step using 128-bit product.
function wymix(a: u64, b: u64): u64 {
  const prod = (a as u128) * (b as u128);
  const lo = (prod & 0xffffffffffffffff) as u64;
  const hi = (prod >> 64) as u64;
  return lo ^ hi;
}

function readLeU32(p: Ptr<u8>, off: i64): u64 {
  const b0 = unsafe { p.offset(off).read() } as u64;
  const b1 = unsafe { p.offset(off + 1).read() } as u64;
  const b2 = unsafe { p.offset(off + 2).read() } as u64;
  const b3 = unsafe { p.offset(off + 3).read() } as u64;
  return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

function readLeU64(p: Ptr<u8>, off: i64): u64 {
  return readLeU32(p, off) | (readLeU32(p, off + 4) << 32);
}

// Deterministic 64-bit Wyhash over a `fsh_str*`'s WTF-8 bytes.
export function strHashWyhash(s: MutPtr<u8>, seed: u64): u64 {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const s0: u64 = 0xa0761d6478bd642f;
  const s1: u64 = 0xe7037ed1a0b428db;
  const s2: u64 = 0x8ebc6af09c88c6e3;
  const s3: u64 = 0x589965cc75374cc3;
  let h = seed ^ wymix(seed ^ s0, s1);
  const len = view.length;
  let a: u64 = 0;
  let b: u64 = 0;
  if (len <= 16) {
    if (len >= 4) {
      const k = ((len >> 3) << 2) as i64;
      a = (readLeU32(view.ptr, 0) << 32) | readLeU32(view.ptr, k);
      b =
        (readLeU32(view.ptr, len - 4) << 32) | readLeU32(view.ptr, len - 4 - k);
    } else if (len > 0) {
      const x0 = unsafe { view.ptr.offset(0).read() } as u64;
      const x1 = unsafe { view.ptr.offset(len >> 1).read() } as u64;
      const x2 = unsafe { view.ptr.offset(len - 1).read() } as u64;
      a = (x0 << 16) | (x1 << 8) | x2;
      b = 0;
    }
  } else {
    let i = len;
    let off: i64 = 0;
    while (i > 16) {
      h = wymix(
        readLeU64(view.ptr, off) ^ s1,
        readLeU64(view.ptr, off + 8) ^ h,
      );
      off += 16;
      i -= 16;
    }
    a = readLeU64(view.ptr, len - 16);
    b = readLeU64(view.ptr, len - 8);
  }
  a ^= s1;
  b ^= h;
  return wymix(a ^ s0 ^ (len as u64), b ^ s1 ^ s2 ^ s3);
}

// Heap-allocated NUL-terminated copy of `s`'s bytes (freed with `fsh_rt_free`); returns null
// if `s` contains an interior NUL byte. Never returns a pointer to stack memory.
export function strCString(s: MutPtr<u8>): MutPtr<u8> {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  if (view.length > 0) {
    const nul = unsafe { memchr(view.ptr, 0, view.length as usize) };
    if (!unsafe { nul.isNull() }) return unsafe { nullPtr<u8>() };
  }
  const allocLen = checkedAddSize(view.length, 1);
  if (allocLen === undefined) {
    panicOverflow();
    return unsafe { nullPtr<u8>() };
  }
  const out = unsafe { fsh_rt_alloc(allocLen!) };
  safeMemcpy(out, view.ptr, view.length);
  unsafe {
    out.offset(view.length).write(0);
  }
  return out;
}

// Decodes `n` bytes of UTF-8 as WHATWG TextDecoder does, replacing invalid sequences with U+FFFD.
export function strFromUtf8(p: Ptr<u8>, n: i64): MutPtr<u8> {
  if (n <= 0 || unsafe { p.isNull() }) return strEmpty();
  let outLen: i64 = 0;
  let valid = true;
  let i: i64 = 0;
  while (i < n) {
    const b = unsafe { p.offset(i).read() };
    if (b < 0x80) {
      const next = checkedAddSize(outLen, 1);
      if (next === undefined) {
        panicOverflow();
        return strEmpty();
      }
      outLen = next!;
      i += 1;
      continue;
    }
    const need: i64 =
      b >= 0xc2 && b <= 0xdf
        ? 1
        : b >= 0xe0 && b <= 0xef
          ? 2
          : b >= 0xf0 && b <= 0xf4
            ? 3
            : -1;
    const low: u8 = b === 0xe0 ? 0xa0 : b === 0xf0 ? 0x90 : 0x80;
    const high: u8 = b === 0xed ? 0x9f : b === 0xf4 ? 0x8f : 0xbf;
    let k: i64 = 1;
    while (need > 0 && k <= need && i + k < n) {
      const c = unsafe { p.offset(i + k).read() };
      const lo = k === 1 ? low : 0x80;
      const hi = k === 1 ? high : 0xbf;
      if (c < lo || c > hi) break;
      k += 1;
    }
    if (need > 0 && k > need) {
      const next = checkedAddSize(outLen, need + 1);
      if (next === undefined) {
        panicOverflow();
        return strEmpty();
      }
      outLen = next!;
      i += need + 1;
    } else {
      valid = false;
      const next = checkedAddSize(outLen, 3);
      if (next === undefined) {
        panicOverflow();
        return strEmpty();
      }
      outLen = next!;
      i += need < 0 ? 1 : k;
    }
  }
  if (valid) return strOf(p, n);
  const s = strNew(outLen);
  const out = strOwnPtr(s);
  let outPos: i64 = 0;
  i = 0;
  while (i < n) {
    const b = unsafe { p.offset(i).read() };
    const need: i64 =
      b < 0x80
        ? 0
        : b >= 0xc2 && b <= 0xdf
          ? 1
          : b >= 0xe0 && b <= 0xef
            ? 2
            : b >= 0xf0 && b <= 0xf4
              ? 3
              : -1;
    const low: u8 = b === 0xe0 ? 0xa0 : b === 0xf0 ? 0x90 : 0x80;
    const high: u8 = b === 0xed ? 0x9f : b === 0xf4 ? 0x8f : 0xbf;
    let k: i64 = 1;
    while (need > 0 && k <= need && i + k < n) {
      const c = unsafe { p.offset(i + k).read() };
      const lo = k === 1 ? low : 0x80;
      const hi = k === 1 ? high : 0xbf;
      if (c < lo || c > hi) break;
      k += 1;
    }
    if (need >= 0 && k > need) {
      safeMemcpy(
        unsafe { out.offset(outPos) },
        unsafe { p.offset(i) },
        need + 1,
      );
      outPos += need + 1;
      i += need + 1;
    } else {
      unsafe {
        out.offset(outPos).write(0xef);
        out.offset(outPos + 1).write(0xbf);
        out.offset(outPos + 2).write(0xbd);
      }
      outPos += 3;
      i += need < 0 ? 1 : k;
    }
  }
  strWriteLength(s, outPos);
  return strDone(s);
}

// Decodes a NUL-terminated C string as UTF-8.
export function strFromCString(c: Ptr<u8>): MutPtr<u8> {
  if (unsafe { c.isNull() }) return strEmpty();
  const len = unsafe { strlen(c) } as i64;
  return strFromUtf8(c, len);
}

// `new TextDecoder().decode(bytes)` with UTF-8 BOM stripping.
export function utf8Decode(bytesArr: MutPtr<u8>): MutPtr<u8> {
  const data = unsafe { (bytesArr as Ptr<Ptr<u8>>).read() };
  const len = unsafe { (bytesArr.offset(arrOffLength()) as Ptr<i64>).read() };
  if (len <= 0 || unsafe { data.isNull() }) return strEmpty();
  const bom =
    len >= 3 &&
    unsafe { data.offset(0).read() } === 0xef &&
    unsafe { data.offset(1).read() } === 0xbb &&
    unsafe { data.offset(2).read() } === 0xbf;
  const off: i64 = bom ? 3 : 0;
  return strFromUtf8(unsafe { data.offset(off) }, len - off);
}

// `new TextEncoder().encode(s)`: writes UTF-8 bytes into `out`, replacing lone surrogates with U+FFFD.
export function utf8Encode(out: MutPtr<u8>, s: MutPtr<u8>): void {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const buf = unsafe { fsh_rt_array_alloc(view.length) };
  unsafe {
    (out as MutPtr<MutPtr<u8>>).write(buf);
    (out.offset(arrOffLength()) as MutPtr<i64>).write(view.length);
    (out.offset(arrOffCapacity()) as MutPtr<i64>).write(view.length);
  }
  if (view.length <= 0) return;
  safeMemcpy(buf, view.ptr, view.length);
  let i: i64 = 0;
  while (i + 2 < view.length) {
    if (
      unsafe { buf.offset(i).read() } === 0xed &&
      unsafe { buf.offset(i + 1).read() } >= 0xa0
    ) {
      unsafe {
        buf.offset(i).write(0xef);
        buf.offset(i + 1).write(0xbf);
        buf.offset(i + 2).write(0xbd);
      }
      i += 3;
      continue;
    }
    i += 1;
  }
}

// Decimal formatting for signed and unsigned 64-bit integers.
function formatDecimalToStr(v: u64, negative: boolean): MutPtr<u8> {
  let buf: FixedArray<u8, 24> = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ];
  let pos: i64 = 24;
  let cur = v;
  while (true) {
    pos -= 1;
    buf[pos as usize] = (48 + (cur % 10)) as u8;
    cur = cur / 10;
    if (cur === 0) break;
  }
  if (negative) {
    pos -= 1;
    buf[pos as usize] = 45;
  }
  return strOf(unsafe { ptrOf(buf[pos as usize]) }, 24 - pos);
}

export function strFromI64(v: i64): MutPtr<u8> {
  if (v < 0) {
    const mag = ((v ^ -1) as u64) + 1;
    return formatDecimalToStr(mag, true);
  }
  return formatDecimalToStr(v as u64, false);
}

export function strFromU64(v: u64): MutPtr<u8> {
  return formatDecimalToStr(v, false);
}

// Rust FFI string bridge helpers.
const EMPTY_CSTR_SENTINEL = lazy(() => {
  const p = unsafe { malloc(1) };
  if (!unsafe { p.isNull() }) {
    unsafe {
      p.write(0);
    }
  }
  return p;
});

export function rustStrBytes(s: MutPtr<u8>, length: MutPtr<i64>): Ptr<u8> {
  if (unsafe { s.isNull() }) {
    unsafe {
      length.write(0);
    }
    return unsafe { EMPTY_CSTR_SENTINEL as Ptr<u8> };
  }
  const sp = unsafe { s as Ptr<u8> };
  const len = strReadLength(sp);
  unsafe {
    length.write(len);
  }
  return strReadBytes(sp);
}

export function rustStr(bytes: Ptr<u8>, length: i64): MutPtr<u8> {
  return strOf(bytes, length);
}

// Shared `Dyn` reference-counted header (16 bytes preceding the value for alignment).
export function dynAlloc(size: i64): MutPtr<u8> {
  const total = checkedAddSize(size, 16);
  if (total === undefined) {
    panicOverflow();
    return unsafe { nullPtr<u8>() };
  }
  const raw = unsafe { fsh_rt_alloc(total!) };
  unsafe {
    (raw as MutPtr<i64>).write(1);
    return raw.offset(16);
  }
}

// Synchronizes `Dyn` reference-count updates across threads with acquire-release visibility.
const DYN_RC_LOCK: Lock<i32> = new Lock<i32>(0);

export function dynRetain(p: MutPtr<u8>): MutPtr<u8> {
  DYN_RC_LOCK.update((_) => {
    unsafe {
      const slot = p.offset(-16) as MutPtr<i64>;
      slot.write(slot.read() + 1);
    }
  });
  return p;
}

export function dynRelease(p: MutPtr<u8>): boolean {
  const next = DYN_RC_LOCK.update((_) => {
    let v: i64 = 0;
    unsafe {
      const slot = p.offset(-16) as MutPtr<i64>;
      v = slot.read() - 1;
      slot.write(v);
    }
    return v;
  });
  return next === 0;
}

export function dynFree(p: MutPtr<u8>): void {
  unsafe {
    fsh_rt_free(p.offset(-16));
  }
}

// Monotonic odd closure identity counter (starts at 1, steps by 2).
const FN_ID_COUNTER: Atomic<u64> = new Atomic(1 as u64);

export function fnNextId(): u64 {
  return FN_ID_COUNTER.add(2);
}

// Process-lifetime Symbol registry (backed by raw malloc/realloc so symbols do not trigger leak reports).
@c
class FshSymbolEntry {
  desc: MutPtr<u8> = unsafe { nullPtr<u8>() };
  len: i64 = 0;
  hasDesc: i32 = 0;
  isGlobal: i32 = 0;
}

type SymbolTableState = {
  entriesAddr: usize;
  count: i64;
  cap: i64;
  regSlotsAddr: usize;
  regCap: i64;
  regCount: i64;
};

const SYM_STATE: Lock<SymbolTableState> = new Lock<SymbolTableState>({
  entriesAddr: 0,
  count: 0,
  cap: 0,
  regSlotsAddr: 0,
  regCap: 0,
  regCount: 0,
});

function symEntriesPtr(addr: usize): MutPtr<u8> {
  return unsafe { addr as MutPtr<u8> };
}

function symRegSlotsPtr(addr: usize): MutPtr<i64> {
  return unsafe { addr as MutPtr<i64> };
}

function symEntrySize(): i64 {
  return sizeOf<FshSymbolEntry>() as i64;
}

function symOffLen(): i64 {
  return symEntrySize() - 16;
}

function symOffHasDesc(): i64 {
  return symEntrySize() - 8;
}

function symOffIsGlobal(): i64 {
  return symEntrySize() - 4;
}

function symEntryPtr(entries: MutPtr<u8>, idx: i64): MutPtr<u8> {
  return unsafe { entries.offset(idx * symEntrySize()) };
}

function symReadDesc(e: Ptr<u8>): MutPtr<u8> {
  return unsafe { (e as Ptr<MutPtr<u8>>).read() };
}

function symReadLen(e: Ptr<u8>): i64 {
  return unsafe { (e.offset(symOffLen()) as Ptr<i64>).read() };
}

function symReadHasDesc(e: Ptr<u8>): i32 {
  return unsafe { (e.offset(symOffHasDesc()) as Ptr<i32>).read() };
}

function symReadIsGlobal(e: Ptr<u8>): i32 {
  return unsafe { (e.offset(symOffIsGlobal()) as Ptr<i32>).read() };
}

function symAppendLocked(
  st: Mut<SymbolTableState>,
  desc: MutPtr<u8>,
  len: i64,
  hasDesc: i32,
  isGlobal: i32,
): i64 {
  if (st.count === st.cap) {
    const nextCap = st.cap > 0 ? st.cap * 2 : 32;
    const bytes = checkedMulSize(nextCap, symEntrySize());
    if (bytes === undefined) {
      panicOverflow();
      return 0;
    }
    const nextEntries = unsafe {
      realloc(symEntriesPtr(st.entriesAddr), bytes! as usize)
    };
    if (unsafe { nextEntries.isNull() }) {
      panicOverflow();
      return 0;
    }
    st.entriesAddr = unsafe { nextEntries as usize };
    st.cap = nextCap;
  }
  const idx = st.count;
  st.count += 1;
  const e = symEntryPtr(symEntriesPtr(st.entriesAddr), idx);
  unsafe {
    (e as MutPtr<MutPtr<u8>>).write(desc);
    (e.offset(symOffLen()) as MutPtr<i64>).write(len);
    (e.offset(symOffHasDesc()) as MutPtr<i32>).write(hasDesc);
    (e.offset(symOffIsGlobal()) as MutPtr<i32>).write(isGlobal);
  }
  return idx + 1;
}

function symRegGrowLocked(st: Mut<SymbolTableState>): void {
  const nextCap = st.regCap > 0 ? st.regCap * 2 : 32;
  const bytes = checkedMulSize(nextCap, 8);
  if (bytes === undefined) {
    panicOverflow();
    return;
  }
  const slots = unsafe { malloc(bytes! as usize) as MutPtr<i64> };
  if (unsafe { slots.isNull() }) {
    panicOverflow();
    return;
  }
  unsafe {
    memset(slots as MutPtr<u8>, 0, bytes! as usize);
  }
  const curEntries = symEntriesPtr(st.entriesAddr);
  const curRegSlots = symRegSlotsPtr(st.regSlotsAddr);
  const mask = (nextCap - 1) as u64;
  for (let i: i64 = 0; i < st.regCap; i++) {
    const id = unsafe { curRegSlots.offset(i).read() };
    if (id === 0) continue;
    const e = unsafe { symEntryPtr(curEntries, id - 1) as Ptr<u8> };
    const h = fnv1a64Bytes(unsafe { symReadDesc(e) as Ptr<u8> }, symReadLen(e));
    let slot = h & mask;
    while (unsafe { slots.offset(slot as i64).read() } !== 0) {
      slot = (slot + 1) & mask;
    }
    unsafe {
      slots.offset(slot as i64).write(id);
    }
  }
  if (!unsafe { curRegSlots.isNull() }) {
    unsafe {
      free(curRegSlots as MutPtr<u8>);
    }
  }
  st.regSlotsAddr = unsafe { slots as usize };
  st.regCap = nextCap;
}

export function symbolNew(hasDesc: i32, desc: MutPtr<u8>): i64 {
  let copy: MutPtr<u8> = unsafe { nullPtr<u8>() };
  let len: i64 = 0;
  let actualHas: i32 = 0;
  if (hasDesc !== 0 && !unsafe { desc.isNull() }) {
    let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
    const view = openStr(
      unsafe { desc as Ptr<u8> },
      unsafe { mutPtrOf(smallBuf[0]) },
    );
    len = view.length;
    const allocLen = checkedAddSize(len, 1);
    if (allocLen === undefined) {
      panicOverflow();
      return 0;
    }
    copy = unsafe { malloc(allocLen! as usize) };
    if (unsafe { copy.isNull() }) {
      panicOverflow();
      return 0;
    }
    safeMemcpy(copy, view.ptr, len);
    unsafe {
      copy.offset(len).write(0);
    }
    actualHas = 1;
  }
  return SYM_STATE.update((st) => symAppendLocked(st, copy, len, actualHas, 0));
}

export function symbolFor(key: MutPtr<u8>): i64 {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { key as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const hash = fnv1a64Bytes(view.ptr, view.length);
  const viewPtr = view.ptr;
  const viewLen = view.length;
  return SYM_STATE.update((st) => {
    if (st.regCap > 0) {
      const regSlots = symRegSlotsPtr(st.regSlotsAddr);
      const entries = symEntriesPtr(st.entriesAddr);
      const mask = (st.regCap - 1) as u64;
      let slot = hash & mask;
      while (true) {
        const id = unsafe { regSlots.offset(slot as i64).read() };
        if (id === 0) break;
        const e = unsafe { symEntryPtr(entries, id - 1) as Ptr<u8> };
        if (
          symReadLen(e) === viewLen &&
          (viewLen === 0 ||
            safeMemcmp(
              unsafe { symReadDesc(e) as Ptr<u8> },
              viewPtr,
              viewLen,
            ) === 0)
        ) {
          return id;
        }
        slot = (slot + 1) & mask;
      }
    }
    if ((st.regCount + 1) * 2 > st.regCap) symRegGrowLocked(st);
    const allocLen = checkedAddSize(viewLen, 1);
    if (allocLen === undefined) {
      panicOverflow();
      return 0;
    }
    const copy = unsafe { malloc(allocLen! as usize) };
    if (unsafe { copy.isNull() }) {
      panicOverflow();
      return 0;
    }
    safeMemcpy(copy, viewPtr, viewLen);
    unsafe {
      copy.offset(viewLen).write(0);
    }
    const id = symAppendLocked(st, copy, viewLen, 1, 1);
    const regSlots = symRegSlotsPtr(st.regSlotsAddr);
    const mask = (st.regCap - 1) as u64;
    let slot = hash & mask;
    while (unsafe { regSlots.offset(slot as i64).read() } !== 0) {
      slot = (slot + 1) & mask;
    }
    unsafe {
      regSlots.offset(slot as i64).write(id);
    }
    st.regCount += 1;
    return id;
  });
}

export function symbolDescription(id: i64): MutPtr<u8> {
  return SYM_STATE.update((st) => {
    if (id < 1 || id > st.count) return unsafe { nullPtr<u8>() };
    const e = unsafe { symEntryPtr(symEntriesPtr(st.entriesAddr), id - 1) as Ptr<u8> };
    if (symReadHasDesc(e) === 0) return unsafe { nullPtr<u8>() };
    return strOf(unsafe { symReadDesc(e) as Ptr<u8> }, symReadLen(e));
  });
}

export function symbolKeyFor(id: i64): MutPtr<u8> {
  return SYM_STATE.update((st) => {
    if (id < 1 || id > st.count) return unsafe { nullPtr<u8>() };
    const e = unsafe { symEntryPtr(symEntriesPtr(st.entriesAddr), id - 1) as Ptr<u8> };
    if (symReadIsGlobal(e) === 0) return unsafe { nullPtr<u8>() };
    return strOf(unsafe { symReadDesc(e) as Ptr<u8> }, symReadLen(e));
  });
}

export function symbolToString(id: i64): MutPtr<u8> {
  const symPrefix: FixedArray<u8, 8> = [83, 121, 109, 98, 111, 108, 40, 41];
  return SYM_STATE.update((st) => {
    if (id < 1 || id > st.count) {
      return strOf(unsafe { ptrOf(symPrefix[0]) }, 8);
    }
    const e = unsafe { symEntryPtr(symEntriesPtr(st.entriesAddr), id - 1) as Ptr<u8> };
    if (symReadHasDesc(e) === 0) {
      return strOf(unsafe { ptrOf(symPrefix[0]) }, 8);
    }
    const len = symReadLen(e);
    const total = checkedAddSize(len, 8);
    if (total === undefined) {
      panicOverflow();
      return strEmpty();
    }
    const out = strNew(total!);
    const dst = strOwnPtr(out);
    safeMemcpy(dst, unsafe { ptrOf(symPrefix[0]) }, 7);
    safeMemcpy(
      unsafe { dst.offset(7) },
      unsafe { symReadDesc(e) as Ptr<u8> },
      len,
    );
    unsafe {
      dst.offset(7 + len).write(41);
    }
    return strDone(out);
  });
}

// ============================================================================
// Unicode case mapping over src/casemap.fsh tables (matching src/runtime/casing.c)
// ============================================================================

type CaseMapTables = {
  upper: u32[];
  lower: u32[];
  upperSpecial: u32[];
  lowerSpecial: u32[];
  cased: u32[];
  caseIgnorable: u32[];
};

function hexDigit(b: u8): i32 {
  if (b >= 48 && b <= 57) return (b - 48) as i32;
  if (b >= 97 && b <= 102) return (b - 87) as i32;
  if (b >= 65 && b <= 70) return (b - 55) as i32;
  return -1;
}

// Parses one C array initializer (`= { ... };`) of 0x-prefixed hex u32 values starting at `startPos`.
function parseCaseHexArray(
  bytes: Ref<Buffer>,
  startPos: usize,
  out: Mut<u32[]>,
): usize {
  const n = bytes.length as usize;
  let i = startPos;
  while (i < n && bytes[i]! !== 61) i += 1;
  while (i < n && bytes[i]! !== 123) i += 1;
  if (i < n) i += 1;
  while (i < n) {
    const b = bytes[i]!;
    if (b === 59) return i + 1;
    if (
      b === 48 &&
      i + 1 < n &&
      (bytes[i + 1]! === 120 || bytes[i + 1]! === 88)
    ) {
      i += 2;
      let v: u32 = 0;
      while (i < n) {
        const d = hexDigit(bytes[i]!);
        if (d < 0) break;
        v = (v << 4) | (d as u32);
        i += 1;
      }
      out.push(v);
      continue;
    }
    i += 1;
  }
  return i;
}

function parseCaseMapTables(src: string): CaseMapTables {
  const bytes = Buffer.from(src, "utf8");
  let upper: u32[] = [];
  let lower: u32[] = [];
  let upperSpecial: u32[] = [];
  let lowerSpecial: u32[] = [];
  let cased: u32[] = [];
  let caseIgnorable: u32[] = [];
  let pos: usize = 0;
  pos = parseCaseHexArray(bytes, pos, upper);
  pos = parseCaseHexArray(bytes, pos, lower);
  pos = parseCaseHexArray(bytes, pos, upperSpecial);
  pos = parseCaseHexArray(bytes, pos, lowerSpecial);
  pos = parseCaseHexArray(bytes, pos, cased);
  parseCaseHexArray(bytes, pos, caseIgnorable);
  return { upper, lower, upperSpecial, lowerSpecial, cased, caseIgnorable };
}

const CASEMAP_DATA = lazy(() => parseCaseMapTables(CASEMAP));

// Binary search in a sorted 2-column exact table `[cp, mapped]`. Returns mapped or 0xFFFFFFFF.
function lookupSimpleCase(table: Ref<u32[]>, cp: u32): u32 {
  const count = (table.length / 2) as i64;
  let lo: i64 = 0;
  let hi: i64 = count - 1;
  while (lo <= hi) {
    const mid = (lo + hi) / 2;
    const base = (mid * 2) as usize;
    const key = table[base]!;
    if (key === cp) return table[base + 1]!;
    if (key < cp) {
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return 0xffffffff;
}

// Binary search in a sorted 4-column special table `[cp, c1, c2, c3]`. Returns row index or -1.
function lookupSpecialCase(table: Ref<u32[]>, cp: u32): i64 {
  const count = (table.length / 4) as i64;
  let lo: i64 = 0;
  let hi: i64 = count - 1;
  while (lo <= hi) {
    const mid = (lo + hi) / 2;
    const key = table[(mid * 4) as usize]!;
    if (key === cp) return mid;
    if (key < cp) {
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return -1;
}

// Binary search in a sorted 2-column inclusive range table `[lo, hi]`.
function inCaseRange(ranges: Ref<u32[]>, cp: u32): boolean {
  const count = (ranges.length / 2) as i64;
  let lo: i64 = 0;
  let hi: i64 = count - 1;
  while (lo <= hi) {
    const mid = (lo + hi) / 2;
    const base = (mid * 2) as usize;
    if (cp < ranges[base]!) {
      hi = mid - 1;
    } else if (cp > ranges[base + 1]!) {
      lo = mid + 1;
    } else {
      return true;
    }
  }
  return false;
}

// Whether Greek capital sigma (U+03A3) at `i` is in final position (maps to U+03C2).
function isFinalSigma(
  cps: Ref<u32[]>,
  i: i64,
  cased: Ref<u32[]>,
  ignorable: Ref<u32[]>,
): boolean {
  let j = i - 1;
  while (j >= 0 && inCaseRange(ignorable, cps[j as usize]!)) j -= 1;
  if (j < 0 || !inCaseRange(cased, cps[j as usize]!)) return false;
  const n = cps.length as i64;
  j = i + 1;
  while (j < n && inCaseRange(ignorable, cps[j as usize]!)) j += 1;
  return j >= n || !inCaseRange(cased, cps[j as usize]!);
}

// Decodes WTF-8 bytes into Unicode code points (lone surrogates preserved as themselves).
function decodeCodePoints(p: Ptr<u8>, len: i64): u32[] {
  let cps: u32[] = [];
  let at: i64 = 0;
  while (at < len) {
    let c = unsafe { p.offset(at).read() } as u32;
    if (c < 0x80) {
      at += 1;
    } else if (c < 0xe0) {
      const b1 = unsafe { p.offset(at + 1).read() } as u32;
      c = ((c & 0x1f) << 6) | (b1 & 0x3f);
      at += 2;
    } else if (c < 0xf0) {
      c = decodeThree(p, at);
      at += 3;
    } else {
      const b1 = unsafe { p.offset(at + 1).read() } as u32;
      const b2 = unsafe { p.offset(at + 2).read() } as u32;
      const b3 = unsafe { p.offset(at + 3).read() } as u32;
      c =
        ((c & 0x07) << 18) |
        ((b1 & 0x3f) << 12) |
        ((b2 & 0x3f) << 6) |
        (b3 & 0x3f);
      at += 4;
    }
    cps.push(c);
  }
  return cps;
}

// Unicode `toUpperCase` (`upper !== 0`) or `toLowerCase` (`upper === 0`) on a `fsh_str*`.
export function strCase(s: MutPtr<u8>, upper: i32): MutPtr<u8> {
  let smallBuf: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
  const view = openStr(
    unsafe { s as Ptr<u8> },
    unsafe { mutPtrOf(smallBuf[0]) },
  );
  const fromByte: u8 = upper !== 0 ? 97 : 65;
  let changes = false;
  let ascii: i64 = 0;
  while (ascii < view.length) {
    const b = unsafe { view.ptr.offset(ascii).read() };
    if (b >= 0x80) break;
    if (b >= fromByte && b < fromByte + 26) changes = true;
    ascii += 1;
  }
  if (ascii === view.length) {
    if (!changes) {
      unsafe {
        fsh_rt_str_retain(s);
      }
      return s;
    }
    const out = strNew(view.length);
    const dst = strOwnPtr(out);
    for (let i: i64 = 0; i < view.length; i++) {
      const b = unsafe { view.ptr.offset(i).read() };
      const mapped: u8 = b >= fromByte && b < fromByte + 26 ? b ^ 0x20 : b;
      unsafe {
        dst.offset(i).write(mapped);
      }
    }
    strWriteUnits(out, view.length);
    return strDone(out);
  }
  const cps = decodeCodePoints(view.ptr, view.length);
  const maxBytes = checkedMulSize(view.length, 3);
  if (maxBytes === undefined) {
    panicOverflow();
    return strEmpty();
  }
  const work = strNew(maxBytes!);
  const dst = strOwnPtr(work);
  let outPos: i64 = 0;
  const n = cps.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const c = cps[i as usize]!;
    if (c < 0x80) {
      const cb = c as u8;
      const mapped: u8 = cb >= fromByte && cb < fromByte + 26 ? cb ^ 0x20 : cb;
      unsafe {
        dst.offset(outPos).write(mapped);
      }
      outPos += 1;
      continue;
    }
    if (upper === 0 && c === 0x03a3) {
      const sigma: u32 = isFinalSigma(
        cps,
        i,
        CASEMAP_DATA.cased,
        CASEMAP_DATA.caseIgnorable,
      )
        ? 0x03c2
        : 0x03c3;
      outPos += putPoint(unsafe { dst.offset(outPos) }, sigma);
      continue;
    }
    const simple =
      upper !== 0
        ? lookupSimpleCase(CASEMAP_DATA.upper, c)
        : lookupSimpleCase(CASEMAP_DATA.lower, c);
    if (simple !== 0xffffffff) {
      outPos += putPoint(unsafe { dst.offset(outPos) }, simple);
      continue;
    }
    const specRow =
      upper !== 0
        ? lookupSpecialCase(CASEMAP_DATA.upperSpecial, c)
        : lookupSpecialCase(CASEMAP_DATA.lowerSpecial, c);
    if (specRow < 0) {
      outPos += putPoint(unsafe { dst.offset(outPos) }, c);
      continue;
    }
    const base = (specRow * 4) as usize;
    for (let x: usize = 1; x < 4; x++) {
      const ch =
        upper !== 0
          ? CASEMAP_DATA.upperSpecial[base + x]!
          : CASEMAP_DATA.lowerSpecial[base + x]!;
      if (ch === 0) break;
      outPos += putPoint(unsafe { dst.offset(outPos) }, ch);
    }
  }
  const exact = strOf(unsafe { dst as Ptr<u8> }, outPos);
  unsafe {
    fsh_rt_free(work);
  }
  return exact;
}

// Pure-Fish string helpers for Unicode case mapping over the same casemap tables.
export function toUpperCaseFish(input: string): string {
  const bytes = Buffer.from(input, "utf8");
  const len = bytes.length as i64;
  if (len === 0) return "";
  const raw = strOf(unsafe { ptrOf(bytes[0]) }, len);
  const mapped = strCase(raw, 1);
  const outBytes = strToBytes(mapped);
  unsafe {
    fsh_rt_str_release(mapped);
    fsh_rt_str_release(raw);
  }
  return new TextDecoder().decode(outBytes);
}

export function toLowerCaseFish(input: string): string {
  const bytes = Buffer.from(input, "utf8");
  const len = bytes.length as i64;
  if (len === 0) return "";
  const raw = strOf(unsafe { ptrOf(bytes[0]) }, len);
  const mapped = strCase(raw, 0);
  const outBytes = strToBytes(mapped);
  unsafe {
    fsh_rt_str_release(mapped);
    fsh_rt_str_release(raw);
  }
  return new TextDecoder().decode(outBytes);
}
