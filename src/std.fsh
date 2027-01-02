import type { Compilation } from "./compilation.fsh";
import type { CompileError, Source } from "./diag.fsh";
import { AST } from "./ast.fsh";
import {
  nextId,
  renumberStmts,
  Rewrites,
  walk,
  type AnyNode,
} from "./nodes.fsh";
import { rebuiltStmts } from "./rebuild.fsh";
import {
  INTL_COLLATOR_MEMBERS,
  INTL_CORE_MEMBERS,
  INTL_LIST_FORMAT_MEMBERS,
  INTL_PLURAL_MEMBERS,
  INTL_RELATIVE_TIME_MEMBERS,
  INTL_SEGMENTER_MEMBERS,
  lowerNamespaces,
  memberPath,
} from "./namespaces.fsh";
import {
  parseRange,
  type Expr,
  type Pattern,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { knownText } from "./regex.fsh";
import { SIMD_MASKS, SIMD_TYPES, TYPED_ARRAY_NAMES } from "./typing.fsh";
import { readBytes, readText } from "std:comptime";

// Fish's std library, as Fish source checked with each program. Its text is in src/std, read into
// fishc as it is compiled, and std:'s modules in src/std/modules. The prelude goes into every
// program; the HTTP library only into one that names it.

const PRELUDE = readText("src/std/prelude.fsh");

// The Fetch API's Headers, Request and Response.
const HTTP2 = readText("src/std/http2.fsh");
const HTTP = HTTP2 + readText("src/std/http.fsh");

// Request IDs and the helpers tracing shares with fetch and error reports, in every program that
// serves.
const TRACE_IDS = readText("src/std/trace-ids.fsh");

// Tracing, in a program that imports std:trace, std:log or std:metrics: serve opens a span for each
// request, and spans, log entries and metrics are sent to their collector over HTTP.
const TRACE = readText("src/std/trace.fsh");

// What serve calls from TRACE, as stubs, in a program that serves without tracing.
const TRACE_OFF = readText("src/std/trace-off.fsh");

// The spans fetch and std:postgres, std:mysql and std:sqlite's queries open, in a program that traces. Each
// hook has a stub of the same name in TRACE_NONE, which every other program gets instead.
const TRACE_SPANS = readText("src/std/trace-spans.fsh");

// TRACE_SPANS's hooks in a program that never traces, so its fetch and queries carry no tracing
// code.
const TRACE_NONE = readText("src/std/trace-none.fsh");

// Counters, gauges and histograms, in a program that imports std:metrics, whose module wraps them:
// std's own state, so serve records each request into it.
const METRICS = readText("src/std/metrics.fsh");

// The hooks serve calls from METRICS, as stubs, in a program that serves without std:metrics.
const METRICS_NONE = readText("src/std/metrics-none.fsh");

// Error reports to a Sentry-compatible endpoint, in a program that imports std:sentry, whose
// module wraps them; serve reports its handlers' panics and uncaught errors through them.
const ERRORS = readText("src/std/errors.fsh");

// The hooks serve calls from ERRORS, as stubs, in a program that serves without std:sentry.
const ERRORS_NONE = readText("src/std/errors-none.fsh");

// Process-wide diagnostics channels backing node:diagnostics_channel, and fast-path HTTP hooks.
const DIAG_CHANNEL = readText("src/std/diag-channel.fsh");

// The hooks serve and fetch call from DIAG_CHANNEL, as stubs, in a program without diagnostics_channel.
const DIAG_CHANNEL_NONE = readText("src/std/diag-channel-none.fsh");

// Automatic HTTPS certificates over ACME v2 (RFC 8555 / RFC 8737), in a program that configures
// serve({ tls: { acme: ... } }) or imports std:acme.
const ACME = readText("src/std/acme.fsh");

// The hooks serve calls from ACME, as stubs, in a program without ACME.
const ACME_NONE = readText("src/std/acme-none.fsh");

// fetch, whose URLs the URL library's parser reads, and the WebSocket and EventSource clients,
// which read their URLs as fetch does.
const FETCH = readText("src/std/fetch.fsh");

// A request's path in a program without the URL library, whose requests all come from the server.
const SERVED = readText("src/std/served.fsh");

// Shared RFC 3492 Punycode encoder/decoder used by both std:url (URL_CORE) and node:punycode.
const PUNYCODE_CORE = readText("src/std/punycode-core.fsh").replaceAll(
  "export ",
  "",
);

// The URL Standard's pieces the HTTP server reads requests with: hosts, paths and decoding; and
// URLSearchParams, which a request's body may be.
const URL_CORE = PUNYCODE_CORE + "\n" + readText("src/std/url-core.fsh");

// The URL Standard's parser and URL.
const URL_LIB = readText("src/std/url-lib.fsh");

// URLPattern, which parses its string inputs with the URL library.
const URL_PATTERN = readText("src/std/urlpattern.fsh");

// Runtime RegExp parser and bytecode compiler, loaded lazily when a program constructs
// `new RegExp(...)` with runtime arguments.
function stripModuleSyntax(src: string): string {
  return src
    .replace(/^import\b[\s\S]*?from\s+"[^"]+";\n?/gm, "")
    .replace(/^export /gm, "");
}

const EMOJI_SRC = readText("src/emoji.fsh");
const UNIPROPS_SRC = readText("src/uniprops.fsh");
const REGEX_FOLDS_SRC = readText("src/regex_folds.fsh");
const REGEX_CORE_SRC = readText("src/regex_core.fsh");
const REGEXP_HELPER_SRC = readText("src/std/regexp-runtime.fsh");

const REGEXP_RUNTIME =
  stripModuleSyntax(EMOJI_SRC) +
  "\n" +
  stripModuleSyntax(UNIPROPS_SRC) +
  "\n" +
  stripModuleSyntax(REGEX_FOLDS_SRC) +
  "\n" +
  stripModuleSyntax(REGEX_CORE_SRC) +
  "\n" +
  REGEXP_HELPER_SRC;

const BYTE_METHODS = ["toBase64", "toHex", "setFromBase64", "setFromHex"];
const BYTE_STATICS = ["fromBase64", "fromHex"];
const URL_NAMES = ["URL", "URLSearchParams"];
const STREAM_NAMES = [
  "ReadableStream",
  "WritableStream",
  "ReadableStreamDefaultReader",
  "WritableStreamDefaultWriter",
  "ReadableStreamDefaultController",
  "ReadableStreamReadResult",
  "UnderlyingSource",
  "UnderlyingSink",
];
// std's names a program may declare its own of, which std's own code then reaches under another.
const HIDDEN_NAMES = [
  ...URL_NAMES,
  ...INTL_CORE_MEMBERS.map((m) => memberPath("Intl", m)),
  "RawJSON",
  "WebSocket",
  "EventSource",
  "MessageEvent",
  "TypeError",
  "Date",
  "RangeError",
  "Html",
  "Blob",
  "File",
  "FormData",
  "lastError",
  "Session",
  "ClientError",
  "ident",
  "URIError",
  "SyntaxError",
  "ReferenceError",
  "EvalError",
  "encodeURIComponent",
  "decodeURIComponent",
  "encodeURI",
  "decodeURI",
];
// std's top-level names for its own code: a program can't use them as std means them, so no
// suggestion offers them.
export const STD_INTERNAL = new Set([
  "Http1",
  "HttpHead",
  "serveConnection",
  "Http2",
  "Http2Hpack",
  "Http2Pace",
  "Http2Stream",
]);
const HTTP_NAMES = [
  "fetch",
  "serve",
  "HttpServer",
  "Router",
  "StateRouter",
  "RouterOptions",
  "ValidationIssue",
  "ProblemDetails",
  "ValidationErrorHandler",
  "RouteParams",
  "IntoResponse",
  "FromRequest",
  "ServerWebSocket",
  "ChannelSocket",
  "WebSocketSender",
  "WebSocketOptions",
  "WebSocket",
  "WebSocketInit",
  "WebSocketReconnect",
  "EventSource",
  "EventSourceInit",
  "MessageEvent",
  "Request",
  "Response",
  "Headers",
  "HeadersInit",
  "CookieMap",
  "CookieInit",
  "RequestCookies",
  "ServeOptions",
  "ServeInfo",
  "ServeHandler",
  "RequestInit",
  "ResponseInit",
  "FormData",
  "Blob",
  "File",
  "FormDataEntryValue",
  "CookieJar",
  "Session",
];

// The std functions whose bodies differ per program: they go with the program's own code.
export function programMade(name: string): boolean {
  return (
    name === "__openapiDocument" ||
    name === "__docsPage" ||
    name === "__panicTestsPlace"
  );
}

// The std source sits past every program's files in offsets, so a position says which it is in.
export const STD_BASE: usize = 2 ** 40;
// What a macro builds syntax with besides quotes: `ident("x")`, a name the macro's user sees.
const AST_HELPERS = readText("src/std/ast-helpers.fsh");

// A JSON value of no particular shape, as untyped `JSON.parse` gives one. The alias the parse
// reads takes a name no program can write, so a program's own `Json` can't change it; `Json`
// names it unless the program declares a `Json` of its own.
const JSON_VALUE = readText("src/std/json-value.fsh");
const JSON_NAME = readText("src/std/json-name.fsh");
// The name untyped `JSON.parse` reads into.
export const JSON_VALUE_NAME = "json value";
// The sentinel a `JSON.stringify` replacer uses for `undefined`.
export const JSON_OMIT_NAME = "json omit";

// The encoders and decoders on bytes, in a program that calls one of them or btoa or atob.
const BYTES = readText("src/std/bytes.fsh");
// The typed arrays' helpers, in a program that names a typed array or DataView. Every typed array
// owns its elements, so one made over an ArrayBuffer takes it and copies out the range it views,
// reading the bytes in the host's order, little-endian on every target Fish builds for.
function typedFunctions(): string {
  const names = ["U8", "I8", "U16", "I16", "U32", "I32", "F32", "F64"];
  let out = "";
  for (let i = 0; i < names.length; i++) {
    const name = names[i]!;
    const t = name.toLowerCase();
    if (i > 0) out += "\n";
    out += `function __arrayFromBuffer${name}(buffer: ArrayBuffer, byteOffset: i64, length: i64, size: i64, name: string): ${t}[] {
  const total = buffer.length as i64;
  assert(byteOffset % size === 0, "RangeError: start offset of " + name + " should be a multiple of " + String(size));
  assert(byteOffset >= 0 && byteOffset <= total, "RangeError: Start offset " + String(byteOffset) + " is outside the bounds of the buffer");
  let n = length;
  if (n < 0) {
    assert((total - byteOffset) % size === 0, "RangeError: byte length of " + name + " should be a multiple of " + String(size));
    n = (total - byteOffset) / size;
  }
  // Divided rather than multiplied, so a huge length can't wrap past the check in a release build.
  assert(n <= (total - byteOffset) / size, "RangeError: Invalid typed array length: " + String(n));
  let out: ${t}[] = new Array(n).fill(0 as ${t});
  if (n > 0) unsafe { fsh_rt_bytes_copy(mutPtrOf(out[0]) as MutPtr<u8>, ptrOf(buffer[byteOffset as usize]), n * size) };
  return out;
}
function __arrayTypedBuffer${name}(xs: Ref<${t}[]>, size: i64): ArrayBuffer {
  const n = (xs.length as i64) * size;
  let out: ArrayBuffer = new Array(n).fill(0 as u8);
  if (n > 0) unsafe { fsh_rt_bytes_copy(mutPtrOf(out[0]), ptrOf(xs[0]) as Ptr<u8>, n) };
  return out;
}
function __arrayTypedSet${name}(source: Ref<${t}[]>, target: Mut<${t}[]>, offset: i64, size: i64): void {
  const n = source.length as i64;
  assert(offset >= 0 && offset <= (target.length as i64) - n, "RangeError: offset is out of bounds");
  if (n > 0) unsafe { fsh_rt_bytes_copy(mutPtrOf(target[offset as usize]) as MutPtr<u8>, ptrOf(source[0]) as Ptr<u8>, n * size) };
}`;
  }
  return out;
}
const TYPED = String.raw`
declare function fsh_rt_bytes_copy(to: MutPtr<u8>, from: Ptr<u8>, count: i64): void;
declare function fsh_rt_f64_to_f16(x: f64): u16;
declare function fsh_rt_f16_to_f64(bits: u16): f64;
function __arrayTypedZeros<T>(length: i64, zero: T): T[] {
  assert(length >= 0, "RangeError: Invalid typed array length: " + String(length));
  return new Array(length).fill(zero);
}
function __arrayTypedZerosF16(length: i64): Float16Array {
  assert(length >= 0, "RangeError: Invalid typed array length: " + String(length));
  let out: Float16Array = [];
  if (length > 0) {
    out.reserve(length);
    for (let i: i64 = 0; i < length; i++) out.push(0);
  }
  return out;
}
function __arrayFromBufferF16(buffer: ArrayBuffer, byteOffset: i64, length: i64, size: i64, name: string): Float16Array {
  const total = buffer.length as i64;
  assert(byteOffset % size === 0, "RangeError: start offset of " + name + " should be a multiple of " + String(size));
  assert(byteOffset >= 0 && byteOffset <= total, "RangeError: Start offset " + String(byteOffset) + " is outside the bounds of the buffer");
  let n = length;
  if (n < 0) {
    assert((total - byteOffset) % size === 0, "RangeError: byte length of " + name + " should be a multiple of " + String(size));
    n = (total - byteOffset) / size;
  }
  assert(n <= (total - byteOffset) / size, "RangeError: Invalid typed array length: " + String(n));
  let out: Float16Array = [];
  if (n > 0) {
    out.reserve(n);
    for (let i: i64 = 0; i < n; i++) out.push(0);
    unsafe { fsh_rt_bytes_copy(mutPtrOf(out[0]) as MutPtr<u8>, ptrOf(buffer[byteOffset as usize]), n * size) };
  }
  return out;
}
function __arrayTypedBufferF16(xs: Ref<Float16Array>, size: i64): ArrayBuffer {
  const n = (xs.length as i64) * size;
  let out: ArrayBuffer = new Array(n).fill(0 as u8);
  if (n > 0) unsafe { fsh_rt_bytes_copy(mutPtrOf(out[0]), ptrOf(xs[0]) as Ptr<u8>, n) };
  return out;
}
function __arrayTypedSetF16(source: Ref<Float16Array>, target: Mut<Float16Array>, offset: i64, size: i64): void {
  const n = source.length as i64;
  assert(offset >= 0 && offset <= (target.length as i64) - n, "RangeError: offset is out of bounds");
  if (n > 0) unsafe { fsh_rt_bytes_copy(mutPtrOf(target[offset as usize]) as MutPtr<u8>, ptrOf(source[0]) as Ptr<u8>, n * size) };
}
function __arrayTypedCopyF16(source: Ref<f64[]>): Float16Array {
  const n = source.length as i64;
  let out: Float16Array = [];
  if (n > 0) {
    out.reserve(n);
    for (let i: i64 = 0; i < n; i++) out.push(source[i as usize]);
  }
  return out;
}
${typedFunctions()}
`;

// DataView over an ArrayBuffer it owns, reading and writing numbers of each width in either byte
// order, big-endian unless told otherwise, as JavaScript's does.
const DATA_VIEW = readText("src/std/data-view.fsh");

// Node's Buffer statics std has.
export const BUFFER_STATICS = [
  "from",
  "alloc",
  "allocUnsafe",
  "concat",
  "byteLength",
  "compare",
];
// Node's Buffer reads, each by the helper reading its width.
export const BUFFER_READS: Record<string, string> = {
  readUInt8: "u8",
  readUint8: "u8",
  readInt8: "i8",
  readUInt16LE: "u16",
  readUInt16BE: "u16",
  readUint16LE: "u16",
  readUint16BE: "u16",
  readInt16LE: "i16",
  readInt16BE: "i16",
  readUInt32LE: "u32",
  readUInt32BE: "u32",
  readUint32LE: "u32",
  readUint32BE: "u32",
  readInt32LE: "i32",
  readInt32BE: "i32",
  readBigUInt64LE: "u64",
  readBigUInt64BE: "u64",
  readBigUint64LE: "u64",
  readBigUint64BE: "u64",
  readBigInt64LE: "i64",
  readBigInt64BE: "i64",
  readFloatLE: "f32",
  readFloatBE: "f32",
  readDoubleLE: "f64",
  readDoubleBE: "f64",
};
export const BUFFER_WRITES: Record<string, string> = {
  writeUInt8: "u8",
  writeUint8: "u8",
  writeInt8: "i8",
  writeUInt16LE: "u16",
  writeUInt16BE: "u16",
  writeUint16LE: "u16",
  writeUint16BE: "u16",
  writeInt16LE: "i16",
  writeInt16BE: "i16",
  writeUInt32LE: "u32",
  writeUInt32BE: "u32",
  writeUint32LE: "u32",
  writeUint32BE: "u32",
  writeInt32LE: "i32",
  writeInt32BE: "i32",
  writeBigUInt64LE: "u64",
  writeBigUInt64BE: "u64",
  writeBigUint64LE: "u64",
  writeBigUint64BE: "u64",
  writeBigInt64LE: "i64",
  writeBigInt64BE: "i64",
  writeFloatLE: "f32",
  writeFloatBE: "f32",
  writeDoubleLE: "f64",
  writeDoubleBE: "f64",
};
export const BUFFER_ENCODINGS = [
  "utf8",
  "utf-8",
  "hex",
  "base64",
  "base64url",
  "latin1",
  "binary",
  "ascii",
];
// Node's Buffer methods a Uint8Array lacks and std doesn't have yet, refused by name.
export const BUFFER_REFUSED = new Set([
  "readUIntLE",
  "readUIntBE",
  "readIntLE",
  "readIntBE",
  "writeUIntLE",
  "writeUIntBE",
  "writeIntLE",
  "writeIntBE",
  "toJSON",
  "toLocaleString",
  "inspect",
]);
// Node's Buffer, a Uint8Array whose methods the checker turns into calls of these, in a program
// that names it. Text is built as bytes and decoded once, since appending to a string copies it.
const BUFFER = readText("src/std/buffer.fsh");

// btoa and atob, each in a program that names it and doesn't declare it, so a program's own
// polyfill of one keeps its name and std's other stays.
const BTOA = readText("src/std/btoa.fsh");
const DATE = readText("src/std/date.fsh");
// Date's timeZone option, which links the runtime's zone table, in a program that writes timeZone;
// every other program gets the stub.
const DATE_ZONES = readText("src/std/date-zones.fsh");
const DATE_ZONES_NONE = readText("src/std/date-zones-none.fsh");
const ATOB = readText("src/std/atob.fsh");
// encodeURIComponent, decodeURIComponent, encodeURI and decodeURI.
const URI = readText("src/std/uri.fsh");
// RangeError, SyntaxError, ReferenceError, URIError and EvalError, in a program naming one, or
// using Buffer or the URI functions, which throw them.
const ERROR_CLASSES = readText("src/std/error-classes.fsh");
const ERROR_CLASS_NAMES = [
  "RangeError",
  "SyntaxError",
  "ReferenceError",
  "URIError",
  "EvalError",
];

// Standard input, in a program that names readLine or the stdin module: each read runs on the
// runtime's blocking pool, so other tasks keep running while it waits.
const STDIN = readText("src/std/stdin.fsh");

// A TLS client on a connected stream, in a program that fetches or names the tls module.
const TLS = readText("src/std/tls.fsh");

// The std modules a program reaches by a Node specifier, as `node:os` or `os`, or by naming one
// as a global, each Fish source loaded like a file of the program.
// node:fs's Stats and descriptor calls, which fs exports and fs/promises' FileHandle runs on.
const SMTP_MIME_RAW = readText("src/std/modules/smtp-mime.fsh");
const SMTP_MIME_MARKER = 'from "std:fs";';
const SMTP_MIME_AT = SMTP_MIME_RAW.indexOf(SMTP_MIME_MARKER);
const SMTP_MIME = (
  SMTP_MIME_AT >= 0
    ? SMTP_MIME_RAW.slice(SMTP_MIME_AT + (SMTP_MIME_MARKER.length as i64))
    : SMTP_MIME_RAW
).replaceAll("export function ", "function ");
const FILES = readText("src/std/files.fsh");
const FS_PROMISES_OPS_RAW = readText("src/std/modules/fs-promises-ops.fsh");
const FS_PROMISES_OPS_MARKER = 'from "std:os";';
const FS_PROMISES_OPS_AT = FS_PROMISES_OPS_RAW.indexOf(FS_PROMISES_OPS_MARKER);
const FS_PROMISES_OPS =
  FS_PROMISES_OPS_AT >= 0
    ? FS_PROMISES_OPS_RAW.slice(
        FS_PROMISES_OPS_AT + (FS_PROMISES_OPS_MARKER.length as i64),
      )
    : FS_PROMISES_OPS_RAW;
const FS_STREAMS_RAW = readText("src/std/modules/fs-streams.fsh");
const FS_STREAMS_MARKER = 'from "std:path";';
const FS_STREAMS_AT = FS_STREAMS_RAW.indexOf(FS_STREAMS_MARKER);
const FS_STREAMS =
  FS_STREAMS_AT >= 0
    ? FS_STREAMS_RAW.slice(FS_STREAMS_AT + (FS_STREAMS_MARKER.length as i64))
    : FS_STREAMS_RAW;
const FS_CALLBACKS_RAW = readText("src/std/modules/fs-callbacks.fsh");
const FS_CALLBACKS_MARKER = 'from "std:os";';
const FS_CALLBACKS_AT = FS_CALLBACKS_RAW.indexOf(FS_CALLBACKS_MARKER);
const FS_CALLBACKS =
  FS_CALLBACKS_AT >= 0
    ? FS_CALLBACKS_RAW.slice(
        FS_CALLBACKS_AT + (FS_CALLBACKS_MARKER.length as i64),
      )
    : FS_CALLBACKS_RAW;
const BUN_GLOB_RAW = readText("src/std/modules/bun-glob.fsh");
const BUN_GLOB_MARKER = 'from "std:path";';
const BUN_GLOB_AT = BUN_GLOB_RAW.indexOf(BUN_GLOB_MARKER);
const BUN_GLOB =
  BUN_GLOB_AT >= 0
    ? BUN_GLOB_RAW.slice(BUN_GLOB_AT + (BUN_GLOB_MARKER.length as i64))
    : BUN_GLOB_RAW;

// std:crypto's hashing, HMAC, random and UUID functions; the ciphers, signing keys and key
// derivation after them call OpenSSL, and the loader keeps them out of a program naming none of
// CRYPTO_OPENSSL_NAMES, as a build links OpenSSL whenever its IR calls them.
const SQLITE_REPLICATE_RAW = readText("src/std/modules/sqlite-replicate.fsh");
const SQLITE_REPLICATE_MARKER = 'from "std:sqlite";';
const SQLITE_REPLICATE_AT = SQLITE_REPLICATE_RAW.indexOf(
  SQLITE_REPLICATE_MARKER,
);
const SQLITE_REPLICATE =
  SQLITE_REPLICATE_AT >= 0
    ? SQLITE_REPLICATE_RAW.slice(
        SQLITE_REPLICATE_AT + (SQLITE_REPLICATE_MARKER.length as i64),
      )
    : SQLITE_REPLICATE_RAW;

function stripAfter(raw: string, marker: string): string {
  const at = raw.indexOf(marker);
  return at >= 0 ? raw.slice(at + (marker.length as i64)) : raw;
}

const CRYPTO_FISH_HASH = readText("src/std/modules/crypto/hash.fsh");
const CRYPTO_FISH_AEAD = stripAfter(
  readText("src/std/modules/crypto/aead.fsh"),
  'from "./hash.fsh";',
);
const CRYPTO_FISH_CURVE25519 = stripAfter(
  readText("src/std/modules/crypto/curve25519.fsh"),
  'from "./hash.fsh";',
);
const CRYPTO_FISH_P256 = stripAfter(
  readText("src/std/modules/crypto/p256.fsh"),
  'from "./hash.fsh";',
);
const CRYPTO_FISH_RSA = stripAfter(
  readText("src/std/modules/crypto/rsa.fsh"),
  'from "./hash.fsh";',
);
const CRYPTO_FISH =
  CRYPTO_FISH_HASH +
  "\n" +
  CRYPTO_FISH_AEAD +
  "\n" +
  CRYPTO_FISH_CURVE25519 +
  "\n" +
  CRYPTO_FISH_P256 +
  "\n" +
  CRYPTO_FISH_RSA;

export const CRYPTO =
  readText("src/std/modules/crypto.fsh") + "\n" + CRYPTO_FISH;
const CRYPTO_OPENSSL_RAW = readText("src/std/modules/crypto-openssl.fsh");
const CRYPTO_OPENSSL_MARKER = 'from "./crypto.fsh";';
const CRYPTO_OPENSSL_AT = CRYPTO_OPENSSL_RAW.indexOf(CRYPTO_OPENSSL_MARKER);
const CRYPTO_OPENSSL =
  CRYPTO_OPENSSL_AT >= 0
    ? CRYPTO_OPENSSL_RAW.slice(
        CRYPTO_OPENSSL_AT + (CRYPTO_OPENSSL_MARKER.length as i64),
      )
    : CRYPTO_OPENSSL_RAW;
const CRYPTO_SUBTLE_RAW = readText("src/std/modules/crypto-subtle.fsh");
const CRYPTO_SUBTLE_MARKER = 'from "./crypto-openssl.fsh";';
const CRYPTO_SUBTLE_AT = CRYPTO_SUBTLE_RAW.indexOf(CRYPTO_SUBTLE_MARKER);
const CRYPTO_SUBTLE =
  CRYPTO_SUBTLE_AT >= 0
    ? CRYPTO_SUBTLE_RAW.slice(
        CRYPTO_SUBTLE_AT + (CRYPTO_SUBTLE_MARKER.length as i64),
      )
    : CRYPTO_SUBTLE_RAW;
export const CRYPTO_OPENSSL_NAMES = new Set<string>([
  "AeadAlgorithm",
  "DecryptError",
  "encrypt",
  "decrypt",
  "CipherGCM",
  "DecipherGCM",
  "createCipheriv",
  "createDecipheriv",
  "KeyType",
  "JsonWebKey",
  "KeyError",
  "KeyObject",
  "generateKeyPair",
  "generateKeyPairSync",
  "createPrivateKey",
  "createPublicKey",
  "sign",
  "verify",
  "Sign",
  "Verify",
  "createSign",
  "createVerify",
  "KdfDigest",
  "pbkdf2",
  "pbkdf2Sync",
  "hkdf",
  "hkdfSync",
  "KeyUsage",
  "KeyFormat",
  "SubtleKeyType",
  "SubtleHashAlgorithm",
  "SubtleKeyAlgorithm",
  "SubtleJsonWebKey",
  "AesGcmParams",
  "SubtleAlgorithmParam",
  "SubtleDeriveParams",
  "SubtleError",
  "CryptoKey",
  "CryptoKeyPair",
  "SubtleCrypto",
  "subtle",
  "WebCrypto",
  "webcrypto",
]);

const PUNYCODE_MOD_RAW = readText("src/std/modules/punycode.fsh");
const PUNYCODE_MOD_MARKER = 'from "../punycode-core.fsh";';
const PUNYCODE_MOD_AT = PUNYCODE_MOD_RAW.indexOf(PUNYCODE_MOD_MARKER);
const PUNYCODE_MOD =
  PUNYCODE_MOD_AT >= 0
    ? PUNYCODE_MOD_RAW.slice(
        PUNYCODE_MOD_AT + (PUNYCODE_MOD_MARKER.length as i64),
      )
    : PUNYCODE_MOD_RAW;

// The RFC 7932 static dictionary embedded at comptime for the pure-Fish Brotli decoder.
export const BROTLI_DICT = readBytes("src/std/brotli-dict.bin");

const ZLIB_FISH = readText("src/std/modules/zlib_fish.fsh").replaceAll(
  "export ",
  "",
);

const BROTLI_DECODE = readText("src/std/modules/brotli_decode.fsh").replaceAll(
  "export ",
  "",
);

const BUN_PASSWORD_RAW = readText("src/std/modules/bun-password.fsh");
const LLM = readText("src/std/modules/llm.fsh");
const FLAGS = readText("src/std/modules/flags.fsh");
const QR = readText("src/std/modules/qr.fsh");
const CHART = readText("src/std/modules/chart.fsh");
const BUN_PASSWORD_MARKER = 'from "std:crypto";';
const BUN_PASSWORD_AT = BUN_PASSWORD_RAW.indexOf(BUN_PASSWORD_MARKER);
const BUN_PASSWORD =
  BUN_PASSWORD_AT >= 0
    ? BUN_PASSWORD_RAW.slice(
        BUN_PASSWORD_AT + (BUN_PASSWORD_MARKER.length as i64),
      )
    : BUN_PASSWORD_RAW;

export const STD_MODULES: Record<string, string> = {
  // Pure-Fish distributed actors over local channel mailboxes or framed TCP connections, imported as std:actors.
  actors: readText("src/std/modules/actors.fsh"),
  // A microcontroller's peripherals, imported as std:mcu.
  mcu: readText("src/std/modules/mcu.fsh"),
  // GPU kernels: typed device buffers, thread/block/grid intrinsics, and CPU fallback launchers.
  gpu: readText("src/std/modules/gpu.fsh"),
  grpc: readText("src/std/modules/grpc.fsh"),
  // GraphQL over @objectType classes, imported as std:graphql: the document parser, validation,
  // DataLoader, execution, introspection, the graphql-ws protocol, then the macro, Schema and its
  // HTTP handler.
  graphql:
    readText("src/std/modules/graphql-parse.fsh") +
    readText("src/std/modules/graphql-validate.fsh") +
    readText("src/std/modules/graphql-loader.fsh") +
    readText("src/std/modules/graphql-execute.fsh") +
    readText("src/std/modules/graphql-introspect.fsh") +
    readText("src/std/modules/graphql-ws.fsh") +
    readText("src/std/modules/graphql.fsh"),
  query: readText("src/std/modules/query.fsh"),
  s3: readText("src/std/modules/s3.fsh"),
  // What a build is for, made per build from its target, release mode and flags by the loader.
  build: "",
  // The typed Messages catalog, made per program by the loader from the locale files fish.toml
  // names under [i18n].
  i18n: "",
  // Node's assert, its ok, comparisons and throws, whose calls the checker turns into the global
  // assert's meaning, so they panic where they are made.
  assert: readText("src/std/modules/assert.fsh"),
  // Rust's std::mem: take, replace and swap, which move values through the places they lend.
  mem: readText("src/std/modules/mem.fsh"),
  // Buffer is a global the checker knows, which an import of it from here names.
  buffer: readText("src/std/modules/buffer.fsh"),
  os: readText("src/std/modules/os.fsh"),
  // Web Crypto's random functions, and Node's randomBytes, from the OS's secure random source. A
  // u8[] stands in for Uint8Array.
  crypto: CRYPTO + CRYPTO_OPENSSL + CRYPTO_SUBTLE,
  // The checker gives these their meaning, as each takes values of any type; a rest parameter
  // keeps them from being used as values.
  util: readText("src/std/modules/util.fsh"),
  // A port of Node's path.posix for the functions Fish has, and its path.win32 as `win32`.
  path:
    readText("src/std/modules/path.fsh") +
    readText("src/std/modules/path-win32.fsh"),
  // Files read and written on the runtime's blocking pool. A call naming an encoding, as
  // readFile(path, "utf8"), is linked to readFileText, which gives a string.
  "fs/promises":
    readText("src/std/modules/fs-promises.fsh") +
    FILES.replaceAll("export ", "") +
    readText("src/std/modules/fs-promises-end.fsh") +
    FS_PROMISES_OPS,
  fs:
    readText("src/std/modules/fs.fsh") +
    FILES +
    readText("src/std/modules/fs-end.fsh") +
    FS_STREAMS +
    FS_CALLBACKS,
  // Host names looked up on the blocking pool and DNS record queries over UDP with TCP fallback,
  // as node:dns and node:dns/promises. A lookup call naming all: true is linked to lookupAll.
  dns: readText("src/std/modules/dns.fsh"),
  "dns/promises": readText("src/std/modules/dns-promises.fsh"),
  // Whole-buffer compression and decompression: DEFLATE/zlib/gzip and Brotli decoding run in
  // pure Fish, while zstd and Brotli compression call the system libraries, which link into a
  // program only when it calls them.
  zlib:
    ZLIB_FISH +
    "\n" +
    BROTLI_DECODE +
    "\n" +
    readText("src/std/modules/zlib.fsh"),
  // Response compression for a Router, imported as std:compress: br, gzip or deflate as a
  // request's Accept-Encoding prefers, over the system zlib and libbrotli.
  compress: readText("src/std/modules/compress.fsh"),
  // CORS for a Router, imported as std:cors, as Hono's cors middleware.
  cors: readText("src/std/modules/cors.fsh"),
  // Request logging for a Router, imported as std:logger, as Hono's logger middleware.
  logger: readText("src/std/modules/logger.fsh"),
  // Rate limiting for a Router, imported as std:ratelimit: token buckets per key in process memory.
  ratelimit: readText("src/std/modules/ratelimit.fsh"),
  // An in-process cache, imported as std:cache: LRU eviction, TTLs and one load per missing key.
  cache: readText("src/std/modules/cache.fsh"),
  // Response caching for a Router, imported as std:httpcache: a shared HTTP cache in process memory
  // honouring Cache-Control and Vary, one route run per URL however many miss it together.
  httpcache: readText("src/std/modules/httpcache.fsh"),
  // A generic pool of reusable values, connections chiefly, imported as std:pool: a factory's
  // create and validate, at most max out at once, an idle timeout, and guards that return values
  // when dropped.
  pool: readText("src/std/modules/pool.fsh"),
  // Buffered reads and writes over any byte stream, imported as std:io: Reader and Writer, BufReader
  // and BufWriter, and adapters for sockets, files and web streams.
  io: readText("src/std/modules/io.fsh"),
  // Idempotency keys for a Router, imported as std:idempotency: first responses stored in process
  // memory and replayed.
  idempotency: readText("src/std/modules/idempotency.fsh"),
  // node:events's EventEmitter typed by an event map, with sync and async listeners.
  events: readText("src/std/modules/events.fsh"),
  // node:http's createServer, its requests answered by serve.
  http: readText("src/std/modules/http.fsh"),
  // node:https's createServer, request, and get over tls.listen, serve, and HTTPS fetch.
  https: readText("src/std/modules/https.fsh"),
  // node:http2's connect, createServer and createSecureServer over std's HTTP/2.
  http2: readText("src/std/modules/http2.fsh"),
  // An Express-compatible HTTP layer on Router and serve, imported as "express" or std:express.
  express: readText("src/std/modules/express.fsh"),
  // node:timers/promises: setTimeout and setInterval as a promise and an async iterator over sleep.
  "timers/promises": readText("src/std/modules/timers-promises.fsh"),
  // Request deadlines for a Router, imported as std:timeout: the request's signal aborted and 503 answered.
  timeout: readText("src/std/modules/timeout.fsh"),
  // Fault injection for a Router, imported as std:faults: latency, errors and dropped connections
  // per route and percentage, from a seeded Random, only while FISH_FAULTS is set.
  faults: readText("src/std/modules/faults.fsh"),
  // fetch's record and replay for tests, imported as std:cassette: exchanges recorded once into a
  // JSON file and replayed offline, with secrets scrubbed.
  cassette: readText("src/std/modules/cassette.fsh"),
  // Helpers around futures, imported as std:async: withTimeout, mapConcurrent, debounce,
  // throttle, Singleflight, DataLoader, retry and circuitBreaker.
  async: readText("src/std/modules/async.fsh"),
  // ETags for a Router's dynamic responses, imported as std:etag: body hashes, and 304 for a match.
  etag: readText("src/std/modules/etag.fsh"),
  // RFC 9457 problem details for a Router's errors, imported as std:problem.
  problem: readText("src/std/modules/problem.fsh"),
  // Zod's schemas as Fish types, imported as "zod" or std:zod: `ZodType` and `ZodInfer`, which
  // src/zod.fsh lowers a file's `z` schemas to.
  zod: readText("src/std/modules/zod.fsh"),
  // Webhook signatures checked, imported as std:webhook: HMACs compared in constant time, per provider;
  // and webhooks sent, signed as Standard Webhooks signs them, retried and recorded.
  webhook: readText("src/std/modules/webhook.fsh"),
  // Email sent over SMTP, imported as std:smtp: Nodemailer's createTransport and sendMail, with
  // STARTTLS or TLS from the start, and AUTH PLAIN or LOGIN.
  smtp: readText("src/std/modules/smtp.fsh") + "\n" + SMTP_MIME,
  // Fixed-point decimals for money, imported as std:decimal: an i128 mantissa and a scale of 0 to 28.
  decimal: readText("src/std/modules/decimal.fsh"),
  // Seeded, explicitly insecure random numbers, imported as std:random: SplitMix64, the same
  // sequence for a seed everywhere.
  random: readText("src/std/modules/random.fsh"),
  // Integer and float math beyond Math, imported as std:math: bit operations through LLVM's
  // intrinsics, integer math, statistics on number arrays, float comparison and formatNumber.
  math: readText("src/std/modules/math.fsh"),
  // base32 (RFC 4648 and Crockford) and base58 text of bytes and back, imported as std:encoding.
  encoding: readText("src/std/modules/encoding.fsh"),
  // Text utilities, imported as std:text: international domain names, slugs, HTML escaping,
  // string distance, wrapping and case conversion.
  text: readText("src/std/modules/text.fsh") + readText("src/std/entities.fsh"),
  // Line-based diffing, imported as std:diff: structured line edits, hunks and unified diffs.
  diff: readText("src/std/modules/diff.fsh"),
  // ULIDs, imported as std:ulid: Crockford base32 IDs that sort by when they were made.
  ulid: readText("src/std/modules/ulid.fsh"),
  // Secret<T>, a value that prints as [redacted] and is read only through expose(), as std:secret.
  secret: readText("src/std/modules/secret.fsh"),
  // Hardware crypto intrinsics (AES, carry-less multiply, SHA-256) and constant-time primitives.
  crypto_intrinsics: readText("src/std/modules/crypto_intrinsics.fsh"),
  // Pure-Fish constant-time cryptographic primitives (hashes, AEAD, X25519, Ed25519, P-256, RSA).
  crypto_fish: CRYPTO_FISH,
  // Dates written by a pattern, imported as std:date: date-fns's format and its Unicode tokens.
  date: readText("src/std/modules/date.fsh"),
  // CRDTs, imported as std:crdt: counters, a last-writer-wins map and RGA text that converge
  // however replicas merge, each giving its state as a plain value to send.
  crdt: readText("src/std/modules/crdt.fsh"),
  // CSV as RFC 4180 writes it, imported as std:csv: typed rows by the header's names, writing, and
  // a reader fed line by line.
  csv: readText("src/std/modules/csv.fsh"),
  // TOML 1.0 read into a typed object, imported as std:toml: fishc's own parser, then the reader.
  toml: readText("src/toml.fsh") + readText("src/std/modules/toml.fsh"),
  // YAML 1.2 read into a typed value and written back, imported as std:yaml: fishc's own parser,
  // then the typed reader and block-style writer.
  yaml: readText("src/yaml.fsh") + "\n" + readText("src/std/modules/yaml.fsh"),
  // Ownership annotations on C declarations, imported as std:ffi: @frees(fn) on a C type, @owns and
  // @borrows on declared functions and their parameters, giving safe wrappers that free on drop.
  ffi: readText("src/std/modules/ffi.fsh"),
  // JSX email components rendered to mail clients' HTML and plain text, imported as std:email.
  email: readText("src/std/modules/email.fsh"),
  // PEG grammars compiled while compiling into typed parsers, imported as std:peg: @grammar(text).
  peg: readText("src/std/modules/peg.fsh"),
  // XML 1.0, imported as std:xml: a streaming parser giving events, DTDs refused unless allowed
  // and never expanded, and a builder escaping text and attribute values.
  xml: readText("src/std/modules/xml.fsh"),
  // Excel workbooks (.xlsx) over std:zip and std:xml, imported as std:xlsx.
  xlsx: readText("src/std/modules/xlsx.fsh"),
  // Columnar data frames with SIMD aggregations, relational operations, CSV, JSONL, and Parquet,
  // imported as std:frame.
  frame: readText("src/std/modules/frame.fsh"),
  // CommonMark rendered to HTML, imported as std:markdown: raw HTML in the input escaped unless
  // allowed.
  markdown:
    readText("src/std/modules/markdown.fsh") + readText("src/std/entities.fsh"),
  // Static sites, imported as std:site: Markdown pages rendered through a JSX layout, as
  // `fishc site` builds and serves them.
  site: readText("src/std/modules/site.fsh"),
  // HTML kept to an allowlist of tags and attributes, imported as std:sanitize, as npm's
  // sanitize-html keeps it.
  sanitize:
    readText("src/std/modules/sanitize.fsh") + readText("src/std/entities.fsh"),
  // Sessions for a Router, imported as std:session: req.session over a signed cookie, kept in
  // process memory, Redis, any std:db Database (SQLite/Postgres), or a custom SessionStore.
  session:
    readText("src/std/modules/session-store.fsh") +
    "\n" +
    readText("src/std/modules/session.fsh"),
  // CSRF protection for a Router, imported as std:csrf: a token in the session, checked on unsafe
  // methods, bearer-token requests exempt.
  csrf: readText("src/std/modules/csrf.fsh"),
  // Security headers for a Router, imported as std:security: helmet's HSTS, nosniff,
  // Referrer-Policy and frame options, and an opt-in Content-Security-Policy.
  security: readText("src/std/modules/security.fsh"),
  child_process:
    readText("src/std/modules/child_process-stop.fsh") +
    "\n" +
    readText("src/std/modules/child_process.fsh") +
    "\n" +
    readText("src/std/modules/child_process-exec.fsh"),
  // Pseudo-terminals on macOS and Linux, imported as std:pty.
  pty: readText("src/std/modules/pty.fsh"),
  // Node's AsyncLocalStorage and AsyncResource, over the runtime's per-task contexts.
  async_hooks: readText("src/std/modules/async_hooks.fsh"),
  // Node's perf_hooks: performance, PerformanceObserver, createHistogram and monitorEventLoopDelay.
  perf_hooks: readText("src/std/modules/perf_hooks.fsh"),
  // Node's diagnostics_channel: Channel, subscribe, unsubscribe, hasSubscribers and TracingChannel.
  diagnostics_channel: readText("src/std/modules/diagnostics_channel.fsh"),
  // Fish code run in a child process with a typed channel to it, imported as std:worker.
  worker: readText("src/std/modules/worker.fsh"),
  // Node's node:worker_threads over process-isolated workers and Unix-socket JSON channels.
  worker_threads: readText("src/std/modules/worker_threads.fsh"),
  // TLS client streams as a global module: tls.connect gives a TcpStream whose bytes are
  // encrypted, once the handshake has verified the server's certificate.
  tls: readText("src/std/modules/tls.fsh"),
  // Pure-Fish TLS 1.3 (RFC 8446) client and server, X.509 DER chain verification, ALPN, and PSK
  // session resumption over std:crypto_fish, imported as std:tls13.
  tls13: readText("src/std/modules/tls13.fsh"),
  // Automatic HTTPS certificates via ACME v2 (RFC 8555 / RFC 8737), imported as std:acme.
  acme: readText("src/std/modules/acme.fsh"),
  // Postgres over its wire protocol: a pool of connections, statements with parameters sent apart from
  // their text, and rows read by column name into a type.
  postgres: readText("src/std/modules/postgres.fsh"),
  // MySQL over its wire protocol, imported as std:mysql: a pool of connections, prepared statements
  // whose values travel in binary apart from their text, and rows read by column name into a type.
  mysql: readText("src/std/modules/mysql.fsh"),
  // Redis over RESP2, as node-redis's createClient shapes it: commands on a pool of connections,
  // and publish and subscribe.
  // JSON Web Tokens and password hashes over OpenSSL, whose calls live in the TLS half of the
  // runtime: signJwt, verifyJwt, hashPassword and verifyPassword, with sync forms of the last two.
  auth: readText("src/std/modules/auth.fsh"),
  redis: readText("src/std/modules/redis.fsh"),
  // Kafka over its binary protocol, as kafkajs shapes it: producers batching per partition, and
  // consumer groups committing offsets, read with for await.
  kafka: readText("src/std/modules/kafka.fsh"),
  // NATS over its text protocol, as nats.js shapes it: publish, subscribe with queue groups, and
  // request and reply through one inbox subscription.
  nats: readText("src/std/modules/nats.fsh"),
  // MQTT 3.1.1 and 5 over TCP or WebSockets, as mqtt.js's async API shapes it: QoS 0 and 1,
  // retained messages, and every subscription's messages read with for await.
  mqtt: readText("src/std/modules/mqtt.fsh"),
  // MongoDB over OP_MSG, as the Node driver shapes it: collections typed through each document's
  // JSON form, cursors read batch by batch, a pool of connections and SCRAM-SHA-256.
  mongodb: readText("src/std/modules/mongodb.fsh"),
  // AMQP 0-9-1 for RabbitMQ, as amqplib shapes it: channels over one connection, queues and
  // exchanges declared, messages published, consumed and acknowledged.
  amqp: readText("src/std/modules/amqp.fsh"),
  // SQLite through the system's library, which links into a program only when it imports this:
  // statements with parameters bound apart from their text, and rows read by column name into a
  // type, as the postgres module reads them.
  sqlite: readText("src/std/modules/sqlite.fsh") + "\n" + SQLITE_REPLICATE,
  // A database whichever of std's drivers it is, imported as std:db: an interface std:postgres's
  // and std:mysql's Pool and std:sqlite's Database implement, and query, execute and exec over it.
  db: readText("src/std/modules/db.fsh"),
  // Numbered SQL files applied once in order, imported as std:migrations: read from a directory
  // at run time, or embedded with std:comptime's readText; Pool.migrate and Database.migrate
  // apply them.
  migrations: readText("src/std/modules/migrations.fsh"),
  // A job queue's shared types, imported as std:jobs: PostgresQueue (std:postgres) and SqliteQueue
  // (std:sqlite) keep its jobs in the table fish_jobs, with retries and dead letters.
  jobs: readText("src/std/modules/jobs.fsh"),
  // Tar archives, read an entry at a time and written from files, imported as std:tar.
  tar: readText("src/std/modules/tar.fsh"),
  // Zip archives, read through their central directory and written deflated, as std:zip.
  zip: readText("src/std/modules/zip.fsh"),
  // Spans in a program's own code, imported as std:trace. Their state is std's own, which serve
  // shares, so what is here only wraps it.
  // Files of the package read while compiling, imported as std:comptime. fish.toml lists which,
  // as globs under [comptime] reads; and what a type is, as data. Comptime runs these, and a
  // program running one panics.
  comptime: readText("src/std/modules/comptime.fsh"),
  // Structured logging, imported as std:log: each entry one JSON line on stderr.
  // @durable functions' runs: what an await gave, recorded as JSON as each one ends, so a run
  // given its id again after a crash or a deploy replays what it recorded and carries on from
  // the first await it hadn't finished. The fishc lowering of a @durable function calls the
  // __ methods of Durable.
  durable: readText("src/std/modules/durable.fsh"),
  log: readText("src/std/modules/log.fsh"),
  // Typed configuration from the environment and a .env file, imported as std:env.
  env: readText("src/std/modules/env.fsh"),
  // Local feature flags with user targeting, SHA-256 percentage rollouts and live reload, imported as std:flags.
  flags: FLAGS,
  // Prometheus counters, gauges and histograms, imported as std:metrics, over METRICS's state.
  metrics: readText("src/std/modules/metrics.fsh"),
  trace: readText("src/std/modules/trace.fsh"),
  // Error reports to a Sentry-compatible endpoint, as @sentry/node's init, captureException and
  // captureMessage, imported as std:sentry.
  sentry: readText("src/std/modules/sentry.fsh"),
  // CPU and heap profiles served in pprof's format by a --profile or --heap-profile build, behind
  // FISH_PPROF_TOKEN, imported as std:pprof.
  pprof: readText("src/std/modules/pprof.fsh"),
  // Liveness and readiness endpoints with per-check timeouts, readiness failing while serve
  // drains, imported as std:health.
  health: readText("src/std/modules/health.fsh"),
  // Data structures beyond Array, Map and Set, imported as std:collections.
  collections: readText("src/std/modules/collections.fsh"),
  // Prompts and the terminal for command-line programs, imported as std:cli.
  cli: readText("src/std/modules/cli.fsh"),
  // systemd's notify protocol and watchdog, imported as std:systemd; socket activation is in bind.
  systemd: readText("src/std/modules/systemd.fsh"),
  // Raw TCP servers with serve's connection limits and shutdown, and IP address types, imported as
  // std:net or, for code ported from Node, node:net.
  net: readText("src/std/modules/net.fsh"),
  // node:dgram's createSocket and Socket over UdpSocket, with bind, send, connect and async reads.
  dgram: readText("src/std/modules/dgram.fsh"),
  // JSON-RPC 2.0 servers with typed methods, over HTTP, WebSocket or standard input and output,
  // and clients over HTTP or WebSocket, imported as std:jsonrpc.
  jsonrpc: readText("src/std/modules/jsonrpc.fsh"),
  // Model Context Protocol servers whose tools' JSON Schemas are written from their argument and
  // result types, over standard input and output or Streamable HTTP, imported as std:mcp.
  mcp: readText("src/std/modules/mcp.fsh"),
  // Typed LLM provider client (OpenAI-compatible and Anthropic) with structured output, SSE
  // streaming, and tool schemas derived from Fish types, imported as std:llm.
  llm: LLM,
  // An OAuth 2.0 authorization code client with PKCE, and OpenID Connect, imported as std:oauth.
  oauth: readText("src/std/modules/oauth.fsh"),
  // A GitHub App client with RS256 App JWTs, cached installation tokens, typed requests, rate-limit
  // handling and Link-header pagination, imported as std:github.
  github: readText("src/std/modules/github.fsh"),
  // WebAuthn passkeys verified on the server, with 'none' attestation, imported as std:webauthn.
  webauthn: readText("src/std/modules/webauthn.fsh"),
  // Files mapped into memory read-only, imported as std:mmap.
  mmap: readText("src/std/modules/mmap.fsh"),
  // A durable key-value store in one file, imported as std:kv: a B-tree of pages, changed in
  // transactions a write-ahead log keeps whole across a crash.
  kv: readText("src/std/modules/kv.fsh"),
  // A pure-Fish durable page-based B-tree with SQLite-format write-ahead log and read-only
  // SQLite3 database and WAL reader, imported as std:embedded_store.
  embedded_store: readText("src/std/modules/embedded_store.fsh"),
  // A pure-Fish SQLite-compatible embedded relational database engine supporting the SQLite 3
  // binary file format and core SQLite SQL dialect, imported as std:sqlite_fish.
  sqlite_fish: readText("src/std/modules/sqlite_fish.fsh"),
  // Full-text search, imported as std:search: an inverted index ranked by BM25, changed a document
  // at a time, in memory or kept in a std:kv store.
  search: readText("src/std/modules/search.fsh"),
  // Plural rules, imported as std:intl: CLDR's cardinal and ordinal category of a number in every
  // locale, the rules generated by scripts/plurals.fsh.
  intl:
    readText("src/std/modules/intl.fsh") +
    readText("src/std/modules/plurals.fsh"),
  // expect(value).toMatchSnapshot(), comparing with the snapshots fishc test keeps, imported as
  // std:test.
  test: readText("src/std/modules/test.fsh"),
  // testClient(router), sending requests to a Router in process through its handle, imported as
  // std:testclient; a module of its own so std:test's users don't get the HTTP server.
  testclient: readText("src/std/modules/testclient.fsh"),
  // Load tests as k6 runs them, imported as std:load and driven by `fishc load`: virtual users,
  // ramping stages, checks and iteration latency by percentile.
  load: readText("src/std/modules/load.fsh"),
  // Images, imported as std:image: JPEG, PNG and WebP decoded to RGBA and encoded from it over the
  // system's libjpeg-turbo, libpng and libwebp, which link in only when a program calls these, with
  // resizing and cropping.
  image: readText("src/std/modules/image.fsh"),
  // QR Code Model 2 encoder rendering to SVG, PNG (via std:image) or terminal half-block lines,
  // imported as std:qr.
  qr: QR,
  // Simple line, bar, area, and scatter charts rendered to accessible SVG, Html, or PNG, imported
  // as std:chart.
  chart: CHART,
  // WebAssembly plugins, imported as std:wasm: core modules loaded into the vendored WAMR
  // interpreter, their exports called with i32, i64, f32 and f64 values under a memory cap and a
  // per-call fuel bound.
  wasm: readText("src/std/modules/wasm.fsh"),
  // Embeddable sandboxed Fish script interpreter, imported as std:interp: runs user scripts with
  // step, memory and call-depth limits, and zero host I/O unless explicitly exposed.
  interp: readText("src/std/modules/interp.fsh"),
  // Throwaway Postgres, Redis and other containers started for a test's scope, torn down when
  // dropped or when the process is gone, imported as std:services.
  services: readText("src/std/modules/services.fsh"),
  // Thin, typed wrapper over the local git CLI using NUL-delimited machine formats, imported as std:git.
  git: readText("src/std/modules/git.fsh"),
  // proxyTo(target, options), a handler forwarding requests to one or more services, and
  // shadowTo(router, url, report), imported as std:proxy.
  proxy:
    readText("src/std/modules/proxy-pool.fsh") +
    "\n" +
    readText("src/std/modules/proxy.fsh"),
  // Signed single-binary self-updater, imported as std:updater: manifest checking, Ed25519
  // signature verification and atomic replacement of process.execPath.
  updater: readText("src/std/modules/updater.fsh"),
  // Admin UI derived from table types, imported as std:admin: list, create, edit and delete
  // pages over any std:db Database, gated by auth, roles and CSRF tokens.
  admin: readText("src/std/modules/admin.fsh"),
  // Live snapshot of active async tasks, imported as std:inspect.
  inspect: readText("src/std/modules/inspect.fsh"),
  // Stable compiler API types for reading Fish programs, imported as std:compiler.
  compiler: readText("src/std/modules/compiler.fsh"),
  // Deterministic simulation controls, imported as std:sim. Active when FISH_SIM_SEED is set.
  sim: readText("src/std/modules/sim.fsh"),
  // Pure-Fish bounded exhaustive interleaving model checker, imported as std:interleave.
  interleave: readText("src/std/modules/interleave.fsh"),
  // Standard input as a global module, stdin.lines() and the rest, reading through readLine's
  // buffer so readers can be mixed.
  stdin: readText("src/std/modules/stdin.fsh"),
  // node:readline's createInterface over standard input, cursor control (clearLine,
  // clearScreenDown, cursorTo, moveCursor) and emitKeypressEvents over std:cli.
  readline: readText("src/std/modules/readline.fsh"),
  process: readText("src/std/modules/process.fsh"),
  // node:punycode's encode, decode, toASCII, toUnicode and ucs2 over the shared Punycode core.
  punycode: PUNYCODE_CORE + "\n" + PUNYCODE_MOD,
  // node:querystring's parse and stringify, with Node's escaping and its custom separators.
  querystring: readText("src/std/modules/querystring.fsh"),
  // node:string_decoder's StringDecoder for chunked UTF-8, UTF-16LE, base64, hex, latin1 and ascii.
  string_decoder: readText("src/std/modules/string_decoder.fsh"),
  // node:url's file URL, domain and legacy parse/format/resolve functions. URL and URLSearchParams are globals.
  url: readText("src/std/modules/url.fsh"),
  // node:tty's isatty, WriteStream and ReadStream, over the runtime's isatty and terminal size.
  tty: readText("src/std/modules/tty.fsh"),
  // Bun's global, as the subset this module documents: file, stdin, write, env, argv, sleep,
  // sleepSync, which, spawn, spawnSync, serve, version, hash's crc32, xxHash32 and xxHash64,
  // CryptoHasher over SHA-1, SHA-256, SHA-384 and SHA-512, Glob, and password (argon2id and
  // bcrypt), each as Bun 1.4.3 gives it for the shapes here. Bun.build isn't here. spawnSync's
  // stdout and stderr are u8[], empty when not piped, where Bun gives a Buffer, or undefined.
  Bun:
    readText("src/std/modules/bun.fsh") + "\n" + BUN_GLOB + "\n" + BUN_PASSWORD,
  // Bun's synchronous SQLite API over std:sqlite's binding, reached only as bun:sqlite.
  "bun:sqlite": readText("src/std/modules/bun-sqlite.fsh"),
};

// Members of a std module read as values, each through a function of its: `argv` as
// `process.argv`, called with nothing, and `env` as a table, `process.env.HOME` and
// `process.env[name]` calling it with the key.
export const STD_VALUES: Record<string, Record<string, "value" | "table">> = {
  process: {
    argv: "value",
    env: "table",
    exitCode: "value",
    shutdown: "value",
    platform: "value",
    arch: "value",
    build: "value",
    execPath: "value",
    pid: "value",
    ppid: "value",
    stdin: "value",
    stdout: "value",
    stderr: "value",
  },
  Bun: { argv: "value", env: "table", stdin: "value", version: "value" },
  os: { constants: "value" },
  worker_threads: {
    isMainThread: "value",
    threadId: "value",
    workerData: "value",
    parentPort: "value",
    SHARE_ENV: "value",
  },
};

// The compiler's own tests run JS through this module, which no program may import: Fish has no
// way to run JS source, only packages.
export const ENGINE_HOOK = readText("src/std/engine-hook.fsh");

// Std's modules that have no Node name: only `std:` reaches them, so npm keeps the bare ones.
export const STD_ONLY = new Set<string>([
  "tar",
  "zip",
  "trace",
  "inspect",
  "compiler",
  "sim",
  "grpc",
  "redis",
  "auth",
  "build",
  "compress",
  "cors",
  "logger",
  "ratelimit",
  "cache",
  "httpcache",
  "pool",
  "io",
  "idempotency",
  "timeout",
  "etag",
  "problem",
  "zod",
  "express",
  "webhook",
  "smtp",
  "session",
  "csrf",
  "security",
  "decimal",
  "random",
  "ulid",
  "date",
  "csv",
  "toml",
  "yaml",
  "xml",
  "xlsx",
  "frame",
  "markdown",
  "sanitize",
  "query",
  "s3",
  "log",
  "env",
  "flags",
  "metrics",
  "durable",
  "mcu",
  "gpu",
  "comptime",
  "mmap",
  "mem",
  "systemd",
  "test",
  "migrations",
  "testclient",
  "jobs",
  "collections",
  "jsonrpc",
  "mcp",
  "llm",
  "oauth",
  "github",
  "cli",
  "webauthn",
  "math",
  "secret",
  "crypto_intrinsics",
  "crypto_fish",
  "tls13",
  "pprof",
  "sentry",
  "health",
  "async",
  "encoding",
  "text",
  "diff",
  "kafka",
  "nats",
  "mqtt",
  "mongodb",
  "amqp",
  "mysql",
  "db",
  "services",
  "git",
  "peg",
  "ffi",
  "email",
  "proxy",
  "graphql",
  "faults",
  "site",
  "kv",
  "embedded_store",
  "sqlite_fish",
  "cassette",
  "crdt",
  "load",
  "image",
  "qr",
  "chart",
  "search",
  "intl",
  "i18n",
  "wasm",
  "interp",
  "worker",
  "updater",
  "admin",
  "acme",
  "actors",
  "interleave",
]);

// Exports of a std module that Node's module of the same name lacks, as `<module>.<name>`: only
// the `std:` specifier imports them, so code written for Node can't come to lean on them.
export const STD_NAME_ONLY = new Set<string>(["child_process.which"]);

// The std module a specifier names, if any. `std:os` is the name; `node:os` and `os` name it too,
// for code ported from Node, as `bun` names Bun's module, `bun:sqlite` its SQLite one, and
// `bun:test` and `node:test` Fish's test module.
export function stdModule(specifier: string): string | undefined {
  if (specifier.startsWith("std:")) {
    const own = specifier.slice("std:".length as i64);
    return STD_MODULES[own] !== undefined && !bunOnly(own) ? own : undefined;
  }
  if (specifier.startsWith("node:bun:")) return undefined;
  if (specifier === "bun:test" || specifier === "node:test") return "test";
  if (specifier === "express") return "express";
  const bare = specifier.startsWith("node:")
    ? specifier.slice("node:".length as i64)
    : specifier;
  // "path/posix" is "path", which is POSIX's here; "assert/strict" is "assert", which is strict here.
  const name =
    bare === "path/posix"
      ? "path"
      : bare === "assert/strict"
        ? "assert"
        : bare === "bun"
          ? "Bun"
          : bare;
  return STD_MODULES[name] !== undefined && !STD_ONLY.has(name)
    ? name
    : undefined;
}

// Bun's modules, reached by Bun's names and never through `std:`.
export function bunOnly(name: string): boolean {
  return name === "Bun" || name.startsWith("bun:");
}

// The names `std:` reaches, as an error lists them.
export function stdModuleNames(): string[] {
  let names: string[] = [];
  for (const name of Object.keys(STD_MODULES))
    if (!bunOnly(name)) names.push(name);
  names.sort();
  return names;
}

// What awaiting a JS promise that rejects throws: the JS error's message, and what JS threw. It
// is in programs that use a package or name it, as holding a JsValue links the engine in.
const JS_ERROR = readText("src/std/js-error.fsh");

// The web streams API over async generators, in a program that names a stream or uses HTTP.
const STREAMS = readText("src/std/streams.fsh");
// CompressionStream, DecompressionStream, TextEncoderStream and TextDecoderStream, over the web
// streams, zlib's whole-buffer runs and TextDecoder, in a program that names one.
const TRANSFORM_NAMES = [
  "CompressionStream",
  "DecompressionStream",
  "TextEncoderStream",
  "TextDecoderStream",
  "CompressionFormat",
];
const TRANSFORMS = readText("src/std/transform-streams.fsh");
// The zlib runtime's whole-buffer run, which fetch's decoding and the compression streams call.
const ZLIB_RUN = readText("src/std/zlib-run.fsh");
// permessage-deflate for a program that writes a WebSocket route, over the zlib runtime, and its
// stubs for every other server, which agree to no compression and so link no zlib.
const WS_DEFLATE = readText("src/std/ws-deflate.fsh");
const WS_DEFLATE_NONE = readText("src/std/ws-deflate-none.fsh");

// Html and what a JSX element is read as, for a program that writes one, names Html, or serves HTTP.
const HTML_NAMES = [
  "Html",
  "__htmlOf",
  "__htmlFrom",
  "__htmlChild",
  "__htmlAttr",
  "__htmlClass",
  "__htmlStyle",
];
const HTML = readText("src/std/html.fsh");
// Interactive JSX islands runtime (`@client` SSR wrapper and reactive state hooks).
const ISLAND_NAMES = [
  "IslandEvent",
  "__islandSafeJson",
  "__islandWrap",
  "islandBeginPass",
  "islandEndPass",
  "useIslandEvent",
  "useState",
];
const ISLANDS = readText("src/std/islands.fsh");

// Arena<T>, for a program that names it and declares no Arena of its own.
const ARENA = readText("src/std/arena.fsh");
// What a class deriving Binary reads and writes its fields with, for a program that has one.
const BINARY = readText("src/std/binary.fsh");
const PATTERN = readText("src/std/pattern.fsh");
const SIMD = readText("src/std/simd.fsh");
const CONCURRENT = readText("src/std/concurrent.fsh");
// Broadcast channels, in a program that names one: every message to every subscriber.
const BROADCAST = readText("src/std/broadcast.fsh");
// Notify, in a program that names it: a wake with no value.
const NOTIFY = readText("src/std/notify.fsh");
// WaitGroup, in a program that names it: a count awaited until it reaches zero.
const WAIT_GROUP = readText("src/std/wait-group.fsh");
// The mailbox task an @actor class's lowering starts, in a program with one.
const ACTOR = readText("src/std/actor.fsh");
// skip and expectType, in a program that names one and doesn't declare it.
const SKIP = readText("src/std/skip.fsh");
// blackBox, in a program that names it and doesn't declare it.
const BLACK_BOX = readText("src/std/black-box.fsh");
// setPanicHook, in a program that names it and doesn't declare it.
const PANIC_HOOK = readText("src/std/panic-hook.fsh");
// range, in a program that names it and doesn't declare its own.
const RANGE = readText("src/std/range.fsh");
// performance's marks and measures, in a program that names performance other than to call now().
const PERFORMANCE = readText("src/std/performance.fsh");
// Intl.NumberFormat and Intl.DateTimeFormat, in a program that names them; their namespace is
// lowered as it loads, and a file reaches them through the global Intl its modules give every file.
const INTL = readText("src/std/intl.fsh");
function indentLines(text: string): string {
  return text
    .split("\n")
    .map((line) => (line.length > 0 ? "  " + line : ""))
    .join("\n");
}

const INTL_MODULE_SRC = readText("src/std/modules/intl.fsh");
const INTL_PLURALS_SRC = readText("src/std/modules/plurals.fsh");

// Intl.PluralRules, Intl.Segmenter, Intl.RelativeTimeFormat, Intl.ListFormat and Intl.Collator,
// in a program that names them; shares std:intl's implementation and CLDR rules.
const INTL_PLURALS =
  "namespace Intl {\n" +
  indentLines(INTL_MODULE_SRC) +
  "\n" +
  indentLines(INTL_PLURALS_SRC) +
  "\n}\n";
// parallel, in a program that names it and doesn't declare it: a map split over the worker pool.
const PARALLEL = readText("src/std/parallel.fsh");
// trusted, in a program that names it and doesn't declare it: a value request data may reach a sink through.
const TRUSTED = readText("src/std/trusted.fsh");
const SUPERVISE = readText("src/std/supervise.fsh");
const SCHEDULE = readText("src/std/schedule.fsh");
// How serve runs for a build target with a server of its own, one of three: a socket's, as here,
// AWS Lambda's runtime API, or an edge module's one request.
const PLATFORM_SOCKET = readText("src/std/platform-socket.fsh");

// serve in a Lambda function's bootstrap: with Lambda's runtime API named in the environment, each
// invocation, an HTTP API or function URL event in payload format 2.0, is a request for the
// handler, and its response the invocation's result. Run anywhere else, it serves as itself.
const PLATFORM_LAMBDA = readText("src/std/platform-lambda.fsh");

// serve in an edge module: one request read as JSON from standard input, { method, url, headers
// as [name, value] pairs, body in base64 }, answered as { status, headers, body } on standard
// output. The loader fishc writes beside the module turns a Workers fetch into that exchange.
const PLATFORM_EDGE = readText("src/std/platform-edge.fsh");

// serve in fishc dev's handlers, a shared library the host loads again on each change: the host
// listens and holds every connection, and hands this load each request to answer, one task each,
// as JSON in the edge module's shape, until a newer load takes over. The fishdev_* functions are
// the library's C glue, which calls the host.
const PLATFORM_DEV = readText("src/std/platform-dev.fsh");

// fishc dev's host, a program of one call: it loads the handlers the control file names, again each
// time the file names others, and serves on the address their serve gives, sending each request to
// the handlers loaded last. The fishdev_host_* functions are the host's C glue.
const DEV_HOST = readText("src/std/dev-host.fsh");

// The route fuzzer, in a program that names __fuzzRoutes, as std:testclient's fuzzRoutes does, or
// one built by `fishc fuzz routes`, whose serve is PLATFORM_FUZZ's: requests made from the program's
// OpenAPI document, sent to the handler serve was given in place of listening.
const FUZZ_ROUTES = readText("src/std/fuzz-routes.fsh");
const PLATFORM_FUZZ = readText("src/std/platform-fuzz.fsh");

// What a Router does with a request no route takes: under `fishc proxy`, forwards it to the service
// being replaced, or with --shadow, answers every request from that service and compares the
// read-only ones with the program's own answers; in every other build, nothing, as the stubs say.
// Both forward through PROXY_FORWARD, which std:proxy's proxyTo and shadowTo call too.
const PROXY_FORWARD = readText("src/std/proxy-forward.fsh");
const PROXY = readText("src/std/proxy.fsh");
const PROXY_NONE = readText("src/std/proxy-none.fsh");
// WeakMap and WeakSet over Rc keys, in a program that names one and doesn't declare it.
const WEAK = readText("src/std/weak.fsh");
// Typed EventTarget, Event and CustomEvent, in a program that names one and doesn't declare it.
const EVENT_TARGET = readText("src/std/event-target.fsh");
const EVENT_TARGET_NAMES = [
  "Event",
  "CustomEvent",
  "EventTarget",
  "EventInit",
  "CustomEventInit",
  "EventListenerOptions",
  "AddEventListenerOptions",
];

export const STD_SOURCE =
  PRELUDE +
  HTTP +
  TRACE_IDS +
  TRACE +
  TRACE_OFF +
  TRACE_SPANS +
  TRACE_NONE +
  METRICS +
  METRICS_NONE +
  ERRORS +
  ERRORS_NONE +
  DIAG_CHANNEL +
  DIAG_CHANNEL_NONE +
  ACME +
  ACME_NONE +
  FETCH +
  SERVED +
  URL_CORE +
  URL_LIB +
  URL_PATTERN +
  JSON_VALUE +
  JSON_NAME +
  AST +
  AST_HELPERS +
  JS_ERROR +
  BYTES +
  TYPED +
  DATA_VIEW +
  BUFFER +
  BTOA +
  ATOB +
  URI +
  ERROR_CLASSES +
  DATE +
  DATE_ZONES +
  DATE_ZONES_NONE +
  STDIN +
  TLS +
  STREAMS +
  ARENA +
  BINARY +
  HTML +
  ISLANDS +
  PATTERN +
  SIMD +
  CONCURRENT +
  BROADCAST +
  NOTIFY +
  WAIT_GROUP +
  ACTOR +
  SUPERVISE +
  SCHEDULE +
  PLATFORM_SOCKET +
  PLATFORM_LAMBDA +
  PLATFORM_EDGE +
  PLATFORM_DEV +
  DEV_HOST +
  SKIP +
  BLACK_BOX +
  PANIC_HOOK +
  PARALLEL +
  TRUSTED +
  FUZZ_ROUTES +
  PLATFORM_FUZZ +
  PROXY_FORWARD +
  PROXY +
  PROXY_NONE +
  WEAK +
  TRANSFORMS +
  ZLIB_RUN +
  WS_DEFLATE +
  WS_DEFLATE_NONE +
  RANGE +
  PERFORMANCE +
  INTL +
  INTL_PLURALS +
  EVENT_TARGET +
  REGEXP_RUNTIME;
export const STD_PRELUDE_LENGTH: usize =
  STD_SOURCE.length - REGEXP_RUNTIME.length;
export const STD_FILE = "<fish std>";
// std's text as a program's last source, for rendering an error or a panic inside it.
export const STD: Source = { base: STD_BASE, src: STD_SOURCE, file: STD_FILE };

// One of std's sections: its index, byte range in STD_SOURCE, and whether its JSON value alias
// is renamed before section selection reads its declared names.
export type StdSectionRange = {
  index: usize;
  start: usize;
  end: usize;
  jsonRenamed: boolean;
};

// Every section of STD_SOURCE in the exact order STD_SOURCE joins them.
export function stdSectionRanges(): StdSectionRange[] {
  let ranges: StdSectionRange[] = [];
  let from: usize = 0;
  for (const text of [
    PRELUDE,
    HTTP,
    TRACE_IDS,
    TRACE,
    TRACE_OFF,
    TRACE_SPANS,
    TRACE_NONE,
    METRICS,
    METRICS_NONE,
    ERRORS,
    ERRORS_NONE,
    DIAG_CHANNEL,
    DIAG_CHANNEL_NONE,
    ACME,
    ACME_NONE,
    FETCH,
    SERVED,
    URL_CORE,
    URL_LIB,
    URL_PATTERN,
    JSON_VALUE,
    JSON_NAME,
    AST + AST_HELPERS,
    JS_ERROR,
    BYTES,
    TYPED,
    DATA_VIEW,
    BUFFER,
    BTOA,
    ATOB,
    URI,
    ERROR_CLASSES,
    DATE,
    DATE_ZONES,
    DATE_ZONES_NONE,
    STDIN,
    TLS,
    STREAMS,
    ARENA,
    BINARY,
    HTML,
    ISLANDS,
    PATTERN,
    SIMD,
    CONCURRENT,
    BROADCAST,
    NOTIFY,
    WAIT_GROUP,
    ACTOR,
    SUPERVISE,
    SCHEDULE,
    PLATFORM_SOCKET,
    PLATFORM_LAMBDA,
    PLATFORM_EDGE,
    PLATFORM_DEV,
    DEV_HOST,
    SKIP,
    BLACK_BOX,
    PANIC_HOOK,
    PARALLEL,
    TRUSTED,
    FUZZ_ROUTES,
    PLATFORM_FUZZ,
    PROXY_FORWARD,
    PROXY,
    PROXY_NONE,
    WEAK,
    TRANSFORMS,
    ZLIB_RUN,
    WS_DEFLATE,
    WS_DEFLATE_NONE,
    RANGE,
    PERFORMANCE,
    INTL,
    INTL_PLURALS,
    EVENT_TARGET,
    REGEXP_RUNTIME,
  ]) {
    const index = ranges.length;
    ranges.push({
      index,
      start: from,
      end: from + text.length,
      jsonRenamed: index === 20 || index === 21,
    });
    from += text.length;
  }
  return ranges;
}

// Applies the JSON section's internal renaming to a freshly parsed JSON section's statements.
export function renameJsonStatements(statements: Mut<Stmt[]>): void {
  renamed(statements, { kind: "json" });
}

// Top-level names declared by a statement, exported for std check image indexing.
export function stdDeclaredNames(s: Ref<Stmt>): string[] {
  return declaredNames(s);
}

// Foreign function signature for a statement, exported for std check image indexing.
export function stdForeignSignature(s: Ref<Stmt>): string | undefined {
  return foreignSignature(s);
}

// One of std's sections: where its text is in STD_SOURCE, and its statements once a program's
// choice of libraries needed them.
type Part = {
  index: usize;
  start: usize;
  end: usize;
  loaded: boolean;
  statements: Stmt[];
};

// The std statements a program is checked with, their spans moved past its own.
/** @throws {CompileError} */
export function stdFor(
  compilation: Mut<Compilation>,
  written: Ref<Stmt[]>,
): Stmt[] {
  // Each of std's sections, in the order STD_SOURCE joins them, parsed only when needed.
  let sections: Part[] = [];
  for (const r of stdSectionRanges()) {
    sections.push({
      index: r.index,
      start: r.start,
      end: r.end,
      loaded: false,
      statements: [],
    });
  }
  let prelude = sections.shift()!;
  let http = sections.shift()!;
  let traceIds = sections.shift()!;
  let tracing = sections.shift()!;
  let traceOff = sections.shift()!;
  let spans = sections.shift()!;
  let noSpans = sections.shift()!;
  let metering = sections.shift()!;
  let noMetering = sections.shift()!;
  let reporting = sections.shift()!;
  let noReporting = sections.shift()!;
  let diagChannel = sections.shift()!;
  let noDiagChannel = sections.shift()!;
  let acme = sections.shift()!;
  let noAcme = sections.shift()!;
  let fetching = sections.shift()!;
  let served = sections.shift()!;
  let core = sections.shift()!;
  let url = sections.shift()!;
  let urlPatterns = sections.shift()!;
  let json = sections.shift()!;
  let jsonName = sections.shift()!;
  let ast = sections.shift()!;
  let js = sections.shift()!;
  let bytes = sections.shift()!;
  let typed = sections.shift()!;
  let dataView = sections.shift()!;
  let buffer = sections.shift()!;
  let btoa = sections.shift()!;
  let atob = sections.shift()!;
  let uri = sections.shift()!;
  let errorClasses = sections.shift()!;
  let dates = sections.shift()!;
  let zones = sections.shift()!;
  let noZones = sections.shift()!;
  let reading = sections.shift()!;
  let tls = sections.shift()!;
  let streaming = sections.shift()!;
  let arenas = sections.shift()!;
  let binaries = sections.shift()!;
  let htmls = sections.shift()!;
  let islands = sections.shift()!;
  let patterns = sections.shift()!;
  let simds = sections.shift()!;
  let concurrent = sections.shift()!;
  let broadcasting = sections.shift()!;
  let notifying = sections.shift()!;
  let waitGroups = sections.shift()!;
  let actors = sections.shift()!;
  let supervising = sections.shift()!;
  let scheduling = sections.shift()!;
  let sockets = sections.shift()!;
  let lambda = sections.shift()!;
  let edge = sections.shift()!;
  let dev = sections.shift()!;
  let devHost = sections.shift()!;
  let skipping = sections.shift()!;
  let blackBoxes = sections.shift()!;
  let panicHooks = sections.shift()!;
  let parallels = sections.shift()!;
  let trusting = sections.shift()!;
  let fuzzing = sections.shift()!;
  let fuzzPlatform = sections.shift()!;
  let forwarding = sections.shift()!;
  let proxying = sections.shift()!;
  let noProxying = sections.shift()!;
  let weaks = sections.shift()!;
  let transforms = sections.shift()!;
  let zlibRun = sections.shift()!;
  let wsDeflate = sections.shift()!;
  let noWsDeflate = sections.shift()!;
  let ranges = sections.shift()!;
  let performances = sections.shift()!;
  let intl = sections.shift()!;
  let intlPlurals = sections.shift()!;
  let eventTargets = sections.shift()!;
  let regexpRuntime = sections.shift()!;
  // A serverless or edge target's serve answers through its platform, which reads its requests
  // with fetch or from standard input.
  const target = compilation.session.build?.triple ?? "";
  const lambdaBuild = target === "lambda" || target === "lambda-arm64";
  const edgeBuild = target === "edge";
  const devBuild = compilation.session.build?.dev === true;
  const fuzzBuild = compilation.session.build?.fuzzRoutes === true;
  const proxyBuild = compilation.session.build?.proxy === true;
  // When a validated std check image is loaded on the session with indexed AST and JSON sections,
  // section declared names are read directly from the image so unused sections are never parsed.
  let astNames: string[] = [];
  if (
    compilation.session.stdImage !== undefined &&
    ast.index < compilation.session.stdImage!.sections.length &&
    json.index < compilation.session.stdImage!.sections.length &&
    jsonName.index < compilation.session.stdImage!.sections.length &&
    (compilation.session.stdImage!.sections[ast.index]!.flags & 1) !== 0 &&
    (compilation.session.stdImage!.sections[json.index]!.flags & 1) !== 0 &&
    (compilation.session.stdImage!.sections[jsonName.index]!.flags & 1) !== 0
  ) {
    for (const n of compilation.session.stdImage!.sections[ast.index]!
      .declaredNames)
      astNames.push(n);
  } else {
    // The JSON value alias is renamed before the choice, which reads the names each section declares.
    load(compilation, json);
    renamed(json.statements, { kind: "json" });
    load(compilation, jsonName);
    renamed(jsonName.statements, { kind: "json" });
    load(compilation, ast);
    for (const s of ast.statements)
      for (const n of declaredNames(s)) astNames.push(n);
  }
  const packages = written.some((s) => fromPackage(s));
  // A program's own URL, URLSearchParams or TypeError keeps its name, and std's takes one no
  // program can write.
  const seen = seenIn(written);
  const own = new Set(HIDDEN_NAMES.filter((n) => seen.declared.has(n)));
  // fetch, URL, a Request the program builds and a CookieJar read any URL, so they need the whole
  // parser. The server's requests, from a Host it checked and a target, need only its host and
  // path rules.
  // The std:trace module's code names __traceOn, and what it wraps is sent through Http1.
  const devHostUsed = uses(compilation, seen, devHost, ["__devHost"]);
  const acmeUsed =
    seen.acme ||
    uses(compilation, seen, acme, [
      "__acmeUsed",
      "AcmeError",
      "__AcmeClient",
      "__AcmeManager",
      "__MemoryAcmeStore",
      "__FileAcmeStore",
      "__acmeJwkThumbprint",
      "__acmeTlsAlpn01Digest",
      "__acmeBuildCsrDer",
      "__acmeBuildSelfSignedCertPem",
      "__acmeBuildTlsAlpn01CertPem",
      "__acmeParseCertExpiryMs",
    ]);
  const httpUsed =
    devHostUsed ||
    acmeUsed ||
    uses(compilation, seen, http, [
      ...HTTP_NAMES,
      "__traceOn",
      "__logOn",
      "__errorsCapture",
      "router client send",
      "router service send",
      "__fetchTapeStart",
    ]);
  // std:metrics' module names __metricsRender, and its handler a Response.
  const metered = uses(compilation, seen, metering, ["__metricsRender"]);
  // std:sentry's module names __errorsCapture, whose reports go out through fetch.
  const reported = uses(compilation, seen, reporting, ["__errorsCapture"]);
  // std:diagnostics_channel's module names __diagChannelGet and __diagHasSubscribers.
  const diagUsed = uses(compilation, seen, diagChannel, [
    "__diagChannelGet",
    "__diagHasSubscribers",
    "__diagUnsubscribeByName",
  ]);
  if (diagUsed) {
    load(compilation, diagChannel);
    renamed(diagChannel.statements, { kind: "json" });
  }
  // Shadowing compares JSON bodies as values, read under the name the json section gives them.
  const forwarded =
    httpUsed &&
    (proxyBuild ||
      uses(compilation, seen, forwarding, ["__proxyForward", "__proxyShadow"]));
  if (forwarded) {
    load(compilation, forwarding);
    renamed(forwarding.statements, { kind: "json" });
  }
  // A typed router or service client's methods call std's through its send helpers.
  const fetchUsed =
    httpUsed &&
    (lambdaBuild ||
      reported ||
      forwarded ||
      acmeUsed ||
      uses(compilation, seen, fetching, [
        "fetch",
        "WebSocket",
        "EventSource",
        "router client send",
        "router service send",
        "__fetchTapeStart",
      ]));
  // Only a program that imports std:trace, std:log or std:metrics traces, and only it gets tracing's
  // code; every other one gets its stubs. These names are the trace and log modules' own. The
  // host `fishc dev` serves through traces too, as its dashboard shows each request's span.
  const traced =
    httpUsed &&
    (metered ||
      devHostUsed ||
      wants(seen, [
        "__traceBegin",
        "__traceConfigure",
        "__traceEnd",
        "__traceTake",
        "__logOn",
        "__logWrite",
      ]));
  const urlPatternUsed = uses(compilation, seen, urlPatterns, ["URLPattern"]);
  const urlWanted =
    fetchUsed ||
    urlPatternUsed ||
    wants(seen, URL_NAMES) ||
    seen.names.has("__idnToAscii") ||
    seen.names.has("__idnToUnicode") ||
    (httpUsed && (seen.names.has("Request") || seen.names.has("CookieJar")));
  // The libraries a program gets by naming them; JsError also comes with any package, and with
  // any JsValue, whose call throws one.
  // The fuzzer reads the OpenAPI document as a JSON value, under the name the json section gives it.
  const fuzzed =
    httpUsed &&
    (fuzzBuild || uses(compilation, seen, fuzzing, ["__fuzzRoutes"]));
  if (fuzzed) {
    load(compilation, fuzzing);
    renamed(fuzzing.statements, { kind: "json" });
  }
  const jsonUsed =
    fuzzed ||
    forwarded ||
    diagUsed ||
    acmeUsed ||
    uses(compilation, seen, json, ["Json", "JSON"]);
  const jsonNameUsed = uses(compilation, seen, jsonName, ["Json"]);
  const astUsed = uses(compilation, seen, ast, [
    ...astNames,
    "quote",
    "quoteType",
  ]);
  const jsUsed =
    uses(compilation, seen, js, ["JsError", "JsValue"]) || packages;
  const dataViewUsed = uses(compilation, seen, dataView, ["DataView"]);
  const bufferUsed =
    seen.names.has("Buffer") || seen.names.has("BufferEncoding");
  const btoaUsed = uses(compilation, seen, btoa, ["btoa"]);
  const atobUsed = uses(compilation, seen, atob, ["atob"]);
  const readingUsed =
    (httpUsed && edgeBuild) ||
    uses(compilation, seen, reading, [
      "readLine",
      "__stdinTake",
      "__stdinNext",
      "prompt",
    ]);
  // The checker turns 'bytes.toBase64()' and 'u8.fromHex(s)' into calls of these helpers, and
  // btoa, atob and Buffer call them too.
  const encoding =
    httpUsed ||
    bufferUsed ||
    (btoaUsed && partHasStatements(compilation, btoa)) ||
    (atobUsed && partHasStatements(compilation, atob)) ||
    seen.encoder;
  // A schedule reads its cron expression's fields from a time through Date's helpers.
  const scheduled = uses(compilation, seen, scheduling, [
    "schedule",
    "__cronParse",
    "__cronNext",
    "__cronNextIn",
    "__cronCheckZone",
  ]);
  const intlUsed =
    seen.localeString ||
    uses(
      compilation,
      seen,
      intl,
      INTL_CORE_MEMBERS.map((m) => memberPath("Intl", m)),
    );
  const intlPluralsUsed = uses(
    compilation,
    seen,
    intlPlurals,
    [
      ...INTL_PLURAL_MEMBERS,
      ...INTL_SEGMENTER_MEMBERS,
      ...INTL_RELATIVE_TIME_MEMBERS,
      ...INTL_LIST_FORMAT_MEMBERS,
      ...INTL_COLLATOR_MEMBERS,
    ].map((m) => memberPath("Intl", m)),
  );
  const dated =
    httpUsed ||
    scheduled ||
    intlUsed ||
    uses(compilation, seen, dates, ["Date"]);
  // serve takes a TlsListener.
  const secure =
    fetchUsed ||
    httpUsed ||
    uses(compilation, seen, tls, [
      "__tlsClient",
      "__tlsClientOffering",
      "__tlsListen",
      "__tlsSession",
      "TlsListener",
    ]);
  const transformed = uses(compilation, seen, transforms, TRANSFORM_NAMES);
  const streamed =
    httpUsed || transformed || uses(compilation, seen, streaming, STREAM_NAMES);
  // The checker turns typed arrays' constructors and methods into calls of these helpers.
  const typing =
    (dataViewUsed && partHasStatements(compilation, dataView)) ||
    seen.typedArray;
  let chosen: Stmt[] = [];
  take(compilation, chosen, prelude);
  if (dated) {
    take(compilation, chosen, dates);
    take(compilation, chosen, seen.zoned || scheduled ? zones : noZones);
  }
  if (httpUsed) {
    take(compilation, chosen, http);
    take(compilation, chosen, traceIds);
    take(compilation, chosen, traced ? tracing : traceOff);
    if (lambdaBuild) take(compilation, chosen, lambda);
    else if (edgeBuild) take(compilation, chosen, edge);
    else if (devBuild) take(compilation, chosen, dev);
    else if (fuzzBuild) take(compilation, chosen, fuzzPlatform);
    else take(compilation, chosen, sockets);
    take(compilation, chosen, proxyBuild ? proxying : noProxying);
  }
  if (metered) take(compilation, chosen, metering);
  else if (httpUsed) take(compilation, chosen, noMetering);
  const spansNeeded =
    fetchUsed ||
    seen.names.has("__traceQuery") ||
    seen.names.has("__traceCommand") ||
    seen.names.has("__traceMessaging");
  if (reported) take(compilation, chosen, reporting);
  else if (httpUsed || spansNeeded) take(compilation, chosen, noReporting);
  if (diagUsed) take(compilation, chosen, diagChannel);
  else if (httpUsed) take(compilation, chosen, noDiagChannel);
  if (acmeUsed) take(compilation, chosen, acme);
  else if (httpUsed) take(compilation, chosen, noAcme);
  if (devHostUsed) take(compilation, chosen, devHost);
  if (fetchUsed) take(compilation, chosen, fetching);
  // std:postgres, std:mysql, std:sqlite, std:mongodb, std:redis and std:kafka call trace span hooks.
  if (spansNeeded) {
    if (traced) take(compilation, chosen, spans);
    else take(compilation, chosen, noSpans);
  }
  if (httpUsed && !urlWanted) take(compilation, chosen, served);
  if (httpUsed || urlWanted) take(compilation, chosen, core);
  if (urlWanted) take(compilation, chosen, url);
  if (urlPatternUsed) take(compilation, chosen, urlPatterns);
  const islandsUsed = uses(compilation, seen, islands, ISLAND_NAMES);
  if (jsonUsed || islandsUsed) {
    if (!json.loaded) {
      load(compilation, json);
      renamed(json.statements, { kind: "json" });
    }
    take(compilation, chosen, json);
  }
  if (jsonNameUsed) {
    if (!jsonName.loaded) {
      load(compilation, jsonName);
      renamed(jsonName.statements, { kind: "json" });
    }
    take(compilation, chosen, jsonName);
  }
  if (astUsed) take(compilation, chosen, ast);
  if (jsUsed) take(compilation, chosen, js);
  if (dataViewUsed) take(compilation, chosen, dataView);
  if (bufferUsed) take(compilation, chosen, buffer);
  if (btoaUsed) take(compilation, chosen, btoa);
  if (atobUsed) take(compilation, chosen, atob);
  const uriUsed = uses(compilation, seen, uri, [
    "encodeURIComponent",
    "decodeURIComponent",
    "encodeURI",
    "decodeURI",
  ]);
  if (uriUsed) take(compilation, chosen, uri);
  const dynamicRegexUsed = seen.dynamicRegex && !seen.declared.has("RegExp");
  if (dynamicRegexUsed) {
    load(compilation, regexpRuntime);
    let internalNames = new Set<string>();
    for (const s of regexpRuntime.statements) {
      for (const n of declaredNames(s)) {
        if (n !== "__regexpCompile" && n !== "__RegexpCompiled")
          internalNames.add(n);
      }
    }
    renamed(regexpRuntime.statements, { kind: "regexp", names: internalNames });
    take(compilation, chosen, regexpRuntime);
  }
  if (
    bufferUsed ||
    uriUsed ||
    intlPluralsUsed ||
    dynamicRegexUsed ||
    uses(compilation, seen, errorClasses, ERROR_CLASS_NAMES)
  )
    take(compilation, chosen, errorClasses);
  if (readingUsed) take(compilation, chosen, reading);
  if (encoding) take(compilation, chosen, bytes);
  if (typing) take(compilation, chosen, typed);
  if (secure) take(compilation, chosen, tls);
  if (streamed) take(compilation, chosen, streaming);
  if (transformed) take(compilation, chosen, transforms);
  // A WebSocket route is added with a Router's ws or channel method.
  const socketed = httpUsed && seen.sockets;
  if (httpUsed) take(compilation, chosen, socketed ? wsDeflate : noWsDeflate);
  if (fetchUsed || transformed || socketed) take(compilation, chosen, zlibRun);
  if (uses(compilation, seen, arenas, ["Arena"]))
    take(compilation, chosen, arenas);
  // A class deriving Binary names these in the members the derive writes.
  if (uses(compilation, seen, binaries, ["BinaryCursor", "BinaryError"]))
    take(compilation, chosen, binaries);
  // Response.html takes an Html, so every program that serves HTTP has it.
  if (httpUsed || islandsUsed || uses(compilation, seen, htmls, HTML_NAMES))
    take(compilation, chosen, htmls);
  if (islandsUsed) take(compilation, chosen, islands);
  // The checker turns 's matches T' and 'parsePattern<T>(s)' into calls of these helpers.
  if (seen.pattern || uses(compilation, seen, patterns, ["parsePattern"]))
    take(compilation, chosen, patterns);
  // The checker turns SIMD vectors' constructors and methods into calls of these helpers.
  if (
    uses(compilation, seen, simds, [...SIMD_TYPES.keys(), ...SIMD_MASKS.keys()])
  )
    take(compilation, chosen, simds);
  if (uses(compilation, seen, concurrent, ["ConcurrentMap"]))
    take(compilation, chosen, concurrent);
  if (
    uses(compilation, seen, broadcasting, [
      "Broadcast",
      "BroadcastReceiver",
      "LaggedError",
    ])
  )
    take(compilation, chosen, broadcasting);
  if (uses(compilation, seen, notifying, ["Notify"]))
    take(compilation, chosen, notifying);
  if (uses(compilation, seen, waitGroups, ["WaitGroup"]))
    take(compilation, chosen, waitGroups);
  if (uses(compilation, seen, actors, ["__actorStart"]))
    take(compilation, chosen, actors);
  if (uses(compilation, seen, supervising, ["supervise"]))
    take(compilation, chosen, supervising);
  if (uses(compilation, seen, skipping, ["skip", "expectType"]))
    take(compilation, chosen, skipping);
  if (uses(compilation, seen, blackBoxes, ["blackBox"]))
    take(compilation, chosen, blackBoxes);
  if (uses(compilation, seen, panicHooks, ["setPanicHook"]))
    take(compilation, chosen, panicHooks);
  if (uses(compilation, seen, parallels, ["parallel", "Parallel"]))
    take(compilation, chosen, parallels);
  if (uses(compilation, seen, trusting, ["trusted"]))
    take(compilation, chosen, trusting);
  if (
    uses(compilation, seen, weaks, [
      "WeakMap",
      "WeakSet",
      "WeakRef",
      "FinalizationRegistry",
    ])
  )
    take(compilation, chosen, weaks);
  if (uses(compilation, seen, ranges, ["range"]))
    take(compilation, chosen, ranges);
  if (
    (seen.timing ||
      seen.names.has("Performance") ||
      seen.names.has("PerformanceEntry") ||
      seen.names.has("PerformanceObserver") ||
      seen.names.has("PerformanceObserverEntryList")) &&
    uses(compilation, seen, performances, [
      "performance",
      "Performance",
      "PerformanceEntry",
      "PerformanceObserver",
      "PerformanceObserverEntryList",
    ])
  )
    take(compilation, chosen, performances);
  if (intlUsed) take(compilation, chosen, intl);
  if (intlPluralsUsed) take(compilation, chosen, intlPlurals);
  if (uses(compilation, seen, eventTargets, EVENT_TARGET_NAMES))
    take(compilation, chosen, eventTargets);
  if (scheduled) take(compilation, chosen, scheduling);
  if (fuzzed) take(compilation, chosen, fuzzing);
  if (forwarded) take(compilation, chosen, forwarding);
  // A C function the program declares already, as a std module it imports may, is declared once.
  if (seen.foreign.size > 0)
    chosen = chosen.filter(
      (s) => !declaredNames(s).some((n) => sameForeign(seen.foreign, s, n)),
    );
  if (own.size > 0) renamed(chosen, { kind: "own", names: own });
  // The array iterators' generators and the promise cells take names no program can write, so
  // none hides them.
  renamed(chosen, { kind: "helpers" });
  return renumberStmts(chosen, () => nextId(compilation.ids), STD_BASE);
}

// The names std gives a program a library under where they would clash: the prelude's helpers,
// declared and called as `__arrayFilled`, become `array filled`, as do such fields and methods of
// std's classes, which no program can then reach; std's classes a program declares
// its own of become `std URL`; and the JSON value alias takes its unwritable name, shown as `Json`,
// as its readers do, `__jsonField` becoming `json field`.
type Renaming =
  | { kind: "helpers" }
  | { kind: "own"; names: Set<string> }
  | { kind: "json" }
  | { kind: "regexp"; names: Set<string> };

// The name `renaming` gives a node of kind `kind` named `name`, if it renames it.
function renameOf(
  renaming: Ref<Renaming>,
  kind: string,
  name: string,
): string | undefined {
  if (renaming.kind === "regexp")
    return (kind === "class" ||
      kind === "function" ||
      kind === "typeAlias" ||
      kind === "ident" ||
      kind === "ref") &&
      renaming.names.has(name)
      ? `regexp rt ${name}`
      : undefined;
  if (
    renaming.kind === "json" &&
    (kind === "function" ||
      kind === "ident" ||
      kind === "class" ||
      kind === "typeAlias" ||
      kind === "ref") &&
    name.startsWith("__json")
  )
    return spaced(name);
  if (renaming.kind === "json")
    return (kind === "ref" || kind === "typeAlias") && name === "JsonValue"
      ? JSON_VALUE_NAME
      : undefined;
  if (renaming.kind === "own")
    return (kind === "class" ||
      kind === "function" ||
      kind === "typeAlias" ||
      kind === "ident" ||
      kind === "ref") &&
      renaming.names.has(name)
      ? `std ${name}`
      : undefined;
  const helper =
    kind === "class" ||
    kind === "function" ||
    kind === "ident" ||
    kind === "typeAlias" ||
    kind === "ref" ||
    kind === "field" ||
    kind === "method" ||
    kind === "member";
  if (
    !helper ||
    !/^__(array|iter|promise|timer|timeout|router|url|date|number|math|cell|collection|json|regexp|dbg)/.test(
      name,
    )
  )
    return undefined;
  return spaced(name);
}

// A helper's `__camelCase` name as the words it is renamed to, `camel case`.
function spaced(name: string): string {
  let out = "";
  for (const c of name.slice(2))
    out += c >= "A" && c <= "Z" ? ` ${c.toLowerCase()}` : c;
  return out;
}

function renamed(statements: Mut<Stmt[]>, renaming: Ref<Renaming>): void {
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: statements }, (n) => {
    if (n.of === "stmt") {
      const s = n.node;
      if (s.kind === "function") {
        const name = renameOf(renaming, s.kind, s.name);
        if (name !== undefined) rewrites.replaceStmt(s, { ...s, name });
      } else if (s.kind === "class" && s.name !== undefined) {
        const name = renameOf(renaming, s.kind, s.name);
        if (name !== undefined) rewrites.replaceStmt(s, { ...s, name });
      } else if (s.kind === "typeAlias") {
        const name = renameOf(renaming, s.kind, s.name);
        if (
          name !== undefined &&
          renaming.kind === "json" &&
          s.name === "JsonValue"
        )
          rewrites.replaceStmt(s, { ...s, name, shown: "Json" });
        else if (name !== undefined) rewrites.replaceStmt(s, { ...s, name });
      }
    } else if (n.of === "expr") {
      const e = n.node;
      if (e.kind === "ident") {
        const name = renameOf(renaming, e.kind, e.name);
        if (name !== undefined) rewrites.replace(e, { ...e, name });
      } else if (e.kind === "member") {
        const name = renameOf(renaming, e.kind, e.name);
        if (name !== undefined) rewrites.replace(e, { ...e, name });
      }
    } else if (n.of === "func") {
      const f = n.node;
      const name = renameOf(renaming, f.kind, f.name);
      if (name !== undefined) rewrites.replaceFunc(f, { ...f, name });
    } else if (n.of === "pattern") {
      const p = n.node;
      if (p.kind === "ident") {
        const name = renameOf(renaming, p.kind, p.name);
        if (name !== undefined) rewrites.replacePattern(p, { ...p, name });
      }
    } else if (n.of === "typeNode") {
      const t = n.node;
      if (t.kind === "ref") {
        const name = renameOf(renaming, t.kind, t.name);
        if (name !== undefined) rewrites.replaceTypeNode(t, { ...t, name });
      }
    } else if (n.of === "classMember") {
      const m = n.node;
      if (m.kind === "field" && typeof m.name === "string") {
        const name = renameOf(renaming, m.kind, m.name);
        if (name !== undefined) rewrites.replaceClassMember(m, { ...m, name });
      } else if (m.kind === "method" && typeof m.name === "string") {
        const name = renameOf(renaming, m.kind, m.name);
        if (name !== undefined) rewrites.replaceClassMember(m, { ...m, name });
      }
    }
  });
  rebuiltStmts(statements, rewrites);
}

