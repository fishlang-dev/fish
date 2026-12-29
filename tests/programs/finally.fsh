// case: finally_break_swallows
// A finally that breaks swallows an error, and what the error's path moved stays moved.
class O { constructor(public n: i64) {} }
export function take(o: O) { print("took") }
export function f(n: i64): void throws i64 { if (n > 0) throw n }
export function g(c: boolean): void throws i64 {
  const o = new O(1)
  while (true) {
    try { if (c) { take(o); throw 1 } } finally { break }
  }
  print(o.n)
}
function main() throws i64 { g(true) }
// error: 'o.n' can't be used here because 'o' was moved

// case: finally_inner_catch_stays_inside
// A way out that doesn't leave the try doesn't reach its finally.
class O { constructor(public n: i64) {} }
function take(o: O) {}
function f(n: i64): void throws i64 { if (n > 0) throw n }
function main() {
  let o = new O(1)
  try {
    try { take(o); f(1); o = new O(3) } catch (e) { o = new O(2) }
  } finally {
    print(o.n)
  }
}
// expect: 2

// case: finally_inner_break_stays_inside
// A way out that doesn't leave the try doesn't reach its finally.
class O { constructor(public n: i64) {} }
function take(o: O) {}
function main() {
  let o = new O(1)
  try {
    for (let i = 0; i < 1; i++) { take(o); break }
    o = new O(2)
  } finally {
    print(o.n)
  }
}
// expect: 2

// case: finally_labeled_valid
// A labeled break through a catch, its finally and an outer finally, after which the variable is usable.
class O { constructor(public n: i64) {} }
function take(o: O) { print("took") }
function f(n: i64): void throws i64 { if (n > 0) throw n }
function main() {
  const o = new O(1)
  outer: for (let i = 0; i < 2; i++) {
    for (let j = 0; j < 2; j++) {
      try {
        try { f(0); if (j === 1) break outer } catch (e) {} finally { print("b") }
      } finally { print("c") }
    }
  }
  print("ok", o.n)
}
// expect: b
// expect: c
// expect: b
// expect: c
// expect: ok 1

// case: finally_move_break
// Or where a break through it lands.
class O { constructor(public n: i64) {} }
export function take(o: O) { print("took", o.n) }
function main() {
  const o = new O(5)
  while (true) {
    try {
      break
    } finally {
      take(o)
    }
  }
  print("after loop", o.n)
}
// error: 'o.n' can't be used here because 'o' was moved

// case: finally_move_raise
// What a finally moves is gone where an error it passes on is caught.
class O { constructor(public n: i64) {} }
export function take(o: O) { print("took", o.n) }
function fail(): void throws i64 { throw 1 }
function main() {
  const o = new O(5)
  try {
    try {
      fail()
    } finally {
      take(o)
    }
  } catch (e) {
    print("catch uses", o.n)
  }
}
// error: 'o.n' can't be used here because 'o' was moved

// case: finally_move_return
// Or in a finally a return passes through next.
class O { constructor(public n: i64) {} }
export function take(o: O) { print("took", o.n) }
function f(): i64 {
  const o = new O(5)
  try {
    try {
      return 1
    } finally {
      take(o)
    }
  } finally {
    print("outer finally", o.n)
  }
}
function main() { print(f()) }
// error: 'o.n' can't be used here because 'o' was moved

// case: finally_return_nested
// A finally that returns carries what its way in moved into the next finally.
class O { constructor(public n: i64) {} }
export function take(o: O) { print("took") }
export function f(n: i64): void throws i64 { if (n > 0) throw n }
export function g(c: boolean): i64 throws i64 {
  const o = new O(1)
  try {
    try { if (c) { take(o); f(1) } } finally { return 1 }
  } finally { print(o.n) }
}
function main() throws i64 { print(g(true)) }
// error: 'o.n' can't be used here because 'o' was moved

// case: finally_revives_after_throw
// A finally that gives a moved variable a new value makes it usable where its way out lands.
class O { constructor(public n: i64) {} }
function take(o: O) {}
function f(n: i64): void throws i64 { if (n > 0) throw n }
function main() {
  let o = new O(1)
  try {
    try { take(o); f(1) } finally { o = new O(2) }
  } catch (e) { print(o.n) }
}
// expect: 2

