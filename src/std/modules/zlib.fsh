declare function fsh_rt_zlib_run(
  inflating: i64,
  bits: i64,
  level: i64,
  memLevel: i64,
  strategy: i64,
  dictionary: Ptr<u8>,
  words: i64,
  data: Ptr<u8>,
  length: i64,
  limit: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_zlib_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_brotli_run(
  decoding: i64,
  params: Ptr<i64>,
  count: i64,
  data: Ptr<u8>,
  length: i64,
  limit: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_brotli_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_zstd_run(
  decoding: i64,
  params: Ptr<i64>,
  count: i64,
  data: Ptr<u8>,
  length: i64,
  limit: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_zstd_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_crc32(crc: i64, data: Ptr<u8>, length: i64): i64;

// Node's zlib.crc32: the CRC-32 gzip and zip use, of a string's UTF-8 bytes or the bytes given,
// continuing from value, the CRC-32 of what came before them. A value outside 32 bits panics, as
// Node throws a RangeError.
export function crc32(data: string | u8[], value: i64 = 0): i64 {
  assert(
    value >= 0 && value <= 0xffffffff,
    "RangeError: crc32's value must be >= 0 && <= 4294967295, not " +
      String(value),
  );
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  if (input.length === 0) return value;
  return unsafe { fsh_rt_crc32(value, ptrOf(input[0]), input.length as i64) };
}

// What a compression or decompression throws, carrying zlib's: the message, zlib's
// error number and its name. A level out of range is a RangeError, with no errno.
export class ZlibError extends Error {
  errno: i64 | null;
  code: string;
  constructor(message: string, errno: i64 | null, code: string) {
    super(message);
    this.errno = errno;
    this.code = code;
  }
}

// maxOutputLength caps what a call may give, refusing it past the cap.
export type ZlibOptions = {
  level?: i64;
  maxOutputLength?: i64;
  windowBits?: i64;
  memLevel?: i64;
  strategy?: i64;
  dictionary?: u8[];
};

// params sets brotli's parameters by id, as in { [constants.BROTLI_PARAM_QUALITY]: 4 }.
export type BrotliOptions = {
  params?: { [param: string]: i64 };
  maxOutputLength?: i64;
};

// params sets zstd's parameters by id, as in { [constants.ZSTD_c_compressionLevel]: 3 }.
export type ZstdOptions = {
  level?: i64;
  params?: { [param: string]: i64 };
  maxOutputLength?: i64;
};

// Top-level Z_* constants, matching Node's node:zlib exports alongside constants.Z_*.
export const Z_NO_FLUSH: i64 = 0;
export const Z_PARTIAL_FLUSH: i64 = 1;
export const Z_SYNC_FLUSH: i64 = 2;
export const Z_FULL_FLUSH: i64 = 3;
export const Z_FINISH: i64 = 4;
export const Z_BLOCK: i64 = 5;
export const Z_OK: i64 = 0;
export const Z_STREAM_END: i64 = 1;
export const Z_NEED_DICT: i64 = 2;
export const Z_ERRNO: i64 = -1;
export const Z_STREAM_ERROR: i64 = -2;
export const Z_DATA_ERROR: i64 = -3;
export const Z_MEM_ERROR: i64 = -4;
export const Z_BUF_ERROR: i64 = -5;
export const Z_VERSION_ERROR: i64 = -6;
export const Z_NO_COMPRESSION: i64 = 0;
export const Z_BEST_SPEED: i64 = 1;
export const Z_BEST_COMPRESSION: i64 = 9;
export const Z_DEFAULT_COMPRESSION: i64 = -1;
export const Z_FILTERED: i64 = 1;
export const Z_HUFFMAN_ONLY: i64 = 2;
export const Z_RLE: i64 = 3;
export const Z_FIXED: i64 = 4;
export const Z_DEFAULT_STRATEGY: i64 = 0;
export const Z_DEFAULT_WINDOWBITS: i64 = 15;
export const Z_MIN_WINDOWBITS: i64 = 8;
export const Z_MAX_WINDOWBITS: i64 = 15;
export const Z_MIN_CHUNK: i64 = 64;
export const Z_MAX_CHUNK: f64 = 1.0 / 0.0;
export const Z_DEFAULT_CHUNK: i64 = 16384;
export const Z_MIN_MEMLEVEL: i64 = 1;
export const Z_MAX_MEMLEVEL: i64 = 9;
export const Z_DEFAULT_MEMLEVEL: i64 = 8;
export const Z_MIN_LEVEL: i64 = -1;
export const Z_MAX_LEVEL: i64 = 9;
export const Z_DEFAULT_LEVEL: i64 = -1;

// Literal types, so a BROTLI_PARAM_* id can be a computed key.
export const constants = {
  Z_NO_FLUSH: 0,
  Z_PARTIAL_FLUSH: 1,
  Z_SYNC_FLUSH: 2,
  Z_FULL_FLUSH: 3,
  Z_FINISH: 4,
  Z_BLOCK: 5,
  Z_OK: 0,
  Z_STREAM_END: 1,
  Z_NEED_DICT: 2,
  Z_ERRNO: -1,
  Z_STREAM_ERROR: -2,
  Z_DATA_ERROR: -3,
  Z_MEM_ERROR: -4,
  Z_BUF_ERROR: -5,
  Z_VERSION_ERROR: -6,
  Z_NO_COMPRESSION: 0,
  Z_BEST_SPEED: 1,
  Z_BEST_COMPRESSION: 9,
  Z_DEFAULT_COMPRESSION: -1,
  Z_FILTERED: 1,
  Z_HUFFMAN_ONLY: 2,
  Z_RLE: 3,
  Z_FIXED: 4,
  Z_DEFAULT_STRATEGY: 0,
  Z_DEFAULT_WINDOWBITS: 15,
  Z_MIN_WINDOWBITS: 8,
  Z_MAX_WINDOWBITS: 15,
  Z_MIN_CHUNK: 64,
  Z_MAX_CHUNK: 1.0 / 0.0,
  Z_DEFAULT_CHUNK: 16384,
  Z_MIN_MEMLEVEL: 1,
  Z_MAX_MEMLEVEL: 9,
  Z_DEFAULT_MEMLEVEL: 8,
  Z_MIN_LEVEL: -1,
  Z_MAX_LEVEL: 9,
  Z_DEFAULT_LEVEL: -1,
  BROTLI_PARAM_MODE: 0,
  BROTLI_PARAM_QUALITY: 1,
  BROTLI_PARAM_LGWIN: 2,
  BROTLI_PARAM_LGBLOCK: 3,
  BROTLI_PARAM_DISABLE_LITERAL_CONTEXT_MODELING: 4,
  BROTLI_PARAM_SIZE_HINT: 5,
  BROTLI_PARAM_LARGE_WINDOW: 6,
  BROTLI_PARAM_NPOSTFIX: 7,
  BROTLI_PARAM_NDIRECT: 8,
  BROTLI_DECODER_PARAM_DISABLE_RING_BUFFER_REALLOCATION: 0,
  BROTLI_DECODER_PARAM_LARGE_WINDOW: 1,
  BROTLI_MODE_GENERIC: 0,
  BROTLI_MODE_TEXT: 1,
  BROTLI_MODE_FONT: 2,
  BROTLI_DEFAULT_MODE: 0,
  BROTLI_MIN_QUALITY: 0,
  BROTLI_MAX_QUALITY: 11,
  BROTLI_DEFAULT_QUALITY: 11,
  BROTLI_MIN_WINDOW_BITS: 10,
  BROTLI_MAX_WINDOW_BITS: 24,
  BROTLI_LARGE_MAX_WINDOW_BITS: 30,
  BROTLI_DEFAULT_WINDOW: 22,
  BROTLI_MIN_INPUT_BLOCK_BITS: 16,
  BROTLI_MAX_INPUT_BLOCK_BITS: 24,
  ZSTD_c_compressionLevel: 100,
  ZSTD_c_windowLog: 101,
  ZSTD_c_hashLog: 102,
  ZSTD_c_chainLog: 103,
  ZSTD_c_searchLog: 104,
  ZSTD_c_minMatch: 105,
  ZSTD_c_targetLength: 106,
  ZSTD_c_strategy: 107,
  ZSTD_c_enableLongDistanceMatching: 160,
  ZSTD_c_ldmHashLog: 161,
  ZSTD_c_ldmMinMatch: 162,
  ZSTD_c_ldmBucketSizeLog: 163,
  ZSTD_c_ldmHashRateLog: 164,
  ZSTD_c_contentSizeFlag: 200,
  ZSTD_c_checksumFlag: 201,
  ZSTD_c_dictIDFlag: 202,
  ZSTD_c_nbWorkers: 400,
  ZSTD_c_jobSize: 401,
  ZSTD_c_overlapLog: 402,
  ZSTD_d_windowLogMax: 100,
  ZSTD_e_continue: 0,
  ZSTD_e_flush: 1,
  ZSTD_e_end: 2,
  ZSTD_CLEVEL_DEFAULT: 3,
} as const;

// A call's options as zlib takes them, bits holding the format and the window together.
type Tuning = {
  bits: i64;
  level: i64;
  memLevel: i64;
  strategy: i64;
  limit: i64;
};

function codeOf(errno: i64): string {
  switch (errno) {
    case 2:
      return "Z_NEED_DICT";
    case -2:
      return "Z_STREAM_ERROR";
    case -3:
      return "Z_DATA_ERROR";
    case -4:
      return "Z_MEM_ERROR";
    case -5:
      return "Z_BUF_ERROR";
    case -6:
      return "Z_VERSION_ERROR";
  }
  return "Z_ERRNO";
}

// A number as range errors show it, grouped by underscores beyond 2 ** 32.
function shown(n: i64): string {
  const text = String(n);
  if (n <= 4294967296 && n >= -4294967296) return text;
  const start = n < 0 ? 1 : 0;
  let i = text.length as i64;
  let grouped = "";
  for (; i >= start + 4; i -= 3) grouped = "_" + text.slice(i - 3, i) + grouped;
  return text.slice(0, i) + grouped;
}

function tooLarge(limit: i64): ZlibError {
  let e = new ZlibError(
    "Cannot create a Buffer larger than " + String(limit) + " bytes",
    null,
    "ERR_BUFFER_TOO_LARGE",
  );
  e.name = "RangeError";
  return e;
}

function outOfRange(
  name: string,
  least: i64,
  most: i64,
  given: i64,
): ZlibError {
  let e = new ZlibError(
    'The value of "options.' +
      name +
      '" is out of range. It must be >= ' +
      String(least) +
      " and <= " +
      String(most) +
      ". Received " +
      shown(given),
    null,
    "ERR_OUT_OF_RANGE",
  );
  e.name = "RangeError";
  return e;
}

// The options checked in node's order; bits picks the format as windowBits does.
function tuned(
  inflating: boolean,
  bits: i64,
  options: Ref<ZlibOptions>,
): Tuning throws ZlibError {
  const level = options.level ?? -1;
  const memLevel = options.memLevel ?? 8;
  const strategy = options.strategy ?? 0;
  const limit = options.maxOutputLength ?? 9007199254740991;
  let size = options.windowBits ?? 15;
  // Inflating zlib or gzip, 0 takes the window from the stream's header. Gzip's deflate refuses 8.
  if (!(inflating && bits > 0 && size === 0)) {
    const least = !inflating && bits === 31 ? 9 : 8;
    if (size < least || size > 15)
      throw outOfRange("windowBits", least, 15, size);
  }
  if (level < -1 || level > 9) throw outOfRange("level", -1, 9, level);
  if (memLevel < 1 || memLevel > 9)
    throw outOfRange("memLevel", 1, 9, memLevel);
  if (strategy < 0 || strategy > 4)
    throw outOfRange("strategy", 0, 4, strategy);
  if (limit < 1 || limit > 9007199254740991)
    throw outOfRange("maxOutputLength", 1, 9007199254740991, limit);
  // zlib refuses a raw deflate window of 8, which node widens to 9.
  if (!inflating && bits < 0 && size === 8) size = 9;
  const format =
    bits === 31 ? size + 16 : bits === 47 ? size + 32 : bits < 0 ? -size : size;
  return { bits: format, level, memLevel, strategy, limit };
}

// Runs zlib over the whole of data.
function run(
  inflating: boolean,
  bits: i64,
  data: string | u8[],
  options: ZlibOptions,
): u8[] throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const tuning = tuned(inflating, bits, options);
  const dictionary: u8[] =
    options.dictionary !== undefined ? options.dictionary.clone() : [];
  return checked(inflating, tuning, input, dictionary);
}

function checked(
  inflating: boolean,
  tuning: Ref<Tuning>,
  input: Ref<u8[]>,
  dictionary: Ref<u8[]>,
): u8[] throws ZlibError {
  const limit = tuning.limit;
  // A pointer is taken to an element, so an empty array is passed as one byte of length 0.
  const none: u8[] = [0 as u8];
  let result: i64[] = [0, 0, 0];
  const done = unsafe {
    fsh_rt_zlib_run(
      inflating ? 1 : 0,
      tuning.bits,
      tuning.level,
      tuning.memLevel,
      tuning.strategy,
      dictionary.length === 0 ? ptrOf(none[0]) : ptrOf(dictionary[0]),
      dictionary.length as i64,
      input.length === 0 ? ptrOf(none[0]) : ptrOf(input[0]),
      input.length as i64,
      limit,
      mutPtrOf(result[0]),
    )
  };
  let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
  unsafe {
    fsh_rt_zlib_take(done, mutPtrOf(out[0]));
  }
  if (result[2] === 0) out = [];
  if (result[0] === 2) throw tooLarge(limit);
  if (result[0] !== 0)
    throw new ZlibError(
      new TextDecoder().decode(out),
      result[1],
      codeOf(result[1]),
    );
  return out;
}

@blocking
export function gzipSync(
  data: string | u8[],
  options: ZlibOptions = {},
): u8[] throws ZlibError {
  return run(false, 31, data, options);
}

@blocking
export function gunzipSync(
  data: string | u8[],
  options: ZlibOptions = {},
): u8[] throws ZlibError {
  return run(true, 31, data, options);
}

@blocking
export function deflateSync(
  data: string | u8[],
  options: ZlibOptions = {},
): u8[] throws ZlibError {
  return run(false, 15, data, options);
}

@blocking
export function inflateSync(
  data: string | u8[],
  options: ZlibOptions = {},
): u8[] throws ZlibError {
  return run(true, 15, data, options);
}

@blocking
export function deflateRawSync(
  data: string | u8[],
  options: ZlibOptions = {},
): u8[] throws ZlibError {
  return run(false, -15, data, options);
}

@blocking
export function inflateRawSync(
  data: string | u8[],
  options: ZlibOptions = {},
): u8[] throws ZlibError {
  return run(true, -15, data, options);
}

// Gzip or zlib, whichever the input's header says.
@blocking
export function unzipSync(
  data: string | u8[],
  options: ZlibOptions = {},
): u8[] throws ZlibError {
  return run(true, 47, data, options);
}

// These give a promise where a callback API would take a callback, as promisify would.
// The closure borrows the input rather than moving it into the call: a blocking task that moves
// an array it captured frees it twice.
async function runAsync(
  inflating: boolean,
  bits: i64,
  data: string | u8[],
  options: ZlibOptions,
): Promise<u8[]> throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const tuning = tuned(inflating, bits, options);
  const dictionary: u8[] =
    options.dictionary !== undefined ? options.dictionary.clone() : [];
  return await spawnBlocking(() =>
    checked(inflating, tuning, input, dictionary),
  );
}

export async function gzip(
  data: string | u8[],
  options: ZlibOptions = {},
): Promise<u8[]> throws ZlibError {
  return await runAsync(false, 31, data, options);
}

export async function gunzip(
  data: string | u8[],
  options: ZlibOptions = {},
): Promise<u8[]> throws ZlibError {
  return await runAsync(true, 31, data, options);
}

export async function deflate(
  data: string | u8[],
  options: ZlibOptions = {},
): Promise<u8[]> throws ZlibError {
  return await runAsync(false, 15, data, options);
}

export async function inflate(
  data: string | u8[],
  options: ZlibOptions = {},
): Promise<u8[]> throws ZlibError {
  return await runAsync(true, 15, data, options);
}

export async function deflateRaw(
  data: string | u8[],
  options: ZlibOptions = {},
): Promise<u8[]> throws ZlibError {
  return await runAsync(false, -15, data, options);
}

export async function inflateRaw(
  data: string | u8[],
  options: ZlibOptions = {},
): Promise<u8[]> throws ZlibError {
  return await runAsync(true, -15, data, options);
}

export async function unzip(
  data: string | u8[],
  options: ZlibOptions = {},
): Promise<u8[]> throws ZlibError {
  return await runAsync(true, 47, data, options);
}

const BROTLI_IDS = ["0", "1", "2", "3", "4", "5", "6", "7", "8"];

// Each parameter's value by id, -1 for one not given, checked as node checks them.
function brotliParams(options: Ref<BrotliOptions>): i64[] throws ZlibError {
  let params: i64[] = new Array(BROTLI_IDS.length).fill(-1);
  if (options.params !== undefined) {
    for (const [key, value] of Object.entries(options.params)) {
      const id = BROTLI_IDS.indexOf(key);
      if (id < 0) {
        let e = new ZlibError(
          key + " is not a valid Brotli parameter",
          null,
          "ERR_BROTLI_INVALID_PARAM",
        );
        e.name = "RangeError";
        throw e;
      }
      params[id as usize] = value;
    }
  }
  const limit = options.maxOutputLength ?? 9007199254740991;
  if (limit < 1 || limit > 9007199254740991)
    throw outOfRange("maxOutputLength", 1, 9007199254740991, limit);
  return params;
}

function brotliDecodeRun(
  input: Ref<u8[]>,
  params: Ref<i64[]>,
  limit: i64,
): u8[] throws ZlibError {
  const decoded = brotliDecode(input, params, limit);
  if (decoded.status === 1)
    throw new ZlibError(
      "Decompression failed",
      decoded.errno,
      "ERR_" + decoded.code,
    );
  if (decoded.status === 2) throw tooLarge(limit);
  if (decoded.status === 3)
    throw new ZlibError("unexpected end of file", -5, "Z_BUF_ERROR");
  if (decoded.status === 4)
    throw new ZlibError(
      "Initialization failed",
      null,
      "ERR_ZLIB_INITIALIZATION_FAILED",
    );
  return decoded.out;
}

function brotliEncodeRun(
  input: Ref<u8[]>,
  params: Ref<i64[]>,
  limit: i64,
): u8[] throws ZlibError {
  const none: u8[] = [0 as u8];
  let result: i64[] = [0, 0, 0];
  const done = unsafe {
    fsh_rt_brotli_run(
      0,
      ptrOf(params[0]),
      params.length as i64,
      input.length === 0 ? ptrOf(none[0]) : ptrOf(input[0]),
      input.length as i64,
      limit,
      mutPtrOf(result[0]),
    )
  };
  let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
  unsafe {
    fsh_rt_brotli_take(done, mutPtrOf(out[0]));
  }
  if (result[2] === 0) out = [];
  if (result[0] === 1)
    throw new ZlibError(
      "Decompression failed",
      result[1],
      "ERR_" + new TextDecoder().decode(out),
    );
  if (result[0] === 2) throw tooLarge(limit);
  if (result[0] === 3)
    throw new ZlibError("unexpected end of file", -5, "Z_BUF_ERROR");
  if (result[0] === 4)
    throw new ZlibError(
      "Initialization failed",
      null,
      "ERR_ZLIB_INITIALIZATION_FAILED",
    );
  return out;
}

@blocking
export function brotliCompressSync(
  data: string | u8[],
  options: BrotliOptions = {},
): u8[] throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = brotliParams(options);
  return brotliEncodeRun(
    input,
    params,
    options.maxOutputLength ?? 9007199254740991,
  );
}

