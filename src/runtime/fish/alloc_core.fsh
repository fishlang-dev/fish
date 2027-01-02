// Pure-Fish segregated size-class allocator with per-thread slab caches, per-slab freelists,
// lock-free cross-thread remote free queues, bounded empty-slab reuse pools, and direct
// anonymous OS page mappings for large objects.
//
// Zero heap allocations occur inside the allocator itself: all global state lives in inline
// Atomics, per-thread state lives in @threadLocal statics, and backing pages come directly
// from OS anonymous mappings via fsh_rt_mmap_map(-1, len) / fsh_rt_mmap_unmap(addr, len).
import {
  fsh_rt_mmap_map,
  fsh_rt_mmap_unmap,
} from "../../std/modules/mmap.fsh";

// Maximum single allocation size (1 TiB), chosen so adding headers and alignment never overflows i64.
export const MAX_ALLOC_SIZE: i64 = 1099511627776;

// Minimum alignment guaranteed for every returned pointer.
export const MIN_ALIGN: usize = 16;

// Small/medium slab geometry: 16 KiB aligned slabs with a 256-byte (16-byte aligned) header
// containing slab metadata (bytes 0..80) and a 128-byte (1024-bit) atomic live-block bitmap
// (bytes 96..224). Maximum blocks per slab is (16384 - 256) / 16 = 1008 <= 1024.
export const SLAB_SIZE: i64 = 16384;
const SLAB_SIZE_U: usize = 16384;
const SLAB_ALIGN_MASK: usize = ~(SLAB_SIZE_U - 1);
const SLAB_HEADER_SIZE: i64 = 256;
export const MAX_SMALL_SIZE: i64 = 4096;

// Large-object header geometry: 64 bytes at a 16 KiB aligned base, giving 64-byte user alignment.
const LARGE_HEADER_SIZE: i64 = 64;

// Number of segregated size classes covering 16..4096 bytes.
export const NUM_SIZE_CLASSES: i64 = 14;

// Bounded empty-slab reuse pools: avoid syscall thrashing on wave churn while bounding RSS on
// phase shifts.
const MAX_TLS_SPARE_SLABS: i64 = 8;
const MAX_CENTRAL_SPARE_SLABS: i64 = 64;

// Magic tags for O(1) slab vs large-object dispatch and state validation.
const SLAB_MAGIC: u64 = 0x465348534c414231 as u64;
const SLAB_MAGIC_DEAD: u64 = 0x4653484445414431 as u64;
const LARGE_MAGIC: u64 = 0x4653484c41524731 as u64;
const LARGE_MAGIC_DEAD: u64 = 0x4653484445414432 as u64;

const LARGE_STATE_LIVE: i64 = 1;
const LARGE_STATE_FREED: i64 = 2;

// Slab header byte offsets (256 bytes total).
const SLAB_OFF_MAGIC: usize = 0;
const SLAB_OFF_CLASS: usize = 8;
const SLAB_OFF_OWNER: usize = 16;
const SLAB_OFF_LIVE: usize = 24;
const SLAB_OFF_LOCAL_FREE: usize = 32;
const SLAB_OFF_REMOTE_FREE: usize = 40;
const SLAB_OFF_BUMP: usize = 48;
const SLAB_OFF_PREV: usize = 56;
const SLAB_OFF_NEXT: usize = 64;
const SLAB_OFF_LIST_KIND: usize = 72;
const SLAB_OFF_INFLIGHT: usize = 80;
const SLAB_OFF_BITMAP: usize = 96;
const SLAB_BITMAP_WORDS: usize = 16;

// Slab list membership tags.
const LIST_NONE: i64 = 0;
const LIST_ACTIVE: i64 = 1;
const LIST_FULL: i64 = 2;
const LIST_ABANDONED: i64 = 3;

// Large-object header byte offsets (64 bytes total).
const LARGE_OFF_MAGIC: usize = 0;
const LARGE_OFF_MAPPED: usize = 8;
const LARGE_OFF_USABLE: usize = 16;
const LARGE_OFF_STATE: usize = 24;

// Global thread-ID counter (zero-initialized in .bss; currentTid adds 1 so every tid >= 1).
const gNextTid = new Atomic<i64>(0);

// Central spare-slab pool spinlock and state (zero heap allocation, lives in .bss).
const gCentralLock = new Atomic<i32>(0);
const gCentralSpareHead = new Atomic<usize>(0);
const gCentralSpareCount = new Atomic<i64>(0);

// Spinlock-protected per-class abandoned-slab lists (slabs left behind by exited threads).
const gAbandonedLock = new Atomic<i32>(0);
const gAbHead0 = new Atomic<usize>(0);
const gAbHead1 = new Atomic<usize>(0);
const gAbHead2 = new Atomic<usize>(0);
const gAbHead3 = new Atomic<usize>(0);
const gAbHead4 = new Atomic<usize>(0);
const gAbHead5 = new Atomic<usize>(0);
const gAbHead6 = new Atomic<usize>(0);
const gAbHead7 = new Atomic<usize>(0);
const gAbHead8 = new Atomic<usize>(0);
const gAbHead9 = new Atomic<usize>(0);
const gAbHead10 = new Atomic<usize>(0);
const gAbHead11 = new Atomic<usize>(0);
const gAbHead12 = new Atomic<usize>(0);
const gAbHead13 = new Atomic<usize>(0);

// Optional OS page-provider hooks (gUsePageHooks == 0 uses built-in fsh_rt_mmap_map / unmap).
export type FishPageHooks = {
  map: (len: i64) => i64;
  unmap: (at: i64, len: i64) => void;
};
const gUsePageHooks = new Atomic<i32>(0);
const gPageHooks = lazy(() => new Lock<FishPageHooks | undefined>(undefined));

// Global lock-free accounting counters.
const gStatAllocCalls = new Atomic<i64>(0);
const gStatFreeCalls = new Atomic<i64>(0);
const gStatLiveObjects = new Atomic<i64>(0);
const gStatLiveBytes = new Atomic<i64>(0);
const gStatPeakBytes = new Atomic<i64>(0);
const gStatMappedBytes = new Atomic<i64>(0);
const gStatSlabsAllocated = new Atomic<i64>(0);
const gStatSlabsUnmapped = new Atomic<i64>(0);
const gStatLargeAllocs = new Atomic<i64>(0);
const gStatLargeFrees = new Atomic<i64>(0);

// Per-thread cache page offsets (a 16 KiB page acquired from acquireEmptySlab and returned to
// releaseEmptySlabToCentral on thread exit, so POSIX pthread_key_create / Windows FlsAlloc
// destructors receive the cache pointer directly even after platform TLS teardown on macOS).
const TC_OFF_TID: usize = 0;
const TC_OFF_SPARE_HEAD: usize = 8;
const TC_OFF_SPARE_COUNT: usize = 16;
const TC_OFF_ACTIVE_BASE: usize = 24;
const TC_OFF_FULL_BASE: usize = 136;
const TC_OFF_MANAGED: usize = 248;

