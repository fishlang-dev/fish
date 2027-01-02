// C-ABI Fish runtime unit for regular expressions, matching src/runtime/regex.c.
// Exports only C-ABI fsh_rt_regex_* symbols so this module compiles cleanly as a
// standalone runtime object (`--lib --runtime-unit-obj --emit-obj`).
import {
  regexCapture,
  regexCaptures,
  regexClose,
  regexFinish,
  regexIter,
  regexMatch,
  regexMatchAll,
  regexMatchAny,
  regexMatchAt,
  regexNew,
  regexNext,
  regexPut,
  regexPutPattern,
  regexRelease,
  regexRetain,
  regexSearch,
  regexSlots,
  regexSplit,
  regexTest,
  regexTestAt,
} from "./regex_core.fsh";

export function fsh_rt_regex_match_at(
  code: Ptr<i32>,
  s: MutPtr<u8>,
  from: i64,
  out: MutPtr<i64>,
): i32 {
  return regexMatchAt(code, s, from, out);
}

export function fsh_rt_regex_match(
  code: Ptr<i32>,
  s: MutPtr<u8>,
  out: MutPtr<i64>,
): i32 {
  return regexMatch(code, s, out);
}

export function fsh_rt_regex_test_at(
  code: Ptr<i32>,
  s: MutPtr<u8>,
  from: i64,
): i32 {
  return regexTestAt(code, s, from);
}

export function fsh_rt_regex_test(code: Ptr<i32>, s: MutPtr<u8>): i32 {
  return regexTest(code, s);
}

export function fsh_rt_regex_iter(
  code: Ptr<i32>,
  s: MutPtr<u8>,
  global: i32,
): MutPtr<u8> {
  return regexIter(code, s, global);
}

export function fsh_rt_regex_next(it: MutPtr<u8>): i32 {
  return regexNext(it);
}

export function fsh_rt_regex_slots(it: MutPtr<u8>): MutPtr<i64> {
  return regexSlots(it);
}

export function fsh_rt_regex_capture(it: MutPtr<u8>, group: i64): MutPtr<u8> {
  return regexCapture(it, group);
}

export function fsh_rt_regex_put(
  it: MutPtr<u8>,
  replacement: MutPtr<u8>,
): void {
  regexPut(it, replacement);
}

export function fsh_rt_regex_put_pattern(
  it: MutPtr<u8>,
  pattern: MutPtr<u8>,
): void {
  regexPutPattern(it, pattern);
}

export function fsh_rt_regex_finish(it: MutPtr<u8>): MutPtr<u8> {
  return regexFinish(it);
}

export function fsh_rt_regex_close(it: MutPtr<u8>): void {
  regexClose(it);
}

export function fsh_rt_regex_search(code: Ptr<i32>, s: MutPtr<u8>): i64 {
  return regexSearch(code, s);
}

export function fsh_rt_regex_split(
  out: MutPtr<u8>,
  code: Ptr<i32>,
  s: MutPtr<u8>,
  limit: i64,
  tagged: i32,
  null_tag: i32,
  string_tag: i32,
): void {
  regexSplit(out, code, s, limit, tagged, null_tag, string_tag);
}

export function fsh_rt_regex_match_all(
  out: MutPtr<u8>,
  code: Ptr<i32>,
  s: MutPtr<u8>,
): i32 {
  return regexMatchAll(out, code, s);
}

export function fsh_rt_regex_new(
  source: MutPtr<u8>,
  flags: MutPtr<u8>,
  code: Ptr<i32>,
  length: i64,
): MutPtr<u8> {
  return regexNew(source, flags, code, length);
}

export function fsh_rt_regex_retain(rx: MutPtr<u8>): void {
  regexRetain(rx);
}

export function fsh_rt_regex_release(rx: MutPtr<u8>): void {
  regexRelease(rx);
}

export function fsh_rt_regex_captures(
  out: MutPtr<u8>,
  s: MutPtr<u8>,
  slots: Ptr<i64>,
  groups: i32,
  tagged: i32,
  null_tag: i32,
  string_tag: i32,
): void {
  regexCaptures(out, s, slots, groups, tagged, null_tag, string_tag);
}

export function fsh_rt_regex_match_any(
  out: MutPtr<u8>,
  code: Ptr<i32>,
  s: MutPtr<u8>,
  tagged: i32,
  null_tag: i32,
  string_tag: i32,
): i32 {
  return regexMatchAny(out, code, s, tagged, null_tag, string_tag);
}
