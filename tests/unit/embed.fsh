// Embeddable compiler library C-ABI tests: session and result handle lifetimes,
// invalid-handle and double-free safety, checking valid and invalid source/files,
// diagnostics (individual getters and JSON), symbols, type-at-offset, formatting,
// and `--lib` C header generation.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  fishc_abi_version,
  fishc_check_file,
  fishc_check_source,
  fishc_format_source,
  fishc_result_diagnostic_code,
  fishc_result_diagnostic_column,
  fishc_result_diagnostic_count,
  fishc_result_diagnostic_end,
  fishc_result_diagnostic_file,
  fishc_result_diagnostic_line,
  fishc_result_diagnostic_message,
  fishc_result_diagnostic_severity,
  fishc_result_diagnostic_start,
  fishc_result_diagnostics_json,
  fishc_result_free,
  fishc_result_is_valid,
  fishc_result_ok,
  fishc_result_symbols_json,
  fishc_result_type_at,
  fishc_session_free,
  fishc_session_is_valid,
  fishc_session_new,
  fishc_session_remove_file,
  fishc_session_set_file,
  fishc_string_free,
} from "../../src/embed.fsh";
import { fishc, read, removed, same, scratch, write } from "./support.fsh";

// Reads a NUL-terminated UTF-8 C string returned by the embed API and frees it.
function takeCString(ptr: MutPtr<u8>): string | null {
  if (unsafe { ptr.isNull() }) return null;
  let bytes: u8[] = [];
  let i: i64 = 0;
  while (true) {
    const b = unsafe { ptr.offset(i).read() };
    if (b === 0) break;
    bytes.push(b);
    i += 1;
  }
  fishc_string_free(ptr);
  let buf = Buffer.alloc(bytes.length as i64);
  for (let j: usize = 0; j < bytes.length; j++) buf[j] = bytes[j]!;
  return new TextDecoder().decode(buf);
}

// Helper to call a function taking (Ptr<u8>, usize) from a Fish string.
function withBytes<T>(s: string, fn: (ptr: Ptr<u8>, len: usize) => T): T {
  const buf = Buffer.from(s, "utf8");
  if (buf.length === 0) {
    const empty = unsafe { nullPtr<u8>() };
    return fn(empty, 0);
  }
  const p = unsafe { ptrOf(buf[0]) };
  return fn(p, buf.length as usize);
}

function checkSource(session: i64, filename: string, source: string): i64 {
  return withBytes(filename, (fnPtr, fnLen) =>
    withBytes(source, (srcPtr, srcLen) =>
      fishc_check_source(session, fnPtr, fnLen, srcPtr, srcLen),
    ),
  );
}

function checkFile(session: i64, path: string): i64 {
  return withBytes(path, (p, len) => fishc_check_file(session, p, len));
}

function setFile(session: i64, path: string, source: string): boolean {
  return withBytes(path, (p, pLen) =>
    withBytes(source, (s, sLen) =>
      fishc_session_set_file(session, p, pLen, s, sLen),
    ),
  );
}

function removeFile(session: i64, path: string): boolean {
  return withBytes(path, (p, pLen) =>
    fishc_session_remove_file(session, p, pLen),
  );
}

function formatSource(source: string, width: i64 = 80): string | null {
  const raw = withBytes(source, (p, len) => fishc_format_source(p, len, width));
  return takeCString(raw);
}

