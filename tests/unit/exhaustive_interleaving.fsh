// Comprehensive unit tests for std:interleave bounded exhaustive interleaving model checker.
import {
  exploreInterleavings,
  formatTrace,
  type Model,
  replayInterleaving,
} from "../../src/std/modules/interleave.fsh";

async function lostUpdateProgram(m: Model): Promise<void> {
  const counter = m.atomic(0, "counter");

  const c1 = counter.clone();
  m.spawn("inc1", async () => {
    const v = await c1.load();
    await c1.store(v + 1);
  });

  const c2 = counter.clone();
  m.spawn("inc2", async () => {
    const v = await c2.load();
    await c2.store(v + 1);
  });

  await m.run();
  const actual = counter.peek();
  m.check(actual === 2, `lost update: expected counter === 2, got ${String(actual)}`);
}

test("1. lost-update race on non-atomic load+store is deterministically caught and replays identically", async () => {
  const res = await exploreInterleavings(lostUpdateProgram);
  assert(!res.ok, "lost-update race must be caught");
  assert(res.failure !== undefined, "failure details must be present");

  const failure = res.failure!;
  assert(
    failure.kind === "assertion",
    `expected assertion failure, got ${failure.kind}`,
  );
  assert(
    failure.message.includes("lost update"),
    `unexpected failure message: ${failure.message}`,
  );
  assert(
    failure.preemptions >= 1,
    `lost update requires at least 1 preemption, got ${String(failure.preemptions)}`,
  );
  assert(
    failure.schedule.length === 4,
    `expected 4-step schedule, got ${String(failure.schedule.length)}`,
  );
  assert(
    failure.trace.length === 4,
    `expected 4 trace steps, got ${String(failure.trace.length)}`,
  );

  // Deterministically replay the exact failing schedule and verify identical failure & trace.
  const replay = await replayInterleaving(lostUpdateProgram, failure.schedule);
  assert(!replay.ok, "replay of failing schedule must fail");
  assert(replay.failure !== undefined, "replay must return failure details");

  const rFail = replay.failure!;
  assert(rFail.kind === failure.kind, "replay failure kind must match");
  assert(rFail.message === failure.message, "replay failure message must match");
  assert(
    rFail.schedule.length === failure.schedule.length,
    "replay schedule length must match",
  );
  for (let i: usize = 0; i < failure.schedule.length; i++) {
    assert(
      rFail.schedule[i] === failure.schedule[i],
      `replay schedule differs at index ${String(i)}`,
    );
  }

  const formattedOriginal = formatTrace(failure);
  const formattedReplay = formatTrace(rFail);
  assert(
    formattedOriginal === formattedReplay,
    "formatted trace must be identical across exploration and replay",
  );
  assert(
    formattedOriginal.includes("[PREEMPT]"),
    "formatted trace must highlight preemption point",
  );
  assert(
    formattedOriginal.includes("atomic.load") &&
      formattedOriginal.includes("atomic.store"),
    "formatted trace must include operation labels",
  );

  // A known non-preemptive schedule [0, 0, 1, 1] must pass on replay.
  const goodSchedule: i64[] = [0, 0, 1, 1];
  const goodReplay = await replayInterleaving(lostUpdateProgram, goodSchedule);
  assert(goodReplay.ok, "non-preemptive schedule [0, 0, 1, 1] must pass");
  assert(goodReplay.preemptions === 0, "expected 0 preemptions for [0, 0, 1, 1]");
});

test("2a. properly locked counter with ModelLock passes every interleaving", async () => {
  const res = await exploreInterleavings(async (m) => {
    const counter = m.atomic(0, "counter");
    const mu = m.lock("mu");

    const c1 = counter.clone();
    const m1 = mu.clone();
    m.spawn("t1", async () => {
      const c1Inner = c1.clone();
      await m1.withLock(async () => {
        const v = await c1Inner.load();
        await c1Inner.store(v + 1);
      });
    });

    const c2 = counter.clone();
    const m2 = mu.clone();
    m.spawn("t2", async () => {
      const c2Inner = c2.clone();
      await m2.withLock(async () => {
        const v = await c2Inner.load();
        await c2Inner.store(v + 1);
      });
    });

    await m.run();
    m.check(
      counter.peek() === 2,
      `locked counter expected 2, got ${String(counter.peek())}`,
    );
    m.check(!mu.isLocked(), "lock must be released after all tasks finish");
  });

  assert(
    res.ok,
    res.failure !== undefined
      ? `locked counter failed:\n${formatTrace(res.failure!)}`
      : "locked counter must pass every interleaving",
  );
  assert(
    res.schedulesExplored >= 4,
    `expected multiple interleavings explored, got ${String(res.schedulesExplored)}`,
  );
});

