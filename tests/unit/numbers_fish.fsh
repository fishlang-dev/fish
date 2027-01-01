// Standalone unit tests for the pure Fish number parsing and printing runtime unit.
import {
  bitsToF64,
  f16Round,
  f16ToF64,
  f64ToBits,
  f64ToF16,
  formatExponentialFish,
  formatF32Fish,
  formatF32SignedFish,
  formatFixedFish,
  formatFloatFish,
  formatFloatSignedFish,
  formatI128Fish,
  formatIntRadixFish,
  formatIntToFixedFish,
  formatPrecisionFish,
  formatRadixFish,
  formatU128Fish,
  isNaNF64,
  parseFloatFish,
  parseIntFish,
  parseIntI64Bytes,
  parseNumberFish,
  signbitF64,
  strFitsTemplateFish,
} from "../../src/runtime/fish/numbers_core.fsh";
import {
  fsh_rt_f16_to_f64 as rtF16ToF64,
  fsh_rt_f16round,
  fsh_rt_f64_to_f16 as rtF64ToF16,
  fsh_rt_float_radix,
  fsh_rt_format_f32,
  fsh_rt_format_f64,
  fsh_rt_format_i128,
  fsh_rt_format_u128,
  fsh_rt_int_radix,
  fsh_rt_int_to_fixed,
  fsh_rt_parse_float,
  fsh_rt_parse_int,
  fsh_rt_parse_number,
  fsh_rt_str_fits,
  fsh_rt_str_from_f32,
  fsh_rt_str_from_f64,
  fsh_rt_str_from_i128,
  fsh_rt_str_from_u128,
  fsh_rt_to_exponential,
  fsh_rt_to_fixed,
  fsh_rt_to_precision,
} from "../../src/runtime/fish/numbers.fsh";

declare function fsh_rt_str_from_cstring(c: Ptr<u8>): MutPtr<u8>;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;
declare function fopen(path: Ptr<u8>, mode: Ptr<u8>): MutPtr<u8>;
declare function fread(
  ptr: MutPtr<u8>,
  size: usize,
  nmemb: usize,
  stream: MutPtr<u8>,
): usize;
declare function fclose(stream: MutPtr<u8>): i32;

function readTextFile(path: string): string {
  let p = strToBytes(path);
  p.push(0);
  let m = strToBytes("rb");
  m.push(0);
  const f = unsafe { fopen(ptrOf(p[0]), ptrOf(m[0])) };
  assert(!unsafe { f.isNull() }, `failed opening ${path}`);
  let chunk: u8[] = [];
  for (let i: i64 = 0; i < 4096; i++) chunk.push(0);
  let out = "";
  while (true) {
    const got = unsafe { fread(mutPtrOf(chunk[0]), 1, 4096, f) };
    if (got === 0) break;
    for (let i: usize = 0; i < got; i++) {
      out += String.fromCharCode(chunk[i]! as u16);
    }
  }
  unsafe {
    fclose(f);
  }
  return out;
}

const POS_INF: f64 = bitsToF64((0x7ff0 as u64) << 48);
const NEG_INF: f64 = bitsToF64((0xfff0 as u64) << 48);
const QUIET_NAN: f64 = bitsToF64((0x7ff8 as u64) << 48);

function sameF64Bits(actual: f64, expected: f64, label: string): void {
  if (isNaNF64(expected)) {
    assert(isNaNF64(actual), `${label}: expected NaN, got ${actual}`);
    return;
  }
  const ab = f64ToBits(actual);
  const eb = f64ToBits(expected);
  assert(
    ab === eb,
    `${label}: bit mismatch actual=${actual} (0x${ab.toString(16)}) expected=${expected} (0x${eb.toString(16)})`,
  );
}

function makeRuntimeStr(text: string): MutPtr<u8> {
  let buf = strToBytes(text);
  buf.push(0);
  return unsafe { fsh_rt_str_from_cstring(ptrOf(buf[0])) };
}

