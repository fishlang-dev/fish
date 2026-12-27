// The runtime's C units, as builds put them together, clean under -Wall -Wextra -Werror and under
// clang's static analyzer in each configuration a build compiles them in, and accepted by the headers
// of the other targets this machine has them for. Units whose library this machine lacks are left out.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { JS_NATIVE } from "../../src/js_native.fsh";
import {
  BROTLI_NATIVE,
  brotliStub,
  imageStub,
  NATIVE,
  PIXELS_NATIVE,
  SQLITE_NATIVE,
  TLS_NATIVE,
  tlsStub,
  UNICODE_NATIVE,
  ZLIB_NATIVE,
  ZONES_NATIVE,
} from "../../src/native.fsh";
import {
  findBrotli,
  findOpenSsl,
  HOST_TARGET,
  isWasm,
  resolveTarget,
  type Target,
  threading,
} from "../../src/target.fsh";
import { root, text, toolchain } from "./support.fsh";

function strict(what: string, source: string, flags: string[]): void {
  const clang = spawnSync(
    "clang",
    [
      "-x",
      "c",
      "-",
      "-fsyntax-only",
      "-pthread",
      "-Wall",
      "-Wextra",
      "-Werror",
      ...flags,
    ],
    { input: source },
  );
  assert(
    clang.status === 0,
    `${what} doesn't compile cleanly:\n${text(clang.stderr)}`,
  );
}

// Whether this clang takes `__attribute__((suppress))`, which FSH_ANALYZER_MEANT marks the runtime's
// known reports with. An older one, as on the Intel Mac runner, reports them anyway.
function marksReports(): boolean {
  const probe = spawnSync("clang", ["-fsyntax-only", "-x", "c", "-"], {
    input: "#if !__has_attribute(suppress)\n#error no suppress\n#endif\n",
  });
  return probe.status === 0;
}

// The analyzer exits 0 whatever it finds, so its reports are read from what it prints.
function analyzed(what: string, source: string, flags: string[]): void {
  const clang = spawnSync(
    "clang",
    ["--analyze", "-x", "c", "-", "-pthread", "-o", "/dev/null", ...flags],
    { input: source },
  );
  const reports = text(clang.stderr);
  assert(
    clang.status === 0 && !reports.includes("warning:"),
    `the analyzer reports on ${what}:\n${reports}`,
  );
}

test(
  "the runtime compiles without a warning, debug and release, with each build's defines",
  () => {
    for (const define of [
      "",
      "-DFSH_LEAK_SITES",
      "-DFSH_PROFILE",
      "-DFSH_HEAP_PROFILE",
      "-DFSH_TRACE_RUNTIME",
    ]) {
      const flags: string[] = define === "" ? [] : [define];
      strict(`the release runtime ${define}`, NATIVE, flags.clone());
      strict(
        `the debug runtime ${define}`,
        `#define FSH_LOCK_ORDER\n${NATIVE}`,
        flags,
      );
    }
  },
  { timeout: 300_000 },
);

test(
  "the runtime with the JS engine's glue, and with TLS or its stub, compiles without a warning",
  () => {
    strict(
      "the runtime with the engine's glue",
      `#define FSH_LOCK_ORDER\n${NATIVE}\n${JS_NATIVE}`,
      ["-I", join(root(), "vendor", "quickjs-ng")],
    );
    strict(
      "the runtime with the TLS stub",
      `${NATIVE}\n${tlsStub('TLS needs "OpenSSL"')}`,
      [],
    );
    const openssl = findOpenSsl(HOST_TARGET);
    if ("compile" in openssl)
      strict(
        "the runtime with TLS",
        `${NATIVE}\n${TLS_NATIVE}`,
        openssl.compile,
      );
  },
  { timeout: 300_000 },
);

test(
  "the zlib, brotli and SQLite units compile without a warning",
  () => {
    strict("the zlib unit", ZLIB_NATIVE, []);
    strict("the SQLite unit", SQLITE_NATIVE, []);
    strict("the brotli stub", brotliStub("brotli is missing"), []);
    const brotli = findBrotli(HOST_TARGET);
    if ("compile" in brotli)
      strict("the brotli unit", BROTLI_NATIVE, brotli.compile);
  },
  { timeout: 120_000 },
);

// `source` checked against `target`'s own headers, nothing generated or linked.
function declared(target: Ref<Target>, what: string, source: string): void {
  const clang = spawnSync(
    target.cc ?? "clang",
    [
      ...target.compile,
      "-x",
      "c",
      "-",
      "-fsyntax-only",
      "-funwind-tables",
      ...threading(target),
      "-I",
      join(root(), "vendor", "quickjs-ng"),
    ],
    { input: source },
  );
  assert(
    clang.status === 0,
    `${what} doesn't compile for ${target.triple}:\n${text(clang.stderr)}`,
  );
}

// The target `triple` names, or the test skipped with what this machine lacks for it.
function targetOrSkip(triple: string, sysroot: string | undefined): Target {
  try {
    return resolveTarget(triple, sysroot);
  } catch (e) {
    skip(e.message);
  }
}

