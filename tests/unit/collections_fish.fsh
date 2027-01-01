// Standalone unit tests for the Fish array runtime unit
// (src/runtime/fish/collections_core.fsh and src/runtime/fish/collections.fsh).
import {
  fsh_rt_array_alloc,
  fsh_rt_array_detach,
  fsh_rt_array_extend,
  fsh_rt_array_grow,
  fsh_rt_array_open,
  fsh_rt_array_reserve,
  fsh_rt_array_reverse,
  fsh_rt_array_shrink,
  fsh_rt_array_splice,
  fsh_rt_array_take,
  fsh_rt_array_zeroed,
  fsh_rt_bytes_append,
  fsh_rt_bytes_copy,
} from "../../src/runtime/fish/collections.fsh";
import {
  arrayCapacityOffset,
  arrayClone,
  arrayFree,
  arrayHeaderSize,
  arrayLengthOffset,
  arrayPointerSize,
  arrayReadCapacity,
  arrayReadData,
  arrayReadLength,
  arrayWriteHeader,
  arrayWriteLength,
  checkedAddSize,
  checkedGrowCap,
  checkedMulSize,
  checkedReserveCap,
  checkedRoomCap,
  checkedSubSize,
  FSH_ARRAY_MIN_CAP,
  FSH_ARRAY_STATIC_CAP,
  I64_MAX,
  normalizeSpliceRange,
} from "../../src/runtime/fish/collections_core.fsh";

declare function fsh_rt_free(ptr: MutPtr<u8>): void;

// Allocates a zero-initialized fsh_array header on the heap.
function allocHeader(): MutPtr<u8> {
  return fsh_rt_array_zeroed(arrayHeaderSize());
}

// Frees both the array's backing buffer (if heap-owned) and the header struct itself.
function destroyHeader(a: MutPtr<u8>): void {
  arrayFree(a);
  unsafe {
    fsh_rt_free(a);
  }
}

// Helper to push an i64 element into a fsh_array using the C-ABI reserve function.
function pushI64(a: MutPtr<u8>, value: i64): void {
  fsh_rt_array_reserve(a, 8);
  const data = arrayReadData(unsafe { a as Ptr<u8> });
  const len = arrayReadLength(unsafe { a as Ptr<u8> });
  unsafe {
    (data as MutPtr<i64>).offset(len).write(value);
  }
  arrayWriteLength(a, len + 1);
}

// Helper to read all i64 elements from a fsh_array into a Fish array for assertions.
function readI64s(a: Ptr<u8>): i64[] {
  const data = arrayReadData(a);
  const len = arrayReadLength(a);
  let out: i64[] = [];
  for (let i: i64 = 0; i < len; i++) {
    out.push(unsafe { (data as Ptr<i64>).offset(i).read() });
  }
  return out;
}

function readU8s(a: Ptr<u8>): u8[] {
  const data = arrayReadData(a);
  const len = arrayReadLength(a);
  let out: u8[] = [];
  for (let i: i64 = 0; i < len; i++) {
    out.push(unsafe { data.offset(i).read() });
  }
  return out;
}

