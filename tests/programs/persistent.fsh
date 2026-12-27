// case: persistent_list_versions
// expect: 2000 1500 -1 2001 7 true
// expect: x,y z,y 2
// expect: z
// expect: y
// expect: 0 z
// expect: 1 y
import { PersistentList } from "std:collections";

function main() {
  let a = new PersistentList<i64>();
  for (let i: i64 = 0; i < 2000; i++) a = a.push(i);
  const b = a.set(1500, -1);
  const c = b.push(7);
  console.log(a.length, a.get(1500)!, b.get(1500)!, c.length, c.get(2000)!, a.get(2000) === undefined);
  const s = new PersistentList<string>().push("x" + "").push("y");
  const t = s.set(0, "z");
  const u = t.clone();
  console.log(s.toArray().join(","), t.toArray().join(","), u.length);
  for (const x of t) console.log(x);
  t.forEach((x, i) => console.log(i, x));
}

// case: persistent_list_set_past_end
// panic: index out of bounds: the len is 1 but the index is 3
import { PersistentList } from "std:collections";

function main() {
  const a = new PersistentList<i64>().push(1);
  const b = a.set(3, 2);
  console.log(b.length);
}

// case: persistent_map_versions
// expect: 1000 999 v500 changed true false true
// expect: 499493 999 999
// expect: a=1,b=2,c=3
import { PersistentMap } from "std:collections";

function main() {
  let m = new PersistentMap<i64, string>();
  for (let i: i64 = 0; i < 1000; i++) m = m.set(i, "v" + i);
  const m2 = m.set(500, "changed").delete(7).delete(7);
  console.log(m.size, m2.size, m.get(500)!, m2.get(500)!, m.has(7), m2.has(7), m2.get(2000) === undefined);
  let n: i64 = 0;
  m2.clone().forEach((_v, k) => { n += k; });
  console.log(n, m2.keys().length, m2.values().length);
  const w = new PersistentMap<string, i64>().set("b", 2).set("a" + "", 1).set("c", 3);
  let seen: string[] = [];
  for (const [k, v] of w) seen.push(`${k}=${v}`);
  seen.sort();
  console.log(seen.join(","));
}
// case: persistent_null_values
// expect: 3 [ null, 'a', null ] [ null, null, null ]
// expect: 2 true false
// expect: 1 false
import { PersistentList, PersistentMap } from "std:collections";
function main() {
  let l = new PersistentList<string | null>();
  l = l.push(null);
  l = l.push("a");
  l = l.push(null);
  let all: (string | null)[] = [];
  for (const x of l) all.push(x);
  console.log(l.length, all, l.set(1, null).toArray());
  let m = new PersistentMap<string, string | null>();
  m = m.set("a", null);
  m = m.set("b", "1");
  m = m.set("a", null);
  console.log(m.size, m.has("a"), m.has("c"));
  m = m.delete("a");
  console.log(m.size, m.has("a"));
}
