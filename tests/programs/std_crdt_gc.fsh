// case: crdt_text_tombstone_gc_scale
// mode: release
// expect: 150 1050 1200
// expect: 1050 0 0 150
// expect: true true 150
// expect: true 0 0
// Inserting and deleting over a thousand characters, compacting tombstones to 0 with minSeen,
// verifying text content, RGA re-parenting, and subsequent concurrent edits converge.
import { CrdtError, minSeen, StaleSyncError, Text } from "std:crdt";

function main(): void throws CrdtError | StaleSyncError {
  let a = new Text("a");
  let b = new Text("b");

  // Build 1200 characters across 12 chunks of 100 chars.
  const chunk = "0123456789abcdefghij0123456789abcdefghij0123456789";
  for (let i = 0; i < 12; i++) {
    a.insert(a.length, chunk);
    b.insert(b.length, chunk);
  }
  a.mergeChecked(b);
  b.mergeChecked(a);

  // Delete 1050 characters from start, middle, and end (leaving 150 live chars).
  a.delete(0, 400);
  a.delete(100, 350);
  a.delete(150, 300);
  b.mergeChecked(a);

  const before = a.stats();
  console.log(before.live, before.tombstones, before.total);

  const expectedText = a.toString();
  const horizon = minSeen([a.seen(), b.seen()]);
  const resA = a.compact({ horizon: horizon.clone() });
  const resB = b.gc(horizon);
  console.log(
    resA.removed,
    resA.remaining,
    a.tombstoneCount(),
    a.state().items.length,
  );
  console.log(
    a.toString() === expectedText,
    b.toString() === expectedText,
    b.length,
  );

  // Subsequent concurrent edits after compaction still converge cleanly.
  a.insert(0, "HEAD:");
  a.insert(50, ":MID:");
  b.insert(b.length, ":TAIL");
  b.delete(10, 5);

  const dA = a.changesChecked(b.seen());
  const dB = b.changesChecked(a.seen());
  a.applyChecked(dB);
  b.applyChecked(dA);

  const horizon2 = minSeen([a.seen(), b.seen()]);
  a.gc(horizon2);
  b.gc(horizon2);
  console.log(
    a.toString() === b.toString(),
    a.tombstoneCount(),
    b.tombstoneCount(),
  );
}

// case: crdt_text_partial_horizon_and_clock_gc
// expect: 2 1 1 0
// expect: true true
// expect: 2 2 1
// Tombstones referenced by items above the horizon are preserved until covered; clock-windowed
// gcBefore drops only tombstones at or below the cutoff clock.
import { CrdtError, minSeen, StaleSyncError, Text } from "std:crdt";

function main(): void throws CrdtError | StaleSyncError {
  let a = new Text("a");
  a.insert(0, "abc");
  let b = Text.from("b", a.state());

  // Sync point before b's concurrent insert after 'a'.
  a.delete(0, 1); // deletes 'a'
  const syncHorizon = a.seen();

  // b concurrently inserts 'X' after 'a' without having seen 'a' deleted yet, then merges.
  b.insert(1, "X");
  a.merge(b);
  b.merge(a);

  // Compacting only up to syncHorizon (before b's insert) preserves 'a' because 'X' is above
  // syncHorizon and references 'a' as its parent.
  const partial = a.gc(syncHorizon);
  const full = a.gc(minSeen([a.seen(), b.seen()]));
  console.log(a.length - 1, partial.remaining, full.removed, full.remaining);

  // Re-parented snapshot loads with identical text order.
  const c = Text.from("c", a.state());
  console.log(c.toString() === b.toString(), c.toString() === "Xbc");

  // Clock-windowed gcBefore drops only older tombstones and retains newer ones.
  let w = new Text("w");
  w.insert(0, "12345");
  w.delete(0, 2); // clocks 6, 7
  const cutoff = w.state().clock;
  w.delete(0, 1); // clock 8
  const winRes = w.gcBefore(cutoff);
  console.log(winRes.removed, w.length, w.tombstoneCount());
}

// case: crdt_lww_map_tombstone_gc
// expect: 20 180 200
// expect: 180 0 0 0
// expect: true 21 21
// expect: 1 1 2
// LWWMap drops compacted tombstones to 0, preserves live keys, converges on subsequent edits,
// and supports clock-windowed gcBefore.
import { LWWMap, minSeen, StaleSyncError } from "std:crdt";

