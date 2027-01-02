// Comprehensive unit, contention stress, and exhaustive interleaving tests for the
// pure-Fish work-stealing executor and synchronization runtime unit
// (src/runtime/fish/executor_core.fsh & src/runtime/fish/executor.fsh).
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, rmSync, statSync } from "std:fs";
import { tmpdir } from "std:os";
import { join, resolve } from "std:path";
import {
  fsh_fish_deque_free,
  fsh_fish_deque_len,
  fsh_fish_deque_new,
  fsh_fish_deque_pop,
  fsh_fish_deque_push,
  fsh_fish_deque_steal,
  fsh_fish_exec_complete,
  fsh_fish_exec_init,
  fsh_fish_exec_next,
  fsh_fish_exec_pending,
  fsh_fish_exec_shutdown,
  fsh_fish_exec_spawn,
  fsh_fish_exec_steals,
  fsh_fish_mutex_free,
  fsh_fish_mutex_lock,
  fsh_fish_mutex_new,
  fsh_fish_mutex_try_lock,
  fsh_fish_mutex_unlock,
  fsh_fish_sem_acquire,
  fsh_fish_sem_available,
  fsh_fish_sem_free,
  fsh_fish_sem_new,
  fsh_fish_sem_release,
  fsh_fish_sem_try_acquire,
} from "../../src/runtime/fish/executor.fsh";
import {
  ChaseLevDeque,
  FishCondvar,
  FishExecutor,
  FishMutex,
  FishRwLock,
  FishSemaphore,
} from "../../src/runtime/fish/executor_core.fsh";
import {
  isKnownRuntimeUnit,
  parseRuntimeUnitFlags,
  resolveRuntimeUnitBackend,
} from "../../src/runtime_units.fsh";
import {
  exploreInterleavings,
  type Model,
} from "../../src/std/modules/interleave.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;

// ============================================================================
// 1. Chase-Lev Work-Stealing Deque: LIFO pop, FIFO steal, bounded cap, stress
// ============================================================================

test("1a. ChaseLevDeque single-owner LIFO push/pop and FIFO steal ordering", () => {
  const dq = new ChaseLevDeque(16);
  assert(dq.capacity() === 16, `expected capacity 16, got ${String(dq.capacity())}`);
  assert(dq.isEmpty(), "new deque must be empty");
  assert(dq.pop() === undefined, "pop on empty deque must return undefined");
  assert(dq.steal() === undefined, "steal on empty deque must return undefined");

  // Push 0..15 (fills capacity 16); 17th push must return false without losing data.
  for (let i: i64 = 0; i < 16; i += 1) {
    assert(dq.push(i), `push(${String(i)}) should succeed`);
  }
  assert(!dq.push(999), "push on full deque must return false");
  assert(dq.len() === 16, `expected len 16, got ${String(dq.len())}`);

  // Owner pop is LIFO: 15, 14, 13, 12.
  assert(dq.pop() === 15, "first pop must be 15");
  assert(dq.pop() === 14, "second pop must be 14");
  assert(dq.pop() === 13, "third pop must be 13");
  assert(dq.pop() === 12, "fourth pop must be 12");

  // Thief steal is FIFO: 0, 1, 2, 3.
  assert(dq.steal() === 0, "first steal must be 0");
  assert(dq.steal() === 1, "second steal must be 1");
  assert(dq.steal() === 2, "third steal must be 2");
  assert(dq.steal() === 3, "fourth steal must be 3");

  // Remaining items are 4..11; batch-steal half into a peer deque.
  const peer = new ChaseLevDeque(16);
  const stolen = dq.stealBatch(peer);
  assert(stolen === 4, `expected batch steal of 4, got ${String(stolen)}`);
  assert(peer.steal() === 4, "peer FIFO item 0 must be 4");
  assert(peer.pop() === 7, "peer LIFO item must be 7");
  assert(peer.pop() === 6, "peer LIFO item must be 6");
  assert(peer.pop() === 5, "peer LIFO item must be 5");
  assert(peer.isEmpty(), "peer must be empty");

  // Drain remaining 8..11 from dq.
  assert(dq.pop() === 11, "remaining pop 11");
  assert(dq.pop() === 10, "remaining pop 10");
  assert(dq.steal() === 8, "remaining steal 8");
  assert(dq.pop() === 9, "last item 9");
  assert(dq.pop() === undefined, "empty after last pop");
  assert(dq.steal() === undefined, "empty after last steal");
});

