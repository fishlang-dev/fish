// Microcontroller builds: a program with no runtime and no libc, for a Cortex-M4F
// (thumbv7em-none-eabihf, laid out for QEMU's mps2-an386 board) or an ESP32-C3
// (riscv32imc-unknown-none-elf). What links in is a small board file: the reset entry, which sets
// up memory and calls main; memcpy and its kin, which clang's code calls; and the panic routines,
// which keep the message where a debugger finds it and halt. There is no heap unless the build
// declares a fixed arena, which then backs allocation and the growing of arrays. Anything else the
// program needs from the runtime fails the link, and the build names what it was.

export const BARE_METAL = [
  "thumbv7em-none-eabihf",
  "riscv32imc-unknown-none-elf",
];

// Where each target's code and data go: QEMU's mps2-an386 runs code from SSRAM1 at 0 and keeps
// data in SSRAM2 at 0x20000000; an ESP32-C3 runs code from internal SRAM at 0x40380000 and keeps
// data in a part of that SRAM, seen at 0x3FCA0000, the code's part doesn't overlap.
function memoryOf(triple: string): string {
  if (triple.startsWith("thumb"))
    return "  CODE (rx) : ORIGIN = 0x00000000, LENGTH = 4M\n  DATA (rwx) : ORIGIN = 0x20000000, LENGTH = 4M";
  return "  CODE (rx) : ORIGIN = 0x40380000, LENGTH = 128K\n  DATA (rwx) : ORIGIN = 0x3FCA0000, LENGTH = 256K";
}

export function linkerScript(triple: string): string {
  return `ENTRY(fsh_mcu_reset)

MEMORY
{
${memoryOf(triple)}
}

SECTIONS
{
  .text : {
    KEEP(*(.vectors))
    *(.text .text.*)
    *(.rodata .rodata.* .srodata .srodata.*)
  } > CODE
  .init_array : ALIGN(4) {
    __init_array_start = .;
    KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*) SORT_BY_INIT_PRIORITY(.ctors.*)))
    KEEP(*(.init_array .ctors))
    __init_array_end = .;
  } > CODE
  .ARM.exidx : { *(.ARM.exidx*) } > CODE
  .data : {
    __data_start = .;
    *(.data .data.* .sdata .sdata.*)
    __data_end = .;
  } > DATA AT > CODE
  __data_load = LOADADDR(.data);
  .bss (NOLOAD) : {
    __bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    __bss_end = .;
  } > DATA
  __global_pointer$ = __data_start + 0x800;
  __stack_top = ORIGIN(DATA) + LENGTH(DATA);
}
`;
}

