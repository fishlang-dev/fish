// Standalone unit tests for the Fish inspect and format runtime unit
// (src/runtime/fish/format_core.fsh and src/runtime/fish/format.fsh).
import { readFileSync } from "std:fs";
import {
  fsh_rt_console_table,
  fsh_rt_format,
  fsh_rt_insp_append,
  fsh_rt_insp_buffer,
  fsh_rt_insp_done,
  fsh_rt_insp_entry,
  fsh_rt_insp_error,
  fsh_rt_insp_list,
  fsh_rt_insp_named,
  fsh_rt_insp_node_buffer,
  fsh_rt_insp_push,
  fsh_rt_insp_start,
  fsh_rt_insp_variant,
  fsh_rt_inspect_with,
  fsh_rt_str_form,
  fsh_rt_str_points,
  fsh_rt_str_to_well_formed,
  fsh_rt_str_well_formed,
  fsh_rt_text_add,
  fsh_rt_text_done,
  fsh_rt_text_f32,
  fsh_rt_text_f64,
  fsh_rt_text_i128,
  fsh_rt_text_i64,
  fsh_rt_text_new,
  fsh_rt_text_raw,
  fsh_rt_text_u128,
  fsh_rt_text_u64,
} from "../../src/runtime/fish/format.fsh";
import {
  defaultInspectOptions,
  formatArgBigInt,
  formatArgBool,
  formatArgFloat,
  formatArgInt,
  formatArgNull,
  formatArgParts,
  formatArgString,
  formatConsoleTable,
  formatF64,
  formatPowerAssert,
  formatUtil,
  FSH_FARG_FLOAT,
  FSH_FARG_INT,
  FSH_FARG_STRING,
  FSH_INSP_ARRAY,
  FSH_INSP_MAP,
  FSH_INSP_OBJECT,
  inspectArray,
  inspectBigInt,
  inspectBool,
  inspectBuffer,
  inspectDate,
  inspectDone,
  inspectError,
  inspectInt,
  inspectMap,
  inspectNode,
  inspectNodeBuffer,
  inspectNodeWithOptions,
  inspectNull,
  inspectNumber,
  inspectObject,
  inspectSet,
  inspectStartDepth,
  inspectString,
  inspectStringBytes,
  inspectUndefined,
  inspectVariant,
  parseNormalizationForm,
  quoteString,
  stringToUtf8Bytes,
  type FormatArg,
  type InspectNode,
} from "../../src/runtime/fish/format_core.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_str_from_points(
  points: Ptr<u32>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8>;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;
declare function fsh_rt_insp_text(text: Ptr<u8>): MutPtr<u8>;
declare function fsh_rt_insp_i64(n: i64): MutPtr<u8>;
declare function fsh_rt_insp_string(s: MutPtr<u8>): MutPtr<u8>;
declare function fsh_rt_insp_object(name: Ptr<u8>): MutPtr<u8>;

@derive(Json)
class FixtureCase {
  call: string = "";
  expected: string = "";
}

@derive(Json)
class FixtureFile {
  source: string = "";
  cases: FixtureCase[] = [];
  left: FixtureCase[] = [];
}

function loadFixture(path: string): FixtureFile {
  try {
    const raw = readFileSync(path, "utf8");
    try {
      return JSON.parse<FixtureFile>(raw);
    } catch (_je) {
      assert(false, `failed to parse fixture JSON ${path}`);
      return new FixtureFile();
    }
  } catch (_ie) {
    assert(false, `failed to read fixture ${path}`);
    return new FixtureFile();
  }
}

function makeRuntimeStrFromPoints(points: Ref<u32[]>): MutPtr<u8> {
  const n = points.length as i64;
  let nul: u8 = 0;
  if (n === 0) {
    return unsafe {
      fsh_rt_str_from_points(nullPtr<u32>() as Ptr<u32>, 0, ptrOf(nul))
    };
  }
  const buf = unsafe { fsh_rt_alloc(n * 4) as MutPtr<u32> };
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      buf.offset(i).write(points[i as usize]!);
    }
  }
  const made = unsafe {
    fsh_rt_str_from_points(buf as Ptr<u32>, n, ptrOf(nul))
  };
  unsafe {
    fsh_rt_free(buf as MutPtr<u8>);
  }
  return made;
}

function makeRuntimeStr(s: string): MutPtr<u8> {
  const bytes = stringToUtf8Bytes(s);
  let pts: u32[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    const b0 = bytes[i]! as u32;
    if (b0 < 0x80) {
      pts.push(b0);
      i += 1;
    } else if (b0 < 0xe0) {
      pts.push(((b0 & 0x1f) << 6) | ((bytes[i + 1]! as u32) & 0x3f));
      i += 2;
    } else if (b0 < 0xf0) {
      pts.push(
        ((b0 & 0x0f) << 12) |
          (((bytes[i + 1]! as u32) & 0x3f) << 6) |
          ((bytes[i + 2]! as u32) & 0x3f),
      );
      i += 3;
    } else {
      pts.push(
        ((b0 & 0x07) << 18) |
          (((bytes[i + 1]! as u32) & 0x3f) << 12) |
          (((bytes[i + 2]! as u32) & 0x3f) << 6) |
          ((bytes[i + 3]! as u32) & 0x3f),
      );
      i += 4;
    }
  }
  return makeRuntimeStrFromPoints(pts);
}