@blocking
export function brotliDecompressSync(
  data: string | u8[],
  options: BrotliOptions = {},
): u8[] throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = brotliParams(options);
  return brotliDecodeRun(
    input,
    params,
    options.maxOutputLength ?? 9007199254740991,
  );
}

export async function brotliCompress(
  data: string | u8[],
  options: BrotliOptions = {},
): Promise<u8[]> throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = brotliParams(options);
  const limit = options.maxOutputLength ?? 9007199254740991;
  return await spawnBlocking(() => brotliEncodeRun(input, params, limit));
}

export async function brotliDecompress(
  data: string | u8[],
  options: BrotliOptions = {},
): Promise<u8[]> throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = brotliParams(options);
  const limit = options.maxOutputLength ?? 9007199254740991;
  return await spawnBlocking(() => brotliDecodeRun(input, params, limit));
}

// Encodes zstd parameters as flat [id, value, ...] pairs, validating keys and maxOutputLength.
function zstdParams(
  decoding: boolean,
  options: Ref<ZstdOptions>,
): i64[] throws ZlibError {
  let params: i64[] = [];
  let hasLevel = false;
  if (options.params !== undefined) {
    for (const [key, value] of Object.entries(options.params)) {
      const parsed = parseInt(key, 10);
      if (parsed === null || String(parsed) !== key) {
        let e = new ZlibError(
          key + " is not a valid Zstd parameter",
          null,
          "ERR_ZSTD_INVALID_PARAM",
        );
        e.name = "RangeError";
        throw e;
      }
      if (parsed === 100) hasLevel = true;
      params.push(parsed);
      params.push(value);
    }
  }
  if (!decoding && !hasLevel && options.level !== undefined) {
    params.push(100);
    params.push(options.level);
  }
  const limit = options.maxOutputLength ?? 9007199254740991;
  if (limit < 1 || limit > 9007199254740991)
    throw outOfRange("maxOutputLength", 1, 9007199254740991, limit);
  return params;
}