test("2b. atomic fetchAdd, fetchSub, and compareExchange counter passes every interleaving", async () => {
  const res = await exploreInterleavings(async (m) => {
    const counter = m.atomic(0, "counter");

    const c1 = counter.clone();
    m.spawn("adder1", async () => {
      await c1.fetchAdd(2);
      await c1.fetchSub(1);
    });

    const c2 = counter.clone();
    m.spawn("cas_inc", async () => {
      while (true) {
        const cur = await c2.load();
        const cas = await c2.compareExchange(cur, cur + 1);
        if (cas.exchanged) break;
      }
    });

    await m.run();
    m.check(
      counter.peek() === 2,
      `atomic counter expected 2, got ${String(counter.peek())}`,
    );
  });

  assert(
    res.ok,
    res.failure !== undefined
      ? `atomic counter failed:\n${formatTrace(res.failure!)}`
      : "atomic counter must pass every interleaving",
  );
  assert(
    res.schedulesExplored >= 6,
    `expected >= 6 interleavings explored, got ${String(res.schedulesExplored)}`,
  );
});

async function abbaDeadlockProgram(m: Model): Promise<void> {
  const lockA = m.lock("A");
  const lockB = m.lock("B");

  const a1 = lockA.clone();
  const b1 = lockB.clone();
  m.spawn("worker_ab", async () => {
    await a1.lock();
    await b1.lock();
    await b1.unlock();
    await a1.unlock();
  });

  const a2 = lockA.clone();
  const b2 = lockB.clone();
  m.spawn("worker_ba", async () => {
    await b2.lock();
    await a2.lock();
    await a2.unlock();
    await b2.unlock();
  });

  await m.run();
}

test("3. AB/BA lock-order deadlock is deterministically caught with full trace and replays", async () => {
  const res = await exploreInterleavings(abbaDeadlockProgram);
  assert(!res.ok, "AB/BA lock-order deadlock must be caught");
  assert(res.failure !== undefined, "deadlock failure must be reported");

  const failure = res.failure!;
  assert(
    failure.kind === "deadlock",
    `expected deadlock kind, got ${failure.kind}`,
  );
  assert(
    failure.message.includes("deadlock detected") &&
      failure.message.includes("lock:A") &&
      failure.message.includes("lock:B"),
    `deadlock message should name both locks: ${failure.message}`,
  );

  const report = formatTrace(failure);
  assert(
    report.includes("worker_ab") && report.includes("worker_ba"),
    "trace report must name both deadlocked tasks",
  );
  assert(
    report.includes("lock.acquire") && report.includes("lock.wait"),
    "trace report must show lock acquire and wait steps",
  );

  const replay = await replayInterleaving(abbaDeadlockProgram, failure.schedule);
  assert(!replay.ok, "replaying AB/BA deadlock schedule must reproduce deadlock");
  assert(
    replay.failure !== undefined && replay.failure!.kind === "deadlock",
    "replay must report deadlock",
  );
  assert(
    formatTrace(replay.failure!) === report,
    "replayed deadlock trace must match original",
  );
});

test("4a. producer/consumer over bounded ModelChannel passes every interleaving", async () => {
  const res = await exploreInterleavings(async (m) => {
    const ch = m.channel<i64>(1, "jobs");
    const sum = m.atomic(0, "sum");

    const tx = ch.clone();
    m.spawn("producer", async () => {
      const ok1 = await tx.send(10);
      assert(ok1, "first send must succeed");
      const ok2 = await tx.send(20);
      assert(ok2, "second send must succeed");
      const ok3 = await tx.send(30);
      assert(ok3, "third send must succeed");
      await tx.close();
    });

    const rx = ch.clone();
    const s = sum.clone();
    m.spawn("consumer", async () => {
      while (true) {
        const item = await rx.recv();
        if (item === undefined) break;
        await s.fetchAdd(item);
      }
    });

    await m.run();
    m.check(
      sum.peek() === 60,
      `expected sum === 60, got ${String(sum.peek())}`,
    );
    m.check(ch.isClosed(), "channel must be closed");
    m.check(ch.len() === 0, "channel must be drained");
  });

  assert(
    res.ok,
    res.failure !== undefined
      ? `producer/consumer failed:\n${formatTrace(res.failure!)}`
      : "producer/consumer must pass every interleaving",
  );
  assert(
    res.schedulesExplored >= 4,
    `expected multiple channel interleavings, got ${String(res.schedulesExplored)}`,
  );
});

