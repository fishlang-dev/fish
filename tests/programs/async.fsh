// case: async_arrow_cell
// error: it holds a 'Cell<i64>', which changes without a lock, so only one thread may use it
async function main() {
  const c = new Cell(1);
  const h = spawn(async () => c.get());
  const n = await h;
}
// case: async_arrow_changes
// error: this async arrow changes 'n', which it captured
async function main() {
  let arr = [1, 2, 3];
  const f = () => {
    arr.push(4);
    return arr.length;
  };
  const a = f();
  const b = f();
  console.log(a, b);
  let n = 0;
  const g = async () => {
    n += 1;
    return n;
  };
  const c = await g();
  const d = await g();
  console.log(c, d, n);
}
// case: async_arrow_moves
// error: can't be used here because 'items' was moved
async function main() {
  const items = [1, 2, 3];
  const h = spawn(async () => {
    await yieldNow();
    return items.length;
  });
  console.log(items.length);
  const n = await h;
}
// case: async_arrow_ref_after_await
// expect: abc!
async function main() {
  const s = "abc" + "";
  const r: Ref<string> = s;
  const f = async () => {
    await yieldNow();
    return r + "!";
  };
  const v = await f();
  console.log(v);
}
// case: async_arrow_ref_capture
// error: cannot move 's' while 'p' borrows 's'
export function consume(xs: string[]): i64 { return xs.length as i64; }
async function main() {
  const s = ["abc" + "", "def" + ""];
  const r: Ref<string[]> = s;
  const f = async () => {
    return r[0] + r[1];
  };
  const p = f();
  const n = consume(s);
  const v = await p;
  console.log(v, n);
}
// case: async_arrow_return_type
// expect: 42
// expect: done 3
async function main() {
  const f = async (n: i64): Promise<i64> => n + 1;
  const a = await f(41);
  console.log(a);
  const g = async (label: string): Promise<string> => {
    await yieldNow();
    return label + " 3";
  };
  const b = await g("done");
  console.log(b);
}
// case: async_arrow_spawn_drops
// expect: 1
async function main() {
  const s2 = "s" + "";
  const f = async () => s2.length as i64;
  const t = spawn(f());
  const got = await t;
  console.log(got);
}
// case: async_arrow_wrong_return_type
// error: an async function's return type is 'Promise<T>', the type of what it gives once awaited
async function main() {
  const f = async (n: i64): i64 => n + 1;
  const a = await f(41);
  console.log(a);
}
// case: async_arrows
// expect: 7 hello world
// expect: 128 64
async function main() {
  const base = 5;
  const greet = "hello" + "";
  const add = async (n: i64) => {
    await yieldNow();
    return n + base;
  };
  const say = async (who: string) => {
    await sleep(1);
    return greet + " " + who;
  };
  const a = await add(2);
  const b = await say("world" + "");
  console.log(a, b);
  let tasks: JoinHandle<i64>[] = [];
  for (let k = 0; k < 64; k++) {
    const twice = k * 0 + 2;
    tasks.push(spawn(async () => {
      await yieldNow();
      return twice;
    }));
  }
  let sum = 0;
  let count = 0;
  for (let k = 0; k < 64; k++) {
    const t = tasks.pop()!;
    const got = await t;
    sum += got;
    count++;
  }
  console.log(sum, count);
}
// case: async_await_compound
async function two(): Promise<i64> { await yieldNow(); return 2; }
async function main() {
  let x = 1;
  x += await two();
  console.log(x);
}
// expect: 3
// case: async_await_in_arm
async function one(): Promise<i64> {
  return 1;
}

async function main() {
  const n = 1;
  match (n) {
    case 1 => {
      await one();
      console.log("awaited");
    },
    case _ => {},
  }
}
// expect: awaited
// case: async_await_in_arms
type Job = { kind: "add"; by: i64; label: string } | { kind: "wait"; label: string } | { kind: "skip" };

async function bump(n: i64): Promise<i64> {
  await yieldNow();
  return n + 1;
}

function job(i: i64): Job {
  if (i === 0) return { kind: "add", by: 2, label: "add" + i };
  if (i === 1) return { kind: "wait", label: "wait" + i };
  return { kind: "skip" };
}

async function run(j: Job): Promise<string> {
  return match (j) {
    case { kind: "add", by, label } => {
      const n = await bump(by);
      return `${label} ${n}`;
    },
    case { kind: "wait", label } => {
      await yieldNow();
      return label;
    },
    case { kind: "skip" } => "skipped",
  };
}

async function main() {
  for (let i = 0; i < 3; i++) {
    const done = await run(job(i));
    console.log(done);
  }
  for (let i = 0; i < 2; i++) {
    const shown = match (job(i)) {
      case { kind: "add", label } | { kind: "wait", label } => {
        await yieldNow();
        return label;
      },
      case _ => "-",
    };
    console.log(shown);
  }
  const n: i64 | null = 4;
  const v = match (n) {
    case null => 0,
    case m => await bump(m!),
  };
  console.log(v);
}
// expect: add0 3
// expect: wait1
// expect: skipped
// expect: add0
// expect: wait1
// expect: 5
// case: async_await_in_arm_of_expression
async function one(): Promise<i64> {
  return 1;
}

async function main() {
  const n = 1;
  console.log(match (n) {
    case 1 => {
      const x = await one();
      return x;
    },
    case _ => 0,
  });
}
// error: 'await' in a match arm needs the match to be a statement of its own
// case: async_await_in_expression
async function one(): Promise<i64> {
  return 1;
}

async function main() {
  console.log(1 + (await one()));
}
// expect: 2
// case: async_await_as_argument
async function word(w: string): Promise<string> {
  return w + "!";
}
async function main() {
  console.log(await word("hi"));
  console.log(`${await word("a")} ${await word("b")}`);
}
// expect: hi!
// expect: a! b!
// case: async_await_operands_in_order
async function noted(n: i64): Promise<i64> {
  console.log("ran", n);
  await yieldNow();
  return n;
}
async function main() {
  const sum = (await noted(1)) + (await noted(2)) * 10;
  console.log(sum);
  if ((await noted(3)) > 2) console.log("big");
  for (const x of [await noted(4), 5]) console.log(x);
  const xs = [await noted(6), await noted(7)];
  console.log(xs.length);
  return;
}
// expect: ran 1
// expect: ran 2
// expect: 21
// expect: ran 3
// expect: big
// expect: ran 4
// expect: 4
// expect: 5
// expect: ran 6
// expect: ran 7
// expect: 2
// case: async_await_nested
async function twice(n: i64): Promise<i64> {
  return n * 2;
}
class Box {
  n: i64 = 0;
}
async function main() {
  console.log(await twice(await twice(1)));
  let b = new Box();
  b.n += await twice(5);
  console.log(b.n);
  const owned = [String(await twice(3))];
  console.log(owned[0]);
}
// expect: 4
// expect: 10
// expect: 6
// case: async_await_after_call
async function one(): Promise<i64> {
  return 1;
}
function two(): i64 {
  return 2;
}
async function main() {
  console.log(two() + (await one()));
}
// error: 'await' isn't supported here yet
// case: async_await_short_circuit
async function yes(): Promise<boolean> {
  return true;
}
async function main() {
  const x = false;
  if (x && (await yes())) console.log("no");
}
// error: 'await' isn't supported here yet
// case: async_await_in_try_finally
async function one(): Promise<i64> {
  return 1;
}

async function main() {
  try {
    await one();
  } finally {
    console.log("done");
  }
}
// expect: done
// case: async_await_indexed_field
type P = { s: string, inner: { t: string } };
async function two(): Promise<string> { await yieldNow(); return "two" + 2; }
async function main() {
  let ps: P[] = [{ s: "a" + 1, inner: { t: "b" + 1 } }];
  let i: usize = 0;
  ps[i].s = await two();
  console.log(ps[0].s);
}
// expect: two2
// case: async_await_lends_temporary
async function first(xs: Ref<string[]>): Promise<string> {
  await yieldNow();
  return xs[0] + "!";
}

async function main() {
  const x = await first(["a" + 1, "b" + 2]);
  console.log(x);
}
// error: the awaited Promise would keep borrowing this temporary
// case: async_await_not_promise
async function main() {
  const x = 5;
  const y = await x;
}
// error: 'await' needs a Promise, like an async function's call, not 'i64'
// case: async_await_outside
async function one(): Promise<i64> {
  return 1;
}

function main() {
  const x = await one();
}
// error: 'await' can only be used inside an 'async' function
// case: async_bare_yield_now
async function save(n: i64) { console.log(n); }
async function main() { yieldNow(); }
// error: this Promise does nothing until it's awaited
// case: async_basic
async function double(n: i64): Promise<i64> {
  console.log("doubling", n);
  await yieldNow();
  return n * 2;
}

async function name(prefix: string): Promise<string> {
  await yieldNow();
  const made = prefix + "-named";
  await yieldNow();
  return made;
}

async function greet(who: string) {
  const d = await double(21);
  console.log(who, d);
}

async function sum(n: i64): Promise<i64> {
  let total = 0;
  for (let i = 0; i < n; i++) {
    const d = await double(i);
    total += d;
  }
  return total;
}

