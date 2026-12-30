// case: callback_shared_across_closures
// expect: 5 3
// expect: t4,t3,t2,t1
// expect: ab 2
function walk(n: i64, each: (x: i64) => boolean): i64 {
  if (n === 0) return 0;
  return (each(n) ? n : 0) + walk(n - 1, each);
}
function main() {
  let a = 1;
  let seen: string[] = [];
  const tag = "t";
  console.log(walk(3, (x) => x > a), walk(4, (x) => { seen.push(`${tag}${x}`); return x < 3; }));
  console.log(seen.join(","));
  const owned = "a" + "b";
  console.log(owned, walk(2, (x) => (owned.length as i64) === x));
}
// case: callback_shared_panics_in_the_callback
// panic: attempt to divide by zero
function walk(n: i64, each: (x: i64) => i64): i64 {
  if (n < 0) return 0;
  return each(n) + walk(n - 1, each);
}
function main() {
  const name = "z".repeat(3);
  let held: string[] = ["k".repeat(2)];
  console.log(walk(2, (x) => 10 / x + (name.length as i64)));
  console.log(walk(1, (x) => { held.push(name); return x; }));
}
// case: callback_shared_throws
// expect: caught bad 2
// expect: 3
function walk(n: i64, each: (x: i64) => i64 throws Error): i64 throws Error {
  if (n === 0) return 0;
  return each(n) + walk(n - 1, each);
}
function main() {
  const limit = 2;
  try {
    console.log(walk(3, (x) => { if (x === limit) throw new Error("bad " + String(x)); return x; }));
  } catch (e) {
    console.log("caught " + e.message);
  }
  try {
    console.log(walk(2, (x) => x));
  } catch (e) {
    console.log("no");
  }
}
// case: callback_shared_mutating_closures_handed_on
// expect: 2 2 20
function walk(n: i64, each: (x: i64) => void): void {
  if (n > 0) {
    each(n);
    walk(n - 1, each);
  }
}
function main() {
  let a: i64[] = [];
  let b: i64[] = [];
  walk(2, (x) => { a.push(x); });
  walk(2, (x) => { b.push(x * 10); });
  console.log(a.length, b.length, b[0]);
}
// case: callback_shared_handed_on_at_another_place
// expect: 2
// expect: 3
function two(n: i64, a: () => i64, b: () => i64): i64 {
  if (n === 0) return a();
  return two(n - 1, b, a);
}
function main() {
  console.log(two(1, () => 1, () => 2));
  console.log(two(2, () => 3, () => 4));
}
// case: callback_shared_generic_function_value_at_two_types
// expect: 1s
// expect: 2t
function both(f: <T>(x: T) => T, n: i64, s: string): string {
  const a = f(n);
  const b = f(s);
  return `${a}${b}`;
}
function id<T>(x: T): T { return x; }
function same<T>(x: T): T { return x; }
function main() {
  console.log(both(id, 1, "s"));
  console.log(both(same, 2, "t"));
}
// case: callback_shared_one_throwing_and_one_quiet
// expect: 1
// expect: bad
function walk(n: i64, each: (x: i64) => i64 throws Error): i64 throws Error {
  if (n === 0) return 0;
  return each(n) + walk(n - 1, each);
}
function main() {
  const quiet = (x: i64) => x;
  const loud = (_x: i64): i64 throws Error => { throw new Error("bad"); };
  try {
    console.log(walk(1, quiet));
    console.log(walk(1, loud));
  } catch (e) {
    console.log(e.message);
  }
}
// case: callback_shared_handed_on_before_a_call
// expect: aa 1
// expect: bb 1
function next(n: i64): i64 { return n - 1; }
function walk(each: (x: i64) => void, n: i64): void {
  if (n > 0) {
    each(n);
    walk(each, next(n));
  }
}
function main() {
  const s = "a".repeat(2);
  const t = "b".repeat(2);
  walk(move (x: i64) => console.log(s, x), 1);
  walk(move (x: i64) => console.log(t, x), 1);
}
// case: callback_shared_async_closures_called_for_a_future
// expect: end
async function wait(p: Promise<void>): Promise<void> { await p; }
function fire(f: () => Promise<void>): void { const _p = wait(f()); }
function main() {
  fire(async () => { console.log("a"); });
  fire(async () => { console.log("b"); });
  console.log("end");
}
// case: callback_shared_generic_function_value_at_one_type
// expect: 1
// expect: 2
function one(f: <T>(x: T) => T, n: i64): i64 { return f(n); }
function id<T>(x: T): T { return x; }
function same<T>(x: T): T { return x; }
function main() {
  console.log(one(id, 1));
  console.log(one(same, 2));
}
// case: callback_shared_parameter_named_outside_ascii
function apply(λ: () => i64): i64 {
  return λ()
}

