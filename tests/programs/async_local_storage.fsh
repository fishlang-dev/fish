// case: als_run
// expect: none
// expect: a
// expect: inner b
// expect: a again
// expect: 7 none
// expect: none
// expect: 42
import { AsyncLocalStorage } from "node:async_hooks";
const request = new AsyncLocalStorage<string>();
const depth = new AsyncLocalStorage<i64>();
function show(): string {
  return request.getStore() ?? "none";
}
function main() {
  console.log(show());
  request.run("a", () => {
    console.log(show());
    request.run("b", () => console.log("inner " + show()));
    console.log(show() + " again");
    depth.run(7, () => console.log(depth.getStore() ?? 0, show() === "a" ? "none" : "wrong"));
  });
  console.log(show());
  console.log(request.run("c", () => 40 + (show() === "c" ? 2 : 0)));
}
// case: als_nested_storages
// expect: a 1
// expect: a 2
// expect: b 2
import { AsyncLocalStorage } from "async_hooks";
const name = new AsyncLocalStorage<string>();
const level = new AsyncLocalStorage<i64>();
function both(): string {
  return (name.getStore() ?? "-") + " " + String(level.getStore() ?? 0);
}
function main() {
  name.run("a", () => level.run(1, () => {
    console.log(both());
    level.run(2, () => {
      console.log(both());
      name.run("b", () => console.log(both()));
    });
  }));
}
// case: als_async
// expect: before a
// expect: after a
// expect: inner b
// expect: back a
// expect: 3 none
import { AsyncLocalStorage } from "node:async_hooks";
const request = new AsyncLocalStorage<string>();
function show(): string {
  return request.getStore() ?? "none";
}
async function main(): Promise<void> {
  const tag = "a";
  const n = await request.run(tag, async () => {
    console.log("before " + show());
    await sleep(5);
    console.log("after " + show());
    await request.run("b", async () => {
      await sleep(1);
      console.log("inner " + show());
    });
    console.log("back " + show());
    return 3;
  });
  console.log(n, show());
}
// case: als_spawned
// expect: start a
// expect: start b
// expect: end a
// expect: end b
// expect: outside none
// expect: none
import { AsyncLocalStorage } from "node:async_hooks";
const request = new AsyncLocalStorage<string>();
async function handle(delay: i64): Promise<void> {
  console.log("start " + (request.getStore() ?? "none"));
  await sleep(delay);
  console.log("end " + (request.getStore() ?? "none"));
}
async function serveOne(id: string, delay: i64): Promise<void> {
  await request.run(id, async () => {
    await handle(delay);
  });
}
async function main(): Promise<void> throws TaskPanic {
  const a = spawn(serveOne("a", 400));
  await sleep(50);
  const b = spawn(serveOne("b", 800));
  const outside = spawn(handleOutside());
  await a.join();
  await b.join();
  await outside.join();
  console.log(request.getStore() ?? "none");
}
async function handleOutside(): Promise<void> {
  await sleep(1200);
  console.log("outside " + (request.getStore() ?? "none"));
}
// case: als_spawned_outlives_run
// expect: run over none
// expect: 1 x
// expect: 2 x
import { AsyncLocalStorage } from "node:async_hooks";
const request = new AsyncLocalStorage<string>();
async function inner(): Promise<void> {
  await sleep(1);
  console.log("2 " + (request.getStore() ?? "none"));
}
async function outer(): Promise<void> throws TaskPanic {
  await sleep(10);
  console.log("1 " + (request.getStore() ?? "none"));
  await spawn(inner()).join();
}
async function main(): Promise<void> throws TaskPanic {
  const h = await request.run("x", async () => spawn(outer()));
  console.log("run over " + (request.getStore() ?? "none"));
  await h.join();
}
// case: als_many
// expect: 200 200
// expect: -1
import { AsyncLocalStorage } from "node:async_hooks";
const request = new AsyncLocalStorage<i64>();
const right = new Atomic(0);
async function check(n: i64): Promise<void> {
  await sleep(n % 7);
  if (request.getStore() === n) right.add(1);
}
async function main(): Promise<void> throws TaskPanic {
  let handles: JoinHandle<void>[] = [];
  for (let n = 0; n < 200; n++) handles.push(await request.run(n, async () => spawn(check(n))));
  let seen = 0;
  for (let n = 0; n < 200; n++) seen += request.run(n, () => request.getStore() === n ? 1 : 0);
  while (handles.length > 0) await handles.pop()!.join();
  console.log(right.load(), seen);
  console.log(request.getStore() ?? -1);
}
// case: als_together
// panic: AsyncLocalStorage runs awaited together in one task, as by Promise.all, would see each other's stores; spawn each one as a task of its own
import { AsyncLocalStorage } from "node:async_hooks";
const request = new AsyncLocalStorage<string>();
async function main(): Promise<void> {
  await Promise.all([request.run("a", async () => {
    await sleep(1);
  }), request.run("b", async () => {
    await sleep(30);
  })]);
}
// case: als_shared
// expect: req-1 2
import { AsyncLocalStorage } from "node:async_hooks";
type Context = { id: string; tries: Atomic<i64> };
function main() {
  const context = new AsyncLocalStorage<shared<Context>>();
  const c = shared<Context>({ id: "req-1", tries: new Atomic(1) });
  context.run(c.clone(), () => {
    const now = context.getStore()!;
    now.tries.add(1);
  });
  console.log(c.id, c.tries.load());
}
// case: als_not_copy
// error: an AsyncLocalStorage's store must be a type that copies or a 'shared<T>', since 'getStore' gives a copy, and a '{ id: string }' doesn't copy; hold it as 'AsyncLocalStorage<shared<{ id: string }>>'
import { AsyncLocalStorage } from "node:async_hooks";
function main() {
  const als = new AsyncLocalStorage<{ id: string }>();
  console.log(als.getStore() === undefined);
}
// case: als_promise_callback
// error: this callback gives a Promise, which runs only once awaited, after 'run' has ended; write it as an async arrow, as in 'als.run(store, async () => await work())'
import { AsyncLocalStorage } from "node:async_hooks";
const als = new AsyncLocalStorage<string>();
async function work(): Promise<i64> {
  await sleep(1);
  return 1;
}
async function main(): Promise<void> {
  const n = await als.run("a", () => work());
  console.log(n);
}
// case: als_null_store
// expect: null
// expect: a
// A run whose store is null hides the store of the run around it.
import { AsyncLocalStorage } from "node:async_hooks";
const user = new AsyncLocalStorage<string | null>();
function main() {
  user.run("a", () => {
    user.run(null, () => console.log(user.getStore()));
    console.log(user.getStore());
  });
}
