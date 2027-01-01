import {
  mergeFileTimes,
  parseShard,
  shardOf,
  slowestFirst,
  type FileTime,
} from "../../src/testshard.fsh";

test("parseShard accepts valid 1-indexed i/n and rejects invalid syntax or bounds", () => {
  const s11 = parseShard("1/1");
  assert(
    s11 !== undefined && s11!.index === 1 && s11!.count === 1,
    "expected 1/1 to parse",
  );
  const s14 = parseShard("1/4");
  assert(
    s14 !== undefined && s14!.index === 1 && s14!.count === 4,
    "expected 1/4 to parse",
  );
  const s44 = parseShard("4/4");
  assert(
    s44 !== undefined && s44!.index === 4 && s44!.count === 4,
    "expected 4/4 to parse",
  );

  for (const bad of [
    "0/4",
    "5/4",
    "1/0",
    "0/0",
    "-1/4",
    "1/-4",
    "foo",
    "2",
    "1/2/3",
    "",
    "01/4",
    "1/04",
  ]) {
    assert(parseShard(bad) === undefined, `expected '${bad}' to be rejected`);
  }
});

test("shardOf produces a complete disjoint partition across 1..n", () => {
  const files = [
    "alpha.fsh",
    "beta.fsh",
    "gamma.fsh",
    "delta.fsh",
    "epsilon.fsh",
    "zeta.fsh",
    "eta.fsh",
  ];
  let times = new Map<string, f64>();
  times.set("alpha.fsh", 120);
  times.set("beta.fsh", 450);
  times.set("gamma.fsh", 30);
  times.set("delta.fsh", 280);

  for (const count of [
    1 as usize,
    2 as usize,
    3 as usize,
    4 as usize,
    10 as usize,
  ]) {
    let seen = new Set<string>();
    let total: usize = 0;
    for (let i: usize = 1; i <= count; i++) {
      const slice = shardOf(files, files, i, count, times);
      for (const f of slice) {
        assert(!seen.has(f), `duplicate file '${f}' in shard ${i}/${count}`);
        seen.add(f);
        total++;
      }
    }
    assert(
      total === files.length && seen.size === files.length,
      `expected union of ${count} shards to cover all ${files.length} files, got ${total}`,
    );
  }
});

test("shardOf balances heavy files across separate shards with deterministic tie-breaking", () => {
  const files = ["a.fsh", "b.fsh", "c.fsh", "d.fsh", "e.fsh", "f.fsh"];
  let times = new Map<string, f64>();
  times.set("a.fsh", 100);
  times.set("b.fsh", 100);
  times.set("c.fsh", 10);
  times.set("d.fsh", 10);
  times.set("e.fsh", 10);
  times.set("f.fsh", 10);

  const s1 = shardOf(files, files, 1, 2, times);
  const s2 = shardOf(files, files, 2, 2, times);
  assert(
    JSON.stringify(s1) === '["a.fsh","c.fsh","e.fsh"]',
    `unexpected shard 1/2: ${JSON.stringify(s1)}`,
  );
  assert(
    JSON.stringify(s2) === '["b.fsh","d.fsh","f.fsh"]',
    `unexpected shard 2/2: ${JSON.stringify(s2)}`,
  );

  // When count exceeds files.length, trailing shards are empty.
  const empty = shardOf(files, files, 8, 8, times);
  assert(
    empty.length === 0,
    `expected empty trailing shard, got ${JSON.stringify(empty)}`,
  );
});

test("slowestFirst orders heaviest known files first and places unmeasured files at the mean", () => {
  const keys = ["fast.fsh", "slow.fsh", "unknown.fsh"];
  let times = new Map<string, f64>();
  times.set("fast.fsh", 10);
  times.set("slow.fsh", 100);
  const order = slowestFirst(keys, times);
  assert(
    JSON.stringify(order) === "[1,2,0]",
    `expected [1,2,0], got ${JSON.stringify(order)}`,
  );
});

test("mergeFileTimes merges shard payloads over base times and sorts by file", () => {
  const base: FileTime[] = [
    { file: "b.fsh", ms: 20 },
    { file: "a.fsh", ms: 10 },
  ];
  const incoming: FileTime[][] = [
    [{ file: "c.fsh", ms: 30 }],
    [{ file: "b.fsh", ms: 25 }],
  ];
  const merged = mergeFileTimes(base, incoming);
  assert(
    JSON.stringify(merged) ===
      '[{"file":"a.fsh","ms":10},{"file":"b.fsh","ms":25},{"file":"c.fsh","ms":30}]',
    `unexpected merged times: ${JSON.stringify(merged)}`,
  );
});
