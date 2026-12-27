// case: generator_basic
function* count(n: i64): Generator<i64> {
  for (let i = 0; i < n; i++) yield i;
}

function* words(prefix: string) {
  yield prefix + "a";
  const middle = prefix + "-mid";
  yield middle;
  yield prefix + "b";
}

function* names(list: string[]): Generator<string> {
  for (const n of list) {
    const shout = n + "!";
    yield shout;
  }
}

function main() {
  let g = count(3);
  const a = g.next();
  if (a.done === false) console.log("first", a.value);
  const b = g.next();
  if (b.done === false) console.log("second", b.value);
  for (const k of count(4)) console.log(k);
  for (const w of words("x")) console.log(w);
  let early = words("y" + 1);
  early.next();
  const r = early.next();
  if (r.done === false) console.log("early", r.value);
  let done = count(0);
  const d = done.next();
  const again = done.next();
  console.log(d.done, again.done);
  for (const n of names(["ann" + 1, "bo"])) console.log(n);
  let partway = names(["p" + 1, "q" + 2, "r"]);
  partway.next();
  for (const w of words("z")) {
    if (w === "z-mid") break;
    console.log(w);
  }
}
// expect: first 0
// expect: second 1
// expect: 0
// expect: 1
// expect: 2
// expect: 3
// expect: xa
// expect: x-mid
// expect: xb
// expect: early y1-mid
// expect: true true
// expect: ann1!
// expect: bo!
// expect: za
// case: generator_borrows_argument
function* each(xs: Ref<string[]>): Generator<string> {
  for (const x of xs) yield x + "!";
}
function main() {
  let arr = ["a" + 1, "b"];
  let g = each(arr);
  arr.push("c");
  const r = g.next();
  if (r.done === false) console.log(r.value);
}
// error: cannot change 'arr' while 'g' borrows 'arr' and is used later
// case: generator_clone
function* words(n: i64): Generator<string> {
  for (let i = 0; i < n; i++) yield "w" + i;
}
function main() {
  let a = words(3);
  a.next();
  const c = a.clone();
  let d = c;
  const r = d.next();
  if (r.done === false) console.log(r.value);
  const q = a.next();
  if (q.done === false) console.log(q.value);
}
// error: generators have no method 'clone' yet
// case: generator_control
class Oops {
  why: string;
  constructor(why: string) {
    this.why = why;
  }
}

function risky(n: i64): i64 throws Oops {
  if (n === 2) throw new Oops("two " + n);
  return n * 10;
}

function* grid(rows: i64, cols: i64): Generator<string> {
  for (let r = 0; r < rows; r++) {
    const label = "r" + r;
    let c = 0;
    while (c < cols) {
      if (c === 1 && r === 1) {
        c++;
        continue;
      }
      yield label + "c" + c;
      c++;
    }
  }
}

function* doubled(n: i64): Generator<string> {
  for (const s of grid(n, 2)) {
    yield s + s;
  }
}

function* kinds(xs: i64[]): Generator<string> {
  for (const x of xs) {
    switch (x) {
      case 0:
        yield "zero";
        break;
      case 1:
        yield "one";
        yield "uno";
        break;
      default:
        if (x > 5) return;
        yield "many " + x;
    }
  }
  yield "end";
}

function* careful(n: i64): Generator<string> {
  for (let i = 0; i < n; i++) {
    try {
      const v = risky(i);
      yield "ok " + v;
    } catch (e) {
      yield "caught " + e.why;
    }
  }
}

function main() {
  for (const s of grid(2, 3)) console.log(s);
  for (const s of doubled(1)) console.log(s);
  for (const s of kinds([0, 1, 3, 9, 4])) console.log(s);
  for (const s of careful(3)) console.log(s);
  let partway = doubled(2);
  partway.next();
  let inner = careful(4);
  inner.next();
  inner.next();
  for (const s of kinds([1])) {
    console.log(s);
    break;
  }
}
// expect: r0c0
// expect: r0c1
// expect: r0c2
// expect: r1c0
// expect: r1c2
// expect: r0c0r0c0
// expect: r0c1r0c1
// expect: zero
// expect: one
// expect: uno
// expect: many 3
// expect: ok 0
// expect: ok 10
// expect: caught two 2
// expect: one
// case: generator_for_of_takes
function* count(n: i64): Generator<i64> {
  for (let i = 0; i < n; i++) yield i;
}
function main() {
  let g = count(3);
  for (const x of g) console.log(x);
  const r = g.next();
  console.log(r.done);
}
// error: 'g' was moved, so it can't be used here
// case: generator_held_loop_holds_borrows
function* each(xs: Ref<string[]>): Generator<string> {
  for (const x of xs) yield x + "!";
}
function main() {
  let arr = ["a" + 1, "b" + 2];
  let g = each(arr);
  for (const s of g) {
    console.log(s);
    arr.push("c" + 3);
    arr.push("d" + 4);
    arr.push("e" + 5);
  }
}
// error: cannot change 'arr' while a 'for...of' loop borrows 'arr' and is used later
// case: generator_in_array
function* names(list: string[]): Generator<string> {
  for (const n of list) yield n + "!";
}
function main() {
  let xs = ["a" + 1, "b"];
  let g = names(xs.clone());
  xs.push("c");
  let h = g;
  const r = h.next();
  if (r.done === false) console.log(r.value);
  let arr = [names(["z" + 1])];
  const f = () => 1;
}
// expect: a1!
// case: generator_in_object
function* names(list: string[]): Generator<string> {
  for (const n of list) yield n + "!";
}
function main() {
  let h = { g: names(["z" + 1]) };
  const r = h.g.next();
  if (r.done === false) console.log(r.value);
  const mk = () => names(["y" + 1]);
}
// expect: z1!
// case: generator_in_union
function* g(): Generator<i64> {
  yield 1;
}

function* h(): Generator<i64> {
  yield 2;
}

function main() {
  const c = true;
  const it = c ? g() : h();
}
// error: unions holding generators are not supported yet
// case: generator_loop_holds_borrows
function* each(xs: Ref<string[]>): Generator<string> {
  for (const x of xs) yield x + "!";
}
function main() {
  let arr = ["a" + 1, "b" + 2];
  for (const s of each(arr)) {
    console.log(s);
    arr.push("c" + 3);
    arr.push("d" + 4);
    arr.push("e" + 5);
  }
}
// error: cannot change 'arr' while a 'for...of' loop borrows 'arr' and is used later
// case: generator_moved
function* count(n: i64): Generator<i64> {
  for (let i = 0; i < n; i++) yield i;
}
function main() {
  let a = count(2);
  let b = a;
  const r = a.next();
  console.log(r.done);
}
// error: 'a' was moved, so it can't be used here
// case: generator_moves
type Box = { name: string };

function take(b: Box): string {
  return b.name;
}

function* boxes(n: i64): Generator<Box> {
  for (let i = 0; i < n; i++) {
    const b: Box = { name: "box" + i };
    const r: Ref<Box> = b;
    const label = r.name + "?";
    console.log(label);
    yield b;
  }
}

function* each(xs: Ref<string[]>): Generator<string> {
  for (const x of xs) yield x + "!";
}

function main() {
  for (const b of boxes(2)) console.log(take(b));
  let arr = ["a" + 1, "b"];
  for (const s of each(arr)) console.log(s);
  arr.push("c");
  let g = each(arr);
  const r = g.next();
  if (r.done === false) console.log(r.value);
  let moved = g;
  const q = moved.next();
  if (q.done === false) console.log(q.value);
  console.log(arr.length);
}
// expect: box0?
// expect: box0
// expect: box1?
// expect: box1
// expect: a1!
// expect: b!
// expect: a1!
// expect: b!
// expect: 3
// case: generator_never_yields
function* g() {
  return;
}

function main() {
  const it = g();
}
// error: this generator never yields, so what it gives can't be told; declare it as 'Generator<T>'
// case: generator_next_argument
function* g(): Generator<i64> {
  yield 1;
}

function main() {
  let it = g();
  const r = it.next(5);
}
// error: this generator takes nothing through 'next'; to send it values, declare what it takes, as in 'Generator<i64, void, string>'
// case: generator_send
function* accumulate(): Generator<i64, void, i64> {
  let total = 0;
  while (true) {
    const n = yield total;
    total += n;
  }
}

class Log { last: string = ""; count: i64 = 0; }

function* echo(): Generator<string, void, string> {
  let log = new Log();
  let seen = "start";
  while (true) {
    log.last = yield seen + "!";
    seen = log.last;
    yield "dropped " + seen;
  }
}

function* until(): Generator<string, undefined, string> {
  let line = yield "ready";
  while (line !== "quit") line = yield "got " + line;
}

function drive<G extends Generator<i64, void, i64>>(g: Mut<G>, values: i64[]): i64 {
  let last = 0;
  for (const v of values) {
    const r = g.next(v);
    if (r.done === false) last = r.value;
  }
  return last;
}

function main() {
  let g = accumulate();
  g.next(100);
  const a = g.next(5);
  if (a.done === false) console.log(a.value);
  const b = g.next(7);
  if (b.done === false) console.log(b.value);
  let e = echo();
  const first = e.next("never seen" + 1);
  if (first.done === false) console.log(first.value);
  const second = e.next("hi" + 2);
  if (second.done === false) console.log(second.value);
  const third = e.next("not taken" + 3);
  if (third.done === false) console.log(third.value);
  let u = until();
  u.next();
  for (const line of ["a" + 1, "quit", "late" + 2]) {
    const r = u.next(line);
    if (r.done === false) console.log(r.value);
    else console.log("done");
  }
  let h = accumulate();
  console.log(drive(h, [0, 1, 2, 3]));
}
// expect: 5
// expect: 12
// expect: start!
// expect: dropped hi2
// expect: hi2!
// expect: got a1
// expect: done
// expect: done
// expect: 6
// case: generator_send_finishes
function* takes(): Generator<string, void, string> {
  const x = yield "a";
  console.log("got", x);
}

function* drops(): Generator<string, void, string> {
  yield "a";
}

function* never(): Generator<string, void, string> {
  console.log("ran");
}

function* stops(): Generator<string, void, string> {
  while (true) {
    const x = yield "more";
    if (x === "stop1") return;
    console.log("kept", x);
  }
}

function main() {
  let a = takes();
  a.next();
  console.log(a.next("hi" + 1).done);
  console.log(a.next("late" + 1).done);
  let b = drops();
  b.next();
  console.log(b.next("hi" + 2).done);
  let c = never();
  console.log(c.next("hi" + 3).done);
  let d = stops();
  d.next();
  d.next("go" + 1);
  console.log(d.next("stop" + 1).done);
}
// expect: got hi1
// expect: true
// expect: true
// expect: true
// expect: ran
// expect: true
// expect: kept go1
// expect: true
// case: generator_send_missing
function* g(): Generator<i64, void, i64> {
  const n = yield 1;
  yield n;
}

function main() {
  let it = g();
  it.next();
  it.next();
}
// panic: generator resumed without a value
// case: generator_send_moved
class Job { id: i64 = 0; }

function* g(): Generator<i64, void, Job> {
  const job = yield 1;
  yield job.id;
}

function main() {
  let it = g();
  it.next();
  const job = new Job();
  it.next(job);
  console.log(job.id);
}
// error: 'job' moved here
// case: generator_send_undeclared
function* g(): Generator<i64> {
  const n = yield 1;
}

function main() {
  let it = g();
}
// error: this 'yield' gives what 'next(x)' sends, so declare what that is, as in 'Generator<i64, void, string>'
// case: generator_send_wrong_type
function* g(): Generator<i64, void, i64> {
  const n = yield 1;
}

function main() {
  let it = g();
  it.next("one");
}
// error: argument of type '"one"' is not assignable to parameter of type 'i64'
// case: generator_send_return_type
function* g(): Generator<i64, string, i64> {
  yield 1;
}

function main() {
  let it = g();
}
// error: not all code paths return a value
// case: generator_send_compound
function at(): i64 {
  return 0;
}

function* g(): Generator<i64, void, i64> {
  let xs = [0];
  xs[at()] = yield 1;
}

function main() {
  let it = g();
}
// error: 'yield' can only be assigned with '=' to a variable or a field for now
// case: generator_next_const
function* g(): Generator<i64> {
  yield 1;
}

function main() {
  const it = g();
  const r = it.next();
}
// error: cannot advance 'it' because it is a constant
// case: generator_no_properties
function* words(xs: string[]): Generator<string> {
  for (const x of xs) yield x + "!";
}
function main() {
  let g = words(["a" + 1]);
  g.next();
  g.loop.b = 4;
  const r = g.next();
  if (r.done === false) console.log(r.value);
}
// error: property 'loop' does not exist on type 'Generator<string>'
// case: generator_not_an_object
function* words(xs: string[]): Generator<string> {
  for (const x of xs) yield x + "!";
}
function f(o: { state: i32 }): i32 { return o.state; }
function main() {
  let g = words(["a" + 1]);
  g.next();
  console.log(f(g));
}
// error: argument of type 'Generator<string>' is not assignable to parameter of type '{ state: i32 }'
// case: generator_own_reference
type Box = { name: string };
function* own(): Generator<string> {
  const b: Box = { name: "box" + 1 };
  const r: Ref<Box> = b;
  yield r.name;
  console.log(r.name);
}
function main() {
  for (const s of own()) console.log(s);
}
// error: a reference into 'b' is still in use at this 'yield'
// case: generator_panic
function* pick(xs: string[], at: usize[]): Generator<string> {
  const note = "picked " + xs.length;
  for (const i of at) {
    yield note + " " + xs[i];
  }
}

function main() {
  const outer = "outer" + 1;
  let g = pick(["a" + 1, "b" + 2], [0, 5]);
  const first = g.next();
  if (first.done === false) console.log(first.value, outer);
  for (const s of pick(["c" + 3], [0, 9])) console.log(s);
}
// expect: picked 2 a1 outer1
// expect: picked 1 c3
// panic: index out of bounds
// case: generator_pipeline
function* count(n: i64): Generator<i64> {
  for (let i = 0; i < n; i++) yield i;
}

function* evens(n: i64): Generator<i64> {
  for (let i = 0; i < n; i += 2) yield i;
}