function zstdRun(
  decoding: boolean,
  input: Ref<u8[]>,
  params: Ref<i64[]>,
  limit: i64,
): u8[] throws ZlibError {
  const none: u8[] = [0 as u8];
  const noParams: i64[] = [0];
  let result: i64[] = [0, 0, 0];
  const count = (params.length as i64) / 2;
  const done = unsafe {
    fsh_rt_zstd_run(
      decoding ? 1 : 0,
      count === 0 ? ptrOf(noParams[0]) : ptrOf(params[0]),
      count,
      input.length === 0 ? ptrOf(none[0]) : ptrOf(input[0]),
      input.length as i64,
      limit,
      mutPtrOf(result[0]),
    )
  };
  let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
  unsafe {
    fsh_rt_zstd_take(done, mutPtrOf(out[0]));
  }
  if (result[2] === 0) out = [];
  if (result[0] === 1)
    throw new ZlibError(
      new TextDecoder().decode(out),
      result[1],
      "ERR_ZSTD_ERROR",
    );
  if (result[0] === 2) throw tooLarge(limit);
  if (result[0] === 3)
    throw new ZlibError("unexpected end of file", -5, "Z_BUF_ERROR");
  if (result[0] === 4)
    throw new ZlibError(
      out.length > 0 ? new TextDecoder().decode(out) : "Initialization failed",
      result[1] !== 0 ? result[1] : null,
      "ERR_ZLIB_INITIALIZATION_FAILED",
    );
  return out;
}

