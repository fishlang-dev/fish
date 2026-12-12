// case: memo_fib
// expect: 2880067194370816120
// expect: 55
// A recursive call goes through the cache too, so this finishes at once.
@memo
function fib(n: i64): i64 {
  if (n < 2) return n;
  return fib(n - 1) + fib(n - 2);
}

function main() {
  console.log(fib(90));
  console.log(fib(10));
}
// case: memo_arguments
// expect: ab-2 ab-2 cd-1
// expect: [ 'x', 'x', 'x' ]
// expect: 3
// Several parameters key the cache as a tuple; a lent one by a clone of what it lends.
@memo({ max: 2 })
function label(a: Ref<string>, b: string, n: i64): string {
  return `${a}${b}-${n}`;
}

@memo
export function repeat(s: string, n: i64): string[] {
  let out: string[] = [];
  for (let i = 0; i < n; i++) out.push(s);
  return out;
}

@memo
function three(): i64 {
  return 1 + 2;
}

function main() {
  const a = "a";
  console.log(label(a, "b", 2), label(a, "b", 2), label("c", "d", 1));
  console.log(repeat("x", 3));
  console.log(three());
}
// case: memo_throws
// expect: 5
// expect: too big
class TooBig {
  message: string = "too big";
}

@memo
function half(n: i64): i64 throws TooBig {
  if (n > 100) throw new TooBig();
  return n / 2;
}

function main() {
  try {
    console.log(half(10));
    console.log(half(1000));
  } catch (e) {
    console.log(e.message);
  }
}
// case: memo_prints
@memo
function loud(n: i64): i64 {
  console.log("computing", n);
  return n * 2;
}

function main() {
  console.log(loud(1));
}
// error: 'loud' is '@memo', so what it gives has to depend on its arguments alone, but here it does I/O; drop '@memo' or move that out of it
// case: memo_clock
@memo
function stamped(n: i64): i64 {
  return Date.now() + n;
}

function main() {
  console.log(stamped(1));
}
// error: 'stamped' is '@memo', so what it gives has to depend on its arguments alone, but here it reads the clock
// case: memo_random
@memo
function noisy(n: i64): f64 {
  return Math.random() * (n as f64);
}

function main() {
  console.log(noisy(1));
}
// error: here it reads randomness
// case: memo_through
function log(n: i64): i64 {
  console.log(n);
  return n;
}

@memo
function viaHelper(n: i64): i64 {
  return log(n) + 1;
}

function main() {
  console.log(viaHelper(1));
}
// error: 'viaHelper' is '@memo', so what it gives has to depend on its arguments alone, but the call of 'log' here does I/O
// case: memo_shared
const counter = new Atomic(0);

@memo
function counted(n: i64): i64 {
  return n + counter.add(1);
}

function main() {
  console.log(counted(1));
}
// error: uses a value of type 'Atomic', which other code can share and change
// case: memo_closure
@memo
function mapped(n: i64): i64[] {
  return [1, 2].map((x) => {
    console.log(x);
    return x * n;
  });
}

function main() {
  console.log(mapped(2));
}
// error: 'mapped' is '@memo', so what it gives has to depend on its arguments alone, but here it does I/O
// case: memo_generic
@memo
function same<T>(x: T): T {
  return x;
}

function main() {
  console.log(same(1));
}
// error: a '@memo' function takes no type parameters
// case: memo_async
@memo
async function later(n: i64): Promise<i64> {
  return n;
}

async function main(): Promise<void> {
  console.log(await later(1));
}
// error: an async function or a generator gives a new value each call
// case: memo_mut
@memo
function grow(xs: Mut<i64[]>): i64 {
  xs.push(1);
  return xs.length;
}

function main() {
  let xs: i64[] = [];
  console.log(grow(xs));
}
// error: a '@memo' function takes nothing as 'Mut<T>'
// case: memo_void
@memo
function nothing(n: i64): void {
  if (n > 0) return;
}

function main() {
  nothing(1);
}
// error: a '@memo' function writes the type it gives
// case: memo_untyped
@memo
function loose(n = 1): i64 {
  return n;
}

function main() {
  console.log(loose(2));
}
// error: a '@memo' function's parameters are plain names with written types and no defaults
// case: memo_options
@memo({ max: 0 })
function zero(n: i64): i64 {
  return n;
}

function main() {
  console.log(zero(1));
}
// error: '@memo' takes nothing, or its cache's size as a whole number above 0
// case: memo_float_key
@memo
function scaled(name: string, x: f64): f64 {
  return x * 2.0;
}

function main() {
  console.log(scaled("a", 1.5));
}
// error: a float never is