// What std's choice of libraries reads from a program, gathered in one walk: every name its
// identifiers and type references write, whether it calls a byte encoder or decoder ('x.toBase64',
// 'x.toHex', 'u8.fromBase64' or 'u8.fromHex') or names a typed array, whether it writes timeZone as
// a property, its top-level names, and the C functions it declares.
type Seen = {
  names: Set<string>;
  encoder: boolean;
  localeString: boolean;
  pattern: boolean;
  typedArray: boolean;
  zoned: boolean;
  sockets: boolean;
  timing: boolean;
  acme: boolean;
  dynamicRegex: boolean;
  declared: Set<string>;
  foreign: Map<string, string>;
};

function seenIn(written: Ref<Stmt[]>): Seen {
  let names = new Set<string>();
  let encoder = false;
  let localeString = false;
  let pattern = false;
  let zoned = false;
  let sockets = false;
  let acme = false;
  let dynamicRegex = false;
  // performance's names against its now() calls, which the checker reads as the clock without std.
  let performances = 0;
  let clocks = 0;
  walk({ of: "stmts", node: written }, (n) => {
    const name = nameOf(n);
    if (name !== undefined) names.add(name);
    if (name === "performance") performances++;
    const prop = propertyOf(n);
    if (prop === "timeZone" || prop === "timezone") zoned = true;
    if (prop === "acme") acme = true;
    if (n.of === "expr" && n.node.kind === "matches") pattern = true;
    if (
      n.of === "expr" &&
      n.node.kind === "new" &&
      n.node.callee.kind === "ident" &&
      n.node.callee.name === "RegExp"
    ) {
      const args: Ref<Expr[] | undefined> = n.node.args;
      if (args !== undefined && args.some((a) => knownText(a) === undefined))
        dynamicRegex = true;
    }
    if (n.of === "expr" && n.node.kind === "member") {
      const m = n.node;
      if (m.name === "ws" || m.name === "channel") sockets = true;
      if (m.name === "toLocaleString") localeString = true;
      if (
        m.name === "now" &&
        m.object.kind === "ident" &&
        m.object.name === "performance"
      )
        clocks++;
      if (
        BYTE_METHODS.includes(m.name) ||
        (BYTE_STATICS.includes(m.name) &&
          m.object.kind === "ident" &&
          (m.object.name === "u8" || m.object.name === "Uint8Array"))
      )
        encoder = true;
    }
  });
  let typedArray = false;
  for (const t of TYPED_ARRAY_NAMES) if (names.has(t)) typedArray = true;
  let declared = new Set<string>();
  for (const s of written) for (const n of declaredNames(s)) declared.add(n);
  return {
    names,
    encoder,
    localeString,
    pattern,
    typedArray,
    zoned,
    sockets,
    timing: performances > clocks,
    acme,
    dynamicRegex,
    declared,
    foreign: foreignShapes(written),
  };
}