function* label(prefix: string, n: i64): Generator<string> {
  for (const i of count(n)) yield prefix + i;
}

function* both(n: i64): Generator<string> {
  yield* label("a", n);
  yield "middle";
  yield* label("b" + n, 1);
  yield* ["x" + 1, "y"];
}

function sum(g: Generator<i64>): i64 {
  let total = 0;
  for (const v of g) total += v;
  return total;
}

function firstTwo(g: Mut<Generator<i64>>): i64 {
  const a = g.next();
  const b = g.next();
  if (a.done === false && b.done === false) return a.value * 10 + b.value;
  return -1;
}

function join(g: Generator<string>): string {
  let out = "";
  for (const s of g) out += s + ",";
  return out;
}

function main() {
  console.log(sum(count(5)), sum(evens(7)));
  let g = count(10);
  console.log(firstTwo(g), firstTwo(g));
  const rest = g.next();
  if (rest.done === false) console.log("then", rest.value);
  console.log(join(label("n", 3)));
  console.log(join(both(2)));
}
// expect: 10 12
// expect: 1 23
// expect: then 4
// expect: n0,n1,n2,
// expect: a0,a1,middle,b20,x1,y,
// case: generator_recursive
function* a(n: i64): Generator<i64> {
  if (n > 0) for (const x of a(n - 1)) yield x;
  yield n;
}
function main() {
  for (const x of a(3)) console.log(x);
}
// error: a generator can't make another of itself
// case: generator_reference_ends_in_yield
type Box = { name: string };
function* own(): Generator<string> {
  let b: Box = { name: "box" + 1 };
  const r: Ref<Box> = b;
  yield r.name.clone();
  yield "x";
}
function main() {
  for (const s of own()) console.log(s);
}
// expect: box1
// expect: x
// case: generator_return_empty
function* g(): Generator<i64, string> {
  yield 1;
  return;
}

function main() {
  const it = g();
}
// error: this generator returns 'string', so its 'return' needs a value
// case: generator_return_missing
function* g(n: i64): Generator<i64, string> {
  yield n;
  if (n > 0) return "big";
}

function main() {
  const it = g(1);
}
// error: not all code paths return a value
// case: generator_return_not_plain
function* g(): Generator<i64, string> {
  yield 1;
  return "x";
}

function total(it: Generator<i64>): i64 {
  let s = 0;
  for (const v of it) s += v;
  return s;
}

function main() {
  console.log(total(g()));
}
// error: it returns 'string', not nothing
// case: generator_return_resumed
function* once(): Generator<i64, string> {
  yield 1;
  return "end" + 1;
}

function main() {
  let g = once();
  g.next();
  const r = g.next();
  if (r.done === true) console.log(r.value);
  g.next();
}
// expect: end1
// panic: generator resumed after it finished
// case: generator_return_sends
function* sum(): Generator<i64, string, i64> {
  let total = 0;
  while (total < 10) {
    const n = yield total;
    total += n;
  }
  return "total " + total;
}

function main() {
  let g = sum();
  g.next();
  g.next(4);
  const r = g.next(8);
  if (r.done === true) console.log(r.value);
}
// expect: total 12
// case: generator_return_undeclared
function* g(): Generator<i64> {
  yield 1;
  return 2;
}

function main() {
  const it = g();
}
// error: to return a value from a generator, declare what it returns, as in 'Generator<i64, string>'
// case: generator_return_value
function* steps(n: i64): Generator<i64, string> {
  for (let i = 0; i < n; i++) yield i;
  return "finished after " + n;
}

function* parse(words: string[]): Generator<string, i64> {
  let count = 0;
  for (const w of words) {
    if (w === "stop") return count;
    count++;
    yield w;
  }
  return -1;
}

function main() {
  let g = steps(2);
  for (let k = 0; k < 3; k++) {
    const r = g.next();
    if (r.done === false) console.log("yield", r.value);
    else console.log("return", r.value);
  }
  let p = parse(["a" + 1, "b", "stop", "c"]);
  while (true) {
    const r = p.next();
    if (r.done === true) {
      console.log("count", r.value);
      break;
    }
    console.log(r.value);
  }
  for (const i of steps(2)) console.log("loop", i);
  for (const i of steps(3)) {
    if (i === 1) break;
    console.log("before", i);
  }
  let q = parse([]);
  const empty = q.next();
  if (empty.done === true) console.log("empty", empty.value);
}
// expect: yield 0
// expect: yield 1
// expect: return finished after 2
// expect: a1
// expect: b
// expect: count 2
// expect: loop 0
// expect: loop 1
// expect: before 0
// expect: empty -1
// case: generator_return_wrong_type
function* g(): Generator<i64, string> {
  yield 1;
  return 2;
}

function main() {
  const it = g();
}
// error: is not assignable to return type 'string'
// case: generator_stored_temporary
function* gen(xs: Ref<string[]>): Generator<string> {
  yield xs[0] + "!";
}
function main() {
  const g = gen(["a" + 1, "b" + 2]);
  for (const x of g) console.log(x);
}
// error: 'g' would keep borrowing this temporary
// case: generator_throws
function* parse(items: string[]): Generator<i64> throws string {
  for (const s of items) {
    if (s === "bad") throw "bad item: " + s;
    yield s.length as i64;
  }
}

function total(items: string[]): i64 throws string {
  let sum = 0;
  for (const n of parse(items)) sum += n;
  return sum;
}

function main() {
  let it = parse(["ab", "bad", "c"]);
  try {
    const a = it.next();
    if (a.done === false) console.log("first", a.value);
    it.next();
    console.log("unreachable");
  } catch (e) {
    console.log("caught", e);
  }
  try {
    const after = it.next();
    console.log("after", after.done);
  } catch (e) {
    console.log("not again", e);
  }
  try {
    for (const n of parse(["xyz", "bad"])) console.log("loop", n);
  } catch (e) {
    console.log("loop caught", e);
  }
  try {
    console.log(total(["a", "bc"]));
    console.log(total(["a", "bad"]));
  } catch (e) {
    console.log("total caught", e);
  }
}
// expect: first 2
// expect: caught bad item: bad
// expect: after true
// expect: loop 3
// expect: loop caught bad item: bad
// expect: 3
// expect: total caught bad item: bad
// case: generator_throws_passed_on
function* digits(s: string): Generator<i64> throws string {
  for (const c of s) {
    if (c === "x") throw `not a digit: ${c}`;
    yield c.length as i64;
  }
}

function main(): void throws string {
  for (const d of digits("12")) console.log(d);
  let g = digits("x");
  g.next();
}
// expect: 1
// expect: 1
// fails: not a digit: x
// case: generator_throws_undeclared
function* g(): Generator<i64> throws string {
  yield 1;
  throw "no";
}

function main() {
  let it = g();
  it.next();
}
// error: 'main' must declare 'throws string' after its return type since 'next' can throw 'string'
// case: generator_throws_loop_undeclared
function* g(): Generator<i64> throws string {
  throw "no";
}

function main() {
  for (const x of g()) console.log(x);
}
// error: since this generator can throw 'string'
// case: generator_throws_not_generator
function* g(): Generator<i64> throws string {
  yield 1;
}

function sum(g: Generator<i64>): i64 {
  let total = 0;
  for (const v of g) total += v;
  return total;
}

function main() {
  console.log(sum(g()));
}
// error: its 'next' throws 'string', which 'Generator<i64>' doesn't
// case: generator_throws_helper
function* g(): Generator<i64> throws string {
  yield 1;
}

function main() {
  const doubled = g().map((x) => x * 2);
}
// error: throws 'string'
// case: generator_wrong_element
function* words(): Generator<string> {
  yield "a";
}

function sum(g: Generator<i64>): i64 {
  let total = 0;
  for (const v of g) total += v;
  return total;
}

function main() {
  console.log(sum(words()));
}
// error: it yields 'string', not 'i64'
// case: generator_wrong_return_type
function* g(): i64 {
  yield 1;
}

function main() {
  const it = g();
}
// error: a generator function's return type is 'Generator<T>', the type of what it yields
// case: generator_wrong_yield
function* g(): Generator<i64> {
  yield "a";
}

function main() {
  const it = g();
}
// error: type '"a"' is not assignable to the generator's 'Generator<i64>'
// case: generator_yield_expression
function* g(): Generator<i64> {
  const x = 1 + (yield 2);
  yield x;
}

function main() {
  const it = g();
}
// error: this 'yield' gives what 'next(x)' sends, so declare what that is
// case: generator_yield_in_expressions
function* g(): Generator<i64, string, i64> {
  console.log("got", yield 1);
  const x = 10 + (yield 2);
  console.log(x);
  let n = 0;
  n += yield 3;
  console.log(n);
  if ((yield 4) > 5) console.log("big");
  return String(yield 5);
}

function main() {
  let it = g();
  const a = it.next(0);
  if (a.done === false) console.log(a.value);
  const b = it.next(7);
  if (b.done === false) console.log(b.value);
  const c = it.next(5);
  if (c.done === false) console.log(c.value);
  const d = it.next(4);
  if (d.done === false) console.log(d.value);
  const e = it.next(6);
  if (e.done === false) console.log(e.value);
  const f = it.next(9);
  if (f.done === true) console.log(f.value);
}
// expect: 1
// expect: got 7
// expect: 2
// expect: 15
// expect: 3
// expect: 4
// expect: 4
// expect: big
// expect: 5
// expect: 9
// case: generator_yield_operands_in_order
function noted(n: i64): i64 {
  console.log("ran", n);
  return n;
}

function* g(): Generator<i64, void, i64> {
  const sum = (yield noted(1)) + (yield noted(2)) * 10;
  console.log(sum);
  const xs = [yield 3, yield 4];
  console.log(xs[0], xs[1]);
  console.log(yield (yield 5) + 100);
}

function main() {
  let it = g();
  for (const v of [0, 1, 2, 30, 40, 6, 7]) {
    const r = it.next(v);
    if (r.done === false) console.log("yielded", r.value);
    else console.log("done");
  }
}
// expect: ran 1
// expect: yielded 1
// expect: ran 2
// expect: yielded 2
// expect: 21
// expect: yielded 3
// expect: yielded 4
// expect: 30 40
// expect: yielded 5
// expect: yielded 106
// expect: 7
// expect: done
// case: generator_yield_after_call
function two(): i64 {
  return 2;
}

function* g(): Generator<i64, void, i64> {
  console.log(two() + (yield 1));
}

function main() {
  let it = g();
}
// error: 'yield' isn't supported here yet
// case: generator_yield_short_circuit
function* g(): Generator<i64, void, i64> {
  const x = false;
  if (x && (yield 1) > 0) console.log("no");
}

function main() {
  let it = g();
}
// error: 'yield' isn't supported here yet
// case: generator_yield_in_arm
type Item = { kind: "one"; v: i64; name: string } | { kind: "two"; a: i64; b: i64 } | { kind: "none" };

function* g(items: Item[]): Generator<i64> {
  for (const item of items) {
    match (item) {
      case { kind: "one", v, name } => {
        yield v;
        yield name.length as i64;
      },
      case { kind: "two", a, b } => {
        yield a;
        yield b;
      },
      case _ => {},
    }
  }
}

function* owned(n: i64): Generator<string> {
  match (made(n)) {
    case { kind: "one", name } => {
      yield name;
      yield name + "!";
    },
    case _ => {},
  }
}

function made(n: i64): Item {
  return { kind: "one", v: n, name: "item" + n };
}

function main() {
  for (const x of g([{ kind: "one", v: 1, name: "abc" }, { kind: "none" }, { kind: "two", a: 5, b: 6 }])) console.log(x);
  for (const s of owned(7)) console.log(s);
  for (const s of owned(8)) {
    console.log(s);
    break;
  }
}
// expect: 1
// expect: 3
// expect: 5
// expect: 6
// expect: item7
// expect: item7!
// expect: item8
// case: generator_yield_in_finally
function* g(): Generator<i64> {
  try {
    console.log("body");
  } finally {
    yield 2;
  }
}

