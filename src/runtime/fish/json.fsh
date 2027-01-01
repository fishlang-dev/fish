// C-ABI Fish runtime unit for JSON parsing, error collection, union dispatch, and ISO 8601 dates.
// Exports only the exact C-ABI `fsh_rt_json_*` functions matching `src/runtime/json.c`.

import {
  FSH_JSON_DEPTH,
  FSH_JSON_LOST,
  FSH_JSON_OBJECT,
  FSH_JSON_ARRAY,
  FSH_JSON_STRING,
  FSH_JSON_BOOL,
  FSH_JSON_NULL,
  FSH_JSON_NEEDED,
  FSH_JSON_OMIT,
  FSH_JSON_ABSENT,
  JSON_DATE_MIN_MS,
  JSON_DATE_MAX_MS,
  jsonIsBlank,
  jsonIsDigit,
  jsonHexDigit,
  jsonKindOfByte,
  jsonIsValueStart,
  jsonUtf8LeadWidth,
  jsonEncodeCodePoint,
  jsonDateMake,
  jsonEditDistance,
} from "./json_core.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(p: MutPtr<u8>): void;
declare function fsh_rt_str_release(s: Ptr<u8>): void;
declare function fsh_rt_stack_short(): i32;
declare function fsh_rt_utc_offset(at: i64): i64;
declare function fsh_rt_json_new(): MutPtr<u8>;
declare function fsh_rt_json_done(w: MutPtr<u8>): Ptr<u8>;
declare function fsh_rt_format_f32(x: f32, out: MutPtr<u8>): Ptr<u8>;
declare function fsh_rt_format_f64(x: f64, out: MutPtr<u8>): Ptr<u8>;
declare function strtod(nptr: Ptr<u8>, endptr: MutPtr<Ptr<u8>>): f64;
declare function calloc(count: usize, size: usize): MutPtr<u8>;
declare function free(p: MutPtr<u8>): void;
declare function pthread_key_create(
  key: MutPtr<u64>,
  destructor: (p: MutPtr<u8>) => void,
): i32;
declare function pthread_getspecific(key: u64): MutPtr<u8>;
declare function pthread_setspecific(key: u64, value: MutPtr<u8>): i32;

// Reader layout (192 bytes).
const R_P: usize = 0;
const R_N: usize = 8;
const R_AT: usize = 16;
const R_DEPTH: usize = 24;
const R_PATH: usize = 32;
const R_PATH_LEN: usize = 40;
const R_PATH_ROOM: usize = 48;
const R_ERROR: usize = 56;
const R_ERROR_AT: usize = 64;
const R_LOST: usize = 72;
const R_WEAK: usize = 80;
const R_SETTLED: usize = 84;
const R_FORGOT: usize = 88;
const R_QUIET: usize = 92;
const R_UNIONS: usize = 96;
const R_RETRIED: usize = 100;
const R_DRY: usize = 104;
const R_SPENT: usize = 108;
const R_EXACT: usize = 112;
const R_TRUNCATED: usize = 116;
const R_SYNTAX_ERR: usize = 120;
const R_COLLECT_LIMIT: usize = 128;
const R_ISSUES: usize = 136;
const R_ISSUE_COUNT: usize = 144;
const R_ISSUE_CAP: usize = 152;
const R_SMALL: usize = 160;
const R_NOTES: usize = 168;
const R_NOTED: usize = 176;
const R_NOTE_SLOTS: usize = 184;
const READER_SIZE: i64 = 192;

// Union state layout (120-byte header + 8 bytes per member cost).
const U_MARK0: usize = 0;
const U_MARK1: usize = 8;
const U_MARK2: usize = 16;
const U_START: usize = 24;
const U_ERROR: usize = 32;
const U_ERROR_AT: usize = 40;
const U_WEAK: usize = 48;
const U_SETTLED: usize = 52;
const U_FORGOT: usize = 56;
const U_MEMBERS: usize = 60;
const U_MEMBER: usize = 64;
const U_LEFT: usize = 68;
const U_LOUD: usize = 72;
const U_DRY: usize = 76;
const U_RETRIED: usize = 80;
const U_BEST: usize = 84;
const U_SETTLED_ON: usize = 88;
const U_BEFORE: usize = 96;
const U_LEAST: usize = 104;
const U_END: usize = 112;
const U_COST: usize = 120;

// Memoization note entry layout (40 bytes).
const NOTE_AT: usize = 0;
const NOTE_OF: usize = 8;
const NOTE_VALUE: usize = 16;
const NOTE_END: usize = 24;
const NOTE_LOST: usize = 32;
const NOTE_SIZE: i64 = 40;

const FSH_JSON_NONE: i64 = 2;
const FSH_JSON_SEEN: i64 = 1;
const FSH_JSON_VALID: i64 = 3;
const FSH_JSON_BROKEN: i64 = 5;
const FSH_JSON_DEEP: i64 = 7;
const FSH_JSON_SHORT: i64 = 64;
const I64_MIN: i64 = -9223372036854775807 - 1;

// Cached union failure layout (32 bytes).
const FAIL_ERROR: usize = 0;
const FAIL_ERROR_AT: usize = 8;
const FAIL_WEAK: usize = 16;
const FAIL_SETTLED: usize = 20;
const FAIL_FORGOT: usize = 24;
const FAIL_SIZE: i64 = 32;

// Issue entry layout (24 bytes).
const ISSUE_PATH: usize = 0;
const ISSUE_EXPECTED: usize = 8;
const ISSUE_MESSAGE: usize = 16;
const ISSUE_SIZE: i64 = 24;

// Per-thread collector state layout (32 bytes).
const TLS_LIMIT: usize = 0;
const TLS_ISSUES: usize = 8;
const TLS_COUNT: usize = 16;
const TLS_TRUNCATED: usize = 24;
const TLS_SIZE: usize = 32;

// fsh_str header layout (56 bytes + inline own[]).
const STR_COUNT: usize = 0;
const STR_LENGTH: usize = 8;
const STR_BYTES: usize = 16;
const STR_BASE: usize = 24;
const STR_UNITS: usize = 32;
const STR_CRUMBS: usize = 40;
const STR_CAPACITY: usize = 48;
const STR_OWN: usize = 56;
const STR_HEADER_SIZE: i64 = 56;
const FSH_SMALL_MAX: i64 = 7;

// Persistent 1-byte NUL string singleton so empty C-string returns never dangle.
const gEmptyCStr = new Atomic<i64>(0);

// Process-once pthread key for per-thread JSON error collection state.
// gTlsState: 0 = uninitialized, 1 = initializing, 2 = ready.
const gTlsState = new Atomic<i32>(0);
const gTlsKey = new Atomic<u64>(0);

// Low-level pointer field helpers.
function getI64(base: MutPtr<u8>, off: usize): i64 {
  unsafe {
    return (((base as usize) + off) as Ptr<i64>).read();
  }
}

function setI64(base: MutPtr<u8>, off: usize, v: i64): void {
  unsafe {
    (((base as usize) + off) as MutPtr<i64>).write(v);
  }
}

function getI32(base: MutPtr<u8>, off: usize): i32 {
  unsafe {
    return (((base as usize) + off) as Ptr<i32>).read();
  }
}

function setI32(base: MutPtr<u8>, off: usize, v: i32): void {
  unsafe {
    (((base as usize) + off) as MutPtr<i32>).write(v);
  }
}

function getPtr(base: MutPtr<u8>, off: usize): Ptr<u8> {
  unsafe {
    return (((base as usize) + off) as Ptr<Ptr<u8>>).read();
  }
}

function getMutPtr(base: MutPtr<u8>, off: usize): MutPtr<u8> {
  unsafe {
    return (((base as usize) + off) as Ptr<MutPtr<u8>>).read();
  }
}

function setPtr(base: MutPtr<u8>, off: usize, v: Ptr<u8>): void {
  unsafe {
    (((base as usize) + off) as MutPtr<Ptr<u8>>).write(v);
  }
}

function setMutPtr(base: MutPtr<u8>, off: usize, v: MutPtr<u8>): void {
  unsafe {
    (((base as usize) + off) as MutPtr<MutPtr<u8>>).write(v);
  }
}

function isNullPtr(p: Ptr<u8>): boolean {
  return unsafe { (p as usize) === 0 };
}

function isNullMutPtr(p: MutPtr<u8>): boolean {
  return unsafe { (p as usize) === 0 };
}

function emptyCStrPtr(): Ptr<u8> {
  const cur = gEmptyCStr.load();
  if (cur !== 0) return unsafe { cur as usize as Ptr<u8> };
  unsafe {
    const p = calloc(1, 1);
    const pVal = p as usize as i64;
    if (gEmptyCStr.compareExchange(0, pVal) === 0) {
      return p as Ptr<u8>;
    }
    free(p);
    return gEmptyCStr.load() as usize as Ptr<u8>;
  }
}

function memCopy(dst: MutPtr<u8>, src: Ptr<u8>, n: i64): void {
  unsafe {
    for (let i: i64 = 0; i < n; i++) {
      dst.offset(i).write(src.offset(i).read());
    }
  }
}

function memZero(dst: MutPtr<u8>, n: i64): void {
  unsafe {
    for (let i: i64 = 0; i < n; i++) {
      dst.offset(i).write(0);
    }
  }
}

function memEq(a: Ptr<u8>, b: Ptr<u8>, n: i64): boolean {
  unsafe {
    for (let i: i64 = 0; i < n; i++) {
      if (a.offset(i).read() !== b.offset(i).read()) return false;
    }
    return true;
  }
}

function cStrLen(p: Ptr<u8>): i64 {
  if (isNullPtr(p)) return 0;
  unsafe {
    let n: i64 = 0;
    while (p.offset(n).read() !== 0) n += 1;
    return n;
  }
}

function dupCString(s: Ptr<u8>, n: i64): MutPtr<u8> {
  unsafe {
    const out = fsh_rt_alloc(n + 1);
    if (n > 0) memCopy(out, s, n);
    out.offset(n).write(0);
    return out;
  }
}

function fishStringFromBytes(p: Ptr<u8>, n: i64): string {
  if (n <= 0 || isNullPtr(p)) return "";
  unsafe {
    const buf = fsh_rt_alloc(n + 1);
    memCopy(buf, p, n);
    buf.offset(n).write(0);
    const s = fromCString(buf as Ptr<u8>);
    fsh_rt_free(buf);
    return s;
  }
}

// Opens a `fsh_str*` (small tagged or heap/literal) into `(bytesPtr, length)`.
// If small, copies bytes into `smallBuf` (must hold at least 8 bytes).
function openFshStr(
  s: Ptr<u8>,
  smallBuf: MutPtr<u8>,
  outLen: MutPtr<i64>,
): Ptr<u8> {
  unsafe {
    const addr = s as usize;
    if ((addr & 1) !== 0) {
      const w = addr as u64;
      const len = ((w >> 1) & 7) as i64;
      for (let i: i64 = 0; i < 8; i++) {
        const b = i < len ? (((w >> ((8 * (i + 1)) as u64)) & 0xff) as u8) : 0;
        smallBuf.offset(i).write(b);
      }
      outLen.write(len);
      return smallBuf as Ptr<u8>;
    }
    const len = ((addr + STR_LENGTH) as Ptr<i64>).read();
    const bytes = ((addr + STR_BYTES) as Ptr<Ptr<u8>>).read();
    outLen.write(len);
    return bytes;
  }
}

// Allocates a `fsh_str*` from `(bytes, length)`, using the small-string encoding when `length <= 7`.
function makeFshStr(bytes: Ptr<u8>, length: i64): Ptr<u8> {
  unsafe {
    if (length <= FSH_SMALL_MAX) {
      let w: u64 = 1 | ((length as u64) << 1);
      for (let i: i64 = 0; i < length; i++) {
        const b = bytes.offset(i).read() as u64;
        w = w | (b << ((8 * (i + 1)) as u64));
      }
      return w as usize as Ptr<u8>;
    }
    const block = fsh_rt_alloc(STR_HEADER_SIZE + length);
    const addr = block as usize;
    ((addr + STR_COUNT) as MutPtr<i64>).write(1);
    ((addr + STR_LENGTH) as MutPtr<i64>).write(length);
    const own = (addr + STR_OWN) as MutPtr<u8>;
    ((addr + STR_BYTES) as MutPtr<Ptr<u8>>).write(own as Ptr<u8>);
    ((addr + STR_BASE) as MutPtr<Ptr<u8>>).write(nullPtr<u8>());
    ((addr + STR_UNITS) as MutPtr<i64>).write(-1);
    ((addr + STR_CRUMBS) as MutPtr<Ptr<u8>>).write(nullPtr<u8>());
    ((addr + STR_CAPACITY) as MutPtr<i64>).write(length);
    memCopy(own, bytes, length);
    return block as Ptr<u8>;
  }
}

// Refcounted error message allocation (preceded by an i64 refcount), matching `fsh_json_message`.
function allocMessageFromFish(text: string): MutPtr<u8> {
  unsafe {
    const src = cString(text);
    const n = cStrLen(src);
    const block = fsh_rt_alloc(8 + n + 1);
    (block as MutPtr<i64>).write(1);
    const msg = ((block as usize) + 8) as MutPtr<u8>;
    if (n > 0) memCopy(msg, src, n);
    msg.offset(n).write(0);
    return msg;
  }
}

