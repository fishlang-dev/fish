// std:crdt: replicas edited at random and merged in shuffled orders, repeated, all reach one value.
import {
  CrdtError,
  type DocDelta,
  type DocSeen,
  type DocState,
  document,
  emptyDocSeen,
  GCounter,
  LWWMap,
  PNCounter,
  type SyncDocument,
  Text,
  type TextState,
} from "../../src/std/modules/crdt.fsh";
import { Random } from "../../src/std/modules/random.fsh";

const NAMES = ["a", "b", "c"];

@document class BoardDoc {
  title: Text;
  votes: PNCounter;
  views: GCounter;
  settings: LWWMap<string>;
  scores: LWWMap<i64>;
}

@document type NoteDoc = {
  title: Text;
  votes: PNCounter;
  settings: LWWMap<string>;
};

@document interface InterfaceDoc {
  body: Text;
  likes: GCounter;
}

// Each replica makes a few random edits, then every replica merges every other's state in a
// shuffled order, twice over; afterwards all hold the same text, map and count.
function round(seed: i64): boolean {
  let rng = new Random(seed);
  let texts: Text[] = [];
  let maps: LWWMap<i64>[] = [];
  let counters: PNCounter[] = [];
  for (const n of NAMES) {
    texts.push(new Text(n));
    maps.push(new LWWMap<i64>(n));
    counters.push(new PNCounter(n));
  }
  for (let r = 0; r < 4; r++) {
    for (let i: usize = 0; i < texts.length; i++) {
      for (let e = 0; e < 3; e++) {
        const len = texts[i].length as i64;
        try {
          if (len > 0 && rng.randomInt(0, 2) === 0)
            texts[i].delete(rng.randomInt(0, len) as usize, 1);
          else
            texts[i].insert(
              rng.randomInt(0, len + 1) as usize,
              "xyz".charAt(rng.randomInt(0, 3)),
            );
        } catch (err) {
          assert(false, err.message);
        }
        const k = "k" + `${rng.randomInt(0, 4)}`;
        if (rng.randomInt(0, 4) === 0) maps[i].delete(k);
        else maps[i].set(k, rng.randomInt(0, 100));
        counters[i].increment(rng.randomInt(-5, 6));
      }
    }
    let order: usize[] = [];
    for (let i: usize = 0; i < texts.length; i++)
      for (let j: usize = 0; j < texts.length; j++)
        if (i !== j) order.push(i * 10 + j);
    rng.shuffle(order);
    for (let pass = 0; pass < 2; pass++) {
      for (const p of order) {
        const from = p % 10;
        const to = p / 10;
        const t = texts[from].clone();
        texts[to].merge(t);
        const m = maps[from].clone();
        maps[to].merge(m);
        const c = counters[from].clone();
        counters[to].merge(c);
      }
    }
  }
  for (let i: usize = 1; i < texts.length; i++) {
    if (texts[i].toString() !== texts[0].toString()) return false;
    if (counters[i].value !== counters[0].value) return false;
    for (const k of ["k0", "k1", "k2", "k3"])
      if (maps[i].get(k) !== maps[0].get(k)) return false;
  }
  return true;
}

