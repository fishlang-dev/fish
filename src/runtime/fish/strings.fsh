// C-ABI Fish runtime unit for core string operations, matching src/runtime/strings.c.
// Exports only C-ABI fsh_rt_* symbols so this module compiles cleanly as a standalone runtime
// object (`--lib --runtime-unit-obj --emit-obj`).
import {
  joinEnd,
  joinPush,
  joinStart,
  strAppend,
  strAt,
  strAtOrNull,
  strCharAt,
  strCodePointAt,
  strConcat,
  strEndsWith,
  strIndexOf,
  strJoin,
  strLastIndexOf,
  strNext,
  strSlice,
  strStartsWith,
  strSubstring,
  strUnit,
  strUnits,
} from "./strings_core.fsh";

export function fsh_rt_str_next(s: MutPtr<u8>, at: MutPtr<i64>): MutPtr<u8> {
  return strNext(s, at);
}

export function fsh_rt_str_join(parts: Ptr<MutPtr<u8>>, n: i64): MutPtr<u8> {
  return strJoin(parts, n);
}

export function fsh_rt_str_concat(a: MutPtr<u8>, b: MutPtr<u8>): MutPtr<u8> {
  return strConcat(a, b);
}

export function fsh_rt_str_append(
  slot: MutPtr<MutPtr<u8>>,
  read: MutPtr<u8>,
  b: MutPtr<u8>,
): void {
  strAppend(slot, read, b);
}

export function fsh_rt_join_start(): MutPtr<u8> {
  return joinStart();
}

export function fsh_rt_join_push(j: MutPtr<u8>, s: MutPtr<u8>): void {
  joinPush(j, s);
}

export function fsh_rt_join_end(j: MutPtr<u8>): MutPtr<u8> {
  return joinEnd(j);
}

export function fsh_rt_str_units(s: MutPtr<u8>): i64 {
  return strUnits(s);
}

export function fsh_rt_str_unit(s: MutPtr<u8>, i: i64): u16 {
  return strUnit(s, i);
}

export function fsh_rt_str_at(s: MutPtr<u8>, i: i64): MutPtr<u8> {
  return strAt(s, i);
}

export function fsh_rt_str_at_or_null(s: MutPtr<u8>, i: i64): MutPtr<u8> {
  return strAtOrNull(s, i);
}

export function fsh_rt_str_char_at(s: MutPtr<u8>, i: i64): MutPtr<u8> {
  return strCharAt(s, i);
}

export function fsh_rt_str_code_point_at(s: MutPtr<u8>, i: i64): i64 {
  return strCodePointAt(s, i);
}

export function fsh_rt_str_index_of(
  s: MutPtr<u8>,
  needle: MutPtr<u8>,
  from: i64,
): i64 {
  return strIndexOf(s, needle, from);
}

export function fsh_rt_str_last_index_of(
  s: MutPtr<u8>,
  needle: MutPtr<u8>,
  from: i64,
): i64 {
  return strLastIndexOf(s, needle, from);
}

export function fsh_rt_str_starts_with(
  s: MutPtr<u8>,
  needle: MutPtr<u8>,
  position: i64,
): i32 {
  return strStartsWith(s, needle, position);
}

export function fsh_rt_str_ends_with(
  s: MutPtr<u8>,
  needle: MutPtr<u8>,
  end: i64,
): i32 {
  return strEndsWith(s, needle, end);
}

export function fsh_rt_str_slice(
  s: MutPtr<u8>,
  start: i64,
  end: i64,
  ended: i32,
): MutPtr<u8> {
  return strSlice(s, start, end, ended);
}

export function fsh_rt_str_substring(
  s: MutPtr<u8>,
  start: i64,
  end: i64,
  ended: i32,
): MutPtr<u8> {
  return strSubstring(s, start, end, ended);
}
