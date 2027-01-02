import { which as findExecutable } from "std:child_process";
import { existsSync } from "std:fs";

// Unikernel builds: a Fish program compiled freestanding to a 64-bit ELF kernel image
// that boots directly on QEMU or Firecracker without an operating system.
//
// Supported triples:
// - `unikernel`: resolves to the host architecture (`aarch64-none-unikernel` on arm64,
//   `x86_64-none-unikernel` on x64).
// - `aarch64-none-unikernel`: 64-bit ARMv8-A ELF loaded at 0x40080000 for QEMU `virt`
//   and Firecracker ARM64, using PL011 UART (0x09000000) for serial console and PSCI
//   SYSTEM_OFF (0x84000008) for clean shutdown.
// - `x86_64-none-unikernel`: 64-bit x86_64 ELF with a PVH ELF note and Multiboot2 header
//   loaded at 0x100000 for Firecracker and QEMU `-M microvm`, using COM1 (0x3F8) for
//   serial console and ISA/ACPI shutdown for power-off.
//
// Each image links a pure-Fish freestanding runtime (memory primitives, bump/arena heap,
// dynamic array growth, serial output helpers, virtio-mmio probe hooks, panic/halt) with
// a minimal hardware boot shim emitted into the temporary build directory.

export const UNIKERNEL_TARGETS = [
  "unikernel",
  "aarch64-none-unikernel",
  "x86_64-none-unikernel",
];

// Returns true when `triple` names a unikernel build target.
export function isUnikernelTriple(triple: string): boolean {
  return UNIKERNEL_TARGETS.includes(triple);
}

// Homebrew LLVM clang paths on macOS, where Apple's system clang lacks ELF bare-metal support.
const UNIKERNEL_BREW_CLANGS = [
  "/opt/homebrew/opt/llvm/bin/clang",
  "/usr/local/opt/llvm/bin/clang",
];

export type UnikernelToolchain = {
  triple: string;
  compile: string[];
  link: string[];
  ar: string;
  cc: string;
};

// Resolves clang and lld flags for a 64-bit bare-metal unikernel build.
/** @throws {Error} */
export function unikernelToolchain(
  triple: string,
  which?: (tool: string) => string | null,
  found?: (path: string) => boolean,
): UnikernelToolchain {
  const exists = (path: string): boolean =>
    found === undefined ? existsSync(path) : found(path);
  const lookup = (tool: string): string | null =>
    which === undefined ? findExecutable(tool) : which(tool);
  const arch = unikernelArch(triple);
  const cc =
    process.platform === "darwin"
      ? UNIKERNEL_BREW_CLANGS.find((c) => exists(c))
      : (lookup("clang") ?? undefined);
  if (cc === undefined)
    throw new Error(
      `fishc build: building for ${triple} needs clang with ELF bare-metal support, which Apple's clang lacks; install it with 'brew install llvm lld'`,
    );
  if (lookup("ld.lld") === null)
    throw new Error(
      `fishc build: building for ${triple} links with ld.lld, which isn't on PATH; install it with 'brew install lld', or your package manager's lld package`,
    );
  const clangTriple =
    arch === "aarch64" ? "aarch64-none-elf" : "x86_64-none-elf";
  const archFlags =
    arch === "aarch64"
      ? ["-mcpu=cortex-a72"]
      : ["-mno-red-zone", "-mcmodel=small", "-fno-pic", "-fno-pie"];
  return {
    triple,
    compile: [
      `--target=${clangTriple}`,
      ...archFlags,
      "-Wno-override-module",
      "-ffreestanding",
      "-fno-builtin",
      "-fno-exceptions",
      "-fno-stack-protector",
      "-ffunction-sections",
      "-fdata-sections",
    ],
    link: [
      "-nostdlib",
      "-static",
      "-fuse-ld=lld",
      "-Wl,--gc-sections",
      "-Wl,--build-id=none",
    ],
    ar: "llvm-ar",
    cc,
  };
}

// Default fixed arena size (16 MiB) in BSS when `--arena` is not passed.
export const DEFAULT_UNIKERNEL_ARENA: usize = 16 * 1024 * 1024;

// Returns `"aarch64"` or `"x86_64"` for a unikernel target triple.
export function unikernelArch(
  triple: string,
  hostArch: string = process.arch,
): string {
  if (triple === "x86_64-none-unikernel") return "x86_64";
  if (triple === "aarch64-none-unikernel") return "aarch64";
  return hostArch === "x64" ? "x86_64" : "aarch64";
}

// Resolves the shorthand `"unikernel"` to its concrete architecture triple.
export function canonicalUnikernelTriple(
  triple: string,
  hostArch: string = process.arch,
): string {
  return `${unikernelArch(triple, hostArch)}-none-unikernel`;
}

