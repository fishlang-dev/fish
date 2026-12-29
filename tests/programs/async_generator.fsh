// case: async_generator_next
async function* ticks(n: i64): AsyncGenerator<i64> {
  console.log("started");
  for (let i = 0; i < n; i++) {
    await sleep(2);
    yield i * 10;
  }
}

async function main() {
  let g = ticks(2);
  console.log("made");
  const a = await g.next();
  if (a.done === false) console.log("got", a.value);
  const b = await g.next();
  if (b.done === false) console.log("got", b.value);
  const c = await g.next();
  const d = await g.next();
  console.log(c.done, d.done);
}
// expect: made
// expect: started
// expect: got 0
// expect: got 10
// expect: true true

// case: async_generator_lazy
async function* loud(): AsyncGenerator<string> {
  console.log("body runs");
  yield "x";
}

async function main() {
  let g = loud();
  await sleep(2);
  console.log("not yet");
  const r = await g.next();
  if (r.done === false) console.log(r.value);
  let unused = loud();
}
// expect: not yet
// expect: body runs
// expect: x

// case: async_generator_method
class Feed {
  items: string[];
  constructor(items: string[]) { this.items = items; }
  async *each(): AsyncGenerator<string> {
    for (const s of this.items) {
      await sleep(1);
      yield s + "?";
    }
  }
}

async function main() {
  const f = new Feed(["a" + 1, "b"]);
  let g = f.each();
  const r = await g.next();
  if (r.done === false) console.log(r.value);
  const q = await g.next();
  if (q.done === false) console.log(q.value);
  const z = await g.next();
  console.log(z.done);
}
// expect: a1?
// expect: b?
// expect: true

// case: async_generator_method_borrows
// error: cannot move 'f' while 'g' borrows 'f' and is used later
class Feed {
  items: string[];
  constructor(items: string[]) { this.items = items; }
  async *each(): AsyncGenerator<string> {
    for (const s of this.items) yield s;
  }
}

async function main() {
  const f = new Feed(["a"]);
  let g = f.each();
  const moved = f;
  const r = await g.next();
}

// case: async_generator_generic
async function* repeat<T>(x: T, n: i64): AsyncGenerator<T> {
  for (let i = 0; i < n; i++) {
    await yieldNow();
    yield x.clone();
  }
}

async function main() {
  let a = repeat("hi" + 1, 2);
  const x = await a.next();
  if (x.done === false) console.log(x.value);
  let b = repeat(7, 1);
  const y = await b.next();
  if (y.done === false) console.log(y.value);
}
// expect: hi1
// expect: 7

// case: async_generator_borrow_across_await
async function* lengths(words: Ref<string[]>): AsyncGenerator<i64> {
  for (const w of words) {
    const local = w + "!";
    const r: Ref<string> = local;
    await sleep(1);
    const n = r.length as i64;
    yield n;
  }
}

async function main() {
  const ws = ["ab", "cde"];
  let g = lengths(ws);
  const p = await g.next();
  if (p.done === false) console.log(p.value);
  const q = await g.next();
  if (q.done === false) console.log(q.value);
}
// expect: 3
// expect: 4

// case: async_generator_reference_at_yield
// error: a reference into 'local' is still in use at this 'yield'
async function* one(): AsyncGenerator<i64> {
  const local = "x" + 1;
  const r: Ref<string> = local;
  await sleep(1);
  yield 1;
  console.log(r);
}

async function main() {
  let g = one();
  const a = await g.next();
}

// case: async_generator_spawned
async function* plain(n: i64): AsyncGenerator<i64> {
  await sleep(1);
  yield n;
}

async function drain(g: AsyncGenerator<i64>): Promise<i64> {
  let held = g;
  const r = await held.next();
  if (r.done === false) return r.value;
  return -1;
}

async function main() {
  const v = await spawn(drain(plain(5)));
  console.log(v);
}
// expect: 5

// case: async_generator_spawn_not_send
// error: 'spawn' runs this Promise on another thread, so it must own everything it uses; it holds a 'Cell<i64>'
async function* counted(c: Cell<i64>): AsyncGenerator<i64> {
  await sleep(1);
  yield c.get();
}

async function drain(g: AsyncGenerator<i64>): Promise<i64> {
  let held = g;
  const r = await held.next();
  if (r.done === false) return r.value;
  return -1;
}

async function main() {
  const h = spawn(drain(counted(new Cell(1))));
  const w = await h;
}

// case: async_generator_cancelled
async function* slow(): AsyncGenerator<string> {
  const held = "kept" + 1;
  await sleep(500);
  yield held;
}

async function first(): Promise<string> {
  let g = slow();
  const r = await g.next();
  if (r.done === false) return r.value;
  return "none";
}

async function quick(): Promise<string> {
  await sleep(5);
  return "quick";
}

async function main() {
  const w = await Promise.race([first(), quick()]);
  console.log(w);
}
// expect: quick

// case: async_generator_next_not_awaited
// error: an async generator's 'next()' is awaited where it is called, as in 'await g.next()'
async function* one(): AsyncGenerator<i64> { yield 1; }

async function main() {
  let g = one();
  const p = g.next();
}

// case: async_generator_wrong_return_type
// error: an async generator function's return type is 'AsyncGenerator<T>'
async function* one(): Promise<i64> { yield 1; }

async function main() {}

// case: async_generator_throws
async function* fetchAll(urls: string[]): AsyncGenerator<string> throws string {
  for (const u of urls) {
    await sleep(1);
    if (u === "down") throw "unreachable host: " + u;
    yield "page " + u;
  }
}

class Feed {
  items: string[];
  constructor(items: string[]) { this.items = items; }
  async *each(): AsyncGenerator<string> throws string {
    for (const s of this.items) {
      await sleep(1);
      if (s === "") throw "empty item";
      yield s + "!";
    }
  }
}

async function main() {
  let g = fetchAll(["a", "down", "b"]);
  try {
    const r = await g.next();
    if (r.done === false) console.log(r.value);
    await g.next();
    console.log("unreachable");
  } catch (e) {
    console.log("caught", e);
  }
  try {
    const after = await g.next();
    console.log("after", after.done);
  } catch (e) {
    console.log("not again", e);
  }
  try {
    for await (const p of fetchAll(["x", "down"])) console.log(p);
  } catch (e) {
    console.log("loop caught", e);
  }
  const f = new Feed(["q" + 1, ""]);
  try {
    for await (const s of f.each()) console.log(s);
  } catch (e) {
    console.log("method caught", e);
  }
}
// expect: page a
// expect: caught unreachable host: down
// expect: after true
// expect: page x
// expect: loop caught unreachable host: down
// expect: q1!
// expect: method caught empty item