test("session lifecycle, monotonic handles, and invalid/double-free safety", () => {
  assert(fishc_abi_version() === 1, "ABI version is 1");
  fishc_string_free(unsafe { nullPtr<u8>() });

  // Invalid session handles fail safely.
  assert(!fishc_session_is_valid(0), "0 is not a valid session");
  assert(!fishc_session_is_valid(-5), "negative is not a valid session");
  assert(!fishc_session_free(0), "freeing 0 returns false");
  assert(!fishc_session_free(-1), "freeing negative returns false");
  assert(!fishc_session_free(999999), "freeing unknown handle returns false");
  assert(
    checkSource(0, "a.fsh", "function main() {}") === 0,
    "checking with invalid session returns 0",
  );
  assert(!setFile(0, "a.fsh", ""), "setFile on invalid session returns false");
  assert(!removeFile(0, "a.fsh"), "removeFile on invalid session returns false");

  const s1 = fishc_session_new();
  const s2 = fishc_session_new();
  assert(s1 > 0 && s2 > s1, "session handles are positive and monotonic");
  assert(fishc_session_is_valid(s1), "s1 is valid");
  assert(fishc_session_is_valid(s2), "s2 is valid");

  assert(fishc_session_free(s1), "first free of s1 succeeds");
  assert(!fishc_session_is_valid(s1), "s1 is invalid after free");
  assert(!fishc_session_free(s1), "double-free of s1 returns false");
  assert(
    checkSource(s1, "a.fsh", "function main() {}") === 0,
    "checking with freed session returns 0",
  );

  // Freed handle IDs are never reused.
  const s3 = fishc_session_new();
  assert(s3 > s2, "new session handle does not reuse freed ID");

  assert(fishc_session_free(s2), "free s2");
  assert(fishc_session_free(s3), "free s3");
});

test("checking valid Fish source returns ok, symbols, type-at-offset, and clean result lifetime", () => {
  const session = fishc_session_new();
  const src = `
export type Point = { x: i64; y: i64 };

export function add(a: i64, b: i64): i64 {
  const sum = a + b;
  return sum;
}
`;
  const res = checkSource(session, "math.fsh", src);
  assert(res > 0, "result handle is positive");
  assert(fishc_result_is_valid(res), "result handle is valid");
  assert(fishc_result_ok(res), "valid source checks ok");
  assert(
    fishc_result_diagnostic_count(res) === 0,
    `expected 0 diagnostics, got ${fishc_result_diagnostic_count(res)}`,
  );

  const diagJson = takeCString(fishc_result_diagnostics_json(res));
  same(diagJson ?? "", "[]", "diagnostics JSON for clean source");

  const symJson = takeCString(fishc_result_symbols_json(res));
  assert(symJson !== null, "symbols JSON is non-null");
  assert(
    symJson!.includes('"name":"Point"') && symJson!.includes('"kind":"type"'),
    `symbols JSON missing Point:\n${symJson!}`,
  );
  assert(
    symJson!.includes('"name":"add"') && symJson!.includes('"kind":"function"'),
    `symbols JSON missing add:\n${symJson!}`,
  );

  // Query inferred type at `sum` in `return sum;`.
  const returnSumIdx = src.indexOf("return sum;");
  assert(returnSumIdx >= 0, "found return sum");
  const typeText = takeCString(
    fishc_result_type_at(res, (returnSumIdx + 7) as usize),
  );
  assert(
    typeText !== null && typeText!.includes("i64"),
    `expected i64 type at sum, got ${typeText ?? "null"}`,
  );

  // Out-of-range diagnostic queries fail safely.
  assert(
    fishc_result_diagnostic_severity(res, 0) === 0,
    "out-of-range severity is 0",
  );
  assert(
    fishc_result_diagnostic_line(res, 0) === -1,
    "out-of-range line is -1",
  );
  assert(
    takeCString(fishc_result_diagnostic_code(res, 0)) === null,
    "out-of-range code is null",
  );

  // Free result and verify post-free safety.
  assert(fishc_result_free(res), "first result free succeeds");
  assert(!fishc_result_is_valid(res), "result invalid after free");
  assert(!fishc_result_free(res), "double-free of result returns false");
  assert(!fishc_result_ok(res), "freed result is not ok");
  assert(
    fishc_result_diagnostic_count(res) === -1,
    "freed result diagnostic count is -1",
  );
  assert(
    takeCString(fishc_result_diagnostics_json(res)) === null,
    "freed result diagnostics_json is null",
  );
  assert(
    takeCString(fishc_result_symbols_json(res)) === null,
    "freed result symbols_json is null",
  );
  assert(
    takeCString(fishc_result_type_at(res, 0)) === null,
    "freed result type_at is null",
  );

  assert(fishc_session_free(session), "free session");
});