// Linker script for a bare-metal 64-bit unikernel image.
export function unikernelLinkerScript(
  triple: string,
  hostArch: string = process.arch,
): string {
  const arch = unikernelArch(triple, hostArch);
  if (arch === "aarch64") {
    return `ENTRY(_start)

SECTIONS
{
  . = 0x40080000;

  .text : ALIGN(16) {
    KEEP(*(.text.boot))
    *(.text .text.*)
  }

  .rodata : ALIGN(16) {
    *(.rodata .rodata.* .srodata .srodata.*)
  }

  .init_array : ALIGN(8) {
    __init_array_start = .;
    KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*) SORT_BY_INIT_PRIORITY(.ctors.*)))
    KEEP(*(.init_array .ctors))
    __init_array_end = .;
  }

  .data : ALIGN(16) {
    __data_start = .;
    *(.data .data.* .sdata .sdata.*)
    __data_end = .;
  }

  .bss (NOLOAD) : ALIGN(16) {
    __bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    __bss_end = .;
  }

  . = ALIGN(16);
  . += 0x100000;
  __stack_top = .;

  /DISCARD/ : {
    *(.comment)
    *(.eh_frame*)
    *(.note.GNU-stack)
  }
}
`;
  }
  return `ENTRY(_start32)

PHDRS
{
  text PT_LOAD FLAGS(5);
  data PT_LOAD FLAGS(6);
  note PT_NOTE FLAGS(4);
}

SECTIONS
{
  . = 0x100000;

  .note.Xen : ALIGN(4) {
    KEEP(*(.note.Xen))
  } :text :note

  .text : ALIGN(16) {
    KEEP(*(.multiboot2))
    KEEP(*(.text.boot))
    *(.text .text.*)
  } :text

  .rodata : ALIGN(16) {
    *(.rodata .rodata.* .srodata .srodata.*)
  } :text

  .init_array : ALIGN(8) {
    __init_array_start = .;
    KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*) SORT_BY_INIT_PRIORITY(.ctors.*)))
    KEEP(*(.init_array .ctors))
    __init_array_end = .;
  } :text

  .data : ALIGN(16) {
    __data_start = .;
    *(.data .data.* .sdata .sdata.*)
    __data_end = .;
  } :data

  .bss.boot (NOLOAD) : ALIGN(4096) {
    *(.bss.boot .bss.boot.*)
  } :data

  .bss (NOLOAD) : ALIGN(16) {
    __bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    __bss_end = .;
  } :data

  . = ALIGN(16);
  . += 0x100000;
  __stack_top = .;

  /DISCARD/ : {
    *(.comment)
    *(.eh_frame*)
    *(.note.GNU-stack)
  }
}
`;
}

