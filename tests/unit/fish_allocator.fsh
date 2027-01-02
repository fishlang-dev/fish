// End-to-end tests for the pure-Fish segregated size-class + per-thread cache + large-object
// allocator (src/runtime/fish/alloc_core.fsh & src/runtime/fish/alloc.fsh) and its compiler
// wiring in src/target.fsh.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join, relative, resolve } from "std:path";
import {
  fsh_fish_alloc,
  fsh_fish_alloc_purge,
  fsh_fish_alloc_thread_exit,
  fsh_fish_calloc,
  fsh_fish_free,
  fsh_fish_realloc,
  fsh_fish_usable_size,
} from "../../src/runtime/fish/alloc.fsh";
import {
  classToSize,
  fishAlloc,
  fishAllocPurge,
  fishAllocScavengeThread,
  fishAllocSetPageHooks,
  fishAllocStats,
  fishAllocThreadExit,
  fishCalloc,
  fishFree,
  fishRealloc,
  fishUsableSize,
  MAX_ALLOC_SIZE,
  MAX_SMALL_SIZE,
  MIN_ALIGN,
  NUM_SIZE_CLASSES,
  sizeToClass,
  SLAB_SIZE,
} from "../../src/runtime/fish/alloc_core.fsh";
import {
  fsh_rt_mmap_map,
  fsh_rt_mmap_unmap,
} from "../../src/std/modules/mmap.fsh";

declare function mmap(
  addr: MutPtr<u8>,
  length: usize,
  prot: i32,
  flags: i32,
  fd: i32,
  offset: i64,
): MutPtr<u8>;
declare function munmap(addr: MutPtr<u8>, length: usize): i32;

const TEST_PAGES_READY = new Atomic<i32>(0);

// Uses built-in fsh_rt_mmap_map(-1, len) when the host runtime supports anonymous mappings,
// falling back to direct OS mmap/munmap when running under a prebuilt compiler binary that
// predates anonymous mmap support in fs.c.
function ensureOsPages(): void {
  if (TEST_PAGES_READY.load() !== 0) return;
  const probe = unsafe { fsh_rt_mmap_map(-1, SLAB_SIZE) };
  if (probe > 0) {
    unsafe {
      fsh_rt_mmap_unmap(probe, SLAB_SIZE);
    }
    TEST_PAGES_READY.store(1);
    return;
  }
  const mapFlags: i32 = process.platform === "darwin" ? 0x1002 : 0x22;
  fishAllocSetPageHooks({
    map: (len: i64): i64 => {
      if (len <= 0) return -1;
      const p = unsafe {
        mmap(nullPtr<u8>(), len as usize, 3, mapFlags, -1, 0)
      };
      const a = unsafe { p as usize };
      // MAP_FAILED is (void*)-1.
      if (a === 0 || (a as i64) === -1) return -1;
      return a as i64;
    },
    unmap: (at: i64, len: i64): void => {
      if (at <= 0 || len <= 0) return;
      unsafe {
        munmap((at as usize) as MutPtr<u8>, len as usize);
      }
    },
  });
  TEST_PAGES_READY.store(1);
}

function fillPattern(ptr: MutPtr<u8>, len: i64, seed: u8): void {
  const base = unsafe { ptr as usize };
  unsafe {
    for (let i: i64 = 0; i < len; i += 1) {
      const b = (((seed as i64) + i * 31) & 255) as u8;
      ((base + (i as usize)) as MutPtr<u8>).write(b);
    }
  }
}

function verifyPattern(ptr: MutPtr<u8>, len: i64, seed: u8): boolean {
  const base = unsafe { ptr as usize };
  unsafe {
    for (let i: i64 = 0; i < len; i += 1) {
      const expected = (((seed as i64) + i * 31) & 255) as u8;
      const actual = ((base + (i as usize)) as Ptr<u8>).read();
      if (actual !== expected) return false;
    }
  }
  return true;
}

function verifyZeroed(ptr: MutPtr<u8>, len: i64): boolean {
  const base = unsafe { ptr as usize };
  unsafe {
    for (let i: i64 = 0; i < len; i += 1) {
      const actual = ((base + (i as usize)) as Ptr<u8>).read();
      if (actual !== 0) return false;
    }
  }
  return true;
}

test("size classes are monotonic, 16-byte aligned, and cover 0..4096B", () => {
  let prevSize: i64 = 0;
  for (let cls: i64 = 0; cls < NUM_SIZE_CLASSES; cls += 1) {
    const sz = classToSize(cls);
    assert(sz > prevSize, `class ${cls} size ${sz} must exceed ${prevSize}`);
    assert(sz % (MIN_ALIGN as i64) === 0, `class ${cls} size ${sz} must be 16B aligned`);
    assert(sizeToClass(sz) === cls, `sizeToClass(${sz}) must be ${cls}`);
    prevSize = sz;
  }
  assert(prevSize === MAX_SMALL_SIZE, `top class size ${prevSize} must equal ${MAX_SMALL_SIZE}`);
  assert(sizeToClass(0) === 0, "size 0 maps to class 0");
  assert(sizeToClass(1) === 0, "size 1 maps to class 0");
  assert(sizeToClass(17) === 1, "size 17 maps to class 1");
  assert(sizeToClass(4096) === NUM_SIZE_CLASSES - 1, "size 4096 maps to top class");
});

