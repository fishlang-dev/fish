import { spawnSync, which as findExecutable } from "std:child_process";
import { createHash } from "std:crypto";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  statSync,
} from "std:fs";
import { basename, dirname, join, resolve } from "std:path";
import { WASM_STACK, type BuildInfo } from "./compilation.fsh";
import {
  UNIKERNEL_TARGETS,
  unikernelArch,
  unikernelToolchain,
} from "./unikernel.fsh";
import { availableParallelism, homedir, tmpdir } from "std:os";

// Build targets: the four v1 platforms and Linux over musl for static binaries, named by their
// Rust triples, and the clang flags that build for one from the host fishc runs on.

export const TARGETS = [
  "aarch64-apple-darwin",
  "x86_64-apple-darwin",
  "aarch64-unknown-linux-gnu",
  "x86_64-unknown-linux-gnu",
  "aarch64-unknown-linux-musl",
  "x86_64-unknown-linux-musl",
  "wasm32-wasip1",
  "wasm32-wasip2",
  "browser",
  "x86_64-w64-windows-gnu",
  "aarch64-w64-windows-gnu",
  "lambda",
  "lambda-arm64",
  "edge",
  "js",
  "thumbv7em-none-eabihf",
  "riscv32imc-unknown-none-elf",
  "unikernel",
  "aarch64-none-unikernel",
  "x86_64-none-unikernel",
];

// A WebAssembly module over WASI preview 1, the same module with a JavaScript loader giving it
// those calls in a page, one answering a request a Workers-style fetch hands it, and a component
// over WASI preview 2.
export const isWasm = (triple: string) =>
  triple === "wasm32-wasip1" ||
  triple === "wasm32-wasip2" ||
  triple === "browser" ||
  triple === "edge";

// An AWS Lambda function's bootstrap: a static Linux executable over musl, zipped.
export const isLambda = (triple: string) =>
  triple === "lambda" || triple === "lambda-arm64";
const lambdaCpu = (triple: string) =>
  triple === "lambda-arm64" ? "aarch64" : "x86_64";

// Windows over the MinGW ABI, with UCRT as its C library.
export const isWindows = (triple: string) =>
  triple.endsWith("-w64-windows-gnu");

// A microcontroller with no OS: a Cortex-M4F or an ESP32-C3's RISC-V core.
export const isBareMetal = (triple: string) =>
  triple === "thumbv7em-none-eabihf" ||
  triple === "riscv32imc-unknown-none-elf";

// A 64-bit bare-metal unikernel image for QEMU or Firecracker.
export const isUnikernel = (triple: string) =>
  UNIKERNEL_TARGETS.includes(triple);

// `compile` goes to every clang compile, and `compile` then `link` to the final link. The host's
// own target has both empty, so its builds and cache keys are what they were before targets.
// `ar` archives a static library: the host's own can't index another OS's objects. `sanitize`
// names the sanitizer a build is instrumented with, if any. `cc` is the clang a target is built
// with, when it isn't the one on PATH. `linker` is the one `--linker` chose, `system` for the
// platform's own; left out, the fastest found is used. `size` optimizes a release build for size
// rather than speed.
// `package` is the directory of the program built, where process.build reads its version and commit.
// `opt` is `--opt`'s level, which replaces the one `--release` or a dev build would choose.
// `ownership` builds the runtime checking that each value it owns is dropped exactly once and
// that a value read through a borrow hasn't been dropped, `--sanitize ownership`.
// `lto` is `--lto`'s mode (`"thin"` when ThinLTO is enabled for multi-unit release builds).
export type Target = {
  triple: string;
  compile: string[];
  link: string[];
  ar: string;
  sanitize?: string;
  cc?: string;
  linker?: string;
  size?: boolean;
  allocator?: string;
  package?: string;
  opt?: string;
  ownership?: boolean;
  lto?: string;
};

export const HOST_TARGET: Target = {
  triple: "",
  compile: [],
  link: [],
  ar: "ar",
};

// The host as a target, made fresh for a caller to own.
export function hostTarget(): Target {
  return { triple: "", compile: [], link: [], ar: "ar" };
}

// A copy of `target` for a caller to own.
export function copyTarget(target: Ref<Target>): Target {
  return {
    triple: target.triple,
    compile: [...target.compile],
    link: [...target.link],
    ar: target.ar,
    sanitize: target.sanitize,
    cc: target.cc,
    linker: target.linker,
    size: target.size,
    allocator: target.allocator,
    package: target.package,
    opt: target.opt,
    ownership: target.ownership,
    lto: target.lto,
  };
}

export const LINKERS = ["system", "lld", "mold", "fish"];

// The linkers searched for when none is chosen, fastest first, by OS. On macOS Apple's own links
// faster than lld, so none is.
const faster = (os: string): string[] =>
  os === "Linux" ? ["mold", "lld"] : [];

// The flags choosing the linker for `target`'s final link: nothing when its own link flags already
// pick one or the platform's is chosen; for a linker chosen, the flag, or an Error when it isn't on
// PATH; for none chosen, the first of the faster ones on PATH, else nothing.
/** @throws {Error} */
export function linkerFlags(
  target: Ref<Target>,
  given?: string,
  which?: (tool: string) => string | null,
): string[] {
  const none: string[] = [];
  if (target.linker === "system") return none;
  const host = given ?? hostTriple();
  const triple = target.triple !== "" ? target.triple : host;
  if (target.linker !== undefined) {
    if (!LINKERS.includes(target.linker))
      throw new Error(
        `fishc: unknown linker '${target.linker}'; use one of ${LINKERS.join(", ")}`,
      );
    if (target.linker === "fish") {
      const effective = triple ?? hostTriple();
      if (effective !== "aarch64-apple-darwin")
        throw new Error(
          `fishc: '--linker fish' currently supports macOS arm64 (aarch64-apple-darwin), not '${effective ?? `${process.platform}/${process.arch}`}'`,
        );
      return none;
    }
  }
  if (target.link.some((f) => f.startsWith("-fuse-ld="))) return none;
  // A target with a clang or a link of its own, such as WebAssembly's or a microcontroller's, keeps
  // the linker that link names.
  const own =
    target.cc !== undefined ||
    (triple !== undefined &&
      (isWasm(triple) ||
        isWindows(triple) ||
        isBareMetal(triple) ||
        isUnikernel(triple) ||
        isLambda(triple)));
  if (target.linker === undefined && own) return none;
  const os = triple === undefined ? "Linux" : osOf(triple);
  const binary = (l: string) => (os === "macOS" ? `ld64.${l}` : `ld.${l}`);
  const found = (l: string) =>
    (which === undefined ? findExecutable(binary(l)) : which(binary(l))) !== null;
  if (target.linker !== undefined) {
    if (!found(target.linker))
      throw new Error(
        `fishc: '--linker ${target.linker}' links with '${binary(target.linker)}', which isn't on PATH; install ${target.linker}, or leave out '--linker' to use the fastest linker found`,
      );
    return [`-fuse-ld=${target.linker}`];
  }
  for (const l of faster(os)) if (found(l)) return [`-fuse-ld=${l}`];
  return none;
}

// Apple's linker gives each link a UUID of its own unless told to be reproducible; lld, mold and GNU
// ld derive theirs from what they write. `chosen` is what `linkerFlags` gave the target.
export function reproducibleFlags(
  target: Ref<Target>,
  chosen: Ref<string[]>,
  given?: string,
): string[] {
  const triple = target.triple !== "" ? target.triple : (given ?? hostTriple());
  const apple =
    triple !== undefined &&
    osOf(triple) === "macOS" &&
    chosen.length === 0 &&
    !target.link.some((f) => f.startsWith("-fuse-ld="));
  return apple ? ["-Wl,-reproducible"] : [];
}

// Linker identical-code folding flags for release builds when the selected linker supports safe
// ICF (`lld` or `mold`). Apple's system linker deduplicates identical functions by default and
// rejects `--icf=safe`, and GNU ld.bfd does not support `--icf=safe`, so both receive no flag.
export function icfFlags(
  target: Ref<Target>,
  chosen: Ref<string[]>,
  release = true,
  given?: string,
): string[] {
  if (!release) return [];
  if (
    target.link.some(
      (f) => f.includes("--icf") || f.includes("-no_deduplicate"),
    )
  )
    return [];
  const triple = target.triple !== "" ? target.triple : (given ?? hostTriple());
  if (
    triple !== undefined &&
    (isWasm(triple) ||
      isWindows(triple) ||
      triple.includes("-windows-") ||
      isBareMetal(triple) ||
      isUnikernel(triple) ||
      isLambda(triple))
  )
    return [];
  const fromChosen = chosen.find((f) => f.startsWith("-fuse-ld="));
  const fromLink = target.link.find((f) => f.startsWith("-fuse-ld="));
  const fuse = fromChosen ?? fromLink;
  if (fuse === "-fuse-ld=lld" || fuse === "-fuse-ld=mold")
    return ["-Wl,--icf=safe"];
  return [];
}