// Replicas of a typed @document make random edits, then exchange only minimal JSON-serialized
// deltas in shuffled orders (twice, to check idempotence); all replicas converge to one state.
function docDeltaRound(seed: i64): boolean throws CrdtError | JsonError {
  let rng = new Random(seed);
  let docs: BoardDoc[] = [];
  for (const n of NAMES) docs.push(new BoardDoc(n));
  for (let r = 0; r < 4; r++) {
    for (let i: usize = 0; i < docs.length; i++) {
      for (let e = 0; e < 3; e++) {
        const len = docs[i].title.length as i64;
        if (len > 0 && rng.randomInt(0, 2) === 0)
          docs[i].title.delete(rng.randomInt(0, len) as usize, 1);
        else
          docs[i].title.insert(
            rng.randomInt(0, len + 1) as usize,
            "abc".charAt(rng.randomInt(0, 3)),
          );
        docs[i].votes.increment(rng.randomInt(-4, 5));
        docs[i].views.increment(rng.randomInt(0, 4));
        const sk = "s" + `${rng.randomInt(0, 3)}`;
        if (rng.randomInt(0, 4) === 0) docs[i].settings.delete(sk);
        else docs[i].settings.set(sk, "v" + `${rng.randomInt(0, 10)}`);
        const nk = "n" + `${rng.randomInt(0, 3)}`;
        if (rng.randomInt(0, 4) === 0) docs[i].scores.delete(nk);
        else docs[i].scores.set(nk, rng.randomInt(0, 50));
      }
    }
    let order: usize[] = [];
    for (let i: usize = 0; i < docs.length; i++)
      for (let j: usize = 0; j < docs.length; j++)
        if (i !== j) order.push(i * 10 + j);
    rng.shuffle(order);
    for (let pass = 0; pass < 2; pass++) {
      for (const p of order) {
        const from = p % 10;
        const to = p / 10;
        const seenWire = JSON.stringify(docs[to].seen());
        const peerSeen = JSON.parse<DocSeen>(seenWire);
        const deltaWire = JSON.stringify(docs[from].changes(peerSeen));
        const delta = JSON.parse<DocDelta>(deltaWire);
        docs[to].apply(delta);
        // Applying the same delta again must be a no-op.
        if (docs[to].apply(delta)) return false;
      }
    }
  }
  for (let i: usize = 1; i < docs.length; i++) {
    if (docs[i].title.toString() !== docs[0].title.toString()) return false;
    if (docs[i].votes.value !== docs[0].votes.value) return false;
    if (docs[i].views.value !== docs[0].views.value) return false;
    for (const sk of ["s0", "s1", "s2"])
      if (docs[i].settings.get(sk) !== docs[0].settings.get(sk)) return false;
    for (const nk of ["n0", "n1", "n2"])
      if (docs[i].scores.get(nk) !== docs[0].scores.get(nk)) return false;
  }
  // A fresh replica catches up from a single full-state delta.
  let fresh = new BoardDoc("d");
  const full = docs[0].changes(emptyDocSeen());
  fresh.apply(full);
  if (fresh.title.toString() !== docs[0].title.toString()) return false;
  if (fresh.votes.value !== docs[0].votes.value) return false;
  if (fresh.views.value !== docs[0].views.value) return false;
  // And from state() / from().
  const saved = JSON.parse<DocState>(JSON.stringify(docs[0].state()));
  const restored = BoardDoc.from("e", saved);
  if (restored.title.toString() !== docs[0].title.toString()) return false;
  if (restored.votes.value !== docs[0].votes.value) return false;
  if (restored.views.value !== docs[0].views.value) return false;
  return true;
}

function syncPair(a: Mut<SyncDocument>, b: Mut<SyncDocument>): void throws CrdtError | JsonError {
  const toB = a.changes(b.seen());
  const toA = b.changes(a.seen());
  b.apply(toB);
  a.apply(toA);
}

test("replicas edited at random and merged in shuffled orders converge", () => {
  for (let s = 1; s <= 200; s++)
    assert(round(s), `replicas diverged for seed ${s}`);
});

test("typed document deltas converge in shuffled orders and are idempotent", () => {
  for (let s = 1; s <= 100; s++) {
    try {
      assert(docDeltaRound(s), `document replicas diverged for seed ${s}`);
    } catch (e) {
      assert(false, e.message);
    }
  }
});