// Whether `after` may need a part of std `before`, the same file before or after an edit, doesn't:
// a program has only the parts its files name, and only a check afresh loads them.
export function needsOtherStd(
  before: Ref<Stmt[]>,
  after: Ref<Stmt[]>,
): boolean {
  const had = seenIn(before);
  const has = seenIn(after);
  if (
    (has.encoder && !had.encoder) ||
    (has.localeString && !had.localeString) ||
    (has.pattern && !had.pattern) ||
    (has.zoned && !had.zoned) ||
    (has.sockets && !had.sockets) ||
    (has.timing && !had.timing) ||
    (has.acme && !had.acme) ||
    (has.dynamicRegex && !had.dynamicRegex)
  )
    return true;
  for (const n of has.names)
    if (!had.names.has(n) && (BUILT_IN_WITH_STD.has(n) || declaredByStd(n)))
      return true;
  return false;
}

// Names that bring in a section none of whose declarations is written with them.
const BUILT_IN_WITH_STD = new Set([
  "Intl",
  "JSON",
  "Json",
  "JsValue",
  "quote",
  "quoteType",
  ...TYPED_ARRAY_NAMES,
  ...SIMD_TYPES.keys(),
  ...SIMD_MASKS.keys(),
]);

// Whether one of std's sections declares `name` at its top level.
function declaredByStd(name: string): boolean {
  for (const form of [
    "function",
    "async function",
    "function*",
    "async function*",
    "class",
    "abstract class",
    "type",
    "interface",
    "enum",
    "const",
    "let",
  ]) {
    const line = `\n${form} ${name}`;
    const size = line.length as i64;
    let at = STD_SOURCE.indexOf(line);
    while (at >= 0) {
      if (!/^[\w$]/.test(STD_SOURCE.slice(at + size, at + size + 1)))
        return true;
      at = STD_SOURCE.indexOf(line, at + 1);
    }
  }
  return false;
}