test("checking invalid Fish source reports structured diagnostics via getters and JSON", () => {
  const session = fishc_session_new();
  const bad = `export function broken(): i64 {
  const x: i64 = "not a number";
  return x;
}
`;
  const res = checkSource(session, "broken.fsh", bad);
  assert(res > 0, "result handle returned for invalid source");
  assert(!fishc_result_ok(res), "invalid source is not ok");

  const count = fishc_result_diagnostic_count(res);
  assert(count >= 1, `expected >= 1 diagnostic, got ${count}`);
  assert(
    fishc_result_diagnostic_severity(res, 0) === 1,
    "first diagnostic is an error (severity 1)",
  );
  assert(
    fishc_result_diagnostic_line(res, 0) === 2,
    `expected line 2, got ${fishc_result_diagnostic_line(res, 0)}`,
  );
  assert(
    fishc_result_diagnostic_column(res, 0) > 0,
    "column is 1-based positive",
  );
  assert(
    fishc_result_diagnostic_start(res, 0) >= 0 &&
      fishc_result_diagnostic_end(res, 0) >=
        fishc_result_diagnostic_start(res, 0),
    "diagnostic byte span is valid",
  );

  const code = takeCString(fishc_result_diagnostic_code(res, 0));
  const msg = takeCString(fishc_result_diagnostic_message(res, 0));
  const file = takeCString(fishc_result_diagnostic_file(res, 0));
  assert(code !== null && code!.startsWith("E"), `unexpected code: ${code ?? "null"}`);
  assert(msg !== null && msg!.length > 0, "message is non-empty");
  assert(
    file !== null && file!.endsWith("broken.fsh"),
    `unexpected file: ${file ?? "null"}`,
  );

  const json = takeCString(fishc_result_diagnostics_json(res));
  assert(json !== null, "diagnostics JSON is non-null");
  assert(
    json!.includes(`"code":"${code!}"`) && json!.includes('"severity":1'),
    `diagnostics JSON missing expected fields:\n${json!}`,
  );

  assert(fishc_result_free(res), "free result");
  assert(fishc_session_free(session), "free session");
});

test("session overlays and fishc_check_file work across disk, memory, and missing files", () => {
  const dir = scratch("fish-embed-");
  const helperPath = join(dir, "helper.fsh");
  const entryPath = join(dir, "entry.fsh");
  write(helperPath, "export function double(n: i64): i64 { return n * 2; }\n");
  write(
    entryPath,
    'import { double } from "./helper.fsh";\nexport function quad(n: i64): i64 { return double(double(n)); }\n',
  );

  const session = fishc_session_new();

  // Check file from disk.
  const r1 = checkFile(session, entryPath);
  assert(r1 > 0 && fishc_result_ok(r1), "disk file checks ok");
  assert(fishc_result_free(r1), "free r1");

  // Override helper in memory with an incompatible return type; checking entry should fail.
  assert(
    setFile(
      session,
      helperPath,
      'export function double(n: i64): string { return "nope"; }\n',
    ),
    "setFile succeeds",
  );
  const r2 = checkFile(session, entryPath);
  assert(r2 > 0 && !fishc_result_ok(r2), "overlay error is caught");
  assert(fishc_result_diagnostic_count(r2) >= 1, "overlay error reported");
  assert(fishc_result_free(r2), "free r2");

  // Remove overlay; checking entry succeeds again.
  assert(removeFile(session, helperPath), "removeFile succeeds");
  const r3 = checkFile(session, entryPath);
  assert(r3 > 0 && fishc_result_ok(r3), "after removing overlay, disk file checks ok");
  assert(fishc_result_free(r3), "free r3");

  // Missing file produces a structured error result rather than crashing.
  const missing = checkFile(session, join(dir, "does-not-exist.fsh"));
  assert(missing > 0, "missing file returns a valid result handle");
  assert(!fishc_result_ok(missing), "missing file result is not ok");
  assert(
    fishc_result_diagnostic_count(missing) === 1,
    "missing file produces 1 diagnostic",
  );
  const missMsg = takeCString(fishc_result_diagnostic_message(missing, 0));
  assert(
    missMsg !== null && missMsg!.includes("cannot read"),
    `missing file message:\n${missMsg ?? "null"}`,
  );
  assert(fishc_result_free(missing), "free missing result");

  assert(fishc_session_free(session), "free session");
  removed(dir);
});