function readRuntimeStr(s: MutPtr<u8>): string {
  let n: i64 = 0;
  const pts = fsh_rt_str_points(s, mutPtrOf(n));
  let bytes: u8[] = [];
  for (let i: i64 = 0; i < n; i++) {
    const cp = unsafe { pts.offset(i).read() };
    if (cp < 0x80) {
      bytes.push(cp as u8);
    } else if (cp < 0x800) {
      bytes.push((0xc0 | (cp >> 6)) as u8);
      bytes.push((0x80 | (cp & 0x3f)) as u8);
    } else if (cp < 0x10000) {
      bytes.push((0xe0 | (cp >> 12)) as u8);
      bytes.push((0x80 | ((cp >> 6) & 0x3f)) as u8);
      bytes.push((0x80 | (cp & 0x3f)) as u8);
    } else {
      bytes.push((0xf0 | (cp >> 18)) as u8);
      bytes.push((0x80 | ((cp >> 12) & 0x3f)) as u8);
      bytes.push((0x80 | ((cp >> 6) & 0x3f)) as u8);
      bytes.push((0x80 | (cp & 0x3f)) as u8);
    }
  }
  unsafe {
    fsh_rt_free(pts as MutPtr<u8>);
  }
  return new TextDecoder().decode(bytes);
}

function allocCstr(s: string): MutPtr<u8> {
  const bytes = stringToUtf8Bytes(s);
  const n = bytes.length as i64;
  const buf = unsafe { fsh_rt_alloc(n + 1) };
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      buf.offset(i).write(bytes[i as usize]!);
    }
  }
  unsafe {
    buf.offset(n).write(0);
  }
  return buf;
}

function runInspectFixtureCall(call: string): string {
  if (call === "inspect(1)") return inspectNode(inspectInt(1));
  if (call === "inspect(false)") return inspectNode(inspectBool(false));
  if (call === "inspect('')") return inspectNode(inspectString(""));
  if (call === "inspect('hello')") return inspectNode(inspectString("hello"));
  if (call === "inspect(null)") return inspectNode(inspectNull());
  if (call === "inspect('\\n\\x01')")
    return inspectNode(inspectString("\n\x01"));
  if (call === "inspect([1, 2])")
    return inspectNode(inspectArray([inspectInt(1), inspectInt(2)]));
  if (call === "inspect([1, [2, 3]])")
    return inspectNode(
      inspectArray([
        inspectInt(1),
        inspectArray([inspectInt(2), inspectInt(3)]),
      ]),
    );
  if (call === "inspect({})") return inspectNode(inspectObject("", [], []));
  if (call === "inspect({ a: 1 })")
    return inspectNode(inspectObject("", ["a"], [inspectInt(1)]));
  if (call === "inspect({ a: 1, b: 2 })")
    return inspectNode(
      inspectObject("", ["a", "b"], [inspectInt(1), inspectInt(2)]),
    );
  if (call === "inspect({ 'a': {} })")
    return inspectNode(inspectObject("", ["a"], [inspectObject("", [], [])]));
  if (call === "inspect({ 'a': { 'b': 2 } })")
    return inspectNode(
      inspectObject("", ["a"], [inspectObject("", ["b"], [inspectInt(2)])]),
    );
  if (call === "inspect({ 'a': { 'b': { 'c': { 'd': 2 } } } })")
    return inspectNode(
      inspectObject(
        "",
        ["a"],
        [
          inspectObject(
            "",
            ["b"],
            [
              inspectObject(
                "",
                ["c"],
                [inspectObject("", ["d"], [inspectInt(2)])],
              ),
            ],
          ),
        ],
      ),
    );
  if (call === "inspect(0)") return inspectNode(inspectInt(0));
  if (call === "inspect(-0.0)") return inspectNode(inspectNumber(-0.0));
  if (call === "inspect(-5e-324)") return inspectNode(inspectNumber(-5e-324));
  if (call === "inspect(new Set([1, 2, 3]))")
    return inspectNode(
      inspectSet([inspectInt(1), inspectInt(2), inspectInt(3)]),
    );
  if (call === "inspect(new Map([[1, 'a'], [2, 'b'], [3, 'c']]))")
    return inspectNode(
      inspectMap([
        inspectInt(1),
        inspectString("a"),
        inspectInt(2),
        inspectString("b"),
        inspectInt(3),
        inspectString("c"),
      ]),
    );
  if (call === 'inspect("\'")') return inspectNode(inspectString("'"));
  if (call === "inspect('\"\\'')") return inspectNode(inspectString("\"'"));
  if (call === "inspect('\"\\'${a}')")
    return inspectNode(inspectString("\"'${a}"));
  if (call === "inspect(1234567891234567891234.0)")
    return inspectNode(inspectNumber(1234567891234567891234.0));
  if (call === "inspect(999)") return inspectNode(inspectInt(999));
  return `__UNHANDLED_INSPECT__: ${call}`;
}

function fmt(args: Ref<FormatArg[]>): string {
  const res = formatUtil(args);
  assert(res.ok, `formatUtil failed: ${res.error}`);
  return res.output;
}