// The property name a member access, an object literal's key or an object type's member writes.
function propertyOf(n: Ref<AnyNode>): string | undefined {
  if (n.of === "expr" && n.node.kind === "member") return n.node.name;
  if (
    n.of === "objectProp" &&
    n.node.kind === "property" &&
    typeof n.node.key === "string"
  )
    return n.node.key;
  if (n.of === "objectProp" && n.node.kind === "shorthand") return n.node.name;
  if (
    n.of === "typeMember" &&
    n.node.kind === "property" &&
    typeof n.node.name === "string"
  )
    return n.node.name;
  return undefined;
}

// The name an identifier or a type reference writes, a binding's included.
function nameOf(n: Ref<AnyNode>): string | undefined {
  if (n.of === "expr" && n.node.kind === "ident") return n.node.name;
  if (n.of === "pattern" && n.node.kind === "ident") return n.node.name;
  if (n.of === "typeNode" && n.node.kind === "ref") return n.node.name;
  return undefined;
}

// A declaration a package made, as its imports are linked into the program.
function fromPackage(s: Ref<Stmt>): boolean {
  return s.kind === "export" || s.kind === "declare"
    ? fromPackage(s.body)
    : "js" in s && s.js !== undefined;
}

// Whether `part` holds at least one statement, reading from the loaded std image when the
// section has not been parsed yet.
function partHasStatements(
  compilation: Ref<Compilation>,
  part: Ref<Part>,
): boolean {
  if (!part.loaded && compilation.session.stdImage !== undefined) {
    if (
      part.index < compilation.session.stdImage!.sections.length &&
      (compilation.session.stdImage!.sections[part.index]!.flags & 1) !== 0
    )
      return (
        compilation.session.stdImage!.sections[part.index]!.stmtCount > 0
      );
  }
  return part.statements.length > 0;
}

