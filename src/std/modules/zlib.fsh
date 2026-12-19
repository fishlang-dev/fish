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

// Literal types, so a BROTLI_PARAM_* id can be a computed key.
export const constants = {
  Z_NO_COMPRESSION: 0,
  Z_BEST_SPEED: 1,
  Z_BEST_COMPRESSION: 9,
  Z_DEFAULT_COMPRESSION: -1,
  Z_FILTERED: 1,
  Z_HUFFMAN_ONLY: 2,
  Z_RLE: 3,
  Z_FIXED: 4,
  Z_DEFAULT_STRATEGY: 0,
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

function brotliRun(
  decoding: boolean,
  input: Ref<u8[]>,
  params: Ref<i64[]>,
  limit: i64,
): u8[] throws ZlibError {
  const none: u8[] = [0 as u8];
  let result: i64[] = [0, 0, 0];
  const done = unsafe {
    fsh_rt_brotli_run(
      decoding ? 1 : 0,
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

function brotli(
  decoding: boolean,
  data: string | u8[],
  options: BrotliOptions,
): u8[] throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = brotliParams(options);
  return brotliRun(
    decoding,
    input,
    params,
    options.maxOutputLength ?? 9007199254740991,
  );
}

async function brotliAsync(
  decoding: boolean,
  data: string | u8[],
  options: BrotliOptions,
): Promise<u8[]> throws ZlibError {
  const input =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const params = brotliParams(options);
  const limit = options.maxOutputLength ?? 9007199254740991;
  return await spawnBlocking(() => brotliRun(decoding, input, params, limit));
}

@blocking
export function brotliCompressSync(
  data: string | u8[],
  options: BrotliOptions = {},
): u8[] throws ZlibError {
  return brotli(false, data, options);
}

@blocking
export function brotliDecompressSync(
  data: string | u8[],
  options: BrotliOptions = {},
): u8[] throws ZlibError {
  return brotli(true, data, options);
}

export async function brotliCompress(
  data: string | u8[],
  options: BrotliOptions = {},
): Promise<u8[]> throws ZlibError {
  return await brotliAsync(false, data, options);
}

export async function brotliDecompress(
  data: string | u8[],
  options: BrotliOptions = {},
): Promise<u8[]> throws ZlibError {
  return await brotliAsync(true, data, options);
}