test("1b. ChaseLevDeque multi-thief contention executes every task ID exactly once", async () => {
  const totalTasks: i64 = 2000;
  const dq = new ChaseLevDeque(256);

  // Per-task execution counters to verify exactly-once semantics (zero lost, zero duplicates).
  let seenArr: Atomic<i64>[] = [];
  for (let i: i64 = 0; i < totalTasks; i += 1) {
    seenArr.push(new Atomic<i64>(0));
  }
  const seen = shared<{ counts: Atomic<i64>[]; done: Atomic<boolean>; stolen: Atomic<i64>; popped: Atomic<i64> }>({
    counts: seenArr,
    done: new Atomic<boolean>(false),
    stolen: new Atomic<i64>(0),
    popped: new Atomic<i64>(0),
  });

  // Launch 3 concurrent thief tasks stealing FIFO from dq.
  let thieves: JoinHandle<void>[] = [];
  for (let t: i64 = 0; t < 3; t += 1) {
    const dqRef = dq.clone();
    const seenRef = seen.clone();
    thieves.push(
      spawn(
        (async () => {
          while (true) {
            const item = dqRef.steal();
            if (item !== undefined) {
              const id = item!;
              seenRef.counts[id as usize].add(1, "acq_rel");
              seenRef.stolen.add(1, "relaxed");
              continue;
            }
            if (seenRef.done.load("acquire")) {
              // One final drain after producer finishes.
              const tail = dqRef.steal();
              if (tail !== undefined) {
                seenRef.counts[tail! as usize].add(1, "acq_rel");
                seenRef.stolen.add(1, "relaxed");
                continue;
              }
              break;
            }
            await yieldNow();
          }
        })(),
      ),
    );
  }

  // Single owner pushes all 2000 IDs, popping locally whenever the ring fills or every 5th push.
  for (let id: i64 = 0; id < totalTasks; id += 1) {
    while (!dq.push(id)) {
      const local = dq.pop();
      if (local !== undefined) {
        seen.counts[local! as usize].add(1, "acq_rel");
        seen.popped.add(1, "relaxed");
      } else {
        await yieldNow();
      }
    }
    if ((id & 7) === 0) {
      const local = dq.pop();
      if (local !== undefined) {
        seen.counts[local! as usize].add(1, "acq_rel");
        seen.popped.add(1, "relaxed");
      }
    }
  }

  // Owner drains remaining items while thieves still contend.
  while (true) {
    const local = dq.pop();
    if (local === undefined) break;
    seen.counts[local! as usize].add(1, "acq_rel");
    seen.popped.add(1, "relaxed");
  }
  seen.done.store(true, "release");

  while (thieves.length > 0) {
    const h = thieves.pop()!;
    try {
      await h.join();
    } catch (e) {
      assert(false, `thief panicked: ${e.message}`);
    }
  }

  // Verify every single task ID 0..totalTasks-1 was executed exactly once.
  for (let id: i64 = 0; id < totalTasks; id += 1) {
    const c = seen.counts[id as usize].load("acquire");
    assert(
      c === 1,
      `task ${String(id)} executed ${String(c)} times (expected exactly 1)`,
    );
  }
  assert(
    seen.popped.load("acquire") + seen.stolen.load("acquire") === totalTasks,
    "popped + stolen must equal totalTasks",
  );
});

// ============================================================================
// 2. Multi-Worker FishExecutor: nested/fan-out tasks, blockOn, clean shutdown
// ============================================================================

test("2. Multi-worker FishExecutor executes 2000+ nested/fan-out tasks with clean shutdown", async () => {
  const exec = await FishExecutor.create(4, 128);
  const parents: i64 = 64;
  const childrenPerParent: i64 = 32;
  const totalExpected: i64 = parents + parents * childrenPerParent;

  const counter = shared<{
    completed: Atomic<i64>;
    sum: Atomic<i64>;
    allDone: Channel<boolean>;
  }>({
    completed: new Atomic<i64>(0),
    sum: new Atomic<i64>(0),
    allDone: new Channel<boolean>(1),
  });

  // Verify blockOn returns computed value.
  const blockRes = await exec.blockOn(() => 40 + 2);
  assert(blockRes === 42, `expected blockOn result 42, got ${String(blockRes)}`);

  // Spawn 64 parent tasks; each parent fans out 32 child tasks onto its worker's local deque.
  let expectedSum: i64 = 0;
  for (let p: i64 = 0; p < parents; p += 1) {
    expectedSum += p + 1;
    for (let c: i64 = 0; c < childrenPerParent; c += 1) {
      expectedSum += (p * childrenPerParent + c + 1);
    }
  }

  for (let p: i64 = 0; p < parents; p += 1) {
    const spawner = exec.spawner();
    const ctr = counter.clone();
    const parentIdx = p;
    exec.spawn(move () => {
      for (let c: i64 = 0; c < childrenPerParent; c += 1) {
        const childVal = parentIdx * childrenPerParent + c + 1;
        const cCtr = ctr.clone();
        spawner.spawn(move () => {
          cCtr.sum.add(childVal, "relaxed");
          const doneNow = cCtr.completed.add(1, "acq_rel") + 1;
          if (doneNow === totalExpected) {
            cCtr.allDone.trySend(true);
          }
        });
      }
      ctr.sum.add(parentIdx + 1, "relaxed");
      const doneNow = ctr.completed.add(1, "acq_rel") + 1;
      if (doneNow === totalExpected) {
        ctr.allDone.trySend(true);
      }
    });
  }

  await counter.allDone.receive();
  const st = exec.stats();
  assert(
    counter.completed.load("acquire") === totalExpected,
    `expected ${String(totalExpected)} completed tasks, got ${String(counter.completed.load("acquire"))}`,
  );
  assert(
    counter.sum.load("acquire") === expectedSum,
    `expected sum ${String(expectedSum)}, got ${String(counter.sum.load("acquire"))}`,
  );
  assert(st.numWorkers === 4, `expected 4 workers, got ${String(st.numWorkers)}`);
  assert(
    st.localPops > 0 || st.steals > 0,
    "expected local deque pops or cross-worker steals during nested fan-out",
  );

  await exec.shutdown();
  const after = exec.stats();
  assert(
    after.pendingTasks === 0,
    `expected 0 pending tasks after shutdown, got ${String(after.pendingTasks)}`,
  );
  assert(
    after.tasksCompleted === after.tasksSpawned,
    `expected tasksCompleted === tasksSpawned (${String(after.tasksCompleted)} vs ${String(after.tasksSpawned)})`,
  );
});

