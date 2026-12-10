// case: microtask_queue_order
// expect: sync
// expect: tick
// expect: microtask
// expect: immediate
// expect: timeout
// Each runs after the code that queued it: ticks, then microtasks, then immediates, then timers.
async function main(): Promise<void> {
  setTimeout(() => { console.log("timeout"); }, 10);
  setImmediate(() => { console.log("immediate"); });
  queueMicrotask(() => { console.log("microtask"); });
  process.nextTick(() => { console.log("tick"); });
  console.log("sync");
}
// case: microtask_queued_inside
// expect: tick 1
// expect: tick from tick
// expect: micro 1
// expect: micro 2
// expect: micro from tick
// A tick queued by a tick runs before the microtasks already queued; a microtask after them.
async function main(): Promise<void> {
  queueMicrotask(() => { console.log("micro 1"); });
  process.nextTick(() => {
    console.log("tick 1");
    queueMicrotask(() => { console.log("micro from tick"); });
    process.nextTick(() => { console.log("tick from tick"); });
  });
  queueMicrotask(() => { console.log("micro 2"); });
}
// case: microtask_between_timers
// expect: t1
// expect: m1
// expect: t2
// A microtask a timer's callback queues runs before the next timer due.
async function main(): Promise<void> {
  setTimeout(() => {
    console.log("t1");
    queueMicrotask(() => { console.log("m1"); });
  }, 5);
  setTimeout(() => { console.log("t2"); }, 5);
}
// case: microtask_while_awaiting
// expect: a
// expect: micro
// expect: b
async function main(): Promise<void> {
  queueMicrotask(() => { console.log("micro"); });
  console.log("a");
  await sleep(20);
  console.log("b");
}
// case: immediate_cleared_and_passed
// expect: cleared
// expect: passed 5 x
async function main(): Promise<void> {
  const i = setImmediate(() => { console.log("never"); });
  clearImmediate(i);
  setImmediate((n: i64, s: string) => { console.log("passed", n, s); }, 5, "x");
  console.log("cleared");
}
// case: microtask_async_callback
// expect: start
// expect: end
async function main(): Promise<void> {
  queueMicrotask(async () => {
    console.log("start");
    await sleep(5);
    console.log("end");
  });
}
// case: microtasks_sync_main
// expect: main returns
// expect: tick
// expect: micro
// A sync main queuing them runs on the async runtime, as one setting timers does.
function main(): void {
  queueMicrotask(() => { console.log("micro"); });
  process.nextTick(() => { console.log("tick"); });
  console.log("main returns");
}
// case: microtask_passes_nothing
// error: 'queueMicrotask' takes only the function to run
async function main(): Promise<void> { queueMicrotask((n: i64) => { console.log(n); }, 1); }
// case: immediate_no_function
// error: 'setImmediate' takes the function to run
async function main(): Promise<void> { setImmediate(); }