function retainMessage(msg: MutPtr<u8>): MutPtr<u8> {
  if (isNullMutPtr(msg)) return msg;
  unsafe {
    const rcPtr = ((msg as usize) - 8) as MutPtr<i64>;
    rcPtr.write(rcPtr.read() + 1);
    return msg;
  }
}

function releaseMessage(msg: MutPtr<u8>): void {
  if (isNullMutPtr(msg)) return;
  unsafe {
    const rcPtr = ((msg as usize) - 8) as MutPtr<i64>;
    const next = rcPtr.read() - 1;
    rcPtr.write(next);
    if (next === 0) {
      fsh_rt_free(rcPtr as MutPtr<u8>);
    }
  }
}

function freeIssues(issuesAddr: usize, count: i64): void {
  if (issuesAddr === 0) return;
  unsafe {
    const base = issuesAddr as MutPtr<u8>;
    for (let i: i64 = 0; i < count; i++) {
      const entry = ((base as usize) +
        ((i * ISSUE_SIZE) as usize)) as MutPtr<u8>;
      fsh_rt_free(getMutPtr(entry, ISSUE_PATH));
      fsh_rt_free(getMutPtr(entry, ISSUE_EXPECTED));
      fsh_rt_free(getMutPtr(entry, ISSUE_MESSAGE));
    }
    fsh_rt_free(base);
  }
}

function tlsDestroy(ptr: MutPtr<u8>): void {
  if (isNullMutPtr(ptr)) return;
  unsafe {
    const issues = getMutPtr(ptr, TLS_ISSUES) as usize;
    const count = getI64(ptr, TLS_COUNT);
    freeIssues(issues, count);
    free(ptr);
  }
}

function tlsKey(): u64 {
  if (gTlsState.load() === 2) return gTlsKey.load();
  if (gTlsState.compareExchange(0, 1) === 0) {
    unsafe {
      let key: u64 = 0;
      pthread_key_create(mutPtrOf(key), tlsDestroy);
      gTlsKey.store(key);
    }
    gTlsState.store(2);
    return gTlsKey.load();
  }
  while (gTlsState.load() !== 2) {}
  return gTlsKey.load();
}

function tlsGet(): MutPtr<u8> {
  const key = tlsKey();
  unsafe {
    const existing = pthread_getspecific(key);
    if (!isNullMutPtr(existing)) return existing;
    const created = calloc(1, TLS_SIZE);
    pthread_setspecific(key, created);
    return created;
  }
}

// Consumes the per-thread exact-JSON flag set by `fsh_rt_json_exact()` in `numbers.c`.
function consumeJsonExact(): i32 {
  unsafe {
    const w = fsh_rt_json_new();
    const exact = (((w as usize) + 24) as Ptr<i32>).read();
    const empty = fsh_rt_json_done(w);
    fsh_rt_str_release(empty);
    return exact;
  }
}

function stripPathBytes(
  path: Ptr<u8>,
  len: i64,
  outPtr: MutPtr<Ptr<u8>>,
  outLen: MutPtr<i64>,
): void {
  unsafe {
    if (len <= 0) {
      outPtr.write(emptyCStrPtr());
      outLen.write(0);
    } else if (len === 1 && path.read() === 36) {
      outPtr.write(emptyCStrPtr());
      outLen.write(0);
    } else if (len >= 2 && path.read() === 36 && path.offset(1).read() === 46) {
      outPtr.write(path.offset(2));
      outLen.write(len - 2);
    } else if (len >= 2 && path.read() === 36 && path.offset(1).read() === 91) {
      outPtr.write(path.offset(1));
      outLen.write(len - 1);
    } else {
      outPtr.write(path);
      outLen.write(len);
    }
  }
}

function recordIssue(
  r: MutPtr<u8>,
  path: Ptr<u8>,
  pathLen: i64,
  expected: Ptr<u8>,
  message: Ptr<u8>,
): void {
  const limit = getI64(r, R_COLLECT_LIMIT);
  if (limit <= 0 || getI32(r, R_SPENT) !== 0) return;
  const count = getI64(r, R_ISSUE_COUNT);
  if (count >= limit) {
    setI32(r, R_TRUNCATED, 1);
    return;
  }
  const cap = getI64(r, R_ISSUE_CAP);
  let issues = getMutPtr(r, R_ISSUES);
  if (count >= cap) {
    const nextCap: i64 = cap > 0 ? cap * 2 : 8;
    unsafe {
      const grown = fsh_rt_alloc(nextCap * ISSUE_SIZE);
      if (!isNullMutPtr(issues)) {
        memCopy(grown, issues as Ptr<u8>, count * ISSUE_SIZE);
        fsh_rt_free(issues);
      }
      issues = grown;
      setMutPtr(r, R_ISSUES, grown);
      setI64(r, R_ISSUE_CAP, nextCap);
    }
  }
  unsafe {
    const entry = ((issues as usize) +
      ((count * ISSUE_SIZE) as usize)) as MutPtr<u8>;
    setMutPtr(entry, ISSUE_PATH, dupCString(path, pathLen));
    setMutPtr(entry, ISSUE_EXPECTED, dupCString(expected, cStrLen(expected)));
    setMutPtr(entry, ISSUE_MESSAGE, dupCString(message, cStrLen(message)));
    setI64(r, R_ISSUE_COUNT, count + 1);
  }
}

function recordFieldIssue(
  r: MutPtr<u8>,
  field: Ptr<u8>,
  fieldLen: i64,
  expected: Ptr<u8>,
  message: Ptr<u8>,
): void {
  unsafe {
    let parentPtr: Ptr<u8> = nullPtr<u8>();
    let parentLen: i64 = 0;
    stripPathBytes(
      getMutPtr(r, R_PATH) as Ptr<u8>,
      getI64(r, R_PATH_LEN),
      mutPtrOf(parentPtr),
      mutPtrOf(parentLen),
    );
    if (parentLen === 0) {
      recordIssue(r, field, fieldLen, expected, message);
      return;
    }
    const fullLen = parentLen + 1 + fieldLen;
    const full = fsh_rt_alloc(fullLen + 1);
    memCopy(full, parentPtr, parentLen);
    full.offset(parentLen).write(46);
    memCopy(full.offset(parentLen + 1), field, fieldLen);
    full.offset(fullLen).write(0);
    recordIssue(r, full as Ptr<u8>, fullLen, expected, message);
    fsh_rt_free(full);
  }
}

export function fsh_rt_json_collect_begin(limit: i64): void {
  const tls = tlsGet();
  unsafe {
    freeIssues(getMutPtr(tls, TLS_ISSUES) as usize, getI64(tls, TLS_COUNT));
    setMutPtr(tls, TLS_ISSUES, nullPtr<u8>() as MutPtr<u8>);
  }
  setI64(tls, TLS_COUNT, 0);
  setI32(tls, TLS_TRUNCATED, 0);
  setI64(tls, TLS_LIMIT, limit > 0 ? limit : 0);
}

export function fsh_rt_json_collect_clear(): void {
  const tls = tlsGet();
  unsafe {
    freeIssues(getMutPtr(tls, TLS_ISSUES) as usize, getI64(tls, TLS_COUNT));
    setMutPtr(tls, TLS_ISSUES, nullPtr<u8>() as MutPtr<u8>);
  }
  setI64(tls, TLS_COUNT, 0);
  setI32(tls, TLS_TRUNCATED, 0);
  setI64(tls, TLS_LIMIT, 0);
}

export function fsh_rt_json_collect_count(): i64 {
  return getI64(tlsGet(), TLS_COUNT);
}

export function fsh_rt_json_collect_truncated(): i32 {
  return getI32(tlsGet(), TLS_TRUNCATED);
}

export function fsh_rt_json_collect_path(i: i64): Ptr<u8> {
  const tls = tlsGet();
  unsafe {
    const count = getI64(tls, TLS_COUNT);
    const issues = getMutPtr(tls, TLS_ISSUES) as usize;
    if (i < 0 || i >= count || issues === 0) return emptyCStrPtr();
    const entry = (issues + ((i * ISSUE_SIZE) as usize)) as MutPtr<u8>;
    return getMutPtr(entry, ISSUE_PATH) as Ptr<u8>;
  }
}

export function fsh_rt_json_collect_expected(i: i64): Ptr<u8> {
  const tls = tlsGet();
  unsafe {
    const count = getI64(tls, TLS_COUNT);
    const issues = getMutPtr(tls, TLS_ISSUES) as usize;
    if (i < 0 || i >= count || issues === 0) return emptyCStrPtr();
    const entry = (issues + ((i * ISSUE_SIZE) as usize)) as MutPtr<u8>;
    return getMutPtr(entry, ISSUE_EXPECTED) as Ptr<u8>;
  }
}

export function fsh_rt_json_collect_message(i: i64): Ptr<u8> {
  const tls = tlsGet();
  unsafe {
    const count = getI64(tls, TLS_COUNT);
    const issues = getMutPtr(tls, TLS_ISSUES) as usize;
    if (i < 0 || i >= count || issues === 0) return emptyCStrPtr();
    const entry = (issues + ((i * ISSUE_SIZE) as usize)) as MutPtr<u8>;
    return getMutPtr(entry, ISSUE_MESSAGE) as Ptr<u8>;
  }
}

export function fsh_rt_json_collecting(r: MutPtr<u8>): i32 {
  return getI64(r, R_COLLECT_LIMIT) > 0 &&
    getI32(r, R_QUIET) === 0 &&
    getI32(r, R_UNIONS) === 0 &&
    getI32(r, R_SPENT) === 0 &&
    getI32(r, R_TRUNCATED) === 0 &&
    getI32(r, R_SYNTAX_ERR) === 0
    ? 1
    : 0;
}

export function fsh_rt_json_pos(r: MutPtr<u8>): i64 {
  return getI64(r, R_AT);
}

export function fsh_rt_json_depth(r: MutPtr<u8>): i64 {
  return getI64(r, R_DEPTH);
}

export function fsh_rt_json_recover(
  r: MutPtr<u8>,
  start_at: i64,
  start_depth: i64,
  close_delim: i32,
): i32 {
  if (
    getI32(r, R_SYNTAX_ERR) !== 0 ||
    getI32(r, R_SPENT) !== 0 ||
    getI32(r, R_TRUNCATED) !== 0
  ) {
    return 0;
  }
  const c = fsh_rt_json_peek(r);
  if (
    getI64(r, R_AT) > start_at &&
    getI64(r, R_DEPTH) === start_depth &&
    (c === 44 || c === close_delim)
  ) {
    return 1;
  }
  setI64(r, R_AT, start_at);
  setI64(r, R_DEPTH, start_depth);
  setI32(r, R_QUIET, getI32(r, R_QUIET) + 1);
  const ok = fsh_rt_json_skip(r);
  setI32(r, R_QUIET, getI32(r, R_QUIET) - 1);
  return ok;
}

// Memoization hash table over `(at, of)` matching `fsh_json_note`.
function noteHash(at: i64, of: Ptr<u8>): u64 {
  let h: u64 = 14695981039346656037;
  h = (h ^ (at as u64)).wrappingMul(1099511628211);
  const ofAddr = unsafe { of as usize } as u64;
  h = (h ^ ofAddr).wrappingMul(1099511628211);
  return h ^ (h >> 33);
}

function noteSlot(r: MutPtr<u8>, at: i64, of: Ptr<u8>): MutPtr<u8> {
  const slots = getI64(r, R_NOTE_SLOTS);
  const mask = (slots - 1) as u64;
  let i = noteHash(at, of) & mask;
  const notes = getMutPtr(r, R_NOTES);
  unsafe {
    while (true) {
      const entry = ((notes as usize) +
        (((i as i64) * NOTE_SIZE) as usize)) as MutPtr<u8>;
      const val = getI64(entry, NOTE_VALUE);
      if (
        val === 0 ||
        (getI64(entry, NOTE_AT) === at &&
          (getPtr(entry, NOTE_OF) as usize) === (of as usize))
      ) {
        return entry;
      }
      i = (i + 1) & mask;
    }
  }
}

function noteKnown(r: MutPtr<u8>, at: i64, of: Ptr<u8>): MutPtr<u8> {
  if (getI64(r, R_NOTED) === 0) return unsafe { nullPtr<u8>() as MutPtr<u8> };
  const entry = noteSlot(r, at, of);
  if (getI64(entry, NOTE_VALUE) === 0) {
    return unsafe { nullPtr<u8>() as MutPtr<u8> };
  }
  return entry;
}