// case: async_generator_throws_undeclared
async function* one(): AsyncGenerator<i64> throws string { yield 1; }

async function main() {
  let g = one();
  await g.next();
}
// error: 'main' must declare 'throws string' after its return type since this Promise can throw 'string'

// case: async_generator_throws_dyn
async function* one(): AsyncGenerator<i64> throws string { yield 1; }

async function main() {
  let d: Dyn<AsyncGenerator<i64>> = one();
}
// error: type 'AsyncGenerator<i64> throws string' is not assignable to type 'Dyn<AsyncGenerator<i64>>': its 'next' throws 'string', which 'AsyncGenerator<i64>' doesn't

// case: for_await_generator
async function* ticks(n: i64): AsyncGenerator<string> {
  for (let i = 0; i < n; i++) {
    await sleep(1);
    yield "t" + i;
  }
}

async function* doubled(n: i64): AsyncGenerator<i64> {
  for await (const t of ticks(n)) yield t.length as i64 * 2;
}

async function main() {
  for await (const t of ticks(3)) console.log(t);
  let g = ticks(2);
  for await (const t of g) console.log("held", t);
  for await (const d of doubled(2)) console.log(d);
}
// expect: t0
// expect: t1
// expect: t2
// expect: held t0
// expect: held t1
// expect: 4
// expect: 4

// case: for_await_break_return_drop
async function* words(prefix: string): AsyncGenerator<string> {
  // Held across every yield, so a generator dropped early still has it to drop.
  const kept = [prefix, "kept"];
  for (let i = 0; i < 5; i++) {
    await yieldNow();
    yield prefix + i;
  }
  console.log(kept.join("-"));
}

async function find(): Promise<string> {
  for await (const w of words("r")) {
    if (w === "r1") return w;
  }
  return "none";
}

async function main() {
  for await (const w of words("b")) {
    if (w === "b2") break;
    console.log(w);
  }
  const found = await find();
  console.log(found);
  for await (const w of words("all")) {
    if (w === "all1") continue;
    console.log(w);
  }
}
// expect: b0
// expect: b1
// expect: r1
// expect: all0
// expect: all2
// expect: all3
// expect: all4
// expect: all-kept

// case: for_await_borrowed_generator
async function* nums(): AsyncGenerator<i64> {
  yield 1;
  yield 2;
  yield 3;
}

async function upTo(g: Mut<AsyncGenerator<i64>>, last: i64) {
  for await (const x of g) {
    console.log(x);
    if (x === last) break;
  }
}

async function main() {
  let g = nums();
  await upTo(g, 2);
  const r = await g.next();
  if (r.done === false) console.log("left", r.value);
}
// expect: 1
// expect: 2
// expect: left 3

// case: for_await_shared_generator
// error: a 'for await' loop advances its generator, so it needs a 'Mut' reference to it, not a 'Ref'
async function each(g: Ref<AsyncGenerator<i64>>) {
  for await (const x of g) console.log(x);
}

async function main() {}

// case: for_await_channel
async function main() {
  const ch = new Channel<string>(2);
  const tx = ch.clone();
  const h = spawn(async () => {
    for (let i = 0; i < 4; i++) await tx.send("m" + i);
    tx.close();
  });
  for await (const m of ch) console.log(m);
  await h;
  console.log("closed");
}
// expect: m0
// expect: m1
// expect: m2
// expect: m3
// expect: closed

// case: for_await_channel_reference
async function total(ch: Ref<Channel<i64>>): Promise<i64> {
  let sum = 0;
  for await (const v of ch) sum += v;
  return sum;
}

async function main() {
  const ch = new Channel<i64>(4);
  await ch.send(5);
  await ch.send(6);
  ch.close();
  const t = await total(ch);
  console.log(t);
}
// expect: 11

// case: for_await_array
// error: 'for await' loops over an async generator, a class with a '[Symbol.asyncIterator]' method, a Channel or a ReadableStream, not 'i64[]'
async function main() {
  const xs = [1, 2];
  for await (const x of xs) console.log(x);
}

// case: for_await_outside_async
// error: 'for await' can only be used inside an 'async' function
async function* one(): AsyncGenerator<i64> { yield 1; }

function main() {
  for await (const x of one()) console.log(x);
}

// case: for_of_async_generator
// error: an async generator's values are awaited, so loop over it with 'for await'
async function* one(): AsyncGenerator<i64> { yield 1; }

async function main() {
  for (const x of one()) console.log(x);
}

// case: async_generator_cancelled_sleep_resumes
// The runner bounds every program, so a generator that never wakes fails as a timeout.
async function* slow(): AsyncGenerator<string> {
  const held = "kept" + 1;
  for (let i = 0; i < 3; i++) {
    await sleep(200);
    yield held + i;
  }
}

async function take(g: Mut<AsyncGenerator<string>>): Promise<string> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return "none";
}

async function quick(): Promise<string> {
  await sleep(5);
  return "quick";
}

async function main() {
  let g = slow();
  const w = await Promise.race([take(g), quick()]);
  console.log(w);
  const r = await g.next();
  if (r.done === false) console.log("after", r.value);
  const s = await g.next();
  if (s.done === false) console.log("after", s.value);
}
// expect: quick
// expect: after kept10
// expect: after kept11

// case: async_generator_cancelled_loop_resumes
async function* ticks(): AsyncGenerator<i64> {
  for (let i = 0; i < 3; i++) {
    await yieldNow();
    await sleep(200);
    yield i;
  }
}

async function take(g: Mut<AsyncGenerator<i64>>): Promise<i64> {
  for await (const x of g) return x;
  return -1;
}

async function soon(): Promise<i64> {
  await sleep(5);
  return 99;
}

async function main() {
  let g = ticks();
  const w = await Promise.race([take(g), soon()]);
  console.log(w);
  const v = await take(g);
  console.log(v);
}
// expect: 99
// expect: 0

// case: async_generator_cancelled_inner_resumes
async function nap(ms: i64): Promise<string> {
  const note = "slept" + ms;
  await sleep(ms);
  return note;
}

async function* naps(): AsyncGenerator<string> {
  for (let i = 0; i < 2; i++) {
    const n = await nap(200);
    yield n + "-" + i;
  }
}

async function take(g: Mut<AsyncGenerator<string>>): Promise<string> {
  const r = await g.next();
  if (r.done === false) return r.value;
  return "none";
}

async function quick(): Promise<string> {
  await sleep(5);
  return "quick";
}

async function main() {
  let g = naps();
  const w = await Promise.race([take(g), quick()]);
  console.log(w);
  const r = await g.next();
  if (r.done === false) console.log("after", r.value);
  for await (const v of g) console.log("rest", v);
}
// expect: quick
// expect: after slept200-0
// expect: rest slept200-1

