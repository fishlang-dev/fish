// std:mem's take, replace and swap, as Rust's std::mem.
// case: mem_take
import { take } from "std:mem";
class Job {
  name: string = "";
  tags: string[] = [];
  owner: string | null = null;
  count: i64 = 0;
  done: boolean = false;
  seen: Map<string, i64> = new Map();
}
function main() {
  let j = new Job();
  j.name = "build";
  j.tags.push("a");
  j.tags.push("b");
  j.owner = "ann";
  j.count = 4;
  j.done = true;
  j.seen.set("x", 1);
  const tags = take(j.tags);
  const name = take(j.name);
  const owner = take(j.owner);
  const count = take(j.count);
  const done = take(j.done);
  const seen = take(j.seen);
  console.log(name, tags.join(","), owner, count, done, seen.size);
  console.log(JSON.stringify(j.name), j.tags.length, j.owner, j.count, j.done, j.seen.size);
}
// expect: build a,b ann 4 true 1
// expect: "" 0 null 0 false 0
// case: mem_take_variable
import { take } from "std:mem";
function main() {
  let xs = [1, 2, 3];
  let maybe: string | null = "kept";
  let ids = new Set<i64>();
  ids.add(7);
  const got = take(xs);
  const was = take(maybe);
  const had = take(ids);
  console.log(got.length, xs.length, was, maybe, had.has(7), ids.size);
}
// expect: 3 0 kept null true 0
// case: mem_replace
import { replace } from "std:mem";
function main() {
  let names = ["a", "b"];
  const old = replace(names[1]!, "c");
  console.log(old, names.join(","));
  let s = "first";
  const was = replace(s, "second");
  console.log(was, s);
  replace(s, "third" + "!");
  console.log(s);
}
// expect: b a,c
// expect: first second
// expect: third!
// case: mem_swap
import { swap } from "std:mem";
type Pair = { left: string[]; right: string[] };
function main() {
  let p: Pair = { left: ["l"], right: ["r", "r"] };
  swap(p.left, p.right);
  console.log(p.left.join(","), p.right.join(","));
  let a = 1;
  let b = 2;
  swap(a, b);
  console.log(a, b);
}
// expect: r,r l
// expect: 2 1
// case: mem_take_no_empty
import { take } from "std:mem";
class Conn {
  id: i64 = 1;
}
function main() {
  let c = new Conn();
  const d = take(c);
  console.log(d.id);
}
// error: mem_take_no_empty.fsh:7:18: error[E0504]: 'take' leaves the empty value of its type in the place, and 'Conn' has no empty value; use 'replace(place, value)' to put another value there
// case: mem_take_const
import { take } from "std:mem";
function main() {
  const xs = [1];
  const ys = take(xs);
  console.log(ys.length);
}
// error: xs
// case: mem_swap_same
import { swap } from "std:mem";
function main() {
  let xs = [1];
  swap(xs, xs);
}
// error: xs
