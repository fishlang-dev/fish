// Nested function declarations: hoisted in their block, borrowing what they use as arrows do.
// case: nested_basics
// expect: 4
// expect: 136 a-ba+b 9
// Calls before the declaration, captures, recursion, and a helper inside a method.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function outer(k: i64): i64 {
  const base = 10;
  console.log(early(2));
  function early(x: i64): i64 { return x * 2; }
  function add(x: i64): i64 { return x + base + k; }
  function fact(n: i64): i64 { return n <= 1 ? 1 : n * fact(n - 1); }
  return add(1) + fact(5);
}
function names(): string {
  const parts = ["a", "b"];
  function joined(sep: string): string { return parts.join(sep); }
  return joined("-") + joined("+");
}
class C { v: i64 = 3; m(): i64 { function sq(x: i64): i64 { return x * x; } return sq(this.v); } }
function main() {
  console.log(outer(5), names(), new C().m());
}
// case: nested_borrows_like_arrows
// expect: 2
// expect: 2
// expect: 1
// A nested function borrows what it uses from its declaration to its last use, as an arrow
// does; passed to a call, it lends for the call.
function twice(f: () => void) { f(); f(); }
function main() {
  let n = 0;
  function inc() { n++; }
  inc();
  inc();
  console.log(n);
  let m = 0;
  function bump() { m++; }
  twice(bump);
  console.log(m);
  let k = 0;
  function up() { k++; }
  const g = up;
  g();
  console.log(k);
}
// case: nested_borrow_between_calls
// expect: 1
// expect: 5
// expect: 15
// A nested function called by name lends what it uses for each call, so its variables are
// usable between calls, through another nested function, an arrow and a function nested in one.
function main() {
  let n = 0;
  function inc(): void { n++; }
  function twice(): void { inc(); inc(); }
  inc();
  console.log(n);
  inc();
  twice();
  const show = (): void => { inc(); console.log(n); };
  show();
  function deep(k: i64): void {
    function inner(): void { n += k; }
    inner();
  }
  deep(10);
  console.log(n);
}
// case: nested_self_call_borrow
// error: cannot mutably lend 'xs' while 'r' borrows 'xs[...]' and is used later
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let xs = [new P(1)];
  function g(d: i64): void {
    if (d > 0) {
      const r: Ref<P> = xs[0];
      g(d - 1);
      console.log(r.n);
    } else xs = [new P(2)];
  }
  g(1);
}
// case: nested_free_names
// expect: 6 3
// Hoisting looks only at the names a function uses from outside it, and a function's call of
// itself comes before an outer function of the same name.
function f(): i64 { return 100; }
function main() {
  let total = 0;
  add(1);
  add(5);
  function add(x: i64) { total += x; }
  const x = 5;
  {
    function f(n: i64): i64 { return n <= 0 ? 0 : 1 + f(n - 1); }
    console.log(total, f(3));
  }
}
// case: nested_moved_capture
// error: 'add' uses 'xs', and 'xs' was moved, so it can't be used here
function main() { let xs = [1]; function add() { xs.push(2); } const r = xs; add(); }
// case: nested_loop_conflict
// error: cannot mutably lend 'xs' while a 'for...of' loop is reading 'xs'
function main() { let xs = [1]; function add() { xs.push(2); } for (const x of xs) { add(); } }
// case: nested_value_conflict
// error: cannot use 'n' while 'g' borrows 'n' mutably and is used later
function main() { let n = 0; function inc() { n++; } const g = inc; console.log(n); g(); }
// case: nested_recursion_untyped
// error: 'fact' calls itself, so its return type has to be written, as TypeScript requires
function main() { function fact(n: i64) { return n <= 1 ? 1 : n * fact(n - 1); } }
// case: nested_this
// error: 'this' inside the nested function 'g' isn't the enclosing method's; pass what it needs as a parameter
class C { v: i64 = 1; m(): i64 { function g(): i64 { return this.v; } return g(); } }
function main() {}
// case: nested_moves_out
// error: the nested function 'take' moves 'p' out of the variables it uses
class P { n: i64 = 1; }
function main() { let p = new P(); function take(): P { return p; } }
// case: nested_generic
// expect: 3 a
function main() {
  function g<T>(x: T): T { return x; }
  console.log(g(3), g("a"));
}
// case: nested_self_call_argument
// error: cannot mutably lend 'xs' while 'xs[...]' is lent to 'g' for this call
// A self call lends what the function uses before its arguments run, so an argument can't
// borrow what the call may change.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let xs = [new P(1)];
  const other = new P(9);
  function g(d: i64, r: Ref<P>): void {
    if (d > 0) {
      g(d - 1, xs[0]);
      console.log(r.n);
    } else {
      xs = [new P(2)];
      console.log(r.n);
    }
  }
  g(1, other);
}
// case: nested_hoist_scopes
// expect: 2 2
// A name declared only in an inner block of the body, or read through a shorthand property, still
// means the variable around the function, so hoisting keeps the function after it.
function main() {
  const x = 1;
  {
    const x = 2;
    function g(): i64 { { const x = 9; } return x; }
    function h(): i64 { const o = { x }; return o.x; }
    console.log(g(), h());
  }
}
// case: nested_self_call_reads
// expect: 3
// A self call's arguments may read what the function changes, since the call changes it only once
// they have run.
function main() {
  let xs = [1];
  function grow(n: usize): void { if (n < 3) { xs.push(1); grow(xs.length); } }
  grow(1);
  console.log(xs.length);
}
// case: nested_async_const
// expect: 3
// An async nested function may use constants, whose values can't change after it is made.
async function main() {
  const base = 2;
  async function g(x: i64) { return x + base; }
  const got = await g(1);
  console.log(got);
}
// case: nested_async_let
// error: the async nested function 'g' takes its own copy of 'n' when it is made, so a later change to it wouldn't reach the function
async function main() {
  let n = 1;
  async function g() { return n; }
  n = 5;
  const got = await g();
  console.log(got);
}
// case: nested_value_made_where_used
// expect: 6
// expect: 8
// expect: 10
// expect: 11
// expect: 4 120
// A nested function used as a value is a closure made there, borrowing from there on, so a
// change before the use is allowed and seen.
function twice(f: () => void): void { f(); f(); }
function apply(f: (x: i64) => i64, v: i64): i64 { return f(v); }
function main(): void {
  let n = 0;
  function inc(): void { n++; }
  n = 5;
  const g = inc;
  g();
  console.log(n);
  twice(inc);
  console.log(n);
  const run = (): void => { twice(inc); };
  run();
  console.log(n);
  inc();
  console.log(n);
  const k = 3;
  function add(x: i64): i64 { return x + k; }
  function fact(m: i64): i64 { return m <= 1 ? 1 : m * fact(m - 1); }
  console.log(apply(add, 1), apply(fact, 5));
}
// case: nested_value_in_closure_conflict
// error: cannot change 'n' while 'g' borrows 'n' mutably and is used later
function main() { let n = 0; function inc(): void { n++; } const outer = (): void => { const g = inc; n = 3; g(); }; outer(); }
// case: nested_value_reference_conflict
// error: cannot mutably lend 'xs' while 'r' borrows 'xs[...]' and is used later
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() { let xs = [new P(1)]; function reset(): void { xs = [new P(9)]; } const r: Ref<P> = xs[0]; const g = reset; console.log(r.n); g(); }
// case: nested_call_argument_conflict
// error: cannot mutably lend 'xs' while 'xs[...]' is lent to 'g' for this call
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() { let xs = [new P(1)]; function g(r: Ref<P>): void { xs = [new P(2)]; console.log(r.n); } g(xs[0]); }
// case: nested_call_reference_conflict
// error: cannot mutably lend 'xs' while 'r' borrows 'xs[...]' and is used later
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() { let xs = [new P(1)]; function reset(): void { xs = [new P(9)]; } const r: Ref<P> = xs[0]; reset(); console.log(r.n); }
// case: nested_captured_reference
// error: cannot change 'xs' while 'r' borrows 'xs[...]' and is used later
// A reference a nested function uses stays in use until its last call.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() { let xs = [new P(1)]; const r: Ref<P> = xs[0]; function f(): void { console.log(r.n); } f(); xs = [new P(2)]; f(); }
// case: nested_calls_each_other
// expect: 3 3
// expect: 1
function main() {
  let n = 1;
  function get(): i64 { return n; }
  function bump(): void { n = get() + 1; }
  bump();
  bump();
  console.log(n, get());
  let xs = [1];
  const r: Ref<i64> = xs[0];
  function show(): void { console.log(r); }
  show();
  xs = [2];
}
// case: nested_async_moves_capture
// error: cannot move 'xs' while 'r' borrows 'xs[...]' and is used later
class P { n: i64; constructor(n: i64) { this.n = n; } }
function sink(f: () => Promise<usize>): void {}
async function main() { const xs = [new P(7)]; const r: Ref<P> = xs[0]; async function g() { return xs.length; } sink(g); console.log(r.n); }
// case: nested_async_calls_nested
// expect: 3
// expect: 3
// expect: 1 1
// An async nested function holds the nested functions it calls as made where it is.
async function main() {
  const xs = [1, 2, 3];
  function len(): usize { return xs.length; }
  async function g() { return len(); }
  console.log(xs.length);
  const got = await g();
  console.log(got);
  let n = 0;
  function inc(): void { n++; }
  async function h() { inc(); return 1; }
  const v = await h();
  console.log(n, v);
}
// case: nested_async_holds_borrow
// error: cannot change 'n' while
async function main() { let n = 0; function inc(): void { n++; } async function h() { inc(); return 1; } const f = h(); n = 5; await f; }
// case: nested_name_as_parameter
// expect: 0
// expect: 1
function keep<T>(inc: T): void { const y = inc; }
function pass<T>(inc: T): T { const x = inc; return x; }
function main() { let n = 0; function inc(): void { n++; } keep(inc); console.log(n); const g = pass(inc); g(); console.log(n); }
// case: nested_assignment_target_held
// error: cannot mutably lend 'ys' while 'ys' is lent to the assignment to 'ys[0]'
function main() { let ys = ["a"]; function b(): string { ys = ["yy"]; return "?"; } ys[0] = b(); }
// case: nested_assignment_in_place
// expect: [ 3, 2 ]
// expect: [ 1, 7 ]
function main() {
  let xs = [1, 2, 3];
  xs[0] = xs.pop()!;
  console.log(xs);
  let ys = [1, 2];
  function seven(): i64 { return 7; }
  ys[1] = seven();
  console.log(ys);
}
// case: nested_value_two_captures
// error: cannot use 'xs[0]' while 'g' borrows 'xs' mutably and is used later
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() { let xs = [new P(1)]; let k = 0; function reset(): void { xs = [new P(5)]; k++; } const g = reset; const r: Ref<P> = xs[0]; g(); console.log(r.n); }
// case: nested_arrow_two_captures
// error: cannot use 'xs[0]' while 'a' borrows 'xs' mutably and is used later
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() { let xs = [new P(1)]; let k = 0; function reset(): void { xs = [new P(5)]; k++; } const a = (): void => { reset(); }; const r: Ref<P> = xs[0]; a(); console.log(r.n); }
// case: nested_owning_two_functions
// error: cannot use 'n' while 'm' borrows 'n' mutably and is used later
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() { let xs = [new P(1)]; let n = 0; function inc(): void { n++; } function reset(): void { xs = [new P(n)]; } const m = move (): void => { inc(); reset(); inc(); }; m(); console.log(n, xs[0].n); m(); }
// case: nested_owning_stale_copy
// error: this closure holds its own copy of 'n', which a nested function it calls changes, so it wouldn't see the change; pass 'n' as a parameter instead
async function main() { let n = 0; function inc(): void { n++; } const g = async () => { inc(); return n; }; const v = await g(); console.log(v, n); }
// case: nested_name_rebound
// expect: 0
// expect: 1
function keep<T>(x: T): void { const inc = x; const y = inc; }
function main() {
  let n = 0;
  function inc(): void { n++; }
  keep(inc);
  console.log(n);
  const g = inc;
  const a = (): void => { const inc = g; inc(); };
  a();
  console.log(n);
}
// case: nested_in_async_and_generator
// expect: 6
// expect: 2
// expect: 3
// A nested function's loops and awaits are its own, not those of the async function or
// generator around it.
async function work(): Promise<i64> { return 2; }
function* gen(): Generator<i64> {
  function helper(xs: i64[]): i64 { let s = 0; for (const x of xs) s += x; return s; }
  yield helper([1, 2]);
}
async function main() {
  function sum(xs: i64[]): i64 { let s = 0; for (const x of xs) s += x; return s; }
  console.log(sum([1, 2, 3]));
  async function put() { const v = await work(); return v; }
  const got = await put();
  console.log(got);
  for (const x of gen()) console.log(x);
}
// case: nested_checked_again
// expect: 6
// A body checked again, once an integer's type is known, rebuilds its nested functions' captures.
function f(): void {
  let total = 0;
  const xs = [1, 2, 3];
  function add(n: i64): void { total += n; }
  for (let i = 0; i < xs.length; i++) add(xs[i]);
  console.log(total);
}
function main() { f(); }
// case: nested_checked_again_reference
// error: cannot change 'xs' while 'r' borrows 'xs[...]' and is used later
function main() { let xs = ["a" + 1, "b" + 2]; let i = 0; { const r: Ref<string> = xs[i]; function show(): void { console.log(r); } xs.push("c"); show(); } }