// case: async_generator_dyn
async function* letters(): AsyncGenerator<string> {
  const held = "a" + 1;
  yield held;
  await sleep(1);
  yield "b" + 2;
}

async function* counted(n: i64): AsyncGenerator<string> {
  for (let i = 0; i < n; i++) {
    await sleep(1);
    yield "n" + i;
  }
}

class Feed {
  name: string;
  source: Dyn<AsyncGenerator<string>>;
  later: Dyn<AsyncGenerator<string>> | null = null;
  constructor(name: string, source: Dyn<AsyncGenerator<string>>) {
    this.name = name;
    this.source = source;
  }
}

async function main() {
  let d: Dyn<AsyncGenerator<string>> = letters();
  const r = await d.next();
  if (r.done === false) console.log("next", r.value);
  for await (const x of d) console.log("loop", x);
  let f = new Feed("f", counted(3));
  const boxed: Dyn<AsyncGenerator<string>> = letters();
  f.later = boxed;
  const q = await f.source.next();
  if (q.done === false) console.log("field", q.value);
  for await (const x of f.source) console.log("field loop", x);
  const later = f.later;
  if (later !== null) {
    let l = later;
    for await (const x of l) console.log("option", x);
  }
}
// expect: next a1
// expect: loop b2
// expect: field n0
// expect: field loop n1
// expect: field loop n2
// expect: option a1
// expect: option b2

// case: async_generator_dyn_dropped
// A box dropped mid-stream drops its generator where it is paused, with what it holds.
async function* endless(count: shared<{ n: Atomic<i64> }>): AsyncGenerator<string> {
  const held = "kept" + 1;
  while (true) {
    count.n.add(1);
    await sleep(1);
    yield held + count.n.load();
  }
}

async function firstTwo(d: Dyn<AsyncGenerator<string>>): Promise<void> {
  let g = d;
  let seen = 0;
  for await (const x of g) {
    console.log(x);
    seen++;
    if (seen === 2) break;
  }
}

async function main() {
  const count = shared({ n: new Atomic(0) });
  await firstTwo(endless(count.clone()));
  let d: Dyn<AsyncGenerator<string>> = endless(count.clone());
  const r = await d.next();
  if (r.done === false) console.log(r.value);
  d = endless(count.clone());
  console.log(count.n.load());
}
// expect: kept11
// expect: kept12
// expect: kept13
// expect: 3

// case: async_generator_dyn_not_send
// error: a 'Dyn<AsyncGenerator<i64>>' may cross to another thread, so it can't hold a 'Cell<i64>'
async function* local(c: Cell<i64>): AsyncGenerator<i64> {
  await sleep(1);
  yield c.get();
}

async function main() {
  const d: Dyn<AsyncGenerator<i64>> = local(new Cell(1));
}

// case: dyn_promise_refused
// error: 'Dyn' takes the interface its values implement
async function one(): Promise<i64> { return 1; }
async function main() {
  const d: Dyn<Promise<i64>> = one();
}

// case: async_generator_send
async function* accumulate(): AsyncGenerator<i64, void, i64> {
  let total = 0;
  while (true) {
    await sleep(1);
    const n = yield total;
    total += n;
  }
}

async function* echo(): AsyncGenerator<string, void, string> {
  let seen = "start";
  while (true) {
    const got = yield seen + "!";
    await yieldNow();
    seen = got;
    yield "dropped " + seen;
  }
}

async function drive<G extends AsyncGenerator<i64, void, i64>>(g: Mut<G>, values: i64[]): Promise<i64> {
  let last = 0;
  for (const v of values) {
    const r = await g.next(v);
    if (r.done === false) last = r.value;
  }
  return last;
}

async function main() {
  let g = accumulate();
  await g.next(100);
  const a = await g.next(5);
  if (a.done === false) console.log(a.value);
  const b = await g.next(7);
  if (b.done === false) console.log(b.value);
  let e = echo();
  const first = await e.next("never seen" + 1);
  if (first.done === false) console.log(first.value);
  const second = await e.next("hi" + 2);
  if (second.done === false) console.log(second.value);
  const third = await e.next("not taken" + 3);
  if (third.done === false) console.log(third.value);
  let h = accumulate();
  console.log(await drive(h, [0, 1, 2, 3]));
}
// expect: 5
// expect: 12
// expect: start!
// expect: dropped hi2
// expect: hi2!
// expect: 6

// case: async_generator_send_finishes
async function* takes(): AsyncGenerator<string, void, string> {
  const x = yield "a";
  await sleep(1);
  console.log("got", x);
}

async function main() {
  let a = takes();
  await a.next();
  console.log((await a.next("hi" + 1)).done);
  console.log((await a.next("late" + 1)).done);
}
// expect: got hi1
// expect: true
// expect: true

// case: async_generator_send_missing
async function* g(): AsyncGenerator<i64, void, i64> {
  const n = yield 1;
  yield n;
}

async function main() {
  let it = g();
  await it.next();
  await it.next();
}
// panic: generator resumed without a value

// case: async_generator_send_wrong_type
async function* g(): AsyncGenerator<i64, void, i64> {
  const n = yield 1;
}

async function main() {
  let it = g();
  await it.next("no");
}
// error: is not assignable to

// case: async_generator_send_undeclared
async function* g(): AsyncGenerator<i64> {
  yield 1;
}

async function main() {
  let it = g();
  await it.next(5);
}
// error: this generator takes nothing through 'next'

// case: async_generator_send_dyn
async function* g(): AsyncGenerator<i64, void, i64> {
  const n = yield 1;
}

async function main() {
  let d: Dyn<AsyncGenerator<i64, void, i64>> = g();
  await d.next(5);
}
// error: values sent through a 'Dyn' async generator's 'next' are not supported yet

// case: async_generator_method_temporary_receiver
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  async *each(): AsyncGenerator<string> { for (const s of this.items) yield s; }
}
async function main() {
  for await (const s of new Bag("a" + 1).each()) console.log(s);
}
// error: 7:25: error[E0204]: 'for...of' would keep borrowing this temporary

// case: async_generator_dyn_in_generic_class_named_by_a_field
// expect: 2
// A generic class holding a Dyn of its type parameter's async generator, first named by another
// class's field, binds the parameter in what its methods write, as it does named anywhere else.
class Source<T> {
  gens: Lock<Dyn<AsyncGenerator<T>>[]>;
  constructor() {
    const none: Dyn<AsyncGenerator<T>>[] = [];
    this.gens = new Lock(none);
  }
  add(g: AsyncGenerator<T>) {
    this.gens.update((gs) => gs.push(g));
  }
  count(): usize {
    return this.gens.update((gs) => gs.length);
  }
}