function runFormatFixtureCall(call: string): string {
  if (call === "format('')") return fmt([formatArgString("")]);
  if (call === "format([0])")
    return fmt([formatArgParts("0", inspectArray([inspectInt(0)]), "[0]")]);
  if (call === "format({})")
    return fmt([
      formatArgParts("[object Object]", inspectObject("", [], []), "{}"),
    ]);
  if (call === "format({ foo: 42 })")
    return fmt([
      formatArgParts(
        "[object Object]",
        inspectObject("", ["foo"], [inspectInt(42)]),
        '{"foo":42}',
      ),
    ]);
  if (call === "format(null)") return fmt([formatArgNull()]);
  if (call === "format(true)") return fmt([formatArgBool(true)]);
  if (call === "format(false)") return fmt([formatArgBool(false)]);
  if (call === "format('test')") return fmt([formatArgString("test")]);
  if (call === "format('foo', 'bar', 'baz')")
    return fmt([
      formatArgString("foo"),
      formatArgString("bar"),
      formatArgString("baz"),
    ]);
  if (call === "format('%d')") return fmt([formatArgString("%d")]);
  if (call === "format('%d', 42.0)")
    return fmt([formatArgString("%d"), formatArgFloat(42.0)]);
  if (call === "format('%d', 42)")
    return fmt([formatArgString("%d"), formatArgInt(42)]);
  if (call === "format('%d', '42')")
    return fmt([formatArgString("%d"), formatArgString("42")]);
  if (call === "format('%d', '42.0')")
    return fmt([formatArgString("%d"), formatArgString("42.0")]);
  if (call === "format('%d', 1.5)")
    return fmt([formatArgString("%d"), formatArgFloat(1.5)]);
  if (call === "format('%d', -0.5)")
    return fmt([formatArgString("%d"), formatArgFloat(-0.5)]);
  if (call === "format('%d', -0.0)")
    return fmt([formatArgString("%d"), formatArgFloat(-0.0)]);
  if (call === "format('%d', '')")
    return fmt([formatArgString("%d"), formatArgString("")]);
  if (call === "format('%d', ' -0.000')")
    return fmt([formatArgString("%d"), formatArgString(" -0.000")]);
  if (call === "format('%d %d', 42, 43)")
    return fmt([formatArgString("%d %d"), formatArgInt(42), formatArgInt(43)]);
  if (call === "format('%d %d', 42)")
    return fmt([formatArgString("%d %d"), formatArgInt(42)]);
  if (call === "format('%d', 1180591620717411303424.0)")
    return fmt([
      formatArgString("%d"),
      formatArgFloat(1180591620717411303424.0),
    ]);
  if (call === "format('%i')") return fmt([formatArgString("%i")]);
  if (call === "format('%i', 42.0)")
    return fmt([formatArgString("%i"), formatArgFloat(42.0)]);
  if (call === "format('%i', 42)")
    return fmt([formatArgString("%i"), formatArgInt(42)]);
  if (call === "format('%i', '42')")
    return fmt([formatArgString("%i"), formatArgString("42")]);
  if (call === "format('%i', '42.0')")
    return fmt([formatArgString("%i"), formatArgString("42.0")]);
  if (call === "format('%i', 1.5)")
    return fmt([formatArgString("%i"), formatArgFloat(1.5)]);
  if (call === "format('%i', -0.5)")
    return fmt([formatArgString("%i"), formatArgFloat(-0.5)]);
  if (call === "format('%i', '')")
    return fmt([formatArgString("%i"), formatArgString("")]);
  if (call === "format('%i %i', 42, 43)")
    return fmt([formatArgString("%i %i"), formatArgInt(42), formatArgInt(43)]);
  if (call === "format('%i %i', 42)")
    return fmt([formatArgString("%i %i"), formatArgInt(42)]);
  if (call === "format('%i', 1180591620717411303424.0)")
    return fmt([
      formatArgString("%i"),
      formatArgFloat(1180591620717411303424.0),
    ]);
  if (call === "format('%f')") return fmt([formatArgString("%f")]);
  if (call === "format('%f', 42.0)")
    return fmt([formatArgString("%f"), formatArgFloat(42.0)]);
  if (call === "format('%f', 42)")
    return fmt([formatArgString("%f"), formatArgInt(42)]);
  if (call === "format('%f', '42')")
    return fmt([formatArgString("%f"), formatArgString("42")]);
  if (call === "format('%f', '-0.0')")
    return fmt([formatArgString("%f"), formatArgString("-0.0")]);
  if (call === "format('%f', '42.0')")
    return fmt([formatArgString("%f"), formatArgString("42.0")]);
  if (call === "format('%f', 1.5)")
    return fmt([formatArgString("%f"), formatArgFloat(1.5)]);
  if (call === "format('%f', -0.5)")
    return fmt([formatArgString("%f"), formatArgFloat(-0.5)]);
  if (call === "format('%f', '')")
    return fmt([formatArgString("%f"), formatArgString("")]);
  if (call === "format('%f %f', 42, 43)")
    return fmt([formatArgString("%f %f"), formatArgInt(42), formatArgInt(43)]);
  if (call === "format('%f %f', 42)")
    return fmt([formatArgString("%f %f"), formatArgInt(42)]);
  if (call === "format('%s')") return fmt([formatArgString("%s")]);
  if (call === "format('%s', null)")
    return fmt([formatArgString("%s"), formatArgNull()]);
  if (call === "format('%s', 'foo')")
    return fmt([formatArgString("%s"), formatArgString("foo")]);
  if (call === "format('%s', 42)")
    return fmt([formatArgString("%s"), formatArgInt(42)]);
  if (call === "format('%s', '42')")
    return fmt([formatArgString("%s"), formatArgString("42")]);
  if (call === "format('%s', -0.0)")
    return fmt([formatArgString("%s"), formatArgFloat(-0.0)]);
  if (call === "format('%s', '-0.0')")
    return fmt([formatArgString("%s"), formatArgString("-0.0")]);
  if (call === "format('%s %s', 42, 43)")
    return fmt([formatArgString("%s %s"), formatArgInt(42), formatArgInt(43)]);
  if (call === "format('%s %s', 42)")
    return fmt([formatArgString("%s %s"), formatArgInt(42)]);
  if (call === "format('%s', true)")
    return fmt([formatArgString("%s"), formatArgBool(true)]);
  if (call === "format('%s', { a: [1, 2, 3] })")
    return fmt([
      formatArgString("%s"),
      formatArgParts(
        "[object Object]",
        inspectObject(
          "",
          ["a"],
          [inspectArray([inspectInt(1), inspectInt(2), inspectInt(3)])],
        ),
        '{"a":[1,2,3]}',
      ),
    ]);
  if (call === "format('%s', { toString: 5 })")
    return fmt([
      formatArgString("%s"),
      formatArgParts(
        "[object Object]",
        inspectObject("", ["toString"], [inspectInt(5)]),
        '{"toString":5}',
      ),
    ]);
  if (call === "format('%j')") return fmt([formatArgString("%j")]);
  if (call === "format('%o')") return fmt([formatArgString("%o")]);
  if (call === "format('%o', 42)")
    return fmt([formatArgString("%o"), formatArgInt(42)]);
  if (call === "format('%o', 'foo')")
    return fmt([formatArgString("%o"), formatArgString("foo")]);
  if (call === "format('%O')") return fmt([formatArgString("%O")]);
  if (call === "format('%O', 42)")
    return fmt([formatArgString("%O"), formatArgInt(42)]);
  if (call === "format('%O', 'foo')")
    return fmt([formatArgString("%O"), formatArgString("foo")]);
  if (call === "format('%%s%s', 'foo')")
    return fmt([formatArgString("%%s%s"), formatArgString("foo")]);
  if (call === "format('%s:%s')") return fmt([formatArgString("%s:%s")]);
  if (call === "format('%s:%s', 'foo')")
    return fmt([formatArgString("%s:%s"), formatArgString("foo")]);
  if (call === "format('%s:%i', 'foo')")
    return fmt([formatArgString("%s:%i"), formatArgString("foo")]);
  if (call === "format('%s:%f', 'foo')")
    return fmt([formatArgString("%s:%f"), formatArgString("foo")]);
  if (call === "format('%s:%s', 'foo', 'bar')")
    return fmt([
      formatArgString("%s:%s"),
      formatArgString("foo"),
      formatArgString("bar"),
    ]);
  if (call === "format('%s:%s', 'foo', 'bar', 'baz')")
    return fmt([
      formatArgString("%s:%s"),
      formatArgString("foo"),
      formatArgString("bar"),
      formatArgString("baz"),
    ]);
  if (call === "format('%%%s%%', 'hi')")
    return fmt([formatArgString("%%%s%%"), formatArgString("hi")]);
  if (call === "format('%%%s%%%%', 'hi')")
    return fmt([formatArgString("%%%s%%%%"), formatArgString("hi")]);
  if (call === "format('%sbc%%def', 'a')")
    return fmt([formatArgString("%sbc%%def"), formatArgString("a")]);
  if (call === "format('%d:%d', 12, 30)")
    return fmt([formatArgString("%d:%d"), formatArgInt(12), formatArgInt(30)]);
  if (call === "format('%d:%d', 12)")
    return fmt([formatArgString("%d:%d"), formatArgInt(12)]);
  if (call === "format('%d:%d')") return fmt([formatArgString("%d:%d")]);
  if (call === "format('%i:%i', 12, 30)")
    return fmt([formatArgString("%i:%i"), formatArgInt(12), formatArgInt(30)]);
  if (call === "format('%i:%i', 12)")
    return fmt([formatArgString("%i:%i"), formatArgInt(12)]);
  if (call === "format('%i:%i')") return fmt([formatArgString("%i:%i")]);
  if (call === "format('%f:%f', 12, 30)")
    return fmt([formatArgString("%f:%f"), formatArgInt(12), formatArgInt(30)]);
  if (call === "format('%f:%f', 12)")
    return fmt([formatArgString("%f:%f"), formatArgInt(12)]);
  if (call === "format('%f:%f')") return fmt([formatArgString("%f:%f")]);
  if (call === "format('o: %j, a: %j')")
    return fmt([formatArgString("o: %j, a: %j")]);
  if (call === "format('o: %o, a: %o', {})")
    return fmt([
      formatArgString("o: %o, a: %o"),
      formatArgParts("[object Object]", inspectObject("", [], []), "{}"),
    ]);
  if (call === "format('o: %O, a: %O')")
    return fmt([formatArgString("o: %O, a: %O")]);
  if (call === "format('a% b', 'x')")
    return fmt([formatArgString("a% b"), formatArgString("x")]);
  if (call === "format('percent: %d%, fraction: %d', 10, 0.1)")
    return fmt([
      formatArgString("percent: %d%, fraction: %d"),
      formatArgInt(10),
      formatArgFloat(0.1),
    ]);
  if (call === "format('abc%', 1)")
    return fmt([formatArgString("abc%"), formatArgInt(1)]);
  if (call === "format('%i', 1, 'number')")
    return fmt([
      formatArgString("%i"),
      formatArgInt(1),
      formatArgString("number"),
    ]);
  if (call === "format('%c')") return fmt([formatArgString("%c")]);
  if (call === "format('%cab')") return fmt([formatArgString("%cab")]);
  if (call === "format('%cab', 'color: blue')")
    return fmt([formatArgString("%cab"), formatArgString("color: blue")]);
  if (call === "format('%cab', 'color: blue', 'c')")
    return fmt([
      formatArgString("%cab"),
      formatArgString("color: blue"),
      formatArgString("c"),
    ]);
  if (call === "format('1', '1')")
    return fmt([formatArgString("1"), formatArgString("1")]);
  if (call === "format(1, '1')")
    return fmt([formatArgInt(1), formatArgString("1")]);
  if (call === "format('1', 1)")
    return fmt([formatArgString("1"), formatArgInt(1)]);
  if (call === "format(1, -0.0)")
    return fmt([formatArgInt(1), formatArgFloat(-0.0)]);
  if (call === "format('1', \"'\")")
    return fmt([formatArgString("1"), formatArgString("'")]);
  if (call === 'format(1, "\'")')
    return fmt([formatArgInt(1), formatArgString("'")]);
  if (call === "format('1', 'number')")
    return fmt([formatArgString("1"), formatArgString("number")]);
  if (call === "format(1, 'number')")
    return fmt([formatArgInt(1), formatArgString("number")]);
  // Additional %j cases from format.json's left list.
  if (call === "format('%j', 42)")
    return fmt([formatArgString("%j"), formatArgInt(42)]);
  if (call === "format('%j', '42')")
    return fmt([formatArgString("%j"), formatArgString("42")]);
  if (call === "format('%j %j', 42, 43)")
    return fmt([formatArgString("%j %j"), formatArgInt(42), formatArgInt(43)]);
  if (call === "format('%j %j', 42)")
    return fmt([formatArgString("%j %j"), formatArgInt(42)]);
  if (call === "format('o: %j, a: %j', {})")
    return fmt([
      formatArgString("o: %j, a: %j"),
      formatArgParts("[object Object]", inspectObject("", [], []), "{}"),
    ]);
  return `__UNHANDLED_FORMAT__: ${call}`;
}

