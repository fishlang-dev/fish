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