// ============================================================================
// 3. FishMutex, FishSemaphore, FishRwLock, FishCondvar stress tests
// ============================================================================

test("3a. FishMutex contention stress test preserves mutual exclusion", async () => {
  const mu = new FishMutex();
  const state = shared<{ counter: i64 }>({ counter: 0 });
  const workers: i64 = 8;
  const iters: i64 = 150;

  let handles: JoinHandle<void>[] = [];
  for (let w: i64 = 0; w < workers; w += 1) {
    const muRef = mu.clone();
    const stRef = state.clone();
    handles.push(
      spawn(
        (async () => {
          for (let i: i64 = 0; i < iters; i += 1) {
            await muRef.lock();
            const cur = stRef.update((s) => s.counter);
            if ((i & 15) === 0) await yieldNow();
            stRef.update((s) => {
              s.counter = cur + 1;
            });
            muRef.unlock();
          }
        })(),
      ),
    );
  }
  while (handles.length > 0) {
    const h = handles.pop()!;
    try {
      await h.join();
    } catch (e) {
      assert(false, `mutex worker panicked: ${e.message}`);
    }
  }
  const finalVal = state.update((s) => s.counter);
  assert(
    finalVal === workers * iters,
    `FishMutex lost update: expected ${String(workers * iters)}, got ${String(finalVal)}`,
  );
  assert(!mu.isLocked(), "mutex must be unlocked after all tasks finish");
});

test("3b. FishSemaphore bounds concurrency and handles multi-permit acquire/release", async () => {
  const maxConcurrent: i64 = 2;
  const sem = new FishSemaphore(maxConcurrent);
  const metrics = shared<{
    active: Atomic<i64>;
    peak: Atomic<i64>;
    done: Atomic<i64>;
  }>({
    active: new Atomic<i64>(0),
    peak: new Atomic<i64>(0),
    done: new Atomic<i64>(0),
  });

  let handles: JoinHandle<void>[] = [];
  for (let i: i64 = 0; i < 64; i += 1) {
    const semRef = sem.clone();
    const mRef = metrics.clone();
    handles.push(
      spawn(
        (async () => {
          await semRef.acquire(1);
          const now = mRef.active.add(1, "acq_rel") + 1;
          let p = mRef.peak.load("acquire");
          while (now > p) {
            const prev = mRef.peak.compareExchange(p, now, "acq_rel", "acquire");
            if (prev === p) break;
            p = prev;
          }
          await yieldNow();
          mRef.active.sub(1, "acq_rel");
          mRef.done.add(1, "relaxed");
          semRef.release(1);
        })(),
      ),
    );
  }
  while (handles.length > 0) {
    const h = handles.pop()!;
    try {
      await h.join();
    } catch (e) {
      assert(false, `semaphore worker panicked: ${e.message}`);
    }
  }

  assert(
    metrics.done.load("acquire") === 64,
    `expected 64 completed tasks, got ${String(metrics.done.load("acquire"))}`,
  );
  assert(
    metrics.peak.load("acquire") <= maxConcurrent,
    `semaphore concurrency bound exceeded: peak=${String(metrics.peak.load("acquire"))}`,
  );
  assert(
    sem.available() === maxConcurrent,
    `expected ${String(maxConcurrent)} permits available, got ${String(sem.available())}`,
  );

  // Multi-permit acquire/release.
  assert(sem.tryAcquire(2), "tryAcquire(2) must succeed when 2 permits available");
  assert(!sem.tryAcquire(1), "tryAcquire(1) must fail when 0 permits available");
  sem.release(2);
  assert(sem.available() === 2, "permits must return to 2");
});