test("4b. producer/consumer missing close deadlock is deterministically caught", async () => {
  const res = await exploreInterleavings(async (m) => {
    const ch = m.channel<i64>(1, "jobs");

    const tx = ch.clone();
    m.spawn("producer", async () => {
      await tx.send(1);
      // Bug: forgot to call tx.close()!
    });

    const rx = ch.clone();
    m.spawn("consumer", async () => {
      while (true) {
        const item = await rx.recv();
        if (item === undefined) break;
      }
    });

    await m.run();
  });

  assert(!res.ok, "missing-close channel deadlock must be caught");
  assert(res.failure !== undefined, "failure details must be present");
  assert(
    res.failure!.kind === "deadlock",
    `expected deadlock, got ${res.failure!.kind}`,
  );
  assert(
    res.failure!.message.includes("chan.recv:jobs"),
    `deadlock message should cite blocked channel recv: ${res.failure!.message}`,
  );
});

test("4c. trySend and tryRecv work across all interleavings", async () => {
  const res = await exploreInterleavings(async (m) => {
    const ch = m.channel<i64>(1, "nb");
    const sentCount = m.atomic(0, "sent");
    const recvCount = m.atomic(0, "recv");

    const tx = ch.clone();
    const sc = sentCount.clone();
    m.spawn("sender", async () => {
      if (await tx.trySend(7)) {
        await sc.fetchAdd(1);
      }
      if (await tx.trySend(8)) {
        await sc.fetchAdd(1);
      }
    });

    const rx = ch.clone();
    const rc = recvCount.clone();
    m.spawn("receiver", async () => {
      const v = await rx.tryRecv();
      if (v !== undefined) {
        await rc.fetchAdd(1);
      }
    });

    await m.run();
    const sent = sentCount.peek();
    const recvd = recvCount.peek();
    const remaining = ch.len();
    m.check(
      sent === recvd + remaining,
      `conservation violated: sent=${String(sent)} recv=${String(recvd)} rem=${String(remaining)}`,
    );
  });

  assert(
    res.ok,
    res.failure !== undefined
      ? `trySend/tryRecv failed:\n${formatTrace(res.failure!)}`
      : "trySend/tryRecv conservation must hold in every interleaving",
  );
  assert(res.schedulesExplored >= 4, "expected >= 4 interleavings for trySend/tryRecv");
});

