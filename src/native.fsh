import { readText } from "std:comptime";
import { CASEMAP } from "./casemap.fsh";
import {
  resolveRuntimeUnitBackend,
  type RuntimeUnitOverride,
} from "./runtime_units.fsh";
import { UNICODE_TABLES } from "./unicode.fsh";

// The C half of the runtime, compiled by the same clang call as a program's IR. Its entry
// points are named `fsh_rt_*`.

// Every allocation goes through fsh_rt_alloc and fsh_rt_free. With FISH_LEAKS=1 in the
// environment they count what is live, and a program reports at exit how many blocks it never
// freed; a --leaks build always reports them, grouped by where each was allocated.
// FISH_STATS=1 prints at exit the run time, allocations, peak heap, tasks spawned and worker
// threads; unset, an allocation pays only the check leak counting already makes.
//
// A string is a block: a reference count, its length in bytes, a pointer to its bytes, the
// block it shares them with when it is a slice, its UTF-16 length once known (-1 before), its
// breadcrumbs once built, then any bytes it holds itself. A count below zero marks a literal,
// which lives for the whole program, so retain and release skip it.

// A float is written as JavaScript's `String(x)` writes a number: the fewest digits that read
// back as the same value, in plain notation for exponents from -7 to 20 and in exponent
// notation otherwise. An f32 takes the fewest digits that read back as the same f32.
const REGEX_C = readText("src/runtime/regex.c");

const CORE_C_UNITS: [string, string][] = [
  ["prelude", readText("src/runtime/prelude.c")],
  ["strings", readText("src/runtime/strings.c")],
  ["profile", readText("src/runtime/profile.c")],
  ["collections", readText("src/runtime/collections.c")],
  ["sim_fs", readText("src/runtime/sim_fs.c")],
  ["values", readText("src/runtime/values.c")],
  ["numbers", readText("src/runtime/numbers.c")],
  ["json", readText("src/runtime/json.c")],
  ["process", readText("src/runtime/process.c")],
  ["format", readText("src/runtime/format.c")],
  ["casing", CASEMAP + readText("src/runtime/casing.c")],
  ["timeline", readText("src/runtime/timeline.c")],
  ["tasks", readText("src/runtime/tasks.c")],
  ["sync", readText("src/runtime/sync.c")],
  ["signals", readText("src/runtime/signals.c")],
  ["reactor", readText("src/runtime/reactor.c")],
  ["fs", readText("src/runtime/fs.c")],
  ["child", readText("src/runtime/child.c")],
  ["pty", readText("src/runtime/pty.c")],
  ["net", readText("src/runtime/net.c")],
  ["inspector", readText("src/runtime/inspector.c")],
  ["start", readText("src/runtime/start.c")],
  ["regex", REGEX_C],
];

export const NATIVE =
  readText("src/runtime/prelude.c") +
  readText("src/runtime/strings.c") +
  readText("src/runtime/profile.c") +
  readText("src/runtime/collections.c") +
  readText("src/runtime/sim_fs.c") +
  readText("src/runtime/values.c") +
  readText("src/runtime/numbers.c") +
  readText("src/runtime/json.c") +
  readText("src/runtime/process.c") +
  readText("src/runtime/format.c") +
  CASEMAP +
  readText("src/runtime/casing.c") +
  readText("src/runtime/timeline.c") +
  readText("src/runtime/tasks.c") +
  readText("src/runtime/sync.c") +
  readText("src/runtime/signals.c") +
  readText("src/runtime/reactor.c") +
  readText("src/runtime/fs.c") +
  readText("src/runtime/child.c") +
  readText("src/runtime/pty.c") +
  readText("src/runtime/net.c") +
  readText("src/runtime/inspector.c") +
  readText("src/runtime/start.c") +
  REGEX_C;

// Builds the core C runtime source with any units switched to Fish omitted so their Fish port
// objects supply those symbols at link time.
export function nativeCoreSource(
  overrides: Ref<RuntimeUnitOverride[]>,
): string {
  if (overrides.length === 0) return NATIVE;
  let parts: string[] = [];
  for (const [name, source] of CORE_C_UNITS) {
    if (resolveRuntimeUnitBackend(name, overrides) === "fish") {
      parts.push(`/* runtime unit '${name}' provided by Fish port */\n`);
    } else {
      parts.push(source);
    }
  }
  return parts.join("");
}

export function usesCRuntimeUnit(
  name: string,
  overrides: Ref<RuntimeUnitOverride[]>,
): boolean {
  return resolveRuntimeUnitBackend(name, overrides) === "c";
}

