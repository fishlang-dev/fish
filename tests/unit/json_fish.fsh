// Standalone unit tests for the Fish JSON runtime unit (`json_core.fsh` and `json.fsh`).
import {
  FSH_JSON_DEPTH,
  jsonClampIndent,
  jsonEditDistance,
  jsonEscapeString,
  jsonFormatIsoDate,
  jsonFormatShape,
  jsonParse,
  jsonParseIsoDate,
  jsonSpacesIndent,
  jsonStringify,
  jsonStringifyCompact,
  jsonStringifyPretty,
  jsonSuggestField,
  jsonUnescapeString,
  jsonValidate,
} from "../../src/runtime/fish/json_core.fsh";
import {
  fsh_rt_json_back,
  fsh_rt_json_bool,
  fsh_rt_json_close,
  fsh_rt_json_collect_begin,
  fsh_rt_json_collect_clear,
  fsh_rt_json_collect_count,
  fsh_rt_json_collect_expected,
  fsh_rt_json_collect_message,
  fsh_rt_json_collect_path,
  fsh_rt_json_collect_truncated,
  fsh_rt_json_collecting,
  fsh_rt_json_date_in,
  fsh_rt_json_depth,
  fsh_rt_json_end,
  fsh_rt_json_expected,
  fsh_rt_json_field_path,
  fsh_rt_json_float,
  fsh_rt_json_in,
  fsh_rt_json_index_path,
  fsh_rt_json_int,
  fsh_rt_json_key,
  fsh_rt_json_lost,
  fsh_rt_json_missing,
  fsh_rt_json_missing_as,
  fsh_rt_json_more,
  fsh_rt_json_null,
  fsh_rt_json_open,
  fsh_rt_json_peek,
  fsh_rt_json_peek_version,
  fsh_rt_json_pos,
  fsh_rt_json_recover,
  fsh_rt_json_restore,
  fsh_rt_json_same,
  fsh_rt_json_save,
  fsh_rt_json_skip,
  fsh_rt_json_text,
  fsh_rt_json_unexpected,
  fsh_rt_json_union,
  fsh_rt_json_version_error,
  fsh_rt_json_won,
} from "../../src/runtime/fish/json.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(p: MutPtr<u8>): void;
declare function fsh_rt_str_release(s: Ptr<u8>): void;
declare function fsh_rt_json_exact(): void;

// Helper to construct a runtime `fsh_str*` from a Fish `string` for C-ABI calls.
function toRuntimeFshStr(s: string): Ptr<u8> {
  unsafe {
    const src = cString(s);
    let len: i64 = 0;
    while (src.offset(len).read() !== 0) len += 1;
    if (len <= 7) {
      let w: u64 = 1 | ((len as u64) << 1);
      for (let i: i64 = 0; i < len; i++) {
        w = w | ((src.offset(i).read() as u64) << ((8 * (i + 1)) as u64));
      }
      return w as usize as Ptr<u8>;
    }
    const block = fsh_rt_alloc(56 + len);
    const addr = block as usize;
    (addr as MutPtr<i64>).write(1);
    ((addr + 8) as MutPtr<i64>).write(len);
    const own = (addr + 56) as MutPtr<u8>;
    ((addr + 16) as MutPtr<Ptr<u8>>).write(own as Ptr<u8>);
    ((addr + 24) as MutPtr<Ptr<u8>>).write(nullPtr<u8>());
    ((addr + 32) as MutPtr<i64>).write(-1);
    ((addr + 40) as MutPtr<Ptr<u8>>).write(nullPtr<u8>());
    ((addr + 48) as MutPtr<i64>).write(len);
    for (let i: i64 = 0; i < len; i++)
      own.offset(i).write(src.offset(i).read());
    return block as Ptr<u8>;
  }
}

// Helper to read a runtime `fsh_str*` into a Fish `string` and release it.
function takeRuntimeFshStr(s: Ptr<u8>): string {
  unsafe {
    const addr = s as usize;
    if (addr === 0) return "";
    if ((addr & 1) !== 0) {
      const w = addr as u64;
      const len = ((w >> 1) & 7) as i64;
      const buf = fsh_rt_alloc(len + 1);
      for (let i: i64 = 0; i < len; i++) {
        buf.offset(i).write(((w >> ((8 * (i + 1)) as u64)) & 0xff) as u8);
      }
      buf.offset(len).write(0);
      const out = fromCString(buf as Ptr<u8>);
      fsh_rt_free(buf);
      return out;
    }
    const len = ((addr + 8) as Ptr<i64>).read();
    const bytes = ((addr + 16) as Ptr<Ptr<u8>>).read();
    const buf = fsh_rt_alloc(len + 1);
    for (let i: i64 = 0; i < len; i++)
      buf.offset(i).write(bytes.offset(i).read());
    buf.offset(len).write(0);
    const out = fromCString(buf as Ptr<u8>);
    fsh_rt_free(buf);
    fsh_rt_str_release(s);
    return out;
  }
}

