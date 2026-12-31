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
// expect: work 5
// expect: timed out void
// expect: after
import { withTimeout, withTimeoutVoid } from "std:async";
async function work(ms: i64): Promise<void> {
  await sleep(ms);
  console.log("work", ms);
}
async function main() {
  try {
    await withTimeout(work(5), 1000);
    await withTimeout(work(300), 20);
  } catch (e) {
    console.log("timed out");
  }
  try {
    await withTimeoutVoid(work(5), 1000);
    await withTimeoutVoid(work(300), 20);
  } catch (e) {
    console.log("timed out void");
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
  const search = debounce((q: string) => { console.log("search", q); }, 300);
  search("a");
  search("ab");
  search("abc");
  await sleep(900);
  search("x");
  await sleep(900);
  const save = debounce<null>(() => { console.log("saved"); }, 100);
  save(null);
  save(null);
  await sleep(700);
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
  await sleep(1000);
  console.log("end");
}
// case: debounce_and_throttle_passed_on
// expect: throttled 1 a
// expect: debounced 2 a
import { debounce, throttle } from "std:async";
function relay(f: (n: i64) => void, g: (n: i64) => void): void {
  const last = debounce((n: i64) => f(n), 20);
  const first = throttle((n: i64) => g(n), 20);
  last(1);
  last(2);
  first(1);
}
async function main(): Promise<void> {
  const word = "a".repeat(1);
  const other = word.clone();
  relay(
    move (n) => console.log("debounced", n, word),
    async (n) => console.log("throttled", n, other),
  );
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
  const tick = throttle((n: i64) => { console.log("tick", n); }, 1000);
  tick(1);
  tick(2);
  tick(3);
  await sleep(1500);
  tick(4);
  await sleep(1500);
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
  const t = throttleAsync((n: i64) => save(n), 400);
  t(1);
  t(2);
  t(3);
  await sleep(1500);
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
  await sleep(400);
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
// case: stream_pipeline
// expect: 2,4,6,8
// expect: 10,12,14,16
// expect: 18,20
// Results come out in the source's order though later items finish first.
import { buffered, mapStream, batched } from "std:async";
async function* numbers(n: i64): AsyncGenerator<i64> {
  for (let i = 1; i <= n; i++) yield i;
}
async function slowDouble(n: i64): Promise<i64> {
  await sleep(5 * (4 - n % 4));
  return n * 2;
}
async function main() {
  let out = numbers(10) |> buffered(%, 2) |> mapStream(%, 3, slowDouble) |> batched(%, 4);
  for await (const b of out) console.log(b.join(","));
}
// case: stream_backpressure
// expect: 10,20,30,40,50,60,70,80,90,100,110,120,130,140,150,160,170,180,190,200
// expect: true true
// expect: true
// No more than the concurrency run at once, and a slow consumer keeps the source from running
// further ahead than each stage holds.
import { buffered, mapStream } from "std:async";
const made = new Atomic<i64>(0);
const lead = new Atomic<i64>(0);
const running = new Atomic<i64>(0);
const peak = new Atomic<i64>(0);
async function* counted(n: i64): AsyncGenerator<i64> {
  for (let i = 1; i <= n; i++) {
    made.add(1);
    yield i;
  }
}
async function slow(n: i64): Promise<i64> {
  const now = running.add(1) + 1;
  if (now > peak.load()) peak.store(now);
  await sleep(5 * (4 - n % 4));
  running.sub(1);
  return n * 10;
}
async function main() {
  let seen: i64 = 0;
  let out = counted(20) |> mapStream(%, 3, slow);
  let got: i64[] = [];
  for await (const v of out) {
    seen++;
    const ahead = made.load() - seen;
    if (ahead > lead.load()) lead.store(ahead);
    got.push(v);
    await sleep(3);
  }
  console.log(got.join(","));
  console.log(peak.load() <= 3, lead.load() <= 4);
  made.store(0);
  lead.store(0);
  seen = 0;
  let b = counted(20) |> buffered(%, 4);
  for await (const _v of b) {
    seen++;
    const ahead = made.load() - seen;
    if (ahead > lead.load()) lead.store(ahead);
    await sleep(2);
  }
  console.log(lead.load() <= 5);
}
// case: stream_empty_and_batches
// expect: 0
// expect: a,b,c|d,e
import { buffered, mapStream, batched } from "std:async";
async function* none(): AsyncGenerator<string> {
  for (const s of ["x"]) if (s === "y") yield s;
}
async function* letters(): AsyncGenerator<string> {
  for (const s of ["a", "b", "c", "d", "e"]) yield s;
}
async function same(s: string): Promise<string> {
  return s;
}
async function main() {
  let count: i64 = 0;
  let empty = none() |> buffered(%, 1) |> mapStream(%, 2, same);
  for await (const _s of empty) count++;
  console.log(count);
  let parts: string[] = [];
  let bs = letters() |> batched(%, 3);
  for await (const b of bs) parts.push(b.join(","));
  console.log(parts.join("|"));
}
// case: stream_size_zero
// panic: batched's size must be at least 1
import { batched } from "std:async";
async function* one(): AsyncGenerator<i64> {
  yield 1;
}
async function main() {
  let bs = one() |> batched(%, 0);
  for await (const b of bs) console.log(b.length);
}

// case: std_async_throws_what_its_future_throws
// expect: no
import { withTimeout } from "std:async";

async function load(): Promise<i64> throws Error {
  throw new Error("no");
}

async function main() {
  try {
    console.log(await withTimeout(load(), 10));
  } catch (e) {
    console.log(e.message);
  }
}
// case: dataloader_first_load_dropped
// expect: -1 4 6
// expect: 8 1
// The load that opened a batch is dropped before the batch goes: those waiting on it, and one made
// later, get batches of their own.
import { DataLoader } from "std:async";
async function quick(): Promise<i64> {
  return -1;
}
async function first(loader: Ref<DataLoader<i64, i64>>): Promise<i64> {
  return await Promise.race([loader.load(1), quick()]);
}
async function main() {
  const loader = new DataLoader<i64, i64>(async (ids: i64[]) => ids.map((id) => id * 2));
  const [a, b, c] = await Promise.all([first(loader), loader.load(2), loader.load(3)]);
  console.log(a, b, c);
  const calls = shared({ n: new Atomic(0) });
  const seen = calls.clone();
  const alone = new DataLoader<i64, i64>(async (ids: i64[]) => {
    seen.n.add(1);
    return ids.map((id) => id * 2);
  });
  await Promise.race([alone.load(1), quick()]);
  const d = await alone.load(4);
  console.log(d, calls.n.load());
}
// case: buffered_source_panics
// expect: 0
// expect: 1
// panic: a task this awaited panicked: the source broke
import { buffered } from "std:async";
async function* source(): AsyncGenerator<i64> {
  yield 0;
  yield 1;
  panic("the source broke");
}
async function main() {
  for await (const v of buffered(source(), 4)) console.log(v);
}
// case: map_stream_panics
// expect: 0
// expect: a task this awaited panicked: the source broke
// expect: a task this awaited panicked: no 3
// A panic in the source or in fn reaches the consumer.
import { mapStream } from "std:async";
async function* source(bad: i64): AsyncGenerator<i64> {
  for (let i = 0; i < 6; i++) {
    if (i === bad) panic("the source broke");
    yield i;
  }
}
async function read(bad: i64, no: i64): Promise<i64> {
  let n = 0;
  for await (const v of mapStream(source(bad), 2, async (x: i64) => {
    await sleep(1);
    if (x === no) panic("no " + String(x));
    return x;
  }))
    n += v - v;
  return n;
}
async function told(bad: i64, no: i64): Promise<string> {
  try {
    const n = await spawn(read(bad, no)).join();
    return String(n);
  } catch (e) {
    return e.message;
  }
}
async function main() {
  console.log(await told(9, 9));
  console.log(await told(4, 9));
  console.log(await told(9, 3));
}

// case: std_async_one_function_mapped_twice
// expect: 2
// expect: 4
// expect: 2
// expect: 4
// expect: 6
import { mapConcurrent, mapStream } from "std:async";

async function double(x: i64): Promise<i64> {
  return x * 2;
}
async function* source(): AsyncGenerator<i64> {
  yield 1;
  yield 2;
}
async function main() {
  for await (const x of mapStream(source(), 2, double)) console.log(x);
  const all = await mapConcurrent([1, 2, 3], 2, double);
  for (let i = 0; i < all.length; i++) console.log(all[i]);
}
// case: std_promises_stored_sleep_first
// expect: true
// expect: sent
// expect: aborted
// expect: true
// expect: end
async function main(): Promise<void> {
  const nap: () => Promise<void> = () => sleep(40);
  const turn: () => Promise<void> = () => yieldNow();
  const channel = new Channel<string>(1);
  const sender = channel.clone();
  const send: () => Promise<void> = move () => sender.send("sent".repeat(1));
  const stop = new AbortController();
  const signal = stop.signal;
  const wait: () => Promise<void> throws AbortError = move () =>
    sleep(9000, signal);
  const began = performance.now();
  await turn();
  await nap();
  console.log(performance.now() - began >= 40);
  await send();
  console.log((await channel.receive()) ?? "closed");
  stop.abort();
  try {
    await wait();
  } catch (e) {
    console.log("aborted");
  }
  const started: () => void = nap;
  const turned: () => void = turn;
  const again = performance.now();
  started();
  turned();
  process.on("exit", () => console.log(performance.now() - again >= 40));
  process.on("exit", () => console.log("end"));
}
// case: std_promises_stored_yield_first
// expect: true
// expect: true
// expect: end
async function main(): Promise<void> {
  const turn: () => Promise<void> = () => yieldNow();
  const nap: () => Promise<void> = () => sleep(40);
  const began = performance.now();
  await nap();
  console.log(performance.now() - began >= 40);
  await turn();
  const turned: () => void = turn;
  const started: () => void = nap;
  const again = performance.now();
  turned();
  started();
  process.on("exit", () => console.log(performance.now() - again >= 40));
  process.on("exit", () => console.log("end"));
}
// case: std_promises_through_one_generic
// expect: true
function same<T>(x: T): T {
  return x;
}
async function main(): Promise<void> {
  const began = performance.now();
  await same(yieldNow());
  await same(sleep(40));
  console.log(performance.now() - began >= 40);
}
// case: std_async_map_concurrent_null_items
// expect: [ null, 'a', 'b' ]
// expect: [ 'a', null, 'b' ]
// expect: [ 'a', 'b', null ]
import { mapConcurrent } from "std:async";
async function same(x: string | null): Promise<string | null> {
  await yieldNow();
  return x;
}
async function main() {
  const orders: (string | null)[][] = [[null, "a", "b"], ["a", null, "b"], ["a", "b", null]];
  for (const order of orders) console.log(await mapConcurrent(order.clone(), 2, same));
}
// case: std_async_throttle_null_argument
// expect: 2 2
// A call given null runs, first in its window and last in it.
import { throttle, throttleAsync } from "std:async";
async function main() {
  const runs = shared({ plain: new Atomic(0), later: new Atomic(0) });
  const a = runs.clone();
  const save = throttle<null>(() => {
    a.plain.add(1);
  }, 200);
  const b = runs.clone();
  const send = throttleAsync<null>(async (): Promise<void> => {
    b.later.add(1);
  }, 200);
  for (let i = 0; i < 3; i++) {
    save(null);
    send(null);
  }
  await sleep(700);
  console.log(runs.plain.load(), runs.later.load());
}
// case: std_async_buffered_null_items
// expect: null
// expect: a
// expect: null
import { buffered } from "std:async";
async function* source(): AsyncGenerator<string | null> {
  yield null;
  yield "a";
  yield null;
}
async function main() {
  for await (const x of buffered(source(), 2)) console.log(x);
}
// case: std_async_map_concurrent_refined
// expect: [ 5, 120, 7 ] [ 5, 220, 7 ] [ 5, null, 7 ]
// expect: 3 { age: 120, tags: [ 't120' ] }
// A result's refinement is kept through the queue, a union of two and one inside an object too.
import { mapConcurrent } from "std:async";
type Age = i64 & Range<0, 150>;
type Hi = i64 & Range<200, 300>;
type Person = { age: Age; tags: Brand<string, "Tag">[] };
async function age(i: i64): Promise<Age> {
  return i as Age;
}
async function either(i: i64): Promise<Age | Hi> {
  if (i > 100) return (i + 100) as Hi;
  return i as Age;
}
async function maybe(i: i64): Promise<Age | null> {
  return i > 100 ? null : (i as Age);
}
async function person(i: i64): Promise<Person> {
  return { age: i as Age, tags: [`t${i}` as Brand<string, "Tag">] };
}
async function main(): Promise<void> {
  const xs = [5, 120, 7];
  const ages: Age[] = await mapConcurrent(xs.clone(), 2, age);
  const eithers: (Age | Hi)[] = await mapConcurrent(xs.clone(), 2, either);
  const maybes: (Age | null)[] = await mapConcurrent(xs.clone(), 2, maybe);
  const people: Person[] = await mapConcurrent(xs, 2, person);
  console.log(ages, eithers, maybes);
  console.log(people.length, people[1]);
}
// case: std_async_stage_left_early
// expect: buffered 0 0 0 0 0
// expect: mapStream 0 0 0 0 0
// A stage left by break, by return, by an error, by a cancelled task or by dropping it stops its
// source where it waits, and what was read ahead is dropped, once each.
import { buffered, mapStream } from "std:async";
const live = new Atomic<i64>(0);
class Item {
  id: i64;
  constructor(id: i64) {
    live.add(1);
    this.id = id;
  }
  [Symbol.dispose](): void {
    live.add(-1);
  }
}
async function* source(): AsyncGenerator<Item> {
  const _open = new Item(-1);
  for (let i = 0; ; i++) {
    await yieldNow();
    yield new Item(i);
  }
}
async function same(x: Item): Promise<Item> {
  await yieldNow();
  return x;
}
function stage(mapped: boolean): Dyn<AsyncGenerator<Item>> {
  if (mapped) return mapStream(source(), 3, same);
  return buffered(source(), 5);
}
async function breaks(mapped: boolean): Promise<void> {
  for await (const x of stage(mapped)) if (x.id === 9) break;
}
async function returns(mapped: boolean): Promise<i64> {
  for await (const x of stage(mapped)) if (x.id === 9) return x.id;
  return 0;
}
async function fails(mapped: boolean): Promise<void> throws Error {
  for await (const x of stage(mapped)) if (x.id === 9) throw new Error("left");
}
async function stays(mapped: boolean): Promise<void> {
  for await (const _x of stage(mapped)) await sleep(100000);
}
async function steps(mapped: boolean): Promise<void> {
  let s = stage(mapped);
  await s.next();
}
async function leave(way: i64, mapped: boolean): Promise<void> {
  if (way === 0) await breaks(mapped);
  else if (way === 1) await returns(mapped);
  else if (way === 2) {
    try {
      await fails(mapped);
    } catch (_e) {}
  } else if (way === 3) {
    const h = spawn(stays(mapped));
    await sleep(5);
    h.abort();
  } else await steps(mapped);
}
async function main() {
  for (const mapped of [false, true]) {
    let left: i64[] = [];
    for (let way = 0; way < 5; way++) {
      for (let i = 0; i < 5; i++) await leave(way, mapped);
      for (let i = 0; i < 400 && live.load() !== 0; i++) await sleep(5);
      left.push(live.exchange(0));
    }
    console.log(mapped ? "mapStream" : "buffered", left[0], left[1], left[2], left[3], left[4]);
  }
}
// case: std_async_stage_left_early_memory
// expect: true
// Leaving a stage over and over holds no more memory than leaving it a few times.
import { buffered } from "std:async";
async function* source(): AsyncGenerator<string> {
  for (let i = 0; ; i++) yield `item ${i} with a text of its own on the heap`;
}
async function leave(times: i64): Promise<i64> {
  for (let i = 0; i < times; i++) for await (const _x of buffered(source(), 16)) break;
  await sleep(50);
  return process.memoryUsage().rss as i64;
}
async function main() {
  const before = await leave(500);
  const after = await leave(5000);
  console.log(after - before < 4000000);
}
// case: std_async_stage_left_early_runs_source_finally
// expect: 1 2 3 4 5 6 7
import { buffered, mapStream } from "std:async";
const closed = shared({ n: new Atomic(0) });
async function* counting(): AsyncGenerator<i64> {
  try {
    for (let i = 0; ; i++) yield i;
  } finally {
    closed.n.add(1);
  }
}
async function slowDouble(x: i64): Promise<i64> {
  await sleep(50);
  return x * 2;
}
async function leaveByReturn(s: AsyncGenerator<i64>): Promise<i64> {
  for await (const x of s) return x;
  return -1;
}
async function leaveByThrow(s: AsyncGenerator<i64>): Promise<void> throws Error {
  for await (const _x of s) throw new Error("stop");
}
async function waitFor(want: i64): Promise<i64> {
  for (let i = 0; i < 200 && closed.n.load() < want; i++) await sleep(2);
  return closed.n.load();
}
async function main() {
  for await (const _x of buffered(counting(), 4)) break;
  const c1 = await waitFor(1);
  await leaveByReturn(buffered(counting(), 4));
  const c2 = await waitFor(2);
  try {
    await leaveByThrow(buffered(counting(), 4));
  } catch (_e) {}
  const c3 = await waitFor(3);
  for await (const _x of mapStream(counting(), 2, slowDouble)) break;
  const c4 = await waitFor(4);
  await leaveByReturn(mapStream(counting(), 2, slowDouble));
  const c5 = await waitFor(5);
  try {
    await leaveByThrow(mapStream(counting(), 2, slowDouble));
  } catch (_e) {}
  const c6 = await waitFor(6);
  for await (const _x of mapStream(buffered(counting(), 2), 2, slowDouble)) break;
  const c7 = await waitFor(7);
  console.log(c1, c2, c3, c4, c5, c6, c7);
}
// case: map_concurrent_cancel_on_error
// expect: bad 2 true
// expect: 3 0 2
// expect: stop 3 true
// When one call throws, the calls still running are dropped where they wait, their finally blocks
// run, no further items are started, and the first error is thrown.
import { mapConcurrent } from "std:async";
class Boom {
  constructor(public why: string) {}
}
const started = new Atomic<i64>(0);
const finished = new Atomic<i64>(0);
const cleaned = new Atomic<i64>(0);
async function work(x: i64): Promise<i64> throws Boom {
  started.add(1);
  if (x === 2) {
    await sleep(20);
    throw new Boom("bad " + String(x));
  }
  try {
    await sleep(500);
    finished.add(1);
    return x * 10;
  } finally {
    cleaned.add(1);
  }
}
async function main() {
  const t0 = Date.now();
  try {
    await mapConcurrent([1, 2, 3, 4, 5], 3, work);
    console.log("unreachable");
  } catch (e) {
    console.log(e.why, Date.now() - t0 < 250);
  }
  await sleep(600);
  console.log(started.load(), finished.load(), cleaned.load());
  const t1 = Date.now();
  try {
    await mapConcurrent([1, 2, 3, 4], 3, async (x) => {
      if (x === 3) {
        await sleep(20);
        throw "stop " + String(x);
      }
      await sleep(500);
      return x;
    });
    console.log("unreachable");
  } catch (e) {
    console.log(e, Date.now() - t1 < 250);
  }
}
// case: map_concurrent_first_error_wins
// expect: first 0
// expect: sync 2
// The first error is rethrown while later throwing siblings are cancelled, and synchronous throws
// stop queued items when concurrency is 1.
import { mapConcurrent } from "std:async";
const lateThrew = new Atomic<i64>(0);
async function raceFail(x: i64): Promise<i64> throws string {
  if (x === 1) {
    await sleep(20);
    throw "first";
  }
  if (x === 2) {
    await sleep(150);
    lateThrew.add(1);
    throw "second";
  }
  await sleep(500);
  return x;
}
const seqStarted = new Atomic<i64>(0);
async function seqFail(x: i64): Promise<i64> throws string {
  seqStarted.add(1);
  if (x === 2) throw "sync";
  return x * 2;
}
async function main() {
  try {
    await mapConcurrent([1, 2, 3, 4], 3, raceFail);
  } catch (e) {
    await sleep(200);
    console.log(e, lateThrew.load());
  }
  try {
    await mapConcurrent([1, 2, 3, 4], 1, seqFail);
  } catch (e) {
    console.log(e, seqStarted.load());
  }
}
// case: map_concurrent_throws_all_ok
// expect: 10,20,30,40
// A throwing function that succeeds on every item returns all results in item order.
import { mapConcurrent } from "std:async";
class Boom {
  constructor(public why: string) {}
}
async function ten(x: i64): Promise<i64> throws Boom {
  await sleep(40 - x * 8);
  if (x < 0) throw new Boom("neg");
  return x * 10;
}
async function main() {
  try {
    const out = await mapConcurrent([1, 2, 3, 4], 2, ten);
    console.log(out.join(","));
  } catch (e) {
    console.log("unexpected", e.why);
  }
}