// Per-thread pointer to this thread's ThreadCache page (0 until first allocation).
@threadLocal
let tlsCache: usize = 0;

export type FishAllocStats = {
  allocCalls: i64;
  freeCalls: i64;
  liveObjects: i64;
  liveBytes: i64;
  peakBytes: i64;
  mappedBytes: i64;
  slabsAllocated: i64;
  slabsUnmapped: i64;
  largeAllocs: i64;
  largeFrees: i64;
  centralSpareSlabs: i64;
};

// Maps a byte size in [0, MAX_SMALL_SIZE] to its segregated size-class index in [0, 13].
export function sizeToClass(size: i64): i64 {
  if (size <= 16) return 0;
  if (size <= 32) return 1;
  if (size <= 48) return 2;
  if (size <= 64) return 3;
  if (size <= 80) return 4;
  if (size <= 96) return 5;
  if (size <= 128) return 6;
  if (size <= 192) return 7;
  if (size <= 256) return 8;
  if (size <= 384) return 9;
  if (size <= 512) return 10;
  if (size <= 1024) return 11;
  if (size <= 2048) return 12;
  return 13;
}

// Returns the block byte size for class index `cls` in [0, 13]. All sizes are multiples of 16.
export function classToSize(cls: i64): i64 {
  if (cls === 0) return 16;
  if (cls === 1) return 32;
  if (cls === 2) return 48;
  if (cls === 3) return 64;
  if (cls === 4) return 80;
  if (cls === 5) return 96;
  if (cls === 6) return 128;
  if (cls === 7) return 192;
  if (cls === 8) return 256;
  if (cls === 9) return 384;
  if (cls === 10) return 512;
  if (cls === 11) return 1024;
  if (cls === 12) return 2048;
  if (cls === 13) return 4096;
  return 0;
}

// Raw memory field accessors.
function readU64(base: usize, off: usize): u64 {
  unsafe {
    return ((base + off) as Ptr<u64>).read();
  }
}

function writeU64(base: usize, off: usize, v: u64): void {
  unsafe {
    ((base + off) as MutPtr<u64>).write(v);
  }
}

function readI64(base: usize, off: usize): i64 {
  unsafe {
    return ((base + off) as Ptr<i64>).read();
  }
}

function writeI64(base: usize, off: usize, v: i64): void {
  unsafe {
    ((base + off) as MutPtr<i64>).write(v);
  }
}

function readUsize(base: usize, off: usize): usize {
  unsafe {
    return ((base + off) as Ptr<usize>).read();
  }
}

function writeUsize(base: usize, off: usize, v: usize): void {
  unsafe {
    ((base + off) as MutPtr<usize>).write(v);
  }
}

function atomicLoadUsizeAt(addr: usize): usize {
  unsafe {
    return atomicLoad(addr as Ptr<usize>, "acquire");
  }
}

function atomicStoreUsizeAt(addr: usize, v: usize): void {
  unsafe {
    atomicStore(addr as MutPtr<usize>, v, "release");
  }
}

function atomicCasUsizeAt(
  addr: usize,
  expected: usize,
  desired: usize,
): usize {
  unsafe {
    return atomicCompareExchange(
      addr as MutPtr<usize>,
      expected,
      desired,
      "acq_rel",
      "acquire",
    );
  }
}

function atomicSwapUsizeAt(addr: usize, desired: usize): usize {
  unsafe {
    return atomicSwap(addr as MutPtr<usize>, desired, "acq_rel");
  }
}

function atomicAddUsizeAt(addr: usize, delta: usize): usize {
  unsafe {
    return atomicFetchAdd(addr as MutPtr<usize>, delta, "acq_rel");
  }
}

function atomicSubUsizeAt(addr: usize, delta: usize): usize {
  unsafe {
    return atomicFetchSub(addr as MutPtr<usize>, delta, "acq_rel");
  }
}

function waitSlabInflightZero(slab: usize): void {
  while (atomicLoadUsizeAt(slab + SLAB_OFF_INFLIGHT) !== 0) {}
}

function atomicCasI64At(addr: usize, expected: i64, desired: i64): i64 {
  unsafe {
    return atomicCompareExchange(
      addr as MutPtr<i64>,
      expected,
      desired,
      "acq_rel",
      "acquire",
    );
  }
}

// Fast 8-byte word zeroing without calling libc memset.
function zeroBytes(dst: MutPtr<u8>, len: i64): void {
  if (len <= 0) return;
  const base = unsafe { dst as usize };
  let off: i64 = 0;
  const wordEnd = len & ~7;
  unsafe {
    while (off < wordEnd) {
      ((base + (off as usize)) as MutPtr<u64>).write(0 as u64);
      off += 8;
    }
    while (off < len) {
      ((base + (off as usize)) as MutPtr<u8>).write(0 as u8);
      off += 1;
    }
  }
}

// Fast 8-byte word copy for non-overlapping buffers without calling libc memcpy.
function copyBytes(dst: MutPtr<u8>, src: MutPtr<u8>, len: i64): void {
  if (len <= 0) return;
  const dstBase = unsafe { dst as usize };
  const srcBase = unsafe { src as usize };
  let off: i64 = 0;
  const wordEnd = len & ~7;
  unsafe {
    while (off < wordEnd) {
      const w = ((srcBase + (off as usize)) as Ptr<u64>).read();
      ((dstBase + (off as usize)) as MutPtr<u64>).write(w);
      off += 8;
    }
    while (off < len) {
      const b = ((srcBase + (off as usize)) as Ptr<u8>).read();
      ((dstBase + (off as usize)) as MutPtr<u8>).write(b);
      off += 1;
    }
  }
}

// Spinlock protecting the central spare-slab pool.
function centralLock(): void {
  while (gCentralLock.compareExchange(0, 1) !== 0) {
    while (gCentralLock.load() !== 0) {}
  }
}

function centralUnlock(): void {
  gCentralLock.store(0);
}

// Updates global peak live-byte watermark lock-free.
function recordAllocStats(usableBytes: i64): void {
  gStatAllocCalls.add(1);
  gStatLiveObjects.add(1);
  const live = gStatLiveBytes.add(usableBytes) + usableBytes;
  let peak = gStatPeakBytes.load();
  while (live > peak) {
    const prev = gStatPeakBytes.compareExchange(peak, live);
    if (prev === peak) break;
    peak = prev;
  }
}

function recordFreeStats(usableBytes: i64): void {
  gStatFreeCalls.add(1);
  gStatLiveObjects.sub(1);
  gStatLiveBytes.sub(usableBytes);
}

// Returns this thread's ThreadCache address if already initialized, or 0 without allocating.
function getThreadCacheIfAny(): usize {
  return unsafe { tlsCache };
}

