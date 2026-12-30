// case: crdt_counters
// expect: 8 8
// expect: 8 {"counts":[{"replica":"a","count":3},{"replica":"b","count":5}]}
// expect: 6 6
// Counters merged both ways, and twice, agree; a state sent as JSON makes a replica with the same value.
import { CounterState, GCounter, PNCounter } from "std:crdt";
function main(): void throws JsonError {
  let a = new GCounter("a");
  let b = new GCounter("b");
  a.increment();
  a.increment(2);
  b.increment(5);
  a.merge(b);
  b.merge(a);
  b.merge(a);
  console.log(a.value, b.value);
  const sent = JSON.stringify(a.state());
  const back = GCounter.from("c", JSON.parse<CounterState>(sent));
  console.log(back.value, sent);
  let p = new PNCounter("a");
  let q = new PNCounter("b");
  p.increment(10);
  q.decrement(3);
  p.decrement();
  p.merge(q);
  q.merge(p);
  console.log(p.value, q.value);
}
// case: crdt_gcounter_negative
// panic: a GCounter only grows, so it can't be incremented by -1; use a PNCounter
import { GCounter } from "std:crdt";
function main() {
  let a = new GCounter("a");
  a.increment(-1);
}
// case: crdt_lww_map
// expect: 2 2 3 3 x,y 2
// expect: false y
// expect: y 3
// Writes at the same clock go to the later replica name; a later set beats an earlier delete, and
// a delete merged in removes the key, which stays removed in a state sent as JSON.
import { LWWMap, LWWMapState } from "std:crdt";
function main(): void throws JsonError {
  let m = new LWWMap<i64>("a");
  let n = new LWWMap<i64>("b");
  m.set("x", 1);
  n.set("x", 2);
  n.set("y", 3);
  m.delete("y");
  m.merge(n);
  n.merge(m);
  console.log(m.get("x"), n.get("x"), m.get("y"), n.get("y"), m.keys().join(","), n.size);
  n.delete("x");
  m.merge(n);
  console.log(m.has("x"), m.keys().join(","));
  const m2 = LWWMap.from<i64>("z", JSON.parse<LWWMapState<i64>>(JSON.stringify(m.state())));
  console.log(m2.keys().join(","), m2.get("y"));
}
// case: crdt_text
// expect: oh, ello world | oh, ello world true 14
// expect: xyab xyab
// expect: CrdtError can't insert at 100 in text of length 14
// Concurrent inserts and a delete merge to one text on both replicas; text typed at the start on
// two replicas at once is ordered by replica, the same everywhere.
import { CrdtError, Text, TextState } from "std:crdt";
function main(): void throws CrdtError | JsonError {
  let t = new Text("a");
  t.insert(0, "hello");
  let u = Text.from("b", t.state());
  t.insert(5, " world");
  u.insert(0, "oh, ");
  u.delete(4, 1);
  t.merge(u);
  u.merge(t);
  console.log(t.toString(), "|", u.toString(), t.toString() === u.toString(), t.length);
  let v = new Text("c");
  let w = new Text("d");
  v.insert(0, "ab");
  w.insert(0, "xy");
  let v2 = Text.from("c", JSON.parse<TextState>(JSON.stringify(v.state())));
  v2.merge(w);
  w.merge(v);
  console.log(v2.toString(), w.toString());
  try {
    t.insert(100, "x");
  } catch (e) {
    console.log(e.name, e.message);
  }
}
// case: crdt_text_delete_past_the_end
// mode: release
// expect: can't delete 18446744073709551615 at 2 in text of length 5
// expect: can't delete 3 at 18446744073709551615 in text of length 5
// expect: hel
// A count whose sum with the index wraps in release is past the end all the same.
import { CrdtError, Text } from "std:crdt";
function main(): void throws CrdtError {
  let t = new Text("a");
  t.insert(0, "hello");
  const most: usize = 18446744073709551615;
  try { t.delete(2, most); } catch (e) { console.log(e.message); }
  try { t.delete(most, 3); } catch (e) { console.log(e.message); }
  t.delete(3, 2);
  console.log(t.toString());
}
// case: crdt_lww_map_null_value
// expect: true 2 2 0 true
// A key set to null is held, not deleted, by a merge and in a state sent on.
import { LWWMap } from "std:crdt";
function main() {
  let a = new LWWMap<string | null>("a");
  a.set("x", null);
  a.set("y", "1");
  let b = new LWWMap<string | null>("b");
  b.merge(a);
  const sent = a.state();
  const c = LWWMap.from<string | null>("c", sent);
  console.log(b.has("x"), b.size, sent.entries.length, sent.removed.length, c.has("x"));
}
// case: crdt_lww_map_merge_advances_clock
// Merging from a replica with a higher clock advances this replica's clock so a subsequent write
// is not lost when merged back.
// expect: from-b
import { LWWMap } from "std:crdt";