test("fishc_format_source formats valid Fish source and returns NULL on syntax error", () => {
  const formatted = formatSource("export function add(a:i64,b:i64):i64{return a+b;}", 80);
  assert(formatted !== null, "valid source formats");
  same(
    formatted!,
    "export function add(a: i64, b: i64): i64 {\n  return a + b;\n}\n",
    "formatted Fish source",
  );

  const bad = formatSource("export function ( {", 80);
  assert(bad === null, "syntax error returns NULL");
});

test("C-ABI entrypoints reject oversized lengths and NULL pointers with non-zero length safely", () => {
  const session = fishc_session_new();
  const nullP = unsafe { nullPtr<u8>() };
  const sample = Buffer.from("a.fsh", "utf8");
  const sampleP = unsafe { ptrOf(sample[0]) };
  const tooBig: usize = 64 * 1024 * 1024 + 1;
  const wrapped: usize = (-1 as i64) as usize;

  // (NULL, non-zero len) fails safely across all 5 entrypoints.
  assert(
    !fishc_session_set_file(session, nullP, 5, sampleP, 5),
    "set_file rejects null path with non-zero len",
  );
  assert(
    !fishc_session_set_file(session, sampleP, 5, nullP, 5),
    "set_file rejects null source with non-zero len",
  );
  assert(
    !fishc_session_remove_file(session, nullP, 5),
    "remove_file rejects null path with non-zero len",
  );
  assert(
    fishc_check_source(session, nullP, 5, sampleP, 5) === 0,
    "check_source rejects null filename with non-zero len",
  );
  assert(
    fishc_check_source(session, sampleP, 5, nullP, 5) === 0,
    "check_source rejects null source with non-zero len",
  );
  assert(
    fishc_check_file(session, nullP, 5) === 0,
    "check_file rejects null path with non-zero len",
  );
  assert(
    takeCString(fishc_format_source(nullP, 5, 80)) === null,
    "format_source rejects null source with non-zero len",
  );

  // Oversized (MAX_INPUT_BYTES + 1) and wrapped usize max lengths fail safely without panicking.
  for (const badLen of [tooBig, wrapped]) {
    assert(
      !fishc_session_set_file(session, sampleP, badLen, sampleP, 5),
      "set_file rejects oversized path len",
    );
    assert(
      !fishc_session_set_file(session, sampleP, 5, sampleP, badLen),
      "set_file rejects oversized source len",
    );
    assert(
      !fishc_session_remove_file(session, sampleP, badLen),
      "remove_file rejects oversized path len",
    );
    assert(
      fishc_check_source(session, sampleP, badLen, sampleP, 5) === 0,
      "check_source rejects oversized filename len",
    );
    assert(
      fishc_check_source(session, sampleP, 5, sampleP, badLen) === 0,
      "check_source rejects oversized source len",
    );
    assert(
      fishc_check_file(session, sampleP, badLen) === 0,
      "check_file rejects oversized path len",
    );
    assert(
      takeCString(fishc_format_source(sampleP, badLen, 80)) === null,
      "format_source rejects oversized source len",
    );
  }

  // Invalid session handle is rejected before touching C pointers.
  assert(
    !fishc_session_set_file(999999, nullP, 5, nullP, 5),
    "invalid session rejected before reading pointers in set_file",
  );
  assert(
    !fishc_session_remove_file(999999, nullP, 5),
    "invalid session rejected before reading pointer in remove_file",
  );

  // Session remains usable after rejected calls.
  const okRes = checkSource(session, "ok.fsh", "export function f(): i64 { return 1; }\n");
  assert(okRes > 0 && fishc_result_ok(okRes), "session still works after rejected inputs");
  assert(fishc_result_free(okRes), "free okRes");
  assert(fishc_session_free(session), "free session");
});