// case: finally_revives_after_break
// A finally that gives a moved variable a new value makes it usable where its way out lands.
class O { constructor(public n: i64) {} }
function take(o: O) {}
function main() {
  let o = new O(1)
  while (true) {
    try { take(o); break } finally { o = new O(2) }
  }
  print(o.n)
}
// expect: 2

// case: finally_moved_before_throw_in_loop
// A finally that gives a moved variable a new value makes it usable where its way out lands.
class O { constructor(public n: i64) {} }
function take(o: O) {}
function g(c: boolean): void throws i64 {
  const o = new O(1)
  while (true) {
    try { if (c) { take(o); throw 1 } break } finally { print("fin") }
  }
  print(o.n)
}
function main() throws i64 { g(false) }
// expect: fin
// expect: 1

// case: finally_revives_after_return
// A finally that gives a moved variable a new value makes it usable where its way out lands.
class O { constructor(public n: i64) {} }
function take(o: O) {}
function f(): i64 {
  let o = new O(1)
  try {
    try { take(o); return 1 } finally { o = new O(2) }
  } finally { print(o.n) }
}
function main() { print(f()) }
// expect: 2
// expect: 1

// case: finally_three_raise
// A raise through two finallies reaches the catch with what both moved.
class O { constructor(public n: i64) {} }
export function take(o: O) { print("took") }
export function f(n: i64): void throws i64 { if (n > 0) throw n }
function main() {
  const o = new O(1)
  try {
    try { try { if (o.n > 0) { take(o); f(1) } } finally { print("a") } } finally { print("b") }
  } catch (e) { print(o.n) }
}
// error: 'o.n' can't be used here because 'o' was moved

// case: finally_three_return
// A return through three levels carries their moves to the outermost finally.
class O { constructor(public n: i64) {} }
export function take(o: O) { print("took") }
export function f(n: i64): void throws i64 { if (n > 0) throw n }
export function g(): i64 {
  const o = new O(1)
  try {
    try { try { f(0); if (o.n > 0) { take(o); return 1 } } finally { print("a") } } catch (e) {} finally { print("b") }
  } finally { print("c", o.n) }
  return 0
}
function main() {}
// error: 'o.n' can't be used here because 'o' was moved

// case: finally_await_in_try
// expect: work 1
// expect: release
// expect: got 1
// expect: release
// expect: caught boom
async function work(n: i64): Promise<i64> throws string {
  await sleep(1);
  if (n < 0) throw "boom";
  return n;
}
async function run(n: i64): Promise<i64> throws string {
  try {
    const v = await work(n);
    console.log("work", v);
    return v;
  } finally {
    console.log("release");
  }
}
async function main(): Promise<void> throws string {
  const a = await run(1);
  console.log("got", a);
  try {
    const b = await run(-1);
    console.log("not here", b);
  } catch (e) {
    console.log("caught " + e);
  }
}

// case: finally_cancelled_await
// expect: slow cleanup
// expect: fast
async function slow(): Promise<string> {
  try {
    await sleep(10000);
    return "slow";
  } finally {
    console.log("slow cleanup");
  }
}
async function fast(): Promise<string> {
  await sleep(10);
  return "fast";
}
async function main() {
  const w = await Promise.race([slow(), fast()]);
  console.log(w);
}

// case: finally_cancelled_nested
// expect: inner
// expect: outer
// expect: done
async function inner(): Promise<void> {
  try {
    await sleep(10000);
  } finally {
    console.log("inner");
  }
}
async function outer(): Promise<void> {
  try {
    await inner();
  } finally {
    console.log("outer");
  }
}
async function tick(): Promise<void> {
  await sleep(10);
}
async function main() {
  await Promise.race([outer(), tick()]);
  console.log("done");
}

