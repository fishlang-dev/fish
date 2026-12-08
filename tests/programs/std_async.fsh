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