function main() {
  let a = new LWWMap<string>("a");
  let b = new LWWMap<string>("b");
  a.set("k", "v1");
  a.set("k", "v2");
  a.set("k", "v3");
  b.merge(a);
  b.set("k", "from-b");
  a.merge(b);
  console.log(a.get("k"));
}
// case: crdt_document_deltas
// expect: 4 true false 0
// expect: 2 true false 0
// expect: hello 2 5 dark
// expect: hello 2 5 dark
// A typed @document gives its whole state to a fresh peer, only the changed fields to a peer
// that already has an earlier state, applies deltas idempotently, and round-trips through state().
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
  Text,
} from "std:crdt";

@document class Note {
  title: Text;
  votes: PNCounter;
  views: GCounter;
  settings: LWWMap<string>;
}

function main(): void throws CrdtError | JsonError {
  let a = new Note("a");
  a.title.insert(0, "hello");
  a.votes.increment(3);
  a.views.increment(2);
  a.settings.set("theme", "dark");

  let b = new Note("b");
  const full = JSON.parse<DocDelta>(JSON.stringify(a.changes(emptyDocSeen())));
  const firstApply = b.apply(full);
  const secondApply = b.apply(full);
  const afterFull = a.changes(JSON.parse<DocSeen>(JSON.stringify(b.seen())));
  console.log(full.fields.size, firstApply, secondApply, afterFull.fields.size);

  a.votes.decrement(1);
  a.views.increment(3);
  const partial = JSON.parse<DocDelta>(JSON.stringify(a.changes(b.seen())));
  const p1 = b.apply(partial);
  const p2 = b.apply(partial);
  const afterPartial = a.changes(b.seen());
  console.log(partial.fields.size, p1, p2, afterPartial.fields.size);
  console.log(b.title.toString(), b.votes.value, b.views.value, b.settings.get("theme"));

  const c = Note.from("c", JSON.parse<DocState>(JSON.stringify(b.state())));
  console.log(c.title.toString(), c.votes.value, c.views.value, c.settings.get("theme"));
}
// case: crdt_document_type_alias_and_convergence
// expect: true true true true
// expect: false 1
// A @document type alias converges across three replicas applying JSON deltas in different orders,
// keeping deleted map keys as tombstones so older writes cannot resurrect them.
import {
  CrdtError,
  type DocDelta,
  document,
  LWWMap,
  PNCounter,
  Text,
} from "std:crdt";

@document type SharedNote = {
  title: Text;
  votes: PNCounter;
  settings: LWWMap<string>;
};

function main(): void throws CrdtError | JsonError {
  let a = new SharedNote("a");
  a.title.insert(0, "base");
  a.settings.set("k", "v0");
  a.votes.increment(1);

  let b = new SharedNote("b");
  let c = new SharedNote("c");
  const seed = a.changes();
  b.apply(seed);
  c.apply(seed);

  a.title.insert(4, "!");
  a.votes.increment(2);
  a.settings.set("a", "1");

  b.title.delete(0, 1);
  b.votes.decrement(1);
  b.settings.delete("k");

  c.title.insert(0, "hi ");
  c.votes.increment(4);
  c.settings.set("c", "3");

  const dA = JSON.parse<DocDelta>(JSON.stringify(a.changes(c.seen())));
  const dB = JSON.parse<DocDelta>(JSON.stringify(b.changes(a.seen())));
  const dC = JSON.parse<DocDelta>(JSON.stringify(c.changes(b.seen())));

  // Apply in different orders on each replica, and twice on c for idempotence.
  a.apply(dB); a.apply(dC);
  b.apply(dC); b.apply(dA);
  c.apply(dA); c.apply(dB); c.apply(dB);

  const sameTitle = a.title.toString() === b.title.toString() && b.title.toString() === c.title.toString();
  const sameVotes = a.votes.value === b.votes.value && b.votes.value === c.votes.value;
  const sameKeys = a.settings.keys().join(",") === b.settings.keys().join(",") && b.settings.keys().join(",") === c.settings.keys().join(",");
  const sameSeen = JSON.stringify(a.seen()) === JSON.stringify(b.seen()) && JSON.stringify(b.seen()) === JSON.stringify(c.seen());
  console.log(sameTitle, sameVotes, sameKeys, sameSeen);
  console.log(a.settings.has("k"), a.settings.state().removed.length);
}
// case: crdt_text_deletion_stamps_and_legacy
// expect: 0 5 true hello  11
// expect: b b
// expect: i 1 2 i
// Text stamps deletions so deltas carry only deletions without re-sending items, handles
// out-of-order deletion deltas, and still loads and syncs text saved in the earlier format.
import { CrdtError, Text, type TextDelta, type TextState } from "std:crdt";