function readRuntimeStr(s: Ptr<u8>): string {
  const word = unsafe { (ptrOf(s) as Ptr<u64>).read() };
  if ((word & 1) !== 0) {
    const len = ((word >> 1) & 7) as usize;
    let out = "";
    for (let i: usize = 0; i < len; i++) {
      out += String.fromCharCode(
        ((word >> (8 * ((i as u64) + 1))) & 0xff) as u16,
      );
    }
    return out;
  }
  const len = unsafe { (s as Ptr<i64>).offset(1).read() };
  const bytesPtr = unsafe { (s as Ptr<Ptr<u8>>).offset(2).read() };
  let out = "";
  for (let i: i64 = 0; i < len; i++) {
    out += String.fromCharCode(unsafe { bytesPtr.offset(i).read() } as u16);
  }
  return out;
}

function readCStringBuf(buf: Ref<u8[]>): string {
  let out = "";
  let i: usize = 0;
  while (i < buf.length && buf[i]! !== 0) {
    out += String.fromCharCode(buf[i]! as u16);
    i += 1;
  }
  return out;
}

function strToBytes(s: string): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < s.length; i++) {
    out.push(s.charCodeAt(i) as u8);
  }
  return out;
}

test("parseIntFish handles radices, signs, prefixes, whitespace, and invalid inputs", () => {
  sameF64Bits(parseIntFish("42"), 42.0, "parseInt 42");
  sameF64Bits(
    parseIntFish("  \t\n\r\u00a0\u2000\ufeff-42px"),
    -42.0,
    "parseInt ws -42px",
  );
  sameF64Bits(parseIntFish("+123"), 123.0, "parseInt +123");
  sameF64Bits(parseIntFish("-0"), -0.0, "parseInt -0");
  sameF64Bits(parseIntFish("-0.5"), -0.0, "parseInt -0.5");
  sameF64Bits(parseIntFish("0x1f"), 31.0, "parseInt 0x1f");
  sameF64Bits(parseIntFish("0XFF", 0), 255.0, "parseInt 0XFF radix 0");
  sameF64Bits(parseIntFish("-0x10", 16), -16.0, "parseInt -0x10 radix 16");
  sameF64Bits(parseIntFish("0x10", 10), 0.0, "parseInt 0x10 radix 10");
  sameF64Bits(parseIntFish("101101", 2), 45.0, "parseInt binary");
  sameF64Bits(parseIntFish("755", 8), 493.0, "parseInt octal");
  sameF64Bits(parseIntFish("zz", 36), 1295.0, "parseInt base36");
  sameF64Bits(parseIntFish("1.1805916207174113e+21"), 1.0, "parseInt sci");
  assert(isNaNF64(parseIntFish("")), "empty -> NaN");
  assert(isNaNF64(parseIntFish("   ")), "whitespace -> NaN");
  assert(isNaNF64(parseIntFish("0x")), "bare 0x -> NaN");
  assert(isNaNF64(parseIntFish("10", 1)), "radix 1 -> NaN");
  assert(isNaNF64(parseIntFish("10", 37)), "radix 37 -> NaN");
  assert(isNaNF64(parseIntFish("abc", 10)), "non-digit -> NaN");

  // Checked i64 boundaries matching fsh_rt_parse_int.
  const maxOk = parseIntI64Bytes(strToBytes("9223372036854775807"), 10);
  assert(maxOk.ok && maxOk.value === 9223372036854775807, "i64 max");
  const maxOv = parseIntI64Bytes(strToBytes("9223372036854775808"), 10);
  assert(!maxOv.ok, "i64 max + 1 overflows");
  const minOk = parseIntI64Bytes(strToBytes("-9223372036854775808"), 10);
  assert(minOk.ok && minOk.value === -9223372036854775807 - 1, "i64 min");
  const minOv = parseIntI64Bytes(strToBytes("-9223372036854775809"), 10);
  assert(!minOv.ok, "i64 min - 1 overflows");
});