test("alignment and basic alloc/free across all size classes and large objects", () => {
  ensureOsPages();
  fishAllocPurge();
  const before = fishAllocStats();

  const sizes: i64[] = [
    0, 1, 7, 15, 16, 17, 31, 32, 33, 48, 63, 64, 80, 96, 128, 192, 256, 384,
    512, 1024, 2048, 4096, 4097, 8192, 16384, 65536, 262144, 1048576,
  ];
  let ptrs: usize[] = [];
  let seeds: u8[] = [];

  for (let i: usize = 0; i < sizes.length; i += 1) {
    const sz = sizes[i]!;
    const p = fishAlloc(sz);
    assert(!unsafe { p.isNull() }, `alloc(${sz}) returned null`);
    const addr = unsafe { p as usize };
    assert((addr & (MIN_ALIGN - 1)) === 0, `alloc(${sz}) must be 16-byte aligned`);
    const usable = fishUsableSize(p);
    const minExpected = sz === 0 ? 16 : sz;
    assert(usable >= minExpected, `usableSize(${sz})=${usable} < ${minExpected}`);
    const seed = ((i * 17 + 3) & 255) as u8;
    const checkLen = sz > 4096 ? 4096 : sz;
    fillPattern(p, checkLen, seed);
    ptrs.push(addr);
    seeds.push(seed);
  }

  for (let i: usize = 0; i < sizes.length; i += 1) {
    const sz = sizes[i]!;
    const p = unsafe { ptrs[i]! as MutPtr<u8> };
    const checkLen = sz > 4096 ? 4096 : sz;
    assert(
      verifyPattern(p, checkLen, seeds[i]!),
      `pattern corrupted for size ${sz}`,
    );
    fishFree(p);
  }

  fishAllocPurge();
  const after = fishAllocStats();
  assert(
    after.liveObjects === before.liveObjects,
    `liveObjects leak: before=${before.liveObjects} after=${after.liveObjects}`,
  );
  assert(
    after.liveBytes === before.liveBytes,
    `liveBytes leak: before=${before.liveBytes} after=${after.liveBytes}`,
  );
  assert(
    after.mappedBytes === before.mappedBytes,
    `mappedBytes not reclaimed: before=${before.mappedBytes} after=${after.mappedBytes}`,
  );
});

test("thousands of mixed small, medium, and large allocations with phase-shift reclamation", () => {
  ensureOsPages();
  fishAllocPurge();
  const before = fishAllocStats();

  const smallCount: usize = 4000;
  let smallPtrs: usize[] = [];
  let smallSizes: i64[] = [];
  let smallSeeds: u8[] = [];

  for (let i: usize = 0; i < smallCount; i += 1) {
    const sz: i64 = 16 + (((i * 73) % 4080) as i64);
    const p = fishAlloc(sz);
    assert(!unsafe { p.isNull() }, `mixed alloc #${i} (${sz}B) returned null`);
    const seed = ((i * 29 + 7) & 255) as u8;
    const probeLen = sz < 64 ? sz : 64;
    fillPattern(p, probeLen, seed);
    smallPtrs.push(unsafe { p as usize });
    smallSizes.push(sz);
    smallSeeds.push(seed);
  }

  let largePtrs: usize[] = [];
  for (let i: usize = 0; i < 16; i += 1) {
    const sz: i64 = 8192 + (i as i64) * 4096;
    const p = fishAlloc(sz);
    assert(!unsafe { p.isNull() }, `large alloc #${i} returned null`);
    fillPattern(p, 512, ((i + 11) & 255) as u8);
    largePtrs.push(unsafe { p as usize });
  }

  // Verify and free in reverse/interleaved order.
  for (let i: usize = 0; i < smallCount; i += 1) {
    const idx = smallCount - 1 - i;
    const p = unsafe { smallPtrs[idx]! as MutPtr<u8> };
    const sz = smallSizes[idx]!;
    const probeLen = sz < 64 ? sz : 64;
    assert(
      verifyPattern(p, probeLen, smallSeeds[idx]!),
      `mixed alloc #${idx} corrupted`,
    );
    fishFree(p);
  }
  for (let i: usize = 0; i < largePtrs.length; i += 1) {
    const p = unsafe { largePtrs[i]! as MutPtr<u8> };
    assert(
      verifyPattern(p, 512, ((i + 11) & 255) as u8),
      `large alloc #${i} corrupted`,
    );
    fishFree(p);
  }

  // Phase shift: 3,000 x 64B -> free -> 1,500 x 128B -> free -> purge.
  let phaseA: usize[] = [];
  for (let i: usize = 0; i < 3000; i += 1) {
    const p = fishAlloc(64);
    assert(!unsafe { p.isNull() }, "phaseA 64B alloc failed");
    phaseA.push(unsafe { p as usize });
  }
  for (let i: usize = 0; i < phaseA.length; i += 1) {
    fishFree(unsafe { phaseA[i]! as MutPtr<u8> });
  }

  let phaseB: usize[] = [];
  for (let i: usize = 0; i < 1500; i += 1) {
    const p = fishAlloc(128);
    assert(!unsafe { p.isNull() }, "phaseB 128B alloc failed");
    phaseB.push(unsafe { p as usize });
  }
  for (let i: usize = 0; i < phaseB.length; i += 1) {
    fishFree(unsafe { phaseB[i]! as MutPtr<u8> });
  }

  fishAllocPurge();
  const after = fishAllocStats();
  assert(
    after.liveObjects === before.liveObjects,
    `liveObjects after phase shift: ${after.liveObjects} vs ${before.liveObjects}`,
  );
  assert(
    after.mappedBytes === before.mappedBytes,
    `mappedBytes after purge: ${after.mappedBytes} vs ${before.mappedBytes}`,
  );
  assert(
    after.slabsUnmapped > before.slabsUnmapped,
    "expected empty slabs to be unmapped after phase shift and purge",
  );
});