function main() {
  const it = g();
}
// error: 'yield' statements in a 'finally' are not supported yet
// case: generator_yield_in_try_finally
// expect: 1
// expect: cleanup
// expect: after
function* g(): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log("cleanup");
  }
}
function main() {
  for (const x of g()) {
    console.log(x);
    break;
  }
  console.log("after");
}
// case: generator_yield_outside
function main() {
  yield 1;
}
// error: 'yield' can only be used inside a 'function*'
// case: generator_yields_reference
function* refs(xs: string[]): Generator<Ref<string>> {
  for (const x of xs) yield x;
}
function main() {
  let g = refs(["a" + 1, "b" + 2]);
  const r = g.next();
  g = refs(["c" + 3]);
  if (r.done === false) console.log(r.value);
}
// error: can't yield a reference to 'x', which lives in the generator's own frame
// case: generator_yields_reference_to_local
class Point { constructor(public x: i64) {} }
function* made(n: i64): Generator<Ref<Point>> {
  const local = new Point(n);
  yield local;
}
function main() {
  for (const r of made(1)) console.log(r.x);
}
// error: can't yield a reference to 'local'
// case: generator_yields_references_into_argument
class Point { constructor(public x: i64) {} }
function* refs(xs: Ref<Point[]>): Generator<Ref<Point>> {
  for (const p of xs) yield p;
}
function* twice(xs: Ref<Point[]>): Generator<Ref<Point>> {
  const first: Ref<Point> = xs[0]!;
  yield first;
  yield first;
}
class Bag {
  items: Point[] = [];
  *each(): Generator<Ref<Point>> {
    for (const p of this.items) yield p;
  }
}
function main() {
  const ps = [new Point(1), new Point(2)];
  for (const r of refs(ps)) console.log(r.x);
  let kept: Ref<Point>[] = [];
  for (const r of refs(ps)) kept.push(r);
  console.log(kept.length, kept[1]!.x);
  let g = refs(ps);
  const a = g.next();
  const b = g.next();
  if (a.done === false) {
    if (b.done === false) console.log(a.value.x + b.value.x);
  }
  for (const r of twice(ps)) console.log(r.x);
  let bag = new Bag();
  bag.items.push(new Point(7));
  for (const r of bag.each()) console.log(r.x);
}
// expect: 1
// expect: 2
// expect: 2 2
// expect: 3
// expect: 1
// expect: 1
// expect: 7
// case: generator_yields_mutable_references
class Point { constructor(public x: i64) {} }
function* muts(xs: Mut<Point[]>): Generator<Mut<Point>> {
  for (let i: usize = 0; i < xs.length; i++) yield xs[i]!;
}
function main() {
  let ps = [new Point(1), new Point(2)];
  for (const m of muts(ps)) m.x += 10;
  console.log(ps[0]!.x, ps[1]!.x);
}
// expect: 11 12
// case: generator_yielded_reference_keeps_argument_borrowed
class Point { constructor(public x: i64) {} }
function* refs(xs: Ref<Point[]>): Generator<Ref<Point>> {
  for (const p of xs) yield p;
}
function main() {
  let ps = [new Point(1), new Point(2)];
  let g = refs(ps);
  const a = g.next();
  ps.push(new Point(3));
  if (a.done === false) console.log(a.value.x);
}
// error: cannot change 'ps' while 'a' borrows 'ps' and is used later
// case: generator_yielded_reference_ends_before_change
class Point { constructor(public x: i64) {} }
function* refs(xs: Ref<Point[]>): Generator<Ref<Point>> {
  for (const p of xs) yield p;
}
function main() {
  let ps = [new Point(1), new Point(2)];
  let g = refs(ps);
  const a = g.next();
  if (a.done === false) console.log(a.value.x);
  ps.push(new Point(3));
  console.log(ps.length);
}
// expect: 1
// expect: 3
// case: generator_method_yielded_references_keep_this_borrowed
class Point { constructor(public x: i64) {} }
class Bag {
  items: Point[] = [];
  *each(): Generator<Ref<Point>> {
    for (const p of this.items) yield p;
  }
}
function main() {
  let bag = new Bag();
  bag.items.push(new Point(7));
  let kept: Ref<Point>[] = [];
  for (const r of bag.each()) kept.push(r);
  bag.items.push(new Point(8));
  console.log(kept[0]!.x);
}
// error: cannot change 'bag.items' while 'kept' borrows 'bag' and is used later
// case: generator_method
class Bag {
  items: string[];
  counts: Map<string, i64> = new Map();
  constructor(items: string[]) {
    this.items = items;
    for (const s of this.items) this.counts.set(s, s.length as i64);
  }
  *each(): Generator<string> {
    for (const s of this.items) yield s + "!";
  }
  *keys(): Generator<string> {
    for (const k of this.counts.keys()) yield k;
  }
  *entries(): Generator<[string, i64]> {
    for (const [k, v] of this.counts) yield [k, v];
  }
  *above(min: i64): Generator<string> {
    for (const [k, v] of this.counts) if (v > min) yield k;
  }
}
function main() {
  const b = new Bag(["a", "bb" + 1]);
  for (const s of b.each()) console.log(s);
  for (const k of b.keys()) console.log(k);
  for (const [k, v] of b.entries()) console.log(k, v);
  for (const k of b.above(1)) console.log("above", k);
  let g = b.each();
  const r = g.next();
  if (r.done === false) console.log("next", r.value);
  console.log(b.each().map((s) => s + "?").toArray());
  console.log(b.items.length);
}
// expect: a!
// expect: bb1!
// expect: a
// expect: bb1
// expect: a 1
// expect: bb1 3
// expect: above bb1
// expect: next a!
// expect: [ 'a!?', 'bb1!?' ]
// expect: 2
// case: generator_method_static_and_generic
class Box<T> {
  items: T[];
  constructor(items: T[]) { this.items = items; }
  *each(): Generator<T> {
    for (const x of this.items) yield x.clone();
  }
  *mapped<U>(f: (x: Ref<T>) => U): Generator<U> {
    for (const x of this.items) yield f(x);
  }
  static *repeat<U>(x: U, n: i64): Generator<U> {
    for (let i = 0; i < n; i++) yield x.clone();
  }
}
class Count {
  static *upTo(n: i64): Generator<i64> {
    for (let i = 0; i < n; i++) yield i;
  }
}
function main() {
  const b = new Box<i64>([1, 2]);
  for (const x of b.each()) console.log(x);
  const c = new Box(["p" + 1]);
  for (const s of c.each()) console.log(s);
  for (const s of b.mapped((x) => "v" + x)) console.log(s);
  for (const s of Box.repeat("z", 2)) console.log(s);
  for (const i of Count.upTo(3)) console.log(i);
}
// expect: 1
// expect: 2
// expect: p1
// expect: v1
// expect: v2
// expect: z
// expect: z
// expect: 0
// expect: 1
// expect: 2
// case: generator_method_receivers
class Bag {
  items: string[] = [];
  n: i64 = 0;
  *each(): Generator<string> {
    for (const s of this.items) yield s;
  }
  *bump(this: Mut<this>): Generator<i64> {
    for (let i = 0; i < 3; i++) {
      this.n++;
      yield this.n;
    }
  }
  *eat(this: Own<this>): Generator<string> {
    for (const s of this.items) yield s + "#";
  }
}
class Sub extends Bag {
  *more(): Generator<string> {
    for (const s of this.each()) yield s + "+";
  }
  *each(): Generator<string> {
    for (const s of super.each()) yield s + "^";
  }
}
function main() {
  let b = new Bag();
  b.items.push("a" + 1);
  b.items.push("b");
  for (const i of b.bump()) console.log(i);
  console.log(b.n);
  let s = new Sub();
  s.items.push("c" + 2);
  for (const x of s.more()) console.log(x);
  for (const x of s.each()) console.log(x);
  for (const x of b.eat()) console.log(x);
}
// expect: 1
// expect: 2
// expect: 3
// expect: 3
// expect: c2^+
// expect: c2^
// expect: a1#
// expect: b#
// case: generator_method_borrows_for_of
class Bag {
  items: string[] = [];
  *each(): Generator<string> {
    for (const s of this.items) yield s;
  }
  add(this: Mut<this>, s: string) { this.items.push(s); }
}
function main() {
  let b = new Bag();
  b.add("a");
  for (const s of b.each()) b.add(s);
}
// error: 11:29: error[E0203]: cannot mutably lend 'b' while a 'for...of' loop borrows 'b' and is used later
// case: generator_method_borrows_field_write
class Bag {
  items: string[] = [];
  *each(): Generator<string> {
    for (const s of this.items) yield s;
  }
}
function main() {
  let b = new Bag();
  let g = b.each();
  b.items.push("x");
  g.next();
}
// error: 10:3: error[E0203]: cannot change 'b.items' while 'g' borrows 'b' and is used later
// case: generator_method_borrows_move
class Bag {
  items: string[] = [];
  *each(): Generator<string> {
    for (const s of this.items) yield s;
  }
}
function main() {
  const b = new Bag();
  let g = b.each();
  const moved = b;
  g.next();
  console.log(moved.items.length);
}
// error: 10:17: error[E0203]: cannot move 'b' while 'g' borrows 'b' and is used later
// case: generator_method_borrow_ends
class Bag {
  items: string[] = [];
  *each(): Generator<string> {
    for (const s of this.items) yield s;
  }
}
function main() {
  let b = new Bag();
  b.items.push("a");
  let g = b.each();
  const r = g.next();
  if (r.done === false) console.log(r.value);
  b.items.push("z");
  console.log(b.items.length);
}
// expect: a
// expect: 2
// case: generator_method_temporary_receiver_loop
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  *each(): Generator<string> { for (const s of this.items) yield s; }
}
function main() {
  for (const s of new Bag("a" + 1).each()) console.log(s);
}
// error: 7:19: error[E0204]: 'for...of' would keep borrowing this temporary
// case: generator_method_temporary_receiver_held
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  *each(): Generator<string> { for (const s of this.items) yield s; }
}
function main() {
  let g = new Bag("a" + 1).each();
  const r = g.next();
  if (r.done === false) console.log(r.value);
}
// error: 7:11: error[E0204]: 'g' would keep borrowing this temporary
// case: generator_method_temporary_receiver_used_in_statement
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  *each(): Generator<string> { for (const s of this.items) yield s; }
  *eat(this: Own<this>): Generator<string> { for (const s of this.items) yield s + "#"; }
}
function mk(): Bag { return new Bag("a" + 1); }
function main() {
  console.log(mk().each().toArray());
  for (const s of new Bag("b" + 2).eat()) console.log(s);
  let g = new Bag("c" + 3).eat();
  const r = g.next();
  if (r.done === false) console.log(r.value);
}
// expect: [ 'a1' ]
// expect: b2#
// expect: c3#
// case: generator_spread_in_a_generic_class_method
// expect: a,b
class Box<V> {
  items: V[] = [];
  *entries(): Generator<V> {
    for (const x of this.items) yield x.clone();
  }
  copy(): V[] {
    return [...this.entries()];
  }
}
function main() {
  let b = new Box<string>();
  b.items.push("a");
  b.items.push("b");
  console.log(b.copy().join(","));
}
// case: generator_return
// expect: 1
// expect: cleanup
// expect: true true
// `return()` ends a generator where it stopped, running its `finally` blocks.
function* count(): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log("cleanup");
  }
}
function main() {
  let g = count();
  const a = g.next();
  if (a.done === false) console.log(a.value);
  const r = g.return();
  const after = g.next();
  console.log(r.done, after.done);
}
// case: generator_return_unstarted
// expect: true
// A generator ended before it started never runs its body.
function* noisy(): Generator<i64> {
  console.log("ran");
  yield 1;
}
function main() {
  let g = noisy();
  const r = g.return();
  console.log(r.done && g.next().done);
}
// case: generator_break_returns
// expect: 1
// expect: 2
// expect: closed
// expect: after
// `break` in `for...of` ends the generator through `return()`.
function* count(): Generator<i64> {
  try {
    let i = 1;
    while (true) yield i++;
  } finally {
    console.log("closed");
  }
}
function main() {
  for (const n of count()) {
    console.log(n);
    if (n === 2) break;
  }
  console.log("after");
}
// case: generator_return_valued
// error: 'return' takes 1 argument, the value the generator returns, a 'string'
function* g(): Generator<i64, string> { yield 1; return "x"; }
function main() { let it = g(); it.return(); }
// case: generator_return_given
// expect: cleanup
// expect: early
// `return(v)` ends a generator that returns a value through its `finally` blocks, giving `v`.
function* steps(): Generator<i64, string> {
  try {
    yield 1;
    yield 2;
    return "end";
  } finally {
    console.log("cleanup");
  }
}
function main() {
  let g = steps();
  g.next();
  const r = g.return("early");
  if (r.done === true) console.log(r.value);
}
// case: generator_return_given_unstarted
// expect: never ran
// expect: ran
// expect: again
function* one(): Generator<i64, string> {
  console.log("ran");
  yield 1;
  return "end";
}
function main() {
  let a = one();
  const r = a.return("never ran");
  if (r.done === true) console.log(r.value);
  let b = one();
  b.next();
  b.next();
  const s = b.return("again");
  if (s.done === true) console.log(s.value);
}
// case: generator_throw_caught
// expect: working
// expect: caught oops
// expect: recovered
// expect: working
// `throw(e)` raises `e` at the `yield` the generator stopped at, where its catch takes it.
function* worker(): Generator<string> throws string {
  while (true) {
    try {
      yield "working";
    } catch (e) {
      console.log("caught " + e);
      yield "recovered";
    }
  }
}
function main(): void throws string {
  let g = worker();
  const a = g.next();
  if (a.done === false) console.log(a.value);
  const b = g.throw("oops");
  if (b.done === false) console.log(b.value);
  const c = g.next();
  if (c.done === false) console.log(c.value);
}
// case: generator_throw_uncaught
// expect: 1
// expect: cleanup
// expect: caught stop
// expect: true
// An error the generator doesn't catch runs its `finally` blocks and comes out of `throw()`.
function* steps(): Generator<i64> throws string {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log("cleanup");
  }
}
function main(): void throws string {
  let g = steps();
  const a = g.next();
  if (a.done === false) console.log(a.value);
  try {
    g.throw("stop");
    console.log("not here");
  } catch (e) {
    console.log("caught " + e);
  }
  console.log(g.next().done);
}
// case: generator_throw_unstarted
// expect: caught early
// expect: true
// A generator not started is finished without running, and the error comes straight back.
function* g(): Generator<i64> throws string {
  console.log("ran");
  yield 1;
}
function main(): void throws string {
  let it = g();
  try {
    it.throw("early");
  } catch (e) {
    console.log("caught " + e);
  }
  console.log(it.next().done);
}
// case: generator_throw_undeclared
// error: 'throw' raises an error inside the generator, and this one declares none
function* g(): Generator<i64> { yield 1; }
function main() { let it = g(); it.throw("x"); }
// case: generator_throw_wrong_type
// error: is not assignable to parameter of type 'string'
function* g(): Generator<i64> throws string { yield 1; }
function main(): void throws string { let it = g(); it.throw(true); }
// case: generator_reads_operands_before_a_yield
// expect: 1
// expect: 6
// expect: 1 1 9
function* g(): Generator<i64, void, i64> {
  let c = { n: 1 };
  const held: Mut<{ n: i64 }> = c;
  const sum = held.n + (yield 1);
  console.log(sum);
  function set(n: i64): i64 {
    k = n;
    return n;
  }
  let k: i64 = 1;
  const all = [k, yield set(9), k];
  console.log(all[0], all[1], all[2]);
}
function main() {
  let it = g();
  it.next(0);
  console.log(1);
  it.next(5);
  it.next(1);
}
// case: generator_makes_a_choice_before_a_yield
// expect: pick
// expect: resumed
// expect: 15
function pick(): boolean {
  console.log("pick");
  return true;
}
function shown(o: Ref<{ n: i64 }>, n: i64): i64 {
  return o.n * 10 + n;
}
function* g(): Generator<i64, void, i64> {
  const a = { n: 1 };
  const b = { n: 2 };
  console.log(shown(pick() ? a : b, yield 1));
}
function main() {
  let it = g();
  it.next(0);
  console.log("resumed");
  it.next(5);
}
// case: generator_takes_a_choices_type_from_its_use
// error: 'yield' isn't supported here yet
function one(): i64 {
  return 1;
}
function* g(some: boolean): Generator<i64, void, i64> {
  const all: i64[][] = [some ? [one()] : [], [yield 1]];
  console.log(all.length);
}
function main() {
  let it = g(true);
  it.next(0);
}
// case: generator_yields_closures
function* steps(): Generator<() => i64> {
  yield () => 1;
  yield () => 2;
}
function twice(f: () => i64): i64 { return f() + f(); }
function main(): void {
  for (const f of steps()) console.log(f(), f());
  for (const f of steps()) console.log(twice(f));
  let g = steps();
  const first = g.next();
  if (first.done === false) console.log(first.value());
}
// expect: 1 1
// expect: 2 2
// expect: 2
// expect: 4
// expect: 1
// case: generator_closures_kept
function* steps(): Generator<() => i64> {
  yield () => 1;
  yield () => 2;
}
function main(): void {
  let kept: (() => i64)[] = [];
  for (const f of steps()) kept.push(f);
  for (const f of kept) console.log(f());
  const all = [...steps()];
  console.log(all.length, all[1]!());
  const from = Array.from(steps());
  console.log(from.map((f) => f() * 10));
}
// expect: 1
// expect: 2
// expect: 2 2
// expect: [ 10, 20 ]
// case: generator_closures_capture
function* greet(name: string): Generator<() => string> {
  const a = name + "!";
  yield () => a;
  for (let i = 0; i < 2; i++) {
    const t = a + i;
    yield () => t + i;
  }
}
function main(): void {
  let kept: (() => string)[] = [];
  for (const f of greet("x")) {
    console.log(f(), f());
    kept.push(f);
  }
  for (const f of kept) console.log(f());
  for (const f of greet("y")) {
    console.log(f());
    break;
  }
}
// expect: x! x!
// expect: x!00 x!00
// expect: x!11 x!11
// expect: x!
// expect: x!00
// expect: x!11
// expect: y!
// case: generator_closures_this
class C {
  name: string = "n" + 1;
  *all(): Generator<() => string> {
    const name = this.name.clone();
    yield () => name;
  }
}
function main(): void {
  const c = new C();
  for (const f of c.all()) console.log(f());
}
// expect: n1
// case: generator_closure_borrows_this
class C {
  name: string = "n" + 1;
  *all(): Generator<() => string> {
    yield () => this.name;
  }
}
function main(): void {
  const c = new C();
  for (const f of c.all()) console.log(f());
}
// error: error[E0210]: this closure borrows 'this', but a stored callable owns what it captures
// case: generator_closures_take_and_throw
function* ops(): Generator<(n: i64) => i64 throws Error> {
  yield (n) => n + 1;
  yield (n) => {
    if (n > 1) throw new Error("big");
    return n;
  };
}
function main(): void {
  for (const f of ops()) {
    try {
      console.log(f(1), f(2));
    } catch (e) {
      console.log(e.message);
    }
  }
}
// expect: 2 3
// expect: big
// case: generator_closures_through_helpers
function* steps(): Generator<() => i64> {
  yield () => 1;
  yield () => 2;
}
function main(): void {
  for (const f of steps().take(1)) console.log(f());
  console.log(steps().map((f) => f() + 1).toArray());
  for (const f of steps().filter((f) => f() > 1)) console.log(f());
  console.log(steps().reduce((a, f) => a + f(), 0));
  for (const [a, b] of steps().zip(steps())) console.log(a(), b());
}
// expect: 1
// expect: [ 2, 3 ]
// expect: 2
// expect: 3
// expect: 1 1
// expect: 2 2
// case: generator_closures_delegated
function* steps(): Generator<() => i64> {
  yield () => 1;
  yield () => 2;
}
function* more(): Generator<() => i64> {
  yield* steps();
  yield () => 3;
}
function main(): void {
  for (const f of more()) console.log(f());
}
// expect: 1
// expect: 2
// expect: 3
// case: generator_closures_returned_and_sent
function* s(): Generator<i64, () => string, () => string> {
  const f = yield 1;
  const t = f() + "?";
  return () => t;
}
function main(): void {
  let g = s();
  g.next(() => "unused");
  const r = g.next(() => "sent");
  if (r.done === true) console.log(r.value());
}
// expect: sent?
// case: generator_closures_as_parameters
function* steps(): Generator<() => i64> {
  yield () => 1;
  yield () => 2;
}
class Bag {
  *[Symbol.iterator](): IterableIterator<() => i64> {
    yield () => 3;
  }
}
function all(xs: Iterable<() => i64>): void {
  for (const f of xs) console.log(f());
}
function run(xs: Generator<() => i64>): void {
  for (const f of xs) console.log(f());
}
function main(): void {
  all(steps());
  run(steps());
  const bag = new Bag();
  all(bag);
}
// expect: 1
// expect: 2
// expect: 1
// expect: 2
// expect: 3
// case: generator_yields_promises
async function three(): Promise<i64> {
  return 3;
}
function* s(): Generator<Promise<i64>> {
  yield three();
  yield three();
}
function* fns(): Generator<() => Promise<i64>> {
  yield async () => 4;
}
async function main() {
  for (const p of s()) console.log(await p);
  for (const f of fns()) console.log(await f());
}
// expect: 3
// expect: 3
// expect: 4
// case: generator_closures_inferred
function* s() {
  yield () => 1;
  yield () => 2;
}
function main(): void {
  for (const f of s()) console.log(f());
}
// error: error[E0101]: this generator already yields another function; write its return type, like 'Generator<() => i64>', to yield both
// case: generator_yields_generators
function* words(at: string): Generator<string> {
  try {
    yield at + 1;
    yield at + 2;
  } finally {
    console.log("closed " + at);
  }
}
function* all(): Generator<Generator<string>> {
  yield words("a");
  yield words("b");
}
function* more(): Generator<Generator<string>> {
  yield* all();
  yield words("c");
}
function main(): void {
  for (const g of more()) for (const w of g) console.log(w);
  for (const g of all()) {
    for (const w of g) {
      console.log(w);
      break;
    }
    break;
  }
}
// expect: a1
// expect: a2
// expect: closed a
// expect: b1
// expect: b2
// expect: closed b
// expect: c1
// expect: c2
// expect: closed c
// expect: a1
// expect: closed a
// case: generator_returns_a_generator
function* words(): Generator<string> {
  yield "w" + 1;
}
function* s(): Generator<i64, Generator<string>> {
  yield 5;
  return words();
}
function main(): void {
  for (const n of s()) console.log(n);
  let g = s();
  let r = g.next();
  r = g.next();
  if (r.done === true) {
    let rest = r.value;
    for (const w of rest) console.log(w);
  }
}
// expect: 5
// expect: w1
// case: generator_yielded_generators_kept
function* words(at: string): Generator<string> {
  yield at + 1;
  yield at + 2;
}
function* all(): Generator<Generator<string>> {
  yield words("a");
  yield words("b");
}
function main(): void {
  let kept = all().toArray();
  while (kept.length > 0) {
    let g = kept.shift()!;
    const r = g.next();
    if (r.done === false) console.log(r.value);
  }
  let o = all();
  const r = o.next();
  if (r.done === false) {
    let h = { g: r.value };
    for (const w of h.g) console.log(w);
  }
  console.log(all().flatMap((g) => g).toArray());
}
// expect: a1
// expect: b1
// expect: a1
// expect: a2
// expect: [ 'a1', 'a2', 'b1', 'b2' ]
// case: generator_yields_generators_passed_on
function* one<T>(x: T): Generator<T> {
  yield x;
}
function* each<T>(x: T, y: T): Generator<Generator<T>> {
  yield one(x);
  yield one(y);
}
function made(): Generator<Generator<string>> {
  return each("a" + 1, "b");
}
function show(gs: Generator<Generator<string>>): void {
  for (const g of gs) for (const w of g) console.log(w);
}
function main(): void {
  show(made());
  const held: Generator<Generator<i64>> = each(1, 2);
  for (const g of held) for (const n of g) console.log(n);
}
// expect: a1
// expect: b
// expect: 1
// expect: 2
// case: generator_yields_iterables
function* rows(): IterableIterator<Iterable<string>> {
  yield ["a" + 1, "b"];
  yield ["c"];
}
function main(): void {
  for (const row of rows()) for (const x of row) console.log(x);
}
// expect: a1
// expect: b
// expect: c
// case: generator_yields_interface
interface Shape {
  area(): i64;
}
class Square implements Shape {
  constructor(public side: i64) {}
  area(): i64 {
    return this.side * this.side;
  }
}
function* shapes(): Generator<Shape, Shape> {
  yield new Square(2);
  return new Square(3);
}
function main(): void {
  let g = shapes();
  const first = g.next();
  if (first.done === false) console.log(first.value.area());
  const last = g.next();
  if (last.done === true) console.log(last.value.area());
}
// expect: 4
// expect: 9
// case: generator_yields_interface_two_types
interface Shape {
  area(): i64;
}
class Square implements Shape {
  constructor(public side: i64) {}
  area(): i64 {
    return this.side * this.side;
  }
}
class Dot implements Shape {
  area(): i64 {
    return 0;
  }
}
function* shapes(): Generator<Shape> {
  yield new Square(2);
  yield new Dot();
}
function main(): void {
  for (const s of shapes()) console.log(s.area());
}
// error: error[E0101]: 'Shape' describes values of many types, and a generator yields one of them; this one already yields 'Square', not 'Dot', so write 'Dyn<Shape>' in its return type for both
// case: generator_yields_two_generators
function* a(): Generator<i64> {
  yield 1;
}
function* b(): Generator<i64> {
  yield 2;
}
function* s(): Generator<Generator<i64>> {
  yield a();
  yield b();
}
function main(): void {
  for (const g of s()) for (const n of g) console.log(n);
}
// error: error[E0101]: each generator function's result is a type of its own, and this generator already yields another function's; give it the results of one function, which can 'yield*' the others
// case: generator_yields_wrong_generator
function* words(): Generator<string> {
  yield "a";
}
function* s(): Generator<Generator<i64>> {
  yield words();
}
function main(): void {
  for (const g of s()) for (const n of g) console.log(n);
}
// error: error[E0101]: type 'Generator<string>' is not assignable to the 'Generator<i64>' this generator yields: it yields 'string', not 'i64'
// case: generator_never_yields_a_generator
function* s(): Generator<Generator<i64>> {
  console.log(1);
}
function main(): void {
  for (const g of s()) for (const n of g) console.log(n);
}
// error: error[E0606]: 'Generator<i64>' describes values of many types, and this generator never yields one to tell which it gives
// case: generator_sent_a_generator
function* s(): Generator<i64, void, Generator<i64>> {
  const g = yield 5;
  for (const n of g) yield n;
}
function main(): void {
  let g = s();
  g.next();
}
// error: error[E0115]: a value sent into a generator has one type, and 'Generator<i64>' describes many; pass it to the generator function as a parameter instead
// case: generator_sent_an_interface
interface Shape {
  area(): i64;
}
function* s(): Generator<i64, void, Shape> {
  const x = yield 5;
  yield x.area();
}
function main(): void {
  let g = s();
  g.next();
}
// error: error[E0115]: a value sent into a generator has one type, and the interface 'Shape' describes many; use 'Dyn<Shape>', or pass it to the generator function as a parameter
// case: generator_iterable_parameter_of_generators
function* a(): Generator<i64> {
  yield 1;
}
function* s(): Generator<Generator<i64>> {
  yield a();
}
function all(xs: Iterable<Generator<i64>>): void {}
function main(): void {
  all(s());
}
// error: it gives 'Generator<i64>', only one of the types 'Generator<i64>' describes; a parameter can take them as 'Iterable<T>' with 'T extends Generator<i64>'
// case: generator_returned_by_stored_function
function* s(): Generator<i64> {
  yield 1;
}
function main(): void {
  const h: () => Generator<i64> = () => s();
  for (const n of h()) console.log(n);
}
// error: error[E0115]: a stored function can't return 'Generator<i64>', since each function returns a type of its own for it
// case: generator_closures_apart
function* s() {
  yield () => 1;
  yield () => "a";
}
function main(): void {
  for (const f of s()) console.log(f());
}
// error: error[E0101]: this generator already yields '() => i64', and this function is '() => "a"'; give both the same types, or write a return type naming a function type they both fit
// case: generator_closure_borrows_parameter
function* sizes(xs: Ref<string[]>): Generator<() => usize> {
  yield () => xs.length;
}
function main(): void {
  const xs = ["a"];
  for (const f of sizes(xs)) console.log(f());
}
// error: error[E0210]: this closure borrows 'xs', but a stored callable owns what it captures; clone what it needs from 'xs' into a const first, and use the const in a 'move' closure
// case: generator_yields_generators_in_generic_class
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  *one(): Generator<T> {
    yield this.v.clone();
  }
  get first(): Generator<T> {
    return this.one();
  }
  *all(): Generator<Generator<T>> {
    yield this.one();
    yield this.first;
  }
  *ends(): Generator<i64, Generator<T>> {
    yield 1;
    return this.one();
  }
  *plain() {
    yield this.one();
  }
}
class Sub<T> extends Box<T> {
  constructor(v: T) {
    super(v);
  }
  *more(): Generator<Generator<T>> {
    yield* this.all();
    yield this.one();
  }
}
class Outer<T> {
  b: Box<T>;
  constructor(v: T) {
    this.b = new Box(v);
  }
  show(): void {
    for (const g of this.b.all()) for (const x of g) console.log(x);
  }
}
function main(): void {
  const s = new Sub("s" + 1);
  const n = new Sub(2);
  for (const g of n.more()) for (const x of g) console.log(x);
  for (const g of s.more()) for (const x of g) console.log(x);
  for (const g of s.plain()) for (const x of g) console.log(x);
  new Outer("o" + 1).show();
  new Outer(3).show();
  let k = n.ends();
  k.next();
  const r = k.next();
  if (r.done === true) for (const x of r.value) console.log(x + 40);
}
// expect: 2
// expect: 2
// expect: 2
// expect: s1
// expect: s1
// expect: s1
// expect: s1
// expect: o1
// expect: o1
// expect: 3
// expect: 3
// expect: 42
// case: generator_never_returns_its_interface
interface Shape {
  area(): i64;
}
function* count(): Generator<i64, Shape> {
  let i = 0;
  while (true) {
    yield i;
    i++;
  }
}
function same(): Generator<i64, Shape> {
  return count();
}
function show(g: Generator<i64, Shape>): void {
  for (const x of g) {
    if (x > 1) break;
    console.log(x);
  }
}
function last(g: Generator<i64, Shape>): void {
  let k = g;
  const r = k.next();
  if (r.done === true) console.log(r.value.area());
  else console.log(r.value);
}
function main(): void {
  show(same());
  last(count());
}
// expect: 0
// expect: 1
// expect: 0
// case: iterable_returned_of_an_interface
interface Shape {
  area(): i64;
}
class Dot implements Shape {
  area(): i64 {
    return 0;
  }
}
function dots(): Iterable<Shape> {
  return [new Dot()];
}
function main(): void {
  for (const x of dots()) console.log(x.area());
}
// error: it gives 'Dot', only one of the types 'Shape' describes; a parameter can take them as 'Iterable<T>' with 'T extends Shape', and anywhere can name the one type, as 'Iterable<Dot>'
// case: stored_function_returning_an_interface
interface Shape {
  area(): i64;
}
class Dot implements Shape {
  area(): i64 {
    return 0;
  }
}
function main(): void {
  const h: () => Shape = () => new Dot();
  console.log(h().area());
}
// error: have it and the closure return 'Dyn<Shape>', as in '(): Dyn<Shape> => ...'
// case: closure_moved_borrowing_this
class Held {
  cb: () => string;
  constructor(cb: () => string) {
    this.cb = cb;
  }
}
class Named {
  name: string = "n" + 1;
  held(): Held {
    return new Held(move () => this.name);
  }
}
function main(): void {
  console.log(new Named().held().cb());
}
// error: error[E0210]: this closure borrows 'this', but a stored callable owns what it captures; clone what it needs from 'this' into a const first, and use the const in a 'move' closure
// case: generator_void_parameters
// `void` as what `next` sends or a generator returns is nothing, however it is written.
// expect: true
// expect: false
// expect: true
// expect: a
// expect: b
// expect: 2
// expect: 7
// expect: false
// expect: 4
// expect: stop
type Script<N> = Generator<string, void, N>;
function* flags(): Generator<boolean, void, void> {
  yield true;
  yield false;
}
function* script(): Script<void> {
  yield "a";
  yield "b";
}
class Counter {
  n: i64 = 2;
  *each(): Generator<i64, void, void> {
    yield this.n;
  }
}
function* lengths<R, N>(from: string[], last: R): Generator<i64, R, N> {
  yield from.length as i64 + 6;
  return last;
}
class Holder<G extends Generator<string, void, void>> {
  constructor(public held: G) {}
}
function run<G extends Generator<string, void, void>>(g: Mut<G>): void {
  g.next();
  g.return();
}
function main(): void {
  for (const f of flags()) console.log(f);
  let own = flags();
  own.next();
  own.next();
  console.log(own.next().done);
  for (const s of script()) console.log(s);
  const counter = new Counter();
  for (const n of counter.each()) console.log(n);
  let counted = lengths<i64, void>(["x"], 4);
  const first = counted.next();
  if (first.done === false) console.log(first.value);
  console.log(first.done);
  const last = counted.next();
  if (last.done === true) console.log(last.value);
  let holder = new Holder(script());
  run(holder.held);
  console.log(holder.held.next().done ? "stop" : "on");
}
// case: generator_yields_void
// A generator of `void` yields `undefined`.
// expect: 2
// expect: ran
function* ticks(): Generator<void, void, void> {
  yield undefined;
  yield undefined;
}
function* none(): Generator<void> {
  console.log("ran");
}
function main(): void {
  let n: i64 = 0;
  for (const _t of ticks()) n += 1;
  console.log(n);
  for (const _t of none()) console.log("never");
}
// case: generator_send_nothing_is_undefined
// Resumed with nothing, a `yield` gives `undefined` where the type sent allows it, as in JavaScript.
// expect: none
// expect: sent sent
// expect: none
// expect: null
function* asks(): Generator<i64, void, string | undefined> {
  for (let i: i64 = 0; i < 3; i++) {
    const got = yield i;
    console.log(got ?? "none");
  }
}
function* any(): Generator<i64, void, unknown> {
  const got = yield 1;
  console.log(got);
}
function main(): void {
  let g = asks();
  g.next();
  g.next();
  g.next("sent ".repeat(2).trim());
  g.next();
  for (const _x of any()) {}
}
// case: generator_void_sent_used
// error: this 'yield' gives what 'next(x)' sends, so declare what that is, as in 'Generator<string, void, string>'
function* g(): Generator<string, void, void> {
  const x = yield "a";
}
function main(): void {
  for (const s of g()) console.log(s);
}
// case: generator_generic_void_calls
// In a generic, a `yield` or `return` of a call giving `void` runs it.
// expect: ran
// expect: ran
// expect: 2
// expect: last
// expect: true
// expect: resumed
function* twice<T>(f: () => T): Generator<T> {
  yield f();
  const x = f();
  yield x;
}
function* ending<R>(f: () => R): Generator<i64, R> {
  yield 1;
  return f();
}
function* sent<N>(): Generator<i64, void, N> {
  const _x = yield 1;
  console.log("resumed");
}
function main(): void {
  let n: i64 = 0;
  for (const _x of twice<void>(() => console.log("ran"))) n += 1;
  console.log(n);
  let e = ending<void>(() => console.log("last"));
  e.next();
  console.log(e.next().done);
  for (const _x of sent<void>()) {}
}
// case: generator_sent_void_needs_undefined
// error: its 'next' takes 'string', not 'void'
function show(g: Generator<string, void, void>): void {
  for (const s of g) console.log(s);
}
function* asks(): Generator<string, void, string> {
  const x = yield "a";
  console.log(x);
}
function main(): void {
  show(asks());
}
// case: generator_shows_void
// error: parameter of type 'Generator<void>'
function each(g: Generator<void>): void {}
function* words(): Generator<string> {
  yield "a";
}
function main(): void {
  each(words());
}
// case: generator_delegate_sent
// What `next(x)` sends goes to the generator `yield*` runs, as in JavaScript.
// expect: name Ada
// expect: age 36
// expect: name skipped
// expect: end done
function* ask(q: string): Generator<string, void, string | undefined> {
  const a = yield q;
  console.log(q, a ?? "skipped");
}
function* form(): Generator<string, void, string> {
  yield* ask("name");
  yield* ask("age");
}
function* both(): Generator<string, void, string | undefined> {
  yield* ask("name");
  yield* ["end"];
  const x = yield "end";
  console.log("end", x ?? "skipped");
}
function main(): void {
  let f = form();
  f.next("");
  f.next("Ada".slice(0));
  f.next("36".slice(0));
  let b = both();
  b.next();
  b.next();
  b.next("lost".slice(0));
  b.next("done".slice(0));
}
// case: generator_delegate_throw
// `throw(e)` raises in the generator `yield*` runs, which may catch it and go on.
// expect: caught one
// expect: again
// expect: caught two
// expect: after
function* worker(): Generator<string> throws string {
  try {
    yield "working";
  } catch (e) {
    console.log("caught " + e);
    yield "again";
  }
}
function* outer(): Generator<string> throws string {
  try {
    yield* worker();
  } catch (e) {
    console.log("caught " + e);
  }
  yield "after";
}
function main(): void throws string {
  let g = outer();
  g.next();
  const a = g.throw("one");
  if (a.done === false) console.log(a.value);
  const b = g.throw("two");
  if (b.done === false) console.log(b.value);
}
// case: generator_delegate_return
// `return()` ends a generator `yield*` only borrows too.
// expect: closed
// expect: true
function* rows(): Generator<i64> {
  try {
    yield 1;
    yield 2;
  } finally {
    console.log("closed");
  }
}
function* through<G extends Generator<i64>>(g: Mut<G>): Generator<i64> {
  yield* g;
}
function main(): void {
  let r = rows();
  {
    let t = through(r);
    t.next();
    t.return();
  }
  console.log(r.next().done);
}
// case: generator_delegate_sent_mismatch
// error: 'yield*' passes on what 'next(x)' sends, a 'string', and this generator takes a 'i64'
function* inner(): Generator<string, void, i64> {
  const x = yield "a";
  console.log(x);
}
function* outer(): Generator<string, void, string> {
  yield* inner();
}
function main(): void {
  let g = outer();
  g.next("");
}
// case: generator_nested_void
// Generators of `void` yielded by another, and passed on by `yield*`.
// expect: i
// expect: i
// expect: 2
function* i(): Generator<void> {
  console.log("i");
  yield undefined;
}
function* g(): Generator<Generator<void>, void, void> {
  yield i();
}
function* h(): Generator<Generator<void>, void, void> {
  yield* g();
  yield* g();
}
function main(): void {
  let n: i64 = 0;
  for (const a of h()) for (const v of a) n += 1;
  console.log(n);
}
// case: generator_nested_returns_void
// expect: i end
// expect: 1
function* i(): Generator<void> {
  yield undefined;
  console.log("i end");
}
function* g(): Generator<i64, Generator<void>> {
  yield 1;
  return i();
}
function main(): void {
  let it = g();
  it.next();
  const r = it.next();
  if (r.done === true) {
    let v = r.value;
    let n: i64 = 0;
    for (const x of v) n += 1;
    console.log(n);
  }
}
// case: generator_nested_generic_void
// expect: x
// expect: y
// expect: false true
// expect: z
// expect: true
// expect: false true
function* i<T>(x: T, f: () => T): Generator<T, T, T> {
  yield x;
  return f();
}
function* g<T>(
  f: () => T,
  h: () => T,
  last: () => T,
): Generator<Generator<T, T, T>, T, T> {
  yield i(f(), h);
  return last();
}
function main(): void {
  let it = g(
    () => console.log("x"),
    () => console.log("y"),
    () => console.log("z"),
  );
  const a = it.next();
  if (a.done === false) {
    let b = a.value;
    console.log(b.next().done, b.next().done);
  }
  console.log(it.next().done);
  let n = g(
    () => 1,
    () => 2,
    () => 3,
  );
  const c = n.next();
  if (c.done === false) {
    let d = c.value;
    console.log(d.next().done, d.next(5).done);
  }
}
// case: generator_nested_delegate_sent
// `yield*` over a generator another yields passes on what each `next(x)` sends.
// expect: oneoneoneoneoneone
// expect: none
function* i(s: string): Generator<string, void, string | undefined> {
  const r = yield s;
  console.log(r ?? "none");
}
function* g(): Generator<Generator<string, void, string | undefined>> {
  yield i("a".repeat(20));
  yield i("b".repeat(20));
}
function* h(): Generator<string, void, string | undefined> {
  for (const x of g()) yield* x;
}
function main(): void {
  let it = h();
  it.next();
  it.next("one".repeat(6));
  it.next();
  it.next("end");
}
// case: generator_nested_delegate_sent_outer
// What is sent reaches the generator that yields generators, not the ones it yields.
// expect: innerinnerinnerinner
// expect: g outerouterouterouter
// expect: bbbbbbbbbbbbbbbbbbbb
// expect: h
// expect: true
function* i(s: string): Generator<string, void, string | undefined> {
  const r = yield s;
  console.log(r ?? "none");
}
function* g(): Generator<
  Generator<string, void, string | undefined>,
  void,
  string | undefined