// Ensures this thread has a ThreadCache page and returns its address (0 on OS OOM).
function ensureThreadCache(): usize {
  const existing = unsafe { tlsCache };
  if (existing !== 0) return existing;
  const page = acquireEmptySlab();
  if (page === 0) return 0;
  const id = (gNextTid.add(1) + 1) as usize;
  writeUsize(page, TC_OFF_TID, id);
  writeUsize(page, TC_OFF_SPARE_HEAD, 0);
  writeI64(page, TC_OFF_SPARE_COUNT, 0);
  writeI64(page, TC_OFF_MANAGED, 0);
  for (let cls: usize = 0; cls < (NUM_SIZE_CLASSES as usize); cls += 1) {
    writeUsize(page, TC_OFF_ACTIVE_BASE + cls * 8, 0);
    writeUsize(page, TC_OFF_FULL_BASE + cls * 8, 0);
  }
  unsafe {
    tlsCache = page;
  }
  return page;
}

// Returns the calling thread's opaque ThreadCache pointer for runtime thread-exit registration.
// Marks the ThreadCache as OS-destructor managed so scavenge/purge never unmaps it prematurely.
export function fishAllocThreadState(): MutPtr<u8> {
  const tc = ensureThreadCache();
  if (tc !== 0) writeI64(tc, TC_OFF_MANAGED, 1);
  return unsafe { tc as MutPtr<u8> };
}

function currentTidIfAny(): usize {
  const tc = getThreadCacheIfAny();
  return tc === 0 ? 0 : readUsize(tc, TC_OFF_TID);
}

// Optional override for OS page mapping (undefined restores default fsh_rt_mmap_map / unmap).
export function fishAllocSetPageHooks(hooks: FishPageHooks | undefined): void {
  if (hooks === undefined) {
    gUsePageHooks.store(0);
    gPageHooks.update((slot) => {
      slot = undefined;
    });
    return;
  }
  const h = hooks!;
  gPageHooks.update((slot) => {
    slot = h;
  });
  gUsePageHooks.store(1);
}

function rawOsMap(bytes: i64): usize {
  if (gUsePageHooks.load() !== 0) {
    const addr = gPageHooks.update((slot) =>
      slot === undefined ? -1 : slot!.map(bytes),
    );
    return addr <= 0 ? 0 : (addr as usize);
  }
  const addr = unsafe { fsh_rt_mmap_map(-1, bytes) };
  return addr <= 0 ? 0 : (addr as usize);
}

function rawOsUnmap(addr: usize, bytes: i64): void {
  if (addr === 0 || bytes <= 0) return;
  if (gUsePageHooks.load() !== 0) {
    gPageHooks.update((slot) => {
      if (slot !== undefined) slot!.unmap(addr as i64, bytes);
    });
    return;
  }
  unsafe {
    fsh_rt_mmap_unmap(addr as i64, bytes);
  }
}

// Rounds `n` up to a multiple of SLAB_SIZE (16 KiB).
function roundUpSlab(n: i64): i64 {
  const mask = SLAB_SIZE - 1;
  return (n + mask) & ~mask;
}

// Allocates `size` bytes (a multiple of SLAB_SIZE) aligned to SLAB_SIZE (16 KiB).
// On 16 KiB-page hosts (macOS arm64) the first mapping is already aligned; on 4 KiB-page hosts
// an unaligned mapping is replaced by an over-mapped region whose prefix and suffix are unmapped.
function osMapAligned(size: i64): usize {
  const first = rawOsMap(size);
  if (first === 0) return 0;
  if ((first & (SLAB_SIZE_U - 1)) === 0) {
    gStatMappedBytes.add(size);
    return first;
  }
  rawOsUnmap(first, size);
  const overSize = size + SLAB_SIZE;
  const raw = rawOsMap(overSize);
  if (raw === 0) return 0;
  const aligned = (raw + (SLAB_SIZE_U - 1)) & SLAB_ALIGN_MASK;
  const prefix = (aligned - raw) as i64;
  const suffix = overSize - prefix - size;
  if (prefix > 0) rawOsUnmap(raw, prefix);
  if (suffix > 0) rawOsUnmap(aligned + (size as usize), suffix);
  gStatMappedBytes.add(size);
  return aligned;
}

function osUnmapAligned(addr: usize, size: i64): void {
  if (addr === 0 || size <= 0) return;
  gStatMappedBytes.sub(size);
  rawOsUnmap(addr, size);
}

// Doubly-linked slab list helpers for a ThreadCache's active and full lists.
function listHeadGet(tc: usize, cls: i64, kind: i64): usize {
  const base = kind === LIST_ACTIVE ? TC_OFF_ACTIVE_BASE : TC_OFF_FULL_BASE;
  return readUsize(tc, base + (cls as usize) * 8);
}

function listHeadSet(tc: usize, cls: i64, kind: i64, head: usize): void {
  const base = kind === LIST_ACTIVE ? TC_OFF_ACTIVE_BASE : TC_OFF_FULL_BASE;
  writeUsize(tc, base + (cls as usize) * 8, head);
}

function slabListPush(tc: usize, cls: i64, kind: i64, slab: usize): void {
  const head = listHeadGet(tc, cls, kind);
  writeUsize(slab, SLAB_OFF_PREV, 0);
  writeUsize(slab, SLAB_OFF_NEXT, head);
  writeI64(slab, SLAB_OFF_LIST_KIND, kind);
  if (head !== 0) writeUsize(head, SLAB_OFF_PREV, slab);
  listHeadSet(tc, cls, kind, slab);
}

function slabListRemove(tc: usize, cls: i64, slab: usize): void {
  const kind = readI64(slab, SLAB_OFF_LIST_KIND);
  if (kind === LIST_NONE) return;
  const prev = readUsize(slab, SLAB_OFF_PREV);
  const next = readUsize(slab, SLAB_OFF_NEXT);
  if (prev !== 0) {
    writeUsize(prev, SLAB_OFF_NEXT, next);
  } else {
    listHeadSet(tc, cls, kind, next);
  }
  if (next !== 0) writeUsize(next, SLAB_OFF_PREV, prev);
  writeUsize(slab, SLAB_OFF_PREV, 0);
  writeUsize(slab, SLAB_OFF_NEXT, 0);
  writeI64(slab, SLAB_OFF_LIST_KIND, LIST_NONE);
}

// Spinlock protecting the per-class abandoned-slab lists.
function abandonedLock(): void {
  while (gAbandonedLock.compareExchange(0, 1) !== 0) {
    while (gAbandonedLock.load() !== 0) {}
  }
}

function abandonedUnlock(): void {
  gAbandonedLock.store(0);
}

function abandonedHeadGet(cls: i64): usize {
  if (cls === 0) return gAbHead0.load();
  if (cls === 1) return gAbHead1.load();
  if (cls === 2) return gAbHead2.load();
  if (cls === 3) return gAbHead3.load();
  if (cls === 4) return gAbHead4.load();
  if (cls === 5) return gAbHead5.load();
  if (cls === 6) return gAbHead6.load();
  if (cls === 7) return gAbHead7.load();
  if (cls === 8) return gAbHead8.load();
  if (cls === 9) return gAbHead9.load();
  if (cls === 10) return gAbHead10.load();
  if (cls === 11) return gAbHead11.load();
  if (cls === 12) return gAbHead12.load();
  if (cls === 13) return gAbHead13.load();
  return 0;
}

