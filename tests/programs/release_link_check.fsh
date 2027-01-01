// Linked-library check for release and stage 0 tarballs: Formula/fishc.rb dependency parsing,
// macOS otool -L parsing, and Linux readelf -d parsing.
// expect: formula arm64-darwin: openssl@4
// expect: formula x64-darwin: openssl@3
// expect: formula arm64-linux: openssl@3
// expect: formula x64-linux: openssl@3
// expect: formula build-only skipped: openssl@3
// expect: darwin clean: ok
// expect: darwin brotli: /opt/homebrew/opt/brotli/lib/libbrotlidec.1.dylib,/opt/homebrew/Cellar/brotli/1.1.0/lib/libbrotlicommon.1.dylib
// expect: darwin x64 openssl3: ok
// expect: darwin x64 wrong openssl: /opt/homebrew/opt/openssl@4/lib/libssl.4.dylib
// expect: linux clean: ok
// expect: linux unexpected: libbrotlidec.so.1,libbrotlienc.so.1,libfoo.so.9
// expect: linux no-formula openssl: libssl.so.3,libcrypto.so.3
import { readFileSync } from "std:fs";
import { join, resolve } from "std:path";
import {
  formulaDeps,
  parseOtoolL,
  parseReadelfD,
  unexpectedLibs,
} from "../../scripts/linkcheck.fsh";