function main(): void throws CrdtError | JsonError {
  let a = new Text("a");
  a.insert(0, "hello world");
  let b = new Text("b");
  b.apply(a.changes());
  b.delete(6, 5);
  const delDelta = JSON.parse<TextDelta>(JSON.stringify(b.changes(a.seen())));
  let allStamped = true;
  for (const d of delDelta.deletions) if (d.deletedAt === null) allStamped = false;
  a.apply(delDelta);
  console.log(delDelta.items.length, delDelta.deletions.length, allStamped, a.toString(), a.state().items.length);

  // Out-of-order deletion delta applied before the insert delta still converges, and
  // propagates transitively to another replica that already has the insert.
  let p = new Text("p");
  p.insert(0, "ab");
  let q = new Text("q");
  q.apply(p.changes());
  q.delete(0, 1);
  const insertOnly = p.changes();
  const deleteOnly = q.changes(p.seen());
  let r = new Text("r");
  r.apply(deleteOnly);
  let s = new Text("s");
  s.apply(insertOnly);
  const rToS = r.changes(s.seen());
  const sToR = s.changes(r.seen());
  s.apply(rToS);
  r.apply(sToR);
  console.log(r.toString(), s.toString());

  // Text saved without deletedAt still loads, keeps tombstones, and syncs its deletion.
  const legacyJson = `{"clock":2,"items":[{"id":{"clock":1,"replica":"a"},"after":{"clock":0,"replica":""},"char":"h","deleted":true},{"id":{"clock":2,"replica":"a"},"after":{"clock":1,"replica":"a"},"char":"i","deleted":false}]}`;
  const legacy = Text.from("x", JSON.parse<TextState>(legacyJson));
  let peer = Text.from("y", JSON.parse<TextState>(`{"clock":2,"items":[{"id":{"clock":1,"replica":"a"},"after":{"clock":0,"replica":""},"char":"h","deleted":false},{"id":{"clock":2,"replica":"a"},"after":{"clock":1,"replica":"a"},"char":"i","deleted":false}]}`));
  peer.apply(legacy.changes(peer.seen()));
  console.log(legacy.toString(), legacy.length, legacy.state().items.length, peer.toString());
}
// case: crdt_document_errors
// expect: CrdtError unknown field 'extra' in document 'SmallDoc'
// expect: 0
// expect: CrdtError field 'title' expects text change, got gcounter
// expect: CrdtError document state is missing field 'title'
// Unknown fields, mismatched field kinds, and missing fields in state throw CrdtError without
// partially mutating earlier fields in the same delta.
import {
  CrdtError,
  type DocDelta,
  type DocState,
  document,
  type FieldChange,
  type FieldState,
  Text,
} from "std:crdt";

@document class SmallDoc {
  title: Text;
}

function main(): void throws CrdtError | JsonError {
  let d = new SmallDoc("a");
  let src = new SmallDoc("s");
  src.title.insert(0, "nope");
  try {
    let bad = src.changes();
    bad.fields.set("extra", { kind: "gcounter", delta: { counts: [] } });
    d.apply(bad);
  } catch (e) {
    console.log(e.name, e.message);
  }
  console.log(d.title.length);
  try {
    let fields = new Map<string, FieldChange>();
    fields.set("title", { kind: "gcounter", delta: { counts: [] } });
    const bad: DocDelta = { fields };
    d.apply(bad);
  } catch (e) {
    console.log(e.name, e.message);
  }
  try {
    const emptyState: DocState = { fields: new Map<string, FieldState>() };
    const _x = SmallDoc.from("b", emptyState);
  } catch (e) {
    console.log(e.name, e.message);
  }
}
// case: crdt_document_interface_and_merge
// expect: true 5
// @document works on an interface declaration and generates merge(other).
import { CrdtError, document, GCounter, Text } from "std:crdt";

@document interface Post {
  body: Text;
  likes: GCounter;
}

function main(): void throws CrdtError {
  let a = new Post("a");
  let b = new Post("b");
  a.body.insert(0, "hello");
  a.likes.increment(2);
  b.body.insert(0, "world");
  b.likes.increment(3);
  a.merge(b);
  b.merge(a);
  console.log(a.body.toString() === b.body.toString(), a.likes.value);
}
// case: crdt_document_bad_field_type
// error: 'name' has type 'string'; a @document field must be GCounter, PNCounter, LWWMap<V>, or Text
import { document } from "std:crdt";

@document class BadDoc {
  name: string;
}

function main() {
  const _d = new BadDoc("a");
}
// case: crdt_document_reserved_field
// error: 'replica' is reserved by '@document'
import { document, Text } from "std:crdt";

@document class ReservedDoc {
  replica: Text;
}

function main() {
  const _d = new ReservedDoc("a");
}