function main(): void throws StaleSyncError {
  let a = new LWWMap<i64>("a");
  let b = new LWWMap<i64>("b");

  for (let i: i64 = 0; i < 100; i++) {
    a.set("ka_" + `${i}`, i);
    b.set("kb_" + `${i}`, i + 1000);
  }
  a.mergeChecked(b);
  b.mergeChecked(a);

  for (let i: i64 = 0; i < 90; i++) {
    a.delete("ka_" + `${i}`);
    b.delete("kb_" + `${i}`);
  }
  a.mergeChecked(b);
  b.mergeChecked(a);

  const before = a.stats();
  console.log(before.live, before.tombstones, before.total);

  const horizon = minSeen([a.seen(), b.seen()]);
  const resA = a.compact({ horizon: horizon.clone() });
  b.gc(horizon);
  console.log(
    resA.removed,
    resA.remaining,
    a.tombstoneCount(),
    a.state().removed.length,
  );

  // Subsequent concurrent edits after compaction converge.
  a.set("fresh_a", 42);
  b.set("fresh_b", 99);
  a.delete("ka_90");
  const dA = a.changesChecked(b.seen());
  const dB = b.changesChecked(a.seen());
  a.applyChecked(dB);
  b.applyChecked(dA);
  console.log(a.keys().join(",") === b.keys().join(","), a.size, b.size);

  // Clock-windowed gcBefore keeps tombstones stamped after cutoff.
  let m = new LWWMap<string>("m");
  m.set("x", "1");
  m.set("y", "2");
  m.set("z", "3");
  m.set("w", "4");
  m.delete("x"); // clock 5
  const cutoff = m.state().clock;
  m.delete("y"); // clock 6
  const r = m.gcBefore(cutoff);
  console.log(r.removed, m.tombstoneCount(), m.size);
}

// case: crdt_offline_device_stale_sync_and_resync
// expect: map: true StaleSyncError StaleSyncError true StaleSyncError true
// expect: map-resync: false false false true true
// expect: text: true StaleSyncError StaleSyncError StaleSyncError world
// expect: text-resync: false world true
// expect: doc: StaleSyncError true
// A peer offline past the GC horizon is cleanly detected on changesChecked, mergeChecked,
// applyChecked, tryMerge, tryApply, and @document sync without resurrecting deleted items or
// corrupting RGA order; after full snapshot resync it resumes incremental sync cleanly.
import {
  CrdtError,
  document,
  LWWMap,
  minSeen,
  StaleSyncError,
  Text,
} from "std:crdt";

@document
class Note {
  body: Text;
  meta: LWWMap<string>;
}

function main(): void throws CrdtError | StaleSyncError | JsonError {
  // --- 1. LWWMap offline device ---
  let ma = new LWWMap<string>("a");
  ma.set("keep", "yes");
  ma.set("drop1", "old1");
  ma.set("drop2", "old2");
  let mb = LWWMap.from<string>("b", ma.state());
  let mc = LWWMap.from<string>("c", ma.state());

  // Peer C goes offline and edits locally.
  mc.set("offline_c", "local");

  // Peers A and B delete drop1 & drop2, sync, and compact without waiting for C.
  ma.delete("drop1");
  mb.delete("drop2");
  ma.mergeChecked(mb);
  mb.mergeChecked(ma);
  const mHorizon = minSeen([ma.seen(), mb.seen()]);
  ma.gc(mHorizon);
  mb.gc(mHorizon);

  let mChangesErr = "";
  try {
    const _d = ma.changesChecked(mc.seen());
  } catch (e) {
    mChangesErr = e.name;
  }

  let mMergeErr = "";
  try {
    ma.mergeChecked(mc);
  } catch (e) {
    mMergeErr = e.name;
  }

  const mTryMerge = ma.tryMerge(mc);

  let mApplyErr = "";
  try {
    ma.applyChecked(mc.changes());
  } catch (e) {
    mApplyErr = e.name;
  }

  const mTryApply = mc.tryApply(ma.changes(mc.seen()));
  console.log(
    "map:",
    ma.isStale(mc.seen()),
    mChangesErr,
    mMergeErr,
    mTryMerge.needsFullResync,
    mApplyErr,
    mTryApply.needsFullResync,
  );

  // Full snapshot resync recovers C; deleted keys stay gone and incremental sync resumes.
  mc.resync(ma.state());
  mc.set("after_resync", "ok");
  ma.applyChecked(mc.changesChecked(ma.seen()));
  console.log(
    "map-resync:",
    ma.isStale(mc.seen()),
    ma.has("drop1"),
    mc.has("drop1"),
    ma.get("keep") === "yes",
    ma.get("after_resync") === "ok",
  );

  // --- 2. Text offline device ---
  let ta = new Text("a");
  ta.insert(0, "hello world");
  let tb = Text.from("b", ta.state());
  let tc = Text.from("c", ta.state());

  // Peer C goes offline and inserts '!' after 'o' in "hello".
  tc.insert(5, "!");

  // Peers A and B delete "hello ", sync, and compact tombstones.
  ta.delete(0, 6);
  tb.mergeChecked(ta);
  const tHorizon = minSeen([ta.seen(), tb.seen()]);
  ta.gc(tHorizon);
  tb.gc(tHorizon);

  let tChangesErr = "";
  try {
    const _d = ta.changesChecked(tc.seen());
  } catch (e) {
    tChangesErr = e.name;
  }

  let tMergeErr = "";
  try {
    ta.mergeChecked(tc);
  } catch (e) {
    tMergeErr = e.name;
  }

  // Applying C's delta whose parent 'o' was compacted throws StaleSyncError instead of
  // corrupting RGA order.
  let tApplyErr = "";
  try {
    ta.applyChecked(tc.changes(ta.seen()));
  } catch (e) {
    tApplyErr = e.name;
  }
  console.log(
    "text:",
    ta.isStale(tc.seen()),
    tChangesErr,
    tMergeErr,
    tApplyErr,
    ta.toString(),
  );

  // Full snapshot resync recovers C; subsequent edits converge cleanly.
  tc.resync(ta.state());
  tc.insert(5, "!");
  ta.applyChecked(tc.changesChecked(ta.seen()));
  console.log(
    "text-resync:",
    ta.isStale(tc.seen()),
    tc.toString().slice(0, 5),
    ta.toString() === tc.toString(),
  );

  // --- 3. @document offline device ---
  let da = new Note("a");
  da.body.insert(0, "draft");
  da.meta.set("k", "v");
  let dc = Note.from("c", da.state());
  da.body.delete(0, 5);
  da.meta.delete("k");
  da.body.compact();
  da.meta.compact();

  let docErr = "";
  try {
    const _d = da.changes(dc.seen());
  } catch (e) {
    docErr = e.name;
  }
  dc = Note.from("c", da.state());
  dc.body.insert(0, "fresh");
  da.apply(dc.changes(da.seen()));
  console.log("doc:", docErr, da.body.toString() === "fresh");
}