test("RFC 8259 valid primitives, strings, arrays, objects, and whitespace", () => {
  const nRes = jsonParse("  \t\r\n null \n ");
  assert(nRes.ok && nRes.value.kind === "null", "expected null");

  const tRes = jsonParse("true");
  assert(
    tRes.ok && tRes.value.kind === "bool" && tRes.value.value === true,
    "expected true",
  );

  const fRes = jsonParse("false");
  assert(
    fRes.ok && fRes.value.kind === "bool" && fRes.value.value === false,
    "expected false",
  );

  const numCases = [
    "0",
    "-0",
    "42",
    "-12345",
    "3.14159",
    "-0.5",
    "1e10",
    "1E+10",
    "2.5e-3",
  ];
  for (const raw of numCases) {
    const r = jsonParse(raw);
    assert(
      r.ok && r.value.kind === "number",
      `expected valid number for ${raw}`,
    );
    if (r.ok && r.value.kind === "number") {
      assert(
        r.value.raw === raw,
        `expected raw '${raw}', got '${r.value.raw}'`,
      );
    }
  }

  const objRes = jsonParse('{"a":1,"b":[true,false,null,"hi"],"c":{}}');
  assert(objRes.ok && objRes.value.kind === "object", "expected object");
  if (objRes.ok && objRes.value.kind === "object") {
    assert(objRes.value.keys.length === 3, "expected 3 keys");
    assert(objRes.value.keys[0]! === "a", "key 0");
    assert(objRes.value.keys[1]! === "b", "key 1");
    assert(objRes.value.keys[2]! === "c", "key 2");
  }
});

test("RFC 8259 string escapes, surrogate pairs, and lone surrogates", () => {
  const esc = jsonParse('"\\"\\\\\\/\\b\\f\\n\\r\\t\\u0041"');
  assert(
    esc.ok && esc.value.kind === "string",
    "expected valid escaped string",
  );
  if (esc.ok && esc.value.kind === "string") {
    assert(esc.value.value === '"\\/\b\f\n\r\tA', "simple escapes mismatch");
  }

  // Surrogate pair: U+1F600 (GRINNING FACE) = \uD83D\uDE00
  const pair = jsonParse('"\\uD83D\\uDE00"');
  assert(
    pair.ok && pair.value.kind === "string",
    "surrogate pair should parse",
  );
  if (pair.ok && pair.value.kind === "string") {
    assert(
      pair.value.value === "\u{1F600}",
      "surrogate pair should combine to U+1F600",
    );
    assert(
      jsonEscapeString(pair.value.value) === '"\u{1F600}"',
      "valid pair stays UTF-8",
    );
  }

  // Musical G clef: U+1D11E = \uD834\uDD1E
  const clef = jsonParse('"\\uD834\\uDD1E"');
  assert(clef.ok && clef.value.kind === "string", "G clef pair should parse");
  if (clef.ok && clef.value.kind === "string") {
    assert(clef.value.value === "\u{1D11E}", "expected U+1D11E");
  }

  // Lone high surrogate and lone low surrogate preserved and re-escaped as \uXXXX.
  const loneHigh = jsonParse('"\\uD800"');
  assert(
    loneHigh.ok && loneHigh.value.kind === "string",
    "lone high surrogate should parse",
  );
  if (loneHigh.ok && loneHigh.value.kind === "string") {
    assert(
      loneHigh.value.value.charCodeAt(0) === 0xd800,
      "lone high code unit",
    );
    assert(
      jsonEscapeString(loneHigh.value.value) === '"\\ud800"',
      `expected escaped lone high, got ${jsonEscapeString(loneHigh.value.value)}`,
    );
  }

  const loneLow = jsonParse('"\\uDC00"');
  assert(
    loneLow.ok && loneLow.value.kind === "string",
    "lone low surrogate should parse",
  );
  if (loneLow.ok && loneLow.value.kind === "string") {
    assert(loneLow.value.value.charCodeAt(0) === 0xdc00, "lone low code unit");
    assert(
      jsonEscapeString(loneLow.value.value) === '"\\udc00"',
      `expected escaped lone low, got ${jsonEscapeString(loneLow.value.value)}`,
    );
  }

  // High surrogate followed by non-surrogate \u0041 stays separate.
  const highThenA = jsonParse('"\\uD83D\\u0041"');
  assert(
    highThenA.ok && highThenA.value.kind === "string",
    "high + A should parse",
  );
  if (highThenA.ok && highThenA.value.kind === "string") {
    assert(highThenA.value.value.length === 2, "expected 2 UTF-16 units");
    assert(highThenA.value.value.charCodeAt(0) === 0xd83d, "unit 0");
    assert(highThenA.value.value.charCodeAt(1) === 0x0041, "unit 1");
    assert(
      jsonEscapeString(highThenA.value.value) === '"\\ud83dA"',
      "re-escape high+A",
    );
  }
});

test("RFC 8259 rejects all invalid inputs", () => {
  const invalids = [
    "",
    "   \t\n\r  ",
    "[1,]",
    '{"a":1,}',
    "01",
    "-01",
    "00",
    "+1",
    ".5",
    "1.",
    "1.e2",
    "1e",
    "1e+",
    "1E-",
    "-",
    "NaN",
    "Infinity",
    "-Infinity",
    "undefined",
    "'single'",
    "{a:1}",
    '{"a" 1}',
    "[1 2]",
    '{"a":1 "b":2}',
    '"unterminated',
    '"bad\\a"',
    '"bad\\x41"',
    '"bad\\u123"',
    '"bad\\u123G"',
    '"raw\nnewline"',
    '"raw\ttab"',
    '"raw\0nul"',
    "true false",
    "123abc",
    "{} []",
    "\x0bnull",
    "\x0cnull",
    "[,]",
    "{:1}",
    "[1,,2]",
  ];
  for (const bad of invalids) {
    const res = jsonValidate(bad);
    assert(!res.ok, `expected invalid JSON to fail: ${bad}`);
  }
});