// The runtime's units that need no library, against each of `triples`' headers.
function compilesFor(triples: string[], sysroot: string | undefined): void {
  for (const triple of triples) {
    const target = targetOrSkip(triple, sysroot);
    const wasm = isWasm(triple);
    const debug = `#define FSH_LOCK_ORDER\n${NATIVE}`;
    declared(
      target,
      "the debug runtime",
      `${debug}\n${wasm ? "" : JS_NATIVE}\n${tlsStub("TLS is missing")}`,
    );
    declared(
      target,
      "the release runtime",
      `#define FSH_RELEASE\n#define FSH_FISHC "fishc"\n${NATIVE}`,
    );
    // A WebAssembly build refuses to be profiled.
    if (!wasm)
      for (const define of [
        "FSH_PROFILE",
        "FSH_HEAP_PROFILE",
        "FSH_TRACE_RUNTIME",
        "FSH_LEAK_SITES",
      ])
        declared(
          target,
          `the ${define} runtime`,
          `#define ${define}\n${NATIVE}`,
        );
    declared(target, "the Unicode unit", UNICODE_NATIVE);
    declared(target, "the time zone unit", ZONES_NATIVE);
    declared(target, "the brotli stub", brotliStub("brotli is missing"));
    declared(target, "the image stub", PIXELS_NATIVE + imageStub("none"));
  }
}

test(
  "the runtime compiles against musl's headers",
  () => {
    const arm = toolchain("FISH_TEST_SYSROOT_MUSL_ARM64", "alpine-musl-arm64");
    const amd = toolchain("FISH_TEST_SYSROOT_MUSL_AMD64", "alpine-musl-amd64");
    if (arm === undefined && amd === undefined)
      skip(
        "musl's headers are read from FISH_TEST_SYSROOT_MUSL_ARM64 or _AMD64, or ~/.cache/fish/toolchains",
      );
    if (arm !== undefined) compilesFor(["aarch64-unknown-linux-musl"], arm);
    if (amd !== undefined) compilesFor(["x86_64-unknown-linux-musl"], amd);
  },
  { timeout: 300_000 },
);

test(
  "the runtime compiles against Windows' headers",
  () => {
    const mingw = toolchain("FISH_TEST_LLVM_MINGW", "llvm-mingw-");
    if (mingw === undefined)
      skip(
        "Windows' headers are read from FISH_TEST_LLVM_MINGW, or ~/.cache/fish/toolchains",
      );
    compilesFor(["x86_64-w64-windows-gnu", "aarch64-w64-windows-gnu"], mingw);
  },
  { timeout: 300_000 },
);

test(
  "the runtime compiles against WASI's headers",
  () => {
    compilesFor(["wasm32-wasip1", "wasm32-wasip2"], undefined);
  },
  { timeout: 300_000 },
);

// A test per build of the runtime, since each takes minutes on a slow machine.
test(
  "the analyzer reports nothing on the release runtime",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    analyzed("the release runtime", NATIVE, []);
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the debug runtime with leak sites",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    analyzed(
      "the debug runtime with leak sites",
      `#define FSH_LOCK_ORDER\n${NATIVE}`,
      ["-DFSH_LEAK_SITES"],
    );
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the profiled runtime",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    analyzed("the profiled runtime", NATIVE, ["-DFSH_PROFILE"]);
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the heap-profiled runtime",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    analyzed("the heap-profiled runtime", NATIVE, ["-DFSH_HEAP_PROFILE"]);
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the runtime tracing its timeline",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    analyzed("the runtime tracing its timeline", NATIVE, [
      "-DFSH_TRACE_RUNTIME",
    ]);
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the runtime with the JS engine's glue",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    analyzed(
      "the runtime with the engine's glue",
      `#define FSH_LOCK_ORDER\n${NATIVE}\n${JS_NATIVE}`,
      ["-I", join(root(), "vendor", "quickjs-ng")],
    );
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the runtime with the TLS stub",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    analyzed(
      "the runtime with the TLS stub",
      `${NATIVE}\n${tlsStub('TLS needs "OpenSSL"')}`,
      [],
    );
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the runtime with TLS",
  () => {
    if (!marksReports())
      skip("this clang can't be told a report is meant, so it reports them");
    const openssl = findOpenSsl(HOST_TARGET);
    if ("compile" in openssl)
      analyzed(
        "the runtime with TLS",
        `${NATIVE}\n${TLS_NATIVE}`,
        openssl.compile,
      );
  },
  { timeout: 1_800_000 },
);

test(
  "the analyzer reports nothing on the zlib, brotli and SQLite units",
  () => {
    analyzed("the zlib unit", ZLIB_NATIVE, []);
    analyzed("the SQLite unit", SQLITE_NATIVE, []);
    analyzed("the brotli stub", brotliStub("brotli is missing"), []);
    const brotli = findBrotli(HOST_TARGET);
    if ("compile" in brotli)
      analyzed("the brotli unit", BROTLI_NATIVE, brotli.compile);
  },
  { timeout: 300_000 },
);