test("Node inspect.json fixture matches byte-for-byte", () => {
  const fixture = loadFixture("../fixtures/node/inspect.json");
  assert(fixture.cases.length === 24, "expected 24 cases in inspect.json");
  for (let i: usize = 0; i < fixture.cases.length; i++) {
    const call = fixture.cases[i]!.call;
    const expected = fixture.cases[i]!.expected;
    const actual = runInspectFixtureCall(call);
    assert(
      actual === expected,
      `inspect.json[${i}] ${call}: got '${actual}', expected '${expected}'`,
    );
  }
});

test("Node format.json fixture matches byte-for-byte including %j cases", () => {
  const fixture = loadFixture("../fixtures/node/format.json");
  assert(fixture.cases.length > 90, "expected 90+ cases in format.json");
  for (let i: usize = 0; i < fixture.cases.length; i++) {
    const call = fixture.cases[i]!.call;
    const expected = fixture.cases[i]!.expected;
    const actual = runFormatFixtureCall(call);
    assert(
      actual === expected,
      `format.json[${i}] ${call}: got '${actual}', expected '${expected}'`,
    );
  }
  for (let i: usize = 0; i < fixture.left.length; i++) {
    const call = fixture.left[i]!.call;
    const expected = fixture.left[i]!.expected;
    const actual = runFormatFixtureCall(call);
    assert(
      actual === expected,
      `format.json left[${i}] ${call}: got '${actual}', expected '${expected}'`,
    );
  }
});