test("parseFloatFish matches IEEE 754 rounding and built-in parseFloat bit-for-bit", () => {
  const cases: string[] = [
    "0",
    "-0",
    "+0",
    "-0.0",
    "42",
    "42.0",
    "3.141592653589793",
    "0.1",
    "0.2",
    "0.3",
    "0.30000000000000004",
    ".5",
    "5.",
    "  \u00a0\u3000-1.5e-2abc",
    "1e0",
    "1e+21",
    "1e-7",
    "1e-6",
    "1e20",
    "1e21",
    "1e308",
    "1e9999999999",
    "-1e9999999999",
    "1e-9999999999",
    "-1e-9999999999",
    "1.7976931348623157e+308",
    "1.7976931348623159e+308",
    "5e-324",
    "-5e-324",
    "2.5e-324",
    "2.4e-324",
    "2.2250738585072014e-308",
    "2.225073858507201e-308",
    "2.2250738585072011e-308",
    "9007199254740991",
    "9007199254740992",
    "9007199254740993",
    "1180591620717411303424.0",
    "1234567891234567891234.0",
    "0.1000000000000000055511151231257827021181583404541015625",
    "Infinity",
    "+Infinity",
    "-Infinity",
    "Infinity123",
    "1e",
    "1e+",
    "1e-",
    "",
    "   ",
    ".",
    ".e1",
    "abc",
  ];
  for (const s of cases) {
    const got = parseFloatFish(s);
    const builtin = parseFloat(s);
    if (builtin === null) {
      assert(
        isNaNF64(got),
        `parseFloat(${JSON.stringify(s)}): expected NaN, got ${got}`,
      );
    } else {
      sameF64Bits(got, builtin!, `parseFloat(${JSON.stringify(s)})`);
    }
  }
});

test("parseNumberFish matches built-in Number(s) bit-for-bit", () => {
  const cases: string[] = [
    "",
    "   ",
    "\t\n\r\u00a0\u2028\ufeff",
    "0",
    "-0",
    " -0.000",
    "42",
    "  42.5  ",
    "0x10",
    "0XFF",
    "0b101010",
    "0B1111",
    "0o755",
    "0O10",
    "0x100000000000000000001",
    "0x" + "f".repeat(300),
    "Infinity",
    "-Infinity",
    "+Infinity",
    "1e21",
    "1e9999999999",
    "-1e9999999999",
    "1e-9999999999",
    "-1e-9999999999",
    "5e-324",
    "42px",
    "0x1g",
    "0b12",
    "0o8",
    "+0x10",
    "-0b10",
    "Infinityx",
    ".",
  ];
  for (const s of cases) {
    const got = parseNumberFish(s);
    const builtin = Number(s);
    if (builtin === null) {
      assert(
        isNaNF64(got),
        `Number(${JSON.stringify(s)}): expected NaN, got ${got}`,
      );
    } else {
      sameF64Bits(got, builtin!, `Number(${JSON.stringify(s)})`);
    }
  }
});