// A program that refers to a library by one of its names gets it, unless it declares one of the
// library's top-level names itself.
/** @throws {CompileError} */
function uses(
  compilation: Mut<Compilation>,
  seen: Ref<Seen>,
  library: Mut<Part>,
  wanted: Ref<string[]>,
): boolean {
  if (!wants(seen, wanted)) return false;
  if (
    !library.loaded &&
    compilation.session.stdImage !== undefined &&
    library.index < compilation.session.stdImage!.sections.length &&
    (compilation.session.stdImage!.sections[library.index]!.flags & 1) !== 0
  ) {
    for (const n of compilation.session.stdImage!.sections[library.index]!
      .declaredNames) {
      if (seen.declared.has(n) && !HIDDEN_NAMES.includes(n)) {
        const theirs = seen.foreign.get(n);
        let matchesForeign = false;
        if (theirs !== undefined) {
          for (const [fnName, sig] of compilation.session.stdImage!.sections[
            library.index
          ]!.foreignSignatures) {
            if (fnName === n && sig === theirs) {
              matchesForeign = true;
              break;
            }
          }
        }
        if (!matchesForeign) return false;
      }
    }
    return true;
  }
  load(compilation, library);
  // A C function both declare alike is one function, as a std module and a section may each need it.
  // A hidden name the program declares is renamed in std instead, so it doesn't keep the library out.
  for (const s of library.statements)
    for (const n of declaredNames(s))
      if (
        seen.declared.has(n) &&
        !HIDDEN_NAMES.includes(n) &&
        !sameForeign(seen.foreign, s, n)
      )
        return false;
  return true;
}