function zstd(
  decoding: boolean,
  data: string | u8[],
  options: ZstdOptions,
): u8[] throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = zstdParams(decoding, options);
  return zstdRun(
    decoding,
    input,
    params,
    options.maxOutputLength ?? 9007199254740991,
  );
}

async function zstdAsync(
  decoding: boolean,
  data: string | u8[],
  options: ZstdOptions,
): Promise<u8[]> throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = zstdParams(decoding, options);
  const limit = options.maxOutputLength ?? 9007199254740991;
  return await spawnBlocking(() => zstdRun(decoding, input, params, limit));
}

@blocking
export function zstdCompressSync(
  data: string | u8[],
  options: ZstdOptions = {},
): u8[] throws ZlibError {
  return zstd(false, data, options);
}

@blocking
export function zstdDecompressSync(
  data: string | u8[],
  options: ZstdOptions = {},
): u8[] throws ZlibError {
  return zstd(true, data, options);
}

export async function zstdCompress(
  data: string | u8[],
  options: ZstdOptions = {},
): Promise<u8[]> throws ZlibError {
  return await zstdAsync(false, data, options);
}

export async function zstdDecompress(
  data: string | u8[],
  options: ZstdOptions = {},
): Promise<u8[]> throws ZlibError {
  return await zstdAsync(true, data, options);
}