async function main() {
  console.log("start");
  await greet("hi" + 1);
  const p = double(4);
  console.log("made but not run");
  let x = 0;
  x = await p;
  console.log(x);
  const total = await sum(3);
  console.log(total);
  const n = await name("x" + 1);
  console.log(n);
  await yieldNow();
  console.log("end");
}
// expect: start
// expect: doubling 21
// expect: hi1 42
// expect: made but not run
// expect: doubling 4
// expect: 8
// expect: doubling 0
// expect: doubling 1
// expect: doubling 2
// expect: 6
// expect: x1-named
// expect: end
// case: async_borrows_argument
async function first(xs: Ref<string[]>): Promise<string> {
  await yieldNow();
  return xs[0];
}

async function main() {
  let arr = ["a" + 1];
  const f = first(arr);
  arr.push("b");
  const x = await f;
  console.log(x);
}
// error: cannot change 'arr' while 'f' borrows 'arr' and is used later
// case: async_bound_borrows
// error: cannot move 'l' while 'f' borrows 'l'
class Store {
  name: string;
  constructor(n: string) { this.name = n; }
  async load(extra: i64): Promise<string> {
    await yieldNow();
    return this.name + `${extra}`;
  }
}
interface Loader { load(extra: i64): Promise<string>; }
async function viaBound(l: Loader): Promise<string> {
  const f = l.load(7);
  const moved = l;
  const n = await f;
  return n;
}
async function main() {
  const d = await viaBound(new Store("abc" + ""));
  console.log(d);
}
// case: async_clone_borrowing_handle
// expect: 7
// expect: v1
async function one(n: i64): Promise<string> { await yieldNow(); return "v" + n; }
function look(h: Ref<JoinHandle<string>>): i64 { return 7; }
async function main() {
  const h = spawn(one(1));
  const f = () => look(h);
  const g = f.clone();
  console.log(g());
  const v = await h;
  console.log(v);
}
// case: async_clone_future_holding_handle
// error: can't clone a JoinHandle, or a value holding one
async function one(): Promise<string> {
  await yieldNow();
  return "one" + 1;
}

async function waitOn(h: JoinHandle<string>): Promise<string> {
  return await h;
}

async function main() {
  const f = waitOn(spawn(one()));
  const g = f.clone();
  console.log(await f, await g);
}
// case: async_clone_future_shared
// expect: 2
async function work(n: i64): Promise<i64> {
  const local = shared({ n: 1 });
  await yieldNow();
  return n;
}
async function main() {
  const f = work(1);
  const f2 = f.clone();
  const a = await f;
  const b = await f2;
  console.log(a + b);
}
// case: async_clone_handle
// error: can't clone a JoinHandle, or a value holding one: only one place can await a task's result
async function one(): Promise<string> {
  await yieldNow();
  return "one" + 1;
}

async function main() {
  const h = spawn(one());
  const h2 = h.clone();
  console.log(await h, await h2);
}
// case: async_clone_handle_generic
// error: can't clone a JoinHandle, or a value holding one
async function one(): Promise<string> {
  await yieldNow();
  return "one" + 1;
}

function dup<T>(x: Ref<T>): T {
  return x.clone();
}

async function main() {
  const h = spawn(one());
  const g = dup(h);
  const a = await h;
  const b = await g;
  console.log(a, b);
}
// case: async_converting_reference
async function main() {
  const s = "ww" + 1;
  const r: Ref<i64 | string> = s;
  await yieldNow();
  if (typeof r === "string") console.log("str", r);
}
// error: references that convert their value inside async functions are not supported yet
// case: async_cstring
declare function strlen(s: Ptr<u8>): usize;
async function main() {
  const p = cString("hello" + 1);
  await yieldNow();
  const n = unsafe { strlen(p) };
  console.log(n);
}
// error: in an async function or a generator, 'cString' is given straight to a C function
// case: async_cstring_c_calls
declare function strlen(s: Ptr<u8>): usize;
declare function atoi(s: Ptr<u8>): i32;

async function twice(n: usize): Promise<usize> {
  await yieldNow();
  return n * 2;
}

async function main() {
  const n = unsafe { strlen(cString("hello" + 1)) };
  await yieldNow();
  console.log(n);
  const m = await twice(unsafe { strlen(cString("abc")) });
  console.log(m);
  let i = 0;
  while (unsafe { atoi(cString(String(i))) } < 3) {
    await yieldNow();
    i++;
  }
  console.log(i);
  if (unsafe { strlen(cString("ab")) } === 2) {
    await yieldNow();
    console.log("two");
  }
}
// expect: 6
// expect: 6
// expect: 3
// expect: two
// case: async_cstring_awaited_call
declare function strlen(s: Ptr<u8>): usize;

async function measure(p: Ptr<u8>): Promise<usize> {
  await yieldNow();
  return unsafe { strlen(p) };
}

async function main() {
  console.log(await measure(cString("abc")));
}
// error: in an async function or a generator, 'cString' is given straight to a C function
// case: async_deep_recursion
// expect: 100000
function depth(n: i64): i64 {
  if (n === 0) return 0;
  return depth(n - 1) + 1;
}
async function main() {
  console.log(depth(100000));
}
// case: async_dyn
// expect: 3328 64
// expect: 12 20
type Request = { path: string; n: i64 };

interface Handler {
  handle(req: Request): Promise<i64>;
}

class Doubler {
  async handle(req: Request): Promise<i64> {
    await yieldNow();
    return req.n * 2;
  }
}

class Tagger {
  tag: string;
  constructor(tag: string) {
    this.tag = tag;
  }
  async handle(req: Request): Promise<i64> {
    await sleep(1);
    return req.n + (this.tag.length as i64) + (req.path.length as i64);
  }
}

async function serve(hs: Dyn<Handler>[], n: i64): Promise<i64> {
  let total = 0;
  for (const h of hs) {
    const got = await h.handle({ path: "/x" + "", n: n });
    total += got;
  }
  return total;
}

async function main() {
  let tasks: JoinHandle<i64>[] = [];
  for (let k = 0; k < 64; k++) {
    let hs: Dyn<Handler>[] = [new Doubler(), new Tagger("ab" + "")];
    tasks.push(spawn(serve(hs, 16)));
  }
  let sum = 0;
  let count = 0;
  for (let k = 0; k < 64; k++) {
    const t = tasks.pop()!;
    const got = await t;
    sum += got;
    count++;
  }
  console.log(sum, count);
  const scale = 2;
  const ops: ((n: i64) => Promise<i64>)[] = [async (n) => n * scale, async (n) => {
    await yieldNow();
    return n + 10;
  }];
  const a = await ops[0](6);
  const b = await ops[1](10);
  console.log(a, b);
}
// case: async_dyn_borrows
// error: while 'f' borrows 'h'
interface Handler {
  handle(n: i64): Promise<i64>;
}

class Doubler {
  async handle(n: i64): Promise<i64> {
    return n * 2;
  }
}

class Tripler {
  async handle(n: i64): Promise<i64> {
    return n * 3;
  }
}

async function main() {
  let h: Dyn<Handler> = new Doubler();
  const f = h.handle(4);
  h = new Tripler();
  const got = await f;
}
// case: async_dyn_ref_argument
// error: cannot move 's' while 'f' borrows 's[...]'
interface H { h(x: Ref<string>): Promise<string>; }
class C {
  async h(x: Ref<string>): Promise<string> {
    await yieldNow();
    return x + "!";
  }
}
export function consume(xs: string[]): i64 { return xs.length as i64; }
async function main() {
  const d: Dyn<H> = new C();
  let s = ["abc" + "x", "def" + "y"];
  const f = d.h(s[1]);
  const n = consume(s);
  const v = await f;
  console.log(v, n);
}
// case: async_dyn_spawn
// error: 'spawn' needs a Promise from an async function's call, not 'Promise<i64>'
interface Handler {
  handle(n: i64): Promise<i64>;
}

class Doubler {
  async handle(n: i64): Promise<i64> {
    return n * 2;
  }
}

async function main() {
  const h: Dyn<Handler> = new Doubler();
  const t = spawn(h.handle(4));
}
// case: async_errors
class Oops {
  why: string;
  constructor(why: string) {
    this.why = why;
  }
}

type Box = { name: string };

async function risky(n: i64): Promise<string> throws Oops {
  const held = "held" + n;
  await yieldNow();
  if (n > 1) throw new Oops("too big " + n);
  return held + "!";
}

async function careful(n: i64): Promise<string> {
  try {
    const s = await risky(n);
    return "ok " + s;
  } catch (e) {
    return "caught " + e.why;
  }
}

async function passes(n: i64): Promise<string> throws Oops {
  const s = await risky(n);
  return "passed " + s;
}

async function borrows(b: Ref<Box>, xs: Ref<string[]>): Promise<string> {
  const name = b.name;
  const first = xs[0];
  await yieldNow();
  const own: Box = { name: "own" + 1 };
  const r: Ref<Box> = own;
  await yieldNow();
  return name + first + r.name;
}