function abandonedHeadSet(cls: i64, head: usize): void {
  if (cls === 0) { gAbHead0.store(head); return; }
  if (cls === 1) { gAbHead1.store(head); return; }
  if (cls === 2) { gAbHead2.store(head); return; }
  if (cls === 3) { gAbHead3.store(head); return; }
  if (cls === 4) { gAbHead4.store(head); return; }
  if (cls === 5) { gAbHead5.store(head); return; }
  if (cls === 6) { gAbHead6.store(head); return; }
  if (cls === 7) { gAbHead7.store(head); return; }
  if (cls === 8) { gAbHead8.store(head); return; }
  if (cls === 9) { gAbHead9.store(head); return; }
  if (cls === 10) { gAbHead10.store(head); return; }
  if (cls === 11) { gAbHead11.store(head); return; }
  if (cls === 12) { gAbHead12.store(head); return; }
  if (cls === 13) { gAbHead13.store(head); return; }
}

// Per-slab atomic allocated-block bitmap helpers (O(1) race-free double-free protection).
function slabBlockIndex(slab: usize, addr: usize, blockSize: i64): i64 {
  return ((addr - slab) as i64 - SLAB_HEADER_SIZE) / blockSize;
}

function bitmapSetLive(slab: usize, blockIdx: i64): void {
  const wordIdx = (blockIdx >> 6) as usize;
  const bit = (1 as u64) << ((blockIdx & 63) as u64);
  const wordAddr = slab + SLAB_OFF_BITMAP + wordIdx * 8;
  unsafe {
    atomicFetchOr(wordAddr as MutPtr<u64>, bit, "acq_rel");
  }
}

function bitmapTryClearLive(slab: usize, blockIdx: i64): boolean {
  const wordIdx = (blockIdx >> 6) as usize;
  const bit = (1 as u64) << ((blockIdx & 63) as u64);
  const wordAddr = slab + SLAB_OFF_BITMAP + wordIdx * 8;
  const prev = unsafe {
    atomicFetchAnd(wordAddr as MutPtr<u64>, ~bit, "acq_rel")
  };
  return (prev & bit) !== (0 as u64);
}

// Doubly-linked abandoned-slab list helpers (caller must hold gAbandonedLock).
function abandonedListPushLocked(cls: i64, slab: usize): void {
  const head = abandonedHeadGet(cls);
  writeUsize(slab, SLAB_OFF_PREV, 0);
  writeUsize(slab, SLAB_OFF_NEXT, head);
  writeI64(slab, SLAB_OFF_LIST_KIND, LIST_ABANDONED);
  if (head !== 0) writeUsize(head, SLAB_OFF_PREV, slab);
  abandonedHeadSet(cls, slab);
}

function abandonedListRemoveLocked(cls: i64, slab: usize): void {
  if (readI64(slab, SLAB_OFF_LIST_KIND) !== LIST_ABANDONED) return;
  const prev = readUsize(slab, SLAB_OFF_PREV);
  const next = readUsize(slab, SLAB_OFF_NEXT);
  if (prev !== 0) {
    writeUsize(prev, SLAB_OFF_NEXT, next);
  } else {
    abandonedHeadSet(cls, next);
  }
  if (next !== 0) writeUsize(next, SLAB_OFF_PREV, prev);
  writeUsize(slab, SLAB_OFF_PREV, 0);
  writeUsize(slab, SLAB_OFF_NEXT, 0);
  writeI64(slab, SLAB_OFF_LIST_KIND, LIST_NONE);
}

// Drains any blocks freed by other threads onto `slab`'s local freelist.
// Must only be called by the owning thread or while holding `gAbandonedLock` with ownerTid == 0.
function drainRemoteFree(slab: usize): i64 {
  const remote = atomicSwapUsizeAt(slab + SLAB_OFF_REMOTE_FREE, 0);
  if (remote === 0) return 0;
  let cur = remote;
  let count: i64 = 0;
  let localHead = readUsize(slab, SLAB_OFF_LOCAL_FREE);
  while (cur !== 0) {
    const next = readUsize(cur, 0);
    writeUsize(cur, 0, localHead);
    localHead = cur;
    count += 1;
    cur = next;
  }
  writeUsize(slab, SLAB_OFF_LOCAL_FREE, localHead);
  const live = readI64(slab, SLAB_OFF_LIVE) - count;
  writeI64(slab, SLAB_OFF_LIVE, live);
  return count;
}

// Obtains an empty 16 KiB slab from TLS spare pool (if `tc` is non-zero), central spare pool,
// or the OS.
function acquireEmptySlab(tc: usize = 0): usize {
  if (tc !== 0) {
    const spare = readUsize(tc, TC_OFF_SPARE_HEAD);
    if (spare !== 0) {
      writeUsize(tc, TC_OFF_SPARE_HEAD, readUsize(spare, SLAB_OFF_NEXT));
      writeI64(tc, TC_OFF_SPARE_COUNT, readI64(tc, TC_OFF_SPARE_COUNT) - 1);
      return spare;
    }
  }
  centralLock();
  const centralHead = gCentralSpareHead.load();
  if (centralHead !== 0) {
    const next = readUsize(centralHead, SLAB_OFF_NEXT);
    gCentralSpareHead.store(next);
    gCentralSpareCount.sub(1);
    centralUnlock();
    return centralHead;
  }
  centralUnlock();
  const fresh = osMapAligned(SLAB_SIZE);
  if (fresh !== 0) gStatSlabsAllocated.add(1);
  return fresh;
}

// Returns an empty slab directly to the central spare pool, or unmaps it back to the OS if full.
function releaseEmptySlabToCentral(slab: usize): void {
  waitSlabInflightZero(slab);
  writeI64(slab, SLAB_OFF_CLASS, -1);
  atomicStoreUsizeAt(slab + SLAB_OFF_OWNER, 0);
  writeI64(slab, SLAB_OFF_LIVE, 0);
  writeUsize(slab, SLAB_OFF_LOCAL_FREE, 0);
  atomicStoreUsizeAt(slab + SLAB_OFF_REMOTE_FREE, 0);
  writeI64(slab, SLAB_OFF_BUMP, SLAB_HEADER_SIZE);
  writeUsize(slab, SLAB_OFF_PREV, 0);
  writeUsize(slab, SLAB_OFF_NEXT, 0);
  writeI64(slab, SLAB_OFF_LIST_KIND, LIST_NONE);

  centralLock();
  if (gCentralSpareCount.load() < MAX_CENTRAL_SPARE_SLABS) {
    const head = gCentralSpareHead.load();
    writeUsize(slab, SLAB_OFF_NEXT, head);
    gCentralSpareHead.store(slab);
    gCentralSpareCount.add(1);
    centralUnlock();
    return;
  }
  centralUnlock();

  writeU64(slab, SLAB_OFF_MAGIC, SLAB_MAGIC_DEAD);
  gStatSlabsUnmapped.add(1);
  osUnmapAligned(slab, SLAB_SIZE);
}

