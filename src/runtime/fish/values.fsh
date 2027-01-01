// C-ABI Fish runtime unit for string transforms, value comparison/hashing, UTF-8 codecs,
// integer decimal formatting, Dyn refcounting, closure identity, and Symbol registry,
// matching src/runtime/values.c. Exports only C-ABI fsh_rt_* symbols.
import {
  dynAlloc,
  dynFree,
  dynRelease,
  dynRetain,
  fnNextId,
  rustStr,
  rustStrBytes,
  strCompare,
  strCString,
  strFromCString,
  strFromI64,
  strFromPoints,
  strFromU64,
  strFromUnits,
  strHash,
  strPad,
  strRepeat,
  strReplace,
  strReplaceAll,
  strTrim,
  symbolDescription,
  symbolFor,
  symbolKeyFor,
  symbolNew,
  symbolToString,
  utf8Decode,
  utf8Encode,
} from "./strings_core.fsh";

export function fsh_rt_str_trim(s: MutPtr<u8>, sides: i32): MutPtr<u8> {
  return strTrim(s, sides);
}

export function fsh_rt_str_replace(
  s: MutPtr<u8>,
  pattern: MutPtr<u8>,
  replacement: MutPtr<u8>,
): MutPtr<u8> {
  return strReplace(s, pattern, replacement);
}

export function fsh_rt_str_replace_all(
  s: MutPtr<u8>,
  pattern: MutPtr<u8>,
  replacement: MutPtr<u8>,
): MutPtr<u8> {
  return strReplaceAll(s, pattern, replacement);
}

export function fsh_rt_str_from_units(units: Ptr<u16>, n: i64): MutPtr<u8> {
  return strFromUnits(units, n);
}

export function fsh_rt_str_from_points(
  points: Ptr<u32>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8> {
  return strFromPoints(points, n, where);
}

export function fsh_rt_str_repeat(
  s: MutPtr<u8>,
  count: i64,
  at: Ptr<u8>,
): MutPtr<u8> {
  return strRepeat(s, count, at);
}

export function fsh_rt_str_pad(
  s: MutPtr<u8>,
  length: i64,
  fill: MutPtr<u8>,
  start: i32,
  at: Ptr<u8>,
): MutPtr<u8> {
  return strPad(s, length, fill, start, at);
}

export function fsh_rt_rust_str_bytes(
  s: MutPtr<u8>,
  length: MutPtr<i64>,
): Ptr<u8> {
  return rustStrBytes(s, length);
}

export function fsh_rt_rust_str(bytes: Ptr<u8>, length: i64): MutPtr<u8> {
  return rustStr(bytes, length);
}

export function fsh_rt_str_compare(a: MutPtr<u8>, b: MutPtr<u8>): i32 {
  return strCompare(a, b);
}

export function fsh_rt_str_hash(s: MutPtr<u8>, seed: u32): u32 {
  return strHash(s, seed);
}

export function fsh_rt_str_cstring(s: MutPtr<u8>): MutPtr<u8> {
  return strCString(s);
}

export function fsh_rt_str_from_cstring(c: Ptr<u8>): MutPtr<u8> {
  return strFromCString(c);
}

export function fsh_rt_utf8_decode(bytes: MutPtr<u8>): MutPtr<u8> {
  return utf8Decode(bytes);
}

export function fsh_rt_utf8_encode(out: MutPtr<u8>, s: MutPtr<u8>): void {
  utf8Encode(out, s);
}

export function fsh_rt_str_from_i64(v: i64): MutPtr<u8> {
  return strFromI64(v);
}

export function fsh_rt_str_from_u64(v: u64): MutPtr<u8> {
  return strFromU64(v);
}

export function fsh_rt_dyn_alloc(size: i64): MutPtr<u8> {
  return dynAlloc(size);
}

export function fsh_rt_dyn_retain(p: MutPtr<u8>): MutPtr<u8> {
  return dynRetain(p);
}

export function fsh_rt_dyn_release(p: MutPtr<u8>): boolean {
  return dynRelease(p);
}

export function fsh_rt_dyn_free(p: MutPtr<u8>): void {
  dynFree(p);
}

export function fsh_rt_fn_next_id(): u64 {
  return fnNextId();
}

export function fsh_rt_symbol_new(hasDesc: i32, desc: MutPtr<u8>): i64 {
  return symbolNew(hasDesc, desc);
}

export function fsh_rt_symbol_for(key: MutPtr<u8>): i64 {
  return symbolFor(key);
}

export function fsh_rt_symbol_description(id: i64): MutPtr<u8> {
  return symbolDescription(id);
}

export function fsh_rt_symbol_key_for(id: i64): MutPtr<u8> {
  return symbolKeyFor(id);
}

export function fsh_rt_symbol_to_string(id: i64): MutPtr<u8> {
  return symbolToString(id);
}