export const LTO_MODES = ["off", "thin"];
export type LtoMode = "off" | "thin";

// Parses `--lto` (`thin` or `off`). Omitted defaults to `"off"` so standard release builds stay
// within peak-memory and incremental-link budgets.
/** @throws {Error} */
export function parseLtoMode(raw: string | undefined): LtoMode {
  if (raw === undefined || raw === "off") return "off";
  if (raw === "thin") return "thin";
  throw new Error(
    `fishc build: unknown LTO mode '${raw}'; use 'thin' or 'off'`,
  );
}

export type ThinLtoCheck = {
  lto: LtoMode;
  release: boolean;
  size: boolean;
  linker?: string;
  target?: string;
  emitC: boolean;
  emitLlvm: boolean;
  emitAsm: boolean;
  emitObj: boolean;
  lib?: string;
  app?: boolean;
  mobile?: boolean;
  python?: boolean;
  pgExtension?: boolean;
  wasmUi?: boolean;
  npm?: boolean;
  addon?: boolean;
};

// Rejects incompatible `--lto=thin` flag combinations before any compilation starts.
/** @throws {Error} */
export function validateThinLto(opts: Ref<ThinLtoCheck>): void {
  if (opts.lto !== "thin") return;
  const modeFlag =
    opts.app === true
      ? "--app"
      : opts.mobile === true
        ? "--mobile"
        : opts.python === true
          ? "--python"
          : opts.pgExtension === true
            ? "--pg-extension"
            : opts.wasmUi === true
              ? "--wasm-ui"
              : opts.npm === true
                ? "--npm"
                : opts.addon === true
                  ? "--addon"
                  : undefined;
  if (modeFlag !== undefined)
    throw new Error(
      `fishc build: '--lto=thin' cannot be combined with '${modeFlag}'`,
    );
  if (opts.emitC)
    throw new Error(
      "fishc build: '--lto=thin' links LLVM bitcode objects and cannot be combined with '--emit-c'",
    );
  if (opts.emitLlvm)
    throw new Error(
      "fishc build: '--lto=thin' links LLVM bitcode objects and cannot be combined with '--emit-llvm'",
    );
  if (opts.emitAsm || opts.emitObj)
    throw new Error(
      `fishc build: '--lto=thin' links LLVM bitcode objects and cannot be combined with '${opts.emitAsm ? "--emit-asm" : "--emit-obj"}'`,
    );
  if (opts.linker === "fish")
    throw new Error(
      "fishc build: '--lto=thin' produces LLVM bitcode objects, which '--linker fish' cannot link; omit '--linker fish' or pass '--lto=off'",
    );
  if (opts.target !== undefined) {
    if (opts.target === "js")
      throw new Error(
        "fishc build: '--lto=thin' cannot be combined with '--target js'",
      );
    if (isWasm(opts.target!))
      throw new Error(
        `fishc build: '--lto=thin' cannot be combined with WebAssembly target '${opts.target!}'`,
      );
    if (isUnikernel(opts.target!))
      throw new Error(
        `fishc build: '--lto=thin' cannot be combined with unikernel target '${opts.target!}'`,
      );
    if (isBareMetal(opts.target!))
      throw new Error(
        `fishc build: '--lto=thin' cannot be combined with bare-metal target '${opts.target!}'`,
      );
  }
  if (opts.size)
    throw new Error(
      "fishc build: '--lto=thin' cannot be combined with '--release=size', which already enables full LTO",
    );
  if (opts.lib !== undefined)
    throw new Error(
      "fishc build: '--lto=thin' applies to an executable clang links, so it doesn't go with '--lib'",
    );
  if (!opts.release)
    throw new Error(
      "fishc build: '--lto=thin' optimizes a release build; add '--release'",
    );
}

// Directory where ThinLTO incremental linker caches are stored.
export function thinLtoCacheDir(base?: string): string {
  return join(base ?? cacheDir(), "thinlto");
}

// Bounded ThinLTO link thread count to keep peak RSS in check on linkers that support `--thinlto-jobs`.
export function thinLtoJobs(cores?: usize): usize {
  const avail = cores ?? (availableParallelism() as usize);
  if (avail <= 1) return 1;
  return avail > 4 ? 4 : avail;
}

// Compile-time flags for Fish IR units when ThinLTO is active on a release build.
export function thinLtoCompileFlags(
  release: boolean,
  target: Ref<Target>,
): string[] {
  return release && target.lto === "thin" ? ["-flto=thin"] : [];
}

// Link-time ThinLTO flags: `-flto=thin` plus the linker's ThinLTO incremental cache directory
// (`-cache_path_lto` for macOS ld64, `--thinlto-cache-dir` for lld) and a bounded thread cap
// (`--thinlto-jobs` for lld).
export function thinLtoLinkFlags(
  target: Ref<Target>,
  chosen: Ref<string[]>,
  release = true,
  given?: string,
  cachePath?: string,
  jobs?: usize,
): string[] {
  if (!release || target.lto !== "thin") return [];
  const triple = target.triple !== "" ? target.triple : (given ?? hostTriple());
  const fromChosen = chosen.find((f) => f.startsWith("-fuse-ld="));
  const fromLink = target.link.find((f) => f.startsWith("-fuse-ld="));
  const fuse = fromChosen ?? fromLink;
  const isMac =
    triple !== undefined ? osOf(triple) === "macOS" : process.platform === "darwin";
  const dir = cachePath ?? thinLtoCacheDir();
  if (fuse === "-fuse-ld=lld") {
    const jobCount = thinLtoJobs(jobs);
    return isMac
      ? [
          "-flto=thin",
          "-Xlinker",
          "-cache_path_lto",
          "-Xlinker",
          dir,
          `-Wl,--thinlto-jobs=${jobCount}`,
        ]
      : [
          "-flto=thin",
          "-Xlinker",
          `--thinlto-cache-dir=${dir}`,
          `-Wl,--thinlto-jobs=${jobCount}`,
        ];
  }
  if (isMac && fuse === undefined)
    return ["-flto=thin", "-Xlinker", "-cache_path_lto", "-Xlinker", dir];
  return ["-flto=thin"];
}

const osOf = (triple: string) =>
  triple.includes("-apple-") ? "macOS" : "Linux";
const musl = (triple: string) => triple.endsWith("-musl");

// The triple of the machine running fishc, if it is one of the targets.
// Whether the running process has musl as its libc. The process is asked rather than the disk: a
// glibc system can have musl's loader installed beside its own. A process on glibc has libc.so.6
// among its mappings, and one on musl doesn't; off Linux there are none to read.
export function runsOnMusl(maps: string = ownMappings()): boolean {
  return maps !== "" && !maps.includes("/libc.so.6");
}

function ownMappings(): string {
  try {
    return readFileSync("/proc/self/maps", "utf8");
  } catch (_e) {
    return "";
  }
}

export function hostTriple(
  platform: string = process.platform,
  arch: string = process.arch,
  onMusl?: boolean,
): string | undefined {
  const cpu =
    arch === "arm64" ? "aarch64" : arch === "x64" ? "x86_64" : undefined;
  if (cpu === undefined) return undefined;
  if (platform === "darwin") return `${cpu}-apple-darwin`;
  if (platform === "linux")
    return `${cpu}-unknown-linux-${(onMusl ?? runsOnMusl()) ? "musl" : "gnu"}`;
  return undefined;
}

