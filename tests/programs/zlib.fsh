// case: zlib_max_output_length
// expect: RangeError ERR_BUFFER_TOO_LARGE Cannot create a Buffer larger than 100 bytes
// expect: 5000
import { gunzipSync, gzipSync, ZlibError } from "node:zlib";
function main() throws ZlibError {
  const packed = gzipSync("x".repeat(5000));
  try {
    gunzipSync(packed.clone(), { maxOutputLength: 100 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  const out = gunzipSync(packed, { maxOutputLength: 5000 });
  console.log(out.length);
}
// case: zlib_max_output_length_range
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.maxOutputLength" is out of range. It must be >= 1 and <= 9007199254740991. Received -1
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.maxOutputLength" is out of range. It must be >= 1 and <= 9007199254740991. Received 0
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.maxOutputLength" is out of range. It must be >= 1 and <= 9007199254740991. Received 9_007_199_254_740_992
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.maxOutputLength" is out of range. It must be >= 1 and <= 9007199254740991. Received -5
// expect: RangeError ERR_BUFFER_TOO_LARGE Cannot create a Buffer larger than 1000 bytes
// expect: 67108864 8
import { gunzip, gunzipSync, gzipSync, ZlibError } from "node:zlib";
async function main() throws ZlibError {
  const packed = gzipSync(new Array(64 * 1024 * 1024).fill(0 as u8));
  for (const cap of [-1, 0, 9007199254740992]) {
    try {
      gunzipSync(packed.clone(), { maxOutputLength: cap });
    } catch (e) {
      console.log(e.name, e.code, e.message);
    }
  }
  try {
    await gunzip(packed.clone(), { maxOutputLength: -5 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    gunzipSync(packed.clone(), { maxOutputLength: 1000 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  const whole = gunzipSync(packed.clone(), { maxOutputLength: 9007199254740991 });
  console.log(whole.length, gunzipSync(gzipSync("abcdefgh"), { maxOutputLength: 8 }).length);
}
// case: zlib_tuning
// expect: 0 true
// expect: 1 true
// expect: 2 true
// expect: 3 true
// expect: 4 true
// expect: huffman only is larger: true
// expect: gzip window 9: true
// expect: raw window 8: true
// expect: header window: ok
// expect: fish swim in schools, fish swim
// expect: Missing dictionary Z_NEED_DICT
// expect: Bad dictionary Z_NEED_DICT
// expect: fish swim
import { constants, deflateRawSync, deflateSync, gunzipSync, gzipSync, inflateRawSync, inflateSync, ZlibError } from "node:zlib";
function main() throws ZlibError {
  const text = "fish swim in schools ".repeat(200);
  for (const strategy of [constants.Z_DEFAULT_STRATEGY, constants.Z_FILTERED, constants.Z_HUFFMAN_ONLY, constants.Z_RLE, constants.Z_FIXED]) {
    const packed = deflateSync(text, { strategy, memLevel: 9, windowBits: 10 });
    console.log(strategy, new TextDecoder().decode(inflateSync(packed)) === text);
  }
  const huffman = deflateSync(text, { strategy: constants.Z_HUFFMAN_ONLY }).length;
  console.log("huffman only is larger:", huffman > deflateSync(text).length);
  const gz = gzipSync(text, { windowBits: 9, memLevel: 1 });
  console.log("gzip window 9:", new TextDecoder().decode(gunzipSync(gz)) === text);
  const raw = deflateRawSync(text, { windowBits: 8 });
  console.log("raw window 8:", new TextDecoder().decode(inflateRawSync(raw)) === text);
  console.log("header window:", new TextDecoder().decode(inflateSync(deflateSync("ok"), { windowBits: 0 })));
  const dictionary = new TextEncoder().encode("fish swim in schools");
  const packed = deflateSync("fish swim in schools, fish swim", { dictionary: dictionary.clone() });
  console.log(new TextDecoder().decode(inflateSync(packed.clone(), { dictionary: dictionary.clone() })));
  try {
    inflateSync(packed.clone());
  } catch (e) {
    console.log(e.message, e.code);
  }
  try {
    inflateSync(packed.clone(), { dictionary: new TextEncoder().encode("other") });
  } catch (e) {
    console.log(e.message, e.code);
  }
  const rawDictionary = deflateRawSync("fish swim", { dictionary: dictionary.clone() });
  console.log(new TextDecoder().decode(inflateRawSync(rawDictionary, { dictionary })));
}
// case: zlib_tuning_range
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.windowBits" is out of range. It must be >= 8 and <= 15. Received 16
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.windowBits" is out of range. It must be >= 9 and <= 15. Received 8
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.windowBits" is out of range. It must be >= 8 and <= 15. Received 0
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.memLevel" is out of range. It must be >= 1 and <= 9. Received 0
// expect: RangeError ERR_OUT_OF_RANGE The value of "options.strategy" is out of range. It must be >= 0 and <= 4. Received 5
import { deflateRawSync, deflateSync, gzipSync, inflateRawSync, ZlibError } from "node:zlib";
function main() throws ZlibError {
  const raw = deflateRawSync("x");
  try {
    deflateSync("x", { windowBits: 16 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    gzipSync("x", { windowBits: 8 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    inflateRawSync(raw, { windowBits: 0 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    deflateSync("x", { memLevel: 0 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    deflateSync("x", { strategy: 5 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
}
// case: zlib_brotli
// expect: true true
// expect: quality 1: true
// expect: empty: true 0
// expect: promises: true
// expect: unexpected end of file Z_BUF_ERROR
// expect: RangeError ERR_BROTLI_INVALID_PARAM 9 is not a valid Brotli parameter
// expect: RangeError ERR_BUFFER_TOO_LARGE Cannot create a Buffer larger than 100 bytes
// expect: Initialization failed ERR_ZLIB_INITIALIZATION_FAILED
import { brotliCompress, brotliCompressSync, brotliDecompress, brotliDecompressSync, constants, ZlibError } from "node:zlib";
async function main() throws ZlibError {
  const text = "fish swim in schools ".repeat(200);
  const packed = brotliCompressSync(text);
  const back = new TextDecoder().decode(brotliDecompressSync(packed.clone()));
  console.log(packed.length < 100, back === text);
  const fast = brotliCompressSync(text, { params: { [constants.BROTLI_PARAM_QUALITY]: 1, [constants.BROTLI_PARAM_MODE]: constants.BROTLI_MODE_TEXT } });
  console.log("quality 1:", new TextDecoder().decode(brotliDecompressSync(fast)) === text);
  const empty = brotliCompressSync("");
  console.log("empty:", empty.length > 0, brotliDecompressSync(empty).length);
  const later = await brotliCompress(text);
  const again = await brotliDecompress(later);
  console.log("promises:", new TextDecoder().decode(again) === text);
  try {
    brotliDecompressSync(packed.slice(0, 10));
  } catch (e) {
    console.log(e.message, e.code);
  }
  try {
    brotliCompressSync(text, { params: { "9": 1 } });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    brotliDecompressSync(packed.clone(), { maxOutputLength: 100 });
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    brotliDecompressSync(packed, { params: { [constants.BROTLI_PARAM_NDIRECT]: 1 } });
  } catch (e) {
    console.log(e.message, e.code);
  }
}
// case: zlib_crc32
// expect: 3421780262 3421780262 5 2587417091 0
import { crc32 } from "node:zlib";
function main() {
  const bytes: u8[] = new TextEncoder().encode("a".repeat(1000));
  const none: u8[] = [];
  console.log(crc32("123456789"), crc32("456789", crc32("123")), crc32("", 5), crc32(bytes), crc32(none));
}
// case: zlib_crc32_range
// panic: RangeError: crc32's value must be >= 0 && <= 4294967295, not -1
import { crc32 } from "node:zlib";
function main() {
  console.log(crc32("a", -1));
}