// Pure-Fish freestanding unikernel runtime library compiled through Fish's --lib C-ABI
// pipeline. Provides memory operations, bump/arena allocation, dynamic arrays, serial
// console helpers, virtio-mmio network device probing, and panic/exit handlers.
const UNIKERNEL_CORE = String.raw`declare function uk_serial_putc(c: u8): void;
declare function uk_poweroff_hw(): void;
declare function uk_arena_base(): MutPtr<u8>;
declare function uk_arena_used_get(): usize;
declare function uk_arena_used_set(used: usize): void;
declare function uk_mmio_read32(addr: usize): u32;
declare function uk_set_panic_message(message: Ptr<u8>): void;
declare function uk_set_panic_values(index: i64, length: i64): void;

export function uk_memcpy(to: MutPtr<u8>, from: Ptr<u8>, n: usize): MutPtr<u8> {
  let i: usize = 0;
  while (i < n) {
    unsafe { to.offset(i as i64).writeVolatile(from.offset(i as i64).readVolatile()) };
    i += 1;
  }
  return to;
}

export function uk_memmove(to: MutPtr<u8>, from: Ptr<u8>, n: usize): MutPtr<u8> {
  const dstAddr = unsafe { to as usize };
  const srcAddr = unsafe { from as usize };
  if (dstAddr < srcAddr) {
    let i: usize = 0;
    while (i < n) {
      unsafe { to.offset(i as i64).writeVolatile(from.offset(i as i64).readVolatile()) };
      i += 1;
    }
  } else {
    let i: usize = n;
    while (i > 0) {
      i -= 1;
      unsafe { to.offset(i as i64).writeVolatile(from.offset(i as i64).readVolatile()) };
    }
  }
  return to;
}

export function uk_memset(to: MutPtr<u8>, c: i32, n: usize): MutPtr<u8> {
  const byte = (c & 255) as u8;
  let i: usize = 0;
  while (i < n) {
    unsafe { to.offset(i as i64).writeVolatile(byte) };
    i += 1;
  }
  return to;
}

export function uk_memcmp(a: Ptr<u8>, b: Ptr<u8>, n: usize): i32 {
  let i: usize = 0;
  while (i < n) {
    const x = unsafe { a.offset(i as i64).read() } as i32;
    const y = unsafe { b.offset(i as i64).read() } as i32;
    if (x !== y) return x - y;
    i += 1;
  }
  return 0;
}

export function uk_strlen(s: Ptr<u8>): usize {
  let n: usize = 0;
  while (unsafe { s.offset(n as i64).read() } !== 0) {
    n += 1;
  }
  return n;
}

export function uk_init_bss(bssStart: MutPtr<u8>, bssEnd: MutPtr<u8>): void {
  const bssLen = unsafe { (bssEnd as usize) - (bssStart as usize) };
  if (bssLen > 0) uk_memset(bssStart, 0, bssLen);
}

export function uk_write_cstr(s: Ptr<u8>): void {
  if (unsafe { (s as usize) === 0 }) return;
  let i: i64 = 0;
  while (true) {
    const b = unsafe { s.offset(i).read() };
    if (b === 0) break;
    unsafe { uk_serial_putc(b) };
    i += 1;
  }
}

export function uk_write_bytes(s: Ptr<u8>, len: usize): void {
  let i: usize = 0;
  while (i < len) {
    const b = unsafe { s.offset(i as i64).read() };
    unsafe { uk_serial_putc(b) };
    i += 1;
  }
}

export function uk_panic(message: Ptr<u8>): void {
  unsafe { uk_set_panic_message(message) };
  uk_write_cstr(cString("PANIC: "));
  uk_write_cstr(message);
  unsafe { uk_serial_putc(10) };
  unsafe { uk_poweroff_hw() };
}

export function uk_panic_bounds(message: Ptr<u8>, index: i64, length: i64): void {
  unsafe { uk_set_panic_values(index, length) };
  uk_panic(message);
}

export function uk_panic_index(message: Ptr<u8>, index: i64, length: i64): void {
  uk_panic_bounds(message, index, length);
}

export function uk_panic_assert(at: Ptr<u8>, _message: Ptr<u8>): void {
  uk_panic(at);
}

export function uk_exit_code(): i32 {
  return 0;
}

export function uk_exiting(returned: i32, code: i32): i32 {
  return returned !== 0 ? code : 0;
}

export function uk_exit_hook(_block: MutPtr<u8>, _vtable: MutPtr<u8>, _before: i32): void {}

export function uk_constants(_drop: Ptr<u8>): void {}

export function uk_args(_argc: i32, _argv: MutPtr<u8>): void {}

export function uk_print_begin(_stream: i32): void {}

export function uk_print_end(_stream: i32): void {}

// Bump/arena heap allocator with 16-byte alignment and LIFO free reclamation.
export function uk_alloc(size: i64): MutPtr<u8> {
  if (size < 0) uk_panic(cString("out of memory: unikernel arena is full"));
  const used = unsafe { uk_arena_used_get() };
  const avail = FSH_UK_ARENA_BYTES - used;
  const req = size as usize;
  if (avail < 16 || req > avail - 16)
    uk_panic(cString("out of memory: unikernel arena is full"));
  const rem = req % 16;
  const pad: usize = rem === 0 ? 0 : 16 - rem;
  if (pad > avail - 16 - req)
    uk_panic(cString("out of memory: unikernel arena is full"));
  const need: usize = req + pad + 16;
  const base = unsafe { uk_arena_base() };
  const block = unsafe { base.offset(used as i64) };
  unsafe {
    (block as MutPtr<usize>).write(need);
    uk_arena_used_set(used + need);
    return block.offset(16);
  }
}

export function uk_free(p: MutPtr<u8>): void {
  if (unsafe { (p as usize) === 0 }) return;
  const base = unsafe { uk_arena_base() };
  const block = unsafe { p.offset(-16) };
  const need = unsafe { (block as Ptr<usize>).read() };
  const used = unsafe { uk_arena_used_get() };
  if (unsafe { (block as usize) + need === (base as usize) + used })
    unsafe { uk_arena_used_set(used - need) };
}

export function uk_calloc(n: usize, size: usize): MutPtr<u8> {
  if (size !== 0 && n > FSH_UK_ARENA_BYTES / size)
    uk_panic(cString("out of memory: unikernel arena is full"));
  const total = n * size;
  return uk_memset(uk_alloc(total as i64), 0, total);
}

export function uk_realloc(p: MutPtr<u8>, size: usize): MutPtr<u8> {
  if (size > FSH_UK_ARENA_BYTES)
    uk_panic(cString("out of memory: unikernel arena is full"));
  const q = uk_alloc(size as i64);
  if (unsafe { (p as usize) !== 0 }) {
    const had = unsafe { (p.offset(-16) as Ptr<usize>).read() } - 16;
    const copyLen = had < size ? had : size;
    if (copyLen > 0) uk_memcpy(q, unsafe { p as Ptr<u8> }, copyLen);
    uk_free(p);
  }
  return q;
}

// Dynamic array layout: data(0), length(8), capacity(16).
function _uk_array_resize(a: MutPtr<u8>, capacity: i64, size: i64): void {
  const oldData = unsafe { (a.offset(0) as Ptr<MutPtr<u8>>).read() };
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const oldCap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  const data = capacity !== 0 ? uk_alloc(capacity * size) : unsafe { nullPtr<u8>() };
  if (length > 0) uk_memcpy(data, unsafe { oldData as Ptr<u8> }, (length * size) as usize);
  if (oldCap >= 0) uk_free(oldData);
  unsafe {
    (a.offset(0) as MutPtr<MutPtr<u8>>).write(data);
    (a.offset(16) as MutPtr<i64>).write(capacity);
  }
}

export function uk_array_detach(a: MutPtr<u8>, size: i64): void {
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const cap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  if (cap >= 0) return;
  _uk_array_resize(a, length, size);
}

export function uk_array_reserve(a: MutPtr<u8>, size: i64): void {
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const cap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  if (length < cap) return;
  const base = cap < 0 ? length : cap;
  _uk_array_resize(a, base !== 0 ? base * 2 : 4, size);
}

export function uk_array_grow(a: MutPtr<u8>, more: i64, size: i64, at: Ptr<u8>): void {
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const cap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  const denom = size !== 0 ? size : 1;
  if (more < 0 || more > 9223372036854775807 / denom - length) uk_panic(at);
  if (length + more <= cap) return;
  const base = cap < 0 ? 0 : cap;
  const doubled = base * 2;
  const target = length + more;
  _uk_array_resize(a, doubled > target ? doubled : target, size);
}

export function uk_array_alloc(bytes: i64): MutPtr<u8> {
  return bytes === 0 ? unsafe { nullPtr<u8>() } : uk_alloc(bytes);
}

export function uk_array_zeroed(bytes: i64): MutPtr<u8> {
  const p = uk_array_alloc(bytes);
  if (unsafe { (p as usize) !== 0 }) uk_memset(p, 0, bytes as usize);
  return p;
}

export function uk_bytes_copy(to: MutPtr<u8>, from: Ptr<u8>, count: i64): void {
  if (count > 0) uk_memmove(to, from, count as usize);
}

// Virtio-MMIO probe hook: checks the "virt" magic (0x74726976) at mmioBase and returns
// the VirtIO device ID (1 = virtio-net, 2 = virtio-blk, 0 = absent).
export function uk_virtio_probe(mmioBase: usize): u32 {
  const magic = unsafe { uk_mmio_read32(mmioBase) };
  if (magic !== 0x74726976) return 0;
  return unsafe { uk_mmio_read32(mmioBase + 8) };
}

// Scans count consecutive VirtIO-MMIO slots of stride bytes starting at base
// and returns the base address of the first virtio-net device (ID 1), or 0 if none.
export function uk_virtio_find_net(base: usize, stride: usize, count: usize): usize {
  let i: usize = 0;
  while (i < count) {
    const addr = base + i * stride;
    if (uk_virtio_probe(addr) === 1) return addr;
    i += 1;
  }
  return 0;
}
`;