test("type-alias @document, minimal deltas, deletion stamps, and legacy TextState load", () => {
  try {
    let a = new NoteDoc("a");
    a.title.insert(0, "hello world");
    a.votes.increment(5);
    a.settings.set("theme", "dark");

    let b = new NoteDoc("b");
    // Fresh peer gets everything.
    const initDelta = a.changes(b.seen());
    assert(initDelta.fields.size === 3, "expected all 3 fields for fresh peer");
    assert(b.apply(initDelta), "expected apply to report changes");
    assert(!b.apply(initDelta), "re-applying same delta must return false");

    // Only votes changes on a -> delta has only votes, and only down count.
    a.votes.decrement(2);
    const voteDelta = a.changes(b.seen());
    assert(voteDelta.fields.size === 1, "only votes changed");
    assert(voteDelta.fields.has("votes"), "delta should contain votes");
    assert(b.apply(voteDelta), "expected votes delta to apply");
    assert(b.votes.value === 3, "votes should converge to 3");

    // b deletes "world" -> delta has only title with 0 items and 5 stamped deletions.
    b.title.delete(6, 5);
    const delDelta = b.changes(a.seen());
    assert(delDelta.fields.size === 1, "only title changed");
    const titleChange = delDelta.fields.get("title")!;
    assert(titleChange.kind === "text", "title change must be text");
    if (titleChange.kind === "text") {
      assert(titleChange.delta.items.length === 0, "no new text items");
      assert(titleChange.delta.deletions.length === 5, "5 stamped deletions");
      for (const d of titleChange.delta.deletions)
        assert(d.deletedAt !== null, "each deletion must be stamped");
    }
    assert(a.apply(delDelta), "expected deletion delta to apply");
    assert(a.title.toString() === "hello ", "a should reflect deletion");
    assert(a.title.state().items.length === 11, "tombstones must be preserved");

    // SyncDocument interface works polymorphically.
    a.settings.delete("theme");
    b.settings.set("lang", "en");
    syncPair(a, b);
    assert(!b.settings.has("theme"), "deleted key propagated");
    assert(a.settings.get("lang") === "en", "set key propagated");
    assert(b.settings.state().removed.length === 1, "deleted key tombstone kept");

    // Backwards-compatible load of Text saved without deletedAt.
    const legacyJson =
      `{"clock":2,"items":[{"id":{"clock":1,"replica":"a"},"after":{"clock":0,"replica":""},"char":"h","deleted":true},{"id":{"clock":2,"replica":"a"},"after":{"clock":1,"replica":"a"},"char":"i","deleted":false}]}`;
    const legacy = Text.from("b", JSON.parse<TextState>(legacyJson));
    assert(legacy.toString() === "i", "legacy Text loads live characters");
    assert(legacy.length === 1, "legacy Text length is 1");
    assert(legacy.state().items.length === 2, "legacy Text keeps tombstone");

    // Peer that had "hi" receives legacy unstamped deletion via delta.
    let c = Text.from(
      "c",
      JSON.parse<TextState>(
        `{"clock":2,"items":[{"id":{"clock":1,"replica":"a"},"after":{"clock":0,"replica":""},"char":"h","deleted":false},{"id":{"clock":2,"replica":"a"},"after":{"clock":1,"replica":"a"},"char":"i","deleted":false}]}`,
      ),
    );
    const legacyDelta = legacy.changes(c.seen());
    assert(c.apply(legacyDelta), "legacy deletion propagates via delta");
    assert(c.toString() === "i", "c reflects legacy deletion");
  } catch (e) {
    assert(false, e.message);
  }
});

test("pendingDeletes propagate transitively, interface @document, doc.merge, and atomic apply", () => {
  try {
    // P1 regression: C buffers an out-of-order deletion before the insert, then syncs with D
    // (which has the insert); C's changes(d.seen()) must carry the pending deletion so D deletes it.
    let a = new Text("a");
    a.insert(0, "ab");
    let b = new Text("b");
    b.apply(a.changes());
    b.delete(0, 1);

    let c = new Text("c");
    c.apply(b.changes(a.seen())); // out-of-order deletion buffered in c.#pendingDeletes

    let d = new Text("d");
    d.apply(a.changes()); // d has "ab", has not seen b's deletion

    const cToD = c.changes(d.seen());
    const dToC = d.changes(c.seen());
    assert(d.apply(cToD), "d must receive buffered deletion from c");
    assert(c.apply(dToC), "c must receive insert from d");
    assert(d.toString() === "b", "d converges to b");
    assert(c.toString() === "b", "c converges to b");

    // @document interface + generated merge(other).
    let i1 = new InterfaceDoc("i1");
    let i2 = new InterfaceDoc("i2");
    i1.body.insert(0, "hi");
    i1.likes.increment(2);
    i2.body.insert(0, "yo");
    i2.likes.increment(3);
    i1.merge(i2);
    i2.merge(i1);
    assert(i1.body.toString() === i2.body.toString(), "interface docs converge via merge");
    assert(i1.likes.value === 5 && i2.likes.value === 5, "interface likes converge via merge");

    // Atomic apply(delta): valid change + unknown field in same delta must throw with zero mutation.
    let src = new InterfaceDoc("src");
    src.body.insert(0, "mutated");
    let badDelta = src.changes();
    badDelta.fields.set("unknown", { kind: "gcounter", delta: { counts: [] } });
    let dst = new InterfaceDoc("dst");
    let threw = false;
    try {
      dst.apply(badDelta);
    } catch (e) {
      threw = e.name === "CrdtError";
    }
    assert(threw, "apply with unknown field must throw CrdtError");
    assert(dst.body.toString() === "", "dst.body must remain unmodified on failed apply");
  } catch (e) {
    assert(false, e.message);
  }
});