function noteDown(
  r: MutPtr<u8>,
  at: i64,
  of: Ptr<u8>,
  value: i64,
  end: i64,
): MutPtr<u8> {
  const noted = getI64(r, R_NOTED);
  const slots = getI64(r, R_NOTE_SLOTS);
  if (noted * 2 >= slots) {
    const oldNotes = getMutPtr(r, R_NOTES);
    const nextSlots: i64 = slots > 0 ? slots * 2 : 16;
    unsafe {
      const fresh = fsh_rt_alloc(nextSlots * NOTE_SIZE);
      memZero(fresh, nextSlots * NOTE_SIZE);
      setMutPtr(r, R_NOTES, fresh);
      setI64(r, R_NOTE_SLOTS, nextSlots);
      for (let i: i64 = 0; i < slots; i++) {
        const old = ((oldNotes as usize) +
          ((i * NOTE_SIZE) as usize)) as MutPtr<u8>;
        if (getI64(old, NOTE_VALUE) !== 0) {
          const dst = noteSlot(r, getI64(old, NOTE_AT), getPtr(old, NOTE_OF));
          memCopy(dst, old as Ptr<u8>, NOTE_SIZE);
        }
      }
      if (!isNullMutPtr(oldNotes)) fsh_rt_free(oldNotes);
    }
  }
  const entry = noteSlot(r, at, of);
  if (getI64(entry, NOTE_VALUE) === 0) {
    setI64(r, R_NOTED, getI64(r, R_NOTED) + 1);
  }
  setI64(entry, NOTE_AT, at);
  setPtr(entry, NOTE_OF, of);
  setI64(entry, NOTE_VALUE, value);
  setI64(entry, NOTE_END, end);
  setI64(entry, NOTE_LOST, 0);
  return entry;
}

export function fsh_rt_json_in(s: Ptr<u8>): MutPtr<u8> {
  unsafe {
    const r = fsh_rt_alloc(READER_SIZE);
    memZero(r, READER_SIZE);
    const smallBuf = ((r as usize) + R_SMALL) as MutPtr<u8>;
    let len: i64 = 0;
    const bytesPtr = openFshStr(s, smallBuf, mutPtrOf(len));
    setPtr(r, R_P, bytesPtr);
    setI64(r, R_N, len);
    setI32(r, R_EXACT, consumeJsonExact());
    setI64(r, R_AT, 0);
    setI64(r, R_DEPTH, 0);
    const pathBuf = fsh_rt_alloc(64);
    pathBuf.write(36); // '$'
    setMutPtr(r, R_PATH, pathBuf);
    setI64(r, R_PATH_LEN, 1);
    setI64(r, R_PATH_ROOM, 64);
    setI64(r, R_ERROR_AT, -1);
    const tls = tlsGet();
    setI64(r, R_COLLECT_LIMIT, getI64(tls, TLS_LIMIT));
    setI64(tls, TLS_LIMIT, 0);
    return r;
  }
}

export function fsh_rt_json_close(r: MutPtr<u8>): Ptr<u8> {
  unsafe {
    const err = getMutPtr(r, R_ERROR);
    const message: Ptr<u8> = isNullMutPtr(err)
      ? nullPtr<u8>()
      : makeFshStr(err as Ptr<u8>, cStrLen(err as Ptr<u8>));
    const notes = getMutPtr(r, R_NOTES);
    const slots = getI64(r, R_NOTE_SLOTS);
    if (!isNullMutPtr(notes)) {
      for (let i: i64 = 0; i < slots; i++) {
        const entry = ((notes as usize) +
          ((i * NOTE_SIZE) as usize)) as MutPtr<u8>;
        const of = getPtr(entry, NOTE_OF);
        const val = getI64(entry, NOTE_VALUE);
        if (
          isNullPtr(of) ||
          val === 0 ||
          val === FSH_JSON_NONE ||
          (val & 1) !== 0
        ) {
          continue;
        }
        const fail = val as usize as MutPtr<u8>;
        releaseMessage(getMutPtr(fail, FAIL_ERROR));
        fsh_rt_free(fail);
      }
      fsh_rt_free(notes);
    }
    const collectLimit = getI64(r, R_COLLECT_LIMIT);
    const issues = getMutPtr(r, R_ISSUES);
    const issueCount = getI64(r, R_ISSUE_COUNT);
    if (collectLimit > 0) {
      const tls = tlsGet();
      freeIssues(getMutPtr(tls, TLS_ISSUES) as usize, getI64(tls, TLS_COUNT));
      setMutPtr(tls, TLS_ISSUES, issues);
      setI64(tls, TLS_COUNT, issueCount);
      setI32(tls, TLS_TRUNCATED, getI32(r, R_TRUNCATED));
    } else {
      freeIssues(issues as usize, issueCount);
    }
    releaseMessage(err);
    fsh_rt_free(getMutPtr(r, R_PATH));
    fsh_rt_free(r);
    return message;
  }
}

function appendPath(r: MutPtr<u8>, p: Ptr<u8>, n: i64): void {
  const curLen = getI64(r, R_PATH_LEN);
  let room = getI64(r, R_PATH_ROOM);
  let path = getMutPtr(r, R_PATH);
  if (curLen + n > room) {
    while (room < curLen + n) room = room * 2;
    unsafe {
      const next = fsh_rt_alloc(room);
      memCopy(next, path as Ptr<u8>, curLen);
      fsh_rt_free(path);
      path = next;
      setMutPtr(r, R_PATH, next);
      setI64(r, R_PATH_ROOM, room);
    }
  }
  unsafe {
    memCopy(path.offset(curLen), p, n);
    setI64(r, R_PATH_LEN, curLen + n);
  }
}

export function fsh_rt_json_field_path(r: MutPtr<u8>, key: Ptr<u8>): i64 {
  unsafe {
    let small: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
    let keyLen: i64 = 0;
    const keyBytes = openFshStr(key, mutPtrOf(small[0]), mutPtrOf(keyLen));
    const mark = getI64(r, R_PATH_LEN);
    appendPath(r, cString("."), 1);
    appendPath(r, keyBytes, keyLen);
    return mark;
  }
}

export function fsh_rt_json_index_path(r: MutPtr<u8>, i: i64): i64 {
  const mark = getI64(r, R_PATH_LEN);
  const seg = `[${i}]`;
  unsafe {
    const p = cString(seg);
    appendPath(r, p, cStrLen(p));
  }
  return mark;
}

export function fsh_rt_json_back(r: MutPtr<u8>, mark: i64): void {
  setI64(r, R_PATH_LEN, mark);
}

export function fsh_rt_json_save(r: MutPtr<u8>, mark: MutPtr<i64>): void {
  unsafe {
    mark.write(getI64(r, R_AT));
    mark.offset(1).write(getI64(r, R_PATH_LEN));
    mark.offset(2).write(getI64(r, R_DEPTH));
  }
}

export function fsh_rt_json_restore(r: MutPtr<u8>, mark: Ptr<i64>): void {
  unsafe {
    setI64(r, R_AT, mark.read());
    setI64(r, R_PATH_LEN, mark.offset(1).read());
    setI64(r, R_DEPTH, mark.offset(2).read());
  }
}

function forgetError(r: MutPtr<u8>): void {
  releaseMessage(getMutPtr(r, R_ERROR));
  unsafe {
    setMutPtr(r, R_ERROR, nullPtr<u8>() as MutPtr<u8>);
  }
  setI64(r, R_ERROR_AT, -1);
  setI32(r, R_WEAK, 0);
  setI32(r, R_SETTLED, 0);
  setI32(r, R_FORGOT, 1);
}

function keepError(r: MutPtr<u8>, message: MutPtr<u8>, weak: i32): i32 {
  const curErr = getMutPtr(r, R_ERROR);
  const at = getI64(r, R_AT);
  const errAt = getI64(r, R_ERROR_AT);
  const curWeak = getI32(r, R_WEAK);
  if (
    getI32(r, R_SPENT) === 0 &&
    (isNullMutPtr(curErr) ||
      at > errAt ||
      (at === errAt && curWeak !== 0 && weak === 0))
  ) {
    releaseMessage(curErr);
    setMutPtr(r, R_ERROR, message);
    setI64(r, R_ERROR_AT, at);
    setI32(r, R_WEAK, weak);
    setI32(r, R_SETTLED, 0);
  } else {
    releaseMessage(message);
  }
  return 0;
}

function setError(r: MutPtr<u8>, message: MutPtr<u8>): i32 {
  return keepError(r, message, 0);
}

function syntaxError(r: MutPtr<u8>): i32 {
  if (getI32(r, R_QUIET) !== 0) return 0;
  setI32(r, R_SYNTAX_ERR, 1);
  const at = getI64(r, R_AT);
  const n = getI64(r, R_N);
  const p = getPtr(r, R_P);
  let text = "";
  if (at >= n) {
    text = "Unexpected end of JSON input";
  } else {
    unsafe {
      const c = p.offset(at).read() as i32;
      let width = jsonUtf8LeadWidth(c);
      if (at + width > n) width = n - at;
      const tok = fishStringFromBytes(p.offset(at), width);
      text = `Unexpected token ${tok} in JSON at position ${at}`;
    }
  }
  const msg = allocMessageFromFish(text);
  if (getI64(r, R_COLLECT_LIMIT) > 0 && getI32(r, R_UNIONS) === 0) {
    unsafe {
      let pathPtr: Ptr<u8> = nullPtr<u8>();
      let pathLen: i64 = 0;
      stripPathBytes(
        getMutPtr(r, R_PATH) as Ptr<u8>,
        getI64(r, R_PATH_LEN),
        mutPtrOf(pathPtr),
        mutPtrOf(pathLen),
      );
      recordIssue(r, pathPtr, pathLen, cString("valid JSON"), msg as Ptr<u8>);
    }
  }
  return setError(r, msg);
}

function expectedError(r: MutPtr<u8>, what: Ptr<u8>, weak: i32): i32 {
  if (getI32(r, R_QUIET) !== 0) return 0;
  const whatStr = unsafe { fromCString(what) };
  const pathStr = fishStringFromBytes(
    unsafe { getMutPtr(r, R_PATH) as Ptr<u8> },
    getI64(r, R_PATH_LEN),
  );
  const msg = allocMessageFromFish(`expected ${whatStr} at ${pathStr}`);
  if (getI64(r, R_COLLECT_LIMIT) > 0 && getI32(r, R_UNIONS) === 0) {
    unsafe {
      let pathPtr: Ptr<u8> = nullPtr<u8>();
      let pathLen: i64 = 0;
      stripPathBytes(
        getMutPtr(r, R_PATH) as Ptr<u8>,
        getI64(r, R_PATH_LEN),
        mutPtrOf(pathPtr),
        mutPtrOf(pathLen),
      );
      recordIssue(r, pathPtr, pathLen, what, msg as Ptr<u8>);
    }
  }
  return keepError(r, msg, weak);
}

export function fsh_rt_json_expected(r: MutPtr<u8>, what: Ptr<u8>): i32 {
  return expectedError(r, what, 0);
}

export function fsh_rt_json_unlike(r: MutPtr<u8>, what: Ptr<u8>): i32 {
  return expectedError(r, what, 1);
}

export function fsh_rt_json_missing_as(
  r: MutPtr<u8>,
  name: Ptr<u8>,
  expected: Ptr<u8>,
): i32 {
  if (getI32(r, R_QUIET) !== 0) return 0;
  const nameStr = unsafe { fromCString(name) };
  const pathStr = fishStringFromBytes(
    unsafe { getMutPtr(r, R_PATH) as Ptr<u8> },
    getI64(r, R_PATH_LEN),
  );
  const msg = allocMessageFromFish(`missing field '${nameStr}' at ${pathStr}`);
  if (getI64(r, R_COLLECT_LIMIT) > 0 && getI32(r, R_UNIONS) === 0) {
    recordFieldIssue(
      r,
      name,
      cStrLen(name),
      expected,
      unsafe { msg as Ptr<u8> },
    );
  }
  return setError(r, msg);
}

export function fsh_rt_json_missing(r: MutPtr<u8>, name: Ptr<u8>): i32 {
  unsafe {
    return fsh_rt_json_missing_as(r, name, cString("value"));
  }
}

export function fsh_rt_json_unexpected(
  r: MutPtr<u8>,
  key: Ptr<u8>,
  names: Ptr<u8>,
  count: i64,
): i32 {
  if (getI32(r, R_QUIET) !== 0) return 0;
  unsafe {
    let small: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
    let keyLen: i64 = 0;
    const keyBytes = openFshStr(key, mutPtrOf(small[0]), mutPtrOf(keyLen));
    const keyStr = fishStringFromBytes(keyBytes, keyLen);
    let best = "";
    let hasBest = false;
    let bestDist: i64 = 3;
    let p = names;
    for (let i: i64 = 0; i < count; i++) {
      const n = cStrLen(p);
      const candStr = fishStringFromBytes(p, n);
      const maxLen = keyLen > n ? keyLen : n;
      let limit: i64 = maxLen <= 1 ? 0 : maxLen <= 3 ? 1 : 2;
      if (limit > 0 && bestDist - 1 < limit) limit = bestDist - 1;
      if (limit > 0 || (keyLen === 1 && n === 1)) {
        const checkLimit = limit > 0 ? limit : 1;
        let d = jsonEditDistance(keyStr, candStr, checkLimit);
        if (maxLen === 1) {
          const kc = keyBytes.read() as i32;
          const pc = p.read() as i32;
          const kl = kc >= 65 && kc <= 90 ? kc + 32 : kc;
          const pl = pc >= 65 && pc <= 90 ? pc + 32 : pc;
          if (kl !== pl) d = checkLimit + 1;
        }
        if (d <= checkLimit && d < bestDist) {
          bestDist = d;
          best = candStr;
          hasBest = true;
        }
      }
      p = p.offset(n + 1);
    }
    const pathStr = fishStringFromBytes(
      getMutPtr(r, R_PATH) as Ptr<u8>,
      getI64(r, R_PATH_LEN),
    );
    const text = hasBest
      ? `unexpected field '${keyStr}' at ${pathStr}; did you mean '${best}'?`
      : `unexpected field '${keyStr}' at ${pathStr}`;
    const msg = allocMessageFromFish(text);
    if (getI64(r, R_COLLECT_LIMIT) > 0 && getI32(r, R_UNIONS) === 0) {
      recordFieldIssue(
        r,
        keyBytes,
        keyLen,
        cString("known field"),
        msg as Ptr<u8>,
      );
    }
    return setError(r, msg);
  }
}