> {
  const r = yield i("a".repeat(20));
  console.log("g " + (r ?? "none"));
  yield i("b".repeat(20));
}
function* h(): Generator<
  Generator<string, void, string | undefined>,
  void,
  string | undefined
> {
  yield* g();
  console.log("h");
}
function main(): void {
  let it = h();
  const a = it.next();
  if (a.done === false) {
    let k = a.value;
    k.next();
    k.next("inner".repeat(4));
  }
  const b = it.next("outer".repeat(4));
  if (b.done === false) {
    let k = b.value;
    const v = k.next();
    if (v.done === false) console.log(v.value);
  }
  console.log(it.next("x").done);
}
// case: generator_nested_returns_no_void
// errors: 2
// error: error[E0101]: type 'T' is not assignable to the 'Generator<T>' this generator returns: type 'T' has no members
// error: error[E0101]: type 'T' is not assignable to the 'Generator<void>' this generator returns: type 'T' has no members
function* g<T>(f: () => T): Generator<i64, Generator<T>> {
  yield 1;
  return f();
}
function main(): void {
  let it = g<void>(() => {});
  it.next();
  it.next();
}
// case: generator_nested_sent_mismatch
// error: error[E0101]: type 'Generator<string>' is not assignable to the 'Generator<string, void, void>' this generator yields: its 'next' takes 'string', not 'void'
function* i(): Generator<string, void, string> {
  const x = yield "a";
  console.log(x);
}
function* g(): Generator<Generator<string, void, void>> {
  yield i();
}
function main(): void {
  for (const x of g()) for (const y of x) console.log(y);
}