function eqI64(a: Ref<i64[]>, b: Ref<i64[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function eqU8(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

test("struct layout uses target pointer size and matches C fsh_array", () => {
  const ptrSize = arrayPointerSize();
  assert(
    ptrSize === 4 || ptrSize === 8,
    `expected 4 or 8 byte pointers, got ${ptrSize}`,
  );
  const hdrSize = arrayHeaderSize();
  assert(
    hdrSize === 24 || hdrSize === 20,
    `expected 20 or 24-byte C fsh_array header, got ${hdrSize}`,
  );
  assert(
    arrayLengthOffset() === hdrSize - 16,
    "length offset matches header layout",
  );
  assert(
    arrayCapacityOffset() === hdrSize - 8,
    "capacity offset matches header layout",
  );
});

test("checkedAddSize, checkedSubSize, and checkedMulSize detect overflow and negatives", () => {
  // Normal values
  assert(checkedAddSize(0, 0) === 0, "0 + 0 = 0");
  assert(checkedAddSize(10, 25) === 35, "10 + 25 = 35");
  assert(checkedAddSize(I64_MAX, 0) === I64_MAX, "I64_MAX + 0 = I64_MAX");
  assert(checkedAddSize(I64_MAX - 5, 5) === I64_MAX, "exact boundary add");

  // Add overflow and negatives
  assert(checkedAddSize(I64_MAX, 1) === undefined, "I64_MAX + 1 overflows");
  assert(
    checkedAddSize(I64_MAX / 2 + 1, I64_MAX / 2 + 1) === undefined,
    "half+1 + half+1 overflows",
  );
  assert(checkedAddSize(-1, 5) === undefined, "negative lhs rejected");
  assert(checkedAddSize(5, -1) === undefined, "negative rhs rejected");

  // Sub
  assert(checkedSubSize(10, 3) === 7, "10 - 3 = 7");
  assert(checkedSubSize(10, 10) === 0, "10 - 10 = 0");
  assert(checkedSubSize(3, 10) === undefined, "underflow rejected");
  assert(checkedSubSize(-1, 0) === undefined, "negative lhs sub rejected");
  assert(checkedSubSize(5, -1) === undefined, "negative rhs sub rejected");

  // Mul normal and zero
  assert(checkedMulSize(0, I64_MAX) === 0, "0 * I64_MAX = 0");
  assert(checkedMulSize(I64_MAX, 0) === 0, "I64_MAX * 0 = 0");
  assert(checkedMulSize(1024, 8) === 8192, "1024 * 8 = 8192");
  assert(
    checkedMulSize(I64_MAX / 8, 8) === (I64_MAX / 8) * 8,
    "max count for 8-byte elems",
  );

  // Mul overflow and negatives
  assert(
    checkedMulSize(I64_MAX / 8 + 1, 8) === undefined,
    "8-byte element mul overflow",
  );
  assert(checkedMulSize(I64_MAX, 2) === undefined, "I64_MAX * 2 overflows");
  assert(
    checkedMulSize(4294967296, 4294967296) === undefined,
    "2^32 * 2^32 overflows i64",
  );
  assert(checkedMulSize(-1, 8) === undefined, "negative count rejected");
  assert(checkedMulSize(8, -1) === undefined, "negative elemSize rejected");
});

test("checkedReserveCap, checkedRoomCap, and checkedGrowCap handle growth, static cap, and overflow", () => {
  // Reserve from empty -> min cap (4), then doubling
  assert(
    checkedReserveCap(0, 0, 8) === FSH_ARRAY_MIN_CAP,
    "empty reserve -> 4",
  );
  assert(checkedReserveCap(4, 2, 8) === 4, "spare room keeps cap");
  assert(checkedReserveCap(4, 4, 8) === 8, "full cap 4 -> 8");
  assert(checkedReserveCap(8, 8, 8) === 16, "full cap 8 -> 16");

  // Reserve from static .rodata (capacity = -1)
  assert(
    checkedReserveCap(FSH_ARRAY_STATIC_CAP, 0, 8) === FSH_ARRAY_MIN_CAP,
    "empty static reserve -> 4",
  );
  assert(
    checkedReserveCap(FSH_ARRAY_STATIC_CAP, 3, 8) === 6,
    "static len 3 reserve -> 6",
  );

  // Reserve overflow
  assert(
    checkedReserveCap(I64_MAX / 2 + 1, I64_MAX / 2 + 1, 1) === undefined,
    "doubling past I64_MAX overflows",
  );
  assert(
    checkedReserveCap(I64_MAX / 16 + 1, I64_MAX / 16 + 1, 16) === undefined,
    "doubled cap * elemSize overflows",
  );
  assert(checkedReserveCap(0, -1, 8) === undefined, "negative length rejected");
  assert(checkedReserveCap(0, 0, -8) === undefined, "negative size rejected");

  // Room cap
  assert(checkedRoomCap(0, 0, 1, 8) === 4, "room 0+1 -> 4");
  assert(checkedRoomCap(0, 0, 10, 8) === 16, "room 0+10 -> 16");
  assert(checkedRoomCap(16, 10, 6, 8) === 16, "room 10+6 fits in 16");
  assert(checkedRoomCap(16, 10, 7, 8) === 32, "room 10+7 -> 32");
  assert(
    checkedRoomCap(FSH_ARRAY_STATIC_CAP, 3, 2, 8) === 6,
    "static len 3 + 2 -> 6",
  );
  assert(
    checkedRoomCap(0, I64_MAX - 5, 6, 1) === undefined,
    "room add overflow",
  );
  assert(
    checkedRoomCap(0, 10, I64_MAX / 8, 8) === undefined,
    "room mul overflow",
  );
  assert(checkedRoomCap(4, 2, -1, 8) === undefined, "negative more rejected");

  // Grow cap (Vec::reserve semantics: exact from 0 or static, at least 2x from heap)
  assert(checkedGrowCap(0, 0, 10, 8) === 10, "grow from 0 gives exact 10");
  assert(
    checkedGrowCap(FSH_ARRAY_STATIC_CAP, 3, 5, 8) === 8,
    "grow from static gives exact 3+5",
  );
  assert(checkedGrowCap(10, 6, 4, 8) === 10, "grow fits in existing cap");
  assert(checkedGrowCap(10, 6, 5, 8) === 20, "grow doubles 10 -> 20");
  assert(
    checkedGrowCap(10, 6, 50, 8) === 56,
    "grow large request exceeds 2x -> 56",
  );
  assert(
    checkedGrowCap(0, 1, I64_MAX, 1) === undefined,
    "grow add overflow rejected",
  );
  assert(
    checkedGrowCap(0, 0, I64_MAX / 8 + 1, 8) === undefined,
    "grow byte overflow rejected",
  );
  assert(
    checkedGrowCap(10, 5, -3, 8) === undefined,
    "grow negative more rejected",
  );
});

test("normalizeSpliceRange clamps negative, out-of-range, and empty indices", () => {
  const r1 = normalizeSpliceRange(5, -2, 10);
  assert(r1.at === 3 && r1.count === 2, "negative start clamped to tail");

  const r2 = normalizeSpliceRange(5, -100, 3);
  assert(r2.at === 0 && r2.count === 3, "very negative start clamps to 0");

  const r3 = normalizeSpliceRange(5, 99, 3);
  assert(r3.at === 5 && r3.count === 0, "start past length clamps to length");

  const r4 = normalizeSpliceRange(5, 2, -5);
  assert(r4.at === 2 && r4.count === 0, "negative deleteCount clamps to 0");

  const r5 = normalizeSpliceRange(0, -1, 5);
  assert(r5.at === 0 && r5.count === 0, "empty array gives (0, 0)");
});

test("C ABI reserve, grow, shrink, alloc, zeroed, and bytes_copy", () => {
  // alloc(0) and zeroed(0) return null
  assert(
    unsafe { fsh_rt_array_alloc(0).isNull() },
    "alloc(0) should return null",
  );
  assert(
    unsafe { fsh_rt_array_zeroed(0).isNull() },
    "zeroed(0) should return null",
  );

  // zeroed(16) is all zero bytes
  const z = fsh_rt_array_zeroed(16);
  assert(!unsafe { z.isNull() }, "zeroed(16) non-null");
  for (let i: i64 = 0; i < 16; i++) {
    assert(unsafe { z.offset(i).read() } === 0, "zeroed byte must be 0");
  }
  // bytes_copy overlapping shift right
  for (let i: i64 = 0; i < 8; i++) {
    unsafe {
      z.offset(i).write((i + 1) as u8);
    }
  }
  fsh_rt_bytes_copy(unsafe { z.offset(2) }, unsafe { z as Ptr<u8> }, 6);
  assert(unsafe { z.offset(2).read() } === 1, "overlap right [2] = 1");
  assert(unsafe { z.offset(7).read() } === 6, "overlap right [7] = 6");
  unsafe {
    fsh_rt_free(z);
  }

  // Reserve and push 10 elements
  const ap = allocHeader();
  for (let i: i64 = 0; i < 10; i++) {
    pushI64(ap, i * 10);
  }
  assert(arrayReadLength(unsafe { ap as Ptr<u8> }) === 10, "length is 10");
  assert(
    arrayReadCapacity(unsafe { ap as Ptr<u8> }) === 16,
    "capacity doubled 4 -> 8 -> 16",
  );
  assert(
    eqI64(
      readI64s(unsafe { ap as Ptr<u8> }),
      [0, 10, 20, 30, 40, 50, 60, 70, 80, 90],
    ),
    "pushed elements preserved",
  );

  // Grow by 20 more -> doubles 16 -> 32 (>= 30)
  fsh_rt_array_grow(ap, 20, 8, unsafe { nullPtr<u8>() as Ptr<u8> });
  assert(
    arrayReadCapacity(unsafe { ap as Ptr<u8> }) === 32,
    "grow doubled 16 -> 32",
  );
  assert(arrayReadLength(unsafe { ap as Ptr<u8> }) === 10, "grow keeps length");

  // Shrink down to exact length 10
  fsh_rt_array_shrink(ap, 8);
  assert(
    arrayReadCapacity(unsafe { ap as Ptr<u8> }) === 10,
    "shrink sets capacity to 10",
  );
  assert(
    eqI64(
      readI64s(unsafe { ap as Ptr<u8> }),
      [0, 10, 20, 30, 40, 50, 60, 70, 80, 90],
    ),
    "shrink preserves elements",
  );

  // Shrink empty array frees buffer and sets data to null
  arrayWriteLength(ap, 0);
  fsh_rt_array_shrink(ap, 8);
  assert(
    arrayReadCapacity(unsafe { ap as Ptr<u8> }) === 0,
    "empty shrink sets capacity 0",
  );
  assert(
    unsafe { arrayReadData(unsafe { ap as Ptr<u8> }).isNull() },
    "empty shrink sets data null",
  );

  destroyHeader(ap);
});

test("static .rodata (capacity === -1) copy-on-write detach does not free static storage", () => {
  // Simulate a static read-only buffer in stack/rodata memory (never heap-allocated).
  let staticBuf: FixedArray<i64, 4> = [11, 22, 33, 44];
  const staticPtr = unsafe { mutPtrOf(staticBuf[0]) as MutPtr<u8> };
  const ap = allocHeader();
  arrayWriteHeader(ap, staticPtr, 4, FSH_ARRAY_STATIC_CAP);

  // Shrink on a static array is a no-op and must not touch static storage.
  fsh_rt_array_shrink(ap, 8);
  assert(
    arrayReadCapacity(unsafe { ap as Ptr<u8> }) === FSH_ARRAY_STATIC_CAP,
    "shrink leaves static array static",
  );

  // Detach copies static bytes into a heap buffer without freeing staticBuf.
  fsh_rt_array_detach(ap, 8);
  assert(
    arrayReadCapacity(unsafe { ap as Ptr<u8> }) === 4,
    "detach sets capacity to length",
  );
  const detachedData = arrayReadData(unsafe { ap as Ptr<u8> });
  assert(detachedData !== staticPtr, "detach allocates distinct heap buffer");
  assert(
    eqI64(readI64s(unsafe { ap as Ptr<u8> }), [11, 22, 33, 44]),
    "detach copied static data",
  );

  // Mutating the detached heap buffer does not alter staticBuf.
  unsafe {
    (detachedData as MutPtr<i64>).offset(0).write(999);
  }
  assert(staticBuf[0] === 11, "static buffer remains unmodified");
  destroyHeader(ap);

  // Reverse on a static array detaches first and leaves staticBuf untouched.
  const rp = allocHeader();
  arrayWriteHeader(rp, staticPtr, 4, FSH_ARRAY_STATIC_CAP);
  fsh_rt_array_reverse(rp, 8);
  assert(
    arrayReadCapacity(unsafe { rp as Ptr<u8> }) === 4,
    "reverse detached static array",
  );
  assert(
    eqI64(readI64s(unsafe { rp as Ptr<u8> }), [44, 33, 22, 11]),
    "reverse reversed elements",
  );
  assert(staticBuf[0] === 11 && staticBuf[3] === 44, "staticBuf still intact");
  destroyHeader(rp);

  // Reserve on a static array detaches and doubles without freeing staticBuf.
  const resP = allocHeader();
  arrayWriteHeader(resP, staticPtr, 4, FSH_ARRAY_STATIC_CAP);
  pushI64(resP, 55);
  assert(
    arrayReadCapacity(unsafe { resP as Ptr<u8> }) === 8,
    "reserve on static len 4 -> cap 8",
  );
  assert(
    eqI64(readI64s(unsafe { resP as Ptr<u8> }), [11, 22, 33, 44, 55]),
    "push onto static array succeeded",
  );
  destroyHeader(resP);
});

test("C ABI splice covers delete, insert, replace, start/middle/end, and empty array", () => {
  const ap = allocHeader();
  const rp = allocHeader();
  for (let i: i64 = 1; i <= 5; i++) pushI64(ap, i);

  // Delete 2 elements at middle (index 1: removes 2, 3), insert 0
  fsh_rt_array_splice(ap, 1, 2, 0, 8, rp);
  assert(
    eqI64(readI64s(unsafe { rp as Ptr<u8> }), [2, 3]),
    "splice deleted [2, 3]",
  );
  assert(
    eqI64(readI64s(unsafe { ap as Ptr<u8> }), [1, 4, 5]),
    "remaining [1, 4, 5]",
  );
  arrayFree(rp);

  // Insert 3 elements at start (index 0: removes 0, opens 3)
  fsh_rt_array_splice(ap, 0, 0, 3, 8, rp);
  assert(arrayReadLength(unsafe { rp as Ptr<u8> }) === 0, "insert removed 0");
  const d1 = unsafe { arrayReadData(ap as Ptr<u8>) as MutPtr<i64> };
  unsafe {
    d1.offset(0).write(100);
    d1.offset(1).write(200);
    d1.offset(2).write(300);
  }
  assert(
    eqI64(readI64s(unsafe { ap as Ptr<u8> }), [100, 200, 300, 1, 4, 5]),
    "inserted at start",
  );
  arrayFree(rp);

  // Replace equal count (index 2: remove 2, insert 2)
  fsh_rt_array_splice(ap, 2, 2, 2, 8, rp);
  assert(
    eqI64(readI64s(unsafe { rp as Ptr<u8> }), [300, 1]),
    "equal-count splice removed [300, 1]",
  );
  const d2 = unsafe { arrayReadData(ap as Ptr<u8>) as MutPtr<i64> };
  unsafe {
    d2.offset(2).write(77);
    d2.offset(3).write(88);
  }
  assert(
    eqI64(readI64s(unsafe { ap as Ptr<u8> }), [100, 200, 77, 88, 4, 5]),
    "equal-count splice replaced in place",
  );
  arrayFree(rp);

  // Splice at end (append 2 via splice)
  const endLen = arrayReadLength(unsafe { ap as Ptr<u8> });
  fsh_rt_array_splice(ap, endLen, 0, 2, 8, rp);
  const d3 = unsafe { arrayReadData(ap as Ptr<u8>) as MutPtr<i64> };
  unsafe {
    d3.offset(6).write(9);
    d3.offset(7).write(10);
  }
  assert(
    eqI64(readI64s(unsafe { ap as Ptr<u8> }), [100, 200, 77, 88, 4, 5, 9, 10]),
    "splice at end appended",
  );
  arrayFree(rp);
  destroyHeader(ap);

  // Splice on empty array (insert 2)
  const ep = allocHeader();
  fsh_rt_array_splice(ep, 0, 0, 2, 8, rp);
  const d4 = unsafe { arrayReadData(ep as Ptr<u8>) as MutPtr<i64> };
  unsafe {
    d4.offset(0).write(42);
    d4.offset(1).write(43);
  }
  assert(
    eqI64(readI64s(unsafe { ep as Ptr<u8> }), [42, 43]),
    "splice insert on empty array",
  );
  destroyHeader(rp);
  destroyHeader(ep);
});

test("C ABI extend, bytes_append, open, take, reverse, and arrayClone", () => {
  // extend: moves elements from heap and static sources
  const a = allocHeader();
  const b = allocHeader();
  pushI64(a, 1);
  pushI64(a, 2);
  pushI64(b, 3);
  pushI64(b, 4);
  fsh_rt_array_extend(a, b, 8);
  // extend already freed b's backing buffer; only free b's header struct
  unsafe {
    fsh_rt_free(b);
  }
  assert(
    eqI64(readI64s(unsafe { a as Ptr<u8> }), [1, 2, 3, 4]),
    "extend appended heap array",
  );

  // extend from static .rodata source (must not free staticSrc)
  let staticSrc: FixedArray<i64, 2> = [5, 6];
  const s = allocHeader();
  arrayWriteHeader(
    s,
    unsafe { mutPtrOf(staticSrc[0]) as MutPtr<u8> },
    2,
    FSH_ARRAY_STATIC_CAP,
  );
  fsh_rt_array_extend(a, s, 8);
  unsafe {
    fsh_rt_free(s);
  }
  assert(
    eqI64(readI64s(unsafe { a as Ptr<u8> }), [1, 2, 3, 4, 5, 6]),
    "extend appended static array",
  );

  // open: insert 2 slots at index 2
  fsh_rt_array_open(a, 2, 2, 8);
  const da = unsafe { arrayReadData(a as Ptr<u8>) as MutPtr<i64> };
  unsafe {
    da.offset(2).write(25);
    da.offset(3).write(26);
  }
  assert(
    eqI64(readI64s(unsafe { a as Ptr<u8> }), [1, 2, 25, 26, 3, 4, 5, 6]),
    "open shifted tail right",
  );

  // take: remove 2 elements at index 2
  const taken = allocHeader();
  fsh_rt_array_take(a, 2, 2, 8, taken);
  assert(
    eqI64(readI64s(unsafe { taken as Ptr<u8> }), [25, 26]),
    "take extracted [25, 26]",
  );
  assert(
    eqI64(readI64s(unsafe { a as Ptr<u8> }), [1, 2, 3, 4, 5, 6]),
    "take closed gap",
  );
  destroyHeader(taken);

  // clone and reverse
  const cloned = allocHeader();
  arrayClone(unsafe { a as Ptr<u8> }, 8, cloned);
  fsh_rt_array_reverse(cloned, 8);
  assert(
    eqI64(readI64s(unsafe { cloned as Ptr<u8> }), [6, 5, 4, 3, 2, 1]),
    "cloned array reversed",
  );
  assert(
    eqI64(readI64s(unsafe { a as Ptr<u8> }), [1, 2, 3, 4, 5, 6]),
    "original array unchanged after clone+reverse",
  );
  destroyHeader(cloned);
  destroyHeader(a);

  // bytes_append
  const buf = allocHeader();
  let chunk1: FixedArray<u8, 3> = [10, 20, 30];
  let chunk2: FixedArray<u8, 2> = [40, 50];
  fsh_rt_bytes_append(buf, unsafe { ptrOf(chunk1[0]) }, 3);
  fsh_rt_bytes_append(buf, unsafe { ptrOf(chunk2[0]) }, 2);
  assert(
    eqU8(readU8s(unsafe { buf as Ptr<u8> }), [10, 20, 30, 40, 50]),
    "bytes_append concatenated chunks",
  );
  destroyHeader(buf);
});

test("self-aliasing arrayExtend and bytesAppend survive spare capacity and growth reallocation", () => {
  // Self-extend with spare capacity (len 2, cap 4 -> len 4, cap 4)
  const a = allocHeader();
  pushI64(a, 10);
  pushI64(a, 20);
  assert(
    arrayReadCapacity(unsafe { a as Ptr<u8> }) === 4,
    "initial spare capacity is 4",
  );
  fsh_rt_array_extend(a, a, 8);
  assert(
    eqI64(readI64s(unsafe { a as Ptr<u8> }), [10, 20, 10, 20]),
    "self-extend within spare capacity",
  );

  // Self-extend triggering growth reallocation (len 4, cap 4 -> len 8, cap 8)
  fsh_rt_array_extend(a, a, 8);
  assert(
    arrayReadCapacity(unsafe { a as Ptr<u8> }) === 8,
    "self-extend grew capacity to 8",
  );
  assert(
    eqI64(readI64s(unsafe { a as Ptr<u8> }), [10, 20, 10, 20, 10, 20, 10, 20]),
    "self-extend across reallocation preserved all elements",
  );
  destroyHeader(a);

  // Self-extend on static .rodata array detaches cleanly without freeing static storage
  let staticArr: FixedArray<i64, 2> = [7, 8];
  const sa = allocHeader();
  arrayWriteHeader(
    sa,
    unsafe { mutPtrOf(staticArr[0]) as MutPtr<u8> },
    2,
    FSH_ARRAY_STATIC_CAP,
  );
  fsh_rt_array_extend(sa, sa, 8);
  assert(
    eqI64(readI64s(unsafe { sa as Ptr<u8> }), [7, 8, 7, 8]),
    "self-extend on static array doubled into heap",
  );
  assert(staticArr[0] === 7 && staticArr[1] === 8, "staticArr untouched");
  destroyHeader(sa);

  // bytesAppend whole-buffer self-append across growth reallocation
  const buf = allocHeader();
  let seed: FixedArray<u8, 4> = [1, 2, 3, 4];
  fsh_rt_bytes_append(buf, unsafe { ptrOf(seed[0]) }, 4);
  assert(
    arrayReadCapacity(unsafe { buf as Ptr<u8> }) === 4,
    "buf starts full at cap 4",
  );
  const fullPtr = unsafe { arrayReadData(buf as Ptr<u8>) as Ptr<u8> };
  const fullLen = arrayReadLength(unsafe { buf as Ptr<u8> });
  fsh_rt_bytes_append(buf, fullPtr, fullLen);
  assert(
    eqU8(readU8s(unsafe { buf as Ptr<u8> }), [1, 2, 3, 4, 1, 2, 3, 4]),
    "bytesAppend whole-buffer self-append across reallocation",
  );

  // bytesAppend subslice self-append across growth reallocation (buf is full at len 8, cap 8)
  const subPtr = unsafe { arrayReadData(buf as Ptr<u8>).offset(2) as Ptr<u8> };
  fsh_rt_bytes_append(buf, subPtr, 4);
  assert(
    eqU8(
      readU8s(unsafe { buf as Ptr<u8> }),
      [1, 2, 3, 4, 1, 2, 3, 4, 3, 4, 1, 2],
    ),
    "bytesAppend subslice self-append across reallocation",
  );
  destroyHeader(buf);
});