async function main() throws Oops {
  const a = await careful(1);
  const b = await careful(5);
  console.log(a, b);
  const box: Box = { name: "box" + 1 };
  const xs = ["x" + 2];
  const c = await borrows(box, xs);
  console.log(c);
  const unused = risky(7);
  const later = passes(9);
  const d = await passes(1);
  console.log(d);
  const e = await later;
  console.log(e);
}
// expect: ok held1! caught too big 5
// expect: box1x2own1
// expect: passed held1!
// fails: Error: Oops
// case: async_function_param
// expect: 7
// expect: 20 x
// expect: 200 hi / x
async function twice(f: (n: i64) => Promise<i64>, start: i64): Promise<i64> {
  const a = await f(start);
  const b = await f(a);
  return b;
}
class Headers {
  names: string[] = [];
  values: string[] = [];
  get(name: string): string | null {
    const lower = name.toLowerCase();
    for (let i = 0; i < this.names.length; i++) {
      if (this.names[i] === lower) return this.values[i];
    }
    return null;
  }
  set(this: Mut<this>, name: string, value: string) {
    this.names.push(name.toLowerCase());
    this.values.push(value);
  }
}
class Request { method: string; path: string; headers: Headers; constructor(method: string, path: string, headers: Headers) { this.method = method; this.path = path; this.headers = headers; } }
class Response { status: i64; body: string; constructor(body: string, status: i64) { this.body = body; this.status = status; } }
type Options = { port: i64 };
async function run(options: Options, handler: (req: Request) => Promise<Response>): Promise<void> {
  let h = new Headers();
  h.set("Host", "x");
  const req = new Request("GET", "/", h);
  const res = await handler(req);
  console.log(res.status, res.body);
}

// Awaiting a call of a function-typed parameter gives what the closure it was given gives.
async function main(): Promise<void> {
  const step = 3;
  const label = "x";
  const t = await twice(async (n: i64) => n + step, 1);
  console.log(t);
  const s = await twice(async (n: i64) => { await yieldNow(); return n * 2; }, 5);
  console.log(s, label);
  await run({ port: 8 }, async (req: Request) => new Response(`hi ${req.path} ${req.headers.get("HOST") ?? "none"}`, 200));
}
// case: async_generator
async function* g(): Generator<i64> {
  yield 1;
}

function main() {}
// error: an async generator function's return type is 'AsyncGenerator<T>'
// case: async_handle_out_of_array
// error: can't be moved out of its array; use 'pop()'
async function one(n: i64): Promise<string> { await yieldNow(); return "v" + n; }
async function main() {
  const hs = [spawn(one(1))];
  const a = await hs[0];
}
// case: async_inferred_enum
// expect: true false
enum Color { Red, Green, Blue }
async function g() { await yieldNow(); return Color.Blue; }
async function main() { const y = await g(); console.log(y === Color.Blue, y === Color.Red); }
// case: async_inferred_string
// expect: x
async function f() { return "x"; }
async function main() { const x = await f(); console.log(x); }
// case: async_main_ends_while_busy
// expect: main done
async function spin(): Promise<i64> {
  let total = 0;
  for (let i = 0; i < 4000000000000; i++) total += i % 7;
  return total;
}
async function main() {
  const s = spawn(spin());
  await sleep(50);
  console.log("main done");
}
// case: async_method_borrows
// error: cannot change 's.count' while 'f' borrows 's'
class Store {
  count: i64 = 3;
  async load(this: Ref<this>): Promise<i64> {
    await yieldNow();
    return this.count;
  }
}

async function main() {
  let s = new Store();
  const f = s.load();
  s.count = 5;
  const n = await f;
}
// case: async_method_spawn
// expect: 9
class Job {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
  async run(this: Own<this>): Promise<i64> {
    await yieldNow();
    return this.n * 3;
  }
}

async function main() {
  const j = new Job(3);
  const h = spawn(j.run());
  const n = await h;
  console.log(n);
}
// case: async_methods
// expect: 3 alpha
// expect: 10
// expect: 10
class Store {
  name: string;
  count: i64;
  constructor(name: string) {
    this.name = name;
    this.count = 3;
  }
  async load(this: Ref<this>, extra: i64): Promise<i64> {
    await yieldNow();
    return this.count + extra;
  }
  async label(): Promise<string> {
    await sleep(1);
    return this.name;
  }
  async consume(this: Own<this>): Promise<i64> {
    await yieldNow();
    return this.count + (this.name.length as i64) + 2;
  }
}

interface Loader {
  load(extra: i64): Promise<i64>;
}

async function viaBound(l: Ref<Loader>): Promise<i64> {
  const n = await l.load(7);
  return n;
}

async function main() {
  const s = new Store("alpha" + "");
  const a = await s.load(0);
  const b = await s.label();
  console.log(a, b);
  const c = await s.consume();
  console.log(c);
  const t = new Store("x" + "");
  const d = await viaBound(t);
  console.log(d);
}
// case: async_mut_method_lends
// error: cannot use 'c' while 'a' borrows 'c' mutably
class C {
  xs: string[];
  constructor() { this.xs = ["a" + ""]; }
  async bump(this: Mut<this>): Promise<i64> {
    await yieldNow();
    for (let i = 0; i < 100; i++) this.xs.push("b" + "");
    return this.xs.length as i64;
  }
  first(): Ref<string> { return this.xs[0]; }
}
async function main() {
  let c = new C();
  const a = c.bump();
  const r = c.first();
  const x = await a;
  console.log(x, r);
}
// case: async_own_method_temporary
// expect: 2
class C {
  tag: string;
  constructor(t: string) { this.tag = t; }
  async take(this: Own<this>): Promise<i64> {
    await yieldNow();
    return this.tag.length as i64;
  }
}
async function main() {
  const got = await new C("ab" + "").take();
  console.log(got);
}
// case: async_panic
async function pick(xs: string[], at: usize): Promise<string> {
  const note = "picked " + xs.length;
  await yieldNow();
  return note + xs[at];
}

async function outer(): Promise<string> {
  const held = "outer" + 1;
  await yieldNow();
  const a = await pick(["a" + 1], 0);
  console.log(a, held);
  const b = await pick(["b" + 2], 4);
  return b;
}

async function main() {
  const top = "main" + 1;
  const r = await outer();
  console.log(r, top);
}
// expect: picked 1a1 outer1
// panic: index out of bounds
// case: async_panic_while_busy
// panic: index out of bounds
async function spin(): Promise<i64> {
  let total = 0;
  for (let i = 0; i < 4000000000000; i++) total += i % 7;
  return total;
}
async function boom(xs: i64[]): Promise<i64> {
  await sleep(50);
  return xs[3];
}
async function main() {
  const s = spawn(spin());
  const v = await spawn(boom([1]));
  console.log(v);
}
// case: async_promise_in_class
class Wrap<T> { v: T; constructor(v: T) { this.v = v; } }
async function word(s: string): Promise<string> { await yieldNow(); return s + "!"; }
async function main() {
  const w = new Wrap(word("a" + 1));
  const x = await w.v;
  console.log(x);
  const w2 = new Wrap(word("never" + 1));
}
// expect: a1!
// case: async_promise_parameter
async function word(s: string): Promise<string> { await yieldNow(); return s + "!"; }
async function num(): Promise<i64> { await yieldNow(); return 7; }
async function twice(p: Promise<string>, q: Promise<string>): Promise<string> {
  const a = await p;
  const b = await q;
  return a + b;
}
async function main() {
  const r = await twice(word("a" + 1), word("b" + 1));
  console.log(r);
  const unused = twice(word("c" + 1), word("d" + 1));
}
// expect: a1!b1!
// case: async_reassign_promise
async function save(n: i64) { console.log(n); }
async function main() { let p = save(1); p = save(2); await p; }
// expect: 2
// case: async_recursive
async function count(n: i64): Promise<i64> {
  if (n === 0) return 0;
  const rest = await count(n - 1);
  return rest + 1;
}

async function main() {
  await count(3);
}
// error: an async function can't await another of itself
// case: async_recursive_nested
// expect: 10
// expect: c/b/a
async function main() {
  const step = 1;
  async function sum(n: i64): Promise<i64> {
    if (n <= 0) return 0;
    await yieldNow();
    const rest = await sum(n - step);
    return n + rest;
  }
  const total = await sum(4);
  console.log(total);
  const names = ["a", "b", "c"];
  async function path(i: i64): Promise<string> {
    const here = names[i as usize]!;
    if (i === 0) return here;
    const rest = await path(i - 1);
    return here + "/" + rest;
  }
  const joined = await path(2);
  console.log(joined);
  const unused = sum(3);
}
// case: async_recursive_nested_throws
// error: which can't throw yet
async function main() {
  async function down(n: i64): Promise<i64> throws string {
    if (n < 0) throw "negative";
    if (n === 0) return 0;
    const r = await down(n - 1);
    return r + 1;
  }
  try {
    const v = await down(2);
    console.log(v);
  } catch (e) {
    console.log(e);
  }
}
// case: async_recursive_nested_ref
// error: can't take a 'Ref<string>'
async function main() {
  const s = "abc" + "";
  async function count(t: Ref<string>, n: i64): Promise<i64> {
    if (n === 0) return 0;
    const r = await count(t, n - 1);
    return r + 1;
  }
  const v = await count(s, 2);
}
// case: async_sleep
async function after(ms: i64, label: string): Promise<string> {
  await sleep(ms);
  console.log(label);
  return label + "!";
}