function skipSpace(r: MutPtr<u8>): void {
  const p = getPtr(r, R_P);
  const n = getI64(r, R_N);
  let at = getI64(r, R_AT);
  unsafe {
    while (at < n && jsonIsBlank(p.offset(at).read() as i32)) at += 1;
  }
  setI64(r, R_AT, at);
}

export function fsh_rt_json_peek(r: MutPtr<u8>): i32 {
  skipSpace(r);
  const at = getI64(r, R_AT);
  const n = getI64(r, R_N);
  if (at >= n) return -1;
  unsafe {
    return getPtr(r, R_P).offset(at).read() as i32;
  }
}

function matchWord(r: MutPtr<u8>, word: Ptr<u8>, len: i64): boolean {
  const at = getI64(r, R_AT);
  const n = getI64(r, R_N);
  if (n - at < len) return false;
  unsafe {
    if (!memEq(getPtr(r, R_P).offset(at), word, len)) return false;
  }
  setI64(r, R_AT, at + len);
  return true;
}

function wrongValue(r: MutPtr<u8>, what: Ptr<u8>): i32 {
  const c = fsh_rt_json_peek(r);
  return jsonIsValueStart(c) ? fsh_rt_json_unlike(r, what) : syntaxError(r);
}

export function fsh_rt_json_null(r: MutPtr<u8>): i32 {
  unsafe {
    if (fsh_rt_json_peek(r) === 110 && matchWord(r, cString("null"), 4)) {
      return 1;
    }
    return wrongValue(r, cString("null"));
  }
}

export function fsh_rt_json_bool(r: MutPtr<u8>, out: MutPtr<i32>): i32 {
  const c = fsh_rt_json_peek(r);
  unsafe {
    if (c === 116 && matchWord(r, cString("true"), 4)) {
      out.write(1);
      return 1;
    }
    if (c === 102 && matchWord(r, cString("false"), 5)) {
      out.write(0);
      return 1;
    }
    return wrongValue(r, cString("boolean"));
  }
}

function scanNumber(
  r: MutPtr<u8>,
  outWhole: MutPtr<i32>,
  outBad: MutPtr<i64>,
): i64 {
  const p = getPtr(r, R_P);
  const n = getI64(r, R_N);
  const start = getI64(r, R_AT);
  let i = start;
  unsafe {
    outWhole.write(1);
    if (i < n && (p.offset(i).read() as i32) === 45) i += 1;
    if (i >= n || !jsonIsDigit(p.offset(i).read() as i32)) {
      outBad.write(i);
      return 0;
    }
    if ((p.offset(i).read() as i32) === 48) {
      i += 1;
    } else {
      while (i < n && jsonIsDigit(p.offset(i).read() as i32)) i += 1;
    }
    if (i < n && (p.offset(i).read() as i32) === 46) {
      i += 1;
      outWhole.write(0);
      if (i >= n || !jsonIsDigit(p.offset(i).read() as i32)) {
        outBad.write(i);
        return 0;
      }
      while (i < n && jsonIsDigit(p.offset(i).read() as i32)) i += 1;
    }
    if (i < n) {
      const ec = p.offset(i).read() as i32;
      if (ec === 101 || ec === 69) {
        i += 1;
        outWhole.write(0);
        if (i < n) {
          const sc = p.offset(i).read() as i32;
          if (sc === 43 || sc === 45) i += 1;
        }
        if (i >= n || !jsonIsDigit(p.offset(i).read() as i32)) {
          outBad.write(i);
          return 0;
        }
        while (i < n && jsonIsDigit(p.offset(i).read() as i32)) i += 1;
      }
    }
  }
  return i - start;
}

function parseDoubleSlice(p: Ptr<u8>, length: i64): f64 {
  unsafe {
    const buf = fsh_rt_alloc(length + 1);
    memCopy(buf, p, length);
    buf.offset(length).write(0);
    let end: Ptr<u8> = nullPtr<u8>();
    const val = strtod(buf as Ptr<u8>, mutPtrOf(end));
    fsh_rt_free(buf);
    return val;
  }
}

export function fsh_rt_json_int(
  r: MutPtr<u8>,
  out: MutPtr<i128>,
  bits: i32,
  is_signed: i32,
  what: Ptr<u8>,
): i32 {
  const c = fsh_rt_json_peek(r);
  if (c !== 45 && !jsonIsDigit(c)) return wrongValue(r, what);
  let whole: i32 = 1;
  let bad: i64 = getI64(r, R_AT);
  const length = unsafe { scanNumber(r, mutPtrOf(whole), mutPtrOf(bad)) };
  if (length === 0) {
    setI64(r, R_AT, bad);
    return syntaxError(r);
  }
  const at = getI64(r, R_AT);
  const p = unsafe { getPtr(r, R_P).offset(at) };
  const negative = unsafe { (p.read() as i32) === 45 };
  let over = false;
  let magnitude: u128 = 0;
  const allMax: u128 = ~(0 as u128);
  if (whole !== 0) {
    const startIdx: i64 = negative ? 1 : 0;
    for (let i = startIdx; i < length; i++) {
      const d = unsafe { ((p.offset(i).read() as i32) - 48) as u128 };
      if (magnitude > (allMax - d) / (10 as u128)) {
        over = true;
      } else {
        magnitude = magnitude * (10 as u128) + d;
      }
    }
  } else {
    const x = parseDoubleSlice(p, length);
    const absX = x < 0.0 ? -x : x;
    if (x !== Math.floor(x) || absX > 9007199254740992.0) {
      over = true;
    } else {
      magnitude = absX as u128;
    }
  }
  const one: u128 = 1;
  const top: u128 = bits === 128 ? allMax : (one << (bits as u128)) - one;
  let limit: u128 = 0;
  if (is_signed !== 0) {
    const half = one << ((bits - 1) as u128);
    limit = negative ? half : half - one;
  } else {
    limit = negative ? (0 as u128) : top;
  }
  if (over || magnitude > limit) {
    if (getI32(r, R_QUIET) !== 0) return 0;
    const rawStr = fishStringFromBytes(p, length);
    const whatStr = unsafe { fromCString(what) };
    const pathStr = fishStringFromBytes(
      unsafe { getMutPtr(r, R_PATH) as Ptr<u8> },
      getI64(r, R_PATH_LEN),
    );
    const msg = allocMessageFromFish(
      `${rawStr} doesn't fit ${whatStr} at ${pathStr}`,
    );
    if (getI64(r, R_COLLECT_LIMIT) > 0 && getI32(r, R_UNIONS) === 0) {
      unsafe {
        let pathPtr: Ptr<u8> = nullPtr<u8>();
        let pathLen: i64 = 0;
        stripPathBytes(
          getMutPtr(r, R_PATH) as Ptr<u8>,
          getI64(r, R_PATH_LEN),
          mutPtrOf(pathPtr),
          mutPtrOf(pathLen),
        );
        recordIssue(r, pathPtr, pathLen, what, msg as Ptr<u8>);
      }
    }
    return setError(r, msg);
  }
  unsafe {
    out.write(
      negative
        ? ((0 as u128).wrappingSub(magnitude) as i128)
        : (magnitude as i128),
    );
  }
  if (
    getI32(r, R_RETRIED) !== 0 &&
    getI32(r, R_EXACT) !== 0 &&
    (whole === 0 || (negative && magnitude === (0 as u128)))
  ) {
    setI64(r, R_LOST, getI64(r, R_LOST) + FSH_JSON_LOST);
  }
  setI64(r, R_AT, at + length);
  return 1;
}

// Whether a number loses digits when read as `what` (`f32` or `f64`), matching `fsh_json_rounded`.
function jsonRounded(
  x: f64,
  what: Ptr<u8>,
  p: Ptr<u8>,
  length: i64,
  whole: i32,
): boolean {
  unsafe {
    const out = fsh_rt_alloc(400);
    if (cStrLen(what) >= 2 && (what.offset(1).read() as i32) === 51) {
      // "f32"
      if (!Number.isFinite(x)) {
        fsh_rt_free(out);
        return false;
      }
      const formatted = fsh_rt_format_f32(x as f32, out);
      const parsed = parseDoubleSlice(formatted, cStrLen(formatted));
      fsh_rt_free(out);
      return parsed !== x;
    }
    const absX = x < 0.0 ? -x : x;
    if (whole === 0 || absX < 9007199254740992.0) {
      fsh_rt_free(out);
      return false;
    }
    const formatted = fsh_rt_format_f64(x, out);
    const fLen = cStrLen(formatted);
    const differs = fLen !== length || !memEq(formatted, p, length);
    fsh_rt_free(out);
    return differs;
  }
}

export function fsh_rt_json_float(
  r: MutPtr<u8>,
  out: MutPtr<f64>,
  what: Ptr<u8>,
): i32 {
  const c = fsh_rt_json_peek(r);
  if (c !== 45 && !jsonIsDigit(c)) return wrongValue(r, what);
  let whole: i32 = 1;
  let bad: i64 = getI64(r, R_AT);
  const length = unsafe { scanNumber(r, mutPtrOf(whole), mutPtrOf(bad)) };
  if (length === 0) {
    setI64(r, R_AT, bad);
    return syntaxError(r);
  }
  const at = getI64(r, R_AT);
  const p = unsafe { getPtr(r, R_P).offset(at) };
  unsafe {
    let val: f64 = 0.0;
    if (
      getI32(r, R_EXACT) !== 0 &&
      length === 5 &&
      memEq(p, cString("2e999"), 5)
    ) {
      val = 0.0 / 0.0;
    } else {
      val = parseDoubleSlice(p, length);
    }
    out.write(val);
    const negZero =
      length === 2 &&
      (p.read() as i32) === 45 &&
      (p.offset(1).read() as i32) === 48;
    if (
      getI32(r, R_RETRIED) !== 0 &&
      ((getI32(r, R_EXACT) !== 0 && whole !== 0 && !negZero) ||
        jsonRounded(val, what, p, length, whole))
    ) {
      setI64(r, R_LOST, getI64(r, R_LOST) + FSH_JSON_LOST);
    }
  }
  setI64(r, R_AT, at + length);
  return 1;
}

function parseHex4Ptr(p: Ptr<u8>, n: i64, i: i64, out: MutPtr<u32>): boolean {
  if (n - i < 4) return false;
  let v: u32 = 0;
  unsafe {
    for (let k: i64 = 0; k < 4; k++) {
      const d = jsonHexDigit(p.offset(i + k).read() as i32);
      if (d < 0) return false;
      v = (v << 4) | (d as u32);
    }
    out.write(v);
  }
  return true;
}

function scanPlainPtr(p: Ptr<u8>, start: i64, n: i64): i64 {
  let i = start;
  unsafe {
    while (i < n) {
      const c = p.offset(i).read() as i32;
      if (c === 34 || c === 92 || c < 0x20) break;
      i += 1;
    }
  }
  return i;
}