// Minimal hardware boot shim paired with `unikernelBoardSource`. Emitted into the
// temporary build directory for clang to compile alongside the Fish IR.
const UNIKERNEL_SHIM = String.raw`#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

int main(int argc, char **argv);
extern char __bss_start[], __bss_end[], __stack_top[];
extern void (*__init_array_start[])(void), (*__init_array_end[])(void);

void uk_init_bss(char *bss_start, char *bss_end);
void *uk_memcpy(void *to, const void *from, size_t n);
void *uk_memmove(void *to, const void *from, size_t n);
void *uk_memset(void *to, int c, size_t n);
int uk_memcmp(const void *a, const void *b, size_t n);
size_t uk_strlen(const char *s);
void uk_write_cstr(const char *s);
void uk_write_bytes(const char *s, size_t len);
void uk_panic(const char *message);
void uk_panic_bounds(const char *message, int64_t index, int64_t length);
void uk_panic_index(const char *message, int64_t index, int64_t length);
void uk_panic_assert(const char *at, const char *message);
int32_t uk_exit_code(void);
int32_t uk_exiting(int32_t returned, int32_t code);
void uk_exit_hook(void *block, void **vtable, int32_t before);
void uk_constants(void (*drop)(void));
void uk_args(int32_t argc, char **argv);
void uk_print_begin(int32_t stream);
void uk_print_end(int32_t stream);
void *uk_alloc(int64_t size);
void uk_free(void *p);
void *uk_calloc(size_t n, size_t size);
void *uk_realloc(void *p, size_t size);
void uk_array_detach(void *a, int64_t size);
void uk_array_reserve(void *a, int64_t size);
void uk_array_grow(void *a, int64_t more, int64_t size, const char *at);
void *uk_array_alloc(int64_t bytes);
void *uk_array_zeroed(int64_t bytes);
void uk_bytes_copy(void *to, const void *from, int64_t count);

static _Alignas(16) unsigned char fsh_uk_arena[FSH_UK_ARENA_BYTES];
static size_t fsh_uk_arena_used;

unsigned char *uk_arena_base(void) { return fsh_uk_arena; }
size_t uk_arena_used_get(void) { return fsh_uk_arena_used; }
void uk_arena_used_set(size_t used) { fsh_uk_arena_used = used; }

uint32_t uk_mmio_read32(size_t addr) {
  return *(volatile uint32_t *)addr;
}

volatile const char *fsh_uk_panic_message;
volatile int64_t fsh_uk_panic_values[2];

void uk_set_panic_message(const char *message) { fsh_uk_panic_message = message; }
void uk_set_panic_values(int64_t index, int64_t length) {
  fsh_uk_panic_values[0] = index;
  fsh_uk_panic_values[1] = length;
}

#if defined(__aarch64__)
// QEMU virt PL011 UART at 0x09000000.
void uk_serial_putc(uint8_t c) {
  *(volatile uint32_t *)0x09000000UL = (uint32_t)c;
}

// PSCI SYSTEM_OFF via HVC, falling back to WFI halt loop.
__attribute__((noreturn)) void uk_poweroff_hw(void) {
  register uint64_t x0 __asm__("x0") = 0x84000008ULL;
  __asm__ volatile("hvc #0" : "+r"(x0) : : "memory");
  for (;;) __asm__ volatile("wfi");
}
#elif defined(__x86_64__)
static inline void uk_outb(uint16_t port, uint8_t val) {
  __asm__ volatile("outb %0, %1" : : "a"(val), "Nd"(port));
}
static inline void uk_outw(uint16_t port, uint16_t val) {
  __asm__ volatile("outw %0, %1" : : "a"(val), "Nd"(port));
}
static inline uint8_t uk_inb(uint16_t port) {
  uint8_t ret;
  __asm__ volatile("inb %1, %0" : "=a"(ret) : "Nd"(port));
  return ret;
}

// Standard PC/microvm COM1 serial port at 0x3F8.
void uk_serial_putc(uint8_t c) {
  while ((uk_inb(0x3F8 + 5) & 0x20) == 0) {}
  uk_outb(0x3F8, c);
}

// QEMU/Firecracker shutdown via ACPI PM1a / keyboard controller reset, then hlt.
__attribute__((noreturn)) void uk_poweroff_hw(void) {
  uk_outw(0x604, 0x2000);
  uk_outb(0x64, 0xFE);
  for (;;) __asm__ volatile("cli\n\thlt");
}
#else
void uk_serial_putc(uint8_t c) { (void)c; }
__attribute__((noreturn)) void uk_poweroff_hw(void) { for (;;) {} }
#endif

// Standard C and Fish runtime symbol forwarding.
void *memcpy(void *to, const void *from, size_t n) { return uk_memcpy(to, from, n); }
void *memmove(void *to, const void *from, size_t n) { return uk_memmove(to, from, n); }
void *memset(void *to, int c, size_t n) { return uk_memset(to, c, n); }
int memcmp(const void *a, const void *b, size_t n) { return uk_memcmp(a, b, n); }
size_t strlen(const char *s) { return uk_strlen(s); }

void *malloc(size_t size) { return uk_alloc((int64_t)size); }
void free(void *p) { uk_free(p); }
void *calloc(size_t n, size_t size) { return uk_calloc(n, size); }
void *realloc(void *p, size_t size) { return uk_realloc(p, size); }

void *fsh_rt_alloc(int64_t size) { return uk_alloc(size); }
void fsh_rt_free(void *p) { uk_free(p); }
void fsh_rt_array_detach(void *a, int64_t size) { uk_array_detach(a, size); }
void fsh_rt_array_reserve(void *a, int64_t size) { uk_array_reserve(a, size); }
void fsh_rt_array_grow(void *a, int64_t more, int64_t size, const char *at) { uk_array_grow(a, more, size, at); }
void *fsh_rt_array_alloc(int64_t bytes) { return uk_array_alloc(bytes); }
void *fsh_rt_array_zeroed(int64_t bytes) { return uk_array_zeroed(bytes); }
void fsh_rt_bytes_copy(void *to, const void *from, int64_t count) { uk_bytes_copy(to, from, count); }

void fsh_rt_panic(const char *message) { uk_panic(message); }
void fsh_rt_panic_bounds(const char *message, int64_t index, int64_t length) { uk_panic_bounds(message, index, length); }
void fsh_rt_panic_index(const char *message, int64_t index, int64_t length) { uk_panic_index(message, index, length); }
void fsh_rt_panic_assert(const char *at, const char *message) { uk_panic_assert(at, message); }
int32_t fsh_rt_exit_code(void) { return uk_exit_code(); }
int32_t fsh_rt_exiting(int32_t returned, int32_t code) { return uk_exiting(returned, code); }
void fsh_rt_exit_hook(void *block, void **vtable, int32_t before) { uk_exit_hook(block, vtable, before); }
void fsh_rt_constants(void (*drop)(void)) { uk_constants(drop); }
void fsh_rt_args(int32_t argc, char **argv) { uk_args(argc, argv); }
void fsh_rt_print_begin(int32_t stream) { uk_print_begin(stream); }
void fsh_rt_print_end(int32_t stream) { uk_print_end(stream); }
void fsh_rt_errno_keep(void) {}
__attribute__((weak)) void __gcc_personality_v0(void) {}

__attribute__((noreturn)) void abort(void) { uk_panic("abort"); uk_poweroff_hw(); }
__attribute__((noreturn)) void exit(int code) { (void)code; uk_poweroff_hw(); }
int fflush(void *stream) { (void)stream; return 0; }

// Minimal Fish string print/retain/release support for serial console output.
typedef struct {
  int64_t count;
  int64_t length;
  const char *bytes;
} uk_fsh_str;

void fsh_rt_str_retain(void *p) {
  uintptr_t w = (uintptr_t)p;
  if (w == 0 || (w & 1u) != 0) return;
  uk_fsh_str *s = (uk_fsh_str *)p;
  if (s->count > 0) s->count += 1;
}

void fsh_rt_str_release(void *p) {
  uintptr_t w = (uintptr_t)p;
  if (w == 0 || (w & 1u) != 0) return;
  uk_fsh_str *s = (uk_fsh_str *)p;
  if (s->count > 0) {
    s->count -= 1;
    if (s->count == 0) uk_free(p);
  }
}

void fsh_rt_str_print(int32_t stream, void *p) {
  (void)stream;
  uintptr_t w = (uintptr_t)p;
  if (w == 0) return;
  if ((w & 1u) != 0) {
    size_t len = (size_t)((w >> 1) & 7u);
    uint64_t payload = (uint64_t)(w >> 8);
    for (size_t i = 0; i < len; i++) {
      uk_serial_putc((uint8_t)((payload >> (i * 8)) & 0xFFu));
    }
    return;
  }
  uk_fsh_str *s = (uk_fsh_str *)p;
  if (s->bytes != 0 && s->length > 0) {
    uk_write_bytes(s->bytes, (size_t)s->length);
  }
}

char *fsh_rt_str_cstring(void *p) {
  uintptr_t w = (uintptr_t)p;
  if (w == 0) return 0;
  if ((w & 1u) != 0) {
    size_t len = (size_t)((w >> 1) & 7u);
    uint64_t payload = (uint64_t)(w >> 8);
    char *buf = (char *)uk_alloc((int64_t)(len + 1));
    for (size_t i = 0; i < len; i++) {
      buf[i] = (char)((payload >> (i * 8)) & 0xFFu);
    }
    buf[len] = '\0';
    return buf;
  }
  uk_fsh_str *s = (uk_fsh_str *)p;
  if (s->bytes == 0 || s->length <= 0) {
    char *buf = (char *)uk_alloc(1);
    buf[0] = '\0';
    return buf;
  }
  char *buf = (char *)uk_alloc(s->length + 1);
  uk_memcpy(buf, s->bytes, (size_t)s->length);
  buf[s->length] = '\0';
  return buf;
}

// Freestanding serial printf/dprintf supporting %s, %c, %d/%i/%ld/%lld, %u/%lu/%llu, %x/%lx/%p, %%.
static int uk_emit_uint(uint64_t v, unsigned base, int upper) {
  char buf[24];
  const char *digits = upper ? "0123456789ABCDEF" : "0123456789abcdef";
  int n = 0;
  if (v == 0) {
    uk_serial_putc('0');
    return 1;
  }
  while (v > 0) {
    buf[n++] = digits[v % base];
    v /= base;
  }
  for (int i = n - 1; i >= 0; i--) uk_serial_putc((uint8_t)buf[i]);
  return n;
}

static int uk_vprintf(const char *fmt, va_list ap) {
  int total = 0;
  for (const char *p = fmt; *p != '\0'; p++) {
    if (*p != '%') {
      uk_serial_putc((uint8_t)*p);
      total++;
      continue;
    }
    p++;
    if (*p == '\0') break;
    int longs = 0;
    while (*p == 'l') { longs++; p++; }
    if (*p == 'z') { longs = 2; p++; }
    if (*p == '\0') break;
    switch (*p) {
      case '%':
        uk_serial_putc('%');
        total++;
        break;
      case 'c': {
        int ch = va_arg(ap, int);
        uk_serial_putc((uint8_t)ch);
        total++;
        break;
      }
      case 's': {
        const char *s = va_arg(ap, const char *);
        if (!s) s = "(null)";
        size_t len = uk_strlen(s);
        uk_write_bytes(s, len);
        total += (int)len;
        break;
      }
      case 'd':
      case 'i': {
        int64_t v = longs >= 2 ? va_arg(ap, long long)
                  : longs == 1 ? va_arg(ap, long)
                               : (int64_t)va_arg(ap, int);
        uint64_t u;
        if (v < 0) {
          uk_serial_putc('-');
          total++;
          u = (uint64_t)(-(v + 1)) + 1ULL;
        } else {
          u = (uint64_t)v;
        }
        total += uk_emit_uint(u, 10, 0);
        break;
      }
      case 'u': {
        uint64_t v = longs >= 2 ? va_arg(ap, unsigned long long)
                   : longs == 1 ? va_arg(ap, unsigned long)
                                : (uint64_t)va_arg(ap, unsigned int);
        total += uk_emit_uint(v, 10, 0);
        break;
      }
      case 'x':
      case 'X': {
        uint64_t v = longs >= 2 ? va_arg(ap, unsigned long long)
                   : longs == 1 ? va_arg(ap, unsigned long)
                                : (uint64_t)va_arg(ap, unsigned int);
        total += uk_emit_uint(v, 16, *p == 'X');
        break;
      }
      case 'p': {
        uintptr_t v = (uintptr_t)va_arg(ap, void *);
        uk_serial_putc('0');
        uk_serial_putc('x');
        total += 2 + uk_emit_uint((uint64_t)v, 16, 0);
        break;
      }
      default:
        uk_serial_putc('%');
        uk_serial_putc((uint8_t)*p);
        total += 2;
        break;
    }
  }
  return total;
}

int printf(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  int n = uk_vprintf(fmt, ap);
  va_end(ap);
  return n;
}

int dprintf(int fd, const char *fmt, ...) {
  (void)fd;
  va_list ap;
  va_start(ap, fmt);
  int n = uk_vprintf(fmt, ap);
  va_end(ap);
  return n;
}

int putchar(int c) {
  uk_serial_putc((uint8_t)c);
  return c;
}

int puts(const char *s) {
  uk_write_cstr(s);
  uk_serial_putc('\n');
  return 0;
}

static void fsh_uk_start(void) {
  uk_init_bss(__bss_start, __bss_end);
  for (void (**f)(void) = __init_array_start; f < __init_array_end; f++) (*f)();
  main(0, 0);
  uk_poweroff_hw();
}

#if defined(__aarch64__)
__attribute__((naked, section(".text.boot"))) void _start(void) {
  __asm__ volatile(
    "mov x0, #(3 << 20)\n\t"
    "msr cpacr_el1, x0\n\t"
    "isb\n\t"
    "adrp x1, __stack_top\n\t"
    "add x1, x1, :lo12:__stack_top\n\t"
    "mov sp, x1\n\t"
    "bl fsh_uk_start_c\n\t"
    "1: wfi\n\t"
    "b 1b\n\t"
  );
}
void fsh_uk_start_c(void) { fsh_uk_start(); }
#elif defined(__x86_64__)
// PVH ELF note (XEN_ELFNOTE_PHYS32_ENTRY = 18) referencing _start32, Multiboot2 header,
// 32-bit protected-mode -> 64-bit long-mode trampoline with 4 GiB identity 2 MiB page tables,
// and SSE/SSE2 enablement (CR0.EM=0, CR0.MP=1, CR4.OSFXSR=1, CR4.OSXMMEXCPT=1).
__asm__(
  ".section .note.Xen, \"a\", @note\n\t"
  ".p2align 2\n\t"
  ".long 4\n\t"
  ".long 4\n\t"
  ".long 18\n\t"
  ".asciz \"Xen\"\n\t"
  ".p2align 2\n\t"
  ".long _start32\n\t"

  ".section .multiboot2, \"a\", @progbits\n\t"
  ".p2align 3\n\t"
  ".long 0xE85250D6\n\t"
  ".long 0\n\t"
  ".long 24\n\t"
  ".long 0x17ADAF12\n\t"
  ".short 0\n\t"
  ".short 0\n\t"
  ".long 8\n\t"

  ".section .rodata, \"a\", @progbits\n\t"
  ".p2align 3\n\t"
  "_uk_gdt:\n\t"
  ".quad 0x0000000000000000\n\t"
  ".quad 0x00AF9A000000FFFF\n\t"
  ".quad 0x00CF92000000FFFF\n\t"
  "_uk_gdt_desc:\n\t"
  ".word (_uk_gdt_desc - _uk_gdt - 1)\n\t"
  ".quad _uk_gdt\n\t"

  ".section .bss.boot, \"aw\", @nobits\n\t"
  ".p2align 12\n\t"
  "_uk_pml4:\n\t"
  ".space 4096\n\t"
  "_uk_pdpt:\n\t"
  ".space 4096\n\t"
  "_uk_pd:\n\t"
  ".space 16384\n\t"

  ".section .text.boot, \"ax\", @progbits\n\t"
  ".code32\n\t"
  ".globl _start32\n\t"
  ".globl _start\n\t"
  "_start32:\n\t"
  "_start:\n\t"
  "cli\n\t"
  "movl $_uk_pml4, %edi\n\t"
  "xorl %eax, %eax\n\t"
  "movl $6144, %ecx\n\t"
  "rep stosl\n\t"

  "movl $_uk_pdpt, %eax\n\t"
  "orl $0x03, %eax\n\t"
  "movl %eax, _uk_pml4\n\t"

  "movl $_uk_pd, %eax\n\t"
  "orl $0x03, %eax\n\t"
  "movl $_uk_pdpt, %edi\n\t"
  "movl $4, %ecx\n\t"
  "1:\n\t"
  "movl %eax, (%edi)\n\t"
  "addl $4096, %eax\n\t"
  "addl $8, %edi\n\t"
  "decl %ecx\n\t"
  "jnz 1b\n\t"

  "movl $_uk_pd, %edi\n\t"
  "xorl %eax, %eax\n\t"
  "xorl %edx, %edx\n\t"
  "movl $2048, %ecx\n\t"
  "2:\n\t"
  "movl %eax, %ebx\n\t"
  "orl $0x83, %ebx\n\t"
  "movl %ebx, (%edi)\n\t"
  "movl %edx, 4(%edi)\n\t"
  "addl $0x200000, %eax\n\t"
  "adcl $0, %edx\n\t"
  "addl $8, %edi\n\t"
  "decl %ecx\n\t"
  "jnz 2b\n\t"

  "movl $_uk_pml4, %eax\n\t"
  "movl %eax, %cr3\n\t"

  "movl %cr4, %eax\n\t"
  "orl $(1 << 5), %eax\n\t"
  "movl %eax, %cr4\n\t"

  "movl $0xC0000080, %ecx\n\t"
  "rdmsr\n\t"
  "orl $(1 << 8), %eax\n\t"
  "wrmsr\n\t"

  "movl %cr0, %eax\n\t"
  "orl $0x80000001, %eax\n\t"
  "movl %eax, %cr0\n\t"

  "lgdt _uk_gdt_desc\n\t"
  "ljmp $0x08, $_start64\n\t"

  ".code64\n\t"
  ".globl _start64\n\t"
  "_start64:\n\t"
  "movw $0x10, %ax\n\t"
  "movw %ax, %ds\n\t"
  "movw %ax, %es\n\t"
  "movw %ax, %fs\n\t"
  "movw %ax, %gs\n\t"
  "movw %ax, %ss\n\t"

  "movq %cr0, %rax\n\t"
  "andq $~(1 << 2), %rax\n\t"
  "orq $(1 << 1), %rax\n\t"
  "movq %rax, %cr0\n\t"

  "movq %cr4, %rax\n\t"
  "orq $((1 << 9) | (1 << 10)), %rax\n\t"
  "movq %rax, %cr4\n\t"

  "leaq __stack_top(%rip), %rsp\n\t"
  "andq $-16, %rsp\n\t"
  "call fsh_uk_start_c\n\t"
  "3:\n\t"
  "cli\n\t"
  "hlt\n\t"
  "jmp 3b\n\t"
);
void fsh_uk_start_c(void) { fsh_uk_start(); }
#endif
`;