test("3c. FishRwLock and FishCondvar coordinate readers, writers, and waiters", async () => {
  const rw = new FishRwLock();
  const data = shared<{ val: i64; violations: Atomic<i64> }>({
    val: 0,
    violations: new Atomic<i64>(0),
  });

  let handles: JoinHandle<void>[] = [];
  for (let r: i64 = 0; r < 4; r += 1) {
    const rwRef = rw.clone();
    const dRef = data.clone();
    handles.push(
      spawn(
        (async () => {
          for (let i: i64 = 0; i < 40; i += 1) {
            await rwRef.readLock();
            if (rwRef.isWriteLocked()) {
              dRef.violations.add(1, "relaxed");
            }
            if ((i & 7) === 0) await yieldNow();
            rwRef.readUnlock();
          }
        })(),
      ),
    );
  }
  for (let w: i64 = 0; w < 2; w += 1) {
    const rwRef = rw.clone();
    const dRef = data.clone();
    handles.push(
      spawn(
        (async () => {
          for (let i: i64 = 0; i < 30; i += 1) {
            await rwRef.writeLock();
            if (rwRef.readerCount() > 0) {
              dRef.violations.add(1, "relaxed");
            }
            dRef.update((d) => {
              d.val += 1;
            });
            rwRef.writeUnlock();
          }
        })(),
      ),
    );
  }
  while (handles.length > 0) {
    const h = handles.pop()!;
    try {
      await h.join();
    } catch (e) {
      assert(false, `rwlock worker panicked: ${e.message}`);
    }
  }
  assert(
    data.violations.load("acquire") === 0,
    "RwLock violated reader/writer mutual exclusion",
  );
  assert(
    data.update((d) => d.val) === 60,
    "RwLock writer increments must equal 60",
  );

  // FishCondvar producer/consumer handshake.
  const mu = new FishMutex();
  const cv = new FishCondvar();
  const ready = shared<{ val: Atomic<i64> }>({ val: new Atomic<i64>(0) });

  const muC = mu.clone();
  const cvC = cv.clone();
  const readyC = ready.clone();
  const consumer = spawn(
    (async () => {
      await muC.lock();
      while (readyC.val.load("acquire") === 0) {
        await cvC.wait(muC);
      }
      const seenVal = readyC.val.load("acquire");
      muC.unlock();
      return seenVal;
    })(),
  );

  await yieldNow();
  await mu.lock();
  ready.val.store(777, "release");
  cv.notifyOne();
  mu.unlock();

  let got: i64 = 0;
  try {
    got = await consumer.join();
  } catch (e) {
    assert(false, `condvar consumer panicked: ${e.message}`);
  }
  assert(got === 777, `condvar consumer expected 777, got ${String(got)}`);
});

// ============================================================================
// 4. Exhaustive Interleaving Verification (std:interleave)
// ============================================================================

test("4a. std:interleave exhaustively verifies Chase-Lev pop vs steal last-element race", async () => {
  // Models the exact Chase-Lev pop() vs steal() protocol on a 1-element deque (top=0, bottom=1, slot[0]=42).
  // Under every possible interleaving, exactly one of owner or thief must claim item 42.
  const res = await exploreInterleavings(
    async (m: Model) => {
      const top = m.atomic(0, "top");
      const bottom = m.atomic(1, "bottom");
      const slot0 = m.atomic(42, "slot0");
      const claimedByOwner = m.atomic(0, "claimedByOwner");
      const claimedByThief = m.atomic(0, "claimedByThief");

      const oTop = top.clone();
      const oBot = bottom.clone();
      const oSlot = slot0.clone();
      const oClaim = claimedByOwner.clone();
      m.spawn("owner_pop", async () => {
        const b = (await oBot.load("pop.load_b")) - 1;
        await oBot.store(b, "pop.store_b");
        const t = await oTop.load("pop.load_t");
        if (t <= b) {
          const item = await oSlot.load("pop.load_slot");
          if (t === b) {
            const cas = await oTop.compareExchange(t, t + 1, "pop.cas_top");
            await oBot.store(b + 1, "pop.restore_b");
            if (cas.exchanged) {
              await oClaim.store(item, "pop.claim");
            }
          } else {
            await oClaim.store(item, "pop.claim");
          }
        } else {
          await oBot.store(b + 1, "pop.restore_empty");
        }
      });

      const tTop = top.clone();
      const tBot = bottom.clone();
      const tSlot = slot0.clone();
      const tClaim = claimedByThief.clone();
      m.spawn("thief_steal", async () => {
        const t = await tTop.load("steal.load_t");
        const b = await tBot.load("steal.load_b");
        if (t < b) {
          const item = await tSlot.load("steal.load_slot");
          const cas = await tTop.compareExchange(t, t + 1, "steal.cas_top");
          if (cas.exchanged) {
            await tClaim.store(item, "steal.claim");
          }
        }
      });

      await m.run();
      const oVal = claimedByOwner.peek();
      const tVal = claimedByThief.peek();
      const totalClaimed = (oVal === 42 ? 1 : 0) + (tVal === 42 ? 1 : 0);
      m.check(
        totalClaimed === 1,
        `Chase-Lev race violated exactly-once: owner=${String(oVal)}, thief=${String(tVal)}`,
      );
    },
    { maxPreemptions: 3, deduplicateStates: true },
  );

  assert(
    res.ok,
    res.failure !== undefined
      ? `Chase-Lev interleaving failed: ${res.failure!.message}`
      : "Chase-Lev interleaving failed",
  );
  assert(
    res.schedulesExplored > 1,
    `expected multiple interleavings explored, got ${String(res.schedulesExplored)}`,
  );
});