export function fsh_rt_json_text(
  r: MutPtr<u8>,
  out: MutPtr<Ptr<u8>>,
  what: Ptr<u8>,
): i32 {
  if (fsh_rt_json_peek(r) !== 34) return wrongValue(r, what);
  const p = getPtr(r, R_P);
  const n = getI64(r, R_N);
  const start = getI64(r, R_AT);
  let end = start + 1;
  while (true) {
    end = scanPlainPtr(p, end, n);
    if (end >= n) break;
    const ch = unsafe { p.offset(end).read() as i32 };
    if (ch === 34) break;
    if (ch === 92) end += 1;
    end += 1;
  }
  const bound = (end < n ? end : n) - start + 1;
  unsafe {
    const bytes = fsh_rt_alloc(bound);
    let length: i64 = 0;
    let i = start + 1;
    while (true) {
      const plain = scanPlainPtr(p, i, n);
      if (plain > i) {
        memCopy(bytes.offset(length), p.offset(i), plain - i);
        length += plain - i;
      }
      i = plain;
      if (i >= n) {
        setI64(r, R_AT, i);
        fsh_rt_free(bytes);
        return syntaxError(r);
      }
      const c = p.offset(i).read() as i32;
      if (c === 34) break;
      if (c < 0x20) {
        setI64(r, R_AT, i);
        fsh_rt_free(bytes);
        return syntaxError(r);
      }
      const e = i + 1 < n ? (p.offset(i + 1).read() as i32) : 0;
      if (e === 34) {
        bytes.offset(length).write(34);
        length += 1;
        i += 2;
        continue;
      }
      if (e === 92) {
        bytes.offset(length).write(92);
        length += 1;
        i += 2;
        continue;
      }
      if (e === 47) {
        bytes.offset(length).write(47);
        length += 1;
        i += 2;
        continue;
      }
      if (e === 98) {
        bytes.offset(length).write(8);
        length += 1;
        i += 2;
        continue;
      }
      if (e === 102) {
        bytes.offset(length).write(12);
        length += 1;
        i += 2;
        continue;
      }
      if (e === 110) {
        bytes.offset(length).write(10);
        length += 1;
        i += 2;
        continue;
      }
      if (e === 114) {
        bytes.offset(length).write(13);
        length += 1;
        i += 2;
        continue;
      }
      if (e === 116) {
        bytes.offset(length).write(9);
        length += 1;
        i += 2;
        continue;
      }
      let code: u32 = 0;
      if (e !== 117 || !parseHex4Ptr(p, n, i + 2, mutPtrOf(code))) {
        setI64(r, R_AT, i + 1);
        fsh_rt_free(bytes);
        return syntaxError(r);
      }
      i += 6;
      let low: u32 = 0;
      if (
        code >= 0xd800 &&
        code <= 0xdbff &&
        i + 1 < n &&
        (p.offset(i).read() as i32) === 92 &&
        (p.offset(i + 1).read() as i32) === 117 &&
        parseHex4Ptr(p, n, i + 2, mutPtrOf(low)) &&
        low >= 0xdc00 &&
        low <= 0xdfff
      ) {
        const cp: u32 = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
        i += 6;
        length += jsonEncodeCodePoint(cp, bytes.offset(length));
      } else {
        length += jsonEncodeCodePoint(code, bytes.offset(length));
      }
    }
    out.write(makeFshStr(bytes as Ptr<u8>, length));
    fsh_rt_free(bytes);
    setI64(r, R_AT, i + 1);
    return 1;
  }
}

export function fsh_rt_json_same(s: Ptr<u8>, text: Ptr<u8>, n: i64): i32 {
  unsafe {
    let small: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
    let len: i64 = 0;
    const bytes = openFshStr(s, mutPtrOf(small[0]), mutPtrOf(len));
    return len === n && memEq(bytes, text, n) ? 1 : 0;
  }
}

export function fsh_rt_json_open(r: MutPtr<u8>, open: i32, what: Ptr<u8>): i32 {
  if (fsh_rt_json_peek(r) !== open) return wrongValue(r, what);
  const depth = getI64(r, R_DEPTH);
  const at = getI64(r, R_AT);
  if (depth >= FSH_JSON_DEPTH) {
    if (getI32(r, R_QUIET) !== 0) return 0;
    const msg = allocMessageFromFish(
      `JSON nested more than ${FSH_JSON_DEPTH} deep at position ${at}`,
    );
    return setError(r, msg);
  }
  if (unsafe { fsh_rt_stack_short() } !== 0) {
    if (getI32(r, R_SPENT) !== 0) return 0;
    releaseMessage(getMutPtr(r, R_ERROR));
    setMutPtr(
      r,
      R_ERROR,
      allocMessageFromFish(
        `JSON nested too deep for the stack at position ${at}`,
      ),
    );
    setI32(r, R_SPENT, 1);
    return 0;
  }
  setI64(r, R_DEPTH, depth + 1);
  setI64(r, R_AT, at + 1);
  return 1;
}

export function fsh_rt_json_more(r: MutPtr<u8>, close: i32, first: i32): i32 {
  const c = fsh_rt_json_peek(r);
  if (c === close && first !== 0) {
    setI64(r, R_AT, getI64(r, R_AT) + 1);
    setI64(r, R_DEPTH, getI64(r, R_DEPTH) - 1);
    return 0;
  }
  if (first === 0) {
    if (c === close) {
      setI64(r, R_AT, getI64(r, R_AT) + 1);
      setI64(r, R_DEPTH, getI64(r, R_DEPTH) - 1);
      return 0;
    }
    if (c !== 44) return syntaxError(r) - 1;
    setI64(r, R_AT, getI64(r, R_AT) + 1);
    if (fsh_rt_json_peek(r) === close) return syntaxError(r) - 1;
  }
  return 1;
}

export function fsh_rt_json_key(r: MutPtr<u8>, out: MutPtr<Ptr<u8>>): i32 {
  if (fsh_rt_json_peek(r) !== 34) return syntaxError(r);
  unsafe {
    if (fsh_rt_json_text(r, out, cString("a key")) === 0) return 0;
    if (fsh_rt_json_peek(r) !== 58) {
      fsh_rt_str_release(out.read());
      out.write(nullPtr<u8>());
      return syntaxError(r);
    }
  }
  setI64(r, R_AT, getI64(r, R_AT) + 1);
  return 1;
}

function jsonRereads(r: MutPtr<u8>): boolean {
  return (
    getI32(r, R_DRY) !== 0 ||
    (getI32(r, R_RETRIED) !== 0 && getI32(r, R_QUIET) === 0)
  );
}

function skipValue(r: MutPtr<u8>, valuesOut: MutPtr<i64>): i32 {
  const c = fsh_rt_json_peek(r);
  unsafe {
    valuesOut.write(valuesOut.read() + 1);
  }
  if (c === 34) {
    unsafe {
      let s: Ptr<u8> = nullPtr<u8>();
      if (fsh_rt_json_text(r, mutPtrOf(s), cString("a string")) === 0) return 0;
      fsh_rt_str_release(s);
    }
    return 1;
  }
  if (c === 123 || c === 91) {
    const close: i32 = c === 123 ? 125 : 93;
    const start = getI64(r, R_AT);
    let inside: i64 = 0;
    const known = noteKnown(r, start, unsafe { nullPtr<u8>() });
    if (!isNullMutPtr(known) && getI64(known, NOTE_VALUE) > FSH_JSON_SEEN) {
      const kval = getI64(known, NOTE_VALUE);
      setI64(r, R_AT, getI64(known, NOTE_END));
      unsafe {
        valuesOut.write(valuesOut.read() + getI64(known, NOTE_LOST));
      }
      if (kval === FSH_JSON_VALID) return 1;
      if (kval === FSH_JSON_BROKEN) return syntaxError(r);
      setI64(r, R_DEPTH, FSH_JSON_DEPTH);
      unsafe {
        valuesOut.write(I64_MIN);
        return fsh_rt_json_open(
          r,
          getPtr(r, R_P).offset(getI64(r, R_AT)).read() as i32,
          cString("a value"),
        );
      }
    }
    const deep = getI64(r, R_DEPTH) >= FSH_JSON_DEPTH;
    const okOpen = unsafe { fsh_rt_json_open(r, c, cString("a value")) };
    if (deep) {
      unsafe {
        valuesOut.write(I64_MIN);
      }
    }
    if (okOpen === 0) return 0;
    let more: i32 = 1;
    let ok: i32 = 1;
    let first: i32 = 1;
    while (ok !== 0) {
      more = fsh_rt_json_more(r, close, first);
      first = 0;
      if (more <= 0) break;
      if (c === 123) {
        unsafe {
          let key: Ptr<u8> = nullPtr<u8>();
          ok = fsh_rt_json_key(r, mutPtrOf(key));
          if (ok !== 0) fsh_rt_str_release(key);
        }
      }
      if (ok !== 0) ok = unsafe { skipValue(r, mutPtrOf(inside)) };
    }
    const doneOk = ok !== 0 && more === 0;
    if (inside < 0) {
      unsafe {
        valuesOut.write(I64_MIN);
      }
    } else {
      unsafe {
        valuesOut.write(valuesOut.read() + inside);
      }
    }
    if (
      getI32(r, R_SPENT) === 0 &&
      getI64(r, R_AT) - start >= FSH_JSON_SHORT &&
      jsonRereads(r)
    ) {
      const tag = doneOk
        ? FSH_JSON_VALID
        : inside < 0
          ? FSH_JSON_DEEP
          : FSH_JSON_BROKEN;
      const entry = noteDown(
        r,
        start,
        unsafe { nullPtr<u8>() },
        tag,
        getI64(r, R_AT),
      );
      setI64(entry, NOTE_LOST, doneOk ? inside : 0);
    }
    return doneOk ? 1 : 0;
  }
  unsafe {
    if (
      (c === 116 && matchWord(r, cString("true"), 4)) ||
      (c === 102 && matchWord(r, cString("false"), 5)) ||
      (c === 110 && matchWord(r, cString("null"), 4))
    ) {
      return 1;
    }
  }
  if (c === 45 || jsonIsDigit(c)) {
    let whole: i32 = 1;
    let bad: i64 = getI64(r, R_AT);
    const length = unsafe { scanNumber(r, mutPtrOf(whole), mutPtrOf(bad)) };
    if (length === 0) {
      setI64(r, R_AT, bad);
      return syntaxError(r);
    }
    setI64(r, R_AT, getI64(r, R_AT) + length);
    return 1;
  }
  return syntaxError(r);
}

export function fsh_rt_json_skip(r: MutPtr<u8>): i32 {
  let values: i64 = 0;
  if (unsafe { skipValue(r, mutPtrOf(values)) } === 0) return 0;
  setI64(r, R_LOST, getI64(r, R_LOST) + FSH_JSON_LOST * values);
  return 1;
}

export function fsh_rt_json_empty(r: MutPtr<u8>, absent: i32): void {
  if (absent !== 0 || fsh_rt_json_peek(r) === 110) {
    setI64(r, R_LOST, getI64(r, R_LOST) + 1);
  }
}

// Fast structural scanning helpers for union lookahead (`fsh_json_past_string`, `fsh_json_any`, `fsh_json_past`).
function pastString(r: MutPtr<u8>, start: i64): i64 {
  const p = getPtr(r, R_P);
  const n = getI64(r, R_N);
  let i = scanPlainPtr(p, start + 1, n);
  unsafe {
    while (i < n && (p.offset(i).read() as i32) !== 34) {
      i += (p.offset(i).read() as i32) === 92 ? 2 : 1;
      i = scanPlainPtr(p, i, n);
    }
  }
  return i + 1;
}

function hasAnyChild(r: MutPtr<u8>, start: i64): i64 {
  const p = getPtr(r, R_P);
  const n = getI64(r, R_N);
  unsafe {
    const close: i32 = (p.offset(start).read() as i32) === 123 ? 125 : 93;
    let i = start + 1;
    while (i < n && jsonIsBlank(p.offset(i).read() as i32)) i += 1;
    return i < n && (p.offset(i).read() as i32) !== close ? 1 : 0;
  }
}

function pastValue(r: MutPtr<u8>, start: i64, outValues: MutPtr<i64>): i64 {
  const p = getPtr(r, R_P);
  const n = getI64(r, R_N);
  unsafe {
    outValues.write(1);
    if (start >= n) return start;
    const c0 = p.offset(start).read() as i32;
    if (c0 === 34) return pastString(r, start);
    if (c0 !== 123 && c0 !== 91) {
      let i = start;
      while (i < n) {
        const c = p.offset(i).read() as i32;
        if (c === 44 || c === 125 || c === 93 || jsonIsBlank(c)) break;
        i += 1;
      }
      return i;
    }
    const known = noteKnown(r, start, nullPtr<u8>());
    if (!isNullMutPtr(known)) {
      outValues.write(1 + getI64(known, NOTE_LOST));
      return getI64(known, NOTE_END);
    }
    const starts = fsh_rt_alloc(FSH_JSON_DEPTH * 8) as MutPtr<i64>;
    const inside = fsh_rt_alloc(FSH_JSON_DEPTH * 8) as MutPtr<i64>;
    let open: i64 = 1;
    inside.write(hasAnyChild(r, start));
    starts.write(start);
    let i = start + 1;
    while (i < n) {
      const c = p.offset(i).read() as i32;
      if (c === 34) {
        i = pastString(r, i);
        continue;
      }
      if (c === 44) {
        inside.offset(open - 1).write(inside.offset(open - 1).read() + 1);
      }
      if (c === 123 || c === 91) {
        if (open === FSH_JSON_DEPTH) break;
        inside.offset(open).write(hasAnyChild(r, i));
        starts.offset(open).write(i);
        open += 1;
      }
      i += 1;
      if (c === 125 || c === 93) {
        open -= 1;
        const st = starts.offset(open).read();
        const cnt = inside.offset(open).read();
        if (i - st >= FSH_JSON_SHORT) {
          const entry = noteDown(r, st, nullPtr<u8>(), FSH_JSON_SEEN, i);
          setI64(entry, NOTE_LOST, cnt);
        }
        if (open === 0) {
          outValues.write(1 + cnt);
          fsh_rt_free(starts as MutPtr<u8>);
          fsh_rt_free(inside as MutPtr<u8>);
          return i;
        }
        inside.offset(open - 1).write(inside.offset(open - 1).read() + cnt);
      }
    }
    while (open > 0) {
      open -= 1;
      noteDown(r, starts.offset(open).read(), nullPtr<u8>(), FSH_JSON_SEEN, n);
    }
    fsh_rt_free(starts as MutPtr<u8>);
    fsh_rt_free(inside as MutPtr<u8>);
    return n;
  }
}