class Holder {
  sources: Source<u8[]>[] = [];
}

async function* one(): AsyncGenerator<u8[]> {
  yield [1];
}

function main() {
  const _h = new Holder();
  let s = new Source<u8[]>();
  s.add(one());
  s.add(one());
  console.log(s.count());
}

// case: async_generator_dyn_next_in_generic_function
// expect: 7
// expect: done
// A generic function awaiting next() on a Dyn of its type parameter's async generator gets the
// instance's element, not the definition's placeholder.
class Held<T> {
  gens: Lock<Dyn<AsyncGenerator<T>>[]>;
  constructor(g: AsyncGenerator<T>) {
    let all: Dyn<AsyncGenerator<T>>[] = [];
    all.push(g);
    this.gens = new Lock(all);
  }
}

async function nextOf<T>(h: Ref<Held<T>>): Promise<T | null> {
  const taken = h.gens.update((s) => s.pop());
  if (taken === null) return null;
  let g = taken;
  const step = await g.next();
  h.gens.update((s) => s.push(g));
  if (step.done === false) return step.value;
  return null;
}

async function* seven(): AsyncGenerator<i64> {
  yield 7;
}

async function main() {
  const h = new Held<i64>(seven());
  const a = await nextOf<i64>(h);
  console.log(a);
  const b = await nextOf<i64>(h);
  if (b === null) console.log("done");
}

// case: async_generator_for_await_in_a_generic_class
// expect: qr
// expect: 1
class Src<V> { items: V[] = []; async *each(): AsyncGenerator<V> { for (const x of this.items) yield x.clone(); } }
class Sink<V> { src: Src<V> = new Src<V>();
  async collect(): Promise<V[]> { let out: V[] = []; for await (const x of this.src.each()) out.push(x); return out; } }
async function main() { let s = new Sink<string>(); s.src.items.push("q"); s.src.items.push("r"); const r = await s.collect(); console.log(r.join(""));
  let t = new Sink<i64>(); t.src.items.push(9); const u = await t.collect(); console.log(u.length); }

// case: async_generator_for_await_over_own_method_in_a_generic_class
// expect: q
class Src<V> { items: V[] = []; async *each(): AsyncGenerator<V> { for (const x of this.items) yield x.clone(); }
  async collect(): Promise<V[]> { let out: V[] = []; for await (const x of this.each()) out.push(x); return out; } }
async function main() { let s = new Src<string>(); s.items.push("q"); const r = await s.collect(); console.log(r.join("")); }

// case: async_generator_for_await_in_a_generic_function
// expect: 1
class Src<V> { items: V[] = []; async *each(): AsyncGenerator<V> { for (const x of this.items) yield x.clone(); } }
async function collect<V>(s: Ref<Src<V>>): Promise<i64> { let n = 0; for await (const x of s.each()) n++; return n; }
async function main() { let s = new Src<string>(); s.items.push("q"); const n = await collect(s); console.log(n); }

// case: for_await_channel_reference_from_a_call
// expect: pick
// expect: 11
// A 'for await' over a call giving a Channel's reference makes the call once.
function pick(ch: Ref<Channel<i64>>): Ref<Channel<i64>> {
  console.log("pick");
  return ch;
}
async function total(ch: Ref<Channel<i64>>): Promise<i64> {
  let sum = 0;
  for await (const v of pick(ch)) sum += v;
  return sum;
}
async function main() {
  const ch = new Channel<i64>(4);
  await ch.send(5);
  await ch.send(6);
  ch.close();
  const t = await total(ch);
  console.log(t);
}

// case: async_generator_ended_by_a_panic
// expect: 1
// expect: caught index out of bounds: the len is 1 but the index is 3
// expect: done
// A generator held where a panic doesn't drop it is finished by one of its own.
type Held = shared<{ all: Lock<Dyn<AsyncGenerator<i64>>[]> }>;
async function* counts(): AsyncGenerator<i64> {
  const name = "own" + "ed";
  yield 1;
  await yieldNow();
  const xs: i64[] = [1];
  let i: usize = 3;
  yield xs[i] + (name.length as i64);
}

class Back {
  source: Dyn<AsyncGenerator<i64>>[];
  held: Held;
  constructor(source: Dyn<AsyncGenerator<i64>>, held: Held) {
    this.source = [source];
    this.held = held;
  }
  [Symbol.dispose](this: Mut<this>) {
    const source = this.source.pop();
    if (source !== null) this.held.all.update((x) => x.push(source));
  }
}

async function read(held: Held): Promise<string> {
  const source = held.all.update((x) => x.pop())!;
  using taken = new Back(source, held.clone());
  const step = await taken.source[0].next();
  return step.done === true ? "done" : String(step.value);
}

async function main() {
  const source: Dyn<AsyncGenerator<i64>> = counts();
  const held: Held = shared({ all: new Lock([source]) });
  console.log(await read(held.clone()));
  try {
    console.log(await spawn(read(held.clone())).join());
  } catch (e) {
    console.log("caught", e.message);
  }
  console.log(await read(held.clone()));
}

// case: async_generator_yields_closures
async function* s(): AsyncGenerator<() => string> {
  const a = "a" + 1;
  yield () => a;
  await sleep(1);
  yield () => "b";
}
async function main() {
  let kept: (() => string)[] = [];
  for await (const f of s()) {
    console.log(f(), f());
    kept.push(f);
  }
  for (const f of kept) console.log(f());
}
// expect: a1 a1
// expect: b b
// expect: a1
// expect: b

// case: async_generator_and_generator_nested
async function* slow(at: string): AsyncGenerator<string> {
  yield at + 1;
  await sleep(1);
  yield at + 2;
}
function* fast(at: string): Generator<string> {
  yield at + 1;
}
function* syncOfAsync(): Generator<AsyncGenerator<string>> {
  yield slow("a");
}
async function* asyncOfSync(): AsyncGenerator<Generator<string>> {
  yield fast("b");
  await sleep(1);
  yield fast("c");
}
async function* asyncOfAsync(): AsyncGenerator<AsyncGenerator<string>> {
  yield slow("d");
  yield slow("e");
}
async function main(): Promise<void> {
  for (const g of syncOfAsync()) for await (const w of g) console.log(w);
  for await (const g of asyncOfSync()) for (const w of g) console.log(w);
  for await (const g of asyncOfAsync()) {
    for await (const w of g) {
      console.log(w);
      break;
    }
  }
}
// expect: a1
// expect: a2
// expect: b1
// expect: c1
// expect: d1
// expect: e1