// Returns a completely empty slab (liveCount == 0, remoteFreeHead == 0) to TLS spare pool,
// central spare pool, or unmaps it back to the OS.
function releaseEmptySlab(tc: usize, slab: usize): void {
  waitSlabInflightZero(slab);
  writeI64(slab, SLAB_OFF_CLASS, -1);
  atomicStoreUsizeAt(slab + SLAB_OFF_OWNER, 0);
  writeI64(slab, SLAB_OFF_LIVE, 0);
  writeUsize(slab, SLAB_OFF_LOCAL_FREE, 0);
  atomicStoreUsizeAt(slab + SLAB_OFF_REMOTE_FREE, 0);
  writeI64(slab, SLAB_OFF_BUMP, SLAB_HEADER_SIZE);
  writeUsize(slab, SLAB_OFF_PREV, 0);
  writeI64(slab, SLAB_OFF_LIST_KIND, LIST_NONE);

  if (tc !== 0) {
    const count = readI64(tc, TC_OFF_SPARE_COUNT);
    if (count < MAX_TLS_SPARE_SLABS) {
      writeUsize(slab, SLAB_OFF_NEXT, readUsize(tc, TC_OFF_SPARE_HEAD));
      writeUsize(tc, TC_OFF_SPARE_HEAD, slab);
      writeI64(tc, TC_OFF_SPARE_COUNT, count + 1);
      return;
    }
  }

  releaseEmptySlabToCentral(slab);
}

// Initializes a freshly acquired slab for size class `cls` owned by `tid`.
function initSlab(slab: usize, cls: i64, tid: usize): void {
  writeU64(slab, SLAB_OFF_MAGIC, SLAB_MAGIC);
  writeI64(slab, SLAB_OFF_CLASS, cls);
  atomicStoreUsizeAt(slab + SLAB_OFF_OWNER, tid);
  writeI64(slab, SLAB_OFF_LIVE, 0);
  writeUsize(slab, SLAB_OFF_LOCAL_FREE, 0);
  atomicStoreUsizeAt(slab + SLAB_OFF_REMOTE_FREE, 0);
  writeI64(slab, SLAB_OFF_BUMP, SLAB_HEADER_SIZE);
  writeUsize(slab, SLAB_OFF_PREV, 0);
  writeUsize(slab, SLAB_OFF_NEXT, 0);
  writeI64(slab, SLAB_OFF_LIST_KIND, LIST_NONE);
  atomicStoreUsizeAt(slab + SLAB_OFF_INFLIGHT, 0);
  for (let w: usize = 0; w < SLAB_BITMAP_WORDS; w += 1) {
    writeU64(slab, SLAB_OFF_BITMAP + w * 8, 0 as u64);
  }
}

// Attempts to adopt an abandoned slab for `cls` into the calling thread's cache.
// Returns true if at least one slab with available capacity was moved onto `tc`'s active list.
function adoptAbandonedSlab(
  tc: usize,
  cls: i64,
  blockSize: i64,
  tid: usize,
): boolean {
  while (true) {
    abandonedLock();
    const slab = abandonedHeadGet(cls);
    if (slab === 0) {
      abandonedUnlock();
      return false;
    }
    abandonedListRemoveLocked(cls, slab);
    atomicStoreUsizeAt(slab + SLAB_OFF_OWNER, tid);
    abandonedUnlock();

    drainRemoteFree(slab);
    if (readI64(slab, SLAB_OFF_LIVE) === 0) {
      waitSlabInflightZero(slab);
      initSlab(slab, cls, tid);
      slabListPush(tc, cls, LIST_ACTIVE, slab);
      return true;
    }
    if (
      readUsize(slab, SLAB_OFF_LOCAL_FREE) !== 0 ||
      readI64(slab, SLAB_OFF_BUMP) + blockSize <= SLAB_SIZE
    ) {
      slabListPush(tc, cls, LIST_ACTIVE, slab);
      return true;
    }
    slabListPush(tc, cls, LIST_FULL, slab);
  }
}

// Reclaims any remote frees sitting on this thread's full slabs for `cls`, moving slabs with
// available slots back to active or releasing completely empty slabs.
function scavengeFullSlabs(tc: usize, cls: i64): boolean {
  let cur = listHeadGet(tc, cls, LIST_FULL);
  let recovered = false;
  while (cur !== 0) {
    const next = readUsize(cur, SLAB_OFF_NEXT);
    if (atomicLoadUsizeAt(cur + SLAB_OFF_REMOTE_FREE) !== 0) {
      drainRemoteFree(cur);
      const live = readI64(cur, SLAB_OFF_LIVE);
      if (live === 0) {
        slabListRemove(tc, cls, cur);
        releaseEmptySlab(tc, cur);
      } else if (readUsize(cur, SLAB_OFF_LOCAL_FREE) !== 0) {
        slabListRemove(tc, cls, cur);
        slabListPush(tc, cls, LIST_ACTIVE, cur);
        recovered = true;
      }
    }
    cur = next;
  }
  return recovered;
}

// Allocates a single block from `slab` (known to belong to `cls`), or returns 0 if full.
function allocFromSlab(
  tc: usize,
  slab: usize,
  cls: i64,
  blockSize: i64,
): usize {
  let head = readUsize(slab, SLAB_OFF_LOCAL_FREE);
  if (head !== 0) {
    const next = readUsize(head, 0);
    writeUsize(slab, SLAB_OFF_LOCAL_FREE, next);
    writeI64(slab, SLAB_OFF_LIVE, readI64(slab, SLAB_OFF_LIVE) + 1);
    bitmapSetLive(slab, slabBlockIndex(slab, head, blockSize));
    return head;
  }
  const bump = readI64(slab, SLAB_OFF_BUMP);
  if (bump + blockSize <= SLAB_SIZE) {
    writeI64(slab, SLAB_OFF_BUMP, bump + blockSize);
    writeI64(slab, SLAB_OFF_LIVE, readI64(slab, SLAB_OFF_LIVE) + 1);
    const ptr = slab + (bump as usize);
    bitmapSetLive(slab, slabBlockIndex(slab, ptr, blockSize));
    return ptr;
  }
  if (drainRemoteFree(slab) > 0) {
    head = readUsize(slab, SLAB_OFF_LOCAL_FREE);
    if (head !== 0) {
      const next = readUsize(head, 0);
      writeUsize(slab, SLAB_OFF_LOCAL_FREE, next);
      writeI64(slab, SLAB_OFF_LIVE, readI64(slab, SLAB_OFF_LIVE) + 1);
      bitmapSetLive(slab, slabBlockIndex(slab, head, blockSize));
      return head;
    }
  }
  // Slab is now completely full; move it out of the active list so future allocations skip it.
  slabListRemove(tc, cls, slab);
  slabListPush(tc, cls, LIST_FULL, slab);
  return 0;
}