// case: generator_delegate_drop_keeps_borrowed
// Dropping a generator that runs a borrowed one leaves it to its owner; `return()` and leaving a loop end it.
// expect: logged
// expect: head
// expect: 3
// expect: logged
// expect: 0
// expect: logged
// expect: 0
// expect: logged
// expect: head
// expect: 0
// expect: logged
// expect: 0
function* lines(): Generator<string> {
  yield "head";
  yield "a";
  yield "b";
  yield "c";
}
function* logged<G extends Generator<string>>(g: Mut<G>): Generator<string> {
  try {
    yield* g;
  } finally {
    console.log("logged");
  }
}
function dropped<G extends Generator<string>>(g: Mut<G>): string {
  let a = logged(g);
  const r = a.next();
  return r.done === false ? r.value : "";
}
function returned<G extends Generator<string>>(g: Mut<G>): void {
  let a = logged(g);
  a.next();
  a.return();
}
function broken<G extends Generator<string>>(g: Mut<G>): void {
  for (const _x of logged(g)) break;
}
function first<G extends Generator<string>>(g: Mut<G>): string {
  for (const x of logged(g)) return x;
  return "";
}
function* twice<G extends Generator<string>>(g: Mut<G>): Generator<string> {
  yield* logged(g);
}
function nested<G extends Generator<string>>(g: Mut<G>): void {
  let a = twice(g);
  a.next();
  a.return();
}
function left<G extends Generator<string>>(g: Mut<G>): i64 {
  let n = 0;
  for (const _x of g) n++;
  return n;
}
function main(): void {
  let a = lines();
  console.log(dropped(a));
  console.log(left(a));
  let b = lines();
  returned(b);
  console.log(left(b));
  let c = lines();
  broken(c);
  console.log(left(c));
  let d = lines();
  console.log(first(d));
  console.log(left(d));
  let e = lines();
  nested(e);
  console.log(left(e));
}