// case: crdt_gc_snapshot_roundtrip_and_v1_compat
// expect: true true true
// expect: true true 0 0
// Snapshot JSON round-trip preserves gcHorizon; legacy v1 snapshots without gcHorizon load
// cleanly and can be compacted afterward.
import {
  CrdtError,
  LWWMap,
  type LWWMapState,
  Text,
  type TextState,
} from "std:crdt";

function main(): void throws CrdtError | JsonError {
  // Compacted snapshots round-trip gcHorizon through JSON.
  let t = new Text("a");
  t.insert(0, "hello");
  let staleT = Text.from("c", t.state());
  t.delete(0, 3);
  t.compact();
  const tJson = JSON.stringify(t.state());
  const tRestored = Text.from("b", JSON.parse<TextState>(tJson));

  let m = new LWWMap<string>("a");
  m.set("k1", "v1");
  m.set("k2", "v2");
  let staleM = LWWMap.from<string>("c", m.state());
  m.delete("k1");
  m.compact();
  const mJson = JSON.stringify(m.state());
  const mRestored = LWWMap.from<string>(
    "b",
    JSON.parse<LWWMapState<string>>(mJson),
  );

  console.log(
    tRestored.isStale(staleT.seen()),
    mRestored.isStale(staleM.seen()),
    tRestored.toString() === "lo" && mRestored.get("k2") === "v2",
  );

  // Legacy v1 JSON without gcHorizon loads with empty horizon and compacts cleanly.
  const v1TextJson = `{"clock":2,"items":[{"id":{"clock":1,"replica":"a"},"after":{"clock":0,"replica":""},"char":"x","deleted":true},{"id":{"clock":2,"replica":"a"},"after":{"clock":1,"replica":"a"},"char":"y","deleted":false}]}`;
  let v1Text = Text.from("x", JSON.parse<TextState>(v1TextJson));
  const v1MapJson = `{"clock":2,"entries":[{"key":"live","stamp":{"clock":1,"replica":"a"},"value":"ok"}],"removed":[{"key":"dead","stamp":{"clock":2,"replica":"a"}}]}`;
  let v1Map = LWWMap.from<string>(
    "x",
    JSON.parse<LWWMapState<string>>(v1MapJson),
  );

  const emptyTextHorizon =
    v1Text.gcHorizon().clock === 0 && v1Text.gcHorizon().clocks.length === 0;
  const emptyMapHorizon =
    v1Map.gcHorizon().clock === 0 && v1Map.gcHorizon().clocks.length === 0;
  v1Text.compact();
  v1Map.compact();
  console.log(
    emptyTextHorizon,
    emptyMapHorizon,
    v1Text.tombstoneCount(),
    v1Map.tombstoneCount(),
  );
}