test("formatFloatFish produces exact shortest round-trip strings matching String(x)", () => {
  const values: f64[] = [
    0.0,
    -0.0,
    1.0,
    -1.0,
    0.1,
    0.2,
    0.1 + 0.2,
    0.3,
    1.0 / 3.0,
    Math.PI,
    Math.E,
    42.0,
    -0.5,
    1e-6,
    1e-7,
    9.999999999999999e-7,
    1e20,
    1e21,
    999999999999999900000.0,
    1180591620717411303424.0,
    1234567891234567891234.0,
    9007199254740991.0,
    -9007199254740991.0,
    1.7976931348623157e308,
    -1.7976931348623157e308,
    bitsToF64(1 as u64), // Number.MIN_VALUE = 5e-324
    -bitsToF64(1 as u64),
    bitsToF64(2 as u64),
    bitsToF64(0x000fffffffffffff as u64), // largest subnormal
    bitsToF64(0x0010000000000000 as u64), // smallest normal
    bitsToF64(0x3ff0000000000001 as u64), // 1 + eps
    bitsToF64(0x3fefffffffffffff as u64), // 1 - eps/2
    POS_INF,
    NEG_INF,
    QUIET_NAN,
  ];
  for (const x of values) {
    const got = formatFloatFish(x);
    const expected = String(x);
    assert(
      got === expected,
      `formatFloatFish(${x}): got '${got}', expected '${expected}'`,
    );
    if (!isNaNF64(x)) {
      const roundtrip = parseFloatFish(got);
      if (x === 0.0) {
        assert(roundtrip === 0.0, `roundtrip zero for ${x}`);
      } else {
        sameF64Bits(roundtrip, x, `roundtrip(${got})`);
      }
    }
  }
  assert(formatFloatSignedFish(-0.0) === "-0", "signed -0 -> -0");
  assert(formatFloatSignedFish(0.0) === "0", "signed +0 -> 0");
  assert(formatF32SignedFish(-0.0 as f32) === "-0", "f32 signed -0 -> -0");
  assert(formatF32Fish(0.1 as f32) === "0.1", "f32 0.1 shortest");
  assert(formatF32Fish(1.5 as f32) === "1.5", "f32 1.5");
  assert(formatF32Fish(QUIET_NAN as f32) === "NaN", "f32 NaN");
  assert(formatF32Fish(POS_INF as f32) === "Infinity", "f32 Inf");
});

test("formatFixedFish, formatExponentialFish, formatPrecisionFish, and formatRadixFish match built-ins", () => {
  const nums: f64[] = [
    0.0,
    -0.0,
    1.2345,
    -1.2345,
    9.99,
    0.000001,
    0.0000001,
    1e20,
    1e21,
    123456.789,
    QUIET_NAN,
    POS_INF,
    NEG_INF,
  ];
  for (const x of nums) {
    for (const d of [0, 1, 2, 6, 15] as i64[]) {
      const got = formatFixedFish(x, d);
      const exp = x.toFixed(d);
      assert(
        got === exp,
        `toFixed(${x}, ${d}): got '${got}', expected '${exp}'`,
      );
    }
    for (const d of [0, 1, 2, 6] as i64[]) {
      const got = formatExponentialFish(x, d);
      const exp = x.toExponential(d);
      assert(
        got === exp,
        `toExponential(${x}, ${d}): got '${got}', expected '${exp}'`,
      );
    }
    assert(
      formatExponentialFish(x, -1) === x.toExponential(),
      `toExponential(${x}) default`,
    );
    for (const p of [1, 2, 5, 10] as i64[]) {
      const got = formatPrecisionFish(x, p);
      const exp = x.toPrecision(p);
      assert(
        got === exp,
        `toPrecision(${x}, ${p}): got '${got}', expected '${exp}'`,
      );
    }
  }

  // Radix formatting.
  for (const r of [2, 8, 10, 16, 36] as i64[]) {
    for (const x of [
      0.0,
      255.0,
      -255.0,
      0.5,
      0.1,
      12345.625,
      1e25,
      QUIET_NAN,
      POS_INF,
      NEG_INF,
    ]) {
      const got = formatRadixFish(x, false, r);
      const exp = x.toString(r);
      assert(
        got === exp,
        `toString(${x}, ${r}): got '${got}', expected '${exp}'`,
      );
    }
  }

  // 128-bit integer formatting.
  assert(formatI128Fish(0 as i128) === "0", "i128 0");
  assert(formatI128Fish(-42 as i128) === "-42", "i128 -42");
  const u128Max: u128 =
    (((1 as u128) << 127) - (1 as u128)) | ((1 as u128) << 127);
  assert(
    formatU128Fish(u128Max) === "340282366920938463463374607431768211455",
    "u128 max",
  );
  assert(
    formatIntToFixedFish(-42 as i128, true, 3) === "-42.000",
    "int toFixed",
  );
  assert(formatIntRadixFish(255 as i128, true, 16) === "ff", "int radix 16");
  assert(
    formatIntRadixFish(-255 as i128, true, 2) === "-11111111",
    "int radix 2",
  );

  // Defensive bounds guards.
  assert(formatRadixFish(42.0, false, 1) === "", "radix 1 guard");
  assert(formatRadixFish(42.0, false, 37) === "", "radix 37 guard");
  assert(formatIntRadixFish(42 as i128, true, 0) === "", "int radix 0 guard");
  assert(formatFixedFish(1.5, -1) === "1.5", "toFixed negative guard");
  assert(formatFixedFish(1.5, 101) === "1.5", "toFixed >100 guard");
  assert(formatExponentialFish(1.5, -2) === "1.5", "toExponential <-1 guard");
  assert(formatExponentialFish(1.5, 101) === "1.5", "toExponential >100 guard");
  assert(formatPrecisionFish(1.5, -1) === "1.5", "toPrecision <0 guard");
  assert(formatPrecisionFish(1.5, 101) === "1.5", "toPrecision >100 guard");

  // Float16 conversions.
  assert(f64ToF16(1.0) === 0x3c00, "f16 1.0");
  assert(f16ToF64(0x3c00 as u16) === 1.0, "f16 -> f64 1.0");
  assert(f16Round(1.337) === 1.3369140625, "f16Round 1.337");
  assert(f64ToF16(POS_INF) === 0x7c00, "f16 +Inf");
  assert(f64ToF16(NEG_INF) === 0xfc00, "f16 -Inf");
  assert(f64ToF16(QUIET_NAN) === 0x7e00, "f16 NaN");
  assert(f64ToF16(-0.0) === 0x8000, "f16 -0");
  assert(signbitF64(f16ToF64(0x8000 as u16)), "f16 -0 keeps sign");
});