test("nesting depth limit enforced cleanly at FSH_JSON_DEPTH (512)", () => {
  let openArr512 = "";
  let closeArr512 = "";
  for (let i: i64 = 0; i < FSH_JSON_DEPTH; i++) {
    openArr512 += "[";
    closeArr512 += "]";
  }
  const atLimitArr = `${openArr512}1${closeArr512}`;
  const okArr = jsonValidate(atLimitArr);
  assert(okArr.ok, "512 nested arrays should succeed");

  const pastLimitArr = `[${atLimitArr}]`;
  const failArr = jsonValidate(pastLimitArr);
  assert(!failArr.ok, "513 nested arrays should fail");
  if (!failArr.ok) {
    assert(
      failArr.error.includes("JSON nested more than 512 deep"),
      `unexpected depth error: ${failArr.error}`,
    );
  }

  let openObj512 = "";
  let closeObj512 = "";
  for (let i: i64 = 0; i < FSH_JSON_DEPTH; i++) {
    openObj512 += '{"a":';
    closeObj512 += "}";
  }
  const atLimitObj = `${openObj512}null${closeObj512}`;
  const okObj = jsonValidate(atLimitObj);
  assert(okObj.ok, "512 nested objects should succeed");

  const pastLimitObj = `{"a":${atLimitObj}}`;
  const failObj = jsonValidate(pastLimitObj);
  assert(!failObj.ok, "513 nested objects should fail");
  if (!failObj.ok) {
    assert(
      failObj.error.includes("JSON nested more than 512 deep"),
      `unexpected object depth error: ${failObj.error}`,
    );
  }

  // Custom maxDepth check.
  assert(jsonValidate("[[[[1]]]]", 4).ok, "depth 4 with limit 4 should pass");
  assert(
    !jsonValidate("[[[[[1]]]]]", 4).ok,
    "depth 5 with limit 4 should fail",
  );
});

test("string escaping, unescaping, pretty-printing, and shaping parity with JSON.stringify", () => {
  // Control characters 0x00..0x1F.
  assert(
    jsonEscapeString("\0\x01\b\t\n\f\r\x1f") ===
      '"\\u0000\\u0001\\b\\t\\n\\f\\r\\u001f"',
    "control escapes",
  );

  const rawText = 'hello "world" \\ \n\t\r\b\f \x07 café \u{1F680}';
  const escaped = jsonEscapeString(rawText);
  assert(
    escaped === JSON.stringify(rawText),
    `escape parity: ${escaped} vs ${JSON.stringify(rawText)}`,
  );
  const unescaped = jsonUnescapeString(escaped);
  assert(unescaped.ok && unescaped.value === rawText, "unescape round-trip");

  // Indent clamping matches ECMAScript (max 10 units).
  assert(
    jsonClampIndent("1234567890abcdef") === "1234567890",
    "clamp string indent",
  );
  assert(jsonSpacesIndent(2.0) === "  ", "2 spaces");
  assert(jsonSpacesIndent(20.0) === "          ", "clamp numeric spaces to 10");
  assert(jsonSpacesIndent(0.0) === "", "0 spaces");
  assert(jsonSpacesIndent(-5.0) === "", "negative spaces");

  const doc = '{"a":1,"b":[true,"x",null],"c":{"k":2},"e":[],"f":{}}';
  const parsed = jsonParse(doc);
  assert(parsed.ok, "doc should parse");
  if (parsed.ok) {
    const compact = jsonStringifyCompact(parsed.value);
    assert(compact === doc, `compact round-trip mismatch: ${compact}`);

    const pretty2 = jsonStringify(parsed.value, 2);
    const prettyTab = jsonStringifyPretty(parsed.value, "\t");
    try {
      const builtinPretty2 = JSON.stringify(JSON.parse(doc), null, 2);
      assert(
        pretty2 === builtinPretty2,
        `pretty(2) parity:\n${pretty2}\nvs\n${builtinPretty2}`,
      );
      const builtinTab = JSON.stringify(JSON.parse(doc), null, "\t");
      assert(
        prettyTab === builtinTab,
        `pretty(tab) parity:\n${prettyTab}\nvs\n${builtinTab}`,
      );
    } catch (e) {
      assert(false, `unexpected JSON.parse error: ${e.message}`);
    }
  }

  // Key whitelist shaping with deduplication and order.
  const shaped = jsonFormatShape(
    '{"z":1,"a":2,"m":3}',
    ["m", "z", "m", "missing"],
    true,
    "  ",
  );
  assert(
    shaped === '{\n  "m": 3,\n  "z": 1\n}',
    `unexpected shaped: ${shaped}`,
  );
});