test("--lib generates a C header with the embeddable C-ABI signatures and compiles cleanly with clang", () => {
  const dir = scratch("fish-embed-hdr-");
  const stub = join(dir, "fishc_stub.fsh");
  write(
    stub,
    `export function fishc_abi_version(): i32 { return 1; }
export function fishc_session_new(): i64 { return 1; }
export function fishc_session_free(session: i64): boolean { return session > 0; }
export function fishc_check_source(session: i64, filename: Ptr<u8>, filename_len: usize, source: Ptr<u8>, source_len: usize): i64 {
  return session > 0 && filename_len >= 0 && source_len >= 0 ? 1 : 0;
}
export function fishc_result_ok(result: i64): boolean { return result > 0; }
export function fishc_result_diagnostic_count(result: i64): i64 { return result > 0 ? 0 : -1; }
export function fishc_result_diagnostics_json(result: i64): MutPtr<u8> { return unsafe { nullPtr<u8>() }; }
export function fishc_result_free(result: i64): boolean { return result > 0; }
export function fishc_string_free(ptr: MutPtr<u8>): void {}
`,
  );
  const out = join(dir, "fishc_embed");
  const built = fishc(dir, ["build", stub, "--lib=static", "-o", out]);
  same(built.err, "", "building stub library with --lib=static");
  assert(built.code === 0, `build exited with ${built.code}`);

  const hdr = read(join(dir, "fishc_embed.h"));
  for (const decl of [
    "#ifndef FISHC_EMBED_H",
    'extern "C" {',
    "int32_t fishc_abi_version(void);",
    "int64_t fishc_session_new(void);",
    "bool fishc_session_free(int64_t session);",
    "int64_t fishc_check_source(int64_t session, const uint8_t *filename, size_t filename_len, const uint8_t *source, size_t source_len);",
    "bool fishc_result_ok(int64_t result);",
    "int64_t fishc_result_diagnostic_count(int64_t result);",
    "uint8_t *fishc_result_diagnostics_json(int64_t result);",
    "bool fishc_result_free(int64_t result);",
    "void fishc_string_free(uint8_t *ptr);",
  ]) {
    assert(hdr.includes(decl), `header missing '${decl}':\n${hdr}`);
  }

  // Compile a C caller against the generated header and static library.
  const cFile = join(dir, "caller.c");
  write(
    cFile,
    `#include <assert.h>
#include "fishc_embed.h"
int main(void) {
  assert(fishc_abi_version() == 1);
  int64_t s = fishc_session_new();
  const char *name = "a.fsh";
  const char *src = "function main() {}";
  int64_t r = fishc_check_source(s, (const uint8_t *)name, 5, (const uint8_t *)src, 18);
  assert(fishc_result_ok(r));
  assert(fishc_result_diagnostic_count(r) == 0);
  fishc_string_free(fishc_result_diagnostics_json(r));
  assert(fishc_result_free(r));
  assert(fishc_session_free(s));
  return 0;
}
`,
  );
  const cc = spawnSync("clang", [
    "-Wall",
    "-Werror",
    cFile,
    join(dir, "libfishc_embed.a"),
    "-lm",
    "-o",
    join(dir, "caller"),
  ]);
  assert(
    cc.status === 0,
    `clang failed compiling C caller:\n${new TextDecoder().decode(cc.stderr)}`,
  );
  const ran = spawnSync(join(dir, "caller"), []);
  assert(ran.status === 0, `C caller exited with ${ran.status ?? -1}`);
  removed(dir);
});