// The pure-Fish unikernel board library configured with the arena size in bytes.
export function unikernelBoardSource(
  arena: usize = DEFAULT_UNIKERNEL_ARENA,
): string {
  return `const FSH_UK_ARENA_BYTES: usize = ${arena};\n${UNIKERNEL_CORE}`;
}

// The minimal hardware startup shim paired with `unikernelBoardSource`.
export function unikernelStartupShim(
  arena: usize = DEFAULT_UNIKERNEL_ARENA,
): string {
  return `#define FSH_UK_ARENA_BYTES ${arena}\n${UNIKERNEL_SHIM}`;
}

// Builds a QEMU command line to boot the compiled unikernel image.
export function qemuCommand(
  imagePath: string,
  triple: string,
  memMb: usize = 128,
  net: boolean = false,
  hostArch: string = process.arch,
): string[] {
  const arch = unikernelArch(triple, hostArch);
  if (arch === "aarch64") {
    let args = [
      "qemu-system-aarch64",
      "-M",
      "virt",
      "-cpu",
      "cortex-a72",
      "-m",
      `${memMb}M`,
      "-nographic",
      "-monitor",
      "none",
      "-kernel",
      imagePath,
    ];
    if (net) {
      args.push("-netdev");
      args.push("user,id=net0");
      args.push("-device");
      args.push("virtio-net-device,netdev=net0");
    }
    return args;
  }
  let args = [
    "qemu-system-x86_64",
    "-M",
    "microvm",
    "-m",
    `${memMb}M`,
    "-nographic",
    "-monitor",
    "none",
    "-no-reboot",
    "-kernel",
    imagePath,
  ];
  if (net) {
    args.push("-netdev");
    args.push("user,id=net0");
    args.push("-device");
    args.push("virtio-net-device,netdev=net0");
  }
  return args;
}