// case: async_generator_yields_generators_in_generic_class
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  async *one(): AsyncGenerator<T> {
    await sleep(1);
    yield this.v.clone();
  }
  static async *of<U>(u: U): AsyncGenerator<U> {
    yield u;
  }
  *all(): Generator<AsyncGenerator<T>> {
    yield this.one();
    yield this.one();
  }
  async *copies(): AsyncGenerator<AsyncGenerator<T>> {
    yield Box.of(this.v.clone());
  }
  async get(): Promise<T> {
    return this.v.clone();
  }
  *gets() {
    yield this.get();
  }
}
async function main(): Promise<void> {
  const s = new Box("s" + 1);
  const n = new Box(2);
  for (const g of n.all()) for await (const x of g) console.log(x);
  for (const g of s.all()) for await (const x of g) console.log(x);
  for await (const g of s.copies()) for await (const x of g) console.log(x);
  for (const p of n.gets()) console.log(await p);
}
// expect: 2
// expect: 2
// expect: s1
// expect: s1
// expect: s1
// expect: 2

// case: async_generator_void_parameters
// expect: a
// expect: b
// expect: a
// expect: true
// expect: none
// expect: sent
async function* lines(): AsyncGenerator<string, void, void> {
  yield "a";
  await sleep(1);
  yield "b";
}
class Feed<N> {
  async *first(): AsyncGenerator<string, void, N> {
    yield "a";
  }
}
async function* asks(): AsyncGenerator<i64, void, string | undefined> {
  for (let i: i64 = 0; i < 2; i++) {
    const got = yield i;
    console.log(got ?? "none");
  }
}
async function show(g: AsyncGenerator<string, void, void>): Promise<void> {
  for await (const s of g) console.log(s);
}
async function main(): Promise<void> {
  await show(lines());
  const feed = new Feed<void>();
  let own = feed.first();
  const first = await own.next();
  if (first.done === false) console.log(first.value);
  console.log((await own.next()).done);
  let g = asks();
  await g.next();
  await g.next();
  await g.next("sent".slice(0));
}

// case: async_generator_delegate_sent
// expect: name Ada
// expect: age skipped
// expect: end done
function* ask(q: string): Generator<string, void, string | undefined> {
  const a = yield q;
  console.log(q, a ?? "skipped");
}
async function* form(): AsyncGenerator<string, void, string | undefined> {
  yield* ask("name");
  await sleep(1);
  yield* ask("age");
  const x = yield "end";
  console.log("end", x ?? "skipped");
}
async function main(): Promise<void> {
  let f = form();
  await f.next();
  await f.next("Ada".slice(0));
  await f.next();
  await f.next("done".slice(0));
}

// case: async_generator_sent_void_needs_undefined
// error: its 'next' takes 'string', not 'void'
async function show(g: AsyncGenerator<string, void, void>): Promise<void> {
  for await (const s of g) console.log(s);
}
async function* asks(): AsyncGenerator<string, void, string> {
  const x = yield "a";
  console.log(x);
}
async function main(): Promise<void> {
  await show(asks());
}

// case: async_generator_nested_void
// expect: x
// expect: 1
async function* i<T>(f: () => T): AsyncGenerator<T, void, T> {
  yield f();
}
async function* g<T>(
  f: () => T,
): AsyncGenerator<AsyncGenerator<T, void, T>, void, T> {
  yield i<T>(f);
}
async function main(): Promise<void> {
  let n: i64 = 0;
  for await (const a of g<void>(() => console.log("x")))
    for await (const v of a) n += 1;
  console.log(n);
}

// case: async_generator_nested_delegate_sent
// expect: aaaaaaaaaaaaaaaaaaaa
// expect: sentsentsentsentsent
// expect: true
function* i(s: string): Generator<string, void, void> {
  yield s;
}
function* g(): Generator<
  Generator<string, void, void>,
  void,
  string | undefined
> {
  const r = yield i("a".repeat(20));
  console.log(r ?? "none");
}
async function* h(): AsyncGenerator<
  Generator<string, void, void>,
  void,
  string | undefined
> {
  yield* g();
}
async function main(): Promise<void> {
  let it = h();
  const a = await it.next();
  if (a.done === false) {
    let k = a.value;
    for (const v of k) console.log(v);
  }
  const r = await it.next("sent".repeat(5));
  console.log(r.done);
}

// case: async_generator_yields_two_generators
async function* a(): AsyncGenerator<i64> {
  yield 1;
}
async function* b(): AsyncGenerator<i64> {
  yield 2;
}
async function* s(): AsyncGenerator<AsyncGenerator<i64>> {
  yield a();
  yield b();
}
async function main(): Promise<void> {
  for await (const g of s()) for await (const n of g) console.log(n);
}
// error: give it the results of one function, which can loop over the others with 'for await' and yield their values

// case: async_generic_class_held_in_another_class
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
  async get(): Promise<T> {
    await sleep(1);
    return this.v.clone();
  }
  async *each(): AsyncGenerator<T> {
    yield this.v.clone();
  }
  got() {
    return new Held(this.get());
  }
  *gots() {
    yield this.got();
  }
  async show(): Promise<void> {
    const w = this.got();
    console.log("got", await w.g);
    const e = new Held(this.each());
    for await (const x of e.g) console.log("each", x);
  }
}
async function main(): Promise<void> {
  const s = new Box("s" + 1);
  const n = new Box(2);
  await s.show();
  await n.show();
  for (const w of n.gots()) console.log(await w.g);
  for (const w of s.gots()) console.log(await w.g);
}
// expect: got s1
// expect: each s1
// expect: got 2
// expect: each 2
// expect: 2
// expect: s1

