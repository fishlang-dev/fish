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