// Fish board library: freestanding memory routines, panic handlers, runtime stubs, startup
// data/bss initialization, and the optional fixed-size arena allocator. Compiled through Fish's
// --lib C-ABI pipeline; the paired hardware startup shim forwards reserved C/runtime/EABI names
// and provides non-atomic single-core static storage so bare-metal targets emit no libatomic calls.
const BOARD_CORE = String.raw`declare function mcu_halt_hw(): void;
declare function mcu_set_panic_message(message: Ptr<u8>): void;
declare function mcu_set_panic_values(index: i64, length: i64): void;

export function mcu_memcpy(to: MutPtr<u8>, from: Ptr<u8>, n: usize): MutPtr<u8> {
  let i: usize = 0;
  while (i < n) {
    unsafe { to.offset(i as i64).write(from.offset(i as i64).read()) };
    i += 1;
  }
  return to;
}

export function mcu_memmove(to: MutPtr<u8>, from: Ptr<u8>, n: usize): MutPtr<u8> {
  const dstAddr = unsafe { to as usize };
  const srcAddr = unsafe { from as usize };
  if (dstAddr < srcAddr) {
    let i: usize = 0;
    while (i < n) {
      unsafe { to.offset(i as i64).write(from.offset(i as i64).read()) };
      i += 1;
    }
  } else {
    let i: usize = n;
    while (i > 0) {
      i -= 1;
      unsafe { to.offset(i as i64).write(from.offset(i as i64).read()) };
    }
  }
  return to;
}

export function mcu_memset(to: MutPtr<u8>, c: i32, n: usize): MutPtr<u8> {
  const byte = (c & 255) as u8;
  let i: usize = 0;
  while (i < n) {
    unsafe { to.offset(i as i64).write(byte) };
    i += 1;
  }
  return to;
}

export function mcu_memcmp(a: Ptr<u8>, b: Ptr<u8>, n: usize): i32 {
  let i: usize = 0;
  while (i < n) {
    const x = unsafe { a.offset(i as i64).read() } as i32;
    const y = unsafe { b.offset(i as i64).read() } as i32;
    if (x !== y) return x - y;
    i += 1;
  }
  return 0;
}

// Startup data copy and BSS zeroing called by the hardware reset trampoline.
export function mcu_init_memory(
  dataStart: MutPtr<u8>,
  dataEnd: MutPtr<u8>,
  dataLoad: Ptr<u8>,
  bssStart: MutPtr<u8>,
  bssEnd: MutPtr<u8>,
): void {
  const dataLen = unsafe { (dataEnd as usize) - (dataStart as usize) };
  if (dataLen > 0) mcu_memcpy(dataStart, dataLoad, dataLen);
  const bssLen = unsafe { (bssEnd as usize) - (bssStart as usize) };
  if (bssLen > 0) mcu_memset(bssStart, 0, bssLen);
}

// Panic routines: record the message and indices for a debugger, then halt.
export function mcu_panic(message: Ptr<u8>): void {
  unsafe {
    mcu_set_panic_message(message);
    mcu_halt_hw();
  }
}

export function mcu_panic_bounds(message: Ptr<u8>, index: i64, length: i64): void {
  unsafe { mcu_set_panic_values(index, length) };
  mcu_panic(message);
}

export function mcu_panic_index(message: Ptr<u8>, index: i64, length: i64): void {
  mcu_panic_bounds(message, index, length);
}

export function mcu_panic_assert(at: Ptr<u8>, _message: Ptr<u8>): void {
  mcu_panic(at);
}

export function mcu_exit_code(): i32 {
  return 0;
}

export function mcu_exiting(returned: i32, code: i32): i32 {
  return returned !== 0 ? code : 0;
}

export function mcu_exit_hook(_block: MutPtr<u8>, _vtable: MutPtr<u8>, _before: i32): void {}

export function mcu_constants(_drop: Ptr<u8>): void {}

export function mcu_args(_argc: i32, _argv: MutPtr<u8>): void {}
`;