// case: async_generator_dropped_frees_what_it_tests_or_loops_over_last
type S = { u: { k: "a"; v: string[] } | { k: "b" }; o: string[] | null };
type D = { i: S };
class R {
  r: Ref<string>;
  constructor(r: Ref<string>) {
    this.r = r;
  }
  [Symbol.dispose](): void {
    console.log("dropped", this.r);
  }
}
function made(): S {
  return { u: { k: "a", v: ["tested".repeat(5)] }, o: ["looped".repeat(5)] };
}
async function* tested(r: Rc<S>): AsyncGenerator<i64> {
  if (r.u matches { k: "a", v }) {
    using d = new R(v[0]!);
    yield 1;
    yield 2;
  }
}
async function* matched(r: Rc<D>): AsyncGenerator<i64> {
  match (r.i.u) {
    case { k: "a", v } => {
      const held = { d: new R(v[0]!) };
      yield 3;
      yield held.d.r.length as i64;
    },
    case _ => {},
  };
}
async function* looped(r: shared<S>): AsyncGenerator<i64> {
  for (const s of r.o!) {
    using d = new R(s);
    yield 5;
    yield 6;
  }
}
function* plain(r: Rc<S>): Generator<i64> {
  if (r.u matches { k: "a", v }) {
    using d = new R(v[0]!);
    yield 7;
    yield 8;
  }
}
async function waits(r: Rc<S>): Promise<i64> {
  if (r.u matches { k: "a", v }) {
    using d = new R(v[0]!);
    await sleep(60_000);
  }
  return 9;
}
async function main(): Promise<void> {
  for await (const n of tested(new Rc<S>(made()))) {
    console.log(n);
    break;
  }
  for await (const n of matched(new Rc<D>({ i: made() }))) {
    console.log(n);
    break;
  }
  for await (const n of looped(shared<S>(made()))) {
    console.log(n);
    break;
  }
  for (const n of plain(new Rc<S>(made()))) {
    console.log(n);
    break;
  }
  const quick = async () => {
    await sleep(5);
    return 10;
  };
  console.log(await Promise.race([waits(new Rc<S>(made())), quick()]));
}
// expect: 1
// expect: dropped testedtestedtestedtestedtested
// expect: 3
// expect: dropped testedtestedtestedtestedtested
// expect: 5
// expect: dropped loopedloopedloopedloopedlooped
// expect: 7
// expect: dropped testedtestedtestedtestedtested
// expect: dropped testedtestedtestedtestedtested
// expect: 10

// case: async_generator_dropped_frees_variables_from_the_last_made
class R {
  r: Ref<string>;
  constructor(r: Ref<string>) {
    this.r = r;
  }
  [Symbol.dispose](): void {
    console.log("dropped", this.r);
  }
}
async function* nested(): AsyncGenerator<i64> {
  const a = ["outer".repeat(6)];
  using d = new R(a[0]!);
  {
    const b = ["inner".repeat(6)];
    using e = new R(b[0]!);
    const _c = { q: new R(b[0]!) };
    yield 1;
    yield 2;
  }
}
async function* caught(): AsyncGenerator<i64> {
  try {
    throw new Error("thrown".repeat(5));
  } catch (e) {
    using d = new R(e.message);
    yield 3;
    yield 4;
  }
}
async function* given(n: i64): AsyncGenerator<i64> {
  const names: string[] = match (n) {
    case 1 => {
      await sleep(1);
      return ["given".repeat(6)];
    },
    case _ => [""],
  };
  using d = new R(names[0]!);
  yield 5;
  yield 6;
}
async function main(): Promise<void> {
  for await (const n of nested()) {
    console.log(n);
    break;
  }
  for await (const n of caught()) {
    console.log(n);
    break;
  }
  for await (const n of given(1)) {
    console.log(n);
    break;
  }
}
// expect: 1
// expect: dropped innerinnerinnerinnerinnerinner
// expect: dropped innerinnerinnerinnerinnerinner
// expect: dropped outerouterouterouterouterouter
// expect: 3
// expect: dropped thrownthrownthrownthrownthrown
// expect: 5
// expect: dropped givengivengivengivengivengiven

// case: if_names_kept_across_a_for_await_loop
type S = { u: { k: "a"; v: string[] } | { k: "b" } };
async function* counted(): AsyncGenerator<i64> {
  for (let i = 0; i < 2; i++) {
    await sleep(1);
    yield i;
  }
}
async function* passed(r: Rc<S>): AsyncGenerator<string> {
  if (r.u matches { k: "a", v }) {
    for await (const n of counted()) yield `${n} ${v[0]!}`;
  }
}
async function main(): Promise<void> {
  const r = new Rc<S>({ u: { k: "a", v: ["kept".repeat(8)] } });
  if (r.u matches { k: "a", v }) {
    for await (const n of counted()) console.log(n, v[0]!);
    console.log(v.length);
  }
  for await (const s of passed(r.clone())) console.log(s);
}
// expect: 0 keptkeptkeptkeptkeptkeptkeptkept
// expect: 1 keptkeptkeptkeptkeptkeptkeptkept
// expect: 1
// expect: 0 keptkeptkeptkeptkeptkeptkeptkept
// expect: 1 keptkeptkeptkeptkeptkeptkeptkept

// case: cancelled_calls_free_what_their_names_test_last
type S = { u: { k: "a"; v: string[] } | { k: "b" } };
class R {
  r: Ref<string>;
  constructor(r: Ref<string>) {
    this.r = r;
  }
  [Symbol.dispose](): void {
    console.log("dropped", this.r);
  }
}
function made(name: string): S {
  return { u: { k: "a", v: [name.repeat(6)] } };
}
async function counted(r: Rc<S>): Promise<i64> {
  if (r.u matches { k: "a", v }) {
    using d = new R(v[0]!);
    await sleep(60_000);
  }
  return 1;
}
async function matched(r: shared<S>): Promise<i64> {
  match (r.u) {
    case { k: "a", v } => {
      using d = new R(v[0]!);
      await sleep(60_000);
    },
    case _ => {},
  };
  return 2;
}
async function aborted(r: shared<S>): Promise<void> {
  if (r.u matches { k: "a", v }) {
    const d = { held: new R(v[0]!) };
    await sleep(60_000);
    console.log(d.held.r);
  }
}
async function quick(): Promise<i64> {
  await sleep(5);
  return 3;
}
async function main(): Promise<void> {
  console.log(await Promise.race([counted(new Rc<S>(made("raced"))), quick()]));
  console.log(await Promise.any([matched(shared<S>(made("other"))), quick()]));
  const task = spawn(aborted(shared<S>(made("abort"))));
  await sleep(50);
  task.abort();
  await sleep(20);
  console.log("end");
}
// expect: dropped racedracedracedracedracedraced
// expect: 3
// expect: dropped otherotherotherotherotherother
// expect: 3
// expect: dropped abortabortabortabortabortabort
// expect: end

// case: async_generator_loop_left_early_runs_its_finally
async function nap(): Promise<void> {
  await sleep(1);
}
async function* counted(n: i64): AsyncGenerator<i64> throws Error {
  try {
    yield 1;
    await nap();
    yield 2;
  } finally {
    console.log("fin");
    if (n > 0) throw new Error("late");
  }
}
async function broken(): Promise<void> {
  try {
    for await (const x of counted(1)) {
      console.log(x);
      break;
    }
    console.log("lost");
  } catch (e) {
    console.log(e.message);
  }
}
async function returned(n: i64): Promise<string> throws Error {
  for await (const x of counted(n)) {
    return `returned ${x}`;
  }
  return "none";
}
async function threw(n: i64): Promise<void> {
  try {
    for await (const x of counted(n)) {
      throw new Error(`body ${x}`);
    }
  } catch (e) {
    console.log(e.message);
  }
}
async function main(): Promise<void> {
  await broken();
  try {
    console.log(await returned(1));
  } catch (e) {
    console.log("out", e.message);
  }
  try {
    console.log(await returned(0));
  } catch (e) {
    console.log("out", e.message);
  }
  await threw(1);
  await threw(0);
  try {
    for await (const x of counted(1)) {
      if (x === 1) continue;
      console.log(x);
    }
  } catch (e) {
    console.log(e.message);
  }
}
// expect: 1
// expect: fin
// expect: late
// expect: fin
// expect: out late
// expect: fin
// expect: returned 1
// expect: fin
// expect: body 1
// expect: fin
// expect: body 1
// expect: 2
// expect: fin
// expect: late