test("field suggestion edit distance and ISO 8601 date parsing/formatting", () => {
  assert(jsonEditDistance("name", "nmae", 2) === 1, "transposition distance 1");
  assert(
    jsonEditDistance("Name", "name", 2) === 1,
    "case-insensitive distance 1",
  );
  assert(jsonEditDistance("abcd", "wxyz", 2) === 3, "exceeds limit");

  const known = ["username", "email", "age", "id"];
  assert(jsonSuggestField("usename", known) === "username", "typo suggestion");
  assert(
    jsonSuggestField("emial", known) === "email",
    "transposition suggestion",
  );
  assert(jsonSuggestField("zzzzzz", known) === null, "no suggestion");

  const ms = jsonParseIsoDate("2025-03-15T12:34:56.789Z");
  assert(ms !== null, "valid ISO date should parse");
  if (ms !== null) {
    assert(
      jsonFormatIsoDate(ms!) === '"2025-03-15T12:34:56.789Z"',
      `date round-trip: ${jsonFormatIsoDate(ms!)}`,
    );
  }
  assert(jsonParseIsoDate("1970-01-01T00:00:00.000Z") === 0, "epoch 0");
  assert(
    jsonParseIsoDate("1970-01-01T02:00:00+02:00") === 0,
    "timezone offset",
  );
  assert(jsonParseIsoDate("2025-02-29T00:00:00Z") === null, "invalid leap day");
  assert(jsonParseIsoDate("2024-02-29T00:00:00Z") !== null, "valid leap day");
  assert(
    jsonFormatIsoDate(9000000000000000) === "null",
    "out-of-range date -> null",
  );
});

test("C-ABI json.fsh primitives, containers, strings, and depth limit", () => {
  unsafe {
    // Parse an object with mixed fields using the C-ABI reader directly.
    const input = toRuntimeFshStr(
      ' { "ok": true, "n": -42, "u": 18446744073709551615, "f": 3.5, "s": "hi\\n\\uD83D\\uDE00", "nil": null, "skip": [1, {"x": 2}] } ',
    );
    const r = fsh_rt_json_in(input);
    assert(fsh_rt_json_open(r, 123, cString("object")) === 1, "open object");
    assert(fsh_rt_json_depth(r) === 1, "depth 1");

    // Field 1: "ok": true
    assert(fsh_rt_json_more(r, 125, 1) === 1, "more 1");
    let key: Ptr<u8> = nullPtr<u8>();
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key ok");
    assert(fsh_rt_json_same(key, cString("ok"), 2) === 1, "same ok");
    fsh_rt_str_release(key);
    let bVal: i32 = 0;
    assert(
      fsh_rt_json_bool(r, mutPtrOf(bVal)) === 1 && bVal === 1,
      "bool true",
    );

    // Field 2: "n": -42
    assert(fsh_rt_json_more(r, 125, 0) === 1, "more 2");
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key n");
    assert(fsh_rt_json_same(key, cString("n"), 1) === 1, "same n");
    fsh_rt_str_release(key);
    let iVal: i128 = 0;
    assert(
      fsh_rt_json_int(r, mutPtrOf(iVal), 64, 1, cString("i64")) === 1 &&
        iVal === (-42 as i128),
      "int -42",
    );

    // Field 3: "u": u64 max
    assert(fsh_rt_json_more(r, 125, 0) === 1, "more 3");
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key u");
    fsh_rt_str_release(key);
    assert(
      fsh_rt_json_int(r, mutPtrOf(iVal), 64, 0, cString("u64")) === 1 &&
        (iVal as u64) === ~(0 as u64),
      "u64 max",
    );

    // Field 4: "f": 3.5
    assert(fsh_rt_json_more(r, 125, 0) === 1, "more 4");
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key f");
    fsh_rt_str_release(key);
    let fVal: f64 = 0.0;
    assert(
      fsh_rt_json_float(r, mutPtrOf(fVal), cString("f64")) === 1 &&
        fVal === 3.5,
      "float 3.5",
    );

    // Field 5: "s": "hi\n😀"
    assert(fsh_rt_json_more(r, 125, 0) === 1, "more 5");
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key s");
    fsh_rt_str_release(key);
    let sVal: Ptr<u8> = nullPtr<u8>();
    assert(
      fsh_rt_json_text(r, mutPtrOf(sVal), cString("string")) === 1,
      "text s",
    );
    assert(
      takeRuntimeFshStr(sVal) === "hi\n\u{1F600}",
      "decoded surrogate pair in C-ABI",
    );

    // Field 6: "nil": null
    assert(fsh_rt_json_more(r, 125, 0) === 1, "more 6");
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key nil");
    fsh_rt_str_release(key);
    assert(fsh_rt_json_null(r) === 1, "null");

    // Field 7: "skip": [1, {"x": 2}]
    assert(fsh_rt_json_more(r, 125, 0) === 1, "more 7");
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key skip");
    fsh_rt_str_release(key);
    assert(fsh_rt_json_skip(r) === 1, "skip nested array/object");

    // Close object and verify end.
    assert(fsh_rt_json_more(r, 125, 0) === 0, "close object");
    assert(fsh_rt_json_depth(r) === 0, "depth back to 0");
    assert(fsh_rt_json_end(r) === 1, "end ok");
    const err = fsh_rt_json_close(r);
    assert((err as usize) === 0, "no error on valid parse");
    fsh_rt_str_release(input);
  }
});

