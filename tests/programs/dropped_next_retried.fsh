// case: dropped_next_retried_after_finally
// expect: fin w5
// expect: -1
// panic: async function resumed after a cancel finished it
// The loser of the race cancels what the generator awaits, so `work` leaves through its `finally`
// and is finished, while the generator stays at its `await`. The `next()` after it can't go on
// from a finished function, and says so.
async function work(k: i64): Promise<i64> {
  const name = `w${k}`;
  try {
    await sleep(300);
    console.log(`woke ${name}`);
    return k;
  } finally {
    console.log(`fin ${name}`);
  }
}
async function* ag(k: i64): AsyncGenerator<i64> {
  const got = await work(k);
  yield got;
}
async function tick(): Promise<i64> {
  await sleep(5);
  return -1;
}
async function first<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function main(): Promise<void> {
  let g = ag(5);
  console.log(await Promise.race([first(g), tick()]));
  console.log(await first(g));
}
// case: dropped_next_retried_after_inner_finally
// expect: fin w5
// expect: -1
// panic: async function resumed after a cancel finished it
// The function with the `finally` is two calls down, under one that has none and stays paused.
async function work(k: i64): Promise<i64> {
  const name = `w${k}`;
  try {
    await sleep(300);
    return k;
  } finally {
    console.log(`fin ${name}`);
  }
}
async function mid(k: i64): Promise<i64> {
  const tag = `m${k}`;
  const v = await work(k);
  console.log(tag);
  return v + 100;
}
async function* ag(k: i64): AsyncGenerator<i64> {
  const got = await mid(k);
  yield got;
}
async function tick(): Promise<i64> {
  await sleep(5);
  return -1;
}
async function first<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function main(): Promise<void> {
  let g = ag(5);
  console.log(await Promise.race([first(g), tick()]));
  console.log(await first(g));
}
// case: dropped_next_retried_after_finally_release
// mode: release
// expect: fin w5
// expect: -1
// panic: async function resumed after a cancel finished it
// Cancelled at its second `await`: an optimized build must not go on from either.
async function work(k: i64): Promise<i64> {
  const name = `w${k}`;
  try {
    await yieldNow();
    const part = `p${k}`;
    await sleep(300);
    console.log(`woke ${name} ${part}`);
    return k;
  } finally {
    console.log(`fin ${name}`);
  }
}
async function* ag(k: i64): AsyncGenerator<i64> {
  const got = await work(k);
  yield got;
}
async function tick(): Promise<i64> {
  await sleep(5);
  return -1;
}
async function first<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function main(): Promise<void> {
  let g = ag(5);
  console.log(await Promise.race([first(g), tick()]));
  console.log(await first(g));
}
// case: dropped_next_retried_after_combined_finally
// expect: fin w5
// expect: fin w15
// expect: timeout
// panic: async function resumed after a cancel finished it
// Both functions a `Promise.all` waits on are cancelled, by a timeout around the `next()`; the
// generator sits in a box, and its inner one is polled through it.
import { withTimeout, TimeoutError } from "std:async";
async function work(k: i64): Promise<i64> {
  const name = `w${k}`;
  try {
    await sleep(300);
    return k;
  } finally {
    console.log(`fin ${name}`);
  }
}
async function* inner(k: i64): AsyncGenerator<i64> {
  const both = await Promise.all([work(k), work(k + 10)]);
  yield both[0] + both[1];
}
async function* ag(k: i64): AsyncGenerator<i64> {
  let g = inner(k);
  for await (const v of g) yield v * 2;
}
async function first(g: Mut<Dyn<AsyncGenerator<i64>>>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function main(): Promise<void> {
  let g: Dyn<AsyncGenerator<i64>> = ag(5);
  try {
    console.log(await withTimeout(first(g), 5));
  } catch (e) {
    console.log("timeout");
  }
  console.log(await first(g));
}
// case: dropped_next_retried_after_cancel_before_the_try
// expect: drop w5
// expect: -1
// panic: async function resumed after a cancel finished it
// A cancel at an await before the `try` finishes the function too: its locals drop once and its
// `finally`, never entered, does not run.
class D {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log(`drop ${this.name}`); }
}
async function tick(ms: i64): Promise<i64> {
  await sleep(ms);
  return -1;
}
async function first<G extends AsyncGenerator<i64>>(g: Mut<G>): Promise<i64> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return -2;
}
async function work(k: i64, ms: i64): Promise<i64> {
  const d = new D(`w${k}`);
  await sleep(ms);
  try {
    await sleep(1);
    return k;
  } finally {
    console.log(`fin ${k}`);
  }
}
async function* ag(k: i64): AsyncGenerator<i64> {
  const got = await work(k, 300);
  yield got;
  yield got + 1;
}
async function main(): Promise<void> {
  let g = ag(5);
  console.log(await Promise.race([first(g), tick(5)]));
  console.log(await first(g));
  console.log("end");
}
