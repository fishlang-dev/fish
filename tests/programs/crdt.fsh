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
