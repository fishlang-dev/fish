// case: timers_promises_timeout
// mode: sim
// expect: waited true
// expect: hi
// expect: 2
// setTimeout from node:timers/promises waits, and gives the value it is given.
import { setTimeout } from "node:timers/promises";
async function main(): Promise<void> {
  const began = Date.now();
  await setTimeout(30);
  console.log("waited", Date.now() - began >= 30);
  console.log(await setTimeout(5, "hi"));
  const xs = await setTimeout(5, [1, 2]);
  console.log(xs.length);
}
// case: timers_promises_abort
// mode: sim
// expect: aborted This operation was aborted
// expect: aborted This operation was aborted
// expect: done 7
// A signal aborts the wait with an AbortError; one that never aborts lets it finish.
import { setTimeout } from "node:timers/promises";
async function main(): Promise<void> {
  const c = new AbortController();
  c.abort();
  try {
    await setTimeout(10000, undefined, { signal: c.signal.clone() });
    console.log("not aborted");
  } catch (e) {
    console.log("aborted", e.message);
  }
  try {
    await setTimeout(10000, "late", { signal: c.signal.clone() });
  } catch (e) {
    console.log("aborted", e.message);
  }
  const open = new AbortController();
  try {
    console.log("done", await setTimeout(5, 7, { signal: open.signal.clone() }));
  } catch (e) {}
}
// case: timers_promises_interval
// mode: sim
// expect: ticks 3
// expect: tick,tick
// setInterval yields on each tick until the loop breaks or its signal aborts.
import { setInterval } from "node:timers/promises";
async function main(): Promise<void> {
  let n = 0;
  for await (const _ of setInterval(5)) {
    n++;
    if (n === 3) break;
  }
  console.log("ticks", n);
  const stop = new AbortController();
  let seen: string[] = [];
  for await (const s of setInterval(5, "tick", { signal: stop.signal.clone() })) {
    seen.push(s);
    if (seen.length === 2) stop.abort();
  }
  console.log(seen.join(","));
}
// case: timers_promises_std
// mode: sim
// expect: 1
// The std: name reaches the same module.
import { setTimeout as delay } from "std:timers/promises";
async function main(): Promise<void> {
  console.log(await delay(1, 1));
}