test("C-ABI json.fsh error collection, recovery, path tracking, version peek, and date", () => {
  unsafe {
    // Error collection + recovery.
    fsh_rt_json_collect_begin(10);
    const input = toRuntimeFshStr('{"age":"bad","name":123}');
    const r = fsh_rt_json_in(input);
    assert(fsh_rt_json_collecting(r) === 1, "collecting active");
    assert(fsh_rt_json_open(r, 123, cString("object")) === 1, "open");

    // Field 1: age expects i64, gets string -> recover.
    assert(fsh_rt_json_more(r, 125, 1) === 1, "more 1");
    let key: Ptr<u8> = nullPtr<u8>();
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key 1");
    const m1 = fsh_rt_json_field_path(r, key);
    fsh_rt_str_release(key);
    const startAt1 = fsh_rt_json_pos(r);
    const startDepth1 = fsh_rt_json_depth(r);
    let iv: i128 = 0;
    assert(
      fsh_rt_json_int(r, mutPtrOf(iv), 64, 1, cString("i64")) === 0,
      "age fails",
    );
    fsh_rt_json_back(r, m1);
    assert(
      fsh_rt_json_recover(r, startAt1, startDepth1, 125) === 1,
      "recover 1",
    );

    // Field 2: name expects string, gets int -> recover.
    assert(fsh_rt_json_more(r, 125, 0) === 1, "more 2");
    assert(fsh_rt_json_key(r, mutPtrOf(key)) === 1, "key 2");
    const m2 = fsh_rt_json_field_path(r, key);
    fsh_rt_str_release(key);
    const startAt2 = fsh_rt_json_pos(r);
    const startDepth2 = fsh_rt_json_depth(r);
    let sv: Ptr<u8> = nullPtr<u8>();
    assert(
      fsh_rt_json_text(r, mutPtrOf(sv), cString("string")) === 0,
      "name fails",
    );
    fsh_rt_json_back(r, m2);
    assert(
      fsh_rt_json_recover(r, startAt2, startDepth2, 125) === 1,
      "recover 2",
    );

    // Record a missing field too.
    assert(
      fsh_rt_json_missing_as(r, cString("email"), cString("string")) === 0,
      "missing",
    );
    assert(fsh_rt_json_more(r, 125, 0) === 0, "close");

    const err = fsh_rt_json_close(r);
    assert((err as usize) !== 0, "error message present");
    const errText = takeRuntimeFshStr(err);
    assert(
      errText.includes("missing field 'email' at $"),
      `unexpected err: ${errText}`,
    );
    fsh_rt_str_release(input);

    assert(
      fsh_rt_json_collect_count() === 3,
      `expected 3 issues, got ${fsh_rt_json_collect_count()}`,
    );
    assert(fsh_rt_json_collect_truncated() === 0, "not truncated");
    assert(fromCString(fsh_rt_json_collect_path(0)) === "age", "issue 0 path");
    assert(
      fromCString(fsh_rt_json_collect_expected(0)) === "i64",
      "issue 0 expected",
    );
    assert(
      fromCString(fsh_rt_json_collect_message(0)).includes(
        "expected i64 at $.age",
      ),
      "issue 0 message",
    );
    assert(fromCString(fsh_rt_json_collect_path(1)) === "name", "issue 1 path");
    assert(
      fromCString(fsh_rt_json_collect_path(2)) === "email",
      "issue 2 path",
    );
    assert(
      fromCString(fsh_rt_json_collect_message(2)).includes(
        "missing field 'email'",
      ),
      "issue 2 message",
    );
    fsh_rt_json_collect_clear();
    assert(fsh_rt_json_collect_count() === 0, "cleared");

    // Version peeking & version error.
    const verInput = toRuntimeFshStr('{"name":"a","__v":3}');
    const vr = fsh_rt_json_in(verInput);
    assert(fsh_rt_json_peek_version(vr) === 3, "peek version 3");
    assert(fsh_rt_json_pos(vr) === 0, "peek version does not advance");
    assert(fsh_rt_json_version_error(vr, 3, 2) === 0, "version error");
    const vErr = takeRuntimeFshStr(fsh_rt_json_close(vr));
    assert(
      vErr.includes("Unsupported record version 3"),
      `unexpected vErr: ${vErr}`,
    );
    fsh_rt_str_release(verInput);

    // Date reading via C-ABI.
    const dateInput = toRuntimeFshStr('"2025-01-02T03:04:05.678Z"');
    const dr = fsh_rt_json_in(dateInput);
    let msOut: i64 = 0;
    assert(fsh_rt_json_date_in(dr, mutPtrOf(msOut)) === 1, "date_in ok");
    assert(
      jsonFormatIsoDate(msOut) === '"2025-01-02T03:04:05.678Z"',
      "date_in value",
    );
    assert((fsh_rt_json_close(dr) as usize) === 0, "date_in no error");
    fsh_rt_str_release(dateInput);
  }
});