// case: async_generator_loops_left_by_an_outer_jump
async function nap(): Promise<void> {
  await sleep(1);
}
async function* quiet(tag: string): AsyncGenerator<string> {
  try {
    let i = 0;
    while (true) {
      await nap();
      yield `${tag}${i}`;
      i++;
    }
  } finally {
    console.log(`end ${tag}`);
  }
}
async function main(): Promise<void> {
  outer: for (let i = 0; i < 3; i++) {
    for await (const a of quiet(`a${i}.`)) {
      for await (const b of quiet(`b${i}.`)) {
        console.log(a, b);
        if (i === 0) continue outer;
        if (i === 1) break outer;
      }
    }
  }
  const held = quiet("held");
  for await (const s of held) {
    if (s === "held2") break;
  }
  console.log("done");
}
// expect: a0.0 b0.0
// expect: end b0.
// expect: end a0.
// expect: a1.0 b1.0
// expect: end b1.
// expect: end a1.
// expect: end held
// expect: done

// case: async_generator_ended_ends_what_it_loops_over
async function nap(): Promise<void> {
  await sleep(1);
}
async function* counted(n: i64): AsyncGenerator<i64> throws Error {
  try {
    yield 1;
    await nap();
    yield 2;
  } finally {
    console.log("fin");
    if (n > 0) throw new Error("late");
  }
}
async function* quiet(tag: string): AsyncGenerator<string> {
  try {
    let i = 0;
    while (true) {
      await nap();
      yield `${tag}${i}`;
      i++;
    }
  } finally {
    console.log(`end ${tag}`);
  }
}
class Res {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log("dispose", this.name);
  }
}
async function* through(): AsyncGenerator<string> {
  for await (const s of quiet("inner")) {
    yield s + "!";
  }
}
async function* marked(it: AsyncGenerator<string>): AsyncGenerator<string> {
  for await (const s of it) yield s + "?";
}
async function* catching(): AsyncGenerator<i64> {
  try {
    for await (const x of counted(1)) {
      yield x;
    }
  } catch (e) {
    console.log("saw", e.message);
    await nap();
    console.log("slept");
    yield 9;
    console.log("never");
  }
}
async function* used(): AsyncGenerator<i64> {
  using _a = new Res("a");
  try {
    using _b = new Res("b");
    yield 1;
    yield 2;
  } finally {
    console.log("fin used");
  }
}
function* sync(): Generator<i64> throws Error {
  try {
    yield 1;
  } finally {
    throw new Error("sync");
  }
}
async function* over(): AsyncGenerator<i64> throws Error {
  for (const x of sync()) yield x;
}
async function main(): Promise<void> {
  for await (const s of through()) {
    console.log(s);
    break;
  }
  for await (const s of marked(marked(quiet("given")))) {
    console.log(s);
    break;
  }
  for await (const x of catching()) {
    console.log(x);
    break;
  }
  for await (const x of used()) {
    console.log(x);
    break;
  }
  try {
    for await (const x of over()) {
      console.log(x);
      break;
    }
  } catch (e) {
    console.log(e.message);
  }
}
// expect: inner0!
// expect: end inner
// expect: given0??
// expect: end given
// expect: 1
// expect: fin
// expect: saw late
// expect: slept
// expect: 1
// expect: dispose b
// expect: fin used
// expect: dispose a
// expect: 1
// expect: sync

// case: async_generator_boxed_or_iterated_loop_left_early
async function nap(): Promise<void> {
  await sleep(1);
}
async function* counting(n: i64): AsyncGenerator<i64> {
  try {
    let i = n;
    while (true) {
      await nap();
      yield i;
      i++;
    }
  } finally {
    console.log("fin", n);
  }
}
async function* plain(n: i64): AsyncGenerator<i64> {
  yield n;
  yield n + 1;
}
async function boxed(it: Dyn<AsyncGenerator<i64>>): Promise<i64> {
  for await (const x of it) {
    return x * 10;
  }
  return 0;
}
async function given(it: AsyncGenerator<i64>): Promise<i64> {
  for await (const x of it) {
    return x * 100;
  }
  return 0;
}
class Bag {
  n: i64 = 4;
  async *[Symbol.asyncIterator](): AsyncGenerator<i64> {
    try {
      yield this.n;
      yield 5;
    } finally {
      console.log("fin bag");
    }
  }
}
async function main(): Promise<void> {
  console.log(await boxed(counting(1)));
  console.log(await boxed(plain(3)));
  console.log(await given(counting(2)));
  console.log(await given(plain(8)));
  const b = new Bag();
  for await (const x of b) {
    console.log(x);
    break;
  }
}
// expect: fin 1
// expect: 10
// expect: 30
// expect: fin 2
// expect: 200
// expect: 800
// expect: 4
// expect: fin bag