test("matches Node format.json and inspect.json number fixtures byte-for-byte", () => {
  type NodeFixture = {
    cases: { call: string; expected: string }[];
  };
  const fmtRaw = readTextFile("../../tests/fixtures/node/format.json");
  const inspRaw = readTextFile("../../tests/fixtures/node/inspect.json");
  let fmtDoc: NodeFixture = { cases: [] };
  let inspDoc: NodeFixture = { cases: [] };
  try {
    fmtDoc = JSON.parse<NodeFixture>(fmtRaw);
    inspDoc = JSON.parse<NodeFixture>(inspRaw);
  } catch (e) {
    assert(false, `failed parsing node fixtures: ${e.message}`);
  }
  let checkedFormat: i64 = 0;
  for (const c of fmtDoc.cases) {
    if (c.call === "format('%d', 1180591620717411303424.0)") {
      assert(
        formatFloatSignedFish(1180591620717411303424.0) === c.expected,
        c.call,
      );
      checkedFormat += 1;
    } else if (c.call === "format('%d', ' -0.000')") {
      assert(
        formatFloatSignedFish(parseNumberFish(" -0.000")) === c.expected,
        c.call,
      );
      checkedFormat += 1;
    } else if (c.call === "format('%d', '')") {
      assert(formatFloatSignedFish(parseNumberFish("")) === c.expected, c.call);
      checkedFormat += 1;
    } else if (c.call === "format('%i', -0.5)") {
      assert(
        formatFloatSignedFish(parseIntFish("-0.5")) === c.expected,
        c.call,
      );
      checkedFormat += 1;
    } else if (c.call === "format('%i', '')") {
      assert(formatFloatSignedFish(parseIntFish("")) === c.expected, c.call);
      checkedFormat += 1;
    } else if (c.call === "format('%i', 1180591620717411303424.0)") {
      assert(
        formatFloatSignedFish(
          parseIntFish(formatFloatFish(1180591620717411303424.0)),
        ) === c.expected,
        c.call,
      );
      checkedFormat += 1;
    } else if (c.call === "format('%f', '-0.0')") {
      assert(
        formatFloatSignedFish(parseFloatFish("-0.0")) === c.expected,
        c.call,
      );
      checkedFormat += 1;
    } else if (c.call === "format('%f', '')") {
      assert(formatFloatSignedFish(parseFloatFish("")) === c.expected, c.call);
      checkedFormat += 1;
    }
  }
  assert(
    checkedFormat === 8,
    `expected 8 format.json number checks, got ${checkedFormat}`,
  );

  let checkedInspect: i64 = 0;
  for (const c of inspDoc.cases) {
    if (c.call === "inspect(-0.0)") {
      assert(formatFloatSignedFish(-0.0) === c.expected, c.call);
      checkedInspect += 1;
    } else if (c.call === "inspect(-5e-324)") {
      assert(formatFloatSignedFish(-5e-324) === c.expected, c.call);
      checkedInspect += 1;
    } else if (c.call === "inspect(1234567891234567891234.0)") {
      assert(
        formatFloatSignedFish(1234567891234567891234.0) === c.expected,
        c.call,
      );
      checkedInspect += 1;
    }
  }
  assert(
    checkedInspect === 3,
    `expected 3 inspect.json number checks, got ${checkedInspect}`,
  );
});

