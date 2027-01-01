// C-ABI Fish runtime unit for array operations, matching src/runtime/collections.c,
// src/runtime/profile.c, and src/mcu.fsh. Exports only C-ABI fsh_* symbols so this module
// compiles cleanly as a standalone runtime object (`--lib --runtime-unit-obj --emit-obj`).
import {
  arrayAlloc,
  arrayDetach,
  arrayExtend,
  arrayGrow,
  arrayOpen,
  arrayReserve,
  arrayReverse,
  arrayShrink,
  arraySplice,
  arrayTake,
  arrayZeroed,
  bytesAppend,
  bytesCopy,
} from "./collections_core.fsh";

// Detaches a static read-only array buffer (capacity < 0) into a writable heap copy.
export function fsh_rt_array_detach(a: MutPtr<u8>, size: i64): void {
  arrayDetach(a, size);
}

// Ensures room for one more element of `size` bytes, doubling capacity when full.
export function fsh_rt_array_reserve(a: MutPtr<u8>, size: i64): void {
  arrayReserve(a, size);
}

// Ensures room for at least `more` elements past length, panicking at `at` on overflow.
export function fsh_rt_array_grow(
  a: MutPtr<u8>,
  more: i64,
  size: i64,
  at: Ptr<u8>,
): void {
  arrayGrow(a, more, size, at);
}

// Gives back spare capacity past length, freeing the whole buffer when empty.
export function fsh_rt_array_shrink(a: MutPtr<u8>, size: i64): void {
  arrayShrink(a, size);
}

// Moves every element of `from` onto the end of `a`, then frees `from`'s heap buffer.
export function fsh_rt_array_extend(
  a: MutPtr<u8>,
  from: MutPtr<u8>,
  size: i64,
): void {
  arrayExtend(a, from, size);
}

// Copies `count` bytes from `from` onto the end of byte array `a`.
export function fsh_rt_bytes_append(
  a: MutPtr<u8>,
  from: Ptr<u8>,
  count: i64,
): void {
  bytesAppend(a, from, count);
}

// Opens `count` slots at index `at`, shifting elements from there up; the caller fills them.
export function fsh_rt_array_open(
  a: MutPtr<u8>,
  at: i64,
  count: i64,
  size: i64,
): void {
  arrayOpen(a, at, count, size);
}

// Moves `count` elements at index `at` out into `out`, closing the gap in `a`.
export function fsh_rt_array_take(
  a: MutPtr<u8>,
  at: i64,
  count: i64,
  size: i64,
  out: MutPtr<u8>,
): void {
  arrayTake(a, at, count, size, out);
}

// Moves `count` elements at index `at` out into `out` and leaves room for `items` elements.
export function fsh_rt_array_splice(
  a: MutPtr<u8>,
  at: i64,
  count: i64,
  items: i64,
  size: i64,
  out: MutPtr<u8>,
): void {
  arraySplice(a, at, count, items, size, out);
}

// Reverses the elements of `a` in place.
export function fsh_rt_array_reverse(a: MutPtr<u8>, size: i64): void {
  arrayReverse(a, size);
}

// Allocates an array buffer for `bytes` bytes, or returns null for zero bytes.
export function fsh_rt_array_alloc(bytes: i64): MutPtr<u8> {
  return arrayAlloc(bytes);
}

// Allocates a zero-initialized array buffer for `bytes` bytes, or returns null for zero bytes.
export function fsh_rt_array_zeroed(bytes: i64): MutPtr<u8> {
  return arrayZeroed(bytes);
}

// Copies `count` bytes between possibly overlapping regions.
export function fsh_rt_bytes_copy(
  to: MutPtr<u8>,
  from: Ptr<u8>,
  count: i64,
): void {
  bytesCopy(to, from, count);
}
