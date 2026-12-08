// case: deque_both_ends
// expect: 5
// expect: f1
// expect: b2
// expect: f0 b0 b1
// expect: 0
import { Deque } from "std:collections";

function main(): void {
  let d = new Deque<string>();
  d.push("b" + "0");
  d.push("b" + "1");
  d.push("b" + "2");
  d.unshift("f" + "0");
  d.unshift("f" + "1");
  console.log(d.length);
  console.log(d.shift()!);
  console.log(d.pop()!);
  console.log(d.shift()! + " " + d.shift()! + " " + d.shift()!);
  console.log(d.length);
}

// case: deque_empty
// expect: true
// expect: true
// expect: true
// expect: 0
import { Deque } from "std:collections";

function main(): void {
  let d = new Deque<i64>();
  console.log(d.pop() === undefined);
  console.log(d.shift() === undefined);
  console.log(d.at(0) === undefined);
  d.push(1);
  d.pop();
  console.log(d.length);
}

// case: deque_wraps_and_grows
// expect: 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19
// expect: 19 18 17
import { Deque } from "std:collections";

function main(): void {
  let d = new Deque<i64>();
  for (let i = 0; i < 3; i++) d.push(i);
  d.shift();
  d.shift();
  for (let i = 3; i < 20; i++) d.push(i);
  d.unshift(1);
  d.unshift(0);
  let order: string[] = [];
  for (const v of d) order.push(String(v));
  console.log(order.join(" "));
  console.log(`${d.pop()!} ${d.pop()!} ${d.pop()!}`);
}

// case: deque_at
// expect: a
// expect: c
// expect: c
// expect: a
// expect: true
// expect: true
import { Deque } from "std:collections";

function main(): void {
  let d = new Deque<string>();
  d.push("b" + "");
  d.push("c" + "");
  d.unshift("a" + "");
  console.log(d.at(0)!);
  console.log(d.at(2)!);
  console.log(d.at(-1)!);
  console.log(d.at(-3)!);
  console.log(d.at(3) === undefined);
  console.log(d.at(-4) === undefined);
}

// case: deque_for_each
// expect: 0 x
// expect: 1 y
// expect: x
// expect: y
// expect: 0
import { Deque } from "std:collections";

function main(): void {
  let d = new Deque<string>();
  d.push("y" + "");
  d.unshift("x" + "");
  d.forEach((v, i) => console.log(`${i} ${v}`));
  for (const v of d) console.log(v);
  d.clear();
  console.log(d.length);
}

// case: deque_owned_elements
// expect: c d
// expect: a b
// expect: 1
// expect: e
import { Deque } from "std:collections";

class Words {
  list: string[];
  constructor(list: string[]) {
    this.list = list;
  }
}

function main(): void {
  let d = new Deque<Words>();
  for (let i = 0; i < 5; i++) d.push(new Words([]));
  for (let i = 0; i < 5; i++) d.shift();
  d.push(new Words(["a" + "", "b" + ""]));
  d.unshift(new Words(["c" + "", "d" + ""]));
  d.push(new Words(["e" + ""]));
  console.log(d.shift()!.list.join(" "));
  console.log(d.at(0)!.list.join(" "));
  d.shift();
  console.log(d.length);
  console.log(d.pop()!.list.join(" "));
}