// Generates a Firecracker microVM JSON configuration for booting the unikernel image.
export function firecrackerConfig(
  imagePath: string,
  triple: string,
  memMb: usize = 128,
  vcpus: usize = 1,
  tapDevice?: string,
  hostArch: string = process.arch,
): string {
  const arch = unikernelArch(triple, hostArch);
  const bootArgs =
    arch === "aarch64"
      ? "console=ttyAMA0 reboot=k panic=1"
      : "console=ttyS0 reboot=k panic=1 pci=off";
  let lines: string[] = [
    "{",
    '  "boot-source": {',
    `    "kernel_image_path": ${JSON.stringify(imagePath)},`,
    `    "boot_args": ${JSON.stringify(bootArgs)}`,
    "  },",
    '  "machine-config": {',
    `    "vcpu_count": ${vcpus},`,
    `    "mem_size_mib": ${memMb}`,
    tapDevice !== undefined && tapDevice !== "" ? "  }," : "  }",
  ];
  if (tapDevice !== undefined && tapDevice !== "") {
    lines.push('  "network-interfaces": [');
    lines.push("    {");
    lines.push('      "iface_id": "eth0",');
    lines.push(`      "host_dev_name": ${JSON.stringify(tapDevice)}`);
    lines.push("    }");
    lines.push("  ]");
  }
  lines.push("}");
  return `${lines.join("\n")}\n`;
}