// Whether the program names one of `wanted`; a name the program declares is its own, not std's.
function wants(seen: Ref<Seen>, wanted: Ref<string[]>): boolean {
  return wanted.some((n) => seen.names.has(n) && !seen.declared.has(n));
}

// `part`'s statements, read the first two times a session needs them and copied from the second
// parse on, which the session keeps, so a session that compiles once holds none. Every parse in a
// session numbers its nodes from the session's one counter, so no two sections' nodes share an id.
/** @throws {CompileError} */
function load(compilation: Mut<Compilation>, part: Mut<Part>): void {
  if (part.loaded) return;
  part.loaded = true;
  const i = part.index;
  while (compilation.session.std.times.length <= i) {
    compilation.session.std.times.push(0);
    compilation.session.std.kept.push([]);
  }
  const threshold: usize = compilation.session.std.eager === true ? 0 : 1;
  if (compilation.session.std.times[i]! > threshold) {
    part.statements = compilation.session.std.kept[i]!.clone();
    return;
  }
  // A section past the end of STD_SOURCE has nothing in it.
  const end = part.end < STD_SOURCE.length ? part.end : STD_SOURCE.length;
  if (part.start >= end) return;
  compilation.session.std.times[i] = compilation.session.std.times[i]! + 1;
  compilation.session.std.parses++;
  let ids = { last: compilation.session.std.last };
  part.statements = parseRange(STD_SOURCE, ids, part.start, end);
  lowerNamespaces(ids, part.statements);
  compilation.session.std.last = ids.last;
  if (compilation.session.std.times[i]! > threshold)
    compilation.session.std.kept[i] = part.statements.clone();
}

