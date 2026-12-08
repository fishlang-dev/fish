// case: with_timeout_in_time
// expect: 1
// expect: null
// A future finishing in time gives its value, null included.
import { withTimeout, TimeoutError } from "std:async";
async function after(ms: i64, v: i64): Promise<i64> {
  await sleep(ms);
  return v;
}
async function nothing(): Promise<string | null> {
  return null;
}
async function main(): Promise<void> throws TimeoutError {
  const a = await withTimeout(after(5, 1), 1000);
  console.log(a);
  const n = await withTimeout(nothing(), 50);
  console.log(n);
}
// case: with_timeout_expires
// expect: TimeoutError Promise timed out after 20 milliseconds 20 true
// expect: after
// Past its time the future is dropped, so the rest of its work never runs.
import { withTimeout, TimeoutError } from "std:async";
async function slow(): Promise<i64> {
  await sleep(300);
  console.log("never");
  return 2;
}
async function main() {
  try {
    const v = await withTimeout(slow(), 20);
    console.log("not reached", v);
  } catch (e) {
    console.log(e.name, e.message, e.ms, e instanceof TimeoutError);
  }
  await sleep(400);
  console.log("after");
}
// case: with_timeout_void
// expect: work 5
// expect: timed out
// expect: after
import { withTimeoutVoid } from "std:async";
async function work(ms: i64): Promise<void> {
  await sleep(ms);
  console.log("work", ms);
}
async function main() {
  try {
    await withTimeoutVoid(work(5), 1000);
    await withTimeoutVoid(work(300), 20);
  } catch (e) {
    console.log("timed out");
  }
  await sleep(400);
  console.log("after");
}
// case: map_concurrent_order
// expect: n1,n2,n3,n4,n5,n6,n7 3
// expect: 2,4
// Results keep the items' order though later items finish first, and no more than n run at once.
import { mapConcurrent } from "std:async";
const running = new Atomic<i64>(0);
const peak = new Atomic<i64>(0);
async function name(x: i64): Promise<string> {
  const now = running.add(1) + 1;
  if (now > peak.load()) peak.store(now);
  await sleep(60 - x * 8);
  running.sub(1);
  return "n" + String(x);
}
async function double(x: i64): Promise<i64> {
  return x * 2;
}
async function main() {
  const names = await mapConcurrent([1, 2, 3, 4, 5, 6, 7], 3, name);
  console.log(names.join(","), peak.load());
  const doubled = await mapConcurrent([1, 2], 10, double);
  console.log(doubled.join(","));
}
// case: map_concurrent_empty
// expect: 0
import { mapConcurrent } from "std:async";
async function double(x: i64): Promise<i64> {
  return x * 2;
}
async function main() {
  const none: i64[] = [];
  const out = await mapConcurrent(none, 2, double);
  console.log(out.length);
}
// case: map_concurrent_zero
// panic: mapConcurrent's concurrency must be at least 1
import { mapConcurrent } from "std:async";
async function double(x: i64): Promise<i64> {
  return x * 2;
}
async function main() {
  const out = await mapConcurrent([1], 0, double);
  console.log(out.length);
}
// case: debounce_last_call
// expect: search abc
// expect: search x
// expect: saved
// Calls closer together than ms run once, with the last argument; a quiet gap starts over.
import { debounce } from "std:async";
async function main() {
  const search = debounce((q: string) => { console.log("search", q); }, 30);
  search("a");
  search("ab");
  search("abc");
  await sleep(80);
  search("x");
  await sleep(80);
  const save = debounce<null>(() => { console.log("saved"); }, 10);
  save(null);
  save(null);
  await sleep(60);
}
// case: debounce_async
// expect: saved 3
// expect: end
import { debounceAsync } from "std:async";
async function save(n: i64): Promise<void> {
  await sleep(5);
  console.log("saved", n);
}
async function main() {
  const later = debounceAsync((n: i64) => save(n), 20);
  later(1);
  later(2);
  later(3);
  await sleep(100);
  console.log("end");
}
// case: throttle_leading_and_trailing
// expect: tick 1
// expect: tick 3
// expect: tick 4
// expect: end
// The first call runs at once, the last inside the window runs as it ends, and a call in the next
// window waits for that one's end.
import { throttle } from "std:async";
async function main() {
  const tick = throttle((n: i64) => { console.log("tick", n); }, 50);
  tick(1);
  tick(2);
  tick(3);
  await sleep(70);
  tick(4);
  await sleep(150);
  console.log("end");
}
// case: throttle_async
// expect: saved 1
// expect: saved 3
// expect: end
import { throttleAsync } from "std:async";
async function save(n: i64): Promise<void> {
  await sleep(5);
  console.log("saved", n);
}
async function main() {
  const t = throttleAsync((n: i64) => save(n), 40);
  t(1);
  t(2);
  t(3);
  await sleep(150);
  console.log("end");
}
// case: singleflight_shares_a_call
// expect: user1 user1 user2 2
// expect: user1 3
// Callers asking for one key together share one call; once it ends, the next caller runs its own.
import { Singleflight } from "std:async";
const loads = new Atomic<i64>(0);
async function load(id: i64): Promise<string> {
  loads.add(1);
  await sleep(30);
  return "user" + String(id);
}
async function main() {
  const group = new Singleflight<i64, string>();
  const [a, b, c] = await Promise.all([group.run(1, load(1)), group.run(1, load(1)), group.run(2, load(2))]);
  console.log(a, b, c, loads.load());
  const d = await group.run(1, load(1));
  console.log(d, loads.load());
}
// case: singleflight_dropped_call
// expect: timed out
// expect: user7 2
// A call dropped before it ends hands the key to the caller waiting on it, whose own call runs.
import { Singleflight } from "std:async";
const loads = new Atomic<i64>(0);
async function load(id: i64): Promise<string> {
  loads.add(1);
  await sleep(40);
  return "user" + String(id);
}
async function first(group: Ref<Singleflight<i64, string>>): Promise<string> {
  const r = await Promise.race([group.run(7, load(7)), sleep(10)]);
  if (r === null) return "timed out";
  return r;
}
async function main() {
  const group = new Singleflight<i64, string>();
  const [a, b] = await Promise.all([first(group), group.run(7, load(7))]);
  console.log(a);
  console.log(b, loads.load());
}
// case: dataloader_batches
// expect: batch 1,2,3
// expect: user1 user2 user3
// expect: batch 4
// expect: user4
// Loads made together go to one fetch; a load on its own is a batch of one.
import { DataLoader } from "std:async";
async function users(ids: i64[]): Promise<string[]> {
  console.log("batch", ids.join(","));
  await sleep(10);
  return ids.map((id) => "user" + String(id));
}
async function main() {
  const loader = new DataLoader<i64, string>(users);
  const [a, b, c] = await Promise.all([loader.load(1), loader.load(2), loader.load(3)]);
  console.log(a, b, c);
  const d = await loader.load(4);
  console.log(d);
}
// case: dataloader_wrong_length
// panic: a DataLoader's batch function must give one value per key, in the keys' order
import { DataLoader } from "std:async";
async function short(ids: i64[]): Promise<string[]> {
  return [];
}
async function main() {
  const loader = new DataLoader<i64, string>(short);
  const a = await loader.load(1);
  console.log(a);
}