async function nap(ms: i64): Promise<i64> {
  await sleep(ms);
  return ms;
}

async function main() {
  const c = spawn(after(500, "third" + 3));
  const a = spawn(after(100, "first" + 1));
  const b = spawn(after(300, "second" + 2));
  const ra = await a;
  const rb = await b;
  const rc = await c;
  console.log(ra, rb, rc);
  let waits: JoinHandle<i64>[] = [];
  for (let i = 0; i < 3; i++) waits.push(spawn(nap(300)));
  let total = 0;
  while (waits.length > 0) {
    const h = waits.pop()!;
    const got = await h;
    total += got;
  }
  console.log(total);
  await sleep(0);
  console.log("done");
}
// expect: first1
// expect: second2
// expect: third3
// expect: first1! second2! third3!
// expect: 900
// expect: done
// case: async_spawn
class Oops {
  why: string;
  constructor(why: string) {
    this.why = why;
  }
}

async function work(n: i64): Promise<i64> {
  let total = 0;
  for (let i = 0; i <= n; i++) {
    total += i;
    if (i % 50 === 0) await yieldNow();
  }
  return total;
}

async function label(n: i64): Promise<string> {
  await yieldNow();
  return "task" + n;
}

async function forever(name: string) {
  const held = name + "!";
  for (let i = 0; i < 1000000000000; i++) await yieldNow();
  console.log(held);
}

async function fails(n: i64): Promise<i64> throws Oops {
  await yieldNow();
  if (n > 2) throw new Oops("failed " + n);
  return n;
}

async function main() throws Oops {
  let handles: JoinHandle<i64>[] = [];
  for (let i = 0; i < 300; i++) handles.push(spawn(work(i)));
  let sum = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    const v = await h;
    sum += v;
  }
  console.log(sum);
  const names = spawn(label(7));
  const n = await names;
  console.log(n);
  spawn(forever("detached" + 1));
  const ok = await spawn(fails(1));
  console.log(ok);
  try {
    const bad = await spawn(fails(5));
    console.log(bad);
  } catch (e) {
    console.log("caught", e.why);
  }
}
// expect: 4499950
// expect: task7
// expect: 1
// expect: caught failed 5
// case: async_spawn_borrows
async function first(xs: Ref<string[]>): Promise<string> {
  await yieldNow();
  return xs[0];
}

async function main() {
  const names = ["a" + 1];
  const h = spawn(first(names));
  const x = await h;
  console.log(x);
}
// error: 'spawn' runs this Promise on another thread, so it must own everything it uses; it holds a 'Ref<string[]>', which borrows from this function
// case: async_spawn_not_promise
async function main() {
  spawn(5);
}
// error: 'spawn' needs a Promise from an async function's call, not 'i64'
// case: async_spawn_outside
async function two(): Promise<i64> {
  return 2;
}

function main() {
  spawn(two());
}
// error: 'spawn' can only be used inside an 'async' function, where the runtime is running
// case: async_spawn_panic
async function pick(xs: string[], at: usize): Promise<string> {
  const note = "picking " + at;
  await sleep(20);
  return note + xs[at];
}

async function slow(): Promise<string> {
  const held = "slow" + 1;
  await sleep(10000);
  return held;
}

async function main() {
  const background = spawn(slow());
  const ok = await spawn(pick(["a" + 1], 0));
  console.log(ok);
  const bad = await spawn(pick(["b" + 2], 3));
  console.log(bad);
}
// expect: picking 0a1
// panic: index out of bounds
// case: async_stored_future_temporary
async function first(xs: Ref<string[]>): Promise<string> {
  await yieldNow();
  return xs[0] + "!";
}
async function main() {
  const p = first(["a" + 1, "b" + 2]);
  const x = await p;
  console.log(x);
}
// error: 'p' would keep borrowing this temporary
// case: async_task_panic_abort
// mode: abort
// panic: index out of bounds
async function boom(xs: i64[]): Promise<i64> {
  await yieldNow();
  return xs[3];
}
async function main() {
  spawn(boom([1]));
  await sleep(5000);
}
// case: async_task_panic_all_joins
// expect: caught index out of bounds: the len is 1 but the index is 4
// expect: both 3
async function pick(n: i64, at: usize): Promise<i64> {
  const xs = [n];
  await sleep(10);
  return xs[at];
}
async function main() {
  try {
    const got = await Promise.all([spawn(pick(1, 0)).join(), spawn(pick(2, 4)).join()]);
    console.log(got.length);
  } catch (e) {
    console.log("caught", e.message);
  }
  try {
    const got = await Promise.all([spawn(pick(1, 0)).join(), spawn(pick(2, 0)).join()]);
    console.log("both", got[0] + got[1]);
  } catch (e) {
    console.log("unexpected", e.message);
  }
}
// case: async_task_panic_awaited
// panic: a task this awaited panicked: index out of bounds: the len is 1 but the index is 3
// panic: await 'handle.join()' to catch it as a TaskPanic instead
async function boom(xs: string[]): Promise<string> {
  const held = "held" + 1;
  await yieldNow();
  return held + xs[3];
}
async function main() {
  const kept = "kept" + 1;
  const v = await spawn(boom(["a" + 1]));
  console.log(v, kept);
}
// case: async_task_panic_before_await
// expect: caught index out of bounds: the len is 1 but the index is 2
// expect: then 7
async function boom(): Promise<string> {
  const xs = ["a" + 1];
  return xs[2];
}
async function main() {
  const h = spawn(boom());
  const later = spawn(boom());
  await sleep(100);
  try {
    const v = await h.join();
    console.log(v);
  } catch (e) {
    console.log("caught", e.message);
  }
  console.log("then", 7);
}
// case: async_task_panic_chained
// expect: caught a task this awaited panicked: index out of bounds: the len is 1 but the index is 7
async function boom(): Promise<string> {
  const xs = ["x" + 1];
  await yieldNow();
  return xs[7];
}
async function middle(): Promise<string> {
  const keep = "mid" + 1;
  const got = await spawn(boom());
  return got + keep;
}
async function main() {
  try {
    const v = await spawn(middle()).join();
    console.log(v);
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: async_task_panic_concurrent
// expect: caught 16 of 16
async function boom(n: i64): Promise<i64> {
  const held = "held" + n;
  let total = 0;
  for (let i = 0; i < 200000; i++) total += i % 3;
  const xs = [held];
  return total + (xs[(n + 1) as usize].length as i64);
}
async function main() {
  let handles: JoinHandle<i64>[] = [];
  for (let i = 0; i < 16; i++) handles.push(spawn(boom(i)));
  let caught = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    try {
      await h.join();
    } catch (e) {
      if (e.message.startsWith("index out of bounds")) caught += 1;
    }
  }
  console.log("caught", caught, "of", 16);
}
// case: async_task_panic_detached
// expect: others 3
// expect: main goes on
async function boom(xs: string[]): Promise<void> {
  const held = "held" + xs.length;
  await yieldNow();
  console.log(held + xs[5]);
}
async function add(a: i64, b: i64): Promise<i64> {
  await sleep(20);
  return a + b;
}
async function main() {
  spawn(boom(["a" + 1]));
  const other = spawn(add(1, 2));
  await sleep(50);
  const v = await other;
  console.log("others", v);
  console.log("main goes on");
}
// case: async_task_panic_join
// expect: ok held0
// expect: oops thrown 1
// expect: panic index out of bounds: the len is 1 but the index is 2
// expect: after
class Oops { why: string; constructor(why: string) { this.why = why; } }
async function risky(n: i64): Promise<string> throws Oops {
  const held = "held" + n;
  await yieldNow();
  if (n === 1) throw new Oops("thrown " + n);
  const xs = [held];
  return xs[n as usize];
}
async function main() {
  for (const n of [0, 1, 2]) {
    try {
      const v = await spawn(risky(n)).join();
      console.log("ok", v);
    } catch (e) {
      if (e instanceof Oops) console.log("oops", e.why);
      else console.log("panic", e.message);
    }
  }
  const later = spawn(risky(0));
  const joined = later.join();
  try {
    await joined;
    console.log("after");
  } catch (e) {
    console.log("unexpected");
  }
}
// case: async_task_panic_join_moved
// error: 'h' moved here: 'join' takes the handle over, as awaiting it would
async function two(): Promise<i64> { await yieldNow(); return 2; }
async function main() throws TaskPanic {
  const h = spawn(two());
  const j = h.join();
  const a = await h;
  const b = await j;
  console.log(a + b);
}
// case: async_task_panic_join_twice
// error: this is already the task's 'join()'; await it
async function two(): Promise<i64> { await yieldNow(); return 2; }
async function main() throws TaskPanic {
  const v = await spawn(two()).join().join();
  console.log(v);
}
// case: async_task_panic_join_unhandled
// error: 'main' must declare 'throws TaskPanic' after its return type since this Promise can throw 'TaskPanic', or catch it with try/catch
async function two(): Promise<i64> { await yieldNow(); return 2; }
async function main() {
  const v = await spawn(two()).join();
  console.log(v);
}
// case: async_task_panic_lock_waiting
// expect: holder index out of bounds: the len is 1 but the index is 9
// expect: waiter a task panicked while holding this lock, so the value it guards may be half changed
async function holder(s: shared<{ n: Lock<i64>; waiting: Atomic<i64> }>): Promise<void> {
  await yieldNow();
  s.n.update((v) => {
    for (let i = 0; i < 2000000000 && s.waiting.load() === 0; i++) v += 1;
    for (let i = 0; i < 2000000; i++) v += 1;
    const xs = [1];
    v = xs[9];
  });
}
async function waiter(s: shared<{ n: Lock<i64>; waiting: Atomic<i64> }>): Promise<void> {
  await sleep(20);
  s.waiting.store(1);
  s.n.update((v) => { v += 1; });
}
async function main() {
  const s = shared({ n: new Lock(0), waiting: new Atomic(0) });
  const a = spawn(holder(s.clone()));
  const b = spawn(waiter(s.clone()));
  try {
    await a.join();
  } catch (e) {
    console.log("holder", e.message);
  }
  try {
    await b.join();
  } catch (e) {
    console.log("waiter", e.message);
  }
}
// case: async_task_panic_long_reason
// expect: 511 é 233 1022
async function boom(): Promise<void> {
  await yieldNow();
  assert(false, "é".repeat(600));
}
async function main() {
  try {
    await spawn(boom()).join();
  } catch (e) {
    const m = e.message;
    console.log(m.length, m.at(-1), m.charCodeAt(m.length - 1), new TextEncoder().encode(m).length);
  }
}
// case: async_task_panic_poisoned
// expect: poisoner index out of bounds: the len is 1 but the index is 3
// panic: a task panicked while holding this lock, so the value it guards may be half changed
async function poison(s: shared<{ n: i64 }>): Promise<void> {
  await yieldNow();
  s.update((v) => { const xs = [1]; v.n = xs[3]; });
}
async function main() {
  const s = shared({ n: 0 });
  try {
    await spawn(poison(s.clone())).join();
  } catch (e) {
    console.log("poisoner", e.message);
  }
  s.update((v) => { v.n = v.n + 1; });
  console.log("unreachable");
}
// case: async_unused_promise
async function save(n: i64) {
  console.log(n);
}

async function main() {
  save(1);
}
// error: this Promise does nothing until it's awaited, since Fish's promises are lazy; add 'await', or wrap the call in 'spawn(...)' for fire-and-forget
// case: async_wrong_return_type
async function one(): i64 {
  return 1;
}

async function main() {
  await one();
}
// error: an async function's return type is 'Promise<T>', the type of what it gives once awaited
// case: async_yield_stress
async function spin(n: i64, label: string): Promise<i64> {
  let total = 0;
  for (let i = 0; i < n; i++) {
    const s = label + i;
    await yieldNow();
    total += s.length as i64;
  }
  return total;
}

async function main() {
  let sum = 0;
  for (let round = 0; round < 50; round++) {
    const got = await spin(200, "x" + round);
    sum += got;
  }
  console.log(sum);
}
// expect: 52500
// case: async_method_temporary_receiver_awaited
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  async first(): Promise<string> { return this.items[0]!; }
}
async function main() {
  const v = await new Bag("a" + 1).first();
  console.log(v);
}
// error: 7:19: error[E0204]: the awaited Promise would keep borrowing this temporary
// case: async_method_call_result_receiver_awaited
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  async first(): Promise<string> { return this.items[0]!; }
}
function mk(): Bag { return new Bag("a" + 1); }
async function main() {
  const v = await mk().first();
  console.log(v);
}
// error: 8:19: error[E0204]: the awaited Promise would keep borrowing this temporary
// case: async_method_named_receiver_awaited
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  async first(): Promise<string> { return this.items[0]!; }
}
async function main() {
  const b = new Bag("a" + 1);
  const v = await b.first();
  console.log(v);
}
// expect: a1
// case: async_generic_class_awaits_another_generic_class
// expect: x
class Inner<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  async get(): Promise<T> {
    return this.v.clone();
  }
}
class Outer<T> {
  inner: Inner<T>;
  constructor(v: T) {
    this.inner = new Inner<T>(v);
  }
  async read(): Promise<T> {
    const got = await this.inner.get();
    return got;
  }
}
async function main() {
  const o = new Outer<string>("x");
  const got = await o.read();
  console.log(got);
}
// case: async_promise_all_in_a_generic_class
// expect: p+q
class Inner<T> { v: T; constructor(v: T) { this.v = v; } async get(): Promise<T> { return this.v.clone(); } }
class Outer<T> { a: Inner<T>; b: Inner<T>; constructor(x: T, y: T) { this.a = new Inner<T>(x); this.b = new Inner<T>(y); }
  async both(): Promise<T[]> { const [p, q] = await Promise.all([this.a.get(), this.b.get()]); return [p, q]; } }