type TransformError = {
  message: string;
  errno: i64 | null;
  code: string;
  name: string;
};

type TransformSpec = {
  codec: i64;
  decoding: boolean;
  tuning: Tuning;
  dictionary: u8[];
  params: i64[];
  limit: i64;
};

type TransformState = {
  spec: TransformSpec;
  input: u8[];
  output: u8[][];
  finishing: boolean;
  ended: boolean;
  closed: boolean;
  failed: TransformError[];
  downstream: shared<TransformNode>[];
  waiters: Channel<boolean>[];
};

class TransformNode {
  state: Lock<TransformState>;

  constructor(spec: TransformSpec) {
    this.state = new Lock<TransformState>({
      spec,
      input: [],
      output: [],
      finishing: false,
      ended: false,
      closed: false,
      failed: [],
      downstream: [],
      waiters: [],
    });
  }
}

type TransformBox = shared<TransformNode>;

function wakeAll(waiters: Ref<Channel<boolean>[]>): void {
  for (const w of waiters) w.close();
}

function drainWaiters(waiters: Mut<Channel<boolean>[]>): Channel<boolean>[] {
  let out: Channel<boolean>[] = [];
  while (waiters.length > 0) out.push(waiters.pop()!);
  return out;
}

function cloneSpec(spec: Ref<TransformSpec>): TransformSpec {
  return {
    codec: spec.codec,
    decoding: spec.decoding,
    tuning: {
      bits: spec.tuning.bits,
      level: spec.tuning.level,
      memLevel: spec.tuning.memLevel,
      strategy: spec.tuning.strategy,
      limit: spec.tuning.limit,
    },
    dictionary: spec.dictionary.clone(),
    params: spec.params.clone(),
    limit: spec.limit,
  };
}