// case: nested_generic_async_awaits
async function one(): Promise<i64> { return 1; }
async function main() {
  async function twice<T>(x: T): Promise<T> { await one(); return x; }
  const a = await twice(5);
  console.log(a);
}
// expect: 5
// case: nested_generic_captures
// expect: n 1
// expect: n 2
// expect: 1 a
// expect: 2 20
// A generic nested function borrows what it uses for each call, mutably what it changes.
class Box { n: i64 = 0; }
function main() {
  const label = "n";
  let count = 0;
  let box = new Box();
  function tag<T>(x: T): T {
    count += 1;
    box.n += 10;
    console.log(label, count);
    return x;
  }
  console.log(tag(1), tag("a"));
  console.log(count, box.n);
}
// case: nested_generic_captures_recursive
// expect: 5
// expect: 3
// expect: 1
// expect: done
function main() {
  const step = 2;
  function countdown<T>(x: T, n: i64): T {
    if (n <= 0) return x;
    console.log(n);
    return countdown(x, n - step);
  }
  console.log(countdown("done", 5));
}
// case: nested_generic_captures_as_value
// expect: 1 1
function apply(f: (x: i64) => i64): i64 { return f(1); }
function main() {
  let calls = 0;
  function counted<T>(x: T): T { calls += 1; return x; }
  const r = apply(counted);
  console.log(r, calls);
}
// case: nested_generic_calls_generic
// expect: 1 1 2
// A generic nested function calls one lifted before it, passing on what that one borrows.
function main() {
  let made = 0;
  function one<T>(x: T): T[] { made += 1; return [x]; }
  function count<T>(x: T): i64 { return one(x).length as i64; }
  console.log(count(1), count("x"), made);
}
// case: nested_generic_outer_type_parameter
// error: 'show' is generic, so it is made apart from the function around it and can't use 'x' from there
function outer<T>(x: T): void {
  function show<U>(u: U): void { console.log(x); }
  show(1);
}
function main() { outer(2); }
// case: nested_generic_loop_variable
// expect: 3
// A loop's variable is the function's own, not a name it takes from around it.
function main() {
  function count<T>(xs: T[]): i64 {
    let n = 0;
    for (const _ of xs) n += 1;
    return n;
  }
  console.log(count(["a", "b", "c"]));
}
// case: nested_generator
// expect: 0
// expect: 1
// expect: 2
// expect: 3
// expect: p
// expect: p
// A nested generator holds what it borrows for as long as it runs.
function main() {
  const limit = 3;
  let seen = 0;
  function* upTo(start: i64): Generator<i64> {
    for (let i = start; i < limit; i++) {
      seen += 1;
      yield i;
    }
  }
  for (const v of upTo(0)) console.log(v);
  console.log(seen);
  function* twice<T>(x: T): Generator<T> {
    yield x.clone();
    yield x.clone();
  }
  for (const p of twice("p")) console.log(p);
}
// case: nested_generator_conflict
// error: cannot change 'seen' while a 'for...of' loop borrows 'seen' mutably and is used later
// A generator borrowing a variable mutably holds it while it runs.
function main() {
  let seen = 0;
  function* counting(): Generator<i64> {
    seen += 1;
    yield seen;
  }
  for (const v of counting()) seen = v + 10;
}
// case: nested_mutual_recursion
// expect: true false
// expect: 6
// Nested functions calling each other each borrow what any of them uses, for each call.
function main() {
  let calls = 0;
  const zero = 0;
  function even(n: i64): boolean {
    calls += 1;
    return n === zero ? true : odd(n - 1);
  }
  function odd(n: i64): boolean {
    calls += 1;
    return n === zero ? false : even(n - 1);
  }
  console.log(even(2), odd(2));
  console.log(calls);
}
// case: nested_mutual_called_first
// expect: a,b,c
// Called before they are declared, as JavaScript's hoisting allows.
function main() {
  const sep = ",";
  console.log(first(["a", "b", "c"], 0));
  function first(xs: string[], i: usize): string { return i < xs.length ? xs[i] + rest(xs, i + 1) : ""; }
  function rest(xs: string[], i: usize): string { return i < xs.length ? sep + first(xs, i) : ""; }
}
// case: nested_mutual_uses_helper
// expect: ping
// expect: pong
// expect: ping
// A function the group calls is lifted with it.
function main() {
  function log(s: string): void { console.log(s); }
  function ping(n: i64): void {
    log("ping");
    if (n > 0) pong(n - 1);
  }
  function pong(n: i64): void {
    log("pong");
    if (n > 0) ping(n - 1);
  }
  ping(2);
}
// case: nested_mutual_this
// error: 'a' is mutually recursive, so it is made apart from the function around it and can't use 'this'
class C {
  n: i64 = 1;
  m(): i64 {
    function a(k: i64): i64 { return k > 0 ? b(k - 1) : this.n; }
    function b(k: i64): i64 { return a(k); }
    return a(2);
  }
}
function main() { console.log(new C().m()); }
// case: nested_passed_by_name
// expect: 11,12,13
// expect: 2,4
// expect: a,b,c
// expect: 6 6
// expect: 43
// expect: x=1 y=2
// expect: 3
// A nested function given by name to std's callbacks is the arrow calling it, each call
// borrowing what it uses, and changing what it changes.
function main() {
  const base = 10;
  function add(x: i64): i64 { return x + base; }
  console.log([1, 2, 3].map(add).join(","));
  function even(x: i64): boolean { return x % 2 === 0; }
  console.log([1, 2, 3, 4].filter(even).join(","));
  const names = ["c", "a", "b"];
  function cmp(a: string, b: string): i64 { return a < b ? -1 : a > b ? 1 : 0; }
  names.sort(cmp);
  console.log(names.join(","));
  let total = 0;
  function tally(x: i64) { total += x; }
  [1, 2, 3].forEach(tally);
  function sum(acc: i64, x: i64): i64 { return acc + x; }
  console.log(total, [1, 2, 3].reduce(sum, 0));
  function addBase(acc: i64, x: i64): i64 { return acc + x + base; }
  console.log([1, 2, 3].reduce(addBase, 7));
  const m = new Map<string, i64>([["x", 1], ["y", 2]]);
  let shown: string[] = [];
  function show(v: i64, k: string) { shown.push(`${k}=${v}`); }
  m.forEach(show);
  console.log(shown.join(" "));
  function big(x: i64): boolean { return x > 1; }
  console.log([1, 2, 3, 4].filter(big).length);
}
// case: nested_passed_by_name_lent
// error: write '(p) => near(p.clone())'
// A nested function taking its own value isn't given a lent element.
type Pt = { x: i64 };
function main() {
  const ps: Pt[] = [{ x: 1 }];
  function near(p: Pt): i64 { return p.x; }
  console.log(ps.map(near).length);
}