// The TLS half of the runtime, over OpenSSL, compiled into a program only when its IR calls
// `fsh_rt_tls_`, after the rest of the runtime, whose socket calls reach it through a socket's
// `tls_ops`. A TLS stream is a TcpStream whose reads and writes go through its SSL object.
export const TLS_NATIVE = readText("src/runtime/tls.c");

// The runtime's TLS calls where OpenSSL wasn't found: each says why and how to get it, in place
// of FSH_STUB_REASON.
const TLS_STUB = readText("src/runtime/tls_stub.c");

export function tlsStub(why: string): string {
  const said = JSON.stringify(why);
  return TLS_STUB.split("FSH_STUB_REASON").join(said);
}

// The zlib half of the runtime, a unit of its own compiled into a program, with -lz linked, only
// when its IR calls it. One call runs a whole compression or decompression into a buffer,
// then a second copies it out.
export const ZLIB_NATIVE = readText("src/runtime/zlib.c");

// Hot-patch runtime: registers atomic function-pointer dispatch slots, listens on SIGUSR1 and
// FISH_HOTPATCH_FILE, and swaps patched function pointers from dlopen'd shared libraries.
export const HOTPATCH_NATIVE = readText("src/runtime/hotpatch.c");

// The brotli half where libbrotli wasn't found: std:zlib's brotli functions are compiled into every
// program importing it, so only a call of one says how to install it.
const BROTLI_STUB = readText("src/runtime/brotli_stub.c");

export function brotliStub(why: string): string {
  const said = JSON.stringify(why + "\n");
  return BROTLI_STUB.split("FSH_STUB_REASON").join(said);
}

// The brotli half of the runtime, a unit of its own compiled into a program, with libbrotlienc
// and libbrotlidec linked, only when its IR calls it. An encoder is kept open across a body's chunks, as the
// zlib half's deflate streams are, and each chunk's output is copied out as a zlib run's is.
export const BROTLI_NATIVE = readText("src/runtime/brotli.c");

// The zstd half where libzstd wasn't found: std:zlib's zstd functions are compiled into every
// program importing it, so only a call of one says how to install it.
const ZSTD_STUB = readText("src/runtime/zstd_stub.c");

export function zstdStub(why: string): string {
  const said = JSON.stringify(why + "\n");
  return ZSTD_STUB.split("FSH_STUB_REASON").join(said);
}

// The zstd half of the runtime, a unit of its own compiled into a program, with libzstd linked,
// only when its IR calls it. An encoder is kept open across a body's chunks, as the brotli and
// zlib halves are, and each chunk's output is copied out as a run's is.
export const ZSTD_NATIVE = readText("src/runtime/zstd.c");

// The image half of the runtime, a unit of its own compiled into a program only when its IR calls
// it: resizing and cropping in plain C, and decoding and encoding over the system's libjpeg-turbo,
// libpng and libwebp, or, where one wasn't found, a stub whose calls say how to install them.
export const PIXELS_NATIVE = readText("src/runtime/pixels.c");
export const IMAGE_NATIVE = readText("src/runtime/image.c");
const IMAGE_STUB = readText("src/runtime/image_stub.c");

export function imageStub(why: string): string {
  return IMAGE_STUB.split("FSH_STUB_REASON").join(JSON.stringify(why + "\n"));
}

// std:wasm's glue over the vendored WebAssembly runtime, a unit of its own compiled with the
// runtime's sources into a program only when its IR calls it.
export const WASM_NATIVE = readText("src/runtime/wasm.c");

// The SQLite half of the runtime, a unit of its own compiled into a program, with -lsqlite3
// linked, only when its IR calls it. Std's sqlite module runs every call here on the blocking
// pool, a statement at a time for each connection.
export const SQLITE_NATIVE = readText("src/runtime/sqlite.c");

// Unicode normalization, compiled apart and linked only into a program that normalizes: its
// tables are most of its size.
export const UNICODE_NATIVE =
  "#include <stdint.h>\n#include <string.h>\n" +
  UNICODE_TABLES +
  readText("src/runtime/unicode.c");

// The time zone half of the runtime, a unit of its own compiled into a program only when its IR
// calls it, as std's Date does for a program naming timeZone: the system's TZif files read, and
// the IANA table generated into tzdata.c for a zone the system lacks.
export const ZONES_NATIVE =
  "#include <errno.h>\n#include <fcntl.h>\n#include <stdint.h>\n#include <stdio.h>\n" +
  "#include <stdlib.h>\n#include <string.h>\n#include <unistd.h>\n" +
  readText("src/runtime/tzdata.c") +
  readText("src/runtime/zones.c");
