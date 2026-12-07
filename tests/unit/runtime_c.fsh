// The runtime's C units, as builds put them together, clean under -Wall -Wextra -Werror in each
// configuration a build compiles them in. Units whose library this machine lacks are left out.
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { JS_NATIVE } from "../../src/js_native.fsh";
import { BROTLI_NATIVE, brotliStub, NATIVE, SQLITE_NATIVE, TLS_NATIVE, tlsStub, ZLIB_NATIVE } from "../../src/native.fsh";
import { findBrotli, findOpenSsl, HOST_TARGET } from "../../src/target.fsh";
import { root, text } from "./support.fsh";

function strict(what: string, source: string, flags: string[]): void {
  const clang = spawnSync("clang", ["-x", "c", "-", "-fsyntax-only", "-pthread", "-Wall", "-Wextra", "-Werror", ...flags], { input: source });
  assert(clang.status === 0, `${what} doesn't compile cleanly:\n${text(clang.stderr)}`);
}

test("the runtime compiles without a warning, debug and release, with each build's defines", () => {
  for (const define of ["", "-DFSH_LEAK_SITES", "-DFSH_PROFILE", "-DFSH_HEAP_PROFILE"]) {
    const flags = define === "" ? [] : [define];
    strict(`the release runtime ${define}`, NATIVE, flags);
    strict(`the debug runtime ${define}`, `#define FSH_LOCK_ORDER\n${NATIVE}`, flags);
  }
}, { timeout: 300_000 });

test("the runtime with the JS engine's glue, and with TLS or its stub, compiles without a warning", () => {
  strict("the runtime with the engine's glue", `#define FSH_LOCK_ORDER\n${NATIVE}\n${JS_NATIVE}`, ["-I", join(root(), "vendor", "quickjs-ng")]);
  strict("the runtime with the TLS stub", `${NATIVE}\n${tlsStub("TLS needs \"OpenSSL\"")}`, []);
  const openssl = findOpenSsl(HOST_TARGET);
  if ("compile" in openssl) strict("the runtime with TLS", `${NATIVE}\n${TLS_NATIVE}`, openssl.compile);
}, { timeout: 300_000 });

test("the zlib, brotli and SQLite units compile without a warning", () => {
  strict("the zlib unit", ZLIB_NATIVE, []);
  strict("the SQLite unit", SQLITE_NATIVE, []);
  strict("the brotli stub", brotliStub("brotli is missing"), []);
  const brotli = findBrotli(HOST_TARGET);
  if ("compile" in brotli) strict("the brotli unit", BROTLI_NATIVE, brotli.compile);
}, { timeout: 120_000 });