async function main() { const o = new Outer<string>("p", "q"); { const __r = await o.both(); console.log(__r.join("+")); } }
// case: async_promise_race_in_a_generic_class
// expect: p
class Inner<T> { v: T; constructor(v: T) { this.v = v; } async get(): Promise<T> { return this.v.clone(); } }
class Outer<T> { a: Inner<T>; b: Inner<T>; constructor(x: T, y: T) { this.a = new Inner<T>(x); this.b = new Inner<T>(y); }
  async first(): Promise<T> { const r = await Promise.race([this.a.get(), this.b.get()]); return r; } }
async function main() { const o = new Outer<string>("p", "q"); const r = await o.first(); console.log(r); }
// case: async_promise_all_in_a_generic_function
// expect: p q
class Inner<T> { v: T; constructor(v: T) { this.v = v; } async get(): Promise<T> { return this.v.clone(); } }
async function both<T>(a: Ref<Inner<T>>, b: Ref<Inner<T>>): Promise<[T, T]> { const r = await Promise.all([a.get(), b.get()]); return r; }
async function main() { const a = new Inner<string>("p"); const b = new Inner<string>("q"); const r = await both(a, b); console.log(r[0], r[1]); }
// case: async_reads_operands_before_an_await
// expect: 12
// expect: 11 21 21
// expect: a-a!-a!
// expect: 41
// expect: 21 31 31
// expect: 62
// expect: [ 41, 51 ] 51
// expect: 1 11
type S = { n: i64; name: string };
async function inc(s: Mut<S>): Promise<i64> {
  s.n += 10;
  return s.n;
}
async function shout(s: Mut<S>): Promise<string> {
  s.name += "!";
  return s.name;
}
async function main() {
  let s: S = { n: 1, name: "a" };
  console.log(1 * s.n + (await inc(s)));
  console.log(s.n, await inc(s), s.n);
  console.log(`${s.name}-${await shout(s)}-${s.name}`);
  s.n -= 11;
  const o = { a: s.n, b: await inc(s), c: s.n };
  s.n += 1 + (await inc(s)) - 10;
  console.log(s.n);
  s.n = 21;
  console.log(o.a + 11, await inc(s), s.n);
  s.n = 21;
  s.n += (await inc(s)) + 10;
  console.log(s.n);
  s.n = 41;
  const xs = [s.n, await inc(s)];
  console.log(xs, s.n);
  let t: S = { n: 1, name: "t" };
  const r: Mut<S> = t;
  console.log(r.n, await inc(r));
}
// case: async_reads_this_before_an_await
// expect: 12
// expect: 22
// expect: 43
// expect: 1,11,31
class Counter {
  count: i64 = 1;
  seen: i64[] = [1];
  get total(): i64 {
    return this.count;
  }
  async more(this: Mut<this>): Promise<i64> {
    this.count += 10;
    return this.count;
  }
  async peek(): Promise<i64> {
    return this.count;
  }
  async run(this: Mut<this>): Promise<void> {
    console.log(this.count + (await this.more()));
    console.log(this.total + (await this.peek()));
    this.seen.push(await this.peek());
    this.count += await this.more();
    this.count += (await this.peek()) - 21;
    console.log(this.count);
    this.count = 21;
    this.seen.push(await this.more());
    console.log(this.seen.join(","));
  }
}
async function main() {
  let c = new Counter();
  await c.run();
}
// case: async_reads_a_narrowed_field_before_an_await
// expect: q:11
type S = { n: i64; name: string | null };
async function clear(s: Mut<S>): Promise<i64> {
  s.name = null;
  s.n += 10;
  return s.n;
}
function joined(a: string, b: i64): string {
  return a + ":" + b;
}
async function main() {
  let s: S = { n: 1, name: "q" };
  if (s.name !== null) console.log(joined(s.name, await clear(s)));
}
// case: async_lends_an_object_read_before_an_await
// expect: 501
// expect: 203
// expect: 111
type S = { n: i64; o: { k: i64 }; xs: i64[] };
async function look(s: Ref<S>): Promise<i64> {
  return s.n;
}
async function inc(s: Mut<S>): Promise<i64> {
  s.n += 10;
  return s.n;
}
async function three(): Promise<i64> {
  return 3;
}
function shown(o: { k: i64 }, n: i64): i64 {
  return o.k * 100 + n;
}
function counted(xs: i64[], n: i64): i64 {
  return (xs.length as i64) * 100 + n;
}
function whole(s: S, n: i64): i64 {
  return s.n * 10 + n - 10;
}
async function main() {
  let s: S = { n: 1, o: { k: 5 }, xs: [1, 2] };
  console.log(shown(s.o, await look(s)));
  console.log(counted(s.xs, await three()));
  console.log(whole(s, await inc(s)));
}
// case: async_changes_an_object_read_before_an_await
// error: 's.o' is read before this pause, as JavaScript reads it, so it can't change or move until then
type S = { n: i64; o: { k: i64 } };
async function swap(s: Mut<S>): Promise<i64> {
  s.o = { k: 9 };
  return s.n;
}
function shown(o: { k: i64 }, n: i64): i64 {
  return o.k * 100 + n;
}
async function main() {
  let s: S = { n: 1, o: { k: 5 } };
  console.log(shown(s.o, await swap(s)));
}
// case: async_moves_an_object_read_before_an_await
// expect: 1 5
// expect: a,b:7
type S = { n: i64; o: { k: i64 }; tags: string[] };
async function look(n: i64): Promise<i64> {
  return n;
}
async function main() {
  let s: S = { n: 1, o: { k: 5 }, tags: ["a", "b"] };
  const q = { o: s.o, n: await look(s.n) };
  console.log(q.n, q.o.k);
  s.n = 7;
  const rest: [string[], i64] = [s.tags, await look(s.n)];
  console.log(rest[0].join(",") + ":" + rest[1]);
}
// case: async_arrow_awaits_in_a_body_checked_again
// expect: 9
// expect: 14
// expect: 2
async function same(n: i64): Promise<i64> {
  return n;
}
async function main() {
  const sum = async (a: i64) => a + (await same(a)) + a;
  const twice = async (a: i64) => {
    a += await same(a);
    const all = a + (await same(a)) - 2;
    return all;
  };
  console.log(await sum(3));
  console.log(await twice(4));
  const text = "ab";
  let k = 0;
  while (k < text.length) k += 1;
  console.log(k);
}
// case: async_chooses_a_value_before_an_await
// expect: 12
// expect: 14
// expect: true true
// expect: yes 31 no
// expect: 3 3
type S = { n: i64; on: boolean; opt: i64 | null };
async function inc(s: Mut<S>): Promise<i64> {
  s.n += 10;
  s.on = !s.on;
  s.opt = 9;
  return s.n;
}
async function same(n: i64): Promise<i64> {
  return n;
}
async function main() {
  let s: S = { n: 1, on: true, opt: null };
  console.log((s.on ? s.n : 0) + (await inc(s)));
  s.opt = null;
  s.n = -1;
  console.log((s.opt ?? 5) + (await inc(s)));
  s.n = 11;
  console.log((s.n > 5 && s.on) === (await inc(s)) > 0, !s.on);
  s.on = true;
  console.log(s.on ? "yes" : "no", await inc(s), s.on ? "yes" : "no");
  const k = 2;
  const chosen = [k > 1 ? 3 : 4, await same(3)];
  console.log(chosen[0], chosen[1]);
}
// case: async_makes_a_choice_before_an_await
// expect: 1 2 left 2
// expect: pick
// expect: size
// expect: 12
// expect: make 1
// expect: size
// expect: 1 2
// expect: ready
// expect: size
// expect: true 2
type Conn = { id: i64 };
class Pool {
  free: Conn[] = [{ id: 1 }];
  size: i64 = 1;
  take(this: Mut<this>): Conn | null {
    return this.free.pop() ?? null;
  }
  async grow(this: Mut<this>): Promise<i64> {
    this.size += 1;
    this.free.push({ id: this.size });
    return this.size;
  }
  async open(this: Mut<this>): Promise<string> {
    const r = { c: this.take() ?? { id: 0 }, size: await this.grow() };
    return `${r.c.id} ${r.size} left ${this.free.map((f) => f.id).join(",")}`;
  }
}
function say(text: string): boolean {
  console.log(text);
  return true;
}
function make(id: i64): Conn {
  console.log("make", id);
  return { id };
}
async function size(): Promise<i64> {
  console.log("size");
  return 2;
}
function shown(c: Ref<Conn>, n: i64): i64 {
  return c.id * 10 + n;
}
async function main() {
  let pool = new Pool();
  console.log(await pool.open());
  const a: Conn = { id: 1 };
  const b: Conn = { id: 5 };
  console.log(shown(say("pick") ? a : b, await size()));
  const c = pool.size > 0;
  const made = { conn: c ? make(1) : make(2), n: await size() };
  console.log(made.conn.id, made.n);
  console.log(c && say("ready"), await size());
}
// case: async_changes_what_a_choice_reads_before_an_await
// error: 'c.on' is read before this pause, as JavaScript reads it, so it can't change or move until then
type S = { on: boolean };
type O = { n: i64 };
async function off(c: Mut<S>): Promise<i64> {
  c.on = false;
  return 1;
}
function shown(o: Ref<O>, n: i64): i64 {
  return o.n * 10 + n;
}
async function main() {
  let c: S = { on: true };
  const a: O = { n: 1 };
  const b: O = { n: 2 };
  console.log(shown(c.on ? a : b, await off(c)));
}
// case: async_clears_what_a_choice_falls_back_from
// expect: [ 1, 1 ]
type H = { v: { xs: i64[] } | null };
async function clear(h: Mut<H>): Promise<i64> {
  h.v = null;
  return 1;
}
async function main() {
  let h: H = { v: { xs: [1] } };
  const d = { xs: [2] };
  console.log([...(h.v ?? d).xs, await clear(h)]);
}
// case: async_spreads_a_value_its_await_changes
// expect: first 2 changed
// expect: [ 'a', 'b', 'x1' ] 3
// expect: [ 'a', 'b', 'x1', 'x2', 'y' ]
// expect: [ 'k', 's2' ]
// expect: inner 7
// expect: 2
type O = { name: string; n: i64 };
class Store {
  o: O = { name: "first", n: 1 };
  other: O | null = null;
  inner: { o: O; xs: string[] } = { o: { name: "inner", n: 7 }, xs: ["k"] };
  xs: string[] = ["a", "b"];
  many: string[] | null = null;
  all: O[] = [{ name: "z", n: 0 }];
  count: i64 = 0;
  async change(this: Mut<this>): Promise<string> {
    this.count += 1;
    this.o = { name: "changed", n: 9 };
    this.xs.push("x" + String(this.count));
    this.all = [];
    return "s" + String(this.count);
  }
  async clear(this: Mut<this>): Promise<string> {
    this.inner.xs = [];
    this.inner.o.name = "gone";
    return await this.change();
  }
  async copied(this: Mut<this>): Promise<O> {
    return { ...this.o, n: (await this.change()).length as i64 };
  }
}
async function next(s: Mut<Store>): Promise<string> {
  await s.change();
  return "x" + String(s.count);
}
function counted(...all: O[]): i64 {
  return all.length as i64;
}
async function main() {
  let a = new Store();
  const o = await a.copied();
  console.log(o.name, o.n, a.o.name);
  let b = new Store();
  console.log([...b.xs, await next(b)], b.xs.length);
  console.log([...b.xs, await next(b), "y"]);
  let c = new Store();
  c.count = 1;
  console.log([...(c.many ?? c.inner.xs), await c.clear()]);
  let d = new Store();
  const e = { ...(d.other ?? d.inner.o), by: await d.clear() };
  console.log(e.name, e.n);
  let f = new Store();
  console.log(counted(...f.all, { name: await f.change(), n: 1 }));
}
// case: async_lends_a_copy_of_what_it_chose
// expect: first k
// expect: first k
// expect: 1 k
// expect: first k
// expect: second k
type O = { name: string };
class Store {
  o: O = { name: "first" };
  other: O | null = null;
  xs: O[] = [{ name: "x" }];
  many: O[] | null = null;
  n: i64 = 0;
  async change(this: Mut<this>): Promise<string> {
    this.o = { name: "changed" };
    this.other = null;
    this.xs = [];
    return "k";
  }
}
class Label {
  text: string;
  constructor(o: Ref<O>, by: string) {
    this.text = o.name + " " + by;
  }
}
function show(o: Ref<O>, by: string): void {
  console.log(o.name, by);
}
function size(xs: Ref<O[]>, by: string): void {
  console.log(xs.length, by);
}
async function main() {
  let a = new Store();
  show(a.other ?? a.o, await a.change());
  let b = new Store();
  show(
    match (b.n) {
      case 1 => b.xs[0],
      case _ => b.o,
    },
    await b.change(),
  );
  let c = new Store();
  size(c.many ?? c.xs, await c.change());
  let d = new Store();
  console.log(new Label(d.other ?? d.o, await d.change()).text);
  let e = new Store();
  e.other = { name: "second" };
  show(e.other ?? e.o, await e.change());
}
// case: async_reaches_into_what_it_chose
// expect: first k
// expect: [ 'a', 'k' ]
// expect: a 0
// expect: first k
// expect: first k
// expect: first, a, k
// expect: one k 0
type O = { name: string };
class Tag {
  o: O = { name: "first" };
  xs: string[] = ["a"];
  say(by: string): string {
    return this.o.name + " " + by;
  }
}
class Store {
  tag: Tag = new Tag();
  other: Tag | null = null;
  lent: shared<O> = shared({ name: "one" });
  spare: shared<O> | null = null;
  async change(this: Mut<this>): Promise<string> {
    this.tag.o.name = "changed";
    this.tag.xs = [];
    this.lent = shared({ name: "two" });
    return "k";
  }
}
function show(o: Ref<O>, by: string): void {
  console.log(o.name, by);
}
function shown(o: Ref<shared<O>>, by: string, n: i64): void {
  console.log(o.name, by, n);
}
async function main() {
  let a = new Store();
  console.log((a.other ?? a.tag).say(await a.change()));
  let b = new Store();
  console.log((b.other ?? b.tag).xs.concat([await b.change()]));
  let c = new Store();
  console.log(
    (c.other ?? c.tag).xs[(await c.change()).length - 1],
    c.tag.xs.length,
  );
  let d = new Store();
  show((d.other ?? d.tag).o, await d.change());
  let e = new Store();
  const on = e.other === null;
  console.log((on ? e.tag : new Tag()).say(await e.change()));
  let f = new Store();
  console.log(`${(f.other ?? f.tag).o.name}, ${f.tag.xs}, ${await f.change()}`);
  let g = new Store();
  shown(g.spare ?? g.lent, await g.change(), g.tag.xs.length as i64);
}
// case: async_falls_back_to_a_made_value
// expect: made k
// expect: kept k kept
// expect: [ 'm', 'k' ]
// expect: made
type O = { name: string };
type S = { o: O | null; xs: string[] | null };
function made(): O {
  return { name: "made" };
}
function taken(o: O, by: string): O {
  return o;
}
function letters(): string[] {
  return ["m"];
}
async function next(s: Mut<S>): Promise<string> {
  s.xs = null;
  return "k";
}
function show(o: Ref<O>, by: string): void {
  console.log(o.name, by);
}
async function main() {
  let s: S = { o: null, xs: null };
  show(s.o ?? made(), await next(s));
  s.o = { name: "kept" };
  show(s.o ?? made(), (await next(s)) + " " + (s.o?.name ?? "none"));
  console.log([...(s.xs ?? letters()), await next(s)]);
  let none: O | null = null;
  console.log(taken(none ?? made(), await next(s)).name);
}
// case: async_tests_through_a_reference_before_an_await
// expect: true 5
// expect: small 5
type Item = { n: i64 };
type Store = { items: Item[] };
async function clear(s: Mut<Store>): Promise<i64> {
  s.items = [];
  return 5;
}
function show(b: boolean, n: i64): void {
  console.log(b, n);
}
async function main() {
  let s: Store = { items: [{ n: 1 }] };
  const first: Ref<Item> = s.items[0];
  show(first.n === 1, await clear(s));
  let t: Store = { items: [{ n: 1 }] };
  const other: Ref<Item> = t.items[0];
  console.log(other.n > 1 ? "large" : "small", await clear(t));
}
// case: yield_lends_a_copy_of_what_it_chose
// expect: 1
// expect: first 2 changed
// expect: [ 'a', '3' ] 0
type O = { name: string };
class Store {
  o: O = { name: "first" };
  other: O | null = null;
  xs: string[] = ["a"];
}
function show(o: Ref<O>, n: i64, now: string): void {
  console.log(o.name, n, now);
}
function change(s: Mut<Store>, n: i64): i64 {
  s.o = { name: "changed" };
  s.xs = [];
  return n;
}
function* steps(): Generator<i64, void, i64> {
  let s = new Store();
  show(s.other ?? s.o, yield change(s, 1), s.o.name);
  let t = new Store();
  console.log([...t.xs, String(yield change(t, 2))], t.xs.length);
}
function main() {
  let it = steps();
  const at = it.next(0);
  if (at.done === false) console.log(at.value);
  it.next(2);
  it.next(3);
}
// case: async_chooses_a_lock_before_an_await
// error: 'h.held' is read before this pause, as JavaScript reads it, so it can't change or move until then
class Held {
  lock: Lock<i64> = new Lock(1);
}
type H = { held: Held; other: Held | null };
async function change(h: Mut<H>): Promise<i64> {
  h.held = new Held();
  return 1;
}
function shown(held: Ref<Held>, n: i64): i64 {
  return n;
}
async function main() {
  let h: H = { held: new Held(), other: null };
  console.log(shown(h.other ?? h.held, await change(h)));
}
// case: async_matches_a_value_before_an_await
// expect: 1 11
// expect: 47 27 [ 4, 7 ]
type S = { n: i64; k: "a" | "b" };
type O = { n: i64; xs: i64[] };
type H = { a: O | null; b: O; k: i64 };
async function inc(s: Mut<S>): Promise<i64> {
  s.n += 10;
  s.k = "b";
  return s.n;
}
async function look(h: Ref<H>): Promise<i64> {
  return h.k;
}
function shown(o: Ref<O>, n: i64): i64 {
  return o.n * 10 + n;
}
async function main() {
  let s: S = { n: 1, k: "a" };
  console.log(match (s.k) { case "a" => s.n, case "b" => -s.n }, await inc(s));
  const h: H = { a: { n: 4, xs: [4] }, b: { n: 2, xs: [2] }, k: 7 };
  const first = shown(h.a !== null ? h.a : h.b, await look(h));
  const second = shown(h.a === null ? h.b : h.b, await look(h));
  const all = [...(h.a ?? h.b).xs, await look(h)];
  console.log(first, second, all);
}
// case: async_tests_a_value_before_an_await
// expect: false 1 true
// expect: false true 1
// expect: false 1 true
// expect: true 1 false
// expect: true 1 [ 8 ]
class K {
  v: i64 = 1;
}
class J {
  w: i64 = 1;
}
type Z = {
  q: { k: i64 } | null;
  u: i64 | string;
  o?: i64;
  held: K | J;
  xs: i64[];
};
function made(): Z {
  return { q: { k: 1 }, u: 3, held: new K(), xs: [1] };
}
async function change(z: Mut<Z>): Promise<i64> {
  z.q = null;
  z.u = "s";
  z.o = 4;
  z.held = new J();
  z.xs = [8];
  return 1;
}
async function main() {
  let a = made();
  console.log(a.q === null, await change(a), a.q === null);
  let b = made();
  const isText = typeof b.u === "string";
  console.log(isText, typeof b.u === "number", await change(b));
  let d = made();
  console.log("o" in d, await change(d), "o" in d);
  let e = made();
  console.log(e.held instanceof K, await change(e), e.held instanceof K);
  let f = made();
  console.log(f.o === undefined, await change(f), f.xs);
}
// case: async_runs_a_getter_before_an_await
// expect: get
// expect: say
// expect: 6
class C {
  n: i64 = 5;
  get next(): i64 {
    console.log("get");
    return this.n;
  }
}
async function say(): Promise<i64> {
  console.log("say");
  return 1;
}
async function main() {
  const c = new C();
  console.log(c.next + (await say()));
}
// case: async_replaces_the_receiver_of_a_reading_method
// error: 'h.m' is read before this pause, as JavaScript reads it, so it can't change or move until then
type H = { m: Map<string, i64> };
async function reload(h: Mut<H>): Promise<string> {
  h.m = new Map([["a", 2]]);
  return "a";
}
async function main() {
  let h: H = { m: new Map([["a", 1]]) };
  console.log(h.m.get(await reload(h)));
}
// case: async_changes_a_place_as_it_is_after_an_await
// expect: b,x
// expect: 7 9
// expect: 9
// expect: i1,i3 i2 2
interface Sink {
  put(this: Mut<this>, s: string): void;
}
class Kept {
  all: string[] = [];
  put(this: Mut<this>, s: string): void {
    this.all.push(s);
  }
}
class Queue<S extends Sink> {
  out: S;
  items: string[] = [];
  sizes: Map<string, i64> = new Map();
  n: i64 = 0;
  constructor(out: S) {
    this.out = out;
  }
  async next(this: Mut<this>): Promise<string> {
    this.n += 1;
    return `i${this.n}`;
  }
  async count(this: Mut<this>): Promise<i64> {
    return this.items.length as i64;
  }
  async run(this: Mut<this>): Promise<void> {
    this.items.push(await this.next());
    this.out.put(await this.next());
    this.items.push(await this.next());
    this.sizes.set("n", await this.count());
  }
}
type H = { items: string[]; xs: i64[] };
async function reload(h: Mut<H>): Promise<string> {
  h.items = ["b"];
  return "x";
}
async function replace(h: Mut<H>): Promise<i64> {
  h.xs = [9, 9];
  return 0;
}
async function main() {
  let h: H = { items: ["a"], xs: [1] };
  h.items.push(await reload(h));
  console.log(h.items.join(","));
  h.xs[0] = (await replace(h)) + 7;
  console.log(h.xs[0], h.xs[1]);
  h.xs = [1];
  console.log(h.xs[(await replace(h)) as usize]);
  let q = new Queue(new Kept());
  await q.run();
  console.log(q.items.join(","), q.out.all.join(","), q.sizes.get("n") ?? 0);
}
// case: async_for_over_what_an_rc_holds
// expect: alpha!alpha!alpha!alpha!alpha!alpha! beta!beta!beta!beta!beta!beta!beta!
// expect: gamma!gamma!gamma!gamma!gamma!gamma! 1
// expect: delta!delta!delta!delta!delta!delta!
// expect: alpha!alpha!alpha!alpha!alpha!alpha! beta!beta!beta!beta!beta!beta!beta!
type Held = { xs: string[]; m: Map<string, i64>; s: Set<string>; inner: { xs: string[] } };