test("5. preemption bound bounds search space cleanly without false negatives on 1-preemption bugs", async () => {
  // With maxPreemptions = 0, no preemptive switch is allowed, so lost-update does not trigger.
  const bound0 = await exploreInterleavings(lostUpdateProgram, {
    maxPreemptions: 0,
  });
  assert(bound0.ok, "0-preemption bound should not trigger 1-preemption lost update");
  assert(
    bound0.schedulesExplored === 2,
    `expected exactly 2 non-preemptive schedules ([0,0,1,1] and [1,1,0,0]), got ${String(bound0.schedulesExplored)}`,
  );
  assert(bound0.maxPreemptionsSeen === 0, "maxPreemptionsSeen must be 0");

  // With maxPreemptions = 1, the 1-preemption lost-update bug MUST be caught.
  const bound1 = await exploreInterleavings(lostUpdateProgram, {
    maxPreemptions: 1,
  });
  assert(!bound1.ok, "1-preemption bound must catch 1-preemption lost update");
  assert(
    bound1.failure !== undefined && bound1.failure!.preemptions === 1,
    "failing schedule under bound 1 must use exactly 1 preemption",
  );

  // Compare search space growth under preemption bounds on a safe 2-task program (3 ops each).
  const safeThreeOps = async (m: Model): Promise<void> => {
    const a = m.atomic(0, "a");
    const a1 = a.clone();
    m.spawn("t1", async () => {
      await a1.fetchAdd(1);
      await a1.fetchAdd(1);
      await a1.fetchAdd(1);
    });
    const a2 = a.clone();
    m.spawn("t2", async () => {
      await a2.fetchAdd(1);
      await a2.fetchAdd(1);
      await a2.fetchAdd(1);
    });
    await m.run();
    m.check(a.peek() === 6, "expected 6");
  };

  const p0 = await exploreInterleavings(safeThreeOps, { maxPreemptions: 0 });
  const p1 = await exploreInterleavings(safeThreeOps, { maxPreemptions: 1 });
  const pAll = await exploreInterleavings(safeThreeOps);
  assert(p0.ok && p1.ok && pAll.ok, "safe atomic program must pass under all bounds");
  assert(p0.schedulesExplored === 2, `p0 expected 2 schedules, got ${String(p0.schedulesExplored)}`);
  assert(
    p1.schedulesExplored > p0.schedulesExplored &&
      p1.schedulesExplored < pAll.schedulesExplored,
    `preemption bound must strictly bound search space: p0=${String(p0.schedulesExplored)}, p1=${String(p1.schedulesExplored)}, pAll=${String(pAll.schedulesExplored)}`,
  );
  // C(6, 3) = 20 total interleavings for 3+3 ops.
  assert(
    pAll.schedulesExplored === 20,
    `expected C(6,3)=20 total interleavings, got ${String(pAll.schedulesExplored)}`,
  );

  // Optional state-hash deduplication still catches the 1-preemption lost update
  // while pruning redundant states on independent operations.
  const dedupBug = await exploreInterleavings(lostUpdateProgram, {
    maxPreemptions: 1,
    deduplicateStates: true,
  });
  assert(!dedupBug.ok, "state deduplication must not miss 1-preemption lost update");

  const independentStores = async (m: Model): Promise<void> => {
    const a = m.atomic(0, "a");
    const b = m.atomic(0, "b");
    const a1 = a.clone();
    m.spawn("t1", async () => {
      await a1.store(1);
      await a1.store(2);
      await a1.store(3);
    });
    const b1 = b.clone();
    m.spawn("t2", async () => {
      await b1.store(1);
      await b1.store(2);
      await b1.store(3);
    });
    await m.run();
    m.check(a.peek() === 3 && b.peek() === 3, "expected a===3 and b===3");
  };

  const noDedup = await exploreInterleavings(independentStores);
  const dedupSafe = await exploreInterleavings(independentStores, {
    deduplicateStates: true,
  });
  assert(noDedup.ok && dedupSafe.ok, "independent stores must pass with and without dedup");
  assert(
    noDedup.schedulesExplored === 20,
    `expected C(6,3)=20 without dedup, got ${String(noDedup.schedulesExplored)}`,
  );
  assert(
    dedupSafe.prunedBranches > 0 &&
      dedupSafe.schedulesExplored < noDedup.schedulesExplored,
    `deduplication should prune duplicate states: pruned=${String(dedupSafe.prunedBranches)}, explored=${String(dedupSafe.schedulesExplored)}`,
  );
});

test("6. stopOnFirstFailure=false finds minimal failing schedule and maxSteps catches livelock", async () => {
  const res = await exploreInterleavings(lostUpdateProgram, {
    stopOnFirstFailure: false,
  });
  assert(!res.ok, "expected failure");
  assert(
    res.failuresFound >= 2,
    `expected multiple failing schedules when stopOnFirstFailure=false, got ${String(res.failuresFound)}`,
  );
  assert(
    res.failure !== undefined && res.failure!.preemptions === 1,
    "minimal failing schedule should have 1 preemption",
  );

  // Livelock / infinite yield loop caught by maxSteps.
  const live = await exploreInterleavings(
    async (m) => {
      const flag = m.atomic(0, "flag");
      const f1 = flag.clone();
      m.spawn("spinner", async () => {
        while ((await f1.load()) === 0) {
          // spin forever
        }
      });
      await m.run();
    },
    { maxSteps: 12 },
  );
  assert(!live.ok, "infinite loop must be caught by maxSteps");
  assert(
    live.failure !== undefined && live.failure!.kind === "max_steps",
    `expected max_steps failure, got ${live.failure !== undefined ? live.failure!.kind : "none"}`,
  );
});