function allocSmall(size: i64): MutPtr<u8> {
  const tc = ensureThreadCache();
  if (tc === 0) return unsafe { nullPtr<u8>() };
  const cls = sizeToClass(size);
  const blockSize = classToSize(cls);
  const tid = readUsize(tc, TC_OFF_TID);

  // Fast path: try active slabs in this thread's cache.
  let slab = listHeadGet(tc, cls, LIST_ACTIVE);
  while (slab !== 0) {
    const next = readUsize(slab, SLAB_OFF_NEXT);
    const ptr = allocFromSlab(tc, slab, cls, blockSize);
    if (ptr !== 0) {
      recordAllocStats(blockSize);
      return unsafe { ptr as MutPtr<u8> };
    }
    slab = next;
  }

  // Slow path 1: check whether remote frees made any of our full slabs available again.
  if (scavengeFullSlabs(tc, cls)) {
    slab = listHeadGet(tc, cls, LIST_ACTIVE);
    while (slab !== 0) {
      const next = readUsize(slab, SLAB_OFF_NEXT);
      const ptr = allocFromSlab(tc, slab, cls, blockSize);
      if (ptr !== 0) {
        recordAllocStats(blockSize);
        return unsafe { ptr as MutPtr<u8> };
      }
      slab = next;
    }
  }

  // Slow path 2: adopt an abandoned slab left behind by an exited thread.
  if (adoptAbandonedSlab(tc, cls, blockSize, tid)) {
    slab = listHeadGet(tc, cls, LIST_ACTIVE);
    while (slab !== 0) {
      const next = readUsize(slab, SLAB_OFF_NEXT);
      const ptr = allocFromSlab(tc, slab, cls, blockSize);
      if (ptr !== 0) {
        recordAllocStats(blockSize);
        return unsafe { ptr as MutPtr<u8> };
      }
      slab = next;
    }
  }

  // Slow path 3: acquire a fresh slab from TLS spare, central spare, or OS mmap.
  const fresh = acquireEmptySlab(tc);
  if (fresh === 0) return unsafe { nullPtr<u8>() };
  initSlab(fresh, cls, tid);
  slabListPush(tc, cls, LIST_ACTIVE, fresh);
  const ptr = allocFromSlab(tc, fresh, cls, blockSize);
  if (ptr === 0) return unsafe { nullPtr<u8>() };
  recordAllocStats(blockSize);
  return unsafe { ptr as MutPtr<u8> };
}

function allocLarge(size: i64): MutPtr<u8> {
  const mappedBytes = roundUpSlab(size + LARGE_HEADER_SIZE);
  const base = osMapAligned(mappedBytes);
  if (base === 0) return unsafe { nullPtr<u8>() };
  const usableBytes = mappedBytes - LARGE_HEADER_SIZE;
  writeU64(base, LARGE_OFF_MAGIC, LARGE_MAGIC);
  writeI64(base, LARGE_OFF_MAPPED, mappedBytes);
  writeI64(base, LARGE_OFF_USABLE, usableBytes);
  writeI64(base, LARGE_OFF_STATE, LARGE_STATE_LIVE);
  gStatLargeAllocs.add(1);
  recordAllocStats(usableBytes);
  return unsafe { (base + (LARGE_HEADER_SIZE as usize)) as MutPtr<u8> };
}

// Allocates `size` bytes with at least 16-byte alignment. Returns null on invalid/overflowing size
// or OS out-of-memory.
export function fishAlloc(size: i64): MutPtr<u8> {
  if (size < 0 || size > MAX_ALLOC_SIZE) return unsafe { nullPtr<u8>() };
  if (size <= MAX_SMALL_SIZE) return allocSmall(size);
  return allocLarge(size);
}

// Allocates zero-initialized memory for `count * size` bytes with overflow protection.
export function fishCalloc(count: i64, size: i64): MutPtr<u8> {
  if (count < 0 || size < 0) return unsafe { nullPtr<u8>() };
  if (count > 0 && size > MAX_ALLOC_SIZE / count)
    return unsafe { nullPtr<u8>() };
  const total = count * size;
  const ptr = fishAlloc(total);
  if (unsafe { ptr.isNull() }) return ptr;
  if (total <= MAX_SMALL_SIZE) {
    zeroBytes(ptr, classToSize(sizeToClass(total)));
  } else if (gUsePageHooks.load() !== 0) {
    zeroBytes(ptr, total);
  }
  return ptr;
}

// Returns the usable capacity in bytes of a live allocation, or 0 for null/invalid pointers.
export function fishUsableSize(ptr: MutPtr<u8>): i64 {
  if (unsafe { ptr.isNull() }) return 0;
  const addr = unsafe { ptr as usize };
  if ((addr & (MIN_ALIGN - 1)) !== 0) return 0;
  const base = addr & SLAB_ALIGN_MASK;
  const magic = readU64(base, SLAB_OFF_MAGIC);
  if (magic === SLAB_MAGIC) {
    const cls = readI64(base, SLAB_OFF_CLASS);
    if (cls < 0 || cls >= NUM_SIZE_CLASSES) return 0;
    const blockSize = classToSize(cls);
    const rel = (addr - base) as i64;
    if (rel < SLAB_HEADER_SIZE || rel + blockSize > SLAB_SIZE) return 0;
    if ((rel - SLAB_HEADER_SIZE) % blockSize !== 0) return 0;
    return blockSize;
  }
  if (magic === LARGE_MAGIC) {
    if (addr !== base + (LARGE_HEADER_SIZE as usize)) return 0;
    if (readI64(base, LARGE_OFF_STATE) !== LARGE_STATE_LIVE) return 0;
    return readI64(base, LARGE_OFF_USABLE);
  }
  return 0;
}