const BOARD_ARENA = String.raw`
declare function mcu_arena_base(): MutPtr<u8>;
declare function mcu_arena_used_get(): usize;
declare function mcu_arena_used_set(used: usize): void;

@c
class FishMcuArray {
  data: MutPtr<u8> = unsafe { nullPtr<u8>() };
  length: i64 = 0;
  capacity: i64 = 0;
}

export function mcu_alloc(size: i64): MutPtr<u8> {
  if (size < 0) mcu_panic(cString("out of memory: the arena is full\n"));
  const used = unsafe { mcu_arena_used_get() };
  const avail = FSH_ARENA_BYTES - used;
  const req = size as usize;
  if (avail < 8 || req > avail - 8)
    mcu_panic(cString("out of memory: the arena is full\n"));
  const rem = req % 8;
  const pad: usize = rem === 0 ? 0 : 8 - rem;
  if (pad > avail - 8 - req)
    mcu_panic(cString("out of memory: the arena is full\n"));
  const need: usize = req + pad + 8;
  const base = unsafe { mcu_arena_base() };
  const block = unsafe { base.offset(used as i64) };
  unsafe {
    (block as MutPtr<usize>).write(need);
    mcu_arena_used_set(used + need);
    return block.offset(8);
  }
}

export function mcu_free(p: MutPtr<u8>): void {
  if (unsafe { (p as usize) === 0 }) return;
  const base = unsafe { mcu_arena_base() };
  const block = unsafe { p.offset(-8) };
  const need = unsafe { (block as Ptr<usize>).read() };
  const used = unsafe { mcu_arena_used_get() };
  if (unsafe { (block as usize) + need === (base as usize) + used })
    unsafe { mcu_arena_used_set(used - need) };
}

export function mcu_calloc(n: usize, size: usize): MutPtr<u8> {
  if (size !== 0 && n > FSH_ARENA_BYTES / size)
    mcu_panic(cString("out of memory: the arena is full\n"));
  const total = n * size;
  return mcu_memset(mcu_alloc(total as i64), 0, total);
}

export function mcu_realloc(p: MutPtr<u8>, size: usize): MutPtr<u8> {
  if (size > FSH_ARENA_BYTES)
    mcu_panic(cString("out of memory: the arena is full\n"));
  const q = mcu_alloc(size as i64);
  if (unsafe { (p as usize) !== 0 }) {
    const had = unsafe { (p.offset(-8) as Ptr<usize>).read() } - 8;
    const copyLen = had < size ? had : size;
    if (copyLen > 0) mcu_memcpy(q, unsafe { p as Ptr<u8> }, copyLen);
    mcu_free(p);
  }
  return q;
}

// FishMcuArray layout: data(0), length(8), capacity(16).
function _mcu_array_resize(a: MutPtr<u8>, capacity: i64, size: i64): void {
  const oldData = unsafe { (a.offset(0) as Ptr<MutPtr<u8>>).read() };
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const oldCap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  const data = capacity !== 0 ? mcu_alloc(capacity * size) : unsafe { nullPtr<u8>() };
  if (length > 0) mcu_memcpy(data, unsafe { oldData as Ptr<u8> }, (length * size) as usize);
  if (oldCap >= 0) mcu_free(oldData);
  unsafe {
    (a.offset(0) as MutPtr<MutPtr<u8>>).write(data);
    (a.offset(16) as MutPtr<i64>).write(capacity);
  }
}

export function mcu_array_detach(a: MutPtr<u8>, size: i64): void {
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const cap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  if (cap >= 0) return;
  _mcu_array_resize(a, length, size);
}

export function mcu_array_reserve(a: MutPtr<u8>, size: i64): void {
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const cap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  if (length < cap) return;
  const base = cap < 0 ? length : cap;
  _mcu_array_resize(a, base !== 0 ? base * 2 : 4, size);
}

export function mcu_array_grow(a: MutPtr<u8>, more: i64, size: i64, at: Ptr<u8>): void {
  const length = unsafe { (a.offset(8) as Ptr<i64>).read() };
  const cap = unsafe { (a.offset(16) as Ptr<i64>).read() };
  const denom = size !== 0 ? size : 1;
  if (more < 0 || more > 9223372036854775807 / denom - length) mcu_panic(at);
  if (length + more <= cap) return;
  const base = cap < 0 ? 0 : cap;
  const doubled = base * 2;
  const target = length + more;
  _mcu_array_resize(a, doubled > target ? doubled : target, size);
}

export function mcu_array_alloc(bytes: i64): MutPtr<u8> {
  return bytes === 0 ? unsafe { nullPtr<u8>() } : mcu_alloc(bytes);
}

export function mcu_array_zeroed(bytes: i64): MutPtr<u8> {
  const p = mcu_array_alloc(bytes);
  if (unsafe { (p as usize) !== 0 }) mcu_memset(p, 0, bytes as usize);
  return p;
}

export function mcu_bytes_copy(to: MutPtr<u8>, from: Ptr<u8>, count: i64): void {
  if (count > 0) mcu_memmove(to, from, count as usize);
}
`;