// Union descriptor decoding (varint 6-bit chunks).
function readDescCount(dPtr: MutPtr<Ptr<u8>>): i64 {
  let n: i64 = 0;
  let shift: i64 = 0;
  unsafe {
    let d = dPtr.read();
    while (true) {
      const c = d.read() as i64;
      d = d.offset(1);
      n = n | ((c & 63) << shift);
      if ((c & 64) === 0) {
        dPtr.write(d);
        return n;
      }
      shift += 6;
    }
  }
}

function readDescKinds(dPtr: MutPtr<Ptr<u8>>): i32 {
  const kinds = readDescCount(dPtr) as i32;
  const size = readDescCount(dPtr);
  unsafe {
    dPtr.write(dPtr.read().offset(size));
  }
  return kinds;
}

function readDescNamed(
  dPtr: MutPtr<Ptr<u8>>,
  text: Ptr<u8>,
  length: i64,
): boolean {
  const n = readDescCount(dPtr);
  unsafe {
    const name = dPtr.read();
    dPtr.write(name.offset(n));
    return n === length && memEq(name, text, n);
  }
}

function decodeLookString(
  r: MutPtr<u8>,
  i: i64,
  end: i64,
  outLen: MutPtr<i64>,
  outBlock: MutPtr<MutPtr<u8>>,
): Ptr<u8> {
  unsafe {
    outBlock.write(nullPtr<u8>() as MutPtr<u8>);
    const n = getI64(r, R_N);
    if (end > n) return nullPtr<u8>();
    const p = getPtr(r, R_P);
    const rawLen = end - i - 2;
    let hasBackslash = false;
    for (let k = i; k < end; k++) {
      if ((p.offset(k).read() as i32) === 92) {
        hasBackslash = true;
        break;
      }
    }
    if (!hasBackslash) {
      outLen.write(rawLen);
      return p.offset(i + 1);
    }
    let readStr: Ptr<u8> = nullPtr<u8>();
    setI64(r, R_AT, i);
    if (fsh_rt_json_text(r, mutPtrOf(readStr), cString("string")) === 0) {
      return nullPtr<u8>();
    }
    let small: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
    let sLen: i64 = 0;
    const sBytes = openFshStr(readStr, mutPtrOf(small[0]), mutPtrOf(sLen));
    const block = fsh_rt_alloc(sLen + 1);
    if (sLen > 0) memCopy(block, sBytes, sLen);
    block.offset(sLen).write(0);
    fsh_rt_str_release(readStr);
    outLen.write(sLen);
    outBlock.write(block);
    return block as Ptr<u8>;
  }
}

function matchLookLiteral(
  r: MutPtr<u8>,
  dPtr: MutPtr<Ptr<u8>>,
  literals: i64,
  i: i64,
  kind: i32,
): boolean {
  unsafe {
    const nullCStr = cString("null");
    const trueCStr = cString("true");
    const falseCStr = cString("false");
    let block: MutPtr<u8> = nullPtr<u8>() as MutPtr<u8>;
    let text: Ptr<u8> = nullPtr<u8>();
    let length: i64 = 0;
    setI64(r, R_AT, i);
    let numBlock: MutPtr<u8> = nullPtr<u8>() as MutPtr<u8>;
    if (kind === FSH_JSON_NULL) {
      text = nullCStr;
      length = 4;
    } else if (kind === FSH_JSON_BOOL) {
      const isTrue = (getPtr(r, R_P).offset(i).read() as i32) === 116;
      text = isTrue ? trueCStr : falseCStr;
      length = isTrue ? 4 : 5;
    } else if (kind === FSH_JSON_STRING) {
      text = decodeLookString(
        r,
        i,
        pastString(r, i),
        mutPtrOf(length),
        mutPtrOf(block),
      );
    } else {
      let whole: i128 = 0;
      if (fsh_rt_json_int(r, mutPtrOf(whole), 64, 1, cString("i64")) !== 0) {
        const s = `${whole as i64}`;
        const cs = cString(s);
        length = cStrLen(cs);
        numBlock = dupCString(cs, length);
        text = numBlock as Ptr<u8>;
      }
    }
    let found = false;
    for (let l: i64 = 0; l < literals; l++) {
      const ofKind = readDescCount(dPtr) as i32;
      const cmpPtr = isNullPtr(text) ? emptyCStrPtr() : text;
      const matched = readDescNamed(dPtr, cmpPtr, length);
      if (matched && !isNullPtr(text) && ofKind === kind) found = true;
    }
    if (!isNullMutPtr(block)) fsh_rt_free(block);
    if (!isNullMutPtr(numBlock)) fsh_rt_free(numBlock);
    return found;
  }
}

function ruleOutMember(u: MutPtr<u8>, m: i32): void {
  setI64(u, U_COST + (m as usize) * 8, -1);
  setI32(u, U_LEFT, getI32(u, U_LEFT) - 1);
}

// Popcount of a 64-bit mask.
function popcount64(x: u64): i64 {
  let v = x;
  let c: i64 = 0;
  while (v !== 0) {
    v = v & (v - 1);
    c += 1;
  }
  return c;
}

// Object lookahead (`fsh_json_look`): walks object keys once to rule out impossible union members
// and compute minimum lost-value cost bounds before backtracking.
function unionLook(r: MutPtr<u8>, u: MutPtr<u8>, of: Ptr<u8>): void {
  const members = getI32(u, U_MEMBERS) as i64;
  if (members <= 0) return;
  unsafe {
    const hasFields = fsh_rt_alloc(members);
    const reqMask = fsh_rt_alloc(members * 8) as MutPtr<u64>;
    const absMask = fsh_rt_alloc(members * 8) as MutPtr<u64>;
    const seenReq = fsh_rt_alloc(members * 8) as MutPtr<u64>;
    const seenOpt = fsh_rt_alloc(members * 8) as MutPtr<u64>;
    const readValues = fsh_rt_alloc(members * 8) as MutPtr<i64>;
    const emptyCnt = fsh_rt_alloc(members * 8) as MutPtr<i64>;
    const bodyPtrs = fsh_rt_alloc(members * 8) as MutPtr<Ptr<u8>>;
    const fieldCounts = fsh_rt_alloc(members * 8) as MutPtr<i64>;
    memZero(hasFields, members);
    memZero(reqMask as MutPtr<u8>, members * 8);
    memZero(absMask as MutPtr<u8>, members * 8);
    memZero(seenReq as MutPtr<u8>, members * 8);
    memZero(seenOpt as MutPtr<u8>, members * 8);
    memZero(readValues as MutPtr<u8>, members * 8);
    memZero(emptyCnt as MutPtr<u8>, members * 8);

    // Pre-scan member bodies to record field counts and required/absent bitmasks.
    let d = of;
    readDescCount(mutPtrOf(d));
    for (let m: i64 = 0; m < members; m++) {
      readDescCount(mutPtrOf(d));
      const size = readDescCount(mutPtrOf(d));
      let body = d;
      d = d.offset(size);
      const fields = readDescCount(mutPtrOf(body));
      bodyPtrs.offset(m).write(body);
      fieldCounts.offset(m).write(fields);
      hasFields.offset(m).write(fields > 0 ? 1 : 0);
      let needed: u64 = 0;
      let absent: u64 = 0;
      for (let f: i64 = 0; f < fields; f++) {
        const flags = readDescCount(mutPtrOf(body)) as i32;
        const literals = readDescCount(mutPtrOf(body));
        const nlen = readDescCount(mutPtrOf(body));
        body = body.offset(nlen);
        for (let l: i64 = 0; l < literals; l++) {
          readDescCount(mutPtrOf(body));
          const llen = readDescCount(mutPtrOf(body));
          body = body.offset(llen);
        }
        if ((flags & FSH_JSON_NEEDED) !== 0) {
          if (needed < 64) {
            reqMask
              .offset(m)
              .write(reqMask.offset(m).read() | ((1 as u64) << needed));
          }
          needed += 1;
        }
        if ((flags & FSH_JSON_ABSENT) !== 0) {
          if (absent < 64) {
            absMask
              .offset(m)
              .write(absMask.offset(m).read() | ((1 as u64) << absent));
          }
          absent += 1;
        }
      }
    }

    const p = getPtr(r, R_P);
    const n = getI64(r, R_N);
    let totalValues: i64 = 0;
    let i = getI64(u, U_START) + 1;
    let whole = false;
    while (getI32(u, U_LEFT) > 1) {
      while (i < n && jsonIsBlank(p.offset(i).read() as i32)) i += 1;
      if (i >= n || (p.offset(i).read() as i32) !== 34) {
        whole = i < n && (p.offset(i).read() as i32) === 125;
        break;
      }
      const end = pastString(r, i);
      let keyLen: i64 = 0;
      let keyBlock: MutPtr<u8> = nullPtr<u8>() as MutPtr<u8>;
      const key = decodeLookString(
        r,
        i,
        end,
        mutPtrOf(keyLen),
        mutPtrOf(keyBlock),
      );
      i = end;
      while (i < n && jsonIsBlank(p.offset(i).read() as i32)) i += 1;
      if (isNullPtr(key) || i >= n || (p.offset(i).read() as i32) !== 58) {
        if (!isNullMutPtr(keyBlock)) fsh_rt_free(keyBlock);
        break;
      }
      i += 1;
      while (i < n && jsonIsBlank(p.offset(i).read() as i32)) i += 1;
      const kind = i < n ? jsonKindOfByte(p.offset(i).read() as i32) : 0;

      // Match key against active members' fields.
      const matchedMembers = fsh_rt_alloc(members);
      memZero(matchedMembers, members);
      for (let m: i64 = 0; m < members; m++) {
        if (getI64(u, U_COST + (m as usize) * 8) < 0) continue;
        const fields = fieldCounts.offset(m).read();
        if (fields === 0) continue;
        let body = bodyPtrs.offset(m).read();
        let reqIdx: u64 = 0;
        let optIdx: u64 = 0;
        for (let f: i64 = 0; f < fields; f++) {
          const flags = readDescCount(mutPtrOf(body)) as i32;
          const literals = readDescCount(mutPtrOf(body));
          const nlen = readDescCount(mutPtrOf(body));
          const fname = body;
          body = body.offset(nlen);
          const litPtr = body;
          for (let l: i64 = 0; l < literals; l++) {
            readDescCount(mutPtrOf(body));
            const llen = readDescCount(mutPtrOf(body));
            body = body.offset(llen);
          }
          let rBit: i64 = -1;
          let oBit: i64 = -1;
          if ((flags & FSH_JSON_NEEDED) !== 0) {
            if (reqIdx < 64) rBit = reqIdx as i64;
            reqIdx += 1;
          }
          if ((flags & FSH_JSON_ABSENT) !== 0) {
            if (optIdx < 64) oBit = optIdx as i64;
            optIdx += 1;
          }
          if (nlen === keyLen && memEq(fname, key, keyLen)) {
            if (rBit >= 0) {
              seenReq
                .offset(m)
                .write(
                  seenReq.offset(m).read() | ((1 as u64) << (rBit as u64)),
                );
            }
            if (oBit >= 0) {
              seenOpt
                .offset(m)
                .write(
                  seenOpt.offset(m).read() | ((1 as u64) << (oBit as u64)),
                );
            }
            if ((flags & kind) === 0) {
              ruleOutMember(u, m as i32);
              break;
            }
            if (literals > 0) {
              let lp = litPtr;
              if (!matchLookLiteral(r, mutPtrOf(lp), literals, i, kind)) {
                ruleOutMember(u, m as i32);
                break;
              }
            }
            if ((flags & FSH_JSON_OMIT) !== 0 && kind === FSH_JSON_NULL) {
              emptyCnt.offset(m).write(emptyCnt.offset(m).read() + 1);
            }
            matchedMembers.offset(m).write(1);
            break;
          }
        }
      }
      if (!isNullMutPtr(keyBlock)) fsh_rt_free(keyBlock);
      if (getI32(u, U_LEFT) <= 1) {
        fsh_rt_free(matchedMembers);
        break;
      }
      let values: i64 = 0;
      i = pastValue(r, i, mutPtrOf(values));
      totalValues += values;
      for (let m: i64 = 0; m < members; m++) {
        if (
          matchedMembers.offset(m).read() !== 0 &&
          getI64(u, U_COST + (m as usize) * 8) >= 0
        ) {
          readValues.offset(m).write(readValues.offset(m).read() + values);
        }
      }
      fsh_rt_free(matchedMembers);
      while (i < n && jsonIsBlank(p.offset(i).read() as i32)) i += 1;
      if (i < n && (p.offset(i).read() as i32) === 44) {
        i += 1;
      } else if (i >= n || (p.offset(i).read() as i32) !== 125) {
        break;
      }
    }

    for (let m: i64 = 0; m < members; m++) {
      if (
        getI64(u, U_COST + (m as usize) * 8) < 0 ||
        hasFields.offset(m).read() === 0
      ) {
        continue;
      }
      if (
        whole &&
        (seenReq.offset(m).read() & reqMask.offset(m).read()) !==
          reqMask.offset(m).read()
      ) {
        ruleOutMember(u, m as i32);
        continue;
      }
      const absentCost: i64 = whole
        ? popcount64(absMask.offset(m).read() & ~seenOpt.offset(m).read())
        : 0;
      setI64(
        u,
        U_COST + (m as usize) * 8,
        FSH_JSON_LOST * (totalValues - readValues.offset(m).read()) +
          emptyCnt.offset(m).read() +
          absentCost,
      );
    }

    fsh_rt_free(hasFields);
    fsh_rt_free(reqMask as MutPtr<u8>);
    fsh_rt_free(absMask as MutPtr<u8>);
    fsh_rt_free(seenReq as MutPtr<u8>);
    fsh_rt_free(seenOpt as MutPtr<u8>);
    fsh_rt_free(readValues as MutPtr<u8>);
    fsh_rt_free(emptyCnt as MutPtr<u8>);
    fsh_rt_free(bodyPtrs as MutPtr<u8>);
    fsh_rt_free(fieldCounts as MutPtr<u8>);
  }
}

