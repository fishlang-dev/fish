// case: sorted_map_basics
// expect: 3
// expect: apple pear
// expect: apple=10
// expect: fig=2
// expect: pear=3
// expect: apple,fig,pear
// expect: 10,2,3
// expect: 2 true false
// expect: true false 2
import { SortedMap } from "std:collections";

function main(): void {
  let m = new SortedMap<string, i64>((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  m.set("pear", 3);
  m.set("apple", 1);
  m.set("fig", 2);
  m.set("apple", 10);
  console.log(m.size);
  console.log(`${m.firstKey()!} ${m.lastKey()!}`);
  for (const [k, v] of m) console.log(`${k}=${v}`);
  console.log(m.keys().join(","));
  console.log(m.values().join(","));
  console.log(`${m.get("fig")!} ${m.has("pear")} ${m.has("plum")}`);
  console.log(`${m.delete("pear")} ${m.delete("pear")} ${m.size}`);
}

// case: sorted_map_range
// expect: range fig 2
// expect: range grape 5
// expect: none
import { SortedMap } from "std:collections";

function main(): void {
  let m = new SortedMap<string, i64>((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  m.set("pear", 3);
  m.set("apple", 1);
  m.set("fig", 2);
  m.set("grape", 5);
  m.forRange("b", "h", (v, k) => console.log(`range ${k} ${v}`));
  let found = false;
  m.forRange("q", "z", (_v, _k) => {
    found = true;
  });
  console.log(found ? "some" : "none");
}

// case: sorted_map_many
// expect: true true 0
// expect: true 0
// expect: 0 true
import { SortedMap } from "std:collections";

function main(): void {
  let m = new SortedMap<i64, i64>((a, b) => a - b);
  let present: boolean[] = new Array(3000).fill(false);
  let seed: i64 = 12345;
  let bad = 0;
  for (let step = 0; step < 100000; step++) {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    const k = (seed / 7) % 3000;
    if ((seed / 65536) % 3 < 2) {
      m.set(k, k * 2);
      present[k as usize] = true;
    } else {
      if (m.delete(k) !== present[k as usize]) bad++;
      present[k as usize] = false;
    }
  }
  let count: usize = 0;
  for (const p of present) if (p) count++;
  let prev: i64 = -1;
  let seen: usize = 0;
  m.forEach((v, k) => {
    if (k <= prev || !present[k as usize] || v !== k * 2) bad++;
    prev = k;
    seen++;
  });
  console.log(`${m.size === count} ${seen === count} ${bad}`);
  let got: i64[] = [];
  m.forRange(100, 140, (_v, k) => got.push(k));
  let want: i64[] = [];
  for (let k: i64 = 100; k < 140; k++) if (present[k as usize]) want.push(k);
  console.log(`${got.join(",") === want.join(",")} ${bad}`);
  for (let k: i64 = 0; k < 3000; k++) m.delete(k);
  console.log(`${m.size} ${m.firstKey() === undefined}`);
}

// case: sorted_map_owned_values
// expect: a: x y
// expect: b: z
// expect: 1
import { SortedMap } from "std:collections";

class Words {
  list: string[];
  constructor(list: string[]) {
    this.list = list;
  }
}

function main(): void {
  let m = new SortedMap<string, Words>((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  m.set("b", new Words(["z"]));
  m.set("a", new Words(["x", "y"]));
  m.set("c", new Words([]));
  m.delete("c");
  m.forEach((v, k) => console.log(`${k}: ${v.list.join(" ")}`));
  console.log(m.get("b")!.list.length);
}

// case: sorted_set_basics
// expect: 4
// expect: 1 3 4 5
// expect: 1 5 true true false false
// expect: r 3
// expect: 0 true
import { SortedSet } from "std:collections";

function main(): void {
  let s = new SortedSet<i64>((a, b) => a - b);
  for (const v of [5, 1, 4, 1, 3]) s.add(v);
  console.log(s.size);
  let order: string[] = [];
  for (const v of s) order.push(String(v));
  console.log(order.join(" "));
  console.log(`${s.first()!} ${s.last()!} ${s.has(4)} ${s.delete(4)} ${s.has(4)} ${s.delete(4)}`);
  s.forRange(2, 5, (v) => console.log(`r ${v}`));
  s.clear();
  console.log(`${s.size} ${s.first() === undefined}`);
}
// case: sorted_map_null_values
// expect: 200 67 200 false
// expect: 200 0
// Enough keys to split, borrow from and merge the tree's nodes, a third of the values null.
import { SortedMap } from "std:collections";
function main() {
  let m = new SortedMap<i64, string | null>((a, b) => a - b);
  for (let i = 0; i < 200; i++) m.set((i * 37) % 200, i % 3 === 0 ? null : String(i));
  let nulls = 0;
  m.forEach((v, _k) => {
    if (v === null) nulls++;
  });
  let held = 0;
  for (let i = 0; i < 200; i++) if (m.has(i)) held++;
  console.log(m.size, nulls, held, m.has(200));
  let gone = 0;
  for (let i = 0; i < 200; i++) if (m.delete((i * 91) % 200)) gone++;
  console.log(gone, m.size);
}
// case: sorted_map_null_keys
// expect: true [ 'a', 'b', null ] [ 'b' ] 0
// expect: [ '0', null ] true 1
// A null bound is a key like any other, not the lack of a bound.
import { SortedMap, SortedSet } from "std:collections";
function order(a: Ref<string | null>, b: Ref<string | null>): i64 {
  const x = a.clone() ?? "~";
  const y = b.clone() ?? "~";
  return x < y ? -1 : x > y ? 1 : 0;
}
function main() {
  let m = new SortedMap<string | null, i64>(order);
  m.set("b", 1);
  m.set(null, 2);
  m.set("a", 3);
  let below: (string | null)[] = [];
  m.forRange("b", null, (_v, k) => {
    below.push(k.clone());
  });
  let none = 0;
  m.forRange(null, "b", (_v, _k) => {
    none++;
  });
  console.log(m.has(null), m.keys(), below, none);
  let s = new SortedSet<string | null>(order);
  for (let i = 0; i < 100; i++) s.add(String(i));
  s.add(null);
  for (let i = 1; i < 100; i++) s.delete(String(i));
  let all: (string | null)[] = [];
  for (const x of s) all.push(x);
  console.log(all, s.delete(null), s.size);
}