test("C-ABI json.fsh save/restore, index path, unexpected typo suggestion, and union dispatch", () => {
  unsafe {
    // Nesting limit in C-ABI fsh_rt_json_open.
    let deepStr = "";
    for (let i: i64 = 0; i < FSH_JSON_DEPTH + 1; i++) deepStr += "[";
    const deepFsh = toRuntimeFshStr(deepStr);
    const dr = fsh_rt_json_in(deepFsh);
    for (let i: i64 = 0; i < FSH_JSON_DEPTH; i++) {
      assert(
        fsh_rt_json_open(dr, 91, cString("array")) === 1,
        `depth ${i} should open`,
      );
    }
    assert(
      fsh_rt_json_open(dr, 91, cString("array")) === 0,
      "513th open should fail",
    );
    const deepErr = takeRuntimeFshStr(fsh_rt_json_close(dr));
    assert(
      deepErr.includes("JSON nested more than 512 deep"),
      `unexpected deepErr: ${deepErr}`,
    );
    fsh_rt_str_release(deepFsh);

    // Save/restore + index path + unexpected field suggestion.
    const input = toRuntimeFshStr("[123]");
    const r = fsh_rt_json_in(input);
    let mark: FixedArray<i64, 3> = [0, 0, 0];
    fsh_rt_json_save(r, mutPtrOf(mark[0]));
    assert(fsh_rt_json_peek(r) === 91, "peek '['");
    assert(fsh_rt_json_open(r, 91, cString("array")) === 1, "open '['");
    const pMark = fsh_rt_json_index_path(r, 0);
    assert(fsh_rt_json_expected(r, cString("string")) === 0, "expected error");
    fsh_rt_json_back(r, pMark);
    fsh_rt_json_restore(r, ptrOf(mark[0]));
    assert(fsh_rt_json_pos(r) === 0 && fsh_rt_json_depth(r) === 0, "restored");
    const err1 = takeRuntimeFshStr(fsh_rt_json_close(r));
    assert(err1 === "expected string at $[0]", `unexpected err1: ${err1}`);
    fsh_rt_str_release(input);

    // Unexpected field with typo suggestion ("nmae" -> "name").
    const r2Input = toRuntimeFshStr("{}");
    const r2 = fsh_rt_json_in(r2Input);
    const badKey = toRuntimeFshStr("nmae");
    // NUL-separated table: "name\0age\0"
    let namesBuf: FixedArray<u8, 9> = [110, 97, 109, 101, 0, 97, 103, 101, 0];
    assert(
      fsh_rt_json_unexpected(r2, badKey, ptrOf(namesBuf[0]), 2) === 0,
      "unexpected returns 0",
    );
    fsh_rt_str_release(badKey);
    const err2 = takeRuntimeFshStr(fsh_rt_json_close(r2));
    assert(
      err2.includes("unexpected field 'nmae' at $; did you mean 'name'?"),
      `unexpected err2: ${err2}`,
    );
    fsh_rt_str_release(r2Input);

    // Missing field shorthand.
    const r3Input = toRuntimeFshStr("{}");
    const r3 = fsh_rt_json_in(r3Input);
    assert(fsh_rt_json_missing(r3, cString("id")) === 0, "missing returns 0");
    const err3 = takeRuntimeFshStr(fsh_rt_json_close(r3));
    assert(err3 === "missing field 'id' at $", `unexpected err3: ${err3}`);
    fsh_rt_str_release(r3Input);

    // Union dispatch: 2 members (0 = string (kind 4), 1 = number (kind 8)).
    // Descriptor bytes: [2, 4, 0, 8, 0]
    let desc: FixedArray<u8, 5> = [2, 4, 0, 8, 0];
    let uBuf: FixedArray<u8, 136> = [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    const uInput = toRuntimeFshStr("42");
    const ur = fsh_rt_json_in(uInput);
    const first = fsh_rt_json_union(
      ur,
      mutPtrOf(uBuf[0]),
      ptrOf(desc[0]),
      cString("string | number"),
    );
    assert(first === 1, `expected member 1 (number), got ${first}`);
    let numOut: i128 = 0;
    assert(
      fsh_rt_json_int(ur, mutPtrOf(numOut), 64, 1, cString("i64")) === 1,
      "read 42",
    );
    assert(
      fsh_rt_json_won(ur, mutPtrOf(uBuf[0]), ptrOf(desc[0])) === -1,
      "won settles union",
    );
    assert((fsh_rt_json_close(ur) as usize) === 0, "union no error");
    fsh_rt_str_release(uInput);

    // Union failure path (boolean doesn't match string | number).
    const uBadInput = toRuntimeFshStr("true");
    const ubr = fsh_rt_json_in(uBadInput);
    let m = fsh_rt_json_union(
      ubr,
      mutPtrOf(uBuf[0]),
      ptrOf(desc[0]),
      cString("string | number"),
    );
    // Quiet pass ruled out both -> loud pass tries 0 then 1.
    assert(m === 0, `expected loud member 0, got ${m}`);
    let sOut: Ptr<u8> = nullPtr<u8>();
    assert(
      fsh_rt_json_text(ubr, mutPtrOf(sOut), cString("string")) === 0,
      "member 0 fails",
    );
    m = fsh_rt_json_lost(
      ubr,
      mutPtrOf(uBuf[0]),
      ptrOf(desc[0]),
      cString("string | number"),
    );
    assert(m === 1, `expected loud member 1, got ${m}`);
    assert(
      fsh_rt_json_int(ubr, mutPtrOf(numOut), 64, 1, cString("i64")) === 0,
      "member 1 fails",
    );
    m = fsh_rt_json_lost(
      ubr,
      mutPtrOf(uBuf[0]),
      ptrOf(desc[0]),
      cString("string | number"),
    );
    assert(m === -1, `expected -1 after all members fail, got ${m}`);
    const uErr = takeRuntimeFshStr(fsh_rt_json_close(ubr));
    assert(
      uErr === "expected string | number at $",
      `unexpected uErr: ${uErr}`,
    );
    fsh_rt_str_release(uBadInput);
  }
});

test("C-ABI out-of-bounds collect_* returns valid persistent NUL string", () => {
  unsafe {
    fsh_rt_json_collect_clear();
    const pNeg = fsh_rt_json_collect_path(-1);
    const eNeg = fsh_rt_json_collect_expected(-1);
    const mNeg = fsh_rt_json_collect_message(-1);
    const pOob = fsh_rt_json_collect_path(99);
    const eOob = fsh_rt_json_collect_expected(99);
    const mOob = fsh_rt_json_collect_message(99);
    assert((pNeg as usize) !== 0 && pNeg.read() === 0, "path(-1) valid NUL");
    assert(
      (eNeg as usize) !== 0 && eNeg.read() === 0,
      "expected(-1) valid NUL",
    );
    assert((mNeg as usize) !== 0 && mNeg.read() === 0, "message(-1) valid NUL");
    assert((pOob as usize) !== 0 && pOob.read() === 0, "path(99) valid NUL");
    assert(
      (eOob as usize) !== 0 && eOob.read() === 0,
      "expected(99) valid NUL",
    );
    assert((mOob as usize) !== 0 && mOob.read() === 0, "message(99) valid NUL");
    assert(fromCString(pNeg) === "", "fromCString(path(-1)) empty");
    assert(fromCString(eOob) === "", "fromCString(expected(99)) empty");
    assert(fromCString(mOob) === "", "fromCString(message(99)) empty");
    assert(
      (pNeg as usize) === (pOob as usize),
      "persistent empty string pointer",
    );
  }
});

test("C-ABI json_in consumes exact flag and json_float rounding tie-breaks f32 vs f64 union", () => {
  unsafe {
    fsh_rt_json_exact();
    const exactInput = toRuntimeFshStr("2e999");
    const er = fsh_rt_json_in(exactInput);
    let fExact: f64 = 0.0;
    assert(
      fsh_rt_json_float(er, mutPtrOf(fExact), cString("f64")) === 1,
      "exact float ok",
    );
    assert(Number.isNaN(fExact), "2e999 in exact mode should be NaN");
    assert((fsh_rt_json_close(er) as usize) === 0, "exact close ok");
    fsh_rt_str_release(exactInput);

    const normInput = toRuntimeFshStr("2e999");
    const nr = fsh_rt_json_in(normInput);
    let fNorm: f64 = 0.0;
    assert(
      fsh_rt_json_float(nr, mutPtrOf(fNorm), cString("f64")) === 1,
      "normal float ok",
    );
    assert(
      !Number.isNaN(fNorm) && !Number.isFinite(fNorm) && fNorm > 0.0,
      "2e999 normal is +Inf",
    );
    assert((fsh_rt_json_close(nr) as usize) === 0, "normal close ok");
    fsh_rt_str_release(normInput);

    let desc: FixedArray<u8, 5> = [2, 8, 0, 8, 0];
    let uBuf: FixedArray<u8, 136> = [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    const rInput = toRuntimeFshStr("3.141592653589793");
    const rr = fsh_rt_json_in(rInput);
    let m = fsh_rt_json_union(
      rr,
      mutPtrOf(uBuf[0]),
      ptrOf(desc[0]),
      cString("f32 | f64"),
    );
    assert(m === 0, "first tries member 0 (f32)");
    let f0: f64 = 0.0;
    assert(
      fsh_rt_json_float(rr, mutPtrOf(f0), cString("f32")) === 1,
      "f32 reads 0.1",
    );
    m = fsh_rt_json_won(rr, mutPtrOf(uBuf[0]), ptrOf(desc[0]));
    assert(
      m === 1,
      `f32 lost digits so union should try member 1 (f64), got ${m}`,
    );
    let f1: f64 = 0.0;
    assert(
      fsh_rt_json_float(rr, mutPtrOf(f1), cString("f64")) === 1,
      "f64 reads 0.1",
    );
    m = fsh_rt_json_won(rr, mutPtrOf(uBuf[0]), ptrOf(desc[0]));
    assert(m === -1, "f64 has 0 loss and wins union");
    assert((fsh_rt_json_close(rr) as usize) === 0, "rounding union close ok");
    fsh_rt_str_release(rInput);
  }
});

test("C-ABI nested union lookahead, dry-run activation, and note memoization", () => {
  unsafe {
    // Discriminated object union via unionLook:
    // Member 0: { kind: "a" }, Member 1: { kind: "b" }
    let objDesc: FixedArray<u8, 29> = [
      2, 1, 12, 1, 68, 1, 1, 4, 107, 105, 110, 100, 4, 1, 97, 1, 12, 1, 68, 1,
      1, 4, 107, 105, 110, 100, 4, 1, 98,
    ];
    let uBuf: FixedArray<u8, 136> = [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    const objInput = toRuntimeFshStr('{"kind":"b"}');
    const or = fsh_rt_json_in(objInput);
    const picked = fsh_rt_json_union(
      or,
      mutPtrOf(uBuf[0]),
      ptrOf(objDesc[0]),
      cString("A | B"),
    );
    assert(
      picked === 1,
      `unionLook should jump directly to member 1, got ${picked}`,
    );
    assert(fsh_rt_json_skip(or) === 1, "skip matched object");
    assert(
      fsh_rt_json_won(or, mutPtrOf(uBuf[0]), ptrOf(objDesc[0])) === -1,
      "union settles",
    );
    assert((fsh_rt_json_close(or) as usize) === 0, "object union close ok");
    fsh_rt_str_release(objInput);

    // Nested union memoization: outer union of 2 array members, inner union of 2 array members.
    let arrDesc: FixedArray<u8, 5> = [2, 2, 0, 2, 0];
    let outerU: FixedArray<u8, 136> = [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    let innerU: FixedArray<u8, 136> = [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    const nestedInput = toRuntimeFshStr("[[1]]");
    const nr = fsh_rt_json_in(nestedInput);
    let om = fsh_rt_json_union(
      nr,
      mutPtrOf(outerU[0]),
      ptrOf(arrDesc[0]),
      cString("Outer"),
    );
    assert(om === 0, "outer tries member 0");
    assert(fsh_rt_json_open(nr, 91, cString("array")) === 1, "open outer [");
    let im = fsh_rt_json_union(
      nr,
      mutPtrOf(innerU[0]),
      ptrOf(arrDesc[0]),
      cString("Inner"),
    );
    assert(im === 0, "inner tries member 0 in dry-run");
    im = fsh_rt_json_lost(
      nr,
      mutPtrOf(innerU[0]),
      ptrOf(arrDesc[0]),
      cString("Inner"),
    );
    assert(im === 1, "inner tries member 1");
    assert(fsh_rt_json_skip(nr) === 1, "inner member 1 reads [1]");
    im = fsh_rt_json_won(nr, mutPtrOf(innerU[0]), ptrOf(arrDesc[0]));
    assert(im === 1, `inner dry-run replays winning member 1, got ${im}`);
    assert(fsh_rt_json_skip(nr) === 1, "inner member 1 real read");
    im = fsh_rt_json_won(nr, mutPtrOf(innerU[0]), ptrOf(arrDesc[0]));
    assert(im === -1, "inner settles");

    om = fsh_rt_json_lost(
      nr,
      mutPtrOf(outerU[0]),
      ptrOf(arrDesc[0]),
      cString("Outer"),
    );
    assert(om === 1, "outer tries member 1");
    assert(fsh_rt_json_open(nr, 91, cString("array")) === 1, "re-open outer [");
    im = fsh_rt_json_union(
      nr,
      mutPtrOf(innerU[0]),
      ptrOf(arrDesc[0]),
      cString("Inner"),
    );
    assert(
      im === 1,
      `memoized inner union should jump directly to member 1, got ${im}`,
    );
    assert(fsh_rt_json_skip(nr) === 1, "inner reads [1]");
    im = fsh_rt_json_won(nr, mutPtrOf(innerU[0]), ptrOf(arrDesc[0]));
    assert(im === -1, "inner settles immediately");
    assert(fsh_rt_json_more(nr, 93, 0) === 0, "close outer ]");
    om = fsh_rt_json_won(nr, mutPtrOf(outerU[0]), ptrOf(arrDesc[0]));
    assert(om === -1, "outer settles");
    assert((fsh_rt_json_close(nr) as usize) === 0, "nested union close ok");
    fsh_rt_str_release(nestedInput);

    // Discriminated object union with boolean/null literal discriminants:
    // Member 0: { ok: true }, Member 1: { ok: false }, Member 2: { ok: null }
    let litDesc: FixedArray<u8, 47> = [
      3, 1, 13, 1, 80, 1, 1, 2, 111, 107, 16, 4, 116, 114, 117, 101, 1, 14, 1,
      80, 1, 1, 2, 111, 107, 16, 5, 102, 97, 108, 115, 101, 1, 13, 1, 96, 1, 1,
      2, 111, 107, 32, 4, 110, 117, 108, 108,
    ];
    let litU: FixedArray<u8, 144> = [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    const trueIn = toRuntimeFshStr('{"ok":true}');
    const tr = fsh_rt_json_in(trueIn);
    assert(
      fsh_rt_json_union(
        tr,
        mutPtrOf(litU[0]),
        ptrOf(litDesc[0]),
        cString("T | F | N"),
      ) === 0,
      "ok:true selects member 0",
    );
    assert(fsh_rt_json_skip(tr) === 1, "skip ok:true");
    assert(
      fsh_rt_json_won(tr, mutPtrOf(litU[0]), ptrOf(litDesc[0])) === -1,
      "ok:true settles",
    );
    assert((fsh_rt_json_close(tr) as usize) === 0, "ok:true close ok");
    fsh_rt_str_release(trueIn);

    const falseIn = toRuntimeFshStr('{"ok":false}');
    const fr = fsh_rt_json_in(falseIn);
    assert(
      fsh_rt_json_union(
        fr,
        mutPtrOf(litU[0]),
        ptrOf(litDesc[0]),
        cString("T | F | N"),
      ) === 1,
      "ok:false selects member 1",
    );
    assert(fsh_rt_json_skip(fr) === 1, "skip ok:false");
    assert(
      fsh_rt_json_won(fr, mutPtrOf(litU[0]), ptrOf(litDesc[0])) === -1,
      "ok:false settles",
    );
    assert((fsh_rt_json_close(fr) as usize) === 0, "ok:false close ok");
    fsh_rt_str_release(falseIn);

    const nullIn = toRuntimeFshStr('{"ok":null}');
    const nulr = fsh_rt_json_in(nullIn);
    assert(
      fsh_rt_json_union(
        nulr,
        mutPtrOf(litU[0]),
        ptrOf(litDesc[0]),
        cString("T | F | N"),
      ) === 2,
      "ok:null selects member 2",
    );
    assert(fsh_rt_json_skip(nulr) === 1, "skip ok:null");
    assert(
      fsh_rt_json_won(nulr, mutPtrOf(litU[0]), ptrOf(litDesc[0])) === -1,
      "ok:null settles",
    );
    assert((fsh_rt_json_close(nulr) as usize) === 0, "ok:null close ok");
    fsh_rt_str_release(nullIn);
  }
});