// Frees a previously allocated pointer. Safe on null, unaligned pointers, and double-free of
// managed slab or large blocks (arbitrary unmapped addresses cannot be probed without OS support).
export function fishFree(ptr: MutPtr<u8>): void {
  if (unsafe { ptr.isNull() }) return;
  const addr = unsafe { ptr as usize };
  if ((addr & (MIN_ALIGN - 1)) !== 0) return;
  const base = addr & SLAB_ALIGN_MASK;
  const magic = readU64(base, SLAB_OFF_MAGIC);

  if (magic === SLAB_MAGIC) {
    const cls = readI64(base, SLAB_OFF_CLASS);
    if (cls < 0 || cls >= NUM_SIZE_CLASSES) return;
    const blockSize = classToSize(cls);
    const rel = (addr - base) as i64;
    if (rel < SLAB_HEADER_SIZE || rel + blockSize > SLAB_SIZE) return;
    if ((rel - SLAB_HEADER_SIZE) % blockSize !== 0) return;

    // Atomically test-and-clear the block's live bit before mutating any freelist or counter.
    // Prevents same-thread and concurrent cross-thread double-frees in O(1).
    const blockIdx = (rel - SLAB_HEADER_SIZE) / blockSize;
    if (!bitmapTryClearLive(base, blockIdx)) return;

    const owner = atomicLoadUsizeAt(base + SLAB_OFF_OWNER);
    const tid = currentTidIfAny();

    if (tid !== 0 && owner === tid) {
      // Same-thread fast path.
      const tc = getThreadCacheIfAny();
      const localHead = readUsize(base, SLAB_OFF_LOCAL_FREE);
      writeUsize(addr, 0, localHead);
      writeUsize(base, SLAB_OFF_LOCAL_FREE, addr);
      let nextLive = readI64(base, SLAB_OFF_LIVE) - 1;
      writeI64(base, SLAB_OFF_LIVE, nextLive);
      recordFreeStats(blockSize);

      // Drain any pending remote frees so slabs freed cross-thread reclaim promptly.
      if (atomicLoadUsizeAt(base + SLAB_OFF_REMOTE_FREE) !== 0) {
        drainRemoteFree(base);
        nextLive = readI64(base, SLAB_OFF_LIVE);
      }
      if (nextLive === 0) {
        slabListRemove(tc, cls, base);
        releaseEmptySlab(tc, base);
        return;
      }
      if (readI64(base, SLAB_OFF_LIST_KIND) === LIST_FULL) {
        slabListRemove(tc, cls, base);
        slabListPush(tc, cls, LIST_ACTIVE, base);
      }
      return;
    }

    // Cross-thread path: pin the slab via SLAB_OFF_INFLIGHT before the Treiber CAS so neither
    // the owning thread nor another remote freer can recycle or unmap `base` until we finish
    // checking `SLAB_OFF_OWNER` and `gAbandonedLock` below.
    atomicAddUsizeAt(base + SLAB_OFF_INFLIGHT, 1);
    const remoteAddr = base + SLAB_OFF_REMOTE_FREE;
    let head = atomicLoadUsizeAt(remoteAddr);
    while (true) {
      writeUsize(addr, 0, head);
      const prev = atomicCasUsizeAt(remoteAddr, head, addr);
      if (prev === head) break;
      head = prev;
    }
    recordFreeStats(blockSize);

    // Dekker fence paired with abandonSlabList(): if the owning thread abandoned this slab
    // (ownerTid == 0), drain its remote queue under gAbandonedLock and reclaim it when empty.
    atomicFence("seq_cst");
    if (atomicLoadUsizeAt(base + SLAB_OFF_OWNER) === 0) {
      abandonedLock();
      let reclaim = false;
      if (
        atomicLoadUsizeAt(base + SLAB_OFF_OWNER) === 0 &&
        readI64(base, SLAB_OFF_LIST_KIND) === LIST_ABANDONED
      ) {
        drainRemoteFree(base);
        if (readI64(base, SLAB_OFF_LIVE) === 0) {
          abandonedListRemoveLocked(cls, base);
          reclaim = true;
        }
      }
      abandonedUnlock();
      atomicSubUsizeAt(base + SLAB_OFF_INFLIGHT, 1);
      if (reclaim) {
        releaseEmptySlabToCentral(base);
      }
      return;
    }
    atomicSubUsizeAt(base + SLAB_OFF_INFLIGHT, 1);
    return;
  }

  if (magic === LARGE_MAGIC) {
    if (addr !== base + (LARGE_HEADER_SIZE as usize)) return;
    const prevState = atomicCasI64At(
      base + LARGE_OFF_STATE,
      LARGE_STATE_LIVE,
      LARGE_STATE_FREED,
    );
    if (prevState !== LARGE_STATE_LIVE) return;
    const mappedBytes = readI64(base, LARGE_OFF_MAPPED);
    const usableBytes = readI64(base, LARGE_OFF_USABLE);
    writeU64(base, LARGE_OFF_MAGIC, LARGE_MAGIC_DEAD);
    gStatLargeFrees.add(1);
    recordFreeStats(usableBytes);
    osUnmapAligned(base, mappedBytes);
  }
}

// Resizes an allocation while preserving its contents up to min(oldSize, newSize).
// Preserves the block in-place when it remains within the same size class (or large-object
// retention window), and leaves `ptr` intact if allocation fails or `newSize` is invalid.
export function fishRealloc(ptr: MutPtr<u8>, newSize: i64): MutPtr<u8> {
  if (unsafe { ptr.isNull() }) return fishAlloc(newSize);
  if (newSize < 0 || newSize > MAX_ALLOC_SIZE) return unsafe { nullPtr<u8>() };
  if (newSize === 0) {
    fishFree(ptr);
    return unsafe { nullPtr<u8>() };
  }
  const oldUsable = fishUsableSize(ptr);
  if (oldUsable <= 0) return unsafe { nullPtr<u8>() };

  // Same small/medium size class: keep in-place with zero copying.
  if (oldUsable <= MAX_SMALL_SIZE && newSize <= MAX_SMALL_SIZE) {
    if (sizeToClass(oldUsable) === sizeToClass(newSize)) return ptr;
  }

  // Large object shrinking modestly while remaining large: keep in-place.
  if (
    oldUsable > MAX_SMALL_SIZE &&
    newSize > MAX_SMALL_SIZE &&
    newSize <= oldUsable &&
    newSize > oldUsable / 2
  ) {
    return ptr;
  }

  const next = fishAlloc(newSize);
  if (unsafe { next.isNull() }) return next;
  const toCopy = oldUsable < newSize ? oldUsable : newSize;
  copyBytes(next, ptr, toCopy);
  fishFree(ptr);
  return next;
}

// Detaches a list of slabs owned by an exiting thread: empty slabs return to the central spare
// pool (or OS), and non-empty slabs are marked unowned (ownerTid = 0) and published on the
// global abandoned list for adoption or reclamation on final remote free.
function abandonSlabList(cls: i64, start: usize): void {
  let cur = start;
  while (cur !== 0) {
    const next = readUsize(cur, SLAB_OFF_NEXT);
    writeUsize(cur, SLAB_OFF_PREV, 0);
    writeUsize(cur, SLAB_OFF_NEXT, 0);
    writeI64(cur, SLAB_OFF_LIST_KIND, LIST_NONE);

    drainRemoteFree(cur);
    if (readI64(cur, SLAB_OFF_LIVE) === 0) {
      releaseEmptySlabToCentral(cur);
      cur = next;
      continue;
    }

    abandonedLock();
    atomicStoreUsizeAt(cur + SLAB_OFF_OWNER, 0);
    atomicFence("seq_cst");
    drainRemoteFree(cur);
    if (readI64(cur, SLAB_OFF_LIVE) === 0) {
      abandonedUnlock();
      releaseEmptySlabToCentral(cur);
    } else {
      abandonedListPushLocked(cls, cur);
      abandonedUnlock();
    }
    cur = next;
  }
}