function held(): Held {
  const xs = ["alpha!".repeat(6), "beta!".repeat(7)];
  return {
    xs: xs.clone(),
    m: new Map([["gamma!".repeat(6), 1]]),
    s: new Set(["delta!".repeat(6)]),
    inner: { xs },
  };
}

async function change(r: Rc<Held>): Promise<void> {
  await yieldNow();
  const other = "other!".repeat(6);
  r.update((h) => {
    h.xs = [other, other];
    h.m = new Map([[other, 2]]);
    h.s = new Set([other]);
    h.inner = { xs: [other, other] };
  });
}

async function walk(r: Rc<Held>): Promise<void> {
  let seen: string[] = [];
  for (const x of r.xs) seen.push(x);
  console.log(seen.join(" "));
  // Each loop goes over what the field held as it began, whatever changes it at an await.
  for (const [k, n] of r.m) {
    await change(r.clone());
    console.log(k, n);
  }
  const again = new Rc<Held>(held());
  for (const x of again.s) {
    await change(again.clone());
    console.log(x);
  }
  const last = new Rc<Held>(held());
  seen = [];
  for (const x of last.inner.xs) {
    await change(last.clone());
    seen.push(x);
  }
  console.log(seen.join(" "));
}

async function main(): Promise<void> {
  await walk(new Rc<Held>(held()));
}