function unionNextMember(u: MutPtr<u8>): i32 {
  const members = getI32(u, U_MEMBERS);
  if (getI32(u, U_LOUD) !== 0) {
    const m = getI32(u, U_MEMBER) + 1;
    setI32(u, U_MEMBER, m);
    return m < members ? m : -1;
  }
  const curMember = getI32(u, U_MEMBER);
  const last = curMember < 0 ? 0 : getI64(u, U_COST + (curMember as usize) * 8);
  let next: i32 = -1;
  let nextCost: i64 = 0;
  for (let m: i32 = 0; m < members; m++) {
    const c = getI64(u, U_COST + (m as usize) * 8);
    if (c < last || (c === last && m <= curMember)) continue;
    if (next < 0 || c < nextCost) {
      next = m;
      nextCost = c;
    }
  }
  const best = getI32(u, U_BEST);
  const least = getI64(u, U_LEAST);
  if (
    next < 0 ||
    (best >= 0 && (nextCost > least || (nextCost === least && next > best)))
  ) {
    return -1;
  }
  setI32(u, U_MEMBER, next);
  return next;
}

function unionSettle(r: MutPtr<u8>, what: Ptr<u8>): void {
  const err = getMutPtr(r, R_ERROR);
  if (
    isNullMutPtr(err) ||
    getI32(r, R_WEAK) === 0 ||
    getI64(r, R_ERROR_AT) !== getI64(r, R_AT)
  ) {
    return;
  }
  releaseMessage(err);
  unsafe {
    setMutPtr(r, R_ERROR, nullPtr<u8>() as MutPtr<u8>);
  }
  expectedError(r, what, 1);
  setI32(r, R_SETTLED, 1);
}

function unionAgain(r: MutPtr<u8>, u: MutPtr<u8>): boolean {
  const start = getI64(u, U_START);
  if (start >= getI64(r, R_N)) return false;
  const k = jsonKindOfByte(
    unsafe { getPtr(r, R_P).offset(start).read() as i32 },
  );
  return (k & (FSH_JSON_OBJECT | FSH_JSON_ARRAY)) !== 0;
}

function unionLeave(r: MutPtr<u8>, u: MutPtr<u8>): void {
  setI32(r, R_UNIONS, getI32(r, R_UNIONS) - 1);
  setI32(r, R_RETRIED, getI32(r, R_RETRIED) - getI32(u, U_RETRIED));
}

function unionAloud(r: MutPtr<u8>, u: MutPtr<u8>): i32 {
  setI32(u, U_LOUD, 1);
  if (getI32(u, U_RETRIED) === 0) {
    setI32(r, R_RETRIED, getI32(r, R_RETRIED) + 1);
    setI32(u, U_RETRIED, 1);
  }
  setI32(u, U_MEMBER, -1);
  setMutPtr(u, U_ERROR, getMutPtr(r, R_ERROR));
  setI64(u, U_ERROR_AT, getI64(r, R_ERROR_AT));
  setI32(u, U_WEAK, getI32(r, R_WEAK));
  setI32(u, U_SETTLED, getI32(r, R_SETTLED));
  setI32(u, U_FORGOT, getI32(r, R_FORGOT));
  unsafe {
    setMutPtr(r, R_ERROR, nullPtr<u8>() as MutPtr<u8>);
  }
  setI64(r, R_ERROR_AT, -1);
  setI32(r, R_WEAK, 0);
  setI32(r, R_SETTLED, 0);
  setI32(r, R_FORGOT, 0);
  return unionNextMember(u);
}

function unionFailed(r: MutPtr<u8>, u: MutPtr<u8>): i32 {
  const uErr = getMutPtr(u, U_ERROR);
  const rErrAt = getI64(r, R_ERROR_AT);
  const uErrAt = getI64(u, U_ERROR_AT);
  const ours =
    getI32(r, R_FORGOT) !== 0 ||
    isNullMutPtr(uErr) ||
    rErrAt > uErrAt ||
    (rErrAt === uErrAt &&
      getI32(u, U_WEAK) !== 0 &&
      (getI32(r, R_WEAK) === 0 || getI32(r, R_SETTLED) !== 0));
  if (ours) {
    releaseMessage(uErr);
  } else {
    releaseMessage(getMutPtr(r, R_ERROR));
    setMutPtr(r, R_ERROR, uErr);
    setI64(r, R_ERROR_AT, uErrAt);
    setI32(r, R_WEAK, getI32(u, U_WEAK));
    setI32(r, R_SETTLED, getI32(u, U_SETTLED));
  }
  if (getI32(u, U_FORGOT) !== 0) setI32(r, R_FORGOT, 1);
  unionLeave(r, u);
  return -1;
}

function unionBest(r: MutPtr<u8>, u: MutPtr<u8>, of: Ptr<u8>): i32 {
  const best = getI32(u, U_BEST);
  setI32(u, U_SETTLED_ON, 1);
  setI32(u, U_MEMBER, best);
  if (getI32(r, R_DRY) === 0) return best;
  if (unionAgain(r, u)) {
    const entry = noteDown(
      r,
      getI64(u, U_START),
      of,
      ((best as i64) << 1) | 1,
      getI64(u, U_END),
    );
    setI64(entry, NOTE_LOST, getI64(u, U_LEAST));
  }
  if (getI32(u, U_DRY) !== 0) {
    setI32(r, R_DRY, 0);
    setI32(u, U_DRY, 0);
    return best;
  }
  setI64(r, R_AT, getI64(u, U_END));
  setI64(r, R_LOST, getI64(u, U_BEFORE) + getI64(u, U_LEAST));
  setI32(r, R_QUIET, getI32(r, R_QUIET) - 1);
  unionLeave(r, u);
  return getI32(u, U_MEMBERS);
}

function unionAfter(
  r: MutPtr<u8>,
  u: MutPtr<u8>,
  of: Ptr<u8>,
  what: Ptr<u8>,
): i32 {
  setI64(r, R_LOST, getI64(u, U_BEFORE));
  if (getI32(r, R_SPENT) !== 0) {
    if (getI32(u, U_LOUD) !== 0) releaseMessage(getMutPtr(u, U_ERROR));
    else setI32(r, R_QUIET, getI32(r, R_QUIET) - 1);
    if (getI32(u, U_DRY) !== 0) setI32(r, R_DRY, 0);
    unionLeave(r, u);
    return -1;
  }
  const m = unionNextMember(u);
  if (m >= 0) return m;
  if (getI32(u, U_BEST) >= 0) return unionBest(r, u, of);
  if (getI32(u, U_LOUD) === 0) {
    if (getI32(u, U_DRY) !== 0) setI32(r, R_DRY, 0);
    const nextQuiet = getI32(r, R_QUIET) - 1;
    setI32(r, R_QUIET, nextQuiet);
    if (nextQuiet === 0) return unionAloud(r, u);
    if (unionAgain(r, u)) {
      noteDown(r, getI64(u, U_START), of, FSH_JSON_NONE, 0);
    }
    unionLeave(r, u);
    return -1;
  }
  setI64(r, R_AT, getI64(u, U_START));
  unionSettle(r, what);
  if (
    getI64(r, R_COLLECT_LIMIT) > 0 &&
    getI32(r, R_UNIONS) === 1 &&
    !isNullMutPtr(getMutPtr(r, R_ERROR))
  ) {
    unsafe {
      let pathPtr: Ptr<u8> = nullPtr<u8>();
      let pathLen: i64 = 0;
      stripPathBytes(
        getMutPtr(r, R_PATH) as Ptr<u8>,
        getI64(r, R_PATH_LEN),
        mutPtrOf(pathPtr),
        mutPtrOf(pathLen),
      );
      recordIssue(r, pathPtr, pathLen, what, getMutPtr(r, R_ERROR) as Ptr<u8>);
    }
  }
  if (
    !isNullMutPtr(getMutPtr(r, R_ERROR)) &&
    getI32(r, R_UNIONS) > 1 &&
    unionAgain(r, u)
  ) {
    unsafe {
      const f = fsh_rt_alloc(FAIL_SIZE);
      setMutPtr(f, FAIL_ERROR, retainMessage(getMutPtr(r, R_ERROR)));
      setI64(f, FAIL_ERROR_AT, getI64(r, R_ERROR_AT));
      setI32(f, FAIL_WEAK, getI32(r, R_WEAK));
      setI32(f, FAIL_SETTLED, getI32(r, R_SETTLED));
      setI32(f, FAIL_FORGOT, getI32(r, R_FORGOT));
      noteDown(r, getI64(u, U_START), of, f as usize as i64, 0);
    }
  }
  return unionFailed(r, u);
}

export function fsh_rt_json_union(
  r: MutPtr<u8>,
  u: MutPtr<u8>,
  of: Ptr<u8>,
  what: Ptr<u8>,
): i32 {
  unsafe {
    fsh_rt_json_save(r, u as MutPtr<i64>);
    const kind = jsonKindOfByte(fsh_rt_json_peek(r));
    setI64(u, U_START, getI64(r, R_AT));
    let d = of;
    const members = readDescCount(mutPtrOf(d)) as i32;
    setI32(u, U_MEMBERS, members);
    setI32(u, U_LEFT, members);
    setI32(u, U_MEMBER, -1);
    setI32(u, U_LOUD, 0);
    setI32(u, U_DRY, 0);
    setI32(u, U_RETRIED, 0);
    setI32(u, U_SETTLED_ON, 0);
    setI32(u, U_BEST, -1);
    setI64(u, U_BEFORE, getI64(r, R_LOST));
    setI64(u, U_LEAST, 0);
    setI64(u, U_END, 0);
    setMutPtr(u, U_ERROR, nullPtr<u8>() as MutPtr<u8>);
    setI64(u, U_ERROR_AT, -1);
    for (let m: i32 = 0; m < members; m++) {
      setI64(u, U_COST + (m as usize) * 8, 0);
    }
    setI32(r, R_UNIONS, getI32(r, R_UNIONS) + 1);

    let known: i64 = 0;
    let noteEnd: i64 = 0;
    let noteLost: i64 = 0;
    if (unionAgain(r, u)) {
      const note = noteKnown(r, getI64(u, U_START), of);
      if (!isNullMutPtr(note)) {
        known = getI64(note, NOTE_VALUE);
        noteEnd = getI64(note, NOTE_END);
        noteLost = getI64(note, NOTE_LOST);
      }
    }
    if ((known & 1) !== 0 && getI32(r, R_DRY) !== 0) {
      setI32(r, R_UNIONS, getI32(r, R_UNIONS) - 1);
      setI64(r, R_AT, noteEnd);
      setI64(r, R_LOST, getI64(r, R_LOST) + noteLost);
      return members;
    }
    setI64(r, R_AT, getI64(u, U_MARK0));
    if ((known & 1) !== 0) {
      setI32(r, R_QUIET, getI32(r, R_QUIET) + 1);
      setI32(u, U_SETTLED_ON, 1);
      const chosen = (known >> 1) as i32;
      setI32(u, U_MEMBER, chosen);
      return chosen;
    }
    if (known !== 0 && getI32(r, R_QUIET) !== 0) {
      setI32(r, R_UNIONS, getI32(r, R_UNIONS) - 1);
      return -1;
    }
    if (known === FSH_JSON_NONE) return unionAloud(r, u);
    if (known !== 0) {
      const f = known as usize as MutPtr<u8>;
      unionAloud(r, u);
      setMutPtr(r, R_ERROR, retainMessage(getMutPtr(f, FAIL_ERROR)));
      setI64(r, R_ERROR_AT, getI64(f, FAIL_ERROR_AT));
      setI32(r, R_WEAK, getI32(f, FAIL_WEAK));
      setI32(r, R_SETTLED, getI32(f, FAIL_SETTLED));
      setI32(r, R_FORGOT, getI32(f, FAIL_FORGOT));
      return unionFailed(r, u);
    }

    setI32(r, R_QUIET, getI32(r, R_QUIET) + 1);
    for (let m: i32 = 0; m < members; m++) {
      const mk = readDescKinds(mutPtrOf(d));
      if ((mk & kind) === 0) ruleOutMember(u, m);
    }
    if (kind === FSH_JSON_OBJECT && getI32(u, U_LEFT) > 1) {
      unionLook(r, u, of);
      setI64(r, R_AT, getI64(u, U_MARK0));
    }
    if (getI32(u, U_LEFT) > 1) {
      if (
        getI32(r, R_RETRIED) !== 0 &&
        getI32(r, R_DRY) === 0 &&
        unionAgain(r, u)
      ) {
        setI32(r, R_DRY, 1);
        setI32(u, U_DRY, 1);
      }
      if (getI32(u, U_RETRIED) === 0) {
        setI32(r, R_RETRIED, getI32(r, R_RETRIED) + 1);
        setI32(u, U_RETRIED, 1);
      }
    }
    return unionAfter(r, u, of, what);
  }
}