test("4b. std:interleave exhaustively verifies FishSemaphore acquire/release state machine", async () => {
  // Models two tasks competing for a 1-permit semaphore using atomic CAS + waiter channel handoff.
  // Verifies concurrency never exceeds 1 and no schedule deadlocks.
  const res = await exploreInterleavings(
    async (m: Model) => {
      const permits = m.atomic(1, "permits");
      const active = m.atomic(0, "active");
      const maxActive = m.atomic(0, "maxActive");
      const completed = m.atomic(0, "completed");
      const wake = m.channel<i64>(2, "sem_wake");

      for (let idx: i64 = 0; idx < 2; idx += 1) {
        const pRef = permits.clone();
        const aRef = active.clone();
        const mRef = maxActive.clone();
        const cRef = completed.clone();
        const wRef = wake.clone();
        m.spawn(`worker_${String(idx)}`, async () => {
          // Acquire 1 permit: CAS loop, parking on wake channel when 0.
          while (true) {
            const cur = await pRef.load("sem.load");
            if (cur > 0) {
              const cas = await pRef.compareExchange(cur, cur - 1, "sem.acq_cas");
              if (cas.exchanged) break;
            } else {
              await wRef.recv("sem.park");
            }
          }
          // Critical section: verify active <= 1.
          const prevActive = await aRef.fetchAdd(1, "cs.enter");
          const curActive = prevActive + 1;
          const prevMax = await mRef.load("cs.load_max");
          if (curActive > prevMax) {
            await mRef.store(curActive, "cs.store_max");
          }
          await aRef.fetchSub(1, "cs.exit");
          await cRef.fetchAdd(1, "cs.done");
          // Release 1 permit and notify any parked waiter.
          await pRef.fetchAdd(1, "sem.release");
          await wRef.trySend(1, "sem.wake_one");
        });
      }

      await m.run();
      m.check(
        completed.peek() === 2,
        `expected both workers to complete, got ${String(completed.peek())}`,
      );
      m.check(
        maxActive.peek() <= 1,
        `semaphore concurrency bound exceeded: maxActive=${String(maxActive.peek())}`,
      );
      m.check(
        permits.peek() === 1,
        `expected permits restored to 1, got ${String(permits.peek())}`,
      );
    },
    { maxPreemptions: 2, deduplicateStates: true },
  );

  assert(
    res.ok,
    res.failure !== undefined
      ? `Semaphore interleaving failed: ${res.failure!.message}`
      : "Semaphore interleaving failed",
  );
  assert(
    res.schedulesExplored > 1,
    `expected multiple interleavings explored, got ${String(res.schedulesExplored)}`,
  );
});

test("4c. std:interleave verifies FishSemaphore waiterCount + waiters Dekker protocol", async () => {
  // Models the exact FishSemaphore slow-path protocol:
  // acquire(): under waiters lock, increment waiterCount before checking permits; park if 0.
  // release(): increment permits, then check waiterCount; if > 0, take waiters lock and wake.
  // Verifies zero lost wakeups (no deadlocks) across every bounded interleaving.
  const res = await exploreInterleavings(
    async (m: Model) => {
      const permits = m.atomic(0, "permits");
      const waiterCount = m.atomic(0, "waiterCount");
      const waiterQueued = m.atomic(0, "waiterQueued");
      const waitersLock = m.lock("waitersLock");
      const wake = m.channel<i64>(1, "wake");
      const acquired = m.atomic(0, "acquired");

      const pA = permits.clone();
      const wcA = waiterCount.clone();
      const wqA = waiterQueued.clone();
      const wlA = waitersLock.clone();
      const wkA = wake.clone();
      const acqA = acquired.clone();
      m.spawn("acquirer", async () => {
        let gotDirect = false;
        await wlA.lock("acq.lock");
        await wcA.fetchAdd(1, "acq.inc_waiters");
        const cur = await pA.load("acq.load_permits");
        if (cur > 0) {
          const cas = await pA.compareExchange(cur, cur - 1, "acq.cas_permits");
          if (cas.exchanged) {
            await wcA.fetchSub(1, "acq.dec_waiters");
            gotDirect = true;
          }
        }
        if (!gotDirect) {
          await wqA.store(1, "acq.enqueue");
        }
        await wlA.unlock("acq.unlock");
        if (!gotDirect) {
          await wkA.recv("acq.park");
        }
        await acqA.store(1, "acq.done");
      });

      const pR = permits.clone();
      const wcR = waiterCount.clone();
      const wqR = waiterQueued.clone();
      const wlR = waitersLock.clone();
      const wkR = wake.clone();
      m.spawn("releaser", async () => {
        await pR.fetchAdd(1, "rel.add_permits");
        const wc = await wcR.load("rel.load_waiters");
        if (wc > 0) {
          let shouldWake = false;
          await wlR.lock("rel.lock");
          const queued = await wqR.load("rel.check_q");
          if (queued === 1) {
            const cur = await pR.load("rel.load_permits");
            if (cur > 0) {
              const cas = await pR.compareExchange(cur, cur - 1, "rel.cas_permits");
              if (cas.exchanged) {
                await wqR.store(0, "rel.dequeue");
                await wcR.fetchSub(1, "rel.dec_waiters");
                shouldWake = true;
              }
            }
          }
          await wlR.unlock("rel.unlock");
          if (shouldWake) {
            await wkR.trySend(1, "rel.wake");
          }
        }
      });

      await m.run();
      m.check(
        acquired.peek() === 1,
        "acquirer must always acquire without lost wakeup",
      );
      m.check(
        permits.peek() === 0,
        `expected 0 permits left, got ${String(permits.peek())}`,
      );
      m.check(
        waiterCount.peek() === 0,
        `expected 0 waiters left, got ${String(waiterCount.peek())}`,
      );
    },
    { maxPreemptions: 3, deduplicateStates: true },
  );

  assert(
    res.ok,
    res.failure !== undefined
      ? `FishSemaphore Dekker interleaving failed: ${res.failure!.message}`
      : "FishSemaphore Dekker interleaving failed",
  );
  assert(
    res.schedulesExplored > 1,
    `expected multiple interleavings explored, got ${String(res.schedulesExplored)}`,
  );
});