// The target `triple` names, built from `host` with `sysroot` when given. A target on another OS
// needs that OS's libraries from a sysroot and lld to link them, as does any other target on a
// Linux host, whose system linker knows one architecture; Apple's linker knows both of its own.
// Linux over the other libc, musl or glibc, needs that libc's sysroot too.
// Throws an Error whose message is the user-facing reason. `host` is the machine's own when left out.
/** @throws {Error} */
export function resolveTarget(
  triple: string | undefined,
  sysroot: string | undefined,
  given?: string,
  which?: (tool: string) => string | null,
  found?: (path: string) => boolean,
): Target {
  if (triple !== undefined && isWasm(triple))
    return wasmTarget(triple, sysroot, which, found);
  if (triple !== undefined && isWindows(triple))
    return windowsTarget(triple, sysroot, found);
  if (triple !== undefined && isBareMetal(triple))
    return bareMetalTarget(triple, which, found);
  if (triple !== undefined && isUnikernel(triple))
    return unikernelTarget(triple, which, found);
  if (triple !== undefined && isLambda(triple))
    return {
      ...staticTarget(
        resolveTarget(
          `${lambdaCpu(triple)}-unknown-linux-musl`,
          sysroot,
          given,
          which,
        ),
      ),
      triple,
    };
  const host = given ?? hostTriple();
  // Cached objects compile in an empty directory of their own, where a relative path means nothing.
  sysroot =
    sysroot !== undefined && sysroot !== "" ? resolve(sysroot) : undefined;
  if (triple === undefined || triple === host)
    return sysroot !== undefined
      ? { ...HOST_TARGET, triple: host ?? "", compile: ["--sysroot", sysroot] }
      : HOST_TARGET;
  if (!TARGETS.includes(triple))
    throw new Error(
      `fishc build: unknown target '${triple}'; use one of ${TARGETS.join(", ")}`,
    );
  const os = osOf(triple);
  const foreign = host === undefined || osOf(host) !== os;
  if ((foreign || musl(triple) !== musl(host!)) && sysroot === undefined) {
    const what = musl(triple)
      ? "a musl sysroot, a directory holding the target's /usr/include and /usr/lib with musl and libgcc (and zlib.h from zlib-dev when using std:zlib), such as the root of an Alpine Linux system with musl-dev and gcc installed"
      : os === "Linux"
        ? "a Linux sysroot, a directory holding the target's /usr/include and /usr/lib with glibc and libgcc"
        : "a macOS SDK, such as the MacOSX.sdk directory from Xcode's command-line tools";
    throw new Error(
      `fishc build: building for ${triple} from ${host !== undefined ? osOf(host) : "this machine"} needs ${what}; give it with --sysroot <dir> or FISH_SYSROOT`,
    );
  }
  const lld = foreign || osOf(host!) === "Linux";
  const linker = os === "Linux" ? "ld.lld" : "ld64.lld";
  if (
    lld &&
    (which === undefined ? findExecutable(linker) : which(linker)) === null
  ) {
    const install =
      host !== undefined && osOf(host) === "macOS"
        ? "'brew install lld'"
        : "your package manager's lld package, such as 'apt install lld'";
    throw new Error(
      `fishc build: building for ${triple} links with lld, and '${linker}' isn't on PATH; install it with ${install}`,
    );
  }
  // The IR names no triple, which clang warns of when given one. A darwin triple names no macOS
  // version, which clang off a Mac reads as one too old for thread-locals; the oldest each
  // architecture's Rust target supports is used, as Rust does.
  const macos: string[] =
    os === "macOS"
      ? [
          `-mmacosx-version-min=${triple.startsWith("x86_64") ? "10.12" : "11.0"}`,
        ]
      : [];
  const roots: string[] = sysroot !== undefined ? ["--sysroot", sysroot] : [];
  const gcc: string[] =
    os === "Linux" && sysroot !== undefined ? sysrootGcc(sysroot, triple) : [];
  const link: string[] = lld ? ["-fuse-ld=lld", ...gcc] : gcc;
  return {
    triple,
    compile: ["-target", triple, "-Wno-override-module", ...macos, ...roots],
    link,
    ar: foreign ? "llvm-ar" : "ar",
  };
}

// The GCC directory in a Linux sysroot holding crtbeginS.o and libgcc.a when the sysroot uses a
// distro vendor triple (such as aarch64-alpine-linux-musl) rather than the target's `unknown`.
function sysrootGcc(sysroot: string, triple: string): string[] {
  const gccDir = join(sysroot, "usr", "lib", "gcc");
  if (!existsSync(gccDir) || existsSync(join(gccDir, triple))) return [];
  const cpu = triple.split("-")[0]!;
  const abi = musl(triple) ? "musl" : "gnu";
  let vendors: string[];
  try {
    vendors = readdirSync(gccDir);
  } catch (_e) {
    return [];
  }
  for (const vendor of vendors) {
    if (!vendor.startsWith(`${cpu}-`) || !vendor.endsWith(`-${abi}`)) continue;
    const vendorDir = join(gccDir, vendor);
    let versions: string[];
    try {
      versions = readdirSync(vendorDir);
    } catch (_e) {
      continue;
    }
    for (const ver of versions) {
      const dir = join(vendorDir, ver);
      if (existsSync(join(dir, "libgcc.a"))) return ["-B", dir, "-L", dir];
    }
  }
  return [];
}

// Where Homebrew's wasi-libc and wasi-runtimes put the sysroot and compiler-rt's builtins.
const WASI_SYSROOTS = [
  "/opt/homebrew/opt/wasi-libc/share/wasi-sysroot",
  "/usr/local/opt/wasi-libc/share/wasi-sysroot",
];
const WASI_RUNTIMES = [
  "/opt/homebrew/opt/wasi-runtimes/share/wasi-runtimes/lib",
  "/usr/local/opt/wasi-runtimes/share/wasi-runtimes/lib",
];

// wasm32-wasip1 over wasi-libc. WASI has no signals, process clocks or mmap of its own, which
// wasi-libc emulates in libraries of their own. The module exports `_start`, linked by wasm-ld with
// compiler-rt's builtins for the 128-bit and float arithmetic LLVM calls out to; clang's own
// resource directory has none for wasm32, so the archive is named on the link. Its stack is 8 MiB,
// as a native thread's is, since deep recursion is ordinary Fish. A wasm32-wasip2 build is a
// component's core module: over wasi-libc's preview 2 build, linked by wasm-ld itself rather than
// the wasm-component-ld clang reaches for there, since wasm-tools makes the component.
/** @throws {Error} */
function wasmTarget(
  triple: string,
  sysroot: string | undefined,
  which?: (tool: string) => string | null,
  found?: (path: string) => boolean,
): Target {
  const exists = (path: string): boolean =>
    found === undefined ? existsSync(path) : found(path);
  const root =
    sysroot !== undefined && sysroot !== ""
      ? resolve(sysroot)
      : WASI_SYSROOTS.find((d) => exists(d));
  if (root === undefined)
    throw new Error(
      `fishc build: building for ${triple} needs a WASI sysroot, wasi-libc's headers and libraries; install it with 'brew install wasi-libc wasi-runtimes', or give one with --sysroot <dir> or FISH_SYSROOT`,
    );
  if ((which === undefined ? findExecutable("wasm-ld") : which("wasm-ld")) === null)
    throw new Error(
      `fishc build: building for ${triple} links with wasm-ld, which isn't on PATH; install it with 'brew install lld', or your package manager's lld package`,
    );
  const wasi = triple === "wasm32-wasip2" ? "wasm32-wasip2" : "wasm32-wasip1";
  if (
    wasi === "wasm32-wasip2" &&
    (which === undefined ? findExecutable("wasm-tools") : which("wasm-tools")) ===
      null
  )
    throw new Error(
      `fishc build: building for ${triple} makes a component with wasm-tools, which isn't on PATH; install it with 'brew install wasm-tools' or 'cargo install wasm-tools'`,
    );
  const builtins = [
    join(root, "lib", wasi, "libclang_rt.builtins-wasm32.a"),
    ...WASI_RUNTIMES.map((d) =>
      join(d, `wasm32-unknown-${wasi.slice(7)}`, "libclang_rt.builtins.a"),
    ),
  ].find((f) => exists(f));
  if (builtins === undefined)
    throw new Error(
      `fishc build: building for ${triple} links compiler-rt's builtins for wasm32, which weren't found; install them with 'brew install wasi-runtimes'`,
    );
  const emulated = [
    "-D_WASI_EMULATED_SIGNAL",
    "-D_WASI_EMULATED_PROCESS_CLOCKS",
    "-D_WASI_EMULATED_GETPID",
    "-D_WASI_EMULATED_MMAN",
  ];
  const libraries = [
    "-lwasi-emulated-signal",
    "-lwasi-emulated-process-clocks",
    "-lwasi-emulated-getpid",
    "-lwasi-emulated-mman",
  ];
  const linker: string[] = wasi === "wasm32-wasip2" ? ["-fuse-ld=lld"] : [];
  return {
    triple,
    compile: [
      "-target",
      wasi,
      "--sysroot",
      root,
      "-Wno-override-module",
      ...emulated,
    ],
    link: [
      ...linker,
      "-nodefaultlibs",
      "-lc",
      ...libraries,
      builtins,
      `-Wl,-z,stack-size=${WASM_STACK}`,
    ],
    ar: "llvm-ar",
  };
}