// Minimal unavoidable hardware startup shim: linker-script symbols, forwarding aliases for
// reserved libc/EABI/runtime names, Cortex-M .vectors section / FPU CPACR enable, RISC-V naked
// gp/sp entry, wfi halt instruction, and the optional arena buffer.
const STARTUP_SHIM = String.raw`#include <stddef.h>
#include <stdint.h>

int main(int argc, char **argv);
extern char __data_load[], __data_start[], __data_end[], __bss_start[], __bss_end[], __stack_top[];
extern void (*__init_array_start[])(void), (*__init_array_end[])(void);
void mcu_init_memory(char *data_start, char *data_end, const char *data_load, char *bss_start, char *bss_end);
void *mcu_memcpy(void *to, const void *from, size_t n);
void *mcu_memmove(void *to, const void *from, size_t n);
void *mcu_memset(void *to, int c, size_t n);
int mcu_memcmp(const void *a, const void *b, size_t n);
void mcu_panic(const char *message);
void mcu_panic_bounds(const char *message, int64_t index, int64_t length);
void mcu_panic_index(const char *message, int64_t index, int64_t length);
void mcu_panic_assert(const char *at, const char *message);
int32_t mcu_exit_code(void);
int32_t mcu_exiting(int32_t returned, int32_t code);
void mcu_exit_hook(void *block, void **vtable, int32_t before);
void mcu_constants(void (*drop)(void));
void mcu_args(int32_t argc, char **argv);

void *memcpy(void *to, const void *from, size_t n) { return mcu_memcpy(to, from, n); }
void *memmove(void *to, const void *from, size_t n) { return mcu_memmove(to, from, n); }
void *memset(void *to, int c, size_t n) { return mcu_memset(to, c, n); }
int memcmp(const void *a, const void *b, size_t n) { return mcu_memcmp(a, b, n); }
void fsh_rt_panic(const char *message) { mcu_panic(message); }
void fsh_rt_panic_bounds(const char *message, int64_t index, int64_t length) { mcu_panic_bounds(message, index, length); }
void fsh_rt_panic_index(const char *message, int64_t index, int64_t length) { mcu_panic_index(message, index, length); }
void fsh_rt_panic_assert(const char *at, const char *message) { mcu_panic_assert(at, message); }
int32_t fsh_rt_exit_code(void) { return mcu_exit_code(); }
int32_t fsh_rt_exiting(int32_t returned, int32_t code) { return mcu_exiting(returned, code); }
void fsh_rt_exit_hook(void *block, void **vtable, int32_t before) { mcu_exit_hook(block, vtable, before); }
void fsh_rt_constants(void (*drop)(void)) { mcu_constants(drop); }
void fsh_rt_args(int32_t argc, char **argv) { mcu_args(argc, argv); }

#ifdef __ARM_EABI__
void __aeabi_memcpy(void *to, const void *from, size_t n) { mcu_memcpy(to, from, n); }
void __aeabi_memcpy4(void *to, const void *from, size_t n) { mcu_memcpy(to, from, n); }
void __aeabi_memcpy8(void *to, const void *from, size_t n) { mcu_memcpy(to, from, n); }
void __aeabi_memmove(void *to, const void *from, size_t n) { mcu_memmove(to, from, n); }
void __aeabi_memmove4(void *to, const void *from, size_t n) { mcu_memmove(to, from, n); }
void __aeabi_memmove8(void *to, const void *from, size_t n) { mcu_memmove(to, from, n); }
void __aeabi_memset(void *to, size_t n, int c) { mcu_memset(to, c, n); }
void __aeabi_memset4(void *to, size_t n, int c) { mcu_memset(to, c, n); }
void __aeabi_memset8(void *to, size_t n, int c) { mcu_memset(to, c, n); }
void __aeabi_memclr(void *to, size_t n) { mcu_memset(to, 0, n); }
void __aeabi_memclr4(void *to, size_t n) { mcu_memset(to, 0, n); }
void __aeabi_memclr8(void *to, size_t n) { mcu_memset(to, 0, n); }
__attribute__((weak)) void __aeabi_unwind_cpp_pr0(void) {}
__attribute__((weak)) void __aeabi_unwind_cpp_pr1(void) {}
__attribute__((weak)) void __aeabi_unwind_cpp_pr2(void) {}
#endif

volatile const char *fsh_mcu_panic_message;
volatile int64_t fsh_mcu_panic_values[2];

void mcu_set_panic_message(const char *message) { fsh_mcu_panic_message = message; }
void mcu_set_panic_values(int64_t index, int64_t length) {
  fsh_mcu_panic_values[0] = index;
  fsh_mcu_panic_values[1] = length;
}

__attribute__((noreturn)) void mcu_halt_hw(void) {
  for (;;) __asm__ volatile("wfi");
}

#ifdef FSH_ARENA_BYTES
static _Alignas(8) unsigned char fsh_arena[FSH_ARENA_BYTES];
static size_t fsh_arena_used;
unsigned char *mcu_arena_base(void) { return fsh_arena; }
size_t mcu_arena_used_get(void) { return fsh_arena_used; }
void mcu_arena_used_set(size_t used) { fsh_arena_used = used; }
void *mcu_alloc(int64_t size);
void mcu_free(void *p);
void *mcu_calloc(size_t n, size_t size);
void *mcu_realloc(void *p, size_t size);
void mcu_array_detach(void *a, int64_t size);
void mcu_array_reserve(void *a, int64_t size);
void mcu_array_grow(void *a, int64_t more, int64_t size, const char *at);
void *mcu_array_alloc(int64_t bytes);
void *mcu_array_zeroed(int64_t bytes);
void mcu_bytes_copy(void *to, const void *from, int64_t count);
void *fsh_rt_alloc(int64_t size) { return mcu_alloc(size); }
void fsh_rt_free(void *p) { mcu_free(p); }
void *malloc(size_t size) { return mcu_alloc((int64_t)size); }
void free(void *p) { mcu_free(p); }
void *calloc(size_t n, size_t size) { return mcu_calloc(n, size); }
void *realloc(void *p, size_t size) { return mcu_realloc(p, size); }
void fsh_rt_array_detach(void *a, int64_t size) { mcu_array_detach(a, size); }
void fsh_rt_array_reserve(void *a, int64_t size) { mcu_array_reserve(a, size); }
void fsh_rt_array_grow(void *a, int64_t more, int64_t size, const char *at) { mcu_array_grow(a, more, size, at); }
void *fsh_rt_array_alloc(int64_t bytes) { return mcu_array_alloc(bytes); }
void *fsh_rt_array_zeroed(int64_t bytes) { return mcu_array_zeroed(bytes); }
void fsh_rt_bytes_copy(void *to, const void *from, int64_t count) { mcu_bytes_copy(to, from, count); }
#endif

static void fsh_mcu_start(void) {
  mcu_init_memory(__data_start, __data_end, __data_load, __bss_start, __bss_end);
#ifdef __ARM_FP
  *(volatile uint32_t *)0xE000ED88 |= 0xFu << 20;
  __asm__ volatile("dsb\n\tisb");
#endif
  for (void (**f)(void) = __init_array_start; f < __init_array_end; f++) (*f)();
  main(0, 0);
  mcu_halt_hw();
}

#ifdef __ARM_EABI__
void fsh_mcu_reset(void) { fsh_mcu_start(); }
static void fsh_mcu_fault(void) { mcu_halt_hw(); }
__attribute__((section(".vectors"), used)) static void *const fsh_mcu_vectors[16] = {
  [0] = __stack_top, [1] = (void *)fsh_mcu_reset, [2 ... 15] = (void *)fsh_mcu_fault,
};
#else
__attribute__((naked, section(".text.start"))) void fsh_mcu_reset(void) {
  __asm__ volatile(".option push\n\t.option norelax\n\tla gp, __global_pointer$\n\t.option pop\n\tla sp, __stack_top\n\tj fsh_mcu_start_c");
}
void fsh_mcu_start_c(void) { fsh_mcu_start(); }
#endif
`;

