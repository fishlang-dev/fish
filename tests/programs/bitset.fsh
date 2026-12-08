// case: bitset_set_clear_has
// expect: true false true true false
// expect: 3
// expect: 1 64 200
import { BitSet } from "std:collections";

function main(): void {
  let a = new BitSet();
  a.set(1);
  a.set(64);
  a.set(200);
  a.set(3);
  a.set(3);
  a.clear(3);
  a.clear(5000);
  console.log(`${a.has(1)} ${a.has(3)} ${a.has(64)} ${a.has(200)} ${a.has(9999)}`);
  console.log(a.size);
  let bits: string[] = [];
  for (const i of a) bits.push(String(i));
  console.log(bits.join(" "));
}

// case: bitset_union_intersection
// expect: 1 2 63 64 500
// expect: 64
// expect: 5 1
// expect: 0
import { BitSet } from "std:collections";

function main(): void {
  let a = new BitSet();
  a.set(1);
  a.set(63);
  a.set(64);
  let b = new BitSet();
  b.set(64);
  b.set(2);
  b.set(500);
  const either = a.union(b);
  let u: string[] = [];
  for (const i of either) u.push(String(i));
  console.log(u.join(" "));
  const both = a.intersection(b);
  let x: string[] = [];
  for (const i of both) x.push(String(i));
  console.log(x.join(" "));
  console.log(`${either.size} ${both.size}`);
  const none = new BitSet().intersection(a);
  console.log(none.size);
}