// Windows through llvm-mingw, a toolchain holding a clang, lld, compiler-rt, libunwind and the
// MinGW-w64 headers and libraries for each CPU, named by --sysroot or FISH_SYSROOT. Its clang reads
// the configuration beside it for a MinGW triple, which links with lld, compiler-rt and libunwind,
// so it builds rather than the clang on PATH. Linked statically, an executable needs no DLL beyond
// the system's own: winpthreads and libunwind are inside it. Winsock, ntdll's AFD calls the reactor
// polls sockets with, and the system's random source are Windows libraries.
/** @throws {Error} */
function windowsTarget(
  triple: string,
  sysroot: string | undefined,
  found?: (path: string) => boolean,
): Target {
  const exists = (path: string): boolean =>
    found === undefined ? existsSync(path) : found(path);
  const cpu = triple.split("-")[0]!;
  const mingw = `${cpu}-w64-mingw32`;
  const get = `download llvm-mingw's ucrt release for this machine from https://github.com/mstorsjo/llvm-mingw/releases, unpack it, and give its directory with --sysroot <dir> or FISH_SYSROOT`;
  if (sysroot === undefined || sysroot === "")
    throw new Error(
      `fishc build: building for ${triple} needs llvm-mingw; ${get}`,
    );
  const root = resolve(sysroot);
  const cc = join(root, "bin", "clang");
  if (!exists(cc) || !exists(join(root, mingw)))
    throw new Error(
      `fishc build: ${root} isn't an llvm-mingw toolchain for ${triple}: it needs bin/clang and ${mingw}; ${get}`,
    );
  return {
    triple,
    compile: [
      "-target",
      triple,
      "-Wno-override-module",
      "-D_WIN32_WINNT=0x0A00",
    ],
    link: ["-static", "-lws2_32", "-lntdll", "-lbcrypt"],
    ar: join(root, "bin", "llvm-ar"),
    cc,
  };
}

// Windows unwinds through SEH, whose tables name a personality of their own: the C personality's
// SEH form, which libunwind gives as GCC does.
export function forTarget(ir: string, target: Ref<Target>): string {
  return isWindows(target.triple)
    ? ir.replaceAll("@__gcc_personality_v0", "@__gcc_personality_seh0")
    : ir;
}

// Homebrew's LLVM, whose clang has the ARM and RISC-V backends Apple's lacks.
const BREW_CLANGS = [
  "/opt/homebrew/opt/llvm/bin/clang",
  "/usr/local/opt/llvm/bin/clang",
];

// Where `gcc` keeps libgcc for a core built with `cpu`, or "" when it can't say.
function libgccOf(gcc: string, cpu: Ref<string[]>): string {
  const asked = spawnSync(gcc, [...cpu, "-print-libgcc-file-name"]);
  return asked.status === 0
    ? new TextDecoder().decode(asked.stdout).trim()
    : "";
}

// A microcontroller build: clang for the core with nothing of the host's, linked by lld with
// libgcc from the GNU bare-metal toolchain, whose helpers do the 64-bit and floating-point
// arithmetic the core has no instructions for.
/** @throws {Error} */
function bareMetalTarget(
  triple: string,
  which?: (tool: string) => string | null,
  found?: (path: string) => boolean,
): Target {
  const exists = (path: string): boolean =>
    found === undefined ? existsSync(path) : found(path);
  const lookup = (tool: string): string | null =>
    which === undefined ? findExecutable(tool) : which(tool);
  const arm = triple.startsWith("thumb");
  const cc =
    process.platform === "darwin"
      ? BREW_CLANGS.find((c) => exists(c))
      : (lookup("clang") ?? undefined);
  if (cc === undefined)
    throw new Error(
      `fishc build: building for ${triple} needs clang with the ${arm ? "ARM" : "RISC-V"} backend, which Apple's clang lacks; install it with 'brew install llvm lld'`,
    );
  if (lookup("ld.lld") === null)
    throw new Error(
      `fishc build: building for ${triple} links with ld.lld, which isn't on PATH; install it with 'brew install lld', or your package manager's lld package`,
    );
  const cpu = arm
    ? ["-mcpu=cortex-m4", "-mthumb", "-mfloat-abi=hard", "-mfpu=fpv4-sp-d16"]
    : ["-march=rv32imc", "-mabi=ilp32"];
  const gccs = arm
    ? ["arm-none-eabi-gcc"]
    : ["riscv64-elf-gcc", "riscv64-unknown-elf-gcc"];
  const gcc = gccs.find((g) => lookup(g) !== null);
  const install = arm
    ? "'brew install arm-none-eabi-gcc', or your package manager's gcc-arm-none-eabi"
    : "'brew install riscv64-elf-gcc', or your package manager's gcc-riscv64-unknown-elf";
  if (gcc === undefined)
    throw new Error(
      `fishc build: building for ${triple} links libgcc from the GNU bare-metal toolchain, and ${gccs.join(" or ")} isn't on PATH; install it with ${install}`,
    );
  const libgcc = libgccOf(gcc!, cpu);
  if (libgcc === "" || !exists(libgcc))
    throw new Error(
      `fishc build: ${gcc!} has no libgcc for ${triple}; install a build of it with multilibs for ${arm ? "Cortex-M4 hard float" : "rv32imc"}`,
    );
  return {
    triple,
    compile: [
      `--target=${arm ? triple : "riscv32-unknown-elf"}`,
      ...cpu,
      "-Wno-override-module",
      "-ffreestanding",
      "-fno-builtin",
      "-fno-exceptions",
      "-ffunction-sections",
      "-fdata-sections",
    ],
    link: ["-nostdlib", "-static", "-fuse-ld=lld", "-Wl,--gc-sections", libgcc],
    ar: "llvm-ar",
    cc,
  };
}

// A 64-bit bare-metal unikernel build for QEMU or Firecracker: freestanding ELF compiled by
// clang and linked by lld with no host libc or OS runtime.
/** @throws {Error} */
function unikernelTarget(
  triple: string,
  which?: (tool: string) => string | null,
  found?: (path: string) => boolean,
): Target {
  const tc = unikernelToolchain(triple, which, found);
  return {
    triple: tc.triple,
    compile: tc.compile,
    link: tc.link,
    ar: tc.ar,
    cc: tc.cc,
  };
}

// The Docker image and platform `fishc test --target` runs a Linux target's tests in: Debian's for
// glibc, as the sysroots are taken from, and Alpine's for musl, whose test builds link statically.
// `user`, `<uid>:<gid>`, is who the container runs as, so what a test writes into the mounts on a
// Linux host stays the user's to delete; Docker Desktop maps a Mac's files itself.
export type TestImage = { image: string; platform: string; user?: string };

// Where tests built for `triple` run from `host`: on this machine when it runs the target's binaries,
// the other Mac architecture's under Rosetta, giving undefined; in Docker for Linux. Throws an Error
// saying why for a target that can't run here.
/** @throws {Error} */
export function testImage(
  triple: string,
  given?: string,
): TestImage | undefined {
  const host = given ?? hostTriple();
  if (triple === "" || triple === host) return undefined;
  if (
    !TARGETS.includes(triple) ||
    triple === "js" ||
    isWasm(triple) ||
    isWindows(triple) ||
    isBareMetal(triple) ||
    isUnikernel(triple) ||
    isLambda(triple)
  ) {
    throw new Error(
      `fishc test: --target runs tests built for macOS or Linux, which ${triple} isn't`,
    );
  }
  const cpu = triple.split("-")[0]!;
  if (osOf(triple) === "macOS") {
    // Rosetta runs x86-64 code on Apple silicon; nothing runs ARM64 code on an Intel Mac.
    if (
      host !== undefined &&
      osOf(host) === "macOS" &&
      (cpu === "x86_64" || host.startsWith("aarch64"))
    )
      return undefined;
    throw new Error(
      `fishc test: tests built for ${triple} run only on a Mac that runs its code; run them on one, or test for a Linux target`,
    );
  }
  return {
    image: musl(triple) ? "alpine:3" : "debian:bookworm",
    platform: `linux/${cpu === "aarch64" ? "arm64" : "amd64"}`,
  };
}

// The flags that give a build threads: none for WebAssembly, whose runtime runs on one.
export function threading(target: Ref<Target>): string[] {
  return isWasm(target.triple) ? [] : ["-pthread"];
}

// `target` linked into one binary with no libc or loader to find at run time. Only musl is: glibc
// can't look up names or users from a static binary.
/** @throws {Error} */
export function staticTarget(target: Target, given?: string): Target {
  const triple = target.triple !== "" ? target.triple : (given ?? hostTriple());
  if (triple === undefined || !musl(triple)) {
    const cpu = triple === undefined ? "x86_64" : triple.split("-")[0]!;
    throw new Error(
      `fishc build: --static links musl into the binary, so it builds only for a musl target; pass --target ${cpu}-unknown-linux-musl with a musl sysroot in --sysroot or FISH_SYSROOT`,
    );
  }
  return { ...target, link: [...target.link, "-static"] };
}

// What a `--dockerfile` image holds beside the binary: the ports it exposes, each `<port>` or
// `<port>/tcp|udp`, and whether it carries CA certificates, which a binary linking TLS needs to
// verify servers.
export type Container = { expose: string[]; certs: boolean };

const CERTS = "/etc/ssl/certs/ca-certificates.crt";

