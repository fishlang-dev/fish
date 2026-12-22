# Vendored code

Third-party code compiled into Fish programs' runtimes, and into fishc itself. Each directory
keeps its own licence file, and the licences are compatible with Fish's MIT / Apache-2.0 dual licence.

## llvm-libc

The correctly rounded double-precision `acos`, `asin`, `atan`, `atan2`, `cbrt`, `cos`, `exp`,
`expm1`, `hypot`, `log`, `log10`, `log1p`, `log2`, `pow`, `sin` and `tan` from LLVM's libc,
used header-only through `libc/shared/math`.

- Source: https://github.com/llvm/llvm-project/tree/013c9d52306cde292ed9f3c71e1c43f83152cd29/libc
- Licence: Apache-2.0 WITH LLVM-exception (`llvm-libc/LICENSE.TXT`)
- Contents: the transitive `#include` closure of `libc/shared/math/<function>.h` for those
  functions, at upstream paths, minus the OS and architecture directories Fish doesn't target
  (baremetal, FreeBSD, Fuchsia, GPU, UEFI, Windows, 32-bit ARM, i386, RISC-V, Hexagon).
- Local change: `libc/src/__support/math/atan.h`. The tiny-argument shortcut was taken for
  |x| < 2^-26, but it is only correctly rounded while |x|^3/3 < ulp(x)/2, which fails near the
  top of [2^-27, 2^-26). For example, `atan(-0x1.f25ad7d5bc1ebp-27)` rounded the wrong way. The
  shortcut now applies below 2^-27, and that binade takes the general path. This should go
  upstream.

## core-math

The correctly rounded double-precision `acosh`, `asinh`, `atanh`, `cosh`, `sinh` and `tanh`
from the CORE-MATH project. LLVM libc has no double versions of these.

- Source: https://gitlab.inria.fr/core-math/core-math/-/tree/0ce0cbc15935e24c656280e5a46c34e89f301b7a/src/binary64
- Licence: MIT (`core-math/LICENSE`; each file also carries its own notice)
- Contents: `src/binary64/<function>/<function>.c`, unmodified.

## zlib

zlib 1.3.1, compiled into the runtime of a program built for a wasm target that uses gzip or
deflate. The WASI sysroot has no libz, so these targets build it from source; every other target
links the system's `-lz`.

- Source: https://github.com/madler/zlib/tree/51b7f2abdade71cd9bb0e7a373ef2610ec6f9daf (tag v1.3.1)
- Licence: zlib (`zlib/LICENSE`)
- Contents: `LICENSE`, `zlib.h`, `zconf.h`, `gzguts.h`, and the sources and headers of `adler32`,
  `crc32`, `deflate`, `inffast`, `inflate`, `inftrees`, `trees` and `zutil`, unmodified.

## wamr

WebAssembly Micro Runtime 2.4.6's classic interpreter, compiled into a program that loads
std:wasm plugins, for macOS and Linux on ARM64 and x86-64.

- Source: https://github.com/bytecodealliance/wasm-micro-runtime/tree/0fa421193212b3fb45c7f59ec53662cc2851fcc7 (tag WAMR-2.4.6)
- Licence: Apache-2.0 WITH LLVM-exception (`wamr/LICENSE`)
- Contents: `core/config.h`, `core/version.h`, and from `core/` the interpreter
  (`iwasm/interpreter` minus the fast interpreter and the mini loader), `iwasm/common` minus
  `wasm_application.c` and the GC directory, the AArch64 and x86-64 `invokeNative` stubs,
  `iwasm/include`, `shared/utils` minus `uncommon`, `shared/mem-alloc`, the Darwin and Linux
  platforms with the POSIX clock, malloc, memmap, thread and time files, `common/memory` and
  `common/libc-util`, plus the two headers the common sources include unconditionally,
  `iwasm/aot/aot_runtime.h` and `iwasm/compilation/aot.h`, at upstream paths, unmodified. The
  build flags are in `wasmUnits` in `src/main.fsh`.

## mimalloc

mimalloc 3.7.2, the allocator a release build of fishc is linked with. `scripts/build.fsh` compiles
it from here, so every machine links the same one and none has to have it installed. A program built
with `--allocator=mimalloc` links the system's copy instead.

- Source: https://github.com/microsoft/mimalloc/tree/v3.7.2 (the tag's archive has the sha256
  `17dc88504eeb6afd06608fb3ee9ded73e1b482a8a606fbccf195a0fd3200b7eb`)
- Licence: MIT (`mimalloc/LICENSE`)
- Contents: `LICENSE`, `include` and `src`, unmodified, minus their readmes and the Windows,
  Emscripten and WASI parts of `src/prim`.

## Updating

Fetch the same paths at a newer commit, re-apply the local change if upstream hasn't fixed
it, and update the commits above. The Math runtime's cache key hashes the vendored sources,
so programs rebuild it on their next compile. Then check the results against a
high-precision reference: `tests/programs/math.fsh` covers known cases, but not a sweep.