// case: generator_yields_void_mismatch
// error: type '"a"' is not assignable to the generator's 'Generator<void>'
function* a(): Generator<void, void, void> {
  yield "a";
}
function main(): void {
  let g = a();
  g.next();
}
// case: generator_closures_inferred_literals
function* s() {
  yield () => "a";
  yield () => "b";
}
function main(): void {
  for (const f of s()) console.log(f());
}
// error: write its return type, like 'Generator<() => string>', to yield both
// case: generator_generic_class_held_in_another_class
class Held<G> {
  g: G;
  constructor(g: G) {
    this.g = g;
  }
}
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  *one(): Generator<T> {
    yield this.v.clone();
  }
  wrap() {
    return new Held(this.one());
  }
  get twice() {
    return new Held(new Held(this.one()));
  }
  *all() {
    yield this.wrap();
    yield this.wrap();
  }
  show(): void {
    const w = this.wrap();
    for (const x of w.g) console.log("show", x);
    const t = this.twice;
    for (const x of t.g.g) console.log("twice", x);
  }
}
class Sub<T> extends Box<T[]> {
  *subs() {
    yield this.wrap();
  }
}
function main(): void {
  const s = new Box("s" + 1);
  const n = new Box(2);
  for (const w of s.all()) for (const x of w.g) console.log(x);
  for (const w of n.all()) for (const x of w.g) console.log(x);
  n.show();
  s.show();
  const sub = new Sub([3, 4]);
  for (const w of sub.subs()) for (const x of w.g) console.log(x.length);
}
// expect: s1
// expect: s1
// expect: 2
// expect: 2
// expect: show 2
// expect: twice 2
// expect: show s1
// expect: twice s1
// expect: 2
// case: generator_generic_class_two_union_members
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  *one(): Generator<T> {
    yield this.v.clone();
  }
  *size(): Generator<i64> {
    yield 7;
  }
  tagged(k: boolean) {
    return k ? { t: "a" as const, g: this.one() } : { t: "b" as const, g: this.size() };
  }
  named(k: boolean) {
    return k ? { g: this.one() } : { h: this.one() };
  }
  *all() {
    yield this.tagged(true);
    yield this.tagged(false);
  }
  *others() {
    yield this.named(true);
    yield this.named(false);
  }
}
function show<T>(b: Ref<Box<T>>): void {
  for (const o of b.all()) {
    if (o.t === "a") for (const x of o.g) console.log("a", x);
    else for (const x of o.g) console.log("b", x + 1);
  }
  for (const o of b.others()) {
    if ("g" in o) for (const x of o.g) console.log("g", x);
    else for (const x of o.h) console.log("h", x);
  }
}
function main(): void {
  show(new Box("s" + 1));
  show(new Box(2));
}
// expect: a s1
// expect: b 8
// expect: g s1
// expect: h s1
// expect: a 2
// expect: b 8
// expect: g 2
// expect: h 2
// case: generator_generic_class_yields_its_closures
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  *makers() {
    const v = this.v.clone();
    yield move () => v.clone();
  }
  *fives() {
    yield () => 5;
  }
  *again() {
    for (const f of this.fives()) yield f;
  }
  show(): void {
    for (const f of this.makers()) console.log(f());
    for (const f of this.again()) console.log(f());
  }
}
function main(): void {
  new Box("s" + 1).show();
  new Box(2).show();
}
// expect: s1
// expect: 5
// expect: 2
// expect: 5
// case: generator_for_over_what_an_rc_holds
// expect: alpha!alpha!alpha!alpha!alpha!alpha!
// expect: beta!beta!beta!beta!beta!beta!beta!
// expect: gamma!gamma!gamma!gamma!gamma!gamma!
type Held = { xs: string[]; m: Map<string, i64> };

function* walk(r: Rc<Held>): Generator<string> {
  for (const x of r.xs) yield `${x}`;
  for (const [k] of r.m) yield `${k}`;
}

function main(): void {
  const r = new Rc<Held>({
    xs: ["alpha!".repeat(6), "beta!".repeat(7)],
    m: new Map([["gamma!".repeat(6), 1]]),
  });
  for (const s of walk(r.clone())) {
    const other = "other!".repeat(6);
    // What the loop has begun to go over stays as it was.
    if (s.startsWith("alpha")) r.update((h) => { h.xs = [other, other]; });
    console.log(s);
  }
  // A generator dropped part way drops what its loop goes over.
  let some = walk(r.clone());
  some.next();
}
// case: generator_changes_what_it_yielded
// error: error[E0203]: cannot change 'xs' once a 'yield' has given out a reference into 'xs[...]', which the caller may keep
// error: a reference into 'xs[...]' is given out here
function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  yield xs[0];
  xs.pop();
}

function main() {
  let xs = ["one", "two"];
  let kept: Ref<string>[] = [];
  for (const s of each(xs)) kept.push(s);
  console.log(kept[0]);
}

// case: generator_changes_what_it_yielded_on_an_earlier_pass
// error: error[E0203]: cannot change 'xs' once a 'yield' has given out a reference into 'xs[...]', which the caller may keep
function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  for (let i = 0; i < 2; i++) {
    xs.push("more");
    yield xs[0];
  }
}

function main() {
  let xs = ["one", "two"];
  let kept: Ref<string>[] = [];
  for (const s of each(xs)) kept.push(s);
  console.log(kept[0]);
}

// case: generator_changes_what_it_yielded_through_a_call
// error: once a 'yield' has given out a reference into 'xs'
function refill(xs: Mut<string[]>): Ref<string> {
  xs.pop();
  return xs[0];
}

function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  for (let i = 0; i < 2; i++) yield refill(xs);
}

function main() {
  let xs = ["one", "two"];
  let kept: Ref<string>[] = [];
  for (const s of each(xs)) kept.push(s);
  console.log(kept[0]);
}

// case: generator_changes_what_it_yielded_in_a_nested_function
// error: once a 'yield' has given out a reference into 'xs[...]'
function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  function clear(): void {
    xs.pop();
  }
  yield xs[0];
  clear();
}

function main() {
  let xs = ["one", "two"];
  let kept: Ref<string>[] = [];
  for (const s of each(xs)) kept.push(s);
  console.log(kept[0]);
}

// case: generator_changes_what_a_delegate_yielded
// error: once a 'yield' has given out a reference into 'xs
function* inner(xs: Ref<string[]>): Generator<Ref<string>> {
  yield xs[0];
}

function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  yield* inner(xs);
  xs.pop();
}

function main() {
  let xs = ["one", "two"];
  let kept: Ref<string>[] = [];
  for (const s of each(xs)) kept.push(s);
  console.log(kept[0]);
}

// case: generator_changes_what_it_yielded_in_a_catch
// error: error[E0203]: cannot change 'xs' once a 'yield' has given out a reference into 'xs[...]', which the caller may keep
function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  try {
    yield xs[0];
    if (xs.length > 0) throw new Error("no");
  } catch (_e) {
    xs.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let kept: Ref<string>[] = [];
  for (const s of each(xs)) kept.push(s);
  console.log(kept[0]);
}

// case: generator_changes_what_it_yielded_in_a_finally
// error: once a 'yield' has given out a reference into 'xs[...]'
function* each(xs: Mut<string[]>): Generator<Ref<string>> {
  try {
    yield xs[0];
  } finally {
    xs.pop();
  }
}

function main() {
  let xs = ["one", "two"];
  let kept: Ref<string>[] = [];
  for (const s of each(xs)) kept.push(s);
  console.log(kept[0]);
}

// case: generator_changes_what_a_yielded_object_holds
// error: error[E0203]: cannot change 'xs' once a 'yield' has given out a reference into 'xs[...]', which the caller may keep
function* each(xs: Mut<string[]>): Generator<{ s: Ref<string> }> {
  yield { s: xs[0] };
  xs.pop();
}

function main() {
  let xs = ["one"];
  let kept = [...each(xs)];
  console.log(kept[0].s);
}

// case: generator_method_changes_what_it_yielded
// error: once a 'yield' has given out a reference into 'this.rows[...]'
class Table {
  rows = ["one"];
  drop(this: Mut<this>): void {
    this.rows.pop();
  }
  *each(this: Mut<this>): Generator<Ref<string>> {
    yield this.rows[0];
    this.drop();
  }
}

function main() {
  let t = new Table();
  for (const s of t.each()) console.log(s);
}

// case: generator_of_any_type_changes_what_it_yielded
// error: error[E0203]: cannot change 'xs' once a 'yield' has given out a reference into 'xs[...]', which the caller may keep
function* each<T>(xs: Mut<T[]>): Generator<Ref<T>> {
  yield xs[0];
  xs.pop();
}

function main() {
  let xs = ["one"];
  for (const s of each(xs)) console.log(s);
}

// case: generator_replaces_the_member_it_yielded
// error: error[E0203]: cannot change 'u.v' once a 'yield' has given out a reference into 'u.v'
type U = { v: string | string[] };

function* each(u: Mut<U>): Generator<Ref<string>> {
  if (typeof u.v === "string") yield u.v;
  u.v = ["two"];
}

function main() {
  let u: U = { v: "one" };
  for (const s of each(u)) console.log(s);
}

// case: generator_yields_the_same_mutable_reference_twice
// expect: 0
function* each(xs: Mut<string[]>): Generator<Mut<string[]>> {
  yield xs;
  yield xs;
}

function main() {
  let xs = ["one"];
  for (const s of each(xs)) s.pop();
  console.log(xs.length);
}

// case: generator_changes_what_no_yielded_reference_needs
// expect: one two
// expect: 2 4
// expect: ann bo
// expect: 2 1
// expect: 3
// expect: end
// expect: 1
// expect: 2
class Row {
  tags: string[] = [];
  seen = 0;
  constructor(public name: string) {}
}

type State = { rows: Row[]; count: i64; log: string[] };

function* fresh(xs: Mut<string[]>): Generator<Ref<string>> {
  xs.push("two");
  for (let i: usize = 0; i < xs.length; i++) yield xs[i];
}

function* counted(c: Mut<{ n: i64 }>, xs: Ref<string[]>): Generator<Ref<string>> {
  for (let i: usize = 0; i < xs.length; i++) {
    c.n += 1;
    yield xs[i];
    c.n += 1;
  }
}

function* logged(s: Mut<State>): Generator<Ref<Row>> {
  for (const r of s.rows) {
    s.count += 1;
    s.log.push(r.name.clone());
    yield r;
  }
  s.log.pop();
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}

function* drain(xs: Mut<string[]>): Generator<string> {
  while (xs.length > 0) yield xs.pop()!;
}

type Count = { n: i64 };

function* counting(c: Mut<Count>): Generator<Ref<i64>> {
  for (let i = 0; i < 2; i++) {
    c.n += 1;
    yield c.n;
  }
}

function* early(xs: Mut<string[]>): Generator<Ref<string>> {
  if (xs.length > 0) {
    yield xs[0];
    return;
  }
  xs.push("end");
  yield xs[0];
}

function main() {
  let xs = ["one"];
  const all = [...fresh(xs)];
  console.log(all[0], all[1]);
  let c = { n: 0 };
  const some = Array.from(counted(c, xs));
  console.log(some.length, c.n);
  let s: State = { rows: [new Row("ann"), new Row("bo")], count: 0, log: [] };
  let names: Ref<string>[] = [];
  for (const r of logged(s)) names.push(r.name);
  console.log(names[0], names[1]);
  console.log(s.count, s.log.length);
  for (const r of each(s.rows)) r.tags.push("x");
  console.log([...drain(xs)].length + s.rows[1].tags.length as usize);
  for (const e of early(xs)) console.log(e);
  let count: Count = { n: 0 };
  for (const n of counting(count)) console.log(n);
}

// case: mutable_reference_used_after_the_next_one
// error: error[E0203]: cannot resume 'it' while 'a' is still used, because the generator may give out the same mutable reference again
// error: what 'it' gave out here may be a mutable reference
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let it = each(rows);
  let a = it.next();
  let b = it.next();
  if (a.done === false && b.done === false) {
    const tag: Ref<string> = a.value.tags[0];
    b.value.tags.pop();
    console.log(tag);
  }
}

// case: mutable_reference_in_an_object_used_after_the_next_one
// error: error[E0203]: cannot resume 'it' while 'a' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function* boxes(rows: Mut<Row[]>): Generator<{ row: Mut<Row> }> {
  while (rows.length > 0) yield { row: rows[0] };
}
function main() {
  let rows = [new Row("a")];
  let it = boxes(rows);
  let a = it.next();
  let b = it.next();
  if (a.done === false && b.done === false) {
    const tag: Ref<string> = a.value.row.tags[0];
    b.value.row.tags.pop();
    console.log(tag);
  }
}

// case: optional_mutable_reference_used_after_the_next_one
// error: error[E0203]: cannot resume 'it' while 'a' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function* maybe(rows: Mut<Row[]>): Generator<Mut<Row> | null> {
  while (rows.length > 0) yield rows[0];
}
function main() {
  let rows = [new Row("a")];
  let it = maybe(rows);
  let a = it.next();
  let b = it.next();
  if (a.done === false && b.done === false) {
    if (a.value !== null && b.value !== null) {
      const tag: Ref<string> = a.value.tags[0];
      b.value.tags.pop();
      console.log(tag);
    }
  }
}

// case: mutable_reference_used_after_a_loop_over_the_rest
// error: error[E0203]: cannot resume 'it' while 'tag' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let it = each(rows);
  let a = it.next();
  if (a.done === false) {
    const tag: Ref<string> = a.value.tags[0];
    for (const r of it) r.tags.pop();
    console.log(tag);
  }
}