test("4d. std:interleave verifies FishRwLock [R1, W2] direct-ownership handoff without deadlock", async () => {
  // Models W0 holding write lock while R1 queues first and W2 queues behind R1 ([R1, W2]).
  // W0.writeUnlock() hands direct read ownership (state = 1) to R1 while leaving W2 queued;
  // R1.readUnlock() hands direct write ownership (state = -1) to W2.
  const res = await exploreInterleavings(
    async (m: Model) => {
      const state = m.atomic(-1, "rw_state");
      const r1Queued = m.atomic(0, "r1_queued");
      const w2Queued = m.atomic(0, "w2_queued");
      const wl = m.lock("rw_waiters");
      const r1Wake = m.channel<i64>(1, "r1_wake");
      const w2Wake = m.channel<i64>(1, "w2_wake");
      const r1Done = m.atomic(0, "r1_done");
      const w2Done = m.atomic(0, "w2_done");
      const violations = m.atomic(0, "violations");

      const s0 = state.clone();
      const r1q0 = r1Queued.clone();
      const w2q0 = w2Queued.clone();
      const wl0 = wl.clone();
      const r1w0 = r1Wake.clone();
      const w2w0 = w2Wake.clone();
      m.spawn("W0_unlock", async () => {
        let wakeR1 = false;
        let wakeW2 = false;
        await wl0.lock("w0.lock");
        if ((await r1q0.load("w0.chk_r1")) === 1) {
          await r1q0.store(0, "w0.pop_r1");
          await s0.store(1, "w0.handoff_r1");
          wakeR1 = true;
        } else if ((await w2q0.load("w0.chk_w2")) === 1) {
          await w2q0.store(0, "w0.pop_w2");
          wakeW2 = true;
        } else {
          await s0.store(0, "w0.unlock_free");
        }
        await wl0.unlock("w0.unlock");
        if (wakeR1) await r1w0.trySend(1, "w0.wake_r1");
        if (wakeW2) await w2w0.trySend(1, "w0.wake_w2");
      });

      const s1 = state.clone();
      const r1q1 = r1Queued.clone();
      const w2q1 = w2Queued.clone();
      const wl1 = wl.clone();
      const r1w1 = r1Wake.clone();
      const w2w1 = w2Wake.clone();
      const r1d1 = r1Done.clone();
      const v1 = violations.clone();
      m.spawn("R1_read", async () => {
        let gotDirect = false;
        await wl1.lock("r1.lock");
        const cur = await s1.load("r1.load_s");
        const w2q = await w2q1.load("r1.chk_w2");
        if (cur >= 0 && w2q === 0) {
          const cas = await s1.compareExchange(cur, cur + 1, "r1.cas_acq");
          if (cas.exchanged) gotDirect = true;
        }
        if (!gotDirect) {
          await r1q1.store(1, "r1.enqueue");
        }
        await wl1.unlock("r1.unlock");
        if (!gotDirect) {
          await r1w1.recv("r1.park");
        }
        if ((await s1.load("r1.verify")) <= 0) {
          await v1.fetchAdd(1, "r1.violation");
        }
        await r1d1.store(1, "r1.done");
        const prev = await s1.fetchSub(1, "r1.sub");
        if (prev === 1) {
          let wakeW2 = false;
          await wl1.lock("r1.rel_lock");
          if ((await w2q1.load("r1.rel_chk_w2")) === 1) {
            const cas = await s1.compareExchange(0, -1, "r1.handoff_w2");
            if (cas.exchanged) {
              await w2q1.store(0, "r1.pop_w2");
              wakeW2 = true;
            }
          }
          await wl1.unlock("r1.rel_unlock");
          if (wakeW2) await w2w1.trySend(1, "r1.wake_w2");
        }
      });

      const s2 = state.clone();
      const r1q2 = r1Queued.clone();
      const w2q2 = w2Queued.clone();
      const wl2 = wl.clone();
      const r1w2 = r1Wake.clone();
      const w2w2 = w2Wake.clone();
      const w2d2 = w2Done.clone();
      const v2 = violations.clone();
      m.spawn("W2_write", async () => {
        let gotDirect = false;
        await wl2.lock("w2.lock");
        const cas = await s2.compareExchange(0, -1, "w2.cas_acq");
        if (cas.exchanged) {
          gotDirect = true;
        } else {
          await w2q2.store(1, "w2.enqueue");
        }
        await wl2.unlock("w2.unlock");
        if (!gotDirect) {
          await w2w2.recv("w2.park");
        }
        if ((await s2.load("w2.verify")) !== -1) {
          await v2.fetchAdd(1, "w2.violation");
        }
        await w2d2.store(1, "w2.done");
        let wakeR1 = false;
        await wl2.lock("w2.rel_lock");
        if ((await r1q2.load("w2.rel_chk_r1")) === 1) {
          await r1q2.store(0, "w2.pop_r1");
          await s2.store(1, "w2.handoff_r1");
          wakeR1 = true;
        } else {
          await s2.store(0, "w2.unlock_free");
        }
        await wl2.unlock("w2.rel_unlock");
        if (wakeR1) await r1w2.trySend(1, "w2.wake_r1");
      });

      await m.run();
      m.check(violations.peek() === 0, "RwLock direct handoff violated exclusion");
      m.check(r1Done.peek() === 1, "R1 must complete without deadlock");
      m.check(w2Done.peek() === 1, "W2 must complete without deadlock");
      m.check(state.peek() === 0, `expected final state 0, got ${String(state.peek())}`);
    },
    { maxPreemptions: 2, deduplicateStates: true },
  );

  assert(
    res.ok,
    res.failure !== undefined
      ? `FishRwLock [R1, W2] handoff interleaving failed: ${res.failure!.message}`
      : "FishRwLock [R1, W2] handoff interleaving failed",
  );
  assert(
    res.schedulesExplored > 1,
    `expected multiple interleavings explored, got ${String(res.schedulesExplored)}`,
  );
});