// case: async_generator_loop_left_with_a_value_or_an_error
async function nap(n: i64): Promise<void> {
  await sleep(n);
}
class Big {
  name: string;
  xs: string[];
  constructor(name: string) {
    this.name = name;
    this.xs = [name + "1", name + "2"];
  }
}
class Res {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log("dispose", this.name);
  }
}
async function* g(tag: string, bad: boolean): AsyncGenerator<Big> throws Error {
  const mine = [tag + "kept"];
  try {
    let i = 0;
    while (true) {
      yield new Big(`${tag}${i}`);
      i++;
      await nap(1);
    }
  } finally {
    console.log("fin", mine[0]!);
    if (bad) throw new Error("late " + tag);
  }
}
async function ret(bad: boolean): Promise<Big> {
  for (let k = 0; k < 3; k++) {
    try {
      for await (const b of g(`r${k}`, bad && k < 2)) {
        const out = new Big(b.name + "out");
        return out;
      }
    } catch (e) {
      console.log("caught", e.message);
      await nap(1);
    }
  }
  return new Big("none");
}
async function thr(): Promise<void> {
  for (let k = 0; k < 3; k++) {
    try {
      for await (const b of g(`t${k}`, k === 1)) {
        throw new Error("body " + b.name);
      }
    } catch (e) {
      console.log("caught", e.message);
      await nap(1);
    }
  }
}
async function mix(n: i64): Promise<string> throws Error {
  let held = new Res("m" + n.toString());
  for await (const b of g("x", n === 3)) {
    const l = b.name + "!";
    if (n === 0) throw new Error("early " + l);
    if (n === 1) return l + held.name;
    if (n === 2) {
      if (l === "x0!") continue;
      break;
    }
    if (n === 3) return l;
  }
  return "after " + held.name;
}
async function parked(): Promise<string> {
  try {
    for await (const b of g("p", true)) {
      return b.name + "ret";
    }
  } catch (e) {
    console.log(e.message);
    await nap(500);
    console.log("never");
  }
  return "";
}
async function late(): Promise<string> {
  await nap(20);
  return "timer";
}
async function main(): Promise<void> {
  console.log((await ret(true)).xs);
  await thr();
  for (let n = 0; n < 4; n++) {
    try {
      console.log(await mix(n));
    } catch (e) {
      console.log("mix", e.message);
    }
  }
  console.log(await Promise.race([parked(), late()]));
  let many = 0;
  for (let i = 0; i < 3; i++) {
    try {
      for await (const b of g("q", false)) {
        many += b.xs.length as i64;
        break;
      }
    } catch (e) {
      many = -1;
    }
  }
  console.log(many);
}
// expect: fin r0kept
// expect: caught late r0
// expect: fin r1kept
// expect: caught late r1
// expect: fin r2kept
// expect: [ 'r20out1', 'r20out2' ]
// expect: fin t0kept
// expect: caught body t00
// expect: fin t1kept
// expect: caught body t10
// expect: fin t2kept
// expect: caught body t20
// expect: fin xkept
// expect: dispose m0
// expect: mix early x0!
// expect: fin xkept
// expect: dispose m1
// expect: x0!m1
// expect: fin xkept
// expect: dispose m2
// expect: after m2
// expect: fin xkept
// expect: dispose m3
// expect: mix late x
// expect: fin pkept
// expect: late p
// expect: timer
// expect: fin qkept
// expect: fin qkept
// expect: fin qkept
// expect: 6

// case: async_generator_cancelled_or_dropped_runs_no_finally
class Res {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log("dispose", this.name);
  }
}
async function* slow(): AsyncGenerator<i64> {
  using r = new Res("slow");
  try {
    yield 1;
    await sleep(50);
    yield 2;
  } finally {
    console.log("fin slow");
  }
}
async function* inner(): AsyncGenerator<i64> throws Error {
  try {
    yield 1;
  } finally {
    console.log("fin inner");
    throw new Error("late");
  }
}
// Ending one goes on in its `catch`, which waits; the task is cancelled there.
async function* closing(): AsyncGenerator<i64> {
  using r = new Res("closing");
  try {
    for await (const x of inner()) yield x;
  } catch (e) {
    console.log(e.message);
    await sleep(200);
    console.log("never");
  }
}
async function waits(): Promise<i64> {
  for await (const x of slow()) {
    console.log(x);
  }
  return 1;
}
async function inside(): Promise<string> {
  const s = "held" + "!";
  for await (const x of closing()) {
    console.log(x);
    return s + x;
  }
  return "";
}
async function later(ms: i64): Promise<string> {
  await sleep(ms);
  return "timer";
}
async function waited(): Promise<string> {
  return `${await waits()}`;
}
async function main(): Promise<void> {
  console.log(await Promise.race([waited(), later(10)]));
  console.log(await Promise.race([inside(), later(20)]));
  console.log(await Promise.race([body2(), later(20)]));
  {
    let g = slow();
    console.log((await g.next()).done);
  }
  console.log("end");
}
async function body2(): Promise<string> {
  for await (const x of slow()) {
    console.log(x);
    try {
      await sleep(100);
    } finally {
      console.log("body fin");
    }
  }
  return "b";
}
// expect: 1
// expect: dispose slow
// expect: timer
// expect: 1
// expect: fin inner
// expect: late
// expect: dispose closing
// expect: timer
// expect: 1
// expect: body fin
// expect: dispose slow
// expect: timer
// expect: false
// expect: dispose slow
// expect: end

// case: async_generator_finally_throws_after_its_loop_moved_a_value
class Held {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log("drop", this.name);
  }
}
async function* thrower(): AsyncGenerator<i64> throws Error {
  try {
    yield 1;
  } finally {
    throw new Error("from finally");
  }
}
async function main(): Promise<void> {
  const held = new Held("a");
  try {
    for await (const _x of thrower()) {
      const taken = held;
      console.log(taken.name);
      break;
    }
  } catch (e) {
    console.log(held.name);
  }
}
// error: 'held.name' can't be used here: 'held' was moved, and the generator's 'finally' can throw as the loop is left

// case: async_generator_finally_reads_what_moved_before_a_yield
class Held {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log("drop", this.name);
  }
}
async function* g(): AsyncGenerator<i64> {
  let h = new Held("a");
  try {
    const taken = h;
    console.log(taken.name);
    yield 1;
    h = new Held("b");
  } finally {
    console.log("fin", h.name);
  }
}
async function main(): Promise<void> {
  for await (const x of g()) {
    console.log(x);
    break;
  }
}
// error: 'h.name' can't be used here because 'h' was moved
// error: a generator ended at this 'yield' leaves from here

// case: async_generator_panic_unwinds_and_drops
// expect: got a
// expect: drop res
// panic: boom in async gen
class Res {
  constructor(public name: string) {}
  [Symbol.dispose](): void {
    console.log("drop", this.name);
  }
}
async function* boom(): AsyncGenerator<string> {
  using r = new Res("res");
  const owned = "a" + "";
  yield owned;
  await sleep(1);
  assert(false, "boom in async gen");
}
async function main(): Promise<void> {
  for await (const s of boom()) {
    console.log("got", s);
  }
}

// case: async_generator_panic_in_spawn_no_leak
// expect: got 1
// expect: drop guard
// expect: caught: boom spawned
class Guard {
  constructor(public label: string) {}
  [Symbol.dispose](): void {
    console.log("drop", this.label);
  }
}
async function* failing(): AsyncGenerator<i64> {
  using g = new Guard("guard");
  const buf = [1, 2, 3];
  yield buf[0]!;
  await sleep(1);
  assert(false, "boom spawned");
}
async function run(): Promise<void> {
  for await (const v of failing()) {
    console.log("got", v);
  }
}
async function main(): Promise<void> {
  try {
    await spawn(run()).join();
  } catch (e) {
    console.log("caught:", e.message);
  }
}