// case: narrowed_reference_lent_across_pause
// What `as` reads through a reference is lent where that points, not from a stack a pause leaves.
// mode: release
// expect: 3.5
// expect: 4.5
// expect: 3.5 3.5
// expect: 2.5
function noise(n: i64): i64 {
  return n === 0 ? 0 : noise(n - 1) + 1;
}
function give<T>(n: Ref<T>): Ref<T> {
  return n;
}
async function plus(n: Ref<f64>): Promise<f64> {
  noise(60);
  await sleep(1);
  noise(60);
  return n + 1;
}
async function lend(x: Ref<f64 | string>): Promise<void> {
  if (typeof x === "number") console.log(await plus(x as f64));
}
async function main(): Promise<void> {
  const a: f64 | string = 2.5;
  const b: f64 | string = 3.5;
  await lend(a);
  await lend(b);
  const x: Ref<f64 | string> = a;
  if (typeof x !== "number") return;
  const both = await Promise.all([plus(x as f64), plus(give(x as f64))]);
  console.log(both[0], both[1]);
  const kept: Ref<f64> = x as f64;
  await sleep(1);
  noise(60);
  console.log(kept);
}

// case: returned_reference_converted_across_pause
// A reference a call hands back, lent as another type, is converted into a copy the frame keeps.
// mode: release
// expect: 2 2 3
// expect: 2
// expect: 2 2
// expect: x!
// expect: y!
// expect: 5
// expect: 5
function noise(n: i64): i64 {
  return n === 0 ? 0 : noise(n - 1) + 1;
}
function give<T>(n: Ref<T>): Ref<T> {
  return n;
}
class Same {
  k: i64 = 0;
  same<L extends Lifetime>(n: Ref<i64, L>): Ref<i64, L> {
    return n;
  }
}
class Holder<L extends Lifetime> {
  constructor(public r: Ref<i64, L>) {}
  get held(): Ref<i64, L> {
    return this.r;
  }
}
async function text(n: Ref<i64 | string>): Promise<string> {
  noise(60);
  await sleep(1);
  noise(60);
  return typeof n === "string" ? n : String(n);
}
async function shout(n: Ref<string>): Promise<string> {
  noise(60);
  await sleep(1);
  noise(60);
  return n + "!";
}
async function* twice(n: Ref<i64 | string>): AsyncGenerator<string> {
  yield typeof n === "string" ? n : String(n);
  await sleep(1);
  noise(60);
  yield typeof n === "string" ? n : String(n);
}
async function lend(x: Ref<i64>, y: Ref<i64>, first: boolean): Promise<void> {
  const same = new Same();
  const got = await text(same.same(x));
  console.log(got, await text(new Holder(x).held), await text(give(give(y))));
  console.log(await text(first ? give(x) : give(y)));
  const both = await Promise.all([text(give(x)), text(x |> give(%))]);
  console.log(both[0], both[1]);
}
async function main(): Promise<void> {
  const a: i64 = 2;
  const b: i64 = 3;
  await lend(a, b, true);
  const xs: ("x" | "y" | f64)[] = ["x", "y"];
  for (const x of xs)
    if (typeof x === "string") console.log(await shout(give(x!)));
  const c: i64 = 5;
  const r: Ref<i64> = c;
  for await (const s of twice(give(r))) {
    noise(60);
    console.log(s);
  }
}