test("edge cases: numbers, control chars, surrogates, quoting, empty collections", () => {
  assert(formatF64(-0.0) === "-0", "-0 formats as -0");
  assert(formatF64(0.0) === "0", "0 formats as 0");
  assert(formatF64(Number.NaN) === "NaN", "NaN");
  assert(formatF64(Number.POSITIVE_INFINITY) === "Infinity", "Infinity");
  assert(formatF64(-Number.POSITIVE_INFINITY) === "-Infinity", "-Infinity");

  assert(
    inspectNode(inspectUndefined()) === "undefined",
    "undefined inspects as undefined",
  );
  assert(
    inspectNode(inspectBigInt("9007199254740993")) === "9007199254740993n",
    "bigint",
  );
  assert(
    quoteString("\x00\b\t\n\f\r\x1f\x7f") ===
      "'\\x00\\b\\t\\n\\f\\r\\x1F\\x7F'",
    "ASCII control escapes",
  );
  // C1 control U+0085 (UTF-8: C2 85) and lone surrogate U+D800 (WTF-8: ED A0 80).
  const specialBytes: u8[] = [0xc2, 0x85, 0xed, 0xa0, 0x80];
  assert(
    inspectNode(inspectStringBytes(specialBytes)) === "'\\x85\\ud800'",
    "C1 control and lone surrogate escaping",
  );

  // Empty collections.
  assert(inspectNode(inspectArray([])) === "[]", "empty array");
  assert(inspectNode(inspectObject("", [], [])) === "{}", "empty object");
  assert(inspectNode(inspectMap([])) === "Map(0) {}", "empty map");
  assert(inspectNode(inspectSet([])) === "Set(0) {}", "empty set");
  assert(
    inspectNode(inspectObject("Point", [], [])) === "Point {}",
    "empty class",
  );
  assert(inspectNode(inspectVariant("None", [])) === "None", "empty variant");
  assert(
    inspectNode(inspectVariant("Some", [inspectInt(42)])) === "Some(42)",
    "variant with payload",
  );
});