// Moves `part`'s statements to the end of `chosen`.
/** @throws {CompileError} */
function take(
  compilation: Mut<Compilation>,
  chosen: Mut<Stmt[]>,
  part: Mut<Part>,
): void {
  load(compilation, part);
  part.statements.reverse();
  while (part.statements.length > 0) chosen.push(part.statements.pop()!);
}

// The C functions these statements declare, each with its parameters' and result's types.
function foreignShapes(statements: Ref<Stmt[]>): Map<string, string> {
  let out = new Map<string, string>();
  for (const s of statements) {
    const shape = foreignSignature(s);
    if (shape === undefined) continue;
    for (const n of declaredNames(s)) out.set(n, shape);
  }
  return out;
}

// Whether `s` declares the C function `n` with the types the program's declaration has.
function sameForeign(
  foreign: Ref<Map<string, string>>,
  s: Ref<Stmt>,
  n: string,
): boolean {
  const theirs = foreign.get(n);
  return theirs !== undefined && foreignSignature(s) === theirs;
}

// A C declaration's parameter types and result type, its parameters' names left out.
function foreignSignature(s: Ref<Stmt>): string | undefined {
  if (
    s.kind !== "declare" ||
    s.body.kind !== "function" ||
    s.body.body !== undefined
  )
    return undefined;
  let parts: string[] = [];
  for (const p of s.body.params)
    parts.push(p.type === undefined ? "?" : typeText(p.type));
  return `(${parts.join(",")})${s.body.returnType === undefined ? "?" : typeText(s.body.returnType)}`;
}