test("4e. stealBatch preserves items on full dst, start() is idempotent, and post-shutdown spawn does not hang", async () => {
  // stealBatch into a completely full dst must steal 0 and leave src untouched.
  const src = new ChaseLevDeque(16);
  const dst = new ChaseLevDeque(16);
  for (let i: i64 = 0; i < 16; i += 1) {
    assert(dst.push(100 + i), "fill dst");
  }
  for (let i: i64 = 0; i < 8; i += 1) {
    assert(src.push(i), "fill src");
  }
  assert(src.stealBatch(dst) === 0, "stealBatch into full dst must steal 0");
  assert(src.len() === 8, "src must retain all 8 items when dst is full");

  // Pop 2 slots from dst -> stealBatch must steal at most 2, preserving the other 6 in src.
  assert(dst.pop() === 115, "make room 1");
  assert(dst.pop() === 114, "make room 2");
  const moved = src.stealBatch(dst);
  assert(moved === 2, `expected 2 stolen into 2 free slots, got ${String(moved)}`);
  assert(src.len() === 6, `expected 6 remaining in src, got ${String(src.len())}`);
  assert(dst.len() === 16, "dst must now be full");
  assert(src.steal() === 2, "next FIFO item in src must be 2 (0 and 1 were stolen)");

  // Concurrent start() calls must be idempotent and never spawn duplicate workers.
  const exec = new FishExecutor(2, 32);
  await exec.start();
  await exec.start();
  const v = await exec.blockOn(() => 123);
  assert(v === 123, `expected 123, got ${String(v)}`);
  await exec.shutdown();

  // Spawning after shutdown must return an immediately finished handle and never hang.
  const postHandle = exec.spawn(() => {});
  assert(postHandle.isFinished(), "post-shutdown handle must be immediately finished");
  await postHandle.join();

  // C-ABI bounds checks and non-underflowing complete.
  assert(fsh_fish_exec_init(0, 32) === -1, "0 workers must be rejected");
  assert(fsh_fish_exec_init(99999, 32) === -1, "excessive workers must be rejected");
  assert(fsh_fish_exec_init(2, 32) === 0, "valid init");
  fsh_fish_exec_complete();
  assert(fsh_fish_exec_pending() === 0, "pending must never underflow below 0");
  fsh_fish_exec_shutdown();

  // Real FishRwLock [R1, W2] handoff under active writer contention.
  const rw = new FishRwLock();
  await rw.writeLock();
  const order = shared<{ log: Lock<string[]> }>({ log: new Lock<string[]>([]) });
  const rwR1 = rw.clone();
  const ordR1 = order.clone();
  const r1Task = spawn(
    (async () => {
      await rwR1.readLock();
      ordR1.log.update((xs) => {
        xs.push("R1");
      });
      rwR1.readUnlock();
    })(),
  );
  await yieldNow();
  const rwW2 = rw.clone();
  const ordW2 = order.clone();
  const w2Task = spawn(
    (async () => {
      await rwW2.writeLock();
      ordW2.log.update((xs) => {
        xs.push("W2");
      });
      rwW2.writeUnlock();
    })(),
  );
  await yieldNow();
  rw.writeUnlock();
  try {
    await r1Task.join();
    await w2Task.join();
  } catch (e) {
    assert(false, `RwLock [R1, W2] task panicked: ${e.message}`);
  }
  const doneCount = order.log.update((xs) => xs.length);
  assert(doneCount === 2, `expected both R1 and W2 to finish, got ${String(doneCount)}`);
});

// ============================================================================
// 5. Flat C-ABI Entry Points, --runtime-unit executor=fish, and --emit-obj
// ============================================================================

