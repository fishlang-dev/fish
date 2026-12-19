// case: priority_queue_numbers
// expect: 1
// expect: 1 3 3 5 7 8 9
// expect: true
// expect: true
import { PriorityQueue } from "std:collections";

function main(): void {
  let q = new PriorityQueue<i64>((a, b) => a - b);
  for (const v of [5, 3, 9, 1, 7, 3, 8]) q.push(v);
  console.log(q.peek()!);
  let out: string[] = [];
  while (q.length > 0) out.push(String(q.pop()!));
  console.log(out.join(" "));
  console.log(q.pop() === undefined);
  console.log(q.peek() === undefined);
}

// case: priority_queue_max_first
// expect: high
// expect: high mid low
import { PriorityQueue } from "std:collections";

type Job = { name: string; rank: i64 };

function main(): void {
  let jobs = new PriorityQueue<Job>((a, b) => b.rank - a.rank);
  jobs.push({ name: "low", rank: 1 });
  jobs.push({ name: "high", rank: 9 });
  jobs.push({ name: "mid", rank: 5 });
  console.log(jobs.peek()!.name);
  let order: string[] = [];
  while (jobs.length > 0) order.push(jobs.pop()!.name);
  console.log(order.join(" "));
}

// case: priority_queue_owned_elements
// expect: c
// expect: a,b
// expect: d,e,f
// expect: 0
import { PriorityQueue } from "std:collections";

class Words {
  list: string[];
  constructor(list: string[]) {
    this.list = list;
  }
}

function main(): void {
  let q = new PriorityQueue<Words>((a, b) => (a.list.length as i64) - (b.list.length as i64));
  q.push(new Words(["a", "b"]));
  q.push(new Words(["c"]));
  q.push(new Words(["d", "e", "f"]));
  while (q.length > 0) console.log(q.pop()!.list.join(","));
  q.push(new Words([]));
  q.clear();
  console.log(q.length);
}

// case: priority_queue_many
// expect: true
import { PriorityQueue } from "std:collections";

function main(): void {
  let q = new PriorityQueue<i64>((a, b) => a - b);
  let seed: i64 = 7;
  for (let i = 0; i < 1000; i++) {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    q.push(seed % 500);
    if (i % 3 === 0) q.pop();
  }
  let last: i64 = -1;
  let ordered = true;
  while (q.length > 0) {
    const v = q.pop()!;
    if (v < last) ordered = false;
    last = v;
  }
  console.log(ordered);
}

// case: priority_queue_typed_comparator
// expect: 2 1
import { PriorityQueue } from "std:collections";

function main(): void {
  let q = new PriorityQueue<i64>((a: Ref<i64>, b: Ref<i64>) => b - a);
  q.push(1);
  q.push(2);
  console.log(`${q.pop()!} ${q.pop()!}`);
}
