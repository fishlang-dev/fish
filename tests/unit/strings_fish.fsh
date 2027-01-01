// Standalone unit tests for the Fish string, value, and Unicode casing runtime units
// (src/runtime/fish/strings_core.fsh, strings.fsh, values.fsh, casing.fsh).
import { fsh_rt_str_case } from "../../src/runtime/fish/casing.fsh";
import {
  fsh_rt_join_end,
  fsh_rt_join_push,
  fsh_rt_join_start,
  fsh_rt_str_append,
  fsh_rt_str_at,
  fsh_rt_str_at_or_null,
  fsh_rt_str_char_at,
  fsh_rt_str_code_point_at,
  fsh_rt_str_concat,
  fsh_rt_str_ends_with,
  fsh_rt_str_index_of,
  fsh_rt_str_join,
  fsh_rt_str_last_index_of,
  fsh_rt_str_next,
  fsh_rt_str_slice,
  fsh_rt_str_starts_with,
  fsh_rt_str_substring,
  fsh_rt_str_unit,
  fsh_rt_str_units,
} from "../../src/runtime/fish/strings.fsh";
import {
  CASEMAP_UNICODE,
  checkedAddSize,
  checkedMulSize,
  checkedSubSize,
  FshArrayHeader,
  I64_MAX,
  strByteLen,
  strEmpty,
  strEquals,
  strFromBytes,
  strHashWyhash,
  strHeaderSize,
  strIsSmall,
  strOf,
  strPtrWord,
  strSmallMax,
  strSplit,
  strToBytes,
  toLowerCaseFish,
  toUpperCaseFish,
} from "../../src/runtime/fish/strings_core.fsh";
import {
  fsh_rt_dyn_alloc,
  fsh_rt_dyn_free,
  fsh_rt_dyn_release,
  fsh_rt_dyn_retain,
  fsh_rt_fn_next_id,
  fsh_rt_rust_str,
  fsh_rt_rust_str_bytes,
  fsh_rt_str_compare,
  fsh_rt_str_cstring,
  fsh_rt_str_from_cstring,
  fsh_rt_str_from_i64,
  fsh_rt_str_from_points,
  fsh_rt_str_from_u64,
  fsh_rt_str_from_units,
  fsh_rt_str_hash,
  fsh_rt_str_pad,
  fsh_rt_str_repeat,
  fsh_rt_str_replace,
  fsh_rt_str_replace_all,
  fsh_rt_str_trim,
  fsh_rt_symbol_description,
  fsh_rt_symbol_for,
  fsh_rt_symbol_key_for,
  fsh_rt_symbol_new,
  fsh_rt_symbol_to_string,
  fsh_rt_utf8_decode,
  fsh_rt_utf8_encode,
} from "../../src/runtime/fish/values.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;
declare function strlen(s: Ptr<u8>): usize;

function makeStr(text: string): MutPtr<u8> {
  const bytes = Buffer.from(text, "utf8");
  const len = bytes.length as i64;
  if (len === 0) return strEmpty();
  return strOf(unsafe { ptrOf(bytes[0]) }, len);
}

function readStr(s: MutPtr<u8>): string {
  const bytes = strToBytes(unsafe { s as Ptr<u8> });
  return new TextDecoder().decode(bytes);
}

function releaseStr(s: MutPtr<u8>): void {
  unsafe {
    fsh_rt_str_release(s);
  }
}