// case: returned_reference_converted_kept_in_variable
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below
function give<T>(n: Ref<T>): Ref<T> {
  return n;
}
async function main(): Promise<void> {
  const a: i64 = 2;
  const x: Ref<i64> = a;
  const r: Ref<i64 | string> = give(x);
  await sleep(1);
  console.log(r);
}

// case: unwrapped_reference_converted_across_pause
// A reference found under `!`, `satisfies` or a choice is converted into a copy the frame keeps too.
// mode: release
// expect: b b
// expect: 3
// expect: b
// expect: b b
// expect: b
// expect: b
// expect: b
class Row {
  xs: string[] = ["b"];
  n: i64 = 3;
  find(this: Ref<this>, i: usize): Ref<string> | null {
    return i < this.xs.length ? this.xs[i] : null;
  }
  get count(): Ref<i64> | null {
    return this.n > 0 ? this.n : null;
  }
  first(this: Ref<this>): Ref<string> {
    return this.xs[0];
  }
}
function noise(n: i64): i64 {
  return n === 0 ? 0 : noise(n - 1) + 1;
}
async function show(s: Ref<string | null>): Promise<string> {
  noise(60);
  await sleep(1);
  noise(60);
  return s ?? "nil";
}
async function num(n: Ref<i64 | null>): Promise<string> {
  await sleep(1);
  noise(60);
  return n === null ? "nil" : String(n);
}
function* twice(s: Ref<string | null>): Generator<string> {
  yield s ?? "nil";
}
async function main(): Promise<void> {
  const r = new Row();
  const yes = noise(1) === 1;
  const found = await show(r.find(0)!);
  console.log(found, await show(r.first() satisfies Ref<string>));
  console.log(await num(r.count!));
  console.log(await show((yes ? r.find(0) : null)!));
  const both = await Promise.all([show(r.find(0)!), show(r.first())]);
  console.log(both[0], both[1]);
  console.log(await show(unsafe { r.first() }));
  console.log(await show(yes ? unsafe { r.first() } : r.first()));
  for (const s of twice(r.find(0)!)) {
    await sleep(1);
    console.log(s);
  }
}

// case: optional_chain_reference_lent_across_pause
// A reference read through `?.` and lent as it is needs no copy.
// mode: release
// expect: b none
class Holder<A extends Lifetime> {
  constructor(public name: Ref<string, A>) {}
}
async function show(s: Ref<string> | undefined): Promise<string> {
  await sleep(1);
  return s === undefined ? "none" : s.clone();
}
async function main(): Promise<void> {
  const name = "b" + "";
  const some: Holder | null = name.length > 0 ? new Holder(name) : null;
  const none: Holder | null = name.length > 9 ? new Holder(name) : null;
  const shown = await show(some?.name);
  console.log(shown, await show(none?.name));
}

// case: async_for_await_in_try_finally
// error: 'for await' loops in a 'try' with a 'finally' are not supported yet
async function* nums(): AsyncGenerator<i64> {
  await yieldNow();
  yield 1;
}

async function main(): Promise<void> {
  try {
    for await (const n of nums()) console.log("got", n);
  } finally {
    console.log("cleaned up");
  }
}

// case: async_await_solely_in_finally
// error: 'await' statements in a 'finally' are not supported yet
async function after(n: i64): Promise<i64> {
  await yieldNow();
  return n;
}

async function main(): Promise<void> {
  try {
    console.log("try body");
  } finally {
    const v = await after(7);
    console.log("finally awaited", v);
  }
}