test("circular references, depth truncation, key quoting, and ANSI colors", () => {
  // Self-referential object: <ref *1> { a: 1, self: [Circular *1] }
  const innerRef = inspectObject("", [], [], 1);
  const root = inspectObject("", ["a", "self"], [inspectInt(1), innerRef], 1);
  assert(
    inspectNode(root) === "<ref *1> { a: 1, self: [Circular *1] }",
    `circular object: got ${inspectNode(root)}`,
  );

  // Circular array: <ref *1> [ 1, [Circular *1] ]
  const arrRef = inspectArray([], 0, "", 2);
  const arrRoot = inspectArray([inspectInt(1), arrRef], 2, "", 2);
  assert(
    inspectNode(arrRoot) === "<ref *1> [ 1, [Circular *1] ]",
    `circular array: got ${inspectNode(arrRoot)}`,
  );

  // Depth truncation with custom options.
  const deep = inspectObject(
    "",
    ["a"],
    [inspectObject("", ["b"], [inspectObject("", ["c"], [inspectInt(1)])])],
  );
  let opts0 = defaultInspectOptions();
  opts0.depth = 0.0;
  assert(
    inspectNodeWithOptions(deep, opts0) === "{ a: [Object] }",
    "depth 0 truncates nested object",
  );
  let optsInf = defaultInspectOptions();
  optsInf.depth = Number.POSITIVE_INFINITY;
  assert(
    inspectNodeWithOptions(deep, optsInf) === "{ a: { b: { c: 1 } } }",
    "infinite depth shows full tree",
  );

  // Key quoting including __proto__.
  const keyed = inspectObject(
    "",
    ["ok_1", "a-b", "__proto__"],
    [inspectInt(1), inspectInt(2), inspectInt(3)],
  );
  assert(
    inspectNode(keyed) === "{ ok_1: 1, 'a-b': 2, ['__proto__']: 3 }",
    `key quoting: got ${inspectNode(keyed)}`,
  );

  // ANSI colors option.
  let colorOpts = defaultInspectOptions();
  colorOpts.colors = true;
  assert(
    inspectNodeWithOptions(inspectString("hi"), colorOpts) ===
      "\x1b[32m'hi'\x1b[39m",
    "green string color",
  );
  assert(
    inspectNodeWithOptions(inspectInt(7), colorOpts) === "\x1b[33m7\x1b[39m",
    "yellow number color",
  );
  assert(
    inspectNodeWithOptions(inspectNull(), colorOpts) === "\x1b[1mnull\x1b[22m",
    "bold null color",
  );
  assert(
    inspectNodeWithOptions(inspectUndefined(), colorOpts) ===
      "\x1b[90mundefined\x1b[39m",
    "gray undefined color",
  );
  assert(
    inspectNodeWithOptions(
      inspectDate("2026-01-01T00:00:00.000Z"),
      colorOpts,
    ) === "\x1b[35m2026-01-01T00:00:00.000Z\x1b[39m",
    "magenta date color",
  );
});

test("Buffers, Errors, multiline wrapping, %o showHidden, %j errors, console.table, power-assert", () => {
  const bufBytes: u8[] = [0xde, 0xad, 0xbe, 0xef];
  assert(
    inspectNode(inspectNodeBuffer(bufBytes)) === "<Buffer de ad be ef>",
    "Node Buffer inspect",
  );
  assert(
    inspectNode(inspectBuffer(bufBytes)) ===
      "ArrayBuffer { [Uint8Contents]: <de ad be ef>, byteLength: 4 }",
    "ArrayBuffer inspect",
  );
  assert(
    inspectNode(inspectError("TypeError", "TypeError", "bad arg")) ===
      "[TypeError: bad arg]",
    "Error inspect",
  );
  assert(
    inspectNode(inspectError("CustomErr", "Error", "boom")) ===
      "[CustomErr [Error]: boom]",
    "Error subclass inspect",
  );

  // Multiline wrapping when breakLength is small.
  let narrow = defaultInspectOptions();
  narrow.breakLength = 10.0;
  const wrapped = inspectNodeWithOptions(
    inspectArray([inspectInt(100), inspectInt(200), inspectInt(300)]),
    narrow,
  );
  assert(
    wrapped === "[\n  100,\n  200,\n  300\n]",
    `multiline array: got ${wrapped}`,
  );

  // %o shows [length] on arrays; %j fails on bigint or missing json.
  const arrFmt = formatUtil([
    formatArgString("%o"),
    formatArgParts("1,2", inspectArray([inspectInt(1), inspectInt(2)])),
  ]);
  assert(
    arrFmt.ok && arrFmt.output === "[ 1, 2, [length]: 2 ]",
    `%o array: got ${arrFmt.output}`,
  );
  const bigErr = formatUtil([formatArgString("%j"), formatArgBigInt("123")]);
  assert(!bigErr.ok, "%j rejects bigint");
  const nanJson = formatUtil([
    formatArgString("%j"),
    formatArgFloat(Number.NaN),
  ]);
  assert(nanJson.ok && nanJson.output === "null", "%j NaN -> null");

  // Multi-byte Unicode trailing whitespace in %d (Number coercion).
  assert(
    fmt([formatArgString("%d"), formatArgString("42\u00a0")]) === "42",
    "%d trims trailing NBSP",
  );
  assert(
    fmt([formatArgString("%d"), formatArgString("42\u3000")]) === "42",
    "%d trims trailing ideographic space",
  );
  assert(
    fmt([formatArgString("%d"), formatArgString("\u00a0-0.0\u2003")]) === "-0",
    "%d trims surrounding Unicode whitespace and preserves -0",
  );
  assert(
    fmt([formatArgString("%d"), formatArgString("42  ")]) === "42",
    "%d trims multiple trailing ASCII spaces",
  );
  assert(
    fmt([formatArgString("%d"), formatArgString("42\u00a0\u3000")]) === "42",
    "%d trims multiple trailing multi-byte Unicode spaces",
  );

  // console.table on array of objects.
  const tbl = formatConsoleTable(
    inspectArray([
      inspectObject("", ["a", "b"], [inspectInt(1), inspectString("x")]),
      inspectObject("", ["a", "b"], [inspectInt(2), inspectString("y")]),
    ]),
  );
  assert(
    tbl.includes("(index)") && tbl.includes("'x'"),
    "console.table output",
  );

  // Power-assert diagram.
  const diag = formatPowerAssert(
    "assert(a === b)",
    [7, 13],
    [inspectInt(1), inspectInt(2)],
  );
  assert(
    diag === "assert(a === b)\n       |     |\n       |     2\n       1",
    `power-assert diagram: got ${diag}`,
  );

  // inspectDone unquotes bare string, inspects objects.
  assert(inspectDone(inspectString("plain")) === "plain", "bare string done");
  assert(inspectStartDepth(2.0) === 0, "default start depth 0");
  assert(parseNormalizationForm("NFC") === 0, "NFC form 0");
  assert(parseNormalizationForm("BAD") === -1, "invalid form -1");
});

