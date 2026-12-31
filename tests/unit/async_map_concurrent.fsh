// Unit tests for std:async's mapConcurrent: ordering, concurrency cap, edge cases, and
// cancellation on first error.
import { mapConcurrent } from "std:async";

class WorkError extends Error {
  item: i64;
  constructor(item: i64, message: string) {
    super(message);
    this.name = "WorkError";
    this.item = item;
  }
}

test("mapConcurrent preserves input order when later items finish faster", async () => {
  const out = await mapConcurrent([1, 2, 3, 4, 5, 6], 3, async (x: i64) => {
    await sleep((7 - x) * 10);
    return `item-${x}`;
  });
  assert(
    out.join(",") === "item-1,item-2,item-3,item-4,item-5,item-6",
    `expected input order, got ${out.join(",")}`,
  );
});

test("mapConcurrent caps active concurrent calls at limit", async () => {
  const state = shared({
    active: new Atomic<i64>(0),
    maxActive: new Atomic<i64>(0),
  });
  const limit: i64 = 3;
  const items = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
  const s = state.clone();
  const out = await mapConcurrent(items, limit, async (x: i64) => {
    const now = s.active.add(1) + 1;
    while (true) {
      const prev = s.maxActive.load();
      if (now <= prev) break;
      if (s.maxActive.compareExchange(prev, now) === prev) break;
    }
    await sleep(25);
    s.active.sub(1);
    return x * 10;
  });
  assert(out.length === 10, `expected 10 results, got ${out.length}`);
  assert(out[0] === 10 && out[9] === 100, "results keep order");
  assert(
    state.active.load() === 0,
    `expected 0 active at end, got ${state.active.load()}`,
  );
  const peak = state.maxActive.load();
  assert(
    peak >= 1 && peak <= limit,
    `expected maxActive in 1..${limit}, got ${peak}`,
  );
});

test("mapConcurrent handles empty input, limit > items.length, and limit === 1", async () => {
  const empty: i64[] = [];
  const emptyOut = await mapConcurrent(empty, 4, async (x: i64) => x * 2);
  assert(emptyOut.length === 0, "empty input returns empty array");

  const smallOut = await mapConcurrent([10, 20], 8, async (x: i64) => x + 1);
  assert(
    smallOut.join(",") === "11,21",
    `expected 11,21, got ${smallOut.join(",")}`,
  );

  const state = shared({
    active: new Atomic<i64>(0),
    maxActive: new Atomic<i64>(0),
  });
  const s = state.clone();
  const seqOut = await mapConcurrent([1, 2, 3, 4], 1, async (x: i64) => {
    const now = s.active.add(1) + 1;
    if (now > s.maxActive.load()) s.maxActive.store(now);
    await sleep(10);
    s.active.sub(1);
    return x * 3;
  });
  assert(
    seqOut.join(",") === "3,6,9,12",
    `expected 3,6,9,12, got ${seqOut.join(",")}`,
  );
  assert(
    state.maxActive.load() === 1,
    `limit 1 must run sequentially, saw maxActive=${state.maxActive.load()}`,
  );
});

test("mapConcurrent rejects limit <= 0", async () => {
  for (const bad of [0, -1, -100]) {
    let caught = false;
    let msg = "";
    try {
      await spawn(
        mapConcurrent([1], bad, async (x: i64) => x),
      ).join();
    } catch (e) {
      caught = true;
      msg = e.message;
    }
    assert(caught, `expected panic for limit=${bad}`);
    assert(
      msg.includes("mapConcurrent's concurrency must be at least 1"),
      `unexpected message for limit=${bad}: ${msg}`,
    );
  }
});

test("mapConcurrent cancels remaining tasks promptly on first error", async () => {
  const counts = shared({
    started: new Atomic<i64>(0),
    finished: new Atomic<i64>(0),
    cleaned: new Atomic<i64>(0),
  });
  const c = counts.clone();
  const t0 = Date.now();
  let gotItem: i64 = -1;
  let gotMessage = "";
  try {
    await mapConcurrent(
      [1, 2, 3, 4, 5, 6],
      3,
      async (x: i64): Promise<i64> throws WorkError => {
        c.started.add(1);
        if (x === 2) {
          await sleep(20);
          throw new WorkError(x, "boom on 2");
        }
        try {
          await sleep(2000);
          c.finished.add(1);
          return x;
        } finally {
          c.cleaned.add(1);
        }
      },
    );
    panic("expected mapConcurrent to throw");
  } catch (e) {
    gotItem = e.item;
    gotMessage = e.message;
  }
  const elapsed = Date.now() - t0;
  assert(gotItem === 2, `expected item 2, got ${gotItem}`);
  assert(gotMessage === "boom on 2", `expected 'boom on 2', got ${gotMessage}`);
  assert(
    elapsed < 500,
    `expected prompt cancellation (<500ms), took ${elapsed}ms`,
  );
  await sleep(100);
  assert(
    counts.started.load() === 3,
    `expected only initial 3 items started, got ${counts.started.load()}`,
  );
  assert(
    counts.finished.load() === 0,
    `expected 0 slow items finished, got ${counts.finished.load()}`,
  );
  assert(
    counts.cleaned.load() === 2,
    `expected 2 cancelled siblings to run finally, got ${counts.cleaned.load()}`,
  );
});
