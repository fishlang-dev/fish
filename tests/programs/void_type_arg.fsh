// case: sync_generic_void_inferred_and_explicit
// expect: sync named
// expect: sync named
// expect: sync arrow
// expect: sync block
// expect: local void
// expect: 42
function syncNamed(): void {
  console.log("sync named");
}
function runSync<T>(fn: () => T): T {
  return fn();
}
function runSyncWithLocal<T>(fn: () => T): T {
  const x = fn();
  let y: T = x;
  return y;
}
function main(): void {
  runSync(syncNamed);
  runSync<void>(syncNamed);
  runSync(() => console.log("sync arrow"));
  runSync(() => {
    console.log("sync block");
  });
  runSyncWithLocal(() => console.log("local void"));
  console.log(runSync(() => 42));
}

// case: async_generic_void_inferred_and_explicit
// expect: async work
// expect: async work
// expect: async arrow
// expect: async held
// expect: 99
async function asyncWork(): Promise<void> {
  await sleep(1);
  console.log("async work");
}
async function runAsync<T>(fn: () => Promise<T>): Promise<T> {
  return await fn();
}
async function runAsyncHeld<T>(fn: () => Promise<T>): Promise<T> {
  const v: T = await fn();
  await sleep(1);
  return v;
}
async function main(): Promise<void> {
  await runAsync(asyncWork);
  await runAsync<void>(asyncWork);
  await runAsync(async () => {
    await sleep(1);
    console.log("async arrow");
  });
  await runAsyncHeld(async () => {
    await sleep(1);
    console.log("async held");
  });
  console.log(
    await runAsync(async () => {
      await sleep(1);
      return 99;
    }),
  );
}

// case: with_timeout_void_callback
// expect: done 5
// expect: done 5
// expect: timed out true
// expect: after
import { withTimeout, withTimeoutVoid, TimeoutError } from "std:async";
async function task(ms: i64): Promise<void> {
  await sleep(ms);
  console.log("done", ms);
}
async function main(): Promise<void> {
  try {
    await withTimeout(task(5), 1000);
    await withTimeout<void>(task(5), 1000);
    await withTimeout(task(300), 20);
  } catch (e) {
    console.log("timed out", e instanceof TimeoutError);
  }
  try {
    await withTimeoutVoid(task(300), 20);
  } catch (_e) {}
  await sleep(350);
  console.log("after");
}

// case: void_function_rejects_value_return
function f(): void {
  return 42; // error: type 'i64' is not assignable to return type 'void'
}
function main(): void {
  f();
}

// case: async_void_function_rejects_value_return
async function f(): Promise<void> {
  return 42; // error: type 'i64' is not assignable to return type 'void'
}
async function main(): Promise<void> {
  await f();
}