test("calloc zeroes recycled and fresh blocks and rejects negative/overflowing sizes", () => {
  ensureOsPages();
  fishAllocPurge();

  // Dirty a 64B block, free it, then calloc 64B and verify it is completely zeroed.
  const dirty = fishAlloc(64);
  assert(!unsafe { dirty.isNull() }, "dirty alloc failed");
  fillPattern(dirty, 64, 171);
  fishFree(dirty);

  const zeroSmall = fishCalloc(8, 8);
  assert(!unsafe { zeroSmall.isNull() }, "calloc(8, 8) failed");
  assert(verifyZeroed(zeroSmall, 64), "calloc(8, 8) must zero recycled memory");
  fishFree(zeroSmall);

  const zeroLarge = fishCalloc(1024, 32);
  assert(!unsafe { zeroLarge.isNull() }, "calloc(1024, 32) failed");
  assert(verifyZeroed(zeroLarge, 32768), "calloc(1024, 32) must be zeroed");
  fishFree(zeroLarge);

  // Overflow and invalid size guards.
  assert(unsafe { fishAlloc(-1).isNull() }, "alloc(-1) must return null");
  assert(
    unsafe { fishAlloc(MAX_ALLOC_SIZE + 1).isNull() },
    "alloc(MAX_ALLOC_SIZE + 1) must return null",
  );
  assert(unsafe { fishCalloc(-1, 16).isNull() }, "calloc(-1, 16) must return null");
  assert(unsafe { fishCalloc(16, -1).isNull() }, "calloc(16, -1) must return null");
  assert(
    unsafe { fishCalloc(1000000000, 1000000000).isNull() },
    "calloc(1e9, 1e9) overflow must return null",
  );
  assert(
    unsafe { fishCalloc(MAX_ALLOC_SIZE, 2).isNull() },
    "calloc(MAX_ALLOC_SIZE, 2) overflow must return null",
  );
});

test("realloc preserves contents across same-class, cross-class, and large transitions", () => {
  ensureOsPages();
  fishAllocPurge();
  const before = fishAllocStats();

  // realloc(null, 20) allocates in 32B class.
  let p = fishRealloc(unsafe { nullPtr<u8>() }, 20);
  assert(!unsafe { p.isNull() }, "realloc(null, 20) failed");
  assert(fishUsableSize(p) === 32, `expected 32B class, got ${fishUsableSize(p)}`);
  fillPattern(p, 20, 42);

  // Same-class grow (20 -> 30) and shrink (30 -> 18) keep the exact same pointer in-place.
  const origAddr = unsafe { p as usize };
  p = fishRealloc(p, 30);
  assert(unsafe { (p as usize) === origAddr }, "same-class grow should stay in-place");
  assert(verifyPattern(p, 20, 42), "same-class grow lost data");
  fillPattern(p, 30, 42);

  p = fishRealloc(p, 18);
  assert(unsafe { (p as usize) === origAddr }, "same-class shrink should stay in-place");
  assert(verifyPattern(p, 18, 42), "same-class shrink lost data");

  // Invalid realloc size must return null and leave original block intact.
  assert(unsafe { fishRealloc(p, -10).isNull() }, "realloc(p, -10) must return null");
  assert(
    unsafe { fishRealloc(p, MAX_ALLOC_SIZE + 1).isNull() },
    "realloc(p, MAX+1) must return null",
  );
  assert(verifyPattern(p, 18, 42), "failed realloc must leave original block intact");

  // Grow across size classes: 18 -> 96 -> 512 -> 4096 -> 24000 (small -> large).
  const growSteps: i64[] = [96, 512, 4096, 24000, 65536];
  let curLen: i64 = 18;
  for (let i: usize = 0; i < growSteps.length; i += 1) {
    const nextLen = growSteps[i]!;
    p = fishRealloc(p, nextLen);
    assert(!unsafe { p.isNull() }, `realloc grow to ${nextLen} failed`);
    assert(fishUsableSize(p) >= nextLen, `usableSize < ${nextLen}`);
    assert(
      verifyPattern(p, curLen, 42),
      `data corrupted when growing ${curLen} -> ${nextLen}`,
    );
    fillPattern(p, nextLen, 42);
    curLen = nextLen;
  }

  // Shrink from large -> small -> smaller: 65536 -> 2048 -> 128 -> 24.
  const shrinkSteps: i64[] = [2048, 128, 24];
  for (let i: usize = 0; i < shrinkSteps.length; i += 1) {
    const nextLen = shrinkSteps[i]!;
    p = fishRealloc(p, nextLen);
    assert(!unsafe { p.isNull() }, `realloc shrink to ${nextLen} failed`);
    assert(fishUsableSize(p) >= nextLen, `usableSize < ${nextLen} after shrink`);
    assert(
      verifyPattern(p, nextLen, 42),
      `data corrupted when shrinking to ${nextLen}`,
    );
  }

  // realloc(p, 0) frees and returns null.
  const freed = fishRealloc(p, 0);
  assert(unsafe { freed.isNull() }, "realloc(p, 0) must return null");

  fishAllocPurge();
  const after = fishAllocStats();
  assert(
    after.liveObjects === before.liveObjects,
    `realloc liveObjects leak: ${after.liveObjects} vs ${before.liveObjects}`,
  );
});