function main(): void throws IoError {
  const root = resolve(import.meta.dir, "..", "..");
  const formula = readFileSync(join(root, "Formula", "fishc.rb"), "utf8");

  const armDarwin = formulaDeps(formula, "darwin", "arm64");
  const x64Darwin = formulaDeps(formula, "darwin", "x64");
  const armLinux = formulaDeps(formula, "linux", "arm64");
  const x64Linux = formulaDeps(formula, "linux", "x64");

  console.log(`formula arm64-darwin: ${armDarwin.join(",")}`);
  console.log(`formula x64-darwin: ${x64Darwin.join(",")}`);
  console.log(`formula arm64-linux: ${armLinux.join(",")}`);
  console.log(`formula x64-linux: ${x64Linux.join(",")}`);

  const sampleFormula = [
    "class Fishc < Formula",
    '  depends_on "cmake" => :build',
    "  on_macos do",
    '    depends_on "openssl@3"',
    "  end",
    "end",
  ].join("\n");
  console.log(
    `formula build-only skipped: ${formulaDeps(sampleFormula, "darwin", "arm64").join(",")}`,
  );

  const darwinCleanOut = [
    "/tmp/dist/fishc/bin/fishc:",
    "\t/tmp/dist/fishc/bin/fishc (compatibility version 0.0.0, current version 0.0.0)",
    "\t@rpath/fishc (compatibility version 0.0.0, current version 0.0.0)",
    "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1359.0.0)",
    "\t/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation (compatibility version 150.0.0, current version 2420.0.0)",
    "\t/opt/homebrew/opt/openssl@4/lib/libssl.4.dylib (compatibility version 4.0.0, current version 4.0.0)",
    "\t/opt/homebrew/opt/openssl@4/lib/libcrypto.4.dylib (compatibility version 4.0.0, current version 4.0.0)",
    "\t/usr/lib/libz.1.dylib (compatibility version 1.0.0, current version 1.2.12)",
    "\t/usr/lib/libsqlite3.dylib (compatibility version 9.0.0, current version 406.0.0)",
  ].join("\n");
  const darwinCleanLibs = parseOtoolL(
    darwinCleanOut,
    "/tmp/dist/fishc/bin/fishc",
  );
  const darwinCleanBad = unexpectedLibs(darwinCleanLibs, "darwin", armDarwin);
  console.log(
    `darwin clean: ${darwinCleanBad.length === 0 ? "ok" : darwinCleanBad.join(",")}`,
  );

  const darwinBrotliOut = [
    "/tmp/dist/fishc/bin/fishc:",
    "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1359.0.0)",
    "\t/opt/homebrew/opt/openssl@4/lib/libssl.4.dylib (compatibility version 4.0.0, current version 4.0.0)",
    "\t/opt/homebrew/opt/brotli/lib/libbrotlidec.1.dylib (compatibility version 1.0.0, current version 1.1.0)",
    "\t/opt/homebrew/Cellar/brotli/1.1.0/lib/libbrotlicommon.1.dylib (compatibility version 1.0.0, current version 1.1.0)",
  ].join("\n");
  const darwinBrotliBad = unexpectedLibs(
    parseOtoolL(darwinBrotliOut, "/tmp/dist/fishc/bin/fishc"),
    "darwin",
    armDarwin,
  );
  console.log(`darwin brotli: ${darwinBrotliBad.join(",")}`);

  const darwinX64Out = [
    "/tmp/fishc:",
    "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1359.0.0)",
    "\t/usr/local/opt/openssl@3/lib/libssl.3.dylib (compatibility version 3.0.0, current version 3.0.0)",
    "\t/usr/local/opt/openssl@3/lib/libcrypto.3.dylib (compatibility version 3.0.0, current version 3.0.0)",
  ].join("\n");
  const darwinX64Bad = unexpectedLibs(
    parseOtoolL(darwinX64Out, "/tmp/fishc"),
    "darwin",
    x64Darwin,
  );
  console.log(
    `darwin x64 openssl3: ${darwinX64Bad.length === 0 ? "ok" : darwinX64Bad.join(",")}`,
  );

  const darwinX64WrongOut = [
    "/tmp/fishc:",
    "\t/opt/homebrew/opt/openssl@4/lib/libssl.4.dylib (compatibility version 4.0.0, current version 4.0.0)",
  ].join("\n");
  const darwinX64WrongBad = unexpectedLibs(
    parseOtoolL(darwinX64WrongOut, "/tmp/fishc"),
    "darwin",
    x64Darwin,
  );
  console.log(`darwin x64 wrong openssl: ${darwinX64WrongBad.join(",")}`);

  const linuxCleanOut = [
    "Dynamic section at offset 0x2f1d80 contains 29 entries:",
    "  Tag        Type                         Name/Value",
    " 0x0000000000000001 (NEEDED)             Shared library: [libssl.so.3]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libcrypto.so.3]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libz.so.1]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libsqlite3.so.0]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libm.so.6]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libpthread.so.0]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libdl.so.2]",
    " 0x0000000000000001 (NEEDED)             Shared library: [librt.so.1]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libgcc_s.so.1]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libstdc++.so.6]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]",
    " 0x0000000000000001 (NEEDED)             Shared library: [ld-linux-x86-64.so.2]",
    " 0x000000000000000c (INIT)               0x1000",
  ].join("\n");
  const linuxCleanBad = unexpectedLibs(
    parseReadelfD(linuxCleanOut),
    "linux",
    x64Linux,
  );
  console.log(
    `linux clean: ${linuxCleanBad.length === 0 ? "ok" : linuxCleanBad.join(",")}`,
  );

  const linuxBadOut = [
    " 0x0000000000000001 (NEEDED)             Shared library: [libssl.so.3]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libbrotlidec.so.1]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libbrotlienc.so.1]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libfoo.so.9]",
    " 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]",
  ].join("\n");
  const linuxBad = unexpectedLibs(
    parseReadelfD(linuxBadOut),
    "linux",
    x64Linux,
  );
  console.log(`linux unexpected: ${linuxBad.join(",")}`);

  const emptyDeps: string[] = [];
  const linuxNoFormulaBad = unexpectedLibs(
    parseReadelfD(linuxCleanOut),
    "linux",
    emptyDeps,
  );
  console.log(`linux no-formula openssl: ${linuxNoFormulaBad.join(",")}`);
}