function eqU8(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

test("layout sizes and checked size arithmetic", () => {
  const smallMax = strSmallMax();
  assert(
    smallMax === 7 || smallMax === 3,
    `expected 3 or 7 small-string max, got ${smallMax}`,
  );
  const hdr = strHeaderSize();
  assert(
    hdr === 56 || hdr === 44 || hdr === 48,
    `unexpected FshStr header size: ${hdr}`,
  );
  assert(checkedAddSize(0, 0) === 0, "0 + 0");
  assert(checkedAddSize(I64_MAX, 1) === undefined, "add overflow");
  assert(checkedAddSize(-1, 5) === undefined, "add negative");
  assert(checkedSubSize(10, 4) === 6, "10 - 4");
  assert(checkedSubSize(4, 10) === undefined, "sub underflow");
  assert(checkedMulSize(0, I64_MAX) === 0, "0 * max");
  assert(checkedMulSize(I64_MAX, 2) === undefined, "mul overflow");
  assert(checkedMulSize(-2, 3) === undefined, "mul negative");
  assert(CASEMAP_UNICODE.length > 0, "casemap unicode version present");
});

test("small-string tagging (0..7 bytes) and heap-string allocation (>= 8 bytes)", () => {
  const empty = makeStr("");
  assert(strIsSmall(unsafe { empty as Ptr<u8> }), "empty is small");
  assert(strByteLen(unsafe { empty as Ptr<u8> }) === 0, "empty len 0");
  assert(fsh_rt_str_units(empty) === 0, "empty units 0");
  assert(readStr(empty) === "", "empty text");

  const s7 = makeStr("1234567");
  assert(strIsSmall(unsafe { s7 as Ptr<u8> }), "7 bytes is small on 64-bit");
  assert(strByteLen(unsafe { s7 as Ptr<u8> }) === 7, "7 bytes len");
  assert(fsh_rt_str_units(s7) === 7, "7 bytes units");
  assert(readStr(s7) === "1234567", "7 bytes text");
  releaseStr(s7);

  const s8 = makeStr("12345678");
  assert(!strIsSmall(unsafe { s8 as Ptr<u8> }), "8 bytes is heap");
  assert(strByteLen(unsafe { s8 as Ptr<u8> }) === 8, "8 bytes len");
  assert(fsh_rt_str_units(s8) === 8, "8 bytes units");
  assert(readStr(s8) === "12345678", "8 bytes text");
  releaseStr(s8);
});

test("concat, join, join builder, and in-place append", () => {
  const a = makeStr("foo");
  const b = makeStr("bar");
  const ab = fsh_rt_str_concat(a, b);
  assert(strIsSmall(unsafe { ab as Ptr<u8> }), "foobar (6 bytes) is small");
  assert(readStr(ab) === "foobar", "concat small");

  const c = makeStr("bazqux");
  const abc = fsh_rt_str_concat(ab, c);
  assert(!strIsSmall(unsafe { abc as Ptr<u8> }), "12 bytes is heap");
  assert(readStr(abc) === "foobarbazqux", "concat heap");

  let parts: FixedArray<MutPtr<u8>, 3> = [a, b, c];
  const joined = fsh_rt_str_join(unsafe { ptrOf(parts[0]) }, 3);
  assert(readStr(joined) === "foobarbazqux", "join 3 parts");

  const builder = fsh_rt_join_start();
  fsh_rt_join_push(builder, a);
  fsh_rt_join_push(builder, b);
  fsh_rt_join_push(builder, c);
  const built = fsh_rt_join_end(builder);
  assert(readStr(built) === "foobarbazqux", "join builder");

  // In-place append growing from small -> heap -> repeated appends -> self append.
  let slot = makeStr("hello");
  const space = makeStr(" ");
  const world = makeStr("world!");
  fsh_rt_str_append(unsafe { mutPtrOf(slot) }, unsafe { nullPtr<u8>() }, space);
  fsh_rt_str_append(unsafe { mutPtrOf(slot) }, unsafe { nullPtr<u8>() }, world);
  assert(readStr(slot) === "hello world!", "append across small->heap");
  fsh_rt_str_append(unsafe { mutPtrOf(slot) }, unsafe { nullPtr<u8>() }, slot);
  assert(
    readStr(slot) === "hello world!hello world!",
    "self-append without aliasing bug",
  );

  // Surrogate pair merging at seam: U+D83D + U+DE00 -> U+1F600 (grinning face).
  const hiBytes: u8[] = [0xed, 0xa0, 0xbd];
  const loBytes: u8[] = [0xed, 0xb8, 0x80];
  const hi = strFromBytes(hiBytes);
  const lo = strFromBytes(loBytes);
  const emoji = fsh_rt_str_concat(hi, lo);
  assert(strByteLen(unsafe { emoji as Ptr<u8> }) === 4, "merged 4-byte UTF-8");
  assert(fsh_rt_str_units(emoji) === 2, "merged 2 UTF-16 units");
  assert(fsh_rt_str_code_point_at(emoji, 0) === 0x1f600, "merged U+1F600");

  releaseStr(emoji);
  releaseStr(lo);
  releaseStr(hi);
  releaseStr(slot);
  releaseStr(world);
  releaseStr(space);
  releaseStr(built);
  releaseStr(joined);
  releaseStr(abc);
  releaseStr(c);
  releaseStr(ab);
  releaseStr(b);
  releaseStr(a);
});

test("UTF-16 indexing, codePointAt, next iterator, and breadcrumbs (>64 units)", () => {
  const s = makeStr("A\u00e9\u{1F600}Z");
  assert(fsh_rt_str_units(s) === 5, "A(1) + e-acute(1) + emoji(2) + Z(1) = 5");
  assert(fsh_rt_str_unit(s, 0) === 0x41, "unit 0 = A");
  assert(fsh_rt_str_unit(s, 1) === 0xe9, "unit 1 = e-acute");
  assert(fsh_rt_str_unit(s, 2) === 0xd83d, "unit 2 = high surrogate");
  assert(fsh_rt_str_unit(s, 3) === 0xde00, "unit 3 = low surrogate");
  assert(fsh_rt_str_unit(s, 4) === 0x5a, "unit 4 = Z");
  assert(fsh_rt_str_code_point_at(s, 2) === 0x1f600, "codePointAt pair");
  assert(fsh_rt_str_code_point_at(s, 3) === 0xde00, "codePointAt low half");
  assert(fsh_rt_str_code_point_at(s, 5) === -1, "codePointAt OOB");

  const atNeg = fsh_rt_str_at_or_null(s, -1);
  assert(!unsafe { atNeg.isNull() } && readStr(atNeg) === "Z", "at(-1)");
  const atOob = fsh_rt_str_at_or_null(s, 99);
  assert(unsafe { atOob.isNull() }, "at(99) is null");
  const chAt = fsh_rt_str_char_at(s, 1);
  assert(readStr(chAt) === "\u00e9", "charAt(1)");
  const chOob = fsh_rt_str_char_at(s, -1);
  assert(readStr(chOob) === "", "charAt(-1) is empty");
  const at0 = fsh_rt_str_at(s, 0);
  assert(readStr(at0) === "A", "str_at(0)");

  // Iterate code points via fsh_rt_str_next.
  let offset: i64 = 0;
  let count: i64 = 0;
  while (true) {
    const cp = fsh_rt_str_next(s, unsafe { mutPtrOf(offset) });
    if (unsafe { cp.isNull() }) break;
    count += 1;
    releaseStr(cp);
  }
  assert(count === 4, "4 code points iterated");

  // Long non-ASCII string (> 64 UTF-16 units) to exercise breadcrumb creation and lookup.
  const unit = makeStr("\u00e9\u{1F600}");
  const longUnicode = fsh_rt_str_repeat(
    unit,
    30,
    unsafe { nullPtr<u8>() as Ptr<u8> },
  );
  assert(fsh_rt_str_units(longUnicode) === 90, "30 * 3 = 90 UTF-16 units");
  assert(fsh_rt_str_unit(longUnicode, 0) === 0xe9, "long unit 0");
  assert(fsh_rt_str_unit(longUnicode, 64) === 0xd83d, "long unit 64 (high)");
  assert(fsh_rt_str_unit(longUnicode, 65) === 0xde00, "long unit 65 (low)");
  assert(fsh_rt_str_unit(longUnicode, 87) === 0xe9, "long unit 87");

  releaseStr(longUnicode);
  releaseStr(unit);
  releaseStr(at0);
  releaseStr(chOob);
  releaseStr(chAt);
  releaseStr(atNeg);
  releaseStr(s);
});

test("slice, substring, and cutting surrogate pairs", () => {
  const s = makeStr("hello world");
  const s1 = fsh_rt_str_slice(s, 0, 5, 1);
  assert(readStr(s1) === "hello", "slice(0, 5)");
  const s2 = fsh_rt_str_slice(s, -5, 0, 0);
  assert(readStr(s2) === "world", "slice(-5)");
  const s3 = fsh_rt_str_slice(s, 7, 2, 1);
  assert(readStr(s3) === "", "reversed slice is empty");
  const s4 = fsh_rt_str_substring(s, 5, 0, 1);
  assert(readStr(s4) === "hello", "substring swaps reversed bounds");

  // Cutting a surrogate pair produces a lone surrogate in WTF-8.
  const em = makeStr("a\u{1F600}b");
  const cutHi = fsh_rt_str_slice(em, 0, 2, 1);
  assert(fsh_rt_str_units(cutHi) === 2, "a + high surrogate = 2 units");
  assert(fsh_rt_str_unit(cutHi, 1) === 0xd83d, "high surrogate preserved");
  const cutLo = fsh_rt_str_slice(em, 2, 4, 1);
  assert(fsh_rt_str_units(cutLo) === 2, "low surrogate + b = 2 units");
  assert(fsh_rt_str_unit(cutLo, 0) === 0xde00, "low surrogate preserved");
  const rejoined = fsh_rt_str_concat(cutHi, cutLo);
  assert(
    strEquals(rejoined, em),
    "rejoining split surrogates restores original",
  );

  releaseStr(rejoined);
  releaseStr(cutLo);
  releaseStr(cutHi);
  releaseStr(em);
  releaseStr(s4);
  releaseStr(s3);
  releaseStr(s2);
  releaseStr(s1);
  releaseStr(s);
});

test("indexOf, lastIndexOf, startsWith, endsWith", () => {
  const s = makeStr("ab\u{1F600}ab\u{1F600}cd");
  const ab = makeStr("ab");
  const cd = makeStr("cd");
  const em = makeStr("\u{1F600}");
  const empty = strEmpty();

  assert(fsh_rt_str_index_of(s, ab, 0) === 0, "indexOf ab at 0");
  assert(fsh_rt_str_index_of(s, ab, 1) === 4, "indexOf ab from 1 = 4");
  assert(fsh_rt_str_index_of(s, em, 0) === 2, "indexOf emoji at 2");
  assert(fsh_rt_str_index_of(s, em, 3) === 6, "indexOf emoji from 3 = 6");
  assert(fsh_rt_str_index_of(s, empty, 5) === 5, "indexOf empty at 5");
  assert(fsh_rt_str_last_index_of(s, ab, 100) === 4, "lastIndexOf ab");
  assert(fsh_rt_str_last_index_of(s, ab, 3) === 0, "lastIndexOf ab <= 3");
  assert(fsh_rt_str_last_index_of(s, em, 100) === 6, "lastIndexOf emoji");
  assert(fsh_rt_str_starts_with(s, ab, 0) === 1, "startsWith ab");
  assert(fsh_rt_str_starts_with(s, ab, 4) === 1, "startsWith ab at 4");
  assert(fsh_rt_str_starts_with(s, cd, 0) === 0, "!startsWith cd");
  assert(fsh_rt_str_ends_with(s, cd, 10) === 1, "endsWith cd");
  assert(fsh_rt_str_ends_with(s, ab, 6) === 1, "endsWith ab at 6");

  // Search for lone low surrogate inside surrogate pair.
  const loBytes: u8[] = [0xed, 0xb8, 0x80];
  const lo = strFromBytes(loBytes);
  assert(fsh_rt_str_index_of(s, lo, 0) === 3, "indexOf lone low surrogate");
  assert(
    fsh_rt_str_last_index_of(s, lo, 100) === 7,
    "lastIndexOf lone low surrogate",
  );

  releaseStr(lo);
  releaseStr(em);
  releaseStr(cd);
  releaseStr(ab);
  releaseStr(s);
});

test("trim, repeat, pad, replace, replaceAll, and split", () => {
  // Trim with ASCII + Unicode whitespace (NBSP, ideographic space, BOM).
  const padded = makeStr(" \t\n\u00a0\u3000hello world\ufeff \r\n");
  const trimmed = fsh_rt_str_trim(padded, 3);
  assert(readStr(trimmed) === "hello world", "trim both");
  const trimL = fsh_rt_str_trim(padded, 1);
  assert(readStr(trimL) === "hello world\ufeff \r\n", "trimStart");
  const trimR = fsh_rt_str_trim(padded, 2);
  assert(readStr(trimR) === " \t\n\u00a0\u3000hello world", "trimEnd");

  // Repeat & pad.
  const hi = makeStr("ha");
  const rep = fsh_rt_str_repeat(hi, 4, unsafe { nullPtr<u8>() as Ptr<u8> });
  assert(readStr(rep) === "hahahaha", "repeat 4");
  const num = makeStr("42");
  const zero = makeStr("0");
  const padS = fsh_rt_str_pad(
    num,
    5,
    zero,
    1,
    unsafe { nullPtr<u8>() as Ptr<u8> },
  );
  assert(readStr(padS) === "00042", "padStart");
  const padE = fsh_rt_str_pad(
    num,
    5,
    unsafe { nullPtr<u8>() },
    0,
    unsafe { nullPtr<u8>() as Ptr<u8> },
  );
  assert(readStr(padE) === "42   ", "padEnd default space");

  // Replace & replaceAll with $$, $&, $`, $'.
  const src = makeStr("foo bar foo");
  const pat = makeStr("foo");
  const repl = makeStr("[$&/$$]");
  const r1 = fsh_rt_str_replace(src, pat, repl);
  assert(readStr(r1) === "[foo/$] bar foo", "replace first with $& and $$");
  const rAll = fsh_rt_str_replace_all(src, pat, repl);
  assert(readStr(rAll) === "[foo/$] bar [foo/$]", "replaceAll");

  // Split.
  const csv = makeStr("one,two,three,four");
  const comma = makeStr(",");
  const hdrSize = sizeOf<FshArrayHeader>() as i64;
  const arr = unsafe { fsh_rt_alloc(hdrSize) };
  strSplit(arr, csv, comma, 3);
  const lenOff = hdrSize - 16;
  const splitLen = unsafe { (arr.offset(lenOff) as Ptr<i64>).read() };
  assert(splitLen === 3, `split limit 3 -> got ${splitLen}`);
  const data = unsafe { (arr as Ptr<MutPtr<MutPtr<u8>>>).read() };
  assert(readStr(unsafe { data.offset(0).read() }) === "one", "split[0]");
  assert(readStr(unsafe { data.offset(1).read() }) === "two", "split[1]");
  assert(readStr(unsafe { data.offset(2).read() }) === "three", "split[2]");
  for (let i: i64 = 0; i < splitLen; i++) {
    releaseStr(unsafe { data.offset(i).read() });
  }
  unsafe {
    fsh_rt_free(data as MutPtr<u8>);
    fsh_rt_free(arr);
  }

  releaseStr(comma);
  releaseStr(csv);
  releaseStr(rAll);
  releaseStr(r1);
  releaseStr(repl);
  releaseStr(pat);
  releaseStr(src);
  releaseStr(padE);
  releaseStr(padS);
  releaseStr(zero);
  releaseStr(num);
  releaseStr(rep);
  releaseStr(hi);
  releaseStr(trimR);
  releaseStr(trimL);
  releaseStr(trimmed);
  releaseStr(padded);
});

test("UTF-8 decode/encode, cstring, from_units, from_points, from_i64/u64", () => {
  // cstring on small string must return heap memory, not a dangling stack pointer.
  const small = makeStr("abc");
  const cstr = fsh_rt_str_cstring(small);
  assert(!unsafe { cstr.isNull() }, "cstring non-null");
  assert(unsafe { strlen(cstr as Ptr<u8>) } === 3, "cstring len 3");
  const round = fsh_rt_str_from_cstring(unsafe { cstr as Ptr<u8> });
  assert(readStr(round) === "abc", "cstring round-trip");
  unsafe {
    fsh_rt_free(cstr);
  }

  // Interior NUL returns null from cstring.
  const withNulBytes: u8[] = [97, 0, 98];
  const withNul = strFromBytes(withNulBytes);
  const nulC = fsh_rt_str_cstring(withNul);
  assert(unsafe { nulC.isNull() }, "interior NUL yields null cstring");

  // UTF-8 decode with BOM and invalid byte sequence -> U+FFFD.
  let rawBytes: u8[] = [0xef, 0xbb, 0xbf, 0x68, 0x69, 0xff, 0x21];
  const hdrSize = sizeOf<FshArrayHeader>() as i64;
  const inArr = unsafe { fsh_rt_alloc(hdrSize) };
  unsafe {
    (inArr as MutPtr<MutPtr<u8>>).write(mutPtrOf(rawBytes[0]));
    (inArr.offset(hdrSize - 16) as MutPtr<i64>).write(7);
    (inArr.offset(hdrSize - 8) as MutPtr<i64>).write(7);
  }
  const decoded = fsh_rt_utf8_decode(inArr);
  assert(readStr(decoded) === "hi\ufffd!", "UTF-8 BOM strip + U+FFFD");
  unsafe {
    fsh_rt_free(inArr);
  }

  // UTF-8 encode replaces lone surrogates with U+FFFD.
  const loneBytes: u8[] = [0x41, 0xed, 0xa0, 0x80, 0x42];
  const loneStr = strFromBytes(loneBytes);
  const outArr = unsafe { fsh_rt_alloc(hdrSize) };
  fsh_rt_utf8_encode(outArr, loneStr);
  const encLen = unsafe { (outArr.offset(hdrSize - 16) as Ptr<i64>).read() };
  const encData = unsafe { (outArr as Ptr<MutPtr<u8>>).read() };
  let encOut: u8[] = [];
  for (let i: i64 = 0; i < encLen; i++) {
    encOut.push(unsafe { encData.offset(i).read() });
  }
  const expectedEnc: u8[] = [0x41, 0xef, 0xbf, 0xbd, 0x42];
  assert(eqU8(encOut, expectedEnc), "utf8Encode replaces lone surrogate");
  unsafe {
    fsh_rt_free(encData);
    fsh_rt_free(outArr);
  }

  // from_units and from_points.
  const unitsArr: FixedArray<u16, 3> = [0x41, 0xd83d, 0xde00];
  const fromU = fsh_rt_str_from_units(unsafe { ptrOf(unitsArr[0]) }, 3);
  assert(readStr(fromU) === "A\u{1F600}", "from_units merges pair");

  const ptsArr: FixedArray<u32, 2> = [0x1f600, 0x21];
  const fromP = fsh_rt_str_from_points(
    unsafe { ptrOf(ptsArr[0]) },
    2,
    unsafe { nullPtr<u8>() as Ptr<u8> },
  );
  assert(readStr(fromP) === "\u{1F600}!", "from_points");

  // Integer formatting.
  const iMin = fsh_rt_str_from_i64(-9223372036854775807 - 1);
  assert(readStr(iMin) === "-9223372036854775808", "i64 min");
  const iZero = fsh_rt_str_from_i64(0);
  assert(readStr(iZero) === "0", "i64 zero");
  const uMaxVal: u64 = -1 as i64 as u64;
  const uMax = fsh_rt_str_from_u64(uMaxVal);
  assert(readStr(uMax) === "18446744073709551615", "u64 max");

  releaseStr(uMax);
  releaseStr(iZero);
  releaseStr(iMin);
  releaseStr(fromP);
  releaseStr(fromU);
  releaseStr(loneStr);
  releaseStr(decoded);
  releaseStr(withNul);
  releaseStr(round);
  releaseStr(small);
});

test("value equality, UTF-16 comparison, and FNV-1a / Wyhash consistency", () => {
  const a1 = makeStr("hello world");
  const a2 = makeStr("hello world");
  const b = makeStr("hello worle");
  assert(strEquals(a1, a2), "equal heap strings");
  assert(!strEquals(a1, b), "unequal heap strings");
  assert(fsh_rt_str_compare(a1, a2) === 0, "compare equal");
  assert(fsh_rt_str_compare(a1, b) === -1, "compare less");
  assert(fsh_rt_str_compare(b, a1) === 1, "compare greater");

  // UTF-16 order: U+10000 (surrogate 0xD800 0xDC00) < U+E000 (BMP 0xE000).
  const astral = makeStr("\u{10000}");
  const pua = makeStr("\ue000");
  assert(
    fsh_rt_str_compare(astral, pua) === -1,
    "UTF-16 order puts U+10000 before U+E000",
  );

  // FNV-1a hash consistency and seed sensitivity.
  const h1 = fsh_rt_str_hash(a1, 0);
  const h2 = fsh_rt_str_hash(a2, 0);
  const h3 = fsh_rt_str_hash(a1, 42);
  const hb = fsh_rt_str_hash(b, 0);
  assert(h1 === h2, "equal strings have identical FNV-1a hash");
  assert(h1 !== h3, "different seeds produce different FNV-1a hash");
  assert(h1 !== hb, "different strings produce different FNV-1a hash");

  // Wyhash consistency across small, medium, and long (>16 byte) strings.
  const long1 = makeStr("the quick brown fox jumps over the lazy dog");
  const long2 = makeStr("the quick brown fox jumps over the lazy dog");
  const long3 = makeStr("the quick brown fox jumps over the lazy cat");
  assert(
    strHashWyhash(a1, 0) === strHashWyhash(a2, 0),
    "equal heap strings have identical Wyhash",
  );
  assert(
    strHashWyhash(a1, 0) !== strHashWyhash(b, 0),
    "different strings have different Wyhash",
  );
  assert(
    strHashWyhash(long1, 7) === strHashWyhash(long2, 7),
    "long equal strings have identical Wyhash",
  );
  assert(
    strHashWyhash(long1, 7) !== strHashWyhash(long3, 7),
    "long different strings have different Wyhash",
  );

  releaseStr(long3);
  releaseStr(long2);
  releaseStr(long1);
  releaseStr(pua);
  releaseStr(astral);
  releaseStr(b);
  releaseStr(a2);
  releaseStr(a1);
});

test("Unicode case mapping: ASCII fast path, Greek final sigma, German sharp S, Turkish, astral", () => {
  // ASCII fast path: unchanged string retains the exact same pointer.
  const alreadyUpper = makeStr("HELLO_WORLD_123");
  const upSame = fsh_rt_str_case(alreadyUpper, 1);
  assert(
    strPtrWord(unsafe { upSame as Ptr<u8> }) ===
      strPtrWord(unsafe { alreadyUpper as Ptr<u8> }),
    "ASCII no-op upper returns retained original",
  );
  const lowAscii = fsh_rt_str_case(alreadyUpper, 0);
  assert(readStr(lowAscii) === "hello_world_123", "ASCII lower");
  releaseStr(lowAscii);
  releaseStr(upSame);
  releaseStr(alreadyUpper);

  // Greek final sigma (U+03A3 -> U+03C2 at end of word, U+03C3 otherwise).
  assert(
    toLowerCaseFish("\u039f\u03a3") === "\u03bf\u03c2",
    "OS -> os (final)",
  );
  assert(
    toLowerCaseFish("\u039f\u03a3 ") === "\u03bf\u03c2 ",
    "OS space -> os space (final)",
  );
  assert(
    toLowerCaseFish("\u03a3\u039f") === "\u03c3\u03bf",
    "SO -> so (non-final)",
  );
  assert(
    toLowerCaseFish("\u039f\u03a3\u0391") === "\u03bf\u03c3\u03b1",
    "OSA -> osa (medial)",
  );
  assert(
    toLowerCaseFish("\u0391.\u03a3") === "\u03b1.\u03c2",
    "A.Sigma -> a.final-sigma (case-ignorable dot)",
  );
  assert(toLowerCaseFish("\u03a3") === "\u03c3", "isolated Sigma -> medial");

  // German sharp S (U+00DF -> "SS").
  assert(toUpperCaseFish("stra\u00dfe") === "STRASSE", "strasse upper");

  // Turkish / accented Latin.
  assert(toUpperCaseFish("caf\u00e9") === "CAF\u00c9", "cafe upper");
  assert(toLowerCaseFish("CAF\u00c9") === "caf\u00e9", "cafe lower");
  assert(
    toLowerCaseFish("\u0130stanbul") === "i\u0307stanbul",
    "Turkish dotted I lower expands to i + combining dot",
  );
  assert(toUpperCaseFish("\u0131") === "I", "Turkish dotless i upper -> I");

  // Astral plane scripts: Deseret (U+10400 <-> U+10428) and Adlam (U+1E900 <-> U+1E922).
  assert(
    toLowerCaseFish("\u{10400}\u{10401}") === "\u{10428}\u{10429}",
    "Deseret lower",
  );
  assert(
    toUpperCaseFish("\u{10428}\u{10429}") === "\u{10400}\u{10401}",
    "Deseret upper",
  );
  assert(
    toLowerCaseFish("\u{1E900}\u{1E901}") === "\u{1E922}\u{1E923}",
    "Adlam lower",
  );
  assert(
    toUpperCaseFish("\u{1E922}\u{1E923}") === "\u{1E900}\u{1E901}",
    "Adlam upper",
  );
});

test("Dyn refcounting, fnNextId, Rust bridge, and Symbol registry", () => {
  const dyn = fsh_rt_dyn_alloc(24);
  assert(!unsafe { dyn.isNull() }, "dyn_alloc non-null");
  const same = fsh_rt_dyn_retain(dyn);
  assert(
    strPtrWord(unsafe { same as Ptr<u8> }) ===
      strPtrWord(unsafe { dyn as Ptr<u8> }),
    "dyn_retain returns same pointer",
  );
  assert(!fsh_rt_dyn_release(dyn), "first release not last");
  assert(fsh_rt_dyn_release(dyn), "second release is last");
  fsh_rt_dyn_free(dyn);

  const id1 = fsh_rt_fn_next_id();
  const id2 = fsh_rt_fn_next_id();
  assert((id1 & 1) === 1, "fn_next_id is odd");
  assert(id2 === id1 + 2, "fn_next_id increments by 2");

  const heapText = makeStr("rust-bridge-text");
  let rLen: i64 = -1;
  const rPtr = fsh_rt_rust_str_bytes(heapText, unsafe { mutPtrOf(rLen) });
  assert(rLen === 16, "rust_str_bytes len");
  const rCopy = fsh_rt_rust_str(rPtr, rLen);
  assert(readStr(rCopy) === "rust-bridge-text", "rust_str copy");
  let nullLen: i64 = -1;
  const nullPtrRes = fsh_rt_rust_str_bytes(
    unsafe { nullPtr<u8>() },
    unsafe { mutPtrOf(nullLen) },
  );
  assert(
    nullLen === 0 && !unsafe { nullPtrRes.isNull() },
    "null rust_str_bytes",
  );
  releaseStr(rCopy);
  releaseStr(heapText);

  const desc = makeStr("my.sym");
  const s1 = fsh_rt_symbol_new(1, desc);
  const s2 = fsh_rt_symbol_new(1, desc);
  assert(s1 !== s2, "distinct local symbols");
  const d1 = fsh_rt_symbol_description(s1);
  assert(readStr(d1) === "my.sym", "symbol description");
  const k1 = fsh_rt_symbol_key_for(s1);
  assert(unsafe { k1.isNull() }, "local symbol has no global key");
  const str1 = fsh_rt_symbol_to_string(s1);
  assert(readStr(str1) === "Symbol(my.sym)", "symbol toString");

  const g1 = fsh_rt_symbol_for(desc);
  const g2 = fsh_rt_symbol_for(desc);
  assert(g1 === g2, "Symbol.for returns same id");
  const gk = fsh_rt_symbol_key_for(g1);
  assert(readStr(gk) === "my.sym", "Symbol.keyFor returns key");

  releaseStr(gk);
  releaseStr(str1);
  releaseStr(d1);
  releaseStr(desc);
});