// case: crdt_gc_text_clock_barrier_and_root_insert
// expect: barrier: StaleSyncError StaleSyncError pxwk
// expect: root: StaleSyncError StaleSyncError llo llo
// Compaction enforces the Lamport clock floor so an undelivered lower-clock op cannot bypass a
// dropped tombstone barrier (avoiding pxwbk vs pxwkb divergence) and an offline peer inserting
// at root (after = 0@"") is rejected with StaleSyncError.
import { CrdtError, minSeen, StaleSyncError, Text } from "std:crdt";

function main(): void throws CrdtError | StaleSyncError {
  // --- 1. Clock-barrier scenario (pxwk + undelivered lower-clock op 'b') ---
  let a = new Text("a");
  a.insert(0, "p"); // 1@a
  let c = Text.from("c", a.state());

  a.insert(1, "x"); // 2@a
  a.insert(2, "w"); // 3@a
  // c receives "pxw" (up to 3@a) before going offline and inserting 'b' at 4@c after 'w'.
  c.applyChecked(a.changesChecked(c.seen()));
  c.insert(3, "b"); // 4@c, after = 3@a

  // a continues with 't' (4@a) and 'k' (5@a), syncs to b, b deletes 't' (6@b) and compacts.
  a.insert(3, "t"); // 4@a
  a.insert(4, "k"); // 5@a
  let b = Text.from("b", a.state());
  b.delete(3, 1); // 6@b deletes 't'
  a.mergeChecked(b);

  // One-way sync: c observes a & b's ops BEFORE compaction (so c.seen() >= {a:5, b:6}),
  // while c still holds undelivered 4@c ('b').
  c.apply(b.changes(c.seen()));

  // Now b compacts with horizon {a:5, b:6}, dropping tombstone 't' and re-parenting 'k' (5@a).
  const h = minSeen([a.seen(), b.seen()]);
  b.gc(h);

  let barrierApplyErr = "";
  try {
    b.applyChecked(c.changes(b.seen()));
  } catch (e) {
    barrierApplyErr = e.name;
  }

  let barrierMergeErr = "";
  try {
    b.mergeChecked(c);
  } catch (e) {
    barrierMergeErr = e.name;
  }
  console.log("barrier:", barrierApplyErr, barrierMergeErr, b.toString());

  // --- 2. Offline peer root-insert (after = 0@"") ---
  let t1 = new Text("a");
  t1.insert(0, "hello"); // 1..5@a
  t1.delete(0, 2); // 6..7@a
  t1.compact(); // floor = 7

  let offline = new Text("c");
  offline.insert(0, "Z"); // 1@c, after = 0@""

  let rootApplyErr = "";
  try {
    t1.applyChecked(offline.changes(t1.seen()));
  } catch (e) {
    rootApplyErr = e.name;
  }

  let rootMergeErr = "";
  try {
    t1.mergeChecked(offline);
  } catch (e) {
    rootMergeErr = e.name;
  }

  const beforeUnchecked = t1.toString();
  t1.apply(offline.changes(t1.seen()));
  console.log(
    "root:",
    rootApplyErr,
    rootMergeErr,
    beforeUnchecked,
    t1.toString(),
  );
}

// case: crdt_gc_lww_map_unseen_offline_replica_no_resurrect
// expect: StaleSyncError StaleSyncError false false
// An offline unseen replica writing a key at a lower Lamport clock (2@a) cannot resurrect a key
// deleted at 4@b and compacted by replica b; applyChecked and mergeChecked throw StaleSyncError
// and unchecked apply does not resurrect the key.
import { LWWMap } from "std:crdt";

function main() {
  let a = new LWWMap<string>("a");
  a.set("other", "v1"); // 1@a
  a.set("k", "v2"); // 2@a

  let b = new LWWMap<string>("b");
  b.set("x", "1"); // 1@b
  b.set("y", "2"); // 2@b
  b.set("k", "v1"); // 3@b
  b.delete("k"); // 4@b
  b.gc(b.seen()); // #gcHorizon = { b: 4 }, #gcClock = 0

  let applyErr = "";
  try {
    b.applyChecked(a.changes(b.seen()));
  } catch (e) {
    applyErr = e.name;
  }

  let mergeErr = "";
  try {
    b.mergeChecked(a);
  } catch (e) {
    mergeErr = e.name;
  }

  const hasAfterChecked = b.has("k");
  b.apply(a.changes(b.seen()));
  console.log(applyErr, mergeErr, hasAfterChecked, b.has("k"));
}