// The Fish board library, with the arena allocator when one is declared.
export function boardSource(arena: usize | undefined): string {
  return arena === undefined
    ? BOARD_CORE
    : `const FSH_ARENA_BYTES: usize = ${arena};\n${BOARD_CORE}${BOARD_ARENA}`;
}

// The tiny hardware startup shim that pairs with boardSource(arena).
export function startupShim(arena: usize | undefined): string {
  return arena === undefined
    ? STARTUP_SHIM
    : `#define FSH_ARENA_BYTES ${arena}\n${STARTUP_SHIM}`;
}

// What the arena gives a program, so a link missing them without one says to declare it.
const HEAP = [
  "fsh_rt_alloc",
  "fsh_rt_free",
  "fsh_rt_array_alloc",
  "fsh_rt_array_zeroed",
  "fsh_rt_array_detach",
  "fsh_rt_array_reserve",
  "fsh_rt_array_grow",
  "fsh_rt_bytes_copy",
  "malloc",
  "free",
  "calloc",
  "realloc",
];

function needs(name: string, arena: boolean): string {
  if (HEAP.includes(name) && !arena)
    return "the heap; declare a fixed arena with --arena <bytes>";
  if (
    name.startsWith("fsh_rt_str_") ||
    name.startsWith("fsh_rt_format_") ||
    name === "printf" ||
    name === "dprintf" ||
    name === "fflush"
  )
    return "strings or printing, which need the runtime; write to a peripheral's registers instead";
  if (name.startsWith("fsh_rt_array_"))
    return "an array operation the arena doesn't give; use push, indexing and length";
  return "the runtime, which a microcontroller build doesn't have";
}

// The error for a link that found `missing` undefined.
export function bareMetalRefusal(
  triple: string,
  missing: string[],
  arena: boolean,
): string {
  let names: string[] = [];
  for (const m of missing) if (!names.includes(m)) names.push(m);
  return [
    `fishc build: a ${triple} build has no runtime, and this program needs:`,
    ...names.map((n) => `  ${n}: ${needs(n, arena)}`),
  ].join("\n");
}