test("C-ABI entry points in numbers.fsh work on real runtime strings and buffers", () => {
  // Small string (<= 7 bytes) and heap string (> 7 bytes) for parse_int / parse_float / parse_number.
  const sSmall = makeRuntimeStr("0x2a");
  const sHeap = makeRuntimeStr("   -123456789012345   ");
  let outI64: i64 = 0;
  assert(
    unsafe { fsh_rt_parse_int(sSmall as Ptr<u8>, 0, mutPtrOf(outI64)) } === 1 &&
      outI64 === 42,
    "fsh_rt_parse_int small string",
  );
  assert(
    unsafe { fsh_rt_parse_int(sHeap as Ptr<u8>, 10, mutPtrOf(outI64)) } === 1 &&
      outI64 === -123456789012345,
    "fsh_rt_parse_int heap string",
  );
  unsafe {
    fsh_rt_str_release(sSmall);
    fsh_rt_str_release(sHeap);
  }

  const sFloat = makeRuntimeStr("  3.141592653589793xyz");
  let outF64: f64 = 0.0;
  assert(
    unsafe { fsh_rt_parse_float(sFloat as Ptr<u8>, mutPtrOf(outF64)) } === 1,
    "fsh_rt_parse_float ok",
  );
  sameF64Bits(outF64, 3.141592653589793, "fsh_rt_parse_float value");
  assert(
    unsafe { fsh_rt_parse_number(sFloat as Ptr<u8>, mutPtrOf(outF64)) } === 0,
    "fsh_rt_parse_number rejects trailing garbage",
  );
  unsafe {
    fsh_rt_str_release(sFloat);
  }

  const sNum = makeRuntimeStr(" 0b101010 ");
  assert(
    unsafe { fsh_rt_parse_number(sNum as Ptr<u8>, mutPtrOf(outF64)) } === 1 &&
      outF64 === 42.0,
    "fsh_rt_parse_number binary",
  );
  unsafe {
    fsh_rt_str_release(sNum);
  }

  // Format into caller buffer.
  let buf: u8[] = [];
  for (let i: i64 = 0; i < 64; i++) buf.push(0);
  fsh_rt_format_f64(-0.0, unsafe { mutPtrOf(buf[0]) });
  assert(readCStringBuf(buf) === "-0", "fsh_rt_format_f64 -0");
  fsh_rt_format_f32(1.5 as f32, unsafe { mutPtrOf(buf[0]) });
  assert(readCStringBuf(buf) === "1.5", "fsh_rt_format_f32 1.5");
  fsh_rt_format_i128(-999 as i128, unsafe { mutPtrOf(buf[0]) });
  assert(readCStringBuf(buf) === "-999", "fsh_rt_format_i128");
  fsh_rt_format_u128(12345 as u128, unsafe { mutPtrOf(buf[0]) });
  assert(readCStringBuf(buf) === "12345", "fsh_rt_format_u128");

  // Format returning fsh_str *.
  const r1 = fsh_rt_str_from_f64(0.1 + 0.2);
  assert(
    readRuntimeStr(unsafe { r1 as Ptr<u8> }) === "0.30000000000000004",
    "fsh_rt_str_from_f64",
  );
  const r2 = fsh_rt_str_from_f32(2.5 as f32);
  assert(
    readRuntimeStr(unsafe { r2 as Ptr<u8> }) === "2.5",
    "fsh_rt_str_from_f32",
  );
  const r3 = fsh_rt_to_fixed(1.2345, 2);
  assert(
    readRuntimeStr(unsafe { r3 as Ptr<u8> }) === "1.23",
    "fsh_rt_to_fixed",
  );
  const r4 = fsh_rt_int_to_fixed(-7 as i128, 1, 2);
  assert(
    readRuntimeStr(unsafe { r4 as Ptr<u8> }) === "-7.00",
    "fsh_rt_int_to_fixed",
  );
  const r5 = fsh_rt_to_exponential(123.4, 2);
  assert(
    readRuntimeStr(unsafe { r5 as Ptr<u8> }) === "1.23e+2",
    "fsh_rt_to_exponential",
  );
  const r6 = fsh_rt_to_precision(123.4, 2);
  assert(
    readRuntimeStr(unsafe { r6 as Ptr<u8> }) === "1.2e+2",
    "fsh_rt_to_precision",
  );
  const r7 = fsh_rt_int_radix(255 as i128, 1, 16);
  assert(readRuntimeStr(unsafe { r7 as Ptr<u8> }) === "ff", "fsh_rt_int_radix");
  const r8 = fsh_rt_float_radix(15.5, 0, 16);
  assert(
    readRuntimeStr(unsafe { r8 as Ptr<u8> }) === "f.8",
    "fsh_rt_float_radix",
  );
  const r9 = fsh_rt_str_from_i128(-123 as i128);
  assert(
    readRuntimeStr(unsafe { r9 as Ptr<u8> }) === "-123",
    "fsh_rt_str_from_i128",
  );
  const r10 = fsh_rt_str_from_u128(456 as u128);
  assert(
    readRuntimeStr(unsafe { r10 as Ptr<u8> }) === "456",
    "fsh_rt_str_from_u128",
  );
  unsafe {
    fsh_rt_str_release(r1);
    fsh_rt_str_release(r2);
    fsh_rt_str_release(r3);
    fsh_rt_str_release(r4);
    fsh_rt_str_release(r5);
    fsh_rt_str_release(r6);
    fsh_rt_str_release(r7);
    fsh_rt_str_release(r8);
    fsh_rt_str_release(r9);
    fsh_rt_str_release(r10);
  }

  // fsh_rt_f64_to_f16, fsh_rt_f16_to_f64, fsh_rt_f16round & fsh_rt_str_fits.
  assert(rtF64ToF16(1.0) === 0x3c00, "fsh_rt_f64_to_f16");
  assert(rtF16ToF64(0x3c00 as u16) === 1.0, "fsh_rt_f16_to_f64");
  assert(fsh_rt_f16round(1.337) === 1.3369140625, "fsh_rt_f16round");
  assert(strFitsTemplateFish("v42", "n;|1:v0:"), "strFitsTemplateFish v42");
  assert(!strFitsTemplateFish("vabc", "n;|1:v0:"), "strFitsTemplateFish vabc");
  const sFit = makeRuntimeStr("v42");
  const descBytes = strToBytes("n;|1:v0:");
  let descC: u8[] = [];
  for (let i: usize = 0; i < descBytes.length; i++) descC.push(descBytes[i]!);
  descC.push(0);
  assert(
    unsafe { fsh_rt_str_fits(sFit as Ptr<u8>, ptrOf(descC[0])) } === 1,
    "fsh_rt_str_fits C-ABI",
  );
  unsafe {
    fsh_rt_str_release(sFit);
  }
});