function cloneError(err: Ref<TransformError>): TransformError {
  return {
    message: err.message.clone(),
    errno: err.errno,
    code: err.code.clone(),
    name: err.name.clone(),
  };
}

function raiseTransformError(err: Ref<TransformError>): ZlibError {
  let e = new ZlibError(err.message.clone(), err.errno, err.code.clone());
  e.name = err.name.clone();
  return e;
}

function transformRun(
  spec: Ref<TransformSpec>,
  input: Ref<u8[]>,
): u8[] throws ZlibError {
  if (spec.codec === 0)
    return checked(spec.decoding, spec.tuning, input, spec.dictionary);
  if (spec.codec === 1) {
    if (spec.decoding) return brotliDecodeRun(input, spec.params, spec.limit);
    return brotliEncodeRun(input, spec.params, spec.limit);
  }
  return zstdRun(spec.decoding, input, spec.params, spec.limit);
}

function pushChunk(box: Ref<TransformBox>, data: Ref<u8[]>): boolean {
  return box.state.update((s): boolean => {
    if (s.finishing || s.ended || s.closed || s.failed.length > 0) return false;
    for (const b of data) s.input.push(b);
    return true;
  });
}

function closeBox(box: Ref<TransformBox>): void {
  const drained = box.state.update(
    (
      s,
    ): {
      targets: TransformBox[];
      waiters: Channel<boolean>[];
    } => {
      if (s.closed) return { targets: [], waiters: [] };
      s.closed = true;
      s.finishing = true;
      s.ended = true;
      s.input = [];
      s.output = [];
      const targets = s.downstream.clone();
      s.downstream = [];
      const waiters = drainWaiters(s.waiters);
      return { targets, waiters };
    },
  );
  wakeAll(drained.waiters);
  for (const target of drained.targets) closeBox(target);
}

function failBox(box: Ref<TransformBox>, err: Ref<TransformError>): void {
  const drained = box.state.update(
    (
      s,
    ): {
      targets: TransformBox[];
      waiters: Channel<boolean>[];
    } => {
      if (s.closed) return { targets: [], waiters: [] };
      if (s.failed.length === 0) s.failed.push(cloneError(err));
      s.finishing = true;
      s.ended = true;
      s.input = [];
      const targets = s.downstream.clone();
      s.downstream = [];
      const waiters = drainWaiters(s.waiters);
      return { targets, waiters };
    },
  );
  wakeAll(drained.waiters);
  for (const target of drained.targets) failBox(target, err);
}