test("null-safe, double-free safe, and invalid-pointer guards", () => {
  ensureOsPages();
  fishAllocPurge();
  const before = fishAllocStats();

  // Null safety.
  fishFree(unsafe { nullPtr<u8>() });
  assert(fishUsableSize(unsafe { nullPtr<u8>() }) === 0, "usableSize(null) must be 0");

  // Unaligned pointer safety.
  const unaligned = unsafe { (12345 as usize) as MutPtr<u8> };
  assert(fishUsableSize(unaligned) === 0, "usableSize(unaligned) must be 0");
  fishFree(unaligned);

  // Double-free on a small block (keep a sibling live so the slab stays mapped).
  const keep = fishAlloc(64);
  const victim = fishAlloc(64);
  fillPattern(keep, 64, 99);
  fishFree(victim);
  const midStats = fishAllocStats();
  // Second free of the same pointer must be ignored without decrementing liveObjects again.
  fishFree(victim);
  const afterDouble = fishAllocStats();
  assert(
    afterDouble.liveObjects === midStats.liveObjects,
    `double-free corrupted liveObjects: ${afterDouble.liveObjects} vs ${midStats.liveObjects}`,
  );
  assert(verifyPattern(keep, 64, 99), "double-free corrupted sibling block");
  fishFree(keep);

  fishAllocPurge();
  const after = fishAllocStats();
  assert(
    after.liveObjects === before.liveObjects,
    `guard test liveObjects mismatch: ${after.liveObjects} vs ${before.liveObjects}`,
  );
});