// case: mutable_reference_used_after_passing_its_generator_on
// error: error[E0203]: cannot resume 'it' while 'a' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function step<G extends Generator<Mut<Row>>>(g: Mut<G>): void {
  const r = g.next();
  if (r.done === false) r.value.tags.pop();
}
function main() {
  let rows = [new Row("a")];
  let it = each(rows);
  let a = it.next();
  step(it);
  if (a.done === false) console.log(a.value.tags[0]);
}

// case: mutable_reference_used_after_the_next_one_of_a_field
// error: error[E0203]: cannot resume 'h.it' while 'a' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let h = { it: each(rows) };
  let a = h.it.next();
  let b = h.it.next();
  if (a.done === false && b.done === false) {
    const tag: Ref<string> = a.value.tags[0];
    b.value.tags.pop();
    console.log(tag);
  }
}

// case: mutable_reference_used_after_the_next_one_of_a_method
// error: error[E0203]: cannot resume 'it' while 'a' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
class Table {
  rows: Row[] = [new Row("a")];
  *all(this: Mut<this>): Generator<Mut<Row>> {
    while (this.rows.length > 0) yield this.rows[0];
  }
}
function main() {
  let rows = [new Row("a")];
  let table = new Table();
  let it = table.all();
  let a = it.next();
  let b = it.next();
  if (a.done === false && b.done === false) {
    const tag: Ref<string> = a.value.tags[0];
    b.value.tags.pop();
    console.log(tag);
  }
}

// case: mutable_reference_used_after_the_next_one_of_a_delegate
// error: error[E0203]: cannot resume 'it' while 'a' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function* all(rows: Mut<Row[]>): Generator<Mut<Row>> {
  yield* each(rows);
}
function main() {
  let rows = [new Row("a")];
  let it = all(rows);
  let a = it.next();
  let b = it.next();
  if (a.done === false && b.done === false) {
    const tag: Ref<string> = a.value.tags[0];
    b.value.tags.pop();
    console.log(tag);
  }
}

// case: generator_yields_two_of_the_mutable_references_it_is_given
// error: error[E0203]: cannot resume 'g' while 'a' is still used, because the generator may give out the same mutable reference again
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function* pairs(it: Generator<Mut<Row>>): Generator<[Mut<Row>, Mut<Row>]> {
  let g = it;
  while (true) {
    let a = g.next();
    let b = g.next();
    if (a.done === true || b.done === true) return;
    yield [a.value, b.value];
  }
}
function main() {
  let rows = [new Row("a")];
  for (const [a, b] of pairs(each(rows))) {
    const tag: Ref<string> = a.tags[0];
    b.tags.pop();
    console.log(tag);
  }
}

// case: loop_keeps_a_mutable_reference_past_its_pass
// error: error[E0203]: cannot keep a mutable reference this 'for...of' loop is given in 'kept' past its pass
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let kept: Mut<Row>[] = [];
  for (const r of each(rows)) kept.push(r);
  console.log(kept.length);
}

// case: loop_keeps_a_part_of_a_mutable_reference_past_its_pass
// error: error[E0203]: cannot keep a mutable reference this 'for...of' loop is given in 'kept' past its pass
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let kept: Ref<string> | null = null;
  for (const r of each(rows)) {
    if (kept !== null) console.log(kept);
    kept = r.tags[0];
  }
}

// case: loop_over_a_class_keeps_a_mutable_reference_past_its_pass
// error: error[E0203]: cannot keep a mutable reference this 'for...of' loop is given in 'kept' past its pass
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
class View {
  constructor(private rows: Mut<Row[]>) {}
  *[Symbol.iterator](this: Mut<this>): Generator<Mut<Row>> {
    while (this.rows.length > 0) yield this.rows[0];
  }
}
function main() {
  let rows = [new Row("a")];
  let kept: Ref<string>[] = [];
  let view = new View(rows);
  for (const r of view) {
    r.tags.pop();
    if (kept.length > 0) console.log(kept[0]);
    else kept.push(r.name);
  }
}

// case: generic_function_collects_mutable_references
// error: error[E0203]: cannot keep a mutable reference this 'for...of' loop is given in 'out' past its pass
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function collect<T>(items: Iterable<T>): usize {
  let out: T[] = [];
  for (const x of items) out.push(x);
  return out.length;
}
function main() {
  let rows = [new Row("a")];
  console.log(collect(each(rows)));
}

// case: array_from_of_mutable_references
// error: error[E0203]: cannot collect the mutable references a generator gives
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let kept = Array.from(each(rows));
  console.log(kept.length);
}

// case: spread_of_mutable_references
// error: error[E0203]: cannot collect the mutable references a generator gives
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let kept = [...each(rows)];
  console.log(kept.length);
}

// case: to_array_of_mutable_references
// error: error[E0203]: cannot collect the mutable references a generator gives
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let kept = each(rows).toArray();
  console.log(kept.length);
}

// case: push_spread_of_mutable_references
// error: error[E0203]: cannot collect the mutable references a generator gives
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  let kept: Mut<Row>[] = [];
  kept.push(...each(rows));
  console.log(kept.length);
}

// case: chunk_of_mutable_references
// error: error[E0203]: cannot collect the mutable references a generator gives
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a")];
  for (const two of each(rows).chunk(2)) console.log(two.length);
}

// case: generator_yields_a_part_of_a_mutable_reference_it_is_given
// error: error[E0203]: cannot yield a reference into what another generator gave as a mutable reference
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function* tags(it: Generator<Mut<Row>>): Generator<Ref<string>> {
  for (const r of it) yield r.tags[0];
}
function main() {
  let rows = [new Row("a")];
  let kept: Ref<string>[] = [];
  for (const tag of tags(each(rows))) kept.push(tag);
  console.log(kept[0]);
}

// case: generator_passes_mutable_references_on
// expect: 15 15
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function* twice(rows: Mut<Row[]>): Generator<Mut<Row>> {
  yield* each(rows);
  yield* each(rows);
}
function* named(it: Generator<Mut<Row>>): Generator<Mut<Row>> {
  for (const r of it) if (r.name !== "") yield r;
}
function* stepped(rows: Mut<Row[]>): Generator<Mut<Row>> {
  let it = each(rows);
  while (true) {
    let r = it.next();
    if (r.done === true) return;
    yield r.value;
  }
}
function* same<T>(items: Iterable<T>): Generator<T> {
  for (const x of items) yield x;
}
function* odd(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let i: usize = 0; i < rows.length; i++) {
    if (i % 2 === 0) yield rows[i];
    else if (rows[i].n > 0) yield rows[i];
  }
}
function main() {
  let rows = [new Row("a"), new Row("b")];
  for (const r of twice(rows)) r.n += 1;
  for (const r of named(each(rows))) r.n += 1;
  for (const r of stepped(rows)) r.n += 1;
  for (const r of same(each(rows))) r.n += 1;
  for (const r of odd(rows)) r.n += 1;
  for (const r of Iterator.from(each(rows))) r.n += 1;
  let it = each(rows);
  while (true) {
    let r = it.next();
    if (r.done === true) break;
    r.value.n += 1;
  }
  console.log(rows[0].n, rows[1].n);
}

// case: helpers_over_mutable_references
// expect: 3 4
// expect: [ 3, 4, 3, 4 ]
// expect: 14
// expect: a
// expect: 6 6
// expect: 8 0
class Row {
  tags: string[] = ["first"];
  n = 0;
  constructor(public name: string) {}
}
function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (let k = 0; k < 2; k++)
    for (let i: usize = 0; i < rows.length; i++) yield rows[i];
}
function main() {
  let rows = [new Row("a"), new Row("b")];
  for (const r of each(rows).take(3)) r.n += 1;
  for (const r of each(rows).drop(2)) r.n += 1;
  for (const [i, r] of each(rows).withIndex()) if (i > 2) r.n += 2;
  console.log(rows[0].n, rows[1].n);
  console.log(
    each(rows)
      .map((r) => r.n)
      .toArray(),
  );
  console.log(each(rows).reduce((sum, r) => sum + r.n, 0));
  for (const name of each(rows)
    .take(1)
    .flatMap((r) => [r.name.clone()]))
    console.log(name);
  each(rows).forEach((r) => {
    r.n = 6;
  });
  console.log(rows[0].n, rows[1].n);
  let others = [new Row("c")];
  for (const [a, b] of each(rows).zip(each(others))) {
    a.n += 1;
    b.n = 0;
  }
  console.log(rows[0].n + 1, others[0].n);
}

// case: generator_holds_a_part_of_what_it_yields
// error: error[E0203]: cannot mutably lend 'rows[0]' while 't' borrows 'rows[...].tags[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  const t: Ref<string> = rows[0].tags[0];
  yield rows[0];
  console.log(t);
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.tags = ["new"];
}

// case: generator_holds_an_element_of_the_array_it_yields
// error: error[E0203]: cannot mutably lend 'rows' while 'x' borrows 'rows[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row[]>> {
  const [x] = rows;
  yield rows;
  console.log(x.name);
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.length = 0;
}

// case: generator_holds_a_part_of_what_it_yields_in_an_object
// error: error[E0203]: cannot mutably lend 'rows' while 't' borrows 'rows[...].name' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<{ all: Mut<Row[]> }> {
  const t: Ref<string> = rows[0].name;
  yield { all: rows };
  console.log(t);
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.all.length = 0;
}

// case: generator_holds_a_part_of_what_it_yields_in_a_closure
// error: error[E0203]: cannot mutably lend 'rows[0]' while 'f' borrows 'rows' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  const f = () => rows[0].tags[0].length;
  yield rows[0];
  console.log(f());
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.tags = ["new"];
}

// case: generator_holds_a_part_of_what_a_call_gives_it_to_yield
// error: error[E0203]: cannot mutably lend 'rows' while 't' borrows 'rows[...].tags[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function first(rows: Mut<Row[]>): Mut<Row> {
  return rows[0];
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  const t: Ref<string> = rows[0].tags[0];
  yield first(rows);
  console.log(t);
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.tags = ["new"];
}

// case: generator_holds_a_part_of_what_it_yields_for_its_next_pass
// error: error[E0203]: cannot mutably lend 'rows[0]' while 't' borrows 'rows[...].tags[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  const t: Ref<string> = rows[0].tags[0];
  for (let i = 0; i < 2; i++) {
    console.log(t);
    yield rows[0];
  }
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.tags = ["new"];
}

// case: generator_holds_a_part_of_what_a_yield_in_an_expression_gives
// error: error[E0203]: cannot mutably lend 'rows[0]' while 't' borrows 'rows[...].tags[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>, void, i64> {
  const t: Ref<string> = rows[0].tags[0];
  const n = 1 + (yield rows[0]);
  console.log(n, t);
}

function main() {
  let rows = [new Row("one")];
  let it = each(rows);
  it.next(0);
  it.next(1);
}

// case: generator_holds_a_part_of_its_receiver_it_yields
// error: error[E0203]: cannot mutably lend 'this.rows[0]' while 't' borrows 'this.rows[...].tags[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

class Table {
  rows = [new Row("one")];
  *each(this: Mut<this>): Generator<Mut<Row>> {
    const t: Ref<string> = this.rows[0].tags[0];
    yield this.rows[0];
    console.log(t);
  }
}

function main() {
  let table = new Table();
  for (const r of table.each()) r.tags = [];
}

// case: generator_yields_what_a_disposer_reads_later
// error: error[E0203]: cannot mutably lend 'rows' while 'd' borrows 'rows[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

class Named<A extends Lifetime> {
  constructor(public row: Ref<Row, A>) {}
  [Symbol.dispose](): void {
    console.log(this.row.name);
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row[]>> {
  using d = new Named(rows[0]);
  yield rows;
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.length = 0;
}

// case: generator_yields_what_it_loops_over
// error: error[E0203]: cannot mutably lend 'n' while a 'for...of' loop is reading 'n.kids'
class Item {
  kids: Item[] = [];
  constructor(public name: string) {}
}

function* each(n: Mut<Item>): Generator<Mut<Item>> {
  for (const k of n.kids) {
    yield n;
    console.log(k.name);
  }
}

function main() {
  let n = new Item("top");
  n.kids.push(new Item("one"));
  for (const x of each(n)) x.kids = [];
}

// case: generator_yields_what_an_iterator_it_holds_reads
// error: error[E0203]: cannot mutably lend 'n' while a 'for...of' loop borrows 'n.kids' and is used later
class Item {
  kids: Item[] = [];
  constructor(public name: string) {}
}

function* each(n: Mut<Item>): Generator<Mut<Item>> {
  for (const [i, k] of n.kids.entries()) {
    yield n;
    console.log(i, k.name);
  }
}

function main() {
  let n = new Item("top");
  n.kids.push(new Item("one"));
  for (const x of each(n)) x.kids = [];
}

// case: generator_changes_what_its_loop_yielded_a_part_of
// error: error[E0203]: cannot mutably lend 'r' while 't' borrows 'r.tags[...]' and is used later
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (const r of mut rows) {
    const t: Ref<string> = r.tags[0];
    yield r;
    console.log(t);
  }
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) r.tags = ["new"];
}

// case: generator_yields_apart_from_what_it_holds
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

class Item {
  kids: Item[] = [];
  constructor(public name: string) {}
}

// Another array, another field, and a part read again after the 'yield'.
function* pair(a: Mut<Row[]>, b: Mut<Row[]>): Generator<Mut<Row>> {
  const t: Ref<string> = b[0].tags[0];
  for (const r of b) {
    yield a[0];
    console.log(r.name);
  }
  console.log(t);
}

function* field(r: Mut<Row>): Generator<Mut<string[]>> {
  const name: Ref<string> = r.name;
  yield r.tags;
  console.log(name, r.tags.length);
}

function* again(r: Mut<Row>): Generator<Mut<Row>> {
  {
    const t: Ref<string> = r.tags[0];
    console.log(t);
  }
  yield r;
  const t: Ref<string> = r.tags[0];
  console.log(t);
}