// case: finally_cancelled_in_a_loop_whose_generator_throws
// expect: a
// expect: fin
// expect: closed
// expect: -1
// expect: a
// expect: fin
// expect: closed
// expect: timeout
import { withTimeout } from "std:async";
function* rows(): Generator<string> throws Error {
  try {
    yield "a";
    yield "b";
  } finally {
    console.log("fin");
    throw new Error("late");
  }
}
class Job { constructor(public id: string) {} }
async function run(): Promise<i64> {
  let jobs: Job[] = [];
  let job = new Job("a job named with well over thirty characters");
  try {
    for (const x of rows()) {
      jobs.push(job);
      console.log(x);
      await sleep(10000);
      job = new Job(x);
    }
  } catch (e) {
    console.log("failed at", job.id);
  } finally {
    console.log("closed");
  }
  return jobs.length as i64;
}
async function late(): Promise<i64> {
  await sleep(10);
  return -1;
}
async function main() {
  console.log(await Promise.race([run(), late()]));
  try {
    console.log(await withTimeout(run(), 10));
  } catch (e) {
    console.log("timeout");
  }
}

// case: finally_cancelled_in_a_loop_whose_generator_throws_goes_no_further
// expect: fin 1
// expect: inner fin 1
// expect: around 1
// expect: done
// expect: fin 1
// expect: fin 2
// expect: caught late 2
// expect: around 2
// expect: done
function* rows(n: i64, kept: Mut<string[]>): Generator<string> throws Error {
  try {
    yield "a";
    yield "b";
  } finally {
    kept.push("closed");
    console.log("fin", n);
    throw new Error(`late ${n}`);
  }
}
async function poll(): Promise<void> {
  let n = 0;
  while (true) {
    n++;
    try {
      let kept: string[] = [];
      try {
        try {
          for (const _x of rows(n, kept)) await sleep(10000);
        } finally {
          console.log("inner fin", n);
        }
      } catch (e) {
        console.log("caught", e.message);
      }
      console.log("after", n);
    } finally {
      console.log("around", n);
    }
  }
}
async function left(): Promise<void> {
  let n = 1;
  let one: string[] = [];
  let two: string[] = [];
  try {
    try {
      for (const _x of rows(2, two)) {
        try {
          for (const _y of rows(1, one)) await sleep(10000);
        } finally {
          n++;
          break;
        }
      }
    } catch (e) {
      console.log("caught", e.message);
    }
  } finally {
    console.log("around", n);
  }
}
async function tick(): Promise<void> {
  await sleep(10);
}
async function main() {
  await Promise.race([poll(), tick()]);
  console.log("done");
  await Promise.race([left(), tick()]);
  console.log("done");
}

// case: finally_await_in_finally
async function one(): Promise<i64> {
  return 1;
}
async function main() {
  try {
    console.log("a");
  } finally {
    await one();
  }
}
// error: 'await' statements in a 'finally' are not supported yet

// case: finally_generator_dropped
// expect: 1
// expect: cleanup
// expect: after
function* count(): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log("cleanup");
  }
}
function first() {
  let g = count();
  const a = g.next();
  if (a.done === false) console.log(a.value);
}
function main() {
  first();
  console.log("after");
}

// case: finally_generator_dropped_unstarted
// expect: after
// A generator dropped before it started never entered its `try`.
function* count(): Generator<i64> {
  try {
    yield 1;
  } finally {
    console.log("cleanup");
  }
}
function make() {
  const g = count();
}
function main() {
  make();
  console.log("after");
}

// case: finally_generator_dropped_finished
// expect: 1
// expect: cleanup
// expect: after
// A generator that ran to its end already ran its `finally`, and its drop doesn't run it again.
function* count(): Generator<i64> {
  try {
    yield 1;
  } finally {
    console.log("cleanup");
  }
}
function main() {
  for (const n of count()) console.log(n);
  console.log("after");
}

// case: finally_uses_what_return_moved
// error: returning it hands it to the caller; return 'out.clone()' to keep a copy
function run(): string[] {
  const out = ["a"];
  try {
    return out;
  } finally {
    console.log(out);
  }
}
function main() {
  console.log(run());
}

// case: finally_uses_a_field_return_moved
// error: 'r.xs' was moved, so it can't be used here
type R = { xs: string[]; n: i64 };
function run(r: R): string[] {
  for (let i: i64 = 0; i < 3; i++) {
    try {
      if (i === 1) return r.xs;
    } finally {
      console.log(r.xs);
    }
  }
  return [];
}
function main() {
  console.log(run({ xs: ["a"], n: 1 }));
}