// Reclaims thread-local spares, abandons any still-live slabs, and recycles `state` (an opaque
// ThreadCache pointer returned by fishAllocThreadState). Safe to invoke from POSIX
// pthread_key_create / Windows FlsAlloc destructors even after platform TLS teardown.
export function fishAllocThreadExitState(state: MutPtr<u8>): void {
  const tc = unsafe { state as usize };
  if (tc === 0) return;
  writeI64(tc, TC_OFF_MANAGED, 0);
  if (unsafe { tlsCache } === tc) {
    unsafe {
      tlsCache = 0;
    }
  }
  let spare = readUsize(tc, TC_OFF_SPARE_HEAD);
  writeUsize(tc, TC_OFF_SPARE_HEAD, 0);
  writeI64(tc, TC_OFF_SPARE_COUNT, 0);
  while (spare !== 0) {
    const next = readUsize(spare, SLAB_OFF_NEXT);
    releaseEmptySlabToCentral(spare);
    spare = next;
  }
  for (let cls: i64 = 0; cls < NUM_SIZE_CLASSES; cls += 1) {
    const activeHead = listHeadGet(tc, cls, LIST_ACTIVE);
    const fullHead = listHeadGet(tc, cls, LIST_FULL);
    listHeadSet(tc, cls, LIST_ACTIVE, 0);
    listHeadSet(tc, cls, LIST_FULL, 0);
    abandonSlabList(cls, activeHead);
    abandonSlabList(cls, fullHead);
  }
  atomicStoreUsizeAt(tc + SLAB_OFF_INFLIGHT, 0);
  releaseEmptySlabToCentral(tc);
}

// Reclaims the calling thread's ThreadCache and abandons any still-live slabs.
// If the ThreadCache is owned by an OS thread-exit destructor (TC_OFF_MANAGED != 0), flushes and
// abandons its slabs while leaving the ThreadCache page alive for the OS destructor to recycle.
export function fishAllocThreadExit(): void {
  const tc = unsafe { tlsCache };
  if (tc === 0) return;
  if (readI64(tc, TC_OFF_MANAGED) !== 0) {
    let spare = readUsize(tc, TC_OFF_SPARE_HEAD);
    writeUsize(tc, TC_OFF_SPARE_HEAD, 0);
    writeI64(tc, TC_OFF_SPARE_COUNT, 0);
    while (spare !== 0) {
      const next = readUsize(spare, SLAB_OFF_NEXT);
      releaseEmptySlabToCentral(spare);
      spare = next;
    }
    for (let cls: i64 = 0; cls < NUM_SIZE_CLASSES; cls += 1) {
      const activeHead = listHeadGet(tc, cls, LIST_ACTIVE);
      const fullHead = listHeadGet(tc, cls, LIST_FULL);
      listHeadSet(tc, cls, LIST_ACTIVE, 0);
      listHeadSet(tc, cls, LIST_FULL, 0);
      abandonSlabList(cls, activeHead);
      abandonSlabList(cls, fullHead);
    }
    return;
  }
  unsafe {
    tlsCache = 0;
  }
  fishAllocThreadExitState(unsafe { tc as MutPtr<u8> });
}

// Drains remote frees on all slabs owned by the calling thread, releasing empty slabs and
// unmapping all thread-local spare slabs back to the OS. Unmanaged ThreadCache pages with no
// live slabs are also unmapped; OS-destructor managed ThreadCaches remain alive until thread exit.
export function fishAllocScavengeThread(): void {
  const tc = getThreadCacheIfAny();
  if (tc === 0) return;
  let hasLiveSlabs = false;
  for (let cls: i64 = 0; cls < NUM_SIZE_CLASSES; cls += 1) {
    scavengeFullSlabs(tc, cls);
    let cur = listHeadGet(tc, cls, LIST_ACTIVE);
    while (cur !== 0) {
      const next = readUsize(cur, SLAB_OFF_NEXT);
      if (atomicLoadUsizeAt(cur + SLAB_OFF_REMOTE_FREE) !== 0) {
        drainRemoteFree(cur);
      }
      if (readI64(cur, SLAB_OFF_LIVE) === 0) {
        slabListRemove(tc, cls, cur);
        releaseEmptySlab(tc, cur);
      }
      cur = next;
    }
    if (
      listHeadGet(tc, cls, LIST_ACTIVE) !== 0 ||
      listHeadGet(tc, cls, LIST_FULL) !== 0
    ) {
      hasLiveSlabs = true;
    }
  }
  let spare = readUsize(tc, TC_OFF_SPARE_HEAD);
  writeUsize(tc, TC_OFF_SPARE_HEAD, 0);
  writeI64(tc, TC_OFF_SPARE_COUNT, 0);
  while (spare !== 0) {
    const next = readUsize(spare, SLAB_OFF_NEXT);
    waitSlabInflightZero(spare);
    writeU64(spare, SLAB_OFF_MAGIC, SLAB_MAGIC_DEAD);
    gStatSlabsUnmapped.add(1);
    osUnmapAligned(spare, SLAB_SIZE);
    spare = next;
  }
  if (!hasLiveSlabs && readI64(tc, TC_OFF_MANAGED) === 0) {
    unsafe {
      tlsCache = 0;
    }
    writeU64(tc, SLAB_OFF_MAGIC, SLAB_MAGIC_DEAD);
    gStatSlabsUnmapped.add(1);
    osUnmapAligned(tc, SLAB_SIZE);
  }
}

// Purges both the calling thread's spare slabs and the global central spare-slab pool back to the OS.
export function fishAllocPurge(): void {
  fishAllocScavengeThread();
  centralLock();
  let head = gCentralSpareHead.load();
  gCentralSpareHead.store(0);
  gCentralSpareCount.store(0);
  centralUnlock();
  while (head !== 0) {
    const next = readUsize(head, SLAB_OFF_NEXT);
    writeU64(head, SLAB_OFF_MAGIC, SLAB_MAGIC_DEAD);
    gStatSlabsUnmapped.add(1);
    osUnmapAligned(head, SLAB_SIZE);
    head = next;
  }
}

// Returns a snapshot of allocator accounting counters.
export function fishAllocStats(): FishAllocStats {
  return {
    allocCalls: gStatAllocCalls.load(),
    freeCalls: gStatFreeCalls.load(),
    liveObjects: gStatLiveObjects.load(),
    liveBytes: gStatLiveBytes.load(),
    peakBytes: gStatPeakBytes.load(),
    mappedBytes: gStatMappedBytes.load(),
    slabsAllocated: gStatSlabsAllocated.load(),
    slabsUnmapped: gStatSlabsUnmapped.load(),
    largeAllocs: gStatLargeAllocs.load(),
    largeFrees: gStatLargeFrees.load(),
    centralSpareSlabs: gCentralSpareCount.load(),
  };
}