function unikernelNeeds(name: string): string {
  if (name.startsWith("pthread_"))
    return "OS threads; a unikernel runs single-core without pthreads";
  if (
    name.startsWith("SSL_") ||
    name.startsWith("TLS_") ||
    name.startsWith("EVP_") ||
    name.startsWith("fsh_rt_tls_")
  )
    return "OpenSSL TLS, which depends on an OS platform layer not present in a unikernel";
  if (
    name.startsWith("fsh_rt_fs_") ||
    name === "open" ||
    name === "fopen" ||
    name === "stat"
  )
    return "a host filesystem, which a bare-metal unikernel image does not have";
  if (
    name.startsWith("fsh_rt_spawn") ||
    name === "posix_spawn" ||
    name === "fork"
  )
    return "OS processes, which a unikernel does not have";
  if (name.startsWith("fsh_rt_str_") || name.startsWith("fsh_rt_format_"))
    return "a full runtime string/format helper not yet included in the minimal unikernel board";
  return "an OS or full-runtime symbol not provided by the unikernel board";
}

// Formats an actionable error when linking a unikernel image finds undefined symbols.
export function unikernelRefusal(triple: string, missing: string[]): string {
  let names: string[] = [];
  for (const m of missing) if (!names.includes(m)) names.push(m);
  return [
    `fishc build: a ${triple} unikernel build has no OS runtime, and this program needs:`,
    ...names.map((n) => `  ${n}: ${unikernelNeeds(n)}`),
  ].join("\n");
}