// case: finally_replaces_a_returned_value
// expect: [ 'b' ]
// expect: 1
// expect: [ 'c' ]
function other(): string[] {
  const out = ["a"];
  try {
    return out;
  } finally {
    return ["b"];
  }
}
function copied(): string[] {
  const out = ["c"];
  try {
    return out.clone();
  } finally {
    console.log(out.length);
  }
}
function main() {
  console.log(other());
  console.log(copied());
}

// case: finally_cancelled_reads_a_dropped_value
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
// error: a task cancelled at this 'await' leaves from here: what it holds is dropped, and each 'finally' around it runs
async function work(): Promise<void> {
  let z: Ref<string>[] = [];
  try {
    {
      const v = ["value".repeat(9)];
      z.push(v[0]);
      await sleep(100);
      z = [];
    }
  } finally {
    console.log(z);
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_cancelled_outer_reads_a_dropped_value
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
async function work(): Promise<void> {
  let z: Ref<string>[] = [];
  try {
    try {
      const v = ["value".repeat(9)];
      z.push(v[0]);
      await sleep(100);
      z = [];
    } finally {
      console.log("inner");
    }
  } finally {
    const show = () => console.log(z);
    show();
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_cancelled_reads_a_moved_value
// error: 'z' was moved, so it can't be used here
// error: a task cancelled at this 'await' leaves from here
async function grown(z: string[]): Promise<string[]> {
  await sleep(100);
  return [...z, "more"];
}

async function work(): Promise<void> {
  let z = ["value".repeat(9)];
  try {
    z = await grown(z);
  } finally {
    console.log(z);
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_cancelled_before_a_value
// error: 'z' is used before being assigned
// error: a task cancelled at this 'await' leaves from here
async function work(): Promise<void> {
  let z: string[];
  try {
    await sleep(100);
    z = ["value"];
  } finally {
    console.log(z);
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_generator_dropped_reads_a_dropped_value
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
// error: a generator ended at this 'yield' leaves from here: what it holds is dropped, and each 'finally' around it runs
function* steps(): Generator<i64> {
  let z: Ref<string>[] = [];
  try {
    {
      const v = ["value".repeat(9)];
      z.push(v[0]);
      yield 1;
      z = [];
    }
  } finally {
    console.log(z);
  }
}

function main(): void {
  for (const n of steps()) {
    console.log(n);
    break;
  }
}

// case: finally_cancelled_reads_what_lives
// expect: [ 'value' ] [ 'value' ]
// expect: []
// expect: done
async function outside(): Promise<void> {
  const v = ["value"];
  let z: Ref<string>[] = [];
  try {
    z.push(v[0]);
    await sleep(100);
  } finally {
    console.log(z, v);
  }
}

// The finally gives 'z' a value before it reads it, and what is read after the try is never reached.
async function replaced(): Promise<void> {
  let z: Ref<string>[] = [];
  let y: Ref<string>[] = [];
  try {
    {
      const v = ["value"];
      z.push(v[0]);
      y.push(v[0]);
      await sleep(100);
      z = [];
      y = [];
    }
  } finally {
    z = [];
    console.log(z);
  }
  console.log(y);
}

async function main(): Promise<void> {
  await Promise.race([outside(), sleep(10)]);
  await Promise.race([replaced(), sleep(10)]);
  console.log("done");
}

// case: finally_generator_outlives_what_it_reads
// error: 's' doesn't live long enough: 'g' still borrows it after its block ends
// error: 'g' is dropped after that, and a 'finally' in a generator it holds may still read it
function* ends(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

function main(): void {
  const w = "w".repeat(30);
  let g = ends(w);
  {
    const s = "s".repeat(30);
    g = ends(s);
    g.next();
  }
}

// case: finally_generator_outlives_what_a_loop_in_it_reads
// error: 's' doesn't live long enough: 'g' still borrows it after its block ends
// error: 'g' is dropped after that, and a 'finally' in a generator it holds may still read it
function* ends(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

function* each(text: Ref<string>): Generator<i64> {
  for (const n of ends(text)) yield n;
}

function main(): void {
  const w = "w".repeat(30);
  let g = each(w);
  {
    const s = "s".repeat(30);
    g = each(s);
    g.next();
  }
}

// case: finally_generator_outlives_what_it_hands_on
// error: 's' doesn't live long enough: 'g' still borrows it after its block ends
// error: 'g' is dropped after that, and a 'finally' in a generator it holds may still read it
function* ends(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

function* all(text: Ref<string>): Generator<i64> {
  yield* ends(text);
}

function main(): void {
  const w = "w".repeat(30);
  let g = all(w);
  {
    const s = "s".repeat(30);
    g = all(s);
    g.next();
  }
}

// case: finally_generator_outlives_what_a_call_reads
// error: 's' doesn't live long enough: 'g' still borrows it after its block ends
// error: 'g' is dropped after that, and a 'finally' in a generator it holds may still read it
function* ends(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    show(text);
  }
}

function show(text: Ref<string>): void {
  console.log(text);
}

function main(): void {
  const w = "w".repeat(30);
  let g = ends(w);
  {
    const s = "s".repeat(30);
    g = ends(s);
    g.next();
  }
}

// case: finally_generator_in_an_array_outlives_what_it_reads
// error: 's' doesn't live long enough: 'gs' still borrows it after its block ends
function* ends(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

function main(): void {
  const w = "w".repeat(30);
  let gs = [ends(w)];
  {
    const s = "s".repeat(30);
    let g = ends(s);
    g.next();
    gs.push(g);
  }
  console.log(gs.length);
}

// case: finally_generator_reads_a_changed_array
// error: 's' doesn't live long enough: 'zs' still borrows it after its block ends
// error: 'g' is dropped after that, and a 'finally' in a generator it holds may still read it
function* ends(texts: Ref<Ref<string>[]>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(texts.length, texts[0]!);
  }
}

function main(): void {
  let zs: Ref<string>[] = [];
  let g = ends(zs);
  g.next();
  {
    const s = "a string long enough for the heap".toUpperCase();
    zs.push(s);
  }
}

// case: finally_generator_reads_an_element_of_a_grown_array
// error: cannot change 'zs' while 'g' borrows 'zs[...]' and is used later
// error: 'g' is dropped at the end of its block, and a 'finally' in a generator it holds may still read 'zs[...]'
function* ends(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

function main(): void {
  let zs = ["a".repeat(30)];
  let g = ends(zs[0]);
  g.next();
  for (let i = 0; i < 20; i++) zs.push("b".repeat(30));
}

// case: finally_generator_dropped_reads_what_lives
// expect: 1
// expect: broken
// expect: 1
// expect: broken
// expect: returned
// expect: 2
// expect: done
// expect: inner
// expect: 2
// expect: owned
// expect: fixed
function* ends(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

function* plain(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
    yield text.length as i64;
  } finally {
    console.log("fixed");
  }
}

function* owned(text: string): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log(text);
  }
}

function main(): void {
  for (let i = 0; i < 2; i++) {
    const s = "bro" + "ken";
    for (const n of ends(s)) {
      console.log(n);
      break;
    }
  }
  let xs = ["return" + "ed"];
  let g = ends(xs[0]);
  g.next();
  g.return();
  xs.push("more");
  console.log(xs.length);
  const w = "done";
  let h = plain(w);
  {
    const s = "s".repeat(30);
    h = plain(s);
    h.next();
  }
  console.log(w);
  let ys = ["in" + "ner"];
  {
    let inside = ends(ys[0]);
    inside.next();
  }
  ys.push("more");
  console.log(ys.length);
  let o = owned("owned");
  o.next();
}

// case: finally_cancelled_breaks_out_to_a_dropped_value
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
// error: a task cancelled at this 'await' leaves from here
async function work(): Promise<void> {
  let z: Ref<string>[] = [];
  while (true) {
    try {
      const v = ["value".repeat(9)];
      z.push(v[0]);
      await sleep(100);
      z = [];
    } finally {
      break;
    }
  }
  console.log(z);
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_cancelled_continues_to_a_dropped_value
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
async function work(): Promise<void> {
  let z: Ref<string>[] = [];
  for (let i = 0; i < 3; i++) {
    console.log(z);
    try {
      const v = ["value".repeat(9)];
      z.push(v[0]);
      await sleep(100);
      z = [];
    } finally {
      continue;
    }
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_cancelled_error_is_caught_beside_a_dropped_value
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
function fails(): void throws Error {
  throw new Error("failed");
}

async function work(): Promise<void> {
  let z: Ref<string>[] = [];
  try {
    try {
      const v = ["value".repeat(9)];
      z.push(v[0]);
      await sleep(100);
      z = [];
    } finally {
      fails();
    }
  } catch (e) {
    console.log(z);
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_generator_dropped_breaks_out_to_a_dropped_value
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
// error: a generator ended at this 'yield' leaves from here
function* parts(): Generator<i64> {
  let z: Ref<string>[] = [];
  out: while (true) {
    while (true) {
      try {
        const v = ["value".repeat(9)];
        z.push(v[0]);
        yield 1;
        z = [];
      } finally {
        break out;
      }
    }
  }
  console.log(z);
}

function main(): void {
  for (const n of parts()) break;
}

// case: finally_generator_outlives_what_it_breaks_out_to
// error: 's' doesn't live long enough: 'g' still borrows it after its block ends
function* ends(text: Ref<string>): Generator<i64> {
  while (true) {
    try {
      yield 1;
    } finally {
      break;
    }
  }
  console.log(text);
}

function main(): void {
  const w = "w".repeat(30);
  let g = ends(w);
  {
    const s = "s".repeat(30);
    g = ends(s);
    g.next();
  }
}

// case: finally_generator_outlives_what_its_catch_reads
// error: 's' doesn't live long enough: 'g' still borrows it after its block ends
function fails(): void throws Error {
  throw new Error("failed");
}

function* ends(text: Ref<string>): Generator<i64> {
  try {
    try {
      yield 1;
    } finally {
      fails();
    }
  } catch (e) {
    console.log(text);
  }
}

function main(): void {
  const w = "w".repeat(30);
  let g = ends(w);
  {
    const s = "s".repeat(30);
    g = ends(s);
    g.next();
  }
}

// case: finally_generator_goes_on_after_return
// error: cannot change 'xs' while 'g' borrows 'xs[...]' and is used later
function* ends(text: Ref<string>): Generator<i64> {
  for (let i = 0; i < 3; i++) {
    try {
      yield i;
    } finally {
      console.log(text);
      continue;
    }
  }
}

function main(): void {
  let xs = ["w".repeat(30)];
  let g = ends(xs[0]);
  g.next();
  g.return();
  xs.push("more");
  console.log(g.next().done);
}

// case: finally_generator_catches_after_return
// error: cannot change 'xs' while 'g' borrows 'xs[...]' and is used later
function fails(): void throws Error {
  throw new Error("failed");
}

function* ends(text: Ref<string>): Generator<i64> {
  try {
    try {
      yield 1;
    } finally {
      fails();
    }
  } catch (e) {}
  yield 2;
  console.log(text);
}

function main(): void {
  let xs = ["w".repeat(30)];
  let g = ends(xs[0]);
  g.next();
  g.return();
  xs.push("more");
  console.log(xs.length);
}

// case: finally_jumps_inside_itself
// expect: 2 caught
// expect: 2
// expect: end
function fails(): void throws Error {
  throw new Error("caught");
}

function* ends(text: Ref<string>): Generator<i64> {
  try {
    try {
      yield 1;
      yield text.length as i64;
    } finally {
      let n = 0;
      while (true) {
        n++;
        if (n === 2) break;
      }
      try {
        fails();
      } catch (e) {
        console.log(n, e.message);
      }
    }
    fails();
  } catch (e) {}
}

function main(): void {
  {
    const w = "w".repeat(30);
    let g = ends(w);
    {
      const s = "s".repeat(30);
      g = ends(s);
      g.next();
    }
  }
  let xs = ["x".repeat(30)];
  let h = ends(xs[0]);
  h.return();
  xs.push("more");
  console.log(xs.length);
  console.log("end");
}

// case: finally_cancelled_goes_on_to_what_lives
// expect: tried 0
// expect: tried 1
// expect: after 2 text
// expect: end
async function work(): Promise<void> {
  const text = "text";
  let tried: string[] = [];
  for (let i = 0; i < 2; i++) {
    try {
      const v = [text + "!"];
      await sleep(1000);
      console.log(v);
    } finally {
      tried.push("tried");
      console.log("tried", i);
      continue;
    }
  }
  console.log("after", tried.length, text);
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(5)]);
  console.log("end");
}

// case: finally_cancelled_returns_from_its_match_arm
// error: 'v[...]' doesn't live long enough: 'z' still borrows it after its block ends
async function work(k: i64): Promise<void> {
  let z: Ref<string>[] = [];
  const r: i64 = match (k) {
    case 1 => {
      try {
        const v = ["value".repeat(9)];
        z.push(v[0]);
        await sleep(100);
        z = [];
        return 4;
      } finally {
        return 5;
      }
    },
    case _ => 6,
  };
  console.log(z, r);
}

async function main(): Promise<void> {
  await Promise.race([work(1), sleep(10)]);
}

// case: finally_generator_loops_again_after_return
// error: cannot change 'xs'
function* seen(names: Ref<string[]>): Generator<i64> {
  for (const name of names) {
    console.log(name);
    try {
      yield 1;
    } finally {
      continue;
    }
  }
}

function main(): void {
  let xs = ["one", "two", "three"];
  let made = seen(xs);
  made.next();
  made.return();
  xs.push("four");
  made.next();
}

// case: finally_generator_loops_over_another_after_return
// error: cannot change 'xs'
function* each(text: Ref<string>): Generator<i64> {
  yield 1;
  console.log(text);
  yield 2;
}

function* seen(text: Ref<string>): Generator<i64> {
  for (const n of each(text)) {
    try {
      yield n;
    } finally {
      continue;
    }
  }
}

function main(): void {
  let xs = ["one"];
  let made = seen(xs[0]);
  made.next();
  made.return();
  xs.push("two");
  made.next();
}

// case: finally_generator_outlives_what_it_loops_over
// error: 'inner' doesn't live long enough
function* seen(names: Ref<string[]>): Generator<i64> {
  for (const name of names) {
    console.log(name);
    try {
      yield 1;
    } finally {
      continue;
    }
  }
}

function main(): void {
  const outer = ["outer"];
  let made = seen(outer);
  {
    const inner = ["one", "two"];
    made = seen(inner);
    made.next();
  }
}

// case: finally_generator_catches_beside_what_it_loops_over
// error: 'inner' doesn't live long enough
function fails(): void throws Error {
  throw new Error("failed");
}

function* seen(names: Ref<string[]>): Generator<i64> {
  for (const name of names) {
    console.log(name);
    try {
      try {
        yield 1;
      } finally {
        fails();
      }
    } catch (e) {
      console.log("caught");
    }
  }
}

function main(): void {
  const outer = ["outer"];
  let made = seen(outer);
  {
    const inner = ["one", "two"];
    made = seen(inner);
    made.next();
  }
}

// case: finally_cancelled_changes_what_a_loop_goes_on_with
// error: cannot change 'xs'
function* each(text: Ref<string>): Generator<i64> {
  yield 1;
  console.log(text);
  yield 2;
}

async function work(): Promise<void> {
  let xs = ["value".repeat(9)];
  for (const n of each(xs[0])) {
    console.log(n);
    try {
      while (true) await sleep(100);
    } finally {
      xs = [];
      continue;
    }
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}

// case: finally_cancelled_changes_what_a_loop_drops
// error: cannot change 'xs'
function* each(text: Ref<string>): Generator<i64> {
  try {
    yield 1;
  } finally {
    console.log(text);
  }
}

async function work(): Promise<void> {
  let xs = ["value".repeat(9)];
  for (const n of each(xs[0])) {
    console.log(n);
    try {
      while (true) await sleep(100);
    } finally {
      xs = [];
    }
  }
}

async function main(): Promise<void> {
  await Promise.race([work(), sleep(10)]);
}


// case: yield_star_inner_finally_yields_leaves_outer_suspended
// expect: inner-1
// expect: inner-after
// expect: done
function* inner(): Generator<string> {
  done: {
    try {
      yield "inner-1";
    } finally {
      break done;
    }
  }
  yield "inner-after";
}
function* outer(): Generator<string> {
  try {
    yield* inner();
  } finally {
    console.log("outer-finally");
  }
}
function main(): void {
  let g = outer();
  const a = g.next();
  if (a.done === false) console.log(a.value);
  const b = g.return();
  if (b.done === false) console.log(b.value);
  console.log("done");
}