function* walk(n: Mut<Item>): Generator<Mut<Item>> {
  yield n;
  for (let i = 0; i < n.kids.length; i++) yield n.kids[i];
}

function main() {
  let a = [new Row("one")];
  let b = [new Row("two"), new Row("three")];
  for (const r of pair(a, b)) r.tags = [];
  for (const tags of field(b[0])) tags.push("more");
  for (const r of again(b[1])) r.tags = ["new"];
  let n = new Item("top");
  for (const x of walk(n)) {
    if (x.name === "top") x.kids.push(new Item("low"));
    x.name += "!";
  }
  console.log(n.name, n.kids[0].name);
}
// expect: two
// expect: three
// expect: two tag
// expect: two 2
// expect: three tag
// expect: new
// expect: top! low!

// case: generator_yields_each_element_of_its_loop
class Row {
  tags: string[];
  n = 0;
  constructor(public name: string) {
    this.tags = [name + " tag"];
  }
}

function* each(rows: Mut<Row[]>): Generator<Mut<Row>> {
  for (const r of mut rows) {
    yield r;
    r.n += 1;
  }
}

function* lists(all: Mut<string[][]>): Generator<Mut<string[]>> {
  for (const list of mut all) yield list;
}

function main() {
  let rows = [new Row("one"), new Row("two")];
  for (const r of each(rows)) {
    r.tags = [];
    r.name += "!";
  }
  for (const r of rows) console.log(r.name, r.n, r.tags.length);
  let all = [["a"], ["b"]];
  for (const list of lists(all)) for (let i = 0; i < 50; i++) list.push("more");
  console.log(all[0].length, all[1].length);
}
// expect: one! 1 0
// expect: two! 1 0
// expect: 51 51

// case: narrowed_reference_lent_on
// What `as` reads through a reference is returned and yielded where that points.
// mode: release
// expect: 2.5 3.5
// expect: 2.5
// expect: 3.5
// expect: 4.5
// expect: 4.5
function noise(n: i64): i64 {
  return n === 0 ? 0 : noise(n - 1) + 1;
}
function number(x: Ref<f64 | string>): Ref<f64> {
  if (typeof x === "number") return x as f64;
  return number(x);
}
function* numbers(x: Ref<f64 | string>): Generator<Ref<f64>> {
  if (typeof x === "number") yield x as f64;
}
function* twice(n: Ref<f64>): Generator<f64> {
  yield n + 1;
  noise(60);
  yield n + 1;
}
function* on(x: Ref<f64 | string>): Generator<f64> {
  if (typeof x === "number") yield* twice(x as f64);
}
function main(): void {
  const a: f64 | string = 2.5;
  const b: f64 | string = 3.5;
  const p = number(a);
  const q = number(b);
  noise(60);
  console.log(p, q);
  for (const n of numbers(a)) {
    noise(60);
    console.log(n);
  }
  for (const n of numbers(b)) {
    noise(60);
    console.log(n);
  }
  for (const n of on(b)) {
    noise(60);
    console.log(n);
  }
}

// case: returned_reference_converted_yielded_on
// mode: release
// expect: 2
// expect: 2
function noise(n: i64): i64 {
  return n === 0 ? 0 : noise(n - 1) + 1;
}
function give<T>(n: Ref<T>): Ref<T> {
  return n;
}
function* twice(n: Ref<i64 | string>): Generator<string> {
  yield typeof n === "string" ? n : String(n);
  noise(60);
  yield typeof n === "string" ? n : String(n);
}
function* on(x: Ref<i64>): Generator<string> {
  yield* twice(give(x));
}
function main(): void {
  const a: i64 = 2;
  for (const s of on(a)) {
    noise(60);
    console.log(s);
  }
}

// case: returned_reference_converted_yielded
// error: can't yield a reference to a temporary or a copy, which is gone once the generator moves on
function give<T>(n: Ref<T>): Ref<T> {
  return n;
}
function* on(x: Ref<i64>): Generator<Ref<i64 | string>> {
  yield give(x);
}
function main(): void {
  const a: i64 = 2;
  for (const s of on(a)) console.log(s);
}

// case: returned_reference_converted_returned
// error: can't return a reference to a temporary or a copy, which is gone once the function returns
function give<T>(n: Ref<T>): Ref<T> {
  return n;
}
function on(x: Ref<i64>): Ref<i64 | string> {
  return give(x);
}
function main(): void {
  const a: i64 = 2;
  console.log(on(a));
}

// case: unwrapped_reference_converted_returned
// error: 6:10: error[E0204]: can't return a reference to a temporary or a copy
function find(xs: Ref<string[]>): Ref<string> | null {
  return xs.length > 0 ? xs[0] : null;
}
function get(xs: Ref<string[]>): Ref<string | null> {
  return find(xs)!;
}
function main(): void {
  const xs = ["b"];
  console.log(get(xs) ?? "nil");
}

// case: unsafe_reference_converted_returned
// error: 6:10: error[E0204]: can't return a reference to a temporary or a copy
function first<A extends Lifetime>(xs: Ref<string[], A>): Ref<string, A> {
  return xs[0];
}
function get(xs: Ref<string[]>): Ref<string | null> {
  return unsafe { first(xs) };
}
function main(): void {
  const xs = ["b"];
  console.log(get(xs) ?? "nil");
}

// case: optional_reference_lent_whole_returned
// error: 12:10: error[E0204]: can't return a reference to a temporary or a copy
class Row {
  s: string = "b";
  get maybe(): Ref<string> | null {
    return this.s.length > 0 ? this.s : null;
  }
}
function same<T>(n: Ref<T>): Ref<T> {
  return n;
}
function get(r: Ref<Row>): Ref<string> {
  return same(r.maybe) as Ref<string>;
}
function main(): void {
  const r = new Row();
  console.log(get(r));
}
// case: generator_finally_throws_as_its_loop_is_left
function* thrower(): Generator<i64> throws Error { try { yield 1; yield 2; } finally { console.log("fin"); throw new Error("from finally"); } }
function* passing(): Generator<i64> throws Error { yield* thrower(); }
function* giving(): Generator<i64, string> throws Error { try { yield 1; } finally { console.log("fin"); throw new Error("from finally"); } }
function leaves(): i64 throws Error { for (const x of thrower()) return x; return 0; }
function leavesPassing(): i64 throws Error { try { for (const x of passing()) return x; } finally { console.log("around"); } return 0; }
function breaksOut(): i64 throws Error { outer: for (let i = 0; i < 2; i++) { for (const _x of thrower()) { break outer; } } return 3; }
function goesOn(): i64 throws Error { outer: for (let i = 0; i < 2; i++) { for (const _x of thrower()) { continue outer; } } return 4; }
function breaksGiving(): i64 throws Error { for (const _x of giving()) { break; } return 5; }
function throws(): i64 throws Error { for (const _x of thrower()) { throw new Error("body"); } return 6; }
function main(): void {
  try { for (const _x of thrower()) { break; } console.log("after"); } catch (e) { console.log("caught", e.message); }
  try { console.log("return", leaves()); } catch (e) { console.log("caught", e.message); }
  try { console.log("passing", leavesPassing()); } catch (e) { console.log("caught", e.message); }
  try { console.log("break outer", breaksOut()); } catch (e) { console.log("caught", e.message); }
  try { console.log("continue outer", goesOn()); } catch (e) { console.log("caught", e.message); }
  try { console.log("giving", breaksGiving()); } catch (e) { console.log("caught", e.message); }
  try { console.log("throw", throws()); } catch (e) { console.log("caught", e.message); }
}
// expect: fin
// expect: caught from finally
// expect: fin
// expect: caught from finally
// expect: fin
// expect: around
// expect: caught from finally
// expect: fin
// expect: caught from finally
// expect: fin
// expect: caught from finally
// expect: fin
// expect: caught from finally
// expect: fin
// expect: caught body
// case: generator_asked_to_end_runs_no_later_finally
function* again(): Generator<i64> { let i: i64 = 0; while (i < 3) { i += 1; try { yield i; } finally { console.log("fin", i); if (i < 3) continue; } } }
function* passing(): Generator<i64> { yield* again(); }
function main(): void {
  for (const x of again()) { console.log("body", x); break; }
  for (const x of passing()) { console.log("passing", x); break; }
  { let it = again(); it.next(); it.return(); }
  let on = again(); on.next(); on.return(); const next = on.next(); console.log(next.done);
  console.log("end");
}
// expect: body 1
// expect: fin 1
// expect: passing 1
// expect: fin 1
// expect: fin 1
// expect: fin 1
// expect: fin 2
// expect: false
// expect: end
// expect: fin 3
// case: generator_finally_throws_after_its_loop_moved_a_value
class Held { constructor(public name: string) {} [Symbol.dispose](): void { console.log("drop", this.name); } }
function* thrower(): Generator<i64> throws Error { try { yield 1; } finally { throw new Error("from finally"); } }
function main(): void {
  const held = new Held("a");
  try { for (const _x of thrower()) { const taken = held; console.log(taken.name); break; } } catch (e) { console.log(held.name); }
}
// error: 'held.name' can't be used here: 'held' was moved, and the generator's 'finally' can throw as the loop is left
// case: generator_finally_that_throws_sometimes_after_its_loop_moved_a_value
function check(n: i64): void throws Error { if (n > 7) throw new Error("late"); }
function* lines(n: i64): Generator<string> throws Error {
  try { yield "a"; } finally { try { check(n); } catch (e) { console.log(e.message); } check(n); }
}
function main(): void {
  const held = ["h", "i"];
  try { for (const l of lines(1)) { const taken = held; console.log(l, taken.length); break; } } catch (e) { console.log(held.length); }
}
// error: 'held.length' can't be used here: 'held' was moved, and the generator's 'finally' can throw as the loop is left
// case: generator_finally_that_jumps_out_to_a_throw_after_its_loop_moved_a_value
function* lines(n: i64): Generator<string> throws Error {
  for (const i of [1, 2]) { try { yield "a"; } finally { if (i === 1) continue; } }
  throw new Error("after");
}
function main(): void {
  const held = ["h", "i"];
  try { for (const l of lines(1)) { const taken = held; console.log(l, taken.length); break; } } catch (e) { console.log(held.length); }
}
// error: 'held.length' can't be used here: 'held' was moved, and the generator's 'finally' can throw as the loop is left
// case: generator_finally_throws_after_its_loop_moved_a_value_any_way_out_reads
function* lines(): Generator<string> throws Error { try { yield "a"; } finally { throw new Error("late"); } }
function run(): void throws Error {
  const held = ["h", "i"];
  try { for (const l of lines()) { const taken = held; console.log(l, taken.length); break; } } finally { console.log(held.length); }
}
function main(): void { try { run(); } catch (e) { console.log(e.message); } }
// error: 'held.length' can't be used here because 'held' was moved
// case: generator_finally_that_nothing_leaves_after_its_loop_moved_a_value
function close(): void throws Error { throw new Error("closed"); }
function* loops(n: i64): Generator<string> throws Error {
  let left = ["x", "y"];
  try { yield "loops"; if (n > 5) throw new Error("many"); } finally {
    for (const h of [1, 2]) { if (h === 1) break; }
    for (const h of [1, 2]) { if (h === 1) continue; console.log("second", h); }
    while (true) { const b = left.pop(); if (b === undefined) break; console.log("free", b); }
    out: for (const i of [1, 2]) for (const j of [1, 2]) { if (j === 2) continue out; if (i === 2) break out; }
    switch (n) { case 1: console.log("one"); break; default: console.log("other"); }
  }
}
function* caught(n: i64): Generator<string> throws Error {
  try { yield "caught"; if (n > 5) throw new Error("many"); } finally {
    const closing = () => { close(); };
    try { closing(); } catch (e) { console.log("first", e.message); }
    try { try { console.log("inner"); } finally { close(); } } catch (e) { console.log("second", e.message); }
  }
}
function* apart(n: i64): Generator<string> throws Error {
  yield "apart";
  try { console.log("after"); } finally { if (n > 5) close(); }
}
function main(): void {
  const a = ["a"]; const b = ["b", "b"]; const c = ["c", "c", "c"];
  try { for (const l of loops(1)) { const taken = a; console.log(l, taken.length); break; } } catch (e) { console.log(a.length); }
  try { for (const l of caught(1)) { const taken = b; console.log(l, taken.length); break; } } catch (e) { console.log(b.length); }
  try { for (const l of apart(1)) { const taken = c; console.log(l, taken.length); break; } } catch (e) { console.log(c.length); }
  console.log("end");
}
// expect: loops 1
// expect: second 2
// expect: free y
// expect: free x
// expect: one
// expect: caught 2
// expect: first closed
// expect: inner
// expect: second closed
// expect: apart 3
// expect: end
// case: generator_finally_that_nothing_leaves_after_its_loop_returned_a_value
function* once(n: i64): Generator<i64> throws Error {
  try { yield 1; if (n > 5) throw new Error("many"); } finally { for (const h of [1, 2]) { if (h === 1) break; } }
}
function first(held: Ref<string[]>): string[] {
  const mine = held.clone();
  try { for (const _x of once(1)) return mine; } catch (e) { console.log(mine.length); }
  return [];
}
function main(): void { console.log(first(["a", "b"]).length); }
// expect: 2
// case: generator_catches_its_inner_loop_ending
function* thrower(): Generator<i64> throws Error { try { yield 1; yield 2; } finally { throw new Error("from finally"); } }
function* catching(): Generator<i64> { try { for (const x of thrower()) yield x; } catch (e) { console.log("inner", e.message); } }
function fails(x: i64): void throws Error { throw new Error(`body ${x}`); }
function main(): void {
  for (const x of catching()) { console.log(x); break; }
  try { for (const x of catching()) fails(x); } catch (e) { console.log(e.message); }
}
// expect: 1
// expect: inner from finally
// expect: inner from finally
// expect: body 1
// case: iterator_finally_throws_as_its_loop_is_left
class Source { *[Symbol.iterator](): Generator<i64> throws Error { try { yield 1; yield 2; } finally { throw new Error("from finally"); } } }
function leaves(): i64 throws Error { const s = new Source(); for (const x of s) return x; return 0; }
function main(): void { try { console.log(leaves()); } catch (e) { console.log("caught", e.message); } }
// expect: caught from finally