function main() {
  const a = 1
  const b = 2
  console.log(apply(() => a), apply(() => b + 1))
}
// expect: 1 3
// case: callback_shared_check_refuses_a_closure_that_runs_once
// error: 'twice' may call 'each' more than once, but this closure moves 'owned' out, so it can run only once
function twice(each: (x: i64) => i64): i64 {
  return each(1) + each(2);
}
function main() {
  const base = 10;
  console.log(twice((x) => x + base));
  const owned = ["a".repeat(2)];
  console.log(twice((x) => { const taken = owned; return x + (taken.length as i64); }));
}
// case: callback_shared_check_with_other_type_arguments
// expect: 75 1,3
function each<T>(xs: T[], depth: i64, f: (n: i64) => void): void {
  f(xs.length as i64);
  if (depth > 0) each<string>(["a", "b", "c"], depth - 1, f);
}
function main() {
  let total = 0;
  each<i64>([1, 2], 1, (n) => { total += n; });
  let log: string[] = [];
  each<i64>([1], 1, (n) => { log.push(String(n)); });
  each<boolean>([true, false, true, false], 1, (n) => { total += n * 10; });
  console.log(total, log.join(","));
}
// case: callback_shared_shadowed_by_a_block_const
// expect: 305 309
function walk(n: i64, f: (x: i64) => i64): i64 {
  if (n === 0) return 0;
  let t = 0;
  {
    const f = (x: i64) => x * 100;
    t = f(n);
  }
  return t + f(n) + walk(n - 1, f);
}
function main() {
  const k = 1;
  const s = "ab" + "c";
  console.log(walk(2, (x) => x + k), walk(2, (x) => x * (s.length as i64)));
}
// case: callback_shared_shadowed_by_an_arrow_parameter
// expect: 11 15
function walk(n: i64, f: (x: i64) => i64): i64 {
  if (n === 0) return 0;
  const doubled = [n, n + 1].map((f) => f * 2);
  return doubled[0]! + f(n) + walk(n - 1, f);
}
function main() {
  const k = 1;
  const s = "ab" + "c";
  console.log(walk(2, (x) => x + k), walk(2, (x) => x * (s.length as i64)));
}
// case: callback_shared_shadowed_by_a_catch_binding
// expect: 2:3 one:2
// expect: 2:6 one:3
function risky(n: i64): i64 throws Error {
  if (n === 1) throw new Error("one");
  return n;
}
function walk(n: i64, f: (x: i64) => i64): string {
  if (n === 0) return "";
  let got = "";
  try {
    got = String(risky(n));
  } catch (f) {
    got = f.message;
  }
  const here = `${got}:${f(n)}`;
  const rest = walk(n - 1, f);
  return rest === "" ? here : `${here} ${rest}`;
}
function main() {
  const k = 1;
  const s = "ab" + "c";
  console.log(walk(2, (x) => x + k));
  console.log(walk(2, (x) => x * (s.length as i64)));
}
// case: callback_shared_shadowed_by_a_for_of_binding
// expect: 28 32
function walk(n: i64, f: (x: i64) => i64): i64 {
  if (n === 0) return 0;
  let t = 0;
  for (const f of [n, 10]) t += f;
  return t + f(n) + walk(n - 1, f);
}
function main() {
  const k = 1;
  const s = "ab" + "c";
  console.log(walk(2, (x) => x + k), walk(2, (x) => x * (s.length as i64)));
}
// case: callback_shared_shadowed_by_destructuring
// expect: 37 41
function walk(n: i64, f: (x: i64) => i64): i64 {
  if (n === 0) return 0;
  const { f: g, h } = { f: n * 10, h: 1 };
  const [f2] = [g];
  let t = 0;
  {
    const { f } = { f: f2 + h };
    t = f;
  }
  return t + f(n) + walk(n - 1, f);
}
function main() {
  const k = 1;
  const s = "ab" + "c";
  console.log(walk(2, (x) => x + k), walk(2, (x) => x * (s.length as i64)));
}
// case: callback_shared_handed_between_functions
// expect: 6 3
// expect: x3,x2,x1
// expect: 2
function visit(n: i64, each: (x: i64) => boolean): i64 {
  if (n === 0) return 0;
  return (each(n) ? n : 0) + step(n, each);
}
function step(n: i64, each: (x: i64) => boolean): i64 {
  return n % 2 === 0 ? visit(n - 1, each) : stepOdd(n, each);
}
function stepOdd(n: i64, each: (x: i64) => boolean): i64 {
  return visit(n - 1, each);
}
function only(n: i64, each: (x: i64) => boolean): i64 {
  return visit(n, each);
}
function main() {
  let floor = 0;
  let seen: string[] = [];
  const tag = "x";
  console.log(visit(3, (x) => x > floor), only(3, (x) => { seen.push(`${tag}${x}`); return x < 3; }));
  console.log(seen.join(","));
  const word = "ab";
  console.log(only(2, (x) => (word.length as i64) === x));
}
// case: callback_shared_captured_by_nested_closure
// expect: 11 13
function wrap(n: i64, f: (x: i64) => i64): i64 {
  const run = () => f(n);
  return run();
}
function main() {
  const k = 10;
  const s = "a".repeat(3);
  console.log(wrap(1, (x) => x + k), wrap(10, (x) => x + (s.length as i64)));
}
