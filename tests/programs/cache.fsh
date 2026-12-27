// case: cache_lru
// expect: 1
// expect: true false true 2
// expect: true
// expect: false 2 0
// Past max entries the least recently used goes; a get counts as a use, a has doesn't.
import { Cache } from "std:cache";
function main() {
  let c = new Cache<string, i64>({ max: 2 });
  c.set("a", 1);
  c.set("b", 2);
  console.log(c.get("a"));
  c.set("c", 3);
  console.log(c.has("a"), c.has("b"), c.has("c"), c.size);
  console.log(c.delete("a"));
  c.clear();
  console.log(c.has("c"), c.max, c.ttl);
}
// case: cache_ttl
// expect: v x
// expect: true x true
// An entry older than its ttl is gone; a ttl given to set overrides the cache's, 0 meaning never.
import { Cache } from "std:cache";
async function main(): Promise<void> {
  const t = new Cache<string, string>({ ttl: 30 });
  t.set("k", "v");
  t.set("forever", "x", { ttl: 0 });
  console.log(t.get("k"), t.get("forever"));
  await sleep(60);
  console.log(t.get("k") === undefined, t.get("forever"), !t.has("k"));
}
// case: cache_sweep
// expect: 48
// Expired entries are swept once the table has doubled since the last sweep.
import { Cache } from "std:cache";
async function main(): Promise<void> {
  const c = new Cache<i64, i64>({ ttl: 200 });
  for (let i = 0; i < 2000; i++) c.set(i, i);
  await sleep(300);
  for (let i = 2000; i < 2048; i++) c.set(i, i);
  console.log(c.size);
}
// case: cache_get_or_set
// expect: 7 7
// expect: [1,2] 1 2
// A sync loader runs only on a miss, and its value is stored.
import { Cache } from "std:cache";
function main() {
  const s = new Cache<string, i64>();
  console.log(s.getOrSet("n", () => 7), s.getOrSet("n", () => 8));
  const lists = new Cache<string, i64[]>();
  let calls = 0;
  const first = lists.getOrSet("l", () => {
    calls += 1;
    return [1, 2];
  });
  const again = lists.getOrSet("l", () => [3]);
  console.log(JSON.stringify(again), calls, first.length);
}
// case: cache_get_or_set_async_loader
// error: argument of type '() => Promise<i64>' is not assignable to parameter of type '() => i64'
import { Cache } from "std:cache";
async function main() {
  const c = new Cache<string, i64>();
  console.log(await c.getOrSet("a", async () => { return 1; }));
}
// case: cache_stampede
// expect: user 1
// expect: user 1
// expect: user 1
// expect: user 1
// expect: user 1
// expect: loads 1
// expect: user 1
// Callers missing one key together run one load and all get its value; a later caller gets it
// from the cache without loading.
import { Cache } from "std:cache";
async function slowLoad(id: i64): Promise<string> {
  await sleep(50);
  return "user " + String(id);
}

async function main(): Promise<void> throws TaskPanic {
  const all = shared({ cache: new Cache<i64, string>(), started: new Atomic(0) });
  let tasks: JoinHandle<string>[] = [];
  for (let i = 0; i < 5; i++) {
    const mine = all.clone();
    const counter = all.clone();
    tasks.push(spawn(async () => {
      const got = await mine.cache.getOrSetAsync(1, (async () => {
        counter.started.add(1);
        return await slowLoad(1);
      })());
      return got;
    }));
  }
  while (tasks.length > 0) {
    const got = await tasks.shift()!.join();
    console.log(got);
  }
  console.log("loads", all.started.load());
  const later = await all.cache.getOrSetAsync(1, slowLoad(2));
  console.log(later);
}
// case: cache_dropped_load
// expect: first dropped
// expect: second
// expect: second
// A load dropped before it ends hands the key to a waiting caller, whose own load runs.
import { Cache } from "std:cache";
async function slowLoad(label: string, ms: i64): Promise<string> {
  await sleep(ms);
  return label;
}

async function main(): Promise<void> throws TaskPanic {
  const s = shared({ cache: new Cache<string, string>() });
  const first = s.clone();
  const second = s.clone();
  const a = spawn(async () => {
    const r = await Promise.race([first.cache.getOrSetAsync("k", slowLoad("first", 1000)), sleep(30)]);
    return r === null ? "first dropped" : r;
  });
  await sleep(10);
  const b = spawn(async () => await second.cache.getOrSetAsync("k", slowLoad("second", 20)));
  const ra = await a.join();
  const rb = await b.join();
  console.log(ra);
  console.log(rb);
  console.log(s.cache.get("k"));
}
// case: cache_null_value
// expect: 1 1 true null
// A null the loader gave is kept, not loaded again.
import { Cache } from "std:cache";
async function find(loads: Ref<Atomic<i64>>): Promise<string | null> {
  loads.add(1);
  return null;
}
async function main() {
  const users = new Cache<string, string | null>();
  const loads = shared({ plain: new Atomic(0), later: new Atomic(0) });
  for (let i = 0; i < 3; i++) {
    const n = loads.clone();
    users.getOrSet("a", (): string | null => {
      n.plain.add(1);
      return null;
    });
    await users.getOrSetAsync("b", find(loads.later));
  }
  console.log(loads.plain.load(), loads.later.load(), users.has("a"), users.get("b"));
}