function finishBox(box: Ref<TransformBox>): void {
  const work = box.state.update(
    (
      s,
    ): {
      run: boolean;
      input: u8[];
      spec: TransformSpec;
    } => {
      const spec = cloneSpec(s.spec);
      if (s.finishing || s.ended || s.closed)
        return { run: false, input: [], spec };
      s.finishing = true;
      const input = s.input.clone();
      s.input = [];
      return { run: true, input, spec };
    },
  );
  if (!work.run) return;
  let out: u8[] = [];
  let err: TransformError | null = null;
  try {
    out = transformRun(work.spec, work.input);
  } catch (e) {
    err = {
      message: e.message.clone(),
      errno: e.errno,
      code: e.code.clone(),
      name: e.name.clone(),
    };
  }
  if (err !== null) {
    failBox(box, err!);
    return;
  }
  const delivery = box.state.update(
    (
      s,
    ): {
      targets: TransformBox[];
      bytes: u8[];
      waiters: Channel<boolean>[];
    } => {
      if (s.closed) return { targets: [], bytes: [], waiters: [] };
      s.ended = true;
      const waiters = drainWaiters(s.waiters);
      if (s.downstream.length > 0) {
        const targets = s.downstream.clone();
        s.downstream = [];
        return { targets, bytes: out.clone(), waiters };
      }
      if (out.length > 0) s.output.push(out.clone());
      return { targets: [], bytes: [], waiters };
    },
  );
  wakeAll(delivery.waiters);
  for (const target of delivery.targets) {
    if (delivery.bytes.length > 0) pushChunk(target, delivery.bytes);
    finishBox(target);
  }
}

// A streaming zlib, brotli or zstd transform usable with write, end, pipe, for await, bytes and
// close. Enforces maxOutputLength on every decompression or compression run.
export class ZlibTransform {
  #box: TransformBox;

  constructor(spec: TransformSpec) {
    this.#box = shared(new TransformNode(spec));
  }