// A container image holding only the static binary at `binary`, built from the directory it's in,
// running as the unprivileged user distroless images name 65532. With `certs`, a first stage
// installs Alpine's CA bundle and the image copies it where OpenSSL is told to look. COPY reads
// `$` as a variable, `*`, `?` and `[` as a pattern, and removes quotes and backslashes, even in its
// JSON form.
/** @throws {Error} */
export function dockerfile(binary: string, container: Ref<Container>): string {
  const name = basename(binary);
  if (/[$*?[\\"']/.test(name))
    throw new Error(
      `fishc build: a Dockerfile reads $, *, ?, [, quotes and \\ in '${name}' specially, so '--dockerfile' can't copy it; choose another name with -o`,
    );
  let lines: string[] = [];
  if (container.certs) {
    lines.push("FROM alpine:3 AS certs");
    lines.push("RUN apk add --no-cache ca-certificates");
  }
  lines.push("FROM scratch");
  if (container.certs) {
    lines.push(`COPY --from=certs ${CERTS} ${CERTS}`);
    lines.push(`ENV SSL_CERT_FILE=${CERTS}`);
  }
  lines.push(`COPY ${JSON.stringify([name, `/${name}`])}`);
  lines.push("USER 65532:65532");
  for (const port of container.expose) {
    const m = /^(\d{1,5})(\/(tcp|udp))?$/.exec(port);
    const n = m === null ? 0 : (Number(m[1]!) ?? 0);
    if (n < 1 || n > 65535)
      throw new Error(
        `fishc build: '--expose ${port}' isn't a port; give a number from 1 to 65535, with '/tcp' or '/udp' after it if you like`,
      );
    lines.push(`EXPOSE ${port}`);
  }
  lines.push(`ENTRYPOINT ${JSON.stringify([`/${name}`])}`);
  return `${lines.join("\n")}\n`;
}

// Where `--dockerfile` writes for `binary`, beside it. A Dockerfile already there is replaced only
// when `--dockerfile` wrote it, for this binary with any options or as fishc once wrote it without
// a user and ports, so a rebuild works and the user's own is kept.
/** @throws {Error | IoError} */
export function dockerfilePath(
  binary: string,
  container: Ref<Container>,
): string {
  const name = basename(binary);
  const _checked = dockerfile(binary, container);
  const at = join(dirname(binary), "Dockerfile");
  // Compared without case, as macOS's file system names files.
  if (name.toLowerCase() === "dockerfile")
    throw new Error(
      `fishc build: '--dockerfile' writes ${at}, which is the binary's own name; choose another name with -o`,
    );
  if (!existsSync(at)) return at;
  const text = readFileSync(at, "utf8");
  let expose: string[] = [];
  for (const line of text.split("\n"))
    if (line.startsWith("EXPOSE ")) expose.push(line.slice(7));
  const earlier: Container = {
    expose,
    certs: text.startsWith("FROM alpine:3 AS certs\n"),
  };
  const legacy = `FROM scratch\nCOPY ${JSON.stringify([name, `/${name}`])}\nENTRYPOINT ${JSON.stringify([`/${name}`])}\n`;
  let ours = text === legacy;
  try {
    ours = ours || dockerfile(binary, earlier) === text;
  } catch (_e) {
    // An EXPOSE line no build would write: someone else's file.
  }
  if (!ours)
    throw new Error(
      `fishc build: '--dockerfile' would replace ${at}, which holds something else; move it, or build into another directory with -o`,
    );
  return at;
}

export const SANITIZERS = [
  "address",
  "thread",
  "undefined",
  "memory",
  "ownership",
];

// The directory where clang keeps its runtime libraries for `triple`, sanitizers' among them.
/** @throws {Error | IoError} */
type RuntimeDir = (triple: string) => string;

/** @throws {Error | IoError} */
function clangRuntimeDir(triple: string): string {
  const done = spawnSync("clang", [`--target=${triple}`, "-print-runtime-dir"]);
  if (done.status !== 0)
    throw new Error(`clang failed:\n${new TextDecoder().decode(done.stderr)}`);
  return new TextDecoder().decode(done.stdout).trim();
}

// Whether clang finds the library `name` among its own for `triple`. A system may keep a runtime
// beside the directory `-print-runtime-dir` names and still link it from there, as Ubuntu 26.04
// does; asked for a file, clang gives its path when it has it and the bare name back when not.
function clangFinds(triple: string, name: string, cc = "clang"): boolean {
  const done = spawnSync(cc, [
    `--target=${triple}`,
    `-print-file-name=${name}`,
  ]);
  if (done.status !== 0) return false;
  const path = new TextDecoder().decode(done.stdout).trim();
  return path !== name && existsSync(path);
}

function clangHasRuntime(
  cc: string,
  triple: string,
  names: Ref<string[]>,
): boolean {
  const rt = spawnSync(cc, [`--target=${triple}`, "-print-runtime-dir"]);
  if (rt.status === 0) {
    const dir = new TextDecoder().decode(rt.stdout).trim();
    if (dir !== "" && names.some((n) => existsSync(join(dir, n)))) return true;
  }
  return names.some((n) => clangFinds(triple, n, cc));
}

// Finds a clang binary that ships libFuzzer (and ASan when requested). Apple's system clang omits
// libFuzzer, so Homebrew LLVM is probed after FISH_CLANG and PATH's clang.
/** @throws {Error | IoError} */
export function findFuzzerClang(asan = true, given?: string): string {
  const triple = given ?? hostTriple();
  if (triple === undefined || musl(triple)) {
    throw new Error(
      `fishc fuzz: libFuzzer isn't available for ${triple ?? "this machine"}`,
    );
  }
  const cpu = triple.split("-")[0]!;
  const darwin = triple.includes("-apple-");
  const fuzzerNames = darwin
    ? ["libclang_rt.fuzzer_osx.a"]
    : ["libclang_rt.fuzzer.a", `libclang_rt.fuzzer-${cpu}.a`];
  const asanNames = darwin
    ? ["libclang_rt.asan_osx_dynamic.dylib"]
    : ["libclang_rt.asan.a", `libclang_rt.asan-${cpu}.a`];
  let candidates: string[] = [];
  const envCc = process.env.FISH_CLANG;
  if (envCc !== undefined && envCc !== "") {
    candidates.push(envCc.includes("/") ? resolve(envCc) : envCc);
  }
  for (const cc of [
    "clang",
    "/opt/homebrew/opt/llvm/bin/clang",
    "/usr/local/opt/llvm/bin/clang",
  ]) {
    if (!candidates.includes(cc)) candidates.push(cc);
  }
  let sawFuzzer = false;
  for (const cc of candidates) {
    let available: boolean;
    if (cc.includes("/")) {
      try {
        available = existsSync(cc) && statSync(cc).isFile();
      } catch (_e) {
        available = false;
      }
    } else {
      available = findExecutable(cc) !== null;
    }
    if (!available) continue;
    if (!clangHasRuntime(cc, triple, fuzzerNames)) continue;
    sawFuzzer = true;
    if (!asan || clangHasRuntime(cc, triple, asanNames)) return cc;
  }
  if (sawFuzzer && asan) {
    throw new Error(
      "fishc fuzz: found libFuzzer clang without an AddressSanitizer runtime; pass --no-asan to fuzz without AddressSanitizer",
    );
  }
  const hint = darwin
    ? "install LLVM with 'brew install llvm' or set FISH_CLANG"
    : "install clang with libFuzzer (e.g. 'apt install clang') or set FISH_CLANG";
  throw new Error(`fishc fuzz: no clang with libFuzzer was found; ${hint}`);
}

// Target flags for coverage-guided fuzzing with libFuzzer (and ASan unless disabled).
export function fuzzerTarget(asan = true): Target {
  const compile = asan
    ? ["-fsanitize=fuzzer-no-link,address", "-fno-omit-frame-pointer"]
    : ["-fsanitize=fuzzer-no-link", "-fno-omit-frame-pointer"];
  const link = asan ? ["-fsanitize=fuzzer,address"] : ["-fsanitize=fuzzer"];
  if (asan) return { triple: "", compile, link, ar: "ar", sanitize: "address" };
  return { triple: "", compile, link, ar: "ar" };
}

// `target` with every compile instrumented by clang's `kind` sanitizer and its runtime linked, so
// the C runtime and std are checked as well as the program. Frame pointers are kept so reports show
// whole stacks. Clang ships the runtimes per target, and none for musl, so a target it has none for
// is refused. Throws an Error whose message is the user-facing reason.
// `ownership` is Fish's own checks rather than clang's, made in the runtime, so it goes beside any
// one of clang's.
/** @throws {Error | IoError} */
export function sanitizedTarget(
  target: Target,
  kinds: string[],
  given?: string,
  runtimeDir?: RuntimeDir,
): Target {
  const unknown = kinds.find((k) => !SANITIZERS.includes(k));
  if (unknown !== undefined)
    throw new Error(
      `fishc build: unknown sanitizer '${unknown}'; use one of ${SANITIZERS.join(", ")}`,
    );
  const ownership = kinds.includes("ownership");
  const clang = kinds.filter((k) => k !== "ownership");
  if (clang.length === 0) return { ...target, ownership: true };
  if (clang.length > 1)
    throw new Error(
      `fishc build: --sanitize takes one sanitizer at a time; ${clang.join(" and ")} can't instrument the same build`,
    );
  const kind = clang[0]!;
  const triple = target.triple !== "" ? target.triple : (given ?? hostTriple());
  if (target.link.includes("-static"))
    throw new Error(
      `fishc build: --sanitize=${kind} links clang's sanitizer runtime, which a --static build can't; leave out one of them`,
    );
  const cpu = triple === undefined ? undefined : triple.split("-")[0];
  const lib =
    kind === "address"
      ? "asan"
      : kind === "thread"
        ? "tsan"
        : kind === "memory"
          ? "msan"
          : "ubsan";
  // Linux keeps UBSan's runtime as the standalone one, the other being for linking into ASan's.
  const linuxLib = kind === "undefined" ? "ubsan_standalone" : lib;
  const names =
    triple !== undefined && triple.includes("-apple-")
      ? [`libclang_rt.${lib}_osx_dynamic.dylib`]
      : [`libclang_rt.${linuxLib}.a`, `libclang_rt.${linuxLib}-${cpu ?? ""}.a`];
  let found = false;
  if (triple !== undefined && !musl(triple)) {
    const dir =
      runtimeDir === undefined ? clangRuntimeDir(triple) : runtimeDir(triple);
    found =
      names.some((n) => existsSync(join(dir, n))) ||
      (runtimeDir === undefined && names.some((n) => clangFinds(triple, n)));
  }
  if (!found)
    throw new Error(
      `fishc build: clang has no ${kind} sanitizer runtime for ${triple ?? "this machine"}; build for a target it has one for, such as the host's own`,
    );
  // Origins make a memory report say where the uninitialized value was allocated, not only where
  // it was read.
  let flags = [`-fsanitize=${kind}`, "-fno-omit-frame-pointer"];
  if (kind === "memory") flags.push("-fsanitize-memory-track-origins");
  return ownership
    ? {
        ...target,
        compile: [...target.compile, ...flags],
        sanitize: kind,
        ownership: true,
      }
    : { ...target, compile: [...target.compile, ...flags], sanitize: kind };
}

// The flags a vendored library's sources compile with: C that shifts and overflows on purpose, and
// calls through pointers of other types, which UBSan would report in every program linking it.
export function vendoredFlags(flags: Ref<string[]>): string[] {
  return flags.includes("-fsanitize=undefined")
    ? [...flags, "-fno-sanitize=undefined"]
    : flags.slice();
}

// Clang's front end marks each function a sanitizer should instrument, and Fish's IR carries no
// such marks, so each definition in `ir` is given one for `target`'s sanitizer. Each is kept out of
// line too: a function inlined into one with no debug info, such as a task's poll, loses its
// lines, and a report would name no .fsh line for it. UBSan's checks are put in by clang's front end
// as it reads C, so IR handed to clang gets none, and only the C units, the runtime and any C a
// program links, are checked under it.
export function instrumented(ir: string, target: Ref<Target>): string {
  if (target.sanitize === undefined || target.sanitize === "undefined")
    return ir;
  const attribute = `sanitize_${target.sanitize!} noinline`;
  return ir.replace(
    /^(define [^\n]*\)(?: (?:local_)?unnamed_addr)?)( uwtable| \{$)/gm,
    `$1 ${attribute}$2`,
  );
}

// Where OpenSSL, or libbrotlienc, is for a target: the flags to compile and link its runtime
// with, or why it isn't there.
export type OpenSsl =
  { compile: string[]; link: string[] } | { missing: string };

const LIBS = ["-lssl", "-lcrypto"];
const INSTALL =
  "install it (brew install openssl@3 on macOS, apt install libssl-dev on Debian and Ubuntu, apk add openssl-dev on Alpine) and build the program again";

// OpenSSL for `target`: on this machine through pkg-config, else Homebrew's openssl@3, else the
// system's headers; for another target or a sysroot, only in the sysroot, never this machine's.
// What pkg-config says a package is compiled and linked with, if it is there and knows.
function pkgConfigFlags(name: string): string[] | undefined {
  if (findExecutable("pkg-config") === null) return undefined;
  const asked = spawnSync("pkg-config", ["--cflags", "--libs", name]);
  if (asked.status !== 0) return undefined;
  return new TextDecoder()
    .decode(asked.stdout)
    .trim()
    .split(/\s+/)
    .filter((f) => f !== "");
}

// Static OpenSSL archives on macOS so binaries do not depend on a runner's Homebrew path.
function openSslArchives(dir: string): string[] | undefined {
  if (process.platform !== "darwin") return undefined;
  const archives = ["libssl.a", "libcrypto.a"].map((name) => join(dir, name));
  if (!archives.every((a) => existsSync(a))) return undefined;
  return [...archives, "-Wl,-dead_strip"];
}

export function findOpenSsl(target: Ref<Target>): OpenSsl {
  const at = target.compile.indexOf("--sysroot");
  const sysroot = at >= 0 ? target.compile[(at + 1) as usize] : undefined;
  if (sysroot !== undefined || target.compile.includes("-target")) {
    if (
      sysroot !== undefined &&
      existsSync(join(sysroot, "usr", "include", "openssl", "ssl.h"))
    )
      return { compile: [], link: [...LIBS] };
    const local =
      sysroot === undefined ? undefined : join(sysroot, "usr", "local");
    if (
      local !== undefined &&
      existsSync(join(local, "include", "openssl", "ssl.h"))
    )
      return {
        compile: ["-I", join(local, "include")],
        link: ["-L", join(local, "lib"), ...LIBS],
      };
    const where =
      sysroot === undefined
        ? "no sysroot was given"
        : `the sysroot ${sysroot} has no OpenSSL headers`;
    return {
      missing: `TLS needs OpenSSL built for ${target.triple}, and ${where}; install OpenSSL's headers and libraries into a sysroot for that target and build the program again`,
    };
  }
  const flags = pkgConfigFlags("openssl");
  if (flags !== undefined) {
    const link = flags.filter((f) => !f.startsWith("-I"));
    const libDir = link.find((f) => f.startsWith("-L"));
    return {
      compile: flags.filter((f) => f.startsWith("-I")),
      link:
        (libDir !== undefined ? openSslArchives(libDir.slice(2)) : undefined) ??
        link,
    };
  }
  for (const dir of [
    "/opt/homebrew/opt/openssl@3",
    "/usr/local/opt/openssl@3",
  ]) {
    if (existsSync(join(dir, "include", "openssl", "ssl.h"))) {
      const lib = join(dir, "lib");
      return {
        compile: ["-I", join(dir, "include")],
        link: openSslArchives(lib) ?? ["-L", lib, ...LIBS],
      };
    }
  }
  if (existsSync("/usr/include/openssl/ssl.h"))
    return { compile: [], link: [...LIBS] };
  return {
    missing: `TLS needs OpenSSL, which wasn't found when this program was built; ${INSTALL}`,
  };
}

const BROTLI = ["-lbrotlienc", "-lbrotlidec", "-lbrotlicommon"];

// What links brotli's static archives in `dir` into a macOS program, when all are there. Every
// program importing std:zlib holds its brotli functions, called or not, and macOS has no brotli of
// its own, so linked as a library it would keep a program that only gzips from starting on another
// Mac. Archived, it goes into the programs that use it and is stripped from the rest.
function brotliArchives(dir: string): string[] | undefined {
  if (process.platform !== "darwin") return undefined;
  const archives = ["enc", "dec", "common"].map((part) =>
    join(dir, `libbrotli${part}.a`),
  );
  if (!archives.every((a) => existsSync(a))) return undefined;
  return [...archives, "-Wl,-dead_strip"];
}

// libbrotlienc for `target`, which std:compress's brotli runtime is compiled and linked with:
// found as OpenSSL is, through pkg-config, Homebrew's prefix or the system's headers, and only in
// the sysroot for another target; or why it isn't there.
export function findBrotli(target: Ref<Target>): OpenSsl {
  const at = target.compile.indexOf("--sysroot");
  const sysroot = at >= 0 ? target.compile[(at + 1) as usize] : undefined;
  if (sysroot !== undefined || target.compile.includes("-target")) {
    if (
      sysroot !== undefined &&
      existsSync(join(sysroot, "usr", "include", "brotli", "encode.h"))
    )
      return { compile: [], link: [...BROTLI] };
    const where =
      sysroot === undefined
        ? "no sysroot was given"
        : `the sysroot ${sysroot} has no brotli headers`;
    return {
      missing: `fishc build: brotli, in std:compress and std:zlib, needs libbrotlienc and libbrotlidec built for ${target.triple}, and ${where}; install brotli's headers and libraries into a sysroot for that target and build the program again`,
    };
  }
  const flags = pkgConfigFlags("libbrotlienc");
  const decoder = pkgConfigFlags("libbrotlidec");
  if (flags !== undefined && decoder !== undefined) {
    const link = [...flags, ...decoder].filter((f) => !f.startsWith("-I"));
    const at = link.find((f) => f.startsWith("-L"));
    return {
      compile: flags.filter((f) => f.startsWith("-I")),
      link:
        (at !== undefined ? brotliArchives(at.slice(2)) : undefined) ?? link,
    };
  }
  for (const dir of ["/opt/homebrew/opt/brotli", "/usr/local/opt/brotli"]) {
    if (existsSync(join(dir, "include", "brotli", "encode.h"))) {
      const lib = join(dir, "lib");
      return {
        compile: ["-I", join(dir, "include")],
        link: brotliArchives(lib) ?? ["-L", lib, ...BROTLI],
      };
    }
  }
  if (existsSync("/usr/include/brotli/encode.h"))
    return { compile: [], link: [...BROTLI] };
  return {
    missing:
      "fishc build: brotli, in std:compress and std:zlib, needs libbrotlienc and libbrotlidec, which weren't found; install brotli (brew install brotli on macOS, apt install libbrotli-dev on Debian and Ubuntu, apk add brotli-dev on Alpine) and build the program again",
  };
}

const ZSTD = ["-lzstd"];

// What links zstd's static archive in `dir` into a macOS program, when it is there. Every
// program importing std:zlib holds its zstd functions, called or not, and macOS has no zstd of
// its own, so linked as a library it would keep a program that only gzips from starting on another
// Mac. Archived, it goes into the programs that use it and is stripped from the rest.
function zstdArchives(dir: string): string[] | undefined {
  if (process.platform !== "darwin") return undefined;
  const archive = join(dir, "libzstd.a");
  if (!existsSync(archive)) return undefined;
  return [archive, "-Wl,-dead_strip"];
}

// libzstd for `target`, which std:compress's, fetch's and std:zlib's zstd runtime is compiled and
// linked with: found as brotli is, through pkg-config, Homebrew's prefix or the system's headers,
// and only in the sysroot for another target; or why it isn't there.
export function findZstd(target: Ref<Target>): OpenSsl {
  const at = target.compile.indexOf("--sysroot");
  const sysroot = at >= 0 ? target.compile[(at + 1) as usize] : undefined;
  if (sysroot !== undefined || target.compile.includes("-target")) {
    if (
      sysroot !== undefined &&
      existsSync(join(sysroot, "usr", "include", "zstd.h"))
    )
      return { compile: [], link: [...ZSTD] };
    const where =
      sysroot === undefined
        ? "no sysroot was given"
        : `the sysroot ${sysroot} has no zstd headers`;
    return {
      missing: `fishc build: zstd, in std:compress and std:zlib, needs libzstd built for ${target.triple}, and ${where}; install zstd's headers and libraries into a sysroot for that target and build the program again`,
    };
  }
  const flags = pkgConfigFlags("libzstd");
  if (flags !== undefined) {
    const link = flags.filter((f) => !f.startsWith("-I"));
    const at = link.find((f) => f.startsWith("-L"));
    return {
      compile: flags.filter((f) => f.startsWith("-I")),
      link: (at !== undefined ? zstdArchives(at.slice(2)) : undefined) ?? link,
    };
  }
  for (const dir of ["/opt/homebrew/opt/zstd", "/usr/local/opt/zstd"]) {
    if (existsSync(join(dir, "include", "zstd.h"))) {
      const lib = join(dir, "lib");
      return {
        compile: ["-I", join(dir, "include")],
        link: zstdArchives(lib) ?? ["-L", lib, ...ZSTD],
      };
    }
  }
  if (existsSync("/usr/include/zstd.h"))
    return { compile: [], link: [...ZSTD] };
  return {
    missing:
      "fishc build: zstd, in std:compress and std:zlib, needs libzstd, which wasn't found; install zstd (brew install zstd on macOS, apt install libzstd-dev on Debian and Ubuntu, apk add zstd-dev on Alpine) and build the program again",
  };
}

const IMAGE_LIBS = ["-lturbojpeg", "-lpng16", "-lwebp"];

// libjpeg-turbo, libpng and libwebp for `target`, which std:image's codecs are compiled and linked
// with: found as brotli is, through pkg-config, Homebrew's prefixes or the system's headers, and
// only in the sysroot for another target; or why they aren't there.
export function findImageCodecs(target: Ref<Target>): OpenSsl {
  const headers = ["turbojpeg.h", "png.h", join("webp", "encode.h")];
  const at = target.compile.indexOf("--sysroot");
  const sysroot = at >= 0 ? target.compile[(at + 1) as usize] : undefined;
  if (sysroot !== undefined || target.compile.includes("-target")) {
    if (
      sysroot !== undefined &&
      headers.every((h) => existsSync(join(sysroot, "usr", "include", h)))
    )
      return { compile: [], link: [...IMAGE_LIBS] };
    const where =
      sysroot === undefined
        ? "no sysroot was given"
        : `the sysroot ${sysroot} lacks their headers`;
    return {
      missing: `fishc build: std:image needs libjpeg-turbo, libpng and libwebp built for ${target.triple}, and ${where}; install them into a sysroot for that target and build the program again`,
    };
  }
  const flags = pkgConfigFlags("libturbojpeg libpng libwebp");
  if (flags !== undefined)
    return {
      compile: flags.filter((f) => f.startsWith("-I")),
      link: flags.filter((f) => !f.startsWith("-I")),
    };
  let compile: string[] = [];
  let link: string[] = [];
  const homes: [string, string][] = [
    ["jpeg-turbo", "turbojpeg.h"],
    ["libpng", "png.h"],
    ["webp", join("webp", "encode.h")],
  ];
  for (const [name, header] of homes) {
    const dir = ["/opt/homebrew/opt", "/usr/local/opt"]
      .map((d) => join(d, name))
      .find((d) => existsSync(join(d, "include", header)));
    if (dir !== undefined) {
      compile.push("-I");
      compile.push(join(dir, "include"));
      link.push("-L");
      link.push(join(dir, "lib"));
    } else if (!existsSync(join("/usr/include", header))) {
      return {
        missing:
          "fishc build: std:image needs libjpeg-turbo, libpng and libwebp, which weren't all found; install them (brew install jpeg-turbo libpng webp on macOS, apt install libturbojpeg0-dev libpng-dev libwebp-dev on Debian and Ubuntu, apk add libjpeg-turbo-dev libpng-dev libwebp-dev on Alpine) and build the program again",
      };
    }
  }
  return { compile, link: [...link, ...IMAGE_LIBS] };
}

export const ALLOCATORS = ["mimalloc", "jemalloc", "fish"];

// The allocator `fsh_rt_alloc` is built over when `--allocator` names one: found as OpenSSL is,
// through pkg-config, Homebrew's prefix or the system's headers, and only in the sysroot for
// another target; or why it isn't there. jemalloc's header is jemalloc/jemalloc.h. The built-in
// Fish allocator is compiled from src/runtime/fish/alloc.fsh and needs no external libraries.
export function findAllocator(target: Ref<Target>, name: string): OpenSsl {
  if (name === "fish") return { compile: [], link: [] };
  const header =
    name === "jemalloc" ? join("jemalloc", "jemalloc.h") : "mimalloc.h";
  const libs = [`-l${name}`];
  const at = target.compile.indexOf("--sysroot");
  const sysroot = at >= 0 ? target.compile[(at + 1) as usize] : undefined;
  if (sysroot !== undefined || target.compile.includes("-target")) {
    if (
      sysroot !== undefined &&
      existsSync(join(sysroot, "usr", "include", header))
    )
      return { compile: [], link: libs };
    const where =
      sysroot === undefined
        ? "no sysroot was given"
        : `the sysroot ${sysroot} has no ${name} headers`;
    return {
      missing: `fishc build: '--allocator=${name}' needs ${name} built for ${target.triple}, and ${where}; install ${name}'s headers and libraries into a sysroot for that target and build the program again`,
    };
  }
  const flags = pkgConfigFlags(name);
  if (flags !== undefined)
    return {
      compile: flags.filter((f) => f.startsWith("-I")),
      link: flags.filter((f) => !f.startsWith("-I")),
    };
  for (const dir of [`/opt/homebrew/opt/${name}`, `/usr/local/opt/${name}`]) {
    if (existsSync(join(dir, "include", header)))
      return {
        compile: ["-I", join(dir, "include")],
        link: ["-L", join(dir, "lib"), ...libs],
      };
  }
  if (existsSync(join("/usr/include", header)))
    return { compile: [], link: libs };
  const apt = name === "jemalloc" ? "libjemalloc-dev" : "libmimalloc-dev";
  return {
    missing: `fishc build: '--allocator=${name}' needs ${name}, which wasn't found; install it (brew install ${name} on macOS, apt install ${apt} on Debian and Ubuntu, apk add ${name}-dev on Alpine) and build the program again`,
  };
}

// The flags of a build instrumented for profile-guided optimization: running it writes
// default.profraw in its working directory. Fish hands clang IR, so the instrumentation is
// LLVM's IR-level kind; clang's front-end kind would find no source to count.
export const PGO_INSTRUMENT = [
  "-fprofile-generate",
  "-Xclang",
  "-fprofile-instrument-path=default.profraw",
];

// `target` tuned for a small binary: whole-program LTO, every function and global in a section of
// its own so the link drops the ones nothing reaches, and the symbol table stripped. Backtraces
// name frames from the runtime's own records, so stripping keeps them.
export function sizeTarget(target: Target): Target {
  const apple =
    target.triple === ""
      ? process.platform === "darwin"
      : target.triple.includes("-apple-");
  const strip = apple
    ? ["-Wl,-dead_strip", "-Wl,-x", "-Wl,-S"]
    : ["-Wl,--gc-sections", "-Wl,-s"];
  return {
    ...target,
    compile: [
      ...target.compile,
      "-flto",
      "-ffunction-sections",
      "-fdata-sections",
    ],
    link: [...target.link, ...strip],
    size: true,
  };
}

// `target` compiling for the CPU `cpu`, `native` for this machine's: `-mcpu` on Arm, where clang
// reads it as both the architecture and the tuning, and `-march` elsewhere, as Rust's target-cpu
// does. clang is asked first, so a CPU it doesn't know for the target fails before any build.
// Throws an Error whose message is the user-facing reason.
/** @throws {Error} */
export function cpuTarget(target: Target, cpu: string, cc = "clang"): Target {
  const triple = target.triple === "" ? (hostTriple() ?? "") : target.triple;
  if (cpu === "native" && triple !== hostTriple())
    throw new Error(
      `fishc build: '--target-cpu native' is the CPU of the machine building, which a ${triple} build doesn't run on; name the target's CPU instead`,
    );
  const flag = `${/^(aarch64|arm64|arm|thumb)/.test(triple) ? "-mcpu" : "-march"}=${cpu}`;
  if (
    !/^[A-Za-z0-9][\w.+-]*$/.test(cpu) ||
    !clangAccepts(cc, [...target.compile, flag])
  )
    throw new Error(
      `fishc build: '--target-cpu ${cpu}' isn't a CPU clang knows for ${triple}; 'clang --target=${triple} --print-supported-cpus' lists them`,
    );
  return withFlags(target, [flag]);
}

function clangAccepts(cc: string, flags: string[]): boolean {
  return (
    spawnSync(cc, [...flags, "-x", "c", "-fsyntax-only", "/dev/null"])
      .status === 0
  );
}

// `target` with `flags` added to every clang call it makes, the runtime's and the link's included.
export function withFlags(target: Target, flags: string[]): Target {
  return { ...target, compile: [...target.compile, ...flags] };
}

// The LLVM tool `name`, such as llvm-profdata, of the clang that builds, else the one on PATH, else
// Xcode's on macOS.
export function llvmTool(name: string): string | undefined {
  const beside = new TextDecoder()
    .decode(spawnSync("clang", [`-print-prog-name=${name}`]).stdout)
    .trim();
  if (beside.startsWith("/") && existsSync(beside)) return beside;
  const onPath = findExecutable(name);
  if (onPath !== null) return onPath;
  if (process.platform !== "darwin") return undefined;
  const found = spawnSync("xcrun", ["-f", name]);
  const path = new TextDecoder().decode(found.stdout).trim();
  return found.status === 0 && path !== "" ? path : undefined;
}

// The flags of a release build optimized with `profiles`: raw profiles from instrumented runs, an
// indexed .profdata, or several of either, merged by llvm-profdata into one kept under the
// cache by its digest, so cached objects built from a profile never outlive a change to it.
/** @throws {Error | IoError} */
export function pgoUse(profiles: Ref<string[]>): string[] {
  for (const p of profiles)
    if (!existsSync(p))
      throw new Error(
        `fishc build: the profile '${p}' doesn't exist; build with '--pgo-instrument', run the program it writes, and pass the default.profraw the run leaves`,
      );
  const tool = llvmTool("llvm-profdata");
  if (tool === undefined)
    throw new Error(
      "fishc build: '--pgo' merges profiles with llvm-profdata, which wasn't found beside clang or on PATH; install LLVM (apt install llvm on Debian and Ubuntu, or Xcode's command line tools on macOS) and put its bin directory on PATH",
    );
  const dir = join(cacheDir(), "pgo");
  mkdirSync(dir, { recursive: true });
  const merging = join(dir, `merging-${process.pid}.profdata`);
  const merged = spawnSync(tool, ["merge", "-o", merging, ...profiles]);
  if (merged.status !== 0)
    throw new Error(
      `fishc build: llvm-profdata couldn't merge the profiles:\n${new TextDecoder().decode(merged.stderr).trim()}`,
    );
  const digest = createHash("sha256")
    .update(readFileSync(merging))
    .digest("hex")
    .slice(0, 16);
  const kept = join(dir, `${digest}.profdata`);
  renameSync(merging, kept);
  // A function the profile doesn't know, or knows from other code, is optimized without it.
  return [
    `-fprofile-use=${kept}`,
    "-Wno-profile-instr-unprofiled",
    "-Wno-profile-instr-out-of-date",
    "-Wno-backend-plugin",
  ];
}

// The OS, CPU and libc `std:build` names for a build of `info`.
export function buildFacts(info: Ref<BuildInfo>): {
  os: string;
  arch: string;
  libc: string;
} {
  const triple = info.triple !== "" ? info.triple : (hostTriple() ?? "");
  if (isWasm(triple)) return { os: "wasi", arch: "wasm32", libc: "wasi" };
  if (isUnikernel(triple))
    return { os: "linux", arch: unikernelArch(triple), libc: "musl" };
  if (isLambda(triple))
    return { os: "linux", arch: lambdaCpu(triple), libc: "musl" };
  if (isWindows(triple))
    return {
      os: "windows",
      arch: triple.startsWith("x86_64") ? "x86_64" : "aarch64",
      libc: "ucrt",
    };
  const os = triple.includes("-apple-") ? "macos" : "linux";
  const arch = triple.startsWith("x86_64") ? "x86_64" : "aarch64";
  const libc = triple.includes("-apple-")
    ? "darwin"
    : triple.endsWith("-musl")
      ? "musl"
      : "gnu";
  return { os, arch, libc };
}

// The source of `std:build` for a build of `info`: the target's OS, CPU and libc, whether it is a
// release build, and the `--flag`s it was given, as constants a `comptime` condition reads.
export function buildModule(info: Ref<BuildInfo>): string {
  const { os, arch, libc } = buildFacts(info);
  const names = info.flags.map((f) => JSON.stringify(f.name)).join(", ");
  const values = info.flags
    .map((f) => (f.value === null ? "null" : JSON.stringify(f.value)))
    .join(", ");
  return `
export type Os = "macos" | "linux" | "wasi" | "windows";
export type Arch = "x86_64" | "aarch64" | "wasm32";
export type Libc = "darwin" | "gnu" | "musl" | "wasi" | "ucrt";
export const target: { os: Os; arch: Arch; libc: Libc; release: boolean } = { os: "${os}", arch: "${arch}", libc: "${libc}", release: ${info.release} };
// The build's --flag options, by name: a bare --flag name has no value, so get gives null for it.
export class BuildFlags {
  names: string[];
  values: (string | null)[];
  constructor(names: string[], values: (string | null)[]) {
    this.names = names;
    this.values = values;
  }
  has(name: string): boolean {
    for (const n of this.names) if (n === name) return true;
    return false;
  }
  get(name: string): string | null {
    for (let i: usize = 0; i < this.names.length; i++) if (this.names[i] === name) return this.values[i];
    return null;
  }
}
export const flags: BuildFlags = new BuildFlags([${names}], [${values}]);
`;
}

// FISH_CACHE_DIR, else the user's cache directory, else the system's temporary one.
export function cacheDir(): string {
  const given = process.env.FISH_CACHE_DIR;
  if (given !== undefined && given !== "") return given;
  const xdg = process.env.XDG_CACHE_HOME;
  const home = homedir();
  const base =
    xdg !== undefined && xdg !== ""
      ? xdg
      : home !== ""
        ? join(home, ".cache")
        : tmpdir();
  return join(base, "fish");
}
