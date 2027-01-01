// Array runtime implementation in Fish: checked size arithmetic, static read-only buffer
// copy-on-write detach, reserve, grow, shrink, extend, bytes append/copy, open, take, splice,
// reverse, and clone. Uses only fsh_rt_alloc, fsh_rt_free, fsh_rt_panic, and libc byte ops so
// the same implementation serves both hosted and bare-metal MCU targets.

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_panic(message: Ptr<u8>): void;
declare function memcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;
declare function memmove(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;
declare function memset(dst: MutPtr<u8>, c: i32, n: usize): MutPtr<u8>;

// Maximum signed 64-bit integer value (2^63 - 1).
export const I64_MAX: i64 = 9223372036854775807;

// Sentinel capacity marking a static read-only buffer (.rodata) that must be copied onto the
// heap before any mutation and must never be passed to fsh_rt_free.
export const FSH_ARRAY_STATIC_CAP: i64 = -1;

// Initial capacity allocated when growing an empty array on push or room reservation.
export const FSH_ARRAY_MIN_CAP: i64 = 4;

// NUL-terminated "capacity overflow\n" message stored without heap allocation.
const OVERFLOW_MSG: FixedArray<u8, 19> = [
  99, 97, 112, 97, 99, 105, 116, 121, 32, 111, 118, 101, 114, 102, 108, 111,
  119, 10, 0,
];

// C-compatible layout matching `typedef struct { char *data; int64_t length; int64_t capacity; } fsh_array;`.
@c
export class FshArray {
  data: MutPtr<u8> = unsafe { nullPtr<u8>() };
  length: i64 = 0;
  capacity: i64 = 0;
}

// Clamped splice range produced by normalizeSpliceRange.
export type SpliceRange = {
  at: i64;
  count: i64;
};

// Target pointer width in bytes, queried from the compiler rather than hardcoded.
export function arrayPointerSize(): i64 {
  return sizeOf<MutPtr<u8>>() as i64;
}

// Target size of the FshArray header struct in bytes.
export function arrayHeaderSize(): i64 {
  return sizeOf<FshArray>() as i64;
}

// Target-accurate byte offsets of length and capacity inside FshArray.
export function arrayLengthOffset(): i64 {
  return (sizeOf<FshArray>() as i64) - 16;
}

export function arrayCapacityOffset(): i64 {
  return (sizeOf<FshArray>() as i64) - 8;
}

// Field-level accessors on raw fsh_array pointers.
export function arrayReadData(a: Ptr<u8>): MutPtr<u8> {
  return unsafe { (a as Ptr<MutPtr<u8>>).read() };
}

export function arrayReadLength(a: Ptr<u8>): i64 {
  return unsafe { (a.offset(arrayLengthOffset()) as Ptr<i64>).read() };
}

export function arrayReadCapacity(a: Ptr<u8>): i64 {
  return unsafe { (a.offset(arrayCapacityOffset()) as Ptr<i64>).read() };
}

export function arrayWriteData(a: MutPtr<u8>, data: MutPtr<u8>): void {
  unsafe {
    (a as MutPtr<MutPtr<u8>>).write(data);
  }
}

export function arrayWriteLength(a: MutPtr<u8>, length: i64): void {
  unsafe {
    (a.offset(arrayLengthOffset()) as MutPtr<i64>).write(length);
  }
}

export function arrayWriteCapacity(a: MutPtr<u8>, capacity: i64): void {
  unsafe {
    (a.offset(arrayCapacityOffset()) as MutPtr<i64>).write(capacity);
  }
}

export function arrayWriteHeader(
  a: MutPtr<u8>,
  data: MutPtr<u8>,
  length: i64,
  capacity: i64,
): void {
  arrayWriteData(a, data);
  arrayWriteLength(a, length);
  arrayWriteCapacity(a, capacity);
}

// Panics with the standard capacity overflow message.
function panicOverflow(): void {
  const msg = OVERFLOW_MSG;
  unsafe {
    fsh_rt_panic(ptrOf(msg[0]));
  }
}

// Panics with a caller-provided location string when non-null, or the overflow message otherwise.
function panicOverflowAt(at: Ptr<u8>): void {
  if (!unsafe { at.isNull() }) {
    unsafe {
      fsh_rt_panic(at);
    }
    return;
  }
  panicOverflow();
}

// Checked non-negative addition: returns undefined if either operand is negative or a + b > I64_MAX.
export function checkedAddSize(a: i64, b: i64): i64 | undefined {
  if (a < 0 || b < 0) return undefined;
  if (a > I64_MAX - b) return undefined;
  return a + b;
}

// Checked non-negative subtraction: returns undefined if either operand is negative or b > a.
export function checkedSubSize(a: i64, b: i64): i64 | undefined {
  if (a < 0 || b < 0 || b > a) return undefined;
  return a - b;
}

// Checked non-negative multiplication: returns undefined if either operand is negative or
// count * elemSize overflows signed 64-bit byte counts.
export function checkedMulSize(count: i64, elemSize: i64): i64 | undefined {
  if (count < 0 || elemSize < 0) return undefined;
  if (count === 0 || elemSize === 0) return 0;
  if (count > I64_MAX / elemSize) return undefined;
  return count * elemSize;
}

// Computes the next capacity for a single-element push (fsh_rt_array_reserve):
// - If already heap-backed with spare room (curCap >= 0 && length < curCap), returns curCap.
// - Otherwise doubles cur (using length when curCap < 0), starting at FSH_ARRAY_MIN_CAP when 0.
// - Returns undefined if capacity doubling or byte-size multiplication overflows.
export function checkedReserveCap(
  curCap: i64,
  length: i64,
  elemSize: i64,
): i64 | undefined {
  if (length < 0 || elemSize < 0) return undefined;
  if (curCap >= 0 && length < curCap) {
    if (checkedMulSize(curCap, elemSize) === undefined) return undefined;
    return curCap;
  }
  const cur = curCap < 0 ? length : curCap;
  let nextCap: i64 = FSH_ARRAY_MIN_CAP;
  if (cur > 0) {
    if (cur > I64_MAX / 2) return undefined;
    nextCap = cur * 2;
  }
  if (checkedMulSize(nextCap, elemSize) === undefined) return undefined;
  return nextCap;
}

// Computes the next capacity for bulk room reservation (fsh_array_room, used by extend,
// bytes_append, open, and splice): starts from cur (or FSH_ARRAY_MIN_CAP if 0) and doubles
// until >= length + more, clamping the final doubling step to need if doubling would overflow.
export function checkedRoomCap(
  curCap: i64,
  length: i64,
  more: i64,
  elemSize: i64,
): i64 | undefined {
  if (length < 0 || more < 0 || elemSize < 0) return undefined;
  const need = checkedAddSize(length, more);
  if (need === undefined) return undefined;
  if (checkedMulSize(need!, elemSize) === undefined) return undefined;
  if (curCap >= 0 && need! <= curCap) return curCap;
  const cur = curCap < 0 ? length : curCap;
  let cap: i64 = cur > 0 ? cur : FSH_ARRAY_MIN_CAP;
  while (cap < need!) {
    cap = cap > I64_MAX / 2 ? need! : cap * 2;
  }
  if (checkedMulSize(cap, elemSize) === undefined) return need!;
  return cap;
}

// Computes the next capacity for explicit reserve (fsh_rt_array_grow):
// - Validates length + more and (length + more) * elemSize do not overflow.
// - If already heap-backed with room (curCap >= 0 && need <= curCap), returns curCap.
// - Otherwise grows to max(cur * 2, need) where cur = curCap < 0 ? 0 : curCap, so growing from
//   an empty or static array allocates exactly need elements (matching Vec::reserve).
export function checkedGrowCap(
  curCap: i64,
  length: i64,
  more: i64,
  elemSize: i64,
): i64 | undefined {
  if (length < 0 || more < 0 || elemSize < 0) return undefined;
  const need = checkedAddSize(length, more);
  if (need === undefined) return undefined;
  if (checkedMulSize(need!, elemSize) === undefined) return undefined;
  if (curCap >= 0 && need! <= curCap) return curCap;
  const cur = curCap < 0 ? 0 : curCap;
  let cap = need!;
  if (cur <= I64_MAX / 2 && cur * 2 > need!) cap = cur * 2;
  if (checkedMulSize(cap, elemSize) === undefined) return need!;
  return cap;
}

// Normalizes JavaScript/Fish splice indices (start may be negative or past length; deleteCount
// may be negative or exceed the remaining tail) into a valid [at, at + count] slice.
export function normalizeSpliceRange(
  length: i64,
  start: i64,
  deleteCount: i64,
): SpliceRange {
  if (length <= 0) return { at: 0, count: 0 };
  let at = start < 0 ? length + start : start;
  if (at < 0) at = 0;
  if (at > length) at = length;
  const avail = length - at;
  let count = deleteCount;
  if (count < 0) count = 0;
  if (count > avail) count = avail;
  return { at, count };
}

function requireMulSize(count: i64, elemSize: i64): i64 {
  const bytes = checkedMulSize(count, elemSize);
  if (bytes === undefined) {
    panicOverflow();
    return 0;
  }
  return bytes!;
}

// Reallocates the array's backing buffer to newCap elements of elemSize bytes, preserving
// length elements. Static buffers (capacity < 0) are copied without freeing static storage.
function arrayReallocBuffer(a: MutPtr<u8>, newCap: i64, elemSize: i64): void {
  const oldData = arrayReadData(unsafe { a as Ptr<u8> });
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const oldCap = arrayReadCapacity(unsafe { a as Ptr<u8> });
  const allocBytes = requireMulSize(newCap, elemSize);
  const copyBytes = requireMulSize(length, elemSize);
  const data =
    allocBytes > 0
      ? unsafe { fsh_rt_alloc(allocBytes) }
      : unsafe { nullPtr<u8>() };
  if (copyBytes > 0) {
    unsafe {
      memcpy(data, oldData as Ptr<u8>, copyBytes as usize);
    }
  }
  if (oldCap >= 0 && !unsafe { oldData.isNull() }) {
    unsafe {
      fsh_rt_free(oldData);
    }
  }
  arrayWriteData(a, data);
  arrayWriteCapacity(a, newCap);
}

// Allocates an array buffer for bytes bytes, or returns null for zero bytes.
export function arrayAlloc(bytes: i64): MutPtr<u8> {
  if (bytes < 0) {
    panicOverflow();
    return unsafe { nullPtr<u8>() };
  }
  if (bytes === 0) return unsafe { nullPtr<u8>() };
  return unsafe { fsh_rt_alloc(bytes) };
}

// Allocates a zero-initialized array buffer for bytes bytes, or returns null for zero bytes.
export function arrayZeroed(bytes: i64): MutPtr<u8> {
  const p = arrayAlloc(bytes);
  if (!unsafe { p.isNull() }) {
    unsafe {
      memset(p, 0, bytes as usize);
    }
  }
  return p;
}

// Copies count bytes between possibly overlapping regions.
export function bytesCopy(to: MutPtr<u8>, from: Ptr<u8>, count: i64): void {
  if (count > 0) {
    unsafe {
      memmove(to, from, count as usize);
    }
  }
}

// Detaches a static read-only array buffer (capacity < 0) into a writable heap copy without
// freeing the static storage. Heap-backed arrays are left untouched.
export function arrayDetach(a: MutPtr<u8>, elemSize: i64): void {
  const cap = arrayReadCapacity(unsafe { a as Ptr<u8> });
  if (cap >= 0) return;
  const oldData = arrayReadData(unsafe { a as Ptr<u8> });
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const bytes = requireMulSize(length, elemSize);
  const data =
    bytes > 0 ? unsafe { fsh_rt_alloc(bytes) } : unsafe { nullPtr<u8>() };
  if (bytes > 0) {
    unsafe {
      memcpy(data, oldData as Ptr<u8>, bytes as usize);
    }
  }
  arrayWriteData(a, data);
  arrayWriteCapacity(a, length);
}

// Ensures room for at least one more element, doubling capacity when full and detaching static
// buffers as needed.
export function arrayReserve(a: MutPtr<u8>, elemSize: i64): void {
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const cap = arrayReadCapacity(unsafe { a as Ptr<u8> });
  if (cap >= 0 && length < cap) return;
  const nextCap = checkedReserveCap(cap, length, elemSize);
  if (nextCap === undefined) {
    panicOverflow();
    return;
  }
  arrayReallocBuffer(a, nextCap!, elemSize);
}

// Ensures room for at least more elements past length, doubling as needed.
export function arrayRoom(a: MutPtr<u8>, more: i64, elemSize: i64): void {
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const cap = arrayReadCapacity(unsafe { a as Ptr<u8> });
  const nextCap = checkedRoomCap(cap, length, more, elemSize);
  if (nextCap === undefined) {
    panicOverflow();
    return;
  }
  if (cap >= 0 && nextCap! === cap) return;
  arrayReallocBuffer(a, nextCap!, elemSize);
}

// Ensures room for at least more elements past length (Vec::reserve semantics), panicking at
// `at` on negative count or size overflow.
export function arrayGrow(
  a: MutPtr<u8>,
  more: i64,
  elemSize: i64,
  at: Ptr<u8>,
): void {
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const cap = arrayReadCapacity(unsafe { a as Ptr<u8> });
  const nextCap = checkedGrowCap(cap, length, more, elemSize);
  if (nextCap === undefined) {
    panicOverflowAt(at);
    return;
  }
  if (cap >= 0 && nextCap! === cap) return;
  arrayReallocBuffer(a, nextCap!, elemSize);
}

// Releases spare capacity past length, freeing the entire buffer when empty. Static buffers
// (capacity < 0) are never freed or reallocated.
export function arrayShrink(a: MutPtr<u8>, elemSize: i64): void {
  const cap = arrayReadCapacity(unsafe { a as Ptr<u8> });
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  if (cap < 0 || cap === length) return;
  const oldData = arrayReadData(unsafe { a as Ptr<u8> });
  const bytes = requireMulSize(length, elemSize);
  const data =
    bytes > 0 ? unsafe { fsh_rt_alloc(bytes) } : unsafe { nullPtr<u8>() };
  if (bytes > 0) {
    unsafe {
      memcpy(data, oldData as Ptr<u8>, bytes as usize);
    }
  }
  if (!unsafe { oldData.isNull() }) {
    unsafe {
      fsh_rt_free(oldData);
    }
  }
  arrayWriteData(a, data);
  arrayWriteCapacity(a, length);
}

// Moves every element of `from` onto the end of `a`, then frees `from`'s heap buffer (leaving
// static `.rodata` buffers unfreed). Self-extension (`a === from`) duplicates `a`'s elements in
// place without freeing `a`'s backing buffer.
export function arrayExtend(
  a: MutPtr<u8>,
  from: MutPtr<u8>,
  elemSize: i64,
): void {
  if (a === from) {
    const srcLen = arrayReadLength(unsafe { a as Ptr<u8> });
    arrayRoom(a, srcLen, elemSize);
    const dstData = arrayReadData(unsafe { a as Ptr<u8> });
    if (srcLen > 0) {
      const copyBytes = requireMulSize(srcLen, elemSize);
      if (copyBytes > 0) {
        unsafe {
          memmove(
            dstData.offset(copyBytes),
            dstData as Ptr<u8>,
            copyBytes as usize,
          );
        }
      }
    }
    arrayWriteLength(a, srcLen + srcLen);
    return;
  }
  const srcData = arrayReadData(unsafe { from as Ptr<u8> });
  const srcLen = arrayReadLength(unsafe { from as Ptr<u8> });
  const srcCap = arrayReadCapacity(unsafe { from as Ptr<u8> });
  arrayRoom(a, srcLen, elemSize);
  const dstData = arrayReadData(unsafe { a as Ptr<u8> });
  const dstLen = arrayReadLength(unsafe { a as Ptr<u8> });
  if (srcLen > 0) {
    const dstOff = requireMulSize(dstLen, elemSize);
    const copyBytes = requireMulSize(srcLen, elemSize);
    if (copyBytes > 0) {
      unsafe {
        memcpy(dstData.offset(dstOff), srcData as Ptr<u8>, copyBytes as usize);
      }
    }
  }
  arrayWriteLength(a, dstLen + srcLen);
  if (srcCap >= 0 && !unsafe { srcData.isNull() }) {
    unsafe {
      fsh_rt_free(srcData);
    }
  }
}

// Appends count bytes from `from` onto the end of byte array `a`. If `from` aliases inside
// `a`'s existing buffer, rebases the source pointer after any reallocation.
export function bytesAppend(a: MutPtr<u8>, from: Ptr<u8>, count: i64): void {
  const oldData = arrayReadData(unsafe { a as Ptr<u8> });
  const oldLen = arrayReadLength(unsafe { a as Ptr<u8> });
  let aliased = false;
  let rel: i64 = 0;
  if (count > 0 && oldLen > 0 && !unsafe { oldData.isNull() }) {
    const baseAddr = unsafe { oldData as usize };
    const fromAddr = unsafe { from as usize };
    const span = oldLen as usize;
    if (fromAddr >= baseAddr && fromAddr - baseAddr < span) {
      aliased = true;
      rel = (fromAddr - baseAddr) as i64;
    }
  }
  arrayRoom(a, count, 1);
  const dstData = arrayReadData(unsafe { a as Ptr<u8> });
  const dstLen = arrayReadLength(unsafe { a as Ptr<u8> });
  if (count > 0) {
    const src = aliased ? unsafe { dstData.offset(rel) as Ptr<u8> } : from;
    unsafe {
      memmove(dstData.offset(dstLen), src, count as usize);
    }
  }
  arrayWriteLength(a, dstLen + count);
}

// Opens count slots at index `at`, shifting elements from `at` upward; the caller fills the slots.
export function arrayOpen(
  a: MutPtr<u8>,
  at: i64,
  count: i64,
  elemSize: i64,
): void {
  arrayRoom(a, count, elemSize);
  const data = arrayReadData(unsafe { a as Ptr<u8> });
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const tail = length - at;
  if (tail > 0) {
    const srcOff = requireMulSize(at, elemSize);
    const dstOff = requireMulSize(at + count, elemSize);
    const tailBytes = requireMulSize(tail, elemSize);
    if (tailBytes > 0) {
      unsafe {
        memmove(
          data.offset(dstOff),
          data.offset(srcOff) as Ptr<u8>,
          tailBytes as usize,
        );
      }
    }
  }
  arrayWriteLength(a, length + count);
}

// Moves count elements starting at index `at` out into `out`, closing the gap in `a`.
export function arrayTake(
  a: MutPtr<u8>,
  at: i64,
  count: i64,
  elemSize: i64,
  out: MutPtr<u8>,
): void {
  let data = arrayReadData(unsafe { a as Ptr<u8> });
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const takeBytes = requireMulSize(count, elemSize);
  const outData =
    takeBytes > 0
      ? unsafe { fsh_rt_alloc(takeBytes) }
      : unsafe { nullPtr<u8>() };
  if (takeBytes > 0) {
    const atOff = requireMulSize(at, elemSize);
    unsafe {
      memcpy(outData, data.offset(atOff) as Ptr<u8>, takeBytes as usize);
    }
  }
  arrayWriteHeader(out, outData, count, count);
  const tail = length - at - count;
  if (tail > 0) {
    arrayDetach(a, elemSize);
    data = arrayReadData(unsafe { a as Ptr<u8> });
    const dstOff = requireMulSize(at, elemSize);
    const srcOff = requireMulSize(at + count, elemSize);
    const tailBytes = requireMulSize(tail, elemSize);
    if (tailBytes > 0) {
      unsafe {
        memmove(
          data.offset(dstOff),
          data.offset(srcOff) as Ptr<u8>,
          tailBytes as usize,
        );
      }
    }
  }
  arrayWriteLength(a, length - count);
}

// Moves count elements at index `at` out into `out` and leaves room at `at` for `items`
// replacement elements, shifting the tail by the net delta; the caller fills the open slots.
export function arraySplice(
  a: MutPtr<u8>,
  at: i64,
  count: i64,
  items: i64,
  elemSize: i64,
  out: MutPtr<u8>,
): void {
  let data = arrayReadData(unsafe { a as Ptr<u8> });
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  const takeBytes = requireMulSize(count, elemSize);
  const outData =
    takeBytes > 0
      ? unsafe { fsh_rt_alloc(takeBytes) }
      : unsafe { nullPtr<u8>() };
  if (takeBytes > 0) {
    const atOff = requireMulSize(at, elemSize);
    unsafe {
      memcpy(outData, data.offset(atOff) as Ptr<u8>, takeBytes as usize);
    }
  }
  arrayWriteHeader(out, outData, count, count);
  const tail = length - at - count;
  if (items > count) {
    arrayRoom(a, items - count, elemSize);
  } else if (items > 0 || tail > 0) {
    arrayDetach(a, elemSize);
  }
  if (items === count) return;
  data = arrayReadData(unsafe { a as Ptr<u8> });
  if (tail > 0) {
    const dstOff = requireMulSize(at + items, elemSize);
    const srcOff = requireMulSize(at + count, elemSize);
    const tailBytes = requireMulSize(tail, elemSize);
    if (tailBytes > 0) {
      unsafe {
        memmove(
          data.offset(dstOff),
          data.offset(srcOff) as Ptr<u8>,
          tailBytes as usize,
        );
      }
    }
  }
  arrayWriteLength(a, length + (items - count));
}

// Reverses elements in place, detaching a static buffer first when length > 1.
export function arrayReverse(a: MutPtr<u8>, elemSize: i64): void {
  const length = arrayReadLength(unsafe { a as Ptr<u8> });
  if (length <= 1 || elemSize <= 0) return;
  arrayDetach(a, elemSize);
  const data = arrayReadData(unsafe { a as Ptr<u8> });
  let i: i64 = 0;
  let j: i64 = length - 1;
  while (i < j) {
    const xOff = requireMulSize(i, elemSize);
    const yOff = requireMulSize(j, elemSize);
    let b: i64 = 0;
    while (b < elemSize) {
      unsafe {
        const px = data.offset(xOff + b);
        const py = data.offset(yOff + b);
        const tmp = px.read();
        px.write(py.read());
        py.write(tmp);
      }
      b = b + 1;
    }
    i = i + 1;
    j = j - 1;
  }
}

// Clones an array's live bytes into a freshly allocated heap buffer in `out`.
export function arrayClone(a: Ptr<u8>, elemSize: i64, out: MutPtr<u8>): void {
  const srcData = arrayReadData(a);
  const length = arrayReadLength(a);
  const bytes = requireMulSize(length, elemSize);
  const data =
    bytes > 0 ? unsafe { fsh_rt_alloc(bytes) } : unsafe { nullPtr<u8>() };
  if (bytes > 0) {
    unsafe {
      memcpy(data, srcData as Ptr<u8>, bytes as usize);
    }
  }
  arrayWriteHeader(out, data, length, length);
}

// Frees a heap-backed array buffer (ignoring static buffers with capacity < 0) and resets it.
export function arrayFree(a: MutPtr<u8>): void {
  const data = arrayReadData(unsafe { a as Ptr<u8> });
  const cap = arrayReadCapacity(unsafe { a as Ptr<u8> });
  if (cap >= 0 && !unsafe { data.isNull() }) {
    unsafe {
      fsh_rt_free(data);
    }
  }
  arrayWriteHeader(a, unsafe { nullPtr<u8>() }, 0, 0);
}