  write(this: Ref<this>, chunk: string | u8[]): boolean {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    return pushChunk(this.#box, bytes);
  }

  end(this: Ref<this>, chunk?: string | u8[]): void {
    if (chunk !== undefined) this.write(chunk!);
    finishBox(this.#box);
  }

  close(this: Ref<this>): void {
    closeBox(this.#box);
  }

  pipe(this: Ref<this>, dest: ZlibTransform): ZlibTransform {
    const target = dest.#box.clone();
    const ready = this.#box.state.update(
      (
        s,
      ): {
        closed: boolean;
        ended: boolean;
        failed: TransformError[];
        chunks: u8[][];
      } => {
        if (s.closed) {
          return { closed: true, ended: false, failed: [], chunks: [] };
        }
        if (s.ended) {
          let failed: TransformError[] = [];
          if (s.failed.length > 0) failed.push(cloneError(s.failed[0]));
          let chunks: u8[][] = [];
          if (failed.length === 0) {
            for (const c of s.output) chunks.push(c.clone());
            s.output = [];
          }
          return { closed: false, ended: true, failed, chunks };
        }
        s.downstream.push(target.clone());
        return { closed: false, ended: false, failed: [], chunks: [] };
      },
    );
    if (ready.closed) {
      closeBox(target);
    } else if (ready.ended) {
      if (ready.failed.length > 0) {
        failBox(target, ready.failed[0]);
      } else {
        for (const chunk of ready.chunks) pushChunk(target, chunk);
        finishBox(target);
      }
    }
    return dest;
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<u8[]> throws ZlibError {
    const box = this.#box.clone();
    while (true) {
      const next = box.state.update(
        (
          s,
        ): {
          kind: i64;
          chunk: u8[];
          err: TransformError[];
          waiter: Channel<boolean>[];
        } => {
          if (s.output.length > 0) {
            const chunk = s.output.shift()!;
            return { kind: 1, chunk, err: [], waiter: [] };
          }
          if (s.failed.length > 0) {
            return {
              kind: 2,
              chunk: [],
              err: [cloneError(s.failed[0])],
              waiter: [],
            };
          }
          if (s.ended || s.closed) {
            return { kind: 3, chunk: [], err: [], waiter: [] };
          }
          const bell = new Channel<boolean>(1);
          s.waiters.push(bell.clone());
          return { kind: 0, chunk: [], err: [], waiter: [bell] };
        },
      );
      if (next.kind === 1) {
        yield next.chunk;
      } else if (next.kind === 2) {
        throw raiseTransformError(next.err[0]);
      } else if (next.kind === 3) {
        return;
      } else {
        await next.waiter[0].receive();
      }
    }
  }

  async bytes(this: Ref<this>): Promise<u8[]> throws ZlibError {
    const box = this.#box.clone();
    let out: u8[] = [];
    while (true) {
      const next = box.state.update(
        (
          s,
        ): {
          kind: i64;
          chunk: u8[];
          err: TransformError[];
          waiter: Channel<boolean>[];
        } => {
          if (s.output.length > 0) {
            const chunk = s.output.shift()!;
            return { kind: 1, chunk, err: [], waiter: [] };
          }
          if (s.failed.length > 0) {
            return {
              kind: 2,
              chunk: [],
              err: [cloneError(s.failed[0])],
              waiter: [],
            };
          }
          if (s.ended || s.closed) {
            return { kind: 3, chunk: [], err: [], waiter: [] };
          }
          const bell = new Channel<boolean>(1);
          s.waiters.push(bell.clone());
          return { kind: 0, chunk: [], err: [], waiter: [bell] };
        },
      );
      if (next.kind === 1) {
        for (const b of next.chunk) out.push(b);
      } else if (next.kind === 2) {
        throw raiseTransformError(next.err[0]);
      } else if (next.kind === 3) {
        return out;
      } else {
        await next.waiter[0].receive();
      }
    }
  }
}

function makeZlibTransform(
  inflating: boolean,
  bits: i64,
  options: ZlibOptions,
): ZlibTransform throws ZlibError {
  const tuning = tuned(inflating, bits, options);
  const limit = tuning.limit;
  const dictionary: u8[] =
    options.dictionary !== undefined ? options.dictionary.clone() : [];
  return new ZlibTransform({
    codec: 0,
    decoding: inflating,
    tuning,
    dictionary,
    params: [],
    limit,
  });
}

const EMPTY_TUNING: Tuning = {
  bits: 0,
  level: -1,
  memLevel: 8,
  strategy: 0,
  limit: 9007199254740991,
};

function makeBrotliTransform(
  decoding: boolean,
  options: BrotliOptions,
): ZlibTransform throws ZlibError {
  const params = brotliParams(options);
  const limit = options.maxOutputLength ?? 9007199254740991;
  return new ZlibTransform({
    codec: 1,
    decoding,
    tuning: {
      bits: EMPTY_TUNING.bits,
      level: EMPTY_TUNING.level,
      memLevel: EMPTY_TUNING.memLevel,
      strategy: EMPTY_TUNING.strategy,
      limit,
    },
    dictionary: [],
    params,
    limit,
  });
}

function makeZstdTransform(
  decoding: boolean,
  options: ZstdOptions,
): ZlibTransform throws ZlibError {
  const params = zstdParams(decoding, options);
  const limit = options.maxOutputLength ?? 9007199254740991;
  return new ZlibTransform({
    codec: 2,
    decoding,
    tuning: {
      bits: EMPTY_TUNING.bits,
      level: EMPTY_TUNING.level,
      memLevel: EMPTY_TUNING.memLevel,
      strategy: EMPTY_TUNING.strategy,
      limit,
    },
    dictionary: [],
    params,
    limit,
  });
}

export function createGzip(
  options: ZlibOptions = {},
): ZlibTransform throws ZlibError {
  return makeZlibTransform(false, 31, options);
}

export function createGunzip(
  options: ZlibOptions = {},
): ZlibTransform throws ZlibError {
  return makeZlibTransform(true, 31, options);
}

export function createDeflate(
  options: ZlibOptions = {},
): ZlibTransform throws ZlibError {
  return makeZlibTransform(false, 15, options);
}

export function createInflate(
  options: ZlibOptions = {},
): ZlibTransform throws ZlibError {
  return makeZlibTransform(true, 15, options);
}

export function createDeflateRaw(
  options: ZlibOptions = {},
): ZlibTransform throws ZlibError {
  return makeZlibTransform(false, -15, options);
}

export function createInflateRaw(
  options: ZlibOptions = {},
): ZlibTransform throws ZlibError {
  return makeZlibTransform(true, -15, options);
}

export function createUnzip(
  options: ZlibOptions = {},
): ZlibTransform throws ZlibError {
  return makeZlibTransform(true, 47, options);
}

export function createBrotliCompress(
  options: BrotliOptions = {},
): ZlibTransform throws ZlibError {
  return makeBrotliTransform(false, options);
}

export function createBrotliDecompress(
  options: BrotliOptions = {},
): ZlibTransform throws ZlibError {
  return makeBrotliTransform(true, options);
}

export function createZstdCompress(
  options: ZstdOptions = {},
): ZlibTransform throws ZlibError {
  return makeZstdTransform(false, options);
}

export function createZstdDecompress(
  options: ZstdOptions = {},
): ZlibTransform throws ZlibError {
  return makeZstdTransform(true, options);
}