test("Direct C-ABI tests on real runtime fsh_str* and fsh_insp* values", () => {
  // 1. fsh_rt_str_points, fsh_rt_str_well_formed, fsh_rt_str_to_well_formed, fsh_rt_str_form.
  const hello = makeRuntimeStr("hi😀");
  assert(fsh_rt_str_well_formed(hello) === 1, "valid UTF-8 is well-formed");
  let count: i64 = 0;
  const pts = fsh_rt_str_points(hello, mutPtrOf(count));
  assert(count === 3, "hi😀 has 3 code points");
  assert(unsafe { pts.offset(0).read() } === 104, "'h'");
  assert(unsafe { pts.offset(1).read() } === 105, "'i'");
  assert(unsafe { pts.offset(2).read() } === 0x1f600, "U+1F600");
  unsafe {
    fsh_rt_free(pts as MutPtr<u8>);
    fsh_rt_str_release(hello);
  }

  // Lone surrogate U+D800 -> not well-formed, toWellFormed replaces with U+FFFD.
  const lone = makeRuntimeStrFromPoints([65, 0xd800, 66]);
  assert(fsh_rt_str_well_formed(lone) === 0, "lone surrogate is ill-formed");
  const fixed = fsh_rt_str_to_well_formed(lone);
  assert(fsh_rt_str_well_formed(fixed) === 1, "fixed string is well-formed");
  assert(
    readRuntimeStr(fixed) === "A\uFFFDB",
    "lone surrogate replaced with FFFD",
  );
  unsafe {
    fsh_rt_str_release(lone);
    fsh_rt_str_release(fixed);
  }

  // Normalization forms.
  const nfkd = makeRuntimeStr("NFKD");
  let nul: u8 = 0;
  assert(fsh_rt_str_form(nfkd, ptrOf(nul)) === 3, "NFKD -> 3");
  assert(
    fsh_rt_str_form(unsafe { nullPtr<u8>() }, ptrOf(nul)) === 0,
    "NULL -> NFC (0)",
  );
  unsafe {
    fsh_rt_str_release(nfkd);
  }

  // 2. fsh_rt_insp_list / push / append / named / variant / buffer / node_buffer / error / entry / done.
  const arr = fsh_rt_insp_list(FSH_INSP_ARRAY, 2);
  fsh_rt_insp_push(arr, unsafe { fsh_rt_insp_i64(10) });
  fsh_rt_insp_push(arr, unsafe { fsh_rt_insp_i64(20) });
  const more = fsh_rt_insp_list(FSH_INSP_ARRAY, 1);
  fsh_rt_insp_push(more, unsafe { fsh_rt_insp_i64(30) });
  fsh_rt_insp_append(arr, more);
  const arrStr = fsh_rt_insp_done(arr);
  assert(readRuntimeStr(arrStr) === "[ 10, 20, 30 ]", "C-ABI array inspect");
  unsafe {
    fsh_rt_str_release(arrStr);
  }

  // Object with dynamic fsh_str* key via fsh_rt_insp_entry.
  const emptyName = allocCstr("");
  const obj = unsafe { fsh_rt_insp_object(emptyName as Ptr<u8>) };
  const dynKey = makeRuntimeStr("foo-bar");
  const valStr = makeRuntimeStr("baz");
  fsh_rt_insp_entry(obj, dynKey, unsafe { fsh_rt_insp_string(valStr) });
  const objOut = fsh_rt_insp_done(obj);
  assert(readRuntimeStr(objOut) === "{ 'foo-bar': 'baz' }", "C-ABI insp_entry");
  unsafe {
    fsh_rt_free(emptyName);
    fsh_rt_str_release(dynKey);
    fsh_rt_str_release(valStr);
    fsh_rt_str_release(objOut);
  }

  // Named Map, Variant, Buffer, NodeBuffer, Error.
  const mp = fsh_rt_insp_list(FSH_INSP_MAP, 1);
  const mapName = allocCstr("MyMap");
  fsh_rt_insp_named(mp, unsafe { mapName as Ptr<u8> });
  fsh_rt_insp_push(mp, unsafe { fsh_rt_insp_i64(1) });
  fsh_rt_insp_push(mp, unsafe { fsh_rt_insp_i64(2) });
  const mpOut = fsh_rt_insp_done(mp);
  assert(
    readRuntimeStr(mpOut) === "MyMap(1) [Map] { 1 => 2 }",
    "C-ABI named Map",
  );
  unsafe {
    fsh_rt_free(mapName);
    fsh_rt_str_release(mpOut);
  }

  const vName = allocCstr("Ok");
  const variant = fsh_rt_insp_variant(unsafe { vName as Ptr<u8> });
  fsh_rt_insp_push(variant, unsafe { fsh_rt_insp_i64(99) });
  const varOut = fsh_rt_insp_done(variant);
  assert(readRuntimeStr(varOut) === "Ok(99)", "C-ABI variant");
  unsafe {
    fsh_rt_free(vName);
    fsh_rt_str_release(varOut);
  }

  const rawBuf = unsafe { fsh_rt_alloc(3) };
  unsafe {
    rawBuf.offset(0).write(0x0a);
    rawBuf.offset(1).write(0x0b);
    rawBuf.offset(2).write(0x0c);
  }
  const abOut = fsh_rt_insp_done(
    fsh_rt_insp_buffer(unsafe { rawBuf as Ptr<u8> }, 3),
  );
  assert(
    readRuntimeStr(abOut) ===
      "ArrayBuffer { [Uint8Contents]: <0a 0b 0c>, byteLength: 3 }",
    "C-ABI ArrayBuffer",
  );
  const nbOut = fsh_rt_insp_done(
    fsh_rt_insp_node_buffer(unsafe { rawBuf as Ptr<u8> }, 3),
  );
  assert(readRuntimeStr(nbOut) === "<Buffer 0a 0b 0c>", "C-ABI NodeBuffer");
  unsafe {
    fsh_rt_free(rawBuf);
    fsh_rt_str_release(abOut);
    fsh_rt_str_release(nbOut);
  }

  const errCls = allocCstr("RangeError");
  const errName = makeRuntimeStr("RangeError");
  const errMsg = makeRuntimeStr("out of range");
  const errOut = fsh_rt_insp_done(
    fsh_rt_insp_error(unsafe { errCls as Ptr<u8> }, errName, errMsg),
  );
  assert(
    readRuntimeStr(errOut) === "[RangeError: out of range]",
    "C-ABI error",
  );
  unsafe {
    fsh_rt_free(errCls);
    fsh_rt_str_release(errName);
    fsh_rt_str_release(errMsg);
    fsh_rt_str_release(errOut);
  }

  // 3. fsh_rt_console_table & fsh_rt_insp_start.
  assert(fsh_rt_insp_start(2.0) === 0, "C-ABI insp_start(2) == 0");
  assert(fsh_rt_insp_start(0.0) === 2, "C-ABI insp_start(0) == 2");
  const tblArr = fsh_rt_insp_list(FSH_INSP_ARRAY, 1);
  fsh_rt_insp_push(tblArr, unsafe { fsh_rt_insp_i64(7) });
  const tblOut = fsh_rt_console_table(tblArr);
  assert(readRuntimeStr(tblOut).includes("Values"), "C-ABI console_table");
  unsafe {
    fsh_rt_str_release(tblOut);
  }

  // 4. fsh_rt_text_* builder.
  const sb = fsh_rt_text_new();
  const sPart = makeRuntimeStr("v=");
  const rawPart = allocCstr(",");
  fsh_rt_text_add(sb, sPart);
  fsh_rt_text_i64(sb, -5);
  fsh_rt_text_raw(sb, unsafe { rawPart as Ptr<u8> });
  fsh_rt_text_u64(sb, 10);
  fsh_rt_text_raw(sb, unsafe { rawPart as Ptr<u8> });
  fsh_rt_text_i128(sb, -12345 as i128);
  fsh_rt_text_raw(sb, unsafe { rawPart as Ptr<u8> });
  fsh_rt_text_u128(sb, 67890 as u128);
  fsh_rt_text_raw(sb, unsafe { rawPart as Ptr<u8> });
  fsh_rt_text_f64(sb, 1.5);
  fsh_rt_text_raw(sb, unsafe { rawPart as Ptr<u8> });
  fsh_rt_text_f32(sb, 2.5 as f32);
  const built = fsh_rt_text_done(sb);
  assert(
    readRuntimeStr(built) === "v=-5,10,-12345,67890,1.5,2.5",
    `C-ABI text builder: got ${readRuntimeStr(built)}`,
  );
  unsafe {
    fsh_rt_str_release(sPart);
    fsh_rt_free(rawPart);
    fsh_rt_str_release(built);
  }

  // 5. fsh_rt_inspect_with & fsh_rt_format on raw fsh_farg arrays.
  const fargs = unsafe { fsh_rt_alloc(48 * 3) };
  for (let i: i64 = 0; i < 48 * 3; i++) {
    unsafe {
      fargs.offset(i).write(0);
    }
  }
  const fmtStr = makeRuntimeStr("n=%d d=%d");
  unsafe {
    // arg 0: string "n=%d d=%d"
    (fargs.offset(0) as MutPtr<i32>).write(FSH_FARG_STRING);
    (fargs.offset(24) as MutPtr<MutPtr<u8>>).write(fmtStr);
    // arg 1: int 42
    (fargs.offset(48 + 0) as MutPtr<i32>).write(FSH_FARG_INT);
    (fargs.offset(48 + 8) as MutPtr<i64>).write(42);
    // arg 2: float -0.0
    (fargs.offset(96 + 0) as MutPtr<i32>).write(FSH_FARG_FLOAT);
    (fargs.offset(96 + 16) as MutPtr<f64>).write(-0.0);
  }
  const formatted = fsh_rt_format(fargs, 3, ptrOf(nul));
  assert(
    readRuntimeStr(formatted) === "n=42 d=-0",
    `C-ABI fsh_rt_format: got ${readRuntimeStr(formatted)}`,
  );

  // fsh_rt_inspect_with on a string arg.
  const oneArg = unsafe { fsh_rt_alloc(48) };
  for (let i: i64 = 0; i < 48; i++) {
    unsafe {
      oneArg.offset(i).write(0);
    }
  }
  const hiStr = makeRuntimeStr("hello");
  unsafe {
    (oneArg.offset(0) as MutPtr<i32>).write(FSH_FARG_STRING);
    (oneArg.offset(24) as MutPtr<MutPtr<u8>>).write(hiStr);
  }
  const inspOut = fsh_rt_inspect_with(oneArg, 0, 3.0, 0, 80.0);
  assert(
    readRuntimeStr(inspOut) === "'hello'",
    `C-ABI fsh_rt_inspect_with: got ${readRuntimeStr(inspOut)}`,
  );
  unsafe {
    fsh_rt_free(fargs);
    fsh_rt_free(oneArg);
    fsh_rt_str_release(fmtStr);
    fsh_rt_str_release(formatted);
    fsh_rt_str_release(hiStr);
    fsh_rt_str_release(inspOut);
  }

  // Ensure unused symbol reference check doesn't complain.
  assert(FSH_INSP_OBJECT === 2, "FSH_INSP_OBJECT constant");
  const tPtr = allocCstr("ok");
  const tNode = unsafe { fsh_rt_insp_text(tPtr as Ptr<u8>) };
  const tOut = fsh_rt_insp_done(tNode);
  assert(readRuntimeStr(tOut) === "ok", "insp_text roundtrip");
  unsafe {
    fsh_rt_free(tPtr);
    fsh_rt_str_release(tOut);
  }
});