// A type a C declaration writes, as a named type and its arguments; any other form is told apart
// only by its kind and place, which never matches another declaration's.
function typeText(t: Ref<TypeNode>): string {
  if (t.kind !== "ref") return `${t.kind}@${t.start}`;
  let args: string[] = [];
  for (const a of t.args) args.push(typeText(a));
  return args.length === 0 ? t.name : `${t.name}<${args.join(",")}>`;
}

// The top-level names a statement binds: a declaration's, each name its `let` or `const`
// patterns bind, and an import's, through `export` and `declare`.
function declaredNames(s: Ref<Stmt>): string[] {
  switch (s.kind) {
    case "export":
    case "declare":
      return declaredNames(s.body);
    case "exportDefault":
      return s.declaration === undefined ? [] : declaredNames(s.declaration);
    case "let": {
      let out: string[] = [];
      for (const d of s.declarations) boundNames(d.target, out);
      return out;
    }
    case "import": {
      let out: string[] = [];
      if (s.default !== undefined) out.push(s.default);
      if (s.namespace !== undefined) out.push(s.namespace);
      if (s.named !== undefined)
        for (const n of s.named)
          out.push(n.alias !== undefined ? n.alias : n.name);
      return out;
    }
    case "class":
      return s.name !== undefined ? [s.name] : [];
    case "function":
    case "enum":
    case "typeAlias":
    case "interface":
    case "namespace":
      return [s.name];
    default:
      return [];
  }
}

// The names a binding pattern binds, added to `out`; a default's value binds none.
function boundNames(p: Ref<Pattern>, out: Mut<string[]>): void {
  switch (p.kind) {
    case "ident":
      out.push(p.name);
      return;
    case "object":
      for (const prop of p.props) boundNames(prop.value, out);
      if (p.rest !== undefined) boundNames(p.rest, out);
      return;
    case "array":
      for (const e of p.elements) if (e !== undefined) boundNames(e, out);
      if (p.rest !== undefined) boundNames(p.rest, out);
      return;
    case "default":
      boundNames(p.target, out);
      return;
    default:
      return;
  }
}