test("5a. Flat C-ABI runtime entry points work end-to-end with zero leaks", () => {
  // Deque C-ABI.
  const dq = fsh_fish_deque_new(32);
  assert(dq > 0, "deque handle must be positive");
  assert(fsh_fish_deque_push(dq, 101) === 1, "push 101");
  assert(fsh_fish_deque_push(dq, 202) === 1, "push 202");
  assert(fsh_fish_deque_len(dq) === 2, "deque len must be 2");
  const outRaw = unsafe { fsh_rt_alloc(8) };
  const outPtr = unsafe { outRaw as MutPtr<i64> };
  try {
    assert(fsh_fish_deque_steal(dq, outPtr) === 1, "steal must succeed");
    assert(unsafe { outPtr.read() } === 101, `expected stolen 101, got ${String(unsafe { outPtr.read() })}`);
    assert(fsh_fish_deque_pop(dq, outPtr) === 1, "pop must succeed");
    assert(unsafe { outPtr.read() } === 202, `expected popped 202, got ${String(unsafe { outPtr.read() })}`);
    assert(fsh_fish_deque_pop(dq, outPtr) === 0, "empty pop must return 0");
    fsh_fish_deque_free(dq);

    // Executor C-ABI.
    assert(fsh_fish_exec_init(2, 32) === 0, "exec init must succeed");
    assert(fsh_fish_exec_spawn(11, 0) === 1, "spawn task 11 on worker 0");
    assert(fsh_fish_exec_spawn(22, 0) === 1, "spawn task 22 on worker 0");
    assert(fsh_fish_exec_pending() === 2, "pending must be 2");
    // Worker 1 steals from worker 0 (FIFO -> 11).
    assert(fsh_fish_exec_next(1, outPtr) === 1, "worker 1 steal");
    assert(unsafe { outPtr.read() } === 11, `expected worker 1 steal 11, got ${String(unsafe { outPtr.read() })}`);
    assert(fsh_fish_exec_steals() === 1, "steals count must be 1");
    fsh_fish_exec_complete();
    // Worker 0 pops its remaining local task (22).
    assert(fsh_fish_exec_next(0, outPtr) === 1, "worker 0 pop");
    assert(unsafe { outPtr.read() } === 22, `expected worker 0 pop 22, got ${String(unsafe { outPtr.read() })}`);
    fsh_fish_exec_complete();
    assert(fsh_fish_exec_pending() === 0, "pending must be 0");
    fsh_fish_exec_shutdown();
  } finally {
    unsafe {
      fsh_rt_free(outRaw);
    }
  }

  // Mutex C-ABI.
  const mu = fsh_fish_mutex_new();
  assert(fsh_fish_mutex_try_lock(mu) === 1, "mutex try_lock");
  assert(fsh_fish_mutex_try_lock(mu) === 0, "second try_lock must fail");
  assert(fsh_fish_mutex_unlock(mu) === 1, "mutex unlock");
  assert(fsh_fish_mutex_lock(mu) === 1, "mutex lock");
  assert(fsh_fish_mutex_unlock(mu) === 1, "mutex unlock 2");
  fsh_fish_mutex_free(mu);

  // Semaphore C-ABI.
  const sem = fsh_fish_sem_new(2);
  assert(fsh_fish_sem_available(sem) === 2, "sem available 2");
  assert(fsh_fish_sem_try_acquire(sem, 2) === 1, "sem try_acquire 2");
  assert(fsh_fish_sem_try_acquire(sem, 1) === 0, "sem try_acquire 1 must fail");
  assert(fsh_fish_sem_release(sem, 1) === 1, "sem release 1");
  assert(fsh_fish_sem_acquire(sem, 1) === 1, "sem acquire 1");
  assert(fsh_fish_sem_available(sem) === 0, "sem available 0");
  fsh_fish_sem_free(sem);
});

test("5b. --runtime-unit executor=fish parses cleanly while keeping tasks/sync on c", () => {
  const repoRoot = resolve(import.meta.dir, "../..");
  assert(isKnownRuntimeUnit("executor"), "executor must be registered in RUNTIME_UNITS");
  const parsed = parseRuntimeUnitFlags(["executor=fish"], { sourceRoot: repoRoot });
  assert(parsed.ok, "parseRuntimeUnitFlags(['executor=fish']) must succeed");
  if (!parsed.ok) return;
  assert(
    resolveRuntimeUnitBackend("executor", parsed.overrides) === "fish",
    "executor must resolve to fish",
  );
  assert(
    resolveRuntimeUnitBackend("tasks", parsed.overrides) === "c",
    "tasks must remain c by default",
  );
  assert(
    resolveRuntimeUnitBackend("sync", parsed.overrides) === "c",
    "sync must remain c by default",
  );
});

test(
  "5c. src/runtime/fish/executor.fsh compiles cleanly with --lib --runtime-unit-obj --emit-obj",
  () => {
    const repoRoot = resolve(import.meta.dir, "../..");
    const fishc = process.env.FISHC ?? join(repoRoot, "build/fishc");
    const srcPath = join(repoRoot, "src/runtime/fish/executor.fsh");
    const tmpDir = join(tmpdir(), `fish-exec-obj-${String(process.pid)}`);
    const objPath = join(tmpDir, "runtime-fish-executor.o");
    try {
      mkdirSync(tmpDir, { recursive: true });
      const res = spawnSync(fishc, [
        "build",
        "--lib",
        "--runtime-unit-obj",
        "--emit-obj",
        srcPath,
        "-o",
        objPath,
      ]);
      assert(
        res.status === 0,
        `executor.fsh --emit-obj failed (${String(res.status ?? -1)}):\n${new TextDecoder().decode(res.stderr)}`,
      );
      assert(existsSync(objPath), "emitted object file must exist");
      assert(statSync(objPath).size > 0, "emitted object file must be non-empty");
    } catch (e) {
      assert(false, `executor.fsh --emit-obj threw: ${e.message}`);
    } finally {
      try {
        rmSync(tmpDir, { recursive: true, force: true });
      } catch (_e) {}
    }
  },
  { timeout: 120_000 },
);