export function fsh_rt_json_lost(
  r: MutPtr<u8>,
  u: MutPtr<u8>,
  of: Ptr<u8>,
  what: Ptr<u8>,
): i32 {
  unsafe {
    fsh_rt_json_restore(r, u as Ptr<i64>);
  }
  return unionAfter(r, u, of, what);
}

export function fsh_rt_json_won(
  r: MutPtr<u8>,
  u: MutPtr<u8>,
  of: Ptr<u8>,
): i32 {
  const lost = getI64(r, R_LOST) - getI64(u, U_BEFORE);
  const member = getI32(u, U_MEMBER);
  if (lost !== 0 && getI32(u, U_SETTLED_ON) === 0 && getI32(u, U_LEFT) > 1) {
    const best = getI32(u, U_BEST);
    const least = getI64(u, U_LEAST);
    if (best < 0 || lost < least || (lost === least && member < best)) {
      setI32(u, U_BEST, member);
      setI64(u, U_LEAST, lost);
      setI64(u, U_END, getI64(r, R_AT));
    }
    const m = unionNextMember(u);
    if (m >= 0) {
      unsafe {
        fsh_rt_json_restore(r, u as Ptr<i64>);
      }
      setI64(r, R_LOST, getI64(u, U_BEFORE));
      if (getI32(r, R_DRY) === 0 && unionAgain(r, u)) {
        setI32(r, R_DRY, 1);
        setI32(u, U_DRY, 1);
      }
      return m;
    }
    if (getI32(u, U_BEST) !== member) {
      unsafe {
        fsh_rt_json_restore(r, u as Ptr<i64>);
      }
      setI64(r, R_LOST, getI64(u, U_BEFORE));
      return unionBest(r, u, of);
    }
  }
  if (getI32(r, R_DRY) !== 0 && unionAgain(r, u)) {
    const entry = noteDown(
      r,
      getI64(u, U_START),
      of,
      ((member as i64) << 1) | 1,
      getI64(r, R_AT),
    );
    setI64(entry, NOTE_LOST, lost);
  }
  if (getI32(u, U_DRY) !== 0) {
    setI32(r, R_DRY, 0);
    setI32(u, U_DRY, 0);
    unsafe {
      fsh_rt_json_restore(r, u as Ptr<i64>);
    }
    setI64(r, R_LOST, getI64(u, U_BEFORE));
    setI32(u, U_SETTLED_ON, 1);
    return member;
  }
  if (getI32(u, U_LOUD) === 0) {
    setI32(r, R_QUIET, getI32(r, R_QUIET) - 1);
  }
  unionLeave(r, u);
  if (getI32(r, R_DRY) !== 0) return getI32(u, U_MEMBERS);
  if (getI32(r, R_QUIET) === 0) forgetError(r);
  return -1;
}

export function fsh_rt_json_end(r: MutPtr<u8>): i32 {
  if (fsh_rt_json_peek(r) < 0) return 1;
  const at = getI64(r, R_AT);
  const msg = allocMessageFromFish(
    `Unexpected non-whitespace character after JSON at position ${at}`,
  );
  return setError(r, msg);
}

export function fsh_rt_json_peek_version(r: MutPtr<u8>): i64 {
  unsafe {
    let mark: FixedArray<i64, 3> = [0, 0, 0];
    const savedLost = getI64(r, R_LOST);
    fsh_rt_json_save(r, mutPtrOf(mark[0]));
    if (fsh_rt_json_peek(r) !== 123) {
      fsh_rt_json_restore(r, ptrOf(mark[0]));
      setI64(r, R_LOST, savedLost);
      return -1;
    }
    const savedErr = getMutPtr(r, R_ERROR);
    const savedErrAt = getI64(r, R_ERROR_AT);
    const savedWeak = getI32(r, R_WEAK);
    const savedSettled = getI32(r, R_SETTLED);
    setMutPtr(r, R_ERROR, nullPtr<u8>() as MutPtr<u8>);
    setI64(r, R_ERROR_AT, -1);
    setI32(r, R_WEAK, 0);
    setI32(r, R_SETTLED, 0);
    setI32(r, R_QUIET, getI32(r, R_QUIET) + 1);
    let found: i64 = 0;
    if (fsh_rt_json_open(r, 123, cString("object")) === 0) {
      found = -1;
    } else {
      let first: i32 = 1;
      while (true) {
        const more = fsh_rt_json_more(r, 125, first);
        first = 0;
        if (more < 0) {
          found = -1;
          break;
        }
        if (more === 0) break;
        let key: Ptr<u8> = nullPtr<u8>();
        if (fsh_rt_json_key(r, mutPtrOf(key)) === 0) {
          found = -1;
          break;
        }
        const isVer = fsh_rt_json_same(key, cString("__v"), 3);
        fsh_rt_str_release(key);
        if (isVer !== 0) {
          let valMark: FixedArray<i64, 3> = [0, 0, 0];
          fsh_rt_json_save(r, mutPtrOf(valMark[0]));
          let val: i128 = 0;
          if (
            fsh_rt_json_int(r, mutPtrOf(val), 64, 1, cString("version")) ===
              0 ||
            val < (1 as i128)
          ) {
            found = -2;
            fsh_rt_json_restore(r, ptrOf(valMark[0]));
            if (fsh_rt_json_skip(r) === 0) {
              found = -1;
              break;
            }
          } else if (found !== -2) {
            found = val as i64;
          }
          continue;
        }
        if (fsh_rt_json_skip(r) === 0) {
          found = -1;
          break;
        }
      }
    }
    setI32(r, R_QUIET, getI32(r, R_QUIET) - 1);
    releaseMessage(getMutPtr(r, R_ERROR));
    setMutPtr(r, R_ERROR, savedErr);
    setI64(r, R_ERROR_AT, savedErrAt);
    setI32(r, R_WEAK, savedWeak);
    setI32(r, R_SETTLED, savedSettled);
    fsh_rt_json_restore(r, ptrOf(mark[0]));
    setI64(r, R_LOST, savedLost);
    return found;
  }
}

export function fsh_rt_json_version_error(
  r: MutPtr<u8>,
  found: i64,
  expected: i64,
): i32 {
  if (getI32(r, R_QUIET) !== 0) return 0;
  const text =
    found === -2
      ? "Invalid version tag '__v': expected a positive integer"
      : `Unsupported record version ${found} (expected at most ${expected})`;
  return setError(r, allocMessageFromFish(text));
}

function dateDigitsPtr(p: Ptr<u8>, len: i64, at: i64, count: i64): i64 {
  if (at < 0 || at + count > len) return -1;
  let n: i64 = 0;
  unsafe {
    for (let i = at; i < at + count; i++) {
      const c = p.offset(i).read() as i32;
      if (c < 48 || c > 57) return -1;
      n = n * 10 + ((c - 48) as i64);
    }
  }
  return n;
}

function dateMonthDaysI64(year: i64, month: i64): i64 {
  if (month === 2) {
    return year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0) ? 29 : 28;
  }
  return month === 4 || month === 6 || month === 9 || month === 11 ? 30 : 31;
}

function dateLocalOffset(ms: i64): i64 {
  const seconds = (ms - (((ms % 1000) + 1000) % 1000)) / 1000;
  return 1000 * unsafe { fsh_rt_utc_offset(seconds) };
}

function dateFromLocal(wall: i64): i64 {
  const before = dateLocalOffset(wall - 86400000);
  const after = dateLocalOffset(wall + 86400000);
  const early = wall - before;
  const late = wall - after;
  const earlyFits = dateLocalOffset(early) === before;
  if (dateLocalOffset(late) === after && (!earlyFits || late < early)) {
    return late;
  }
  return early;
}

function parseIsoDateBytes(p: Ptr<u8>, len: i64, out: MutPtr<i64>): i32 {
  if (len < 4) return 0;
  unsafe {
    const c0 = p.read() as i32;
    const wide = c0 === 43 || c0 === 45;
    let at: i64 = wide ? 7 : 4;
    let year = dateDigitsPtr(p, len, wide ? 1 : 0, wide ? 6 : 4);
    if (year < 0 || (c0 === 45 && year === 0)) return 0;
    if (c0 === 45) year = -year;
    let month: i64 = 1;
    let day: i64 = 1;
    if (at < len && (p.offset(at).read() as i32) === 45) {
      month = dateDigitsPtr(p, len, at + 1, 2);
      at += 3;
      if (at < len && (p.offset(at).read() as i32) === 45) {
        day = dateDigitsPtr(p, len, at + 1, 2);
        at += 3;
      }
    }
    if (
      month < 1 ||
      month > 12 ||
      day < 1 ||
      day > dateMonthDaysI64(year, month)
    ) {
      return 0;
    }
    const date = jsonDateMake(year, month - 1, day, 0, 0, 0, 0);
    if (at === len) {
      if (date < JSON_DATE_MIN_MS || date > JSON_DATE_MAX_MS) return 0;
      out.write(date);
      return 1;
    }
    if (
      at + 6 > len ||
      (p.offset(at).read() as i32) !== 84 ||
      (p.offset(at + 3).read() as i32) !== 58
    ) {
      return 0;
    }
    const hour = dateDigitsPtr(p, len, at + 1, 2);
    const minute = dateDigitsPtr(p, len, at + 4, 2);
    at += 6;
    let second: i64 = 0;
    let ms: i64 = 0;
    if (at < len && (p.offset(at).read() as i32) === 58) {
      second = dateDigitsPtr(p, len, at + 1, 2);
      at += 3;
      if (at < len && (p.offset(at).read() as i32) === 46) {
        const start = at + 1;
        let scale: i64 = 100;
        at = start;
        while (at < len && at - start < 9) {
          const d = dateDigitsPtr(p, len, at, 1);
          if (d < 0) break;
          ms += d * scale;
          scale = scale / 10;
          at += 1;
        }
        if (at === start) return 0;
      }
    }
    if (
      hour < 0 ||
      hour > 24 ||
      minute < 0 ||
      minute > 59 ||
      second < 0 ||
      second > 59 ||
      (hour === 24 && minute + second + ms > 0)
    ) {
      return 0;
    }
    const wall = date + hour * 3600000 + minute * 60000 + second * 1000 + ms;
    const zoneLen = len - at;
    let result: i64 = 0;
    if (zoneLen === 0) {
      result = dateFromLocal(wall);
    } else if (zoneLen === 1 && (p.offset(at).read() as i32) === 90) {
      result = wall;
    } else if (
      zoneLen === 6 &&
      ((p.offset(at).read() as i32) === 43 ||
        (p.offset(at).read() as i32) === 45) &&
      (p.offset(at + 3).read() as i32) === 58
    ) {
      const zh = dateDigitsPtr(p, len, at + 1, 2);
      const zm = dateDigitsPtr(p, len, at + 4, 2);
      if (zh < 0 || zh > 23 || zm < 0 || zm > 59) return 0;
      const offset = (zh * 60 + zm) * 60000;
      result =
        (p.offset(at).read() as i32) === 43 ? wall - offset : wall + offset;
    } else {
      return 0;
    }
    if (result < JSON_DATE_MIN_MS || result > JSON_DATE_MAX_MS) return 0;
    out.write(result);
    return 1;
  }
}

export function fsh_rt_json_date_in(r: MutPtr<u8>, out: MutPtr<i64>): i32 {
  unsafe {
    let mark: FixedArray<i64, 3> = [0, 0, 0];
    fsh_rt_json_save(r, mutPtrOf(mark[0]));
    let s: Ptr<u8> = nullPtr<u8>();
    if (
      fsh_rt_json_text(r, mutPtrOf(s), cString("an ISO 8601 date-time")) === 0
    ) {
      return 0;
    }
    let small: FixedArray<u8, 8> = [0, 0, 0, 0, 0, 0, 0, 0];
    let len: i64 = 0;
    const bytes = openFshStr(s, mutPtrOf(small[0]), mutPtrOf(len));
    let ms: i64 = 0;
    const ok = parseIsoDateBytes(bytes, len, mutPtrOf(ms));
    fsh_rt_str_release(s);
    if (ok === 0) {
      fsh_rt_json_restore(r, ptrOf(mark[0]));
      return fsh_rt_json_unlike(r, cString("an ISO 8601 date-time"));
    }
    out.write(ms);
    return 1;
  }
}