test(
  "multi-threaded concurrent alloc/free and cross-thread remote free stress",
  async () => {
    ensureOsPages();
    fishAllocPurge();
    const before = fishAllocStats();

    // Part A: 4 concurrent worker threads performing mixed small/medium/large alloc/verify/free.
    const workers = 4;
    const opsPerWorker = 2000;
    let handles: JoinHandle<i64>[] = [];
    for (let w: i64 = 0; w < workers; w += 1) {
      const workerId = w;
      handles.push(
        spawnBlocking((): i64 => {
          let ring: usize[] = [];
          let ringSizes: i64[] = [];
          let ringSeeds: u8[] = [];
          const ringCap: usize = 64;
          for (let i: usize = 0; i < ringCap; i += 1) {
            ring.push(0);
            ringSizes.push(0);
            ringSeeds.push(0);
          }
          let okCount: i64 = 0;
          for (let step: i64 = 0; step < opsPerWorker; step += 1) {
            const slot = (step % (ringCap as i64)) as usize;
            const prev = ring[slot]!;
            if (prev !== 0) {
              const prevPtr = unsafe { prev as MutPtr<u8> };
              const prevSz = ringSizes[slot]!;
              const checkLen = prevSz < 64 ? prevSz : 64;
              if (!verifyPattern(prevPtr, checkLen, ringSeeds[slot]!)) {
                return -1;
              }
              fishFree(prevPtr);
              ring[slot] = 0;
            }
            const sz: i64 =
              step % 250 === 0
                ? 20000
                : 16 + (((step * 53 + workerId * 19) % 2000) as i64);
            const p = fishAlloc(sz);
            if (unsafe { p.isNull() }) return -2;
            const seed = ((workerId * 41 + step) & 255) as u8;
            const checkLen = sz < 64 ? sz : 64;
            fillPattern(p, checkLen, seed);
            ring[slot] = unsafe { p as usize };
            ringSizes[slot] = sz;
            ringSeeds[slot] = seed;
            okCount += 1;
          }
          for (let i: usize = 0; i < ringCap; i += 1) {
            if (ring[i]! !== 0) {
              const p = unsafe { ring[i]! as MutPtr<u8> };
              const sz = ringSizes[i]!;
              const checkLen = sz < 64 ? sz : 64;
              if (!verifyPattern(p, checkLen, ringSeeds[i]!)) return -3;
              fishFree(p);
            }
          }
          fishAllocScavengeThread();
          return okCount;
        }),
      );
    }

    let completedWorkers: i64 = 0;
    while (handles.length > 0) {
      const h = handles.pop()!;
      const result = await h;
      assert(
        result === opsPerWorker,
        `worker ${completedWorkers} failed with result ${result} (expected ${opsPerWorker})`,
      );
      completedWorkers += 1;
    }

    // Part B: Cross-thread handoff using two OS threads coordinated via shared Atomics + Lock:
    // producer allocates on thread P, publishes addresses to consumer on thread C, consumer verifies
    // and frees via lock-free remoteFreeHead, then signals producer so thread P drains its
    // remote queues and reclaims every slab back to the OS.
    const handoffCount: usize = 800;
    const bridge = shared({
      ready: new Atomic<i32>(0),
      done: new Atomic<i32>(0),
      freed: new Atomic<i64>(0),
      batch: new Lock<{ addrs: usize[]; sizes: i64[]; seeds: u8[] }>({
        addrs: [],
        sizes: [],
        seeds: [],
      }),
    });
    const prodBridge = bridge.clone();
    const consBridge = bridge.clone();

    const producer = spawnBlocking((): i64 => {
      let handoffAddrs: usize[] = [];
      let handoffSizes: i64[] = [];
      let handoffSeeds: u8[] = [];
      for (let i: usize = 0; i < handoffCount; i += 1) {
        const sz: i64 = 16 + (((i * 37) % 512) as i64);
        const p = fishAlloc(sz);
        if (unsafe { p.isNull() }) {
          prodBridge.ready.store(-1);
          return -1;
        }
        const seed = ((i * 13 + 5) & 255) as u8;
        fillPattern(p, sz, seed);
        handoffAddrs.push(unsafe { p as usize });
        handoffSizes.push(sz);
        handoffSeeds.push(seed);
      }
      prodBridge.batch.update((b) => {
        b.addrs = handoffAddrs;
        b.sizes = handoffSizes;
        b.seeds = handoffSeeds;
      });
      prodBridge.ready.store(1);
      while (prodBridge.done.load() === 0) {}
      fishAllocScavengeThread();
      return prodBridge.freed.load();
    });

    const consumer = spawnBlocking((): i64 => {
      while (consBridge.ready.load() === 0) {}
      if (consBridge.ready.load() < 0) {
        consBridge.done.store(1);
        return -2;
      }
      const count = consBridge.batch.update((b): i64 => {
        let freed: i64 = 0;
        for (let i: usize = 0; i < b.addrs.length; i += 1) {
          const p = unsafe { b.addrs[i]! as MutPtr<u8> };
          if (!verifyPattern(p, b.sizes[i]!, b.seeds[i]!)) return -4;
          fishFree(p);
          freed += 1;
        }
        return freed;
      });
      fishAllocScavengeThread();
      consBridge.freed.store(count);
      consBridge.done.store(1);
      return count;
    });

    const remoteFreed = await consumer;
    const producerAck = await producer;
    assert(
      remoteFreed === (handoffCount as i64),
      `cross-thread remote free failed: ${remoteFreed}`,
    );
    assert(
      producerAck === (handoffCount as i64),
      `producer scavenge ack failed: ${producerAck}`,
    );

    // Part C: Cross-thread double-free safety (atomic per-slab bitmap must reject duplicate
    // remote and local frees without corrupting freelists or live counts).
    const keepPtr = fishAlloc(64);
    const dupPtr = fishAlloc(64);
    assert(!unsafe { keepPtr.isNull() } && !unsafe { dupPtr.isNull() }, "Part C alloc failed");
    fillPattern(keepPtr, 64, 123);
    const dupAddr = unsafe { dupPtr as usize };
    const beforeDup = fishAllocStats();
    const dupWorker = spawnBlocking((): i64 => {
      const p = unsafe { dupAddr as MutPtr<u8> };
      fishFree(p);
      fishFree(p);
      fishFree(p);
      return 1;
    });
    assert((await dupWorker) === 1, "Part C double-free worker failed");
    // Also free again on the owning thread after the remote thread already freed it.
    fishFree(dupPtr);
    const afterDup = fishAllocStats();
    assert(
      afterDup.liveObjects === beforeDup.liveObjects - 1,
      `cross-thread double-free corrupted liveObjects: ${afterDup.liveObjects} vs ${beforeDup.liveObjects - 1}`,
    );
    assert(verifyPattern(keepPtr, 64, 123), "cross-thread double-free corrupted sibling");
    fishFree(keepPtr);

    fishAllocPurge();
    const after = fishAllocStats();
    assert(
      after.liveObjects === before.liveObjects,
      `multi-thread liveObjects leak: ${after.liveObjects} vs ${before.liveObjects}`,
    );
    assert(
      after.liveBytes === before.liveBytes,
      `multi-thread liveBytes leak: ${after.liveBytes} vs ${before.liveBytes}`,
    );
    assert(
      after.mappedBytes === before.mappedBytes,
      `multi-thread mappedBytes not reclaimed: ${after.mappedBytes} vs ${before.mappedBytes}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "thread-exit slab abandonment reclaims spares and abandoned slabs automatically",
  async () => {
    ensureOsPages();
    fishAllocPurge();
    const before = fishAllocStats();

    // Part A: Worker allocates blocks across several classes, builds TLS spare slabs, hands live
    // blocks to the main thread, and exits via fishAllocThreadExit() (no scavenge call).
    const handed = shared({
      addrs: new Lock<usize[]>([]),
      sizes: new Lock<i64[]>([]),
      seeds: new Lock<u8[]>([]),
    });
    const handedWorker = handed.clone();

    const exitingWorker = spawnBlocking((): i64 => {
      // Allocate & free enough 64B blocks to populate TLS spares.
      let temp: usize[] = [];
      for (let i: i64 = 0; i < 600; i += 1) {
        const p = fishAlloc(64);
        if (unsafe { p.isNull() }) return -1;
        temp.push(unsafe { p as usize });
      }
      for (let i: usize = 0; i < temp.length; i += 1) {
        fishFree(unsafe { temp[i]! as MutPtr<u8> });
      }

      // Now allocate live blocks across multiple size classes to be abandoned on exit.
      let liveAddrs: usize[] = [];
      let liveSizes: i64[] = [];
      let liveSeeds: u8[] = [];
      for (let i: i64 = 0; i < 200; i += 1) {
        const sz: i64 = 16 + ((i * 53) % 1024);
        const p = fishAlloc(sz);
        if (unsafe { p.isNull() }) return -2;
        const seed = ((i * 17 + 9) & 255) as u8;
        fillPattern(p, sz, seed);
        liveAddrs.push(unsafe { p as usize });
        liveSizes.push(sz);
        liveSeeds.push(seed);
      }
      handedWorker.addrs.update((a) => { a = liveAddrs; });
      handedWorker.sizes.update((s) => { s = liveSizes; });
      handedWorker.seeds.update((d) => { d = liveSeeds; });

      // Simulate OS thread exit without calling fishAllocScavengeThread().
      fishAllocThreadExit();
      return 200;
    });
    assert((await exitingWorker) === 200, "exiting worker failed");

    // Verify all abandoned blocks are still intact, then free them from another thread without
    // allocating from those classes again: abandoned slabs must reclaim automatically.
    const freedAll = handed.addrs.update((addrs): i64 => {
      let n: i64 = 0;
      handed.sizes.update((sizes) => {
        handed.seeds.update((seeds) => {
          for (let i: usize = 0; i < addrs.length; i += 1) {
            const p = unsafe { addrs[i]! as MutPtr<u8> };
            if (!verifyPattern(p, sizes[i]!, seeds[i]!)) {
              n = -1;
              return;
            }
            fishFree(p);
            n += 1;
          }
        });
      });
      return n;
    });
    assert(freedAll === 200, `failed verifying/freeing abandoned blocks: ${freedAll}`);

    // Part B: Adoption path - worker allocates a 128B block and exits, then another worker
    // allocates a 128B block (adopting the abandoned slab) and frees both before exiting.
    const adoptAddr = await spawnBlocking((): usize => {
      const p = fishAlloc(128);
      if (unsafe { p.isNull() }) return 0;
      fillPattern(p, 128, 88);
      const a = unsafe { p as usize };
      fishAllocThreadExit();
      return a;
    });
    assert(adoptAddr !== 0, "adoption producer failed");

    const adoptOk = await spawnBlocking((): i64 => {
      const p2 = fishAlloc(128);
      if (unsafe { p2.isNull() }) return -1;
      const p1 = unsafe { adoptAddr as MutPtr<u8> };
      if (!verifyPattern(p1, 128, 88)) return -2;
      fishFree(p1);
      fishFree(p2);
      fishAllocThreadExit();
      return 1;
    });
    assert(adoptOk === 1, `adoption consumer failed: ${adoptOk}`);

    fishAllocPurge();
    const after = fishAllocStats();
    assert(
      after.liveObjects === before.liveObjects,
      `abandonment liveObjects leak: ${after.liveObjects} vs ${before.liveObjects}`,
    );
    assert(
      after.liveBytes === before.liveBytes,
      `abandonment liveBytes leak: ${after.liveBytes} vs ${before.liveBytes}`,
    );
    assert(
      after.mappedBytes === before.mappedBytes,
      `abandonment mappedBytes leak: ${after.mappedBytes} vs ${before.mappedBytes}`,
    );
  },
  { timeout: 120_000 },
);

function readUtf8(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `failed to read ${path}: ${e.message}`);
    return "";
  }
}

test("compiler target and runtime wiring include --allocator=fish", () => {
  const repoRoot = resolve(import.meta.dir, "../..");
  const targetSrc = readUtf8(join(repoRoot, "src/target.fsh"));
  assert(
    targetSrc.includes('"fish"') && targetSrc.includes('name === "fish"'),
    "src/target.fsh must register and resolve --allocator=fish",
  );
  const preludeSrc = readUtf8(join(repoRoot, "src/runtime/prelude.c"));
  assert(
    preludeSrc.includes("FSH_ALLOC_FISH") &&
      preludeSrc.includes("fsh_fish_alloc"),
    "src/runtime/prelude.c must wire FSH_ALLOC_FISH to fsh_fish_alloc",
  );
});

test(
  "C-ABI runtime unit compiles to object and runs end-to-end in a standalone Fish program",
  () => {
    ensureOsPages();
    // Exercise the C-ABI wrappers directly as well.
    const p1 = fsh_fish_calloc(4, 32);
    assert(!unsafe { p1.isNull() }, "fsh_fish_calloc returned null");
    assert(verifyZeroed(p1, 128), "fsh_fish_calloc not zeroed");
    assert(fsh_fish_usable_size(p1) === 128, "fsh_fish_usable_size mismatch");
    fillPattern(p1, 128, 77);
    const p2 = fsh_fish_realloc(p1, 512);
    assert(!unsafe { p2.isNull() }, "fsh_fish_realloc returned null");
    assert(verifyPattern(p2, 128, 77), "fsh_fish_realloc lost data");
    fsh_fish_free(p2);
    const p3 = fsh_fish_alloc(20000);
    assert(!unsafe { p3.isNull() }, "fsh_fish_alloc(20000) returned null");
    assert(fsh_fish_usable_size(p3) >= 20000, "large usable size too small");
    fsh_fish_free(p3);
    fsh_fish_alloc_purge();

    const fishcBin = process.env["FISHC"] ?? "fishc";
    const repoRoot = resolve(import.meta.dir, "../..");
    const allocEntry = join(repoRoot, "src/runtime/fish/alloc.fsh");
    const tmpRoot = join(
      tmpdir(),
      `fish-alloc-e2e-${process.pid}-${Date.now()}`,
    );
    try {
      mkdirSync(tmpRoot, { recursive: true });
      // 1. Verify alloc.fsh compiles cleanly as a runtime-unit object (--lib --runtime-unit-obj --emit-obj).
      const objPath = join(tmpRoot, "runtime-fish-alloc.o");
      const objRes = spawnSync(fishcBin, [
        "build",
        allocEntry,
        "--lib",
        "--runtime-unit-obj",
        "--emit-obj",
        "-o",
        objPath,
      ]);
      assert(
        objRes.status === 0,
        `failed compiling alloc.fsh runtime-unit-obj:\n${new TextDecoder().decode(objRes.stderr)}`,
      );
      assert(
        existsSync(objPath) && statSync(objPath).size > 0,
        "runtime-fish-alloc.o must exist and be non-empty",
      );

      // 2. Build and run a standalone Fish program exercising the Fish allocator end-to-end.
      const progPath = join(tmpRoot, "e2e_alloc.fsh");
      const binPath = join(tmpRoot, "e2e_alloc");
      const allocCorePath = join(repoRoot, "src/runtime/fish/alloc_core.fsh");
      const rtBindingsPath = join(repoRoot, "src/std/modules/mmap.fsh");
      const relAlloc = relative(tmpRoot, allocEntry);
      const relAllocCore = relative(tmpRoot, allocCorePath);
      const relMmap = relative(tmpRoot, rtBindingsPath);
      const progSrc = [
        `import {`,
        `  fsh_fish_alloc,`,
        `  fsh_fish_calloc,`,
        `  fsh_fish_realloc,`,
        `  fsh_fish_free,`,
        `  fsh_fish_usable_size,`,
        `  fsh_fish_alloc_purge,`,
        `} from ${JSON.stringify(relAlloc)};`,
        `import { fishAllocSetPageHooks, fishAllocStats, SLAB_SIZE } from ${JSON.stringify(relAllocCore)};`,
        `import { fsh_rt_mmap_map, fsh_rt_mmap_unmap } from ${JSON.stringify(relMmap)};`,
        `declare function mmap(addr: MutPtr<u8>, length: usize, prot: i32, flags: i32, fd: i32, offset: i64): MutPtr<u8>;`,
        `declare function munmap(addr: MutPtr<u8>, length: usize): i32;`,
        `function main(): void {`,
        `  const probe = unsafe { fsh_rt_mmap_map(-1, SLAB_SIZE) };`,
        `  if (probe > 0) {`,
        `    unsafe { fsh_rt_mmap_unmap(probe, SLAB_SIZE); }`,
        `  } else {`,
        `    const flags: i32 = process.platform === "darwin" ? 0x1002 : 0x22;`,
        `    fishAllocSetPageHooks({`,
        `      map: (len: i64): i64 => {`,
        `        const p = unsafe { mmap(nullPtr<u8>(), len as usize, 3, flags, -1, 0) };`,
        `        const a = unsafe { p as usize };`,
        `        return a === 0 || (a as i64) === -1 ? -1 : (a as i64);`,
        `      },`,
        `      unmap: (at: i64, len: i64): void => {`,
        `        if (at > 0 && len > 0) unsafe { munmap((at as usize) as MutPtr<u8>, len as usize); }`,
        `      },`,
        `    });`,
        `  }`,
        `  let sum: i64 = 0;`,
        `  for (let i: i64 = 1; i <= 256; i += 1) {`,
        `    let p = fsh_fish_calloc(1, i * 16);`,
        `    unsafe { ((p as usize) as MutPtr<i64>).write(i * 7); }`,
        `    p = fsh_fish_realloc(p, i * 32);`,
        `    const v = unsafe { ((p as usize) as Ptr<i64>).read() };`,
        `    sum += v;`,
        `    const u = fsh_fish_usable_size(p);`,
        `    if (u < i * 32) process.exit(2);`,
        `    fsh_fish_free(p);`,
        `  }`,
        `  fsh_fish_alloc_purge();`,
        `  const st = fishAllocStats();`,
        `  console.log(\`ok sum=\${sum} live=\${st.liveObjects} mapped=\${st.mappedBytes}\`);`,
        `}`,
        ``,
      ].join("\n");
      writeFileSync(progPath, progSrc);

      const buildRes = spawnSync(fishcBin, [
        "build",
        progPath,
        "-o",
        binPath,
      ]);
      assert(
        buildRes.status === 0,
        `failed building e2e_alloc.fsh:\n${new TextDecoder().decode(buildRes.stderr)}`,
      );
      const runRes = spawnSync(binPath, []);
      assert(
        runRes.status === 0,
        `e2e_alloc failed (${runRes.status ?? -1}):\n${new TextDecoder().decode(runRes.stderr)}`,
      );
      const out = new TextDecoder().decode(runRes.stdout).trim();
      assert(
        out === "ok sum=230272 live=0 mapped=0",
        `unexpected e2e_alloc output: ${out}`,
      );

      // 3. End-to-end FSH_ALLOC_FISH C-runtime integration: compile a C driver with
      // -DFSH_ALLOC_FISH linking runtime-fish-alloc.o directly, exercising anonymous mmap,
      // pthread_key_create automatic thread-exit reclamation across real OS pthreads,
      // cross-thread double-free safety, and full OS unmapping.
      const cDriverPath = join(tmpRoot, "fish_alloc_c_e2e.c");
      const cBinPath = join(tmpRoot, "fish_alloc_c_e2e");
      const cDriverSrc = [
        "#include <errno.h>",
        "#include <pthread.h>",
        "#include <stdint.h>",
        "#include <stdio.h>",
        "#include <stdlib.h>",
        "#include <string.h>",
        "#include <sys/mman.h>",
        "#ifndef MAP_ANON",
        "#define MAP_ANON MAP_ANONYMOUS",
        "#endif",
        "",
        "extern void *fsh_fish_alloc(int64_t size);",
        "extern void *fsh_fish_calloc(int64_t count, int64_t size);",
        "extern void *fsh_fish_realloc(void *p, int64_t size);",
        "extern void fsh_fish_free(void *p);",
        "extern int64_t fsh_fish_usable_size(void *p);",
        "extern void fsh_fish_alloc_purge(void);",
        "extern void *fsh_fish_alloc_thread_state(void);",
        "extern void fsh_fish_alloc_thread_exit_state(void *state);",
        "",
        "static int64_t g_mapped = 0;",
        "int64_t fsh_rt_mmap_map(int64_t fd, int64_t length) {",
        "  if (fd >= 0 || length <= 0) return -EINVAL;",
        "  void *at = mmap(NULL, (size_t)length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);",
        "  if (at == MAP_FAILED) return -errno;",
        "  __atomic_fetch_add(&g_mapped, length, __ATOMIC_RELAXED);",
        "  return (int64_t)(uintptr_t)at;",
        "}",
        "void fsh_rt_mmap_unmap(int64_t at, int64_t length) {",
        "  if (at > 0 && length > 0) {",
        "    __atomic_fetch_sub(&g_mapped, length, __ATOMIC_RELAXED);",
        "    munmap((void *)(uintptr_t)at, (size_t)length);",
        "  }",
        "}",
        "void fsh_rt_panic(const char *msg) { fprintf(stderr, \"panic: %s\\n\", msg ? msg : \"\"); abort(); }",
        "void fsh_rt_panic_bounds(int64_t i, int64_t n) { fprintf(stderr, \"bounds: %lld/%lld\\n\", (long long)i, (long long)n); abort(); }",
        "void fsh_rt_constants(void (*drop)(void)) { (void)drop; }",
        "void *fsh_rt_alloc(int64_t n) { return malloc((size_t)(n > 0 ? n : 1)); }",
        "void fsh_rt_free(void *p) { free(p); }",
        "void fsh_rt_emptied(void) {}",
        "void fsh_rt_made(void *m, void (*drop)(void)) { (void)m; (void)drop; }",
        "void fsh_rt_errno_keep(void *p) { (void)p; }",
        "uint64_t fsh_rt_fn_next_id(void) { return 1; }",
        "void *fsh_rt_lock_new(void *p) { return p; }",
        "void *fsh_rt_lock_at(void *p) { return p; }",
        "void fsh_rt_unlock(void *p) { (void)p; }",
        "int32_t fsh_rt_once_begin(void *p) { (void)p; return 0; }",
        "void fsh_rt_once_end(void *p) { (void)p; }",
        "",
        "static pthread_once_t tls_once = PTHREAD_ONCE_INIT;",
        "static pthread_key_t tls_key;",
        "static _Thread_local int tls_reg = 0;",
        "static int64_t g_dtor_calls = 0;",
        "static void tls_dtor(void *arg) {",
        "  tls_reg = 0;",
        "  __atomic_fetch_add(&g_dtor_calls, 1, __ATOMIC_RELAXED);",
        "  if (arg) fsh_fish_alloc_thread_exit_state(arg);",
        "}",
        "static void tls_init(void) { pthread_key_create(&tls_key, tls_dtor); }",
        "static void *fish_malloc(int64_t n) {",
        "  if (!tls_reg) {",
        "    void *state = fsh_fish_alloc_thread_state();",
        "    if (state) {",
        "      tls_reg = 1;",
        "      pthread_once(&tls_once, tls_init);",
        "      pthread_setspecific(tls_key, state);",
        "    }",
        "  }",
        "  return fsh_fish_alloc(n);",
        "}",
        "",
        "typedef struct { void *ptrs[128]; int64_t sizes[128]; unsigned char seed; } worker_out;",
        "static void *worker_fn(void *arg) {",
        "  worker_out *out = (worker_out *)arg;",
        "  for (int i = 0; i < 128; i++) {",
        "    int64_t sz = (i == 127) ? 20000 : (16 + ((i * 29) % 512));",
        "    unsigned char *p = (unsigned char *)fish_malloc(sz);",
        "    if (!p || ((uintptr_t)p & 15) != 0) abort();",
        "    memset(p, (int)(out->seed + i), (size_t)sz);",
        "    out->ptrs[i] = p;",
        "    out->sizes[i] = sz;",
        "  }",
        "  // Exit without calling fsh_fish_alloc_thread_exit or purge manually.",
        "  return NULL;",
        "}",
        "",
        "int main(void) {",
        "  pthread_t th[4];",
        "  worker_out outs[4];",
        "  for (int t = 0; t < 4; t++) {",
        "    outs[t].seed = (unsigned char)(17 + t * 31);",
        "    if (pthread_create(&th[t], NULL, worker_fn, &outs[t]) != 0) return 1;",
        "  }",
        "  for (int t = 0; t < 4; t++) pthread_join(th[t], NULL);",
        "  if (__atomic_load_n(&g_dtor_calls, __ATOMIC_ACQUIRE) != 4) return 2;",
        "  for (int t = 0; t < 4; t++) {",
        "    for (int i = 0; i < 128; i++) {",
        "      unsigned char *p = (unsigned char *)outs[t].ptrs[i];",
        "      int64_t sz = outs[t].sizes[i];",
        "      if (fsh_fish_usable_size(p) < sz) return 3;",
        "      unsigned char want = (unsigned char)(outs[t].seed + i);",
        "      if (p[0] != want || p[sz - 1] != want) return 4;",
        "      fsh_fish_free(p);",
        "      if (i < 127) fsh_fish_free(p); // double-free on managed slab block must be a safe no-op",
        "    }",
        "  }",
        "  void *z = fsh_fish_calloc(16, 16);",
        "  if (!z) return 5;",
        "  z = fsh_fish_realloc(z, 2048);",
        "  if (!z || fsh_fish_usable_size(z) < 2048) return 6;",
        "  fsh_fish_free(z);",
        "  fsh_fish_alloc_purge();",
        "  int64_t mapped = __atomic_load_n(&g_mapped, __ATOMIC_ACQUIRE);",
        "  printf(\"c-e2e ok dtors=%lld mapped=%lld\\n\", (long long)g_dtor_calls, (long long)mapped);",
        "  return mapped == 0 ? 0 : 7;",
        "}",
        "",
      ].join("\n");
      writeFileSync(cDriverPath, cDriverSrc);

      const ccRes = spawnSync("clang", [
        "-DFSH_ALLOC_FISH",
        cDriverPath,
        objPath,
        "-lpthread",
        "-o",
        cBinPath,
      ]);
      assert(
        ccRes.status === 0,
        `clang failed linking runtime-fish-alloc.o:\n${new TextDecoder().decode(ccRes.stderr)}`,
      );
      const cRun = spawnSync(cBinPath, []);
      assert(
        cRun.status === 0,
        `fish_alloc_c_e2e failed (${cRun.status ?? -1}):\n${new TextDecoder().decode(cRun.stderr)}`,
      );
      const cOut = new TextDecoder().decode(cRun.stdout).trim();
      assert(
        cOut === "c-e2e ok dtors=4 mapped=0",
        `unexpected fish_alloc_c_e2e output: ${cOut}`,
      );
      // Verify exported thread-exit wrapper compiles cleanly in-process as well.
      fsh_fish_alloc_thread_exit();
    } catch (e) {
      assert(false, `e2e allocator test threw: ${e.message}`);
    } finally {
      try {
        rmSync(tmpRoot, { recursive: true, force: true });
      } catch (_e) {}
    }
  },
  { timeout: 120_000 },
);
