// case: lock_await
// error: 'update' holds its lock while the callback runs, so the callback can't 'await'
async function main() {
  const n = new Lock(0);
  n.update((v) => {
    await yieldNow();
    v += 1;
  });
}
// spec: memory.lock-await normative
// case: lock_async_callback
// error: 'update' lends what it holds only while its callback runs, so the callback can't give a Promise that uses it: the Promise would run after the lock is released; copy what the work needs out in 'update' and await outside it
async function main() {
  const items = new Lock<i64[]>([]);
  items.update(async (xs) => {
    xs.push(1);
  });
}
// case: lock_callback_gives_borrowing_promise
// error: 'update' lends what it holds only while its callback runs, so the callback can't give a Promise that uses it
async function grow(xs: Mut<i64[]>) {
  await yieldNow();
  xs.push(1);
}

async function main() {
  const items = new Lock<i64[]>([]);
  const p = items.update((xs) => grow(xs));
  await p;
}
// case: lock_callback_gives_shared_borrowing_promise
// error: 'update' lends what it holds only while its callback runs, so the callback can't give a Promise that uses it
async function grow(xs: Mut<i64[]>) {
  await yieldNow();
  xs.push(1);
}

async function main() {
  const s = shared<{ n: i64[] }>({ n: [] });
  const p = s.update((v) => grow(v.n));
  await p;
}
// case: lock_callback_by_name
// error: a local function passed by name isn't supported yet
function main() {
  const n = new Lock(0);
  const bump = (v: Mut<i64>) => {
    v += 1;
  };
  n.update(bump);
}
// case: lock_callback_declared_by_name
// expect: 2 true
function bump(v: Mut<i64>) {
  v += 1;
}
function main() {
  const n = new Lock(0);
  n.update(bump);
  const ran = n.tryLock(bump);
  console.log(n.update((v) => v + 0), ran);
}
// case: lock_callback_moves_capture
// expect: 2
class Box2<T> {
  v: Lock<T[]>;
  constructor(v: T) { this.v = new Lock([v]); }
  put(this: Ref<this>, x: T) { this.v.update((xs) => xs.push(x)); }
}
function main() {
  const c = new Box2("a" + "");
  c.put("z" + "");
  console.log(c.v.update((s) => s.length));
}
// case: lock_in_class
// expect: 2 a b
class Log {
  lines: Lock<string[]> = new Lock<string[]>([]);
  count: Atomic<i64> = new Atomic(0);

  write(line: string) {
    this.count.add(1);
    this.lines.update((ls) => ls.push(line));
  }
}

function main() {
  const log = new Log();
  log.write("a" + "");
  log.write("b");
  const lines = log.lines.update((ls) => ls.clone());
  console.log(log.count.load(), lines[0], lines[1]);
}
// case: lock_poisoned_wakes_sleepers
// expect: holder index out of bounds: the len is 1 but the index is 3
// expect: told 8
// Tasks asleep waiting for a Lock are woken when its holder panics, and each is told.
async function hold(s: shared<{ n: Lock<i64> }>): Promise<void> {
  s.n.update((v) => {
    for (let k = 0; k < 30000000; k++) v = (v * 1103515245 + k) % 2147483647;
    const xs = [1];
    v = xs[3];
  });
}

async function wait(s: shared<{ n: Lock<i64> }>): Promise<i64> {
  await sleep(20);
  return s.n.update((v) => v + 0);
}

async function main() {
  const s = shared({ n: new Lock(0) });
  const h = spawn(hold(s.clone()));
  let waiters: JoinHandle<i64>[] = [];
  for (let i = 0; i < 8; i++) waiters.push(spawn(wait(s.clone())));
  let told = 0;
  for (let i = 0; i < 8; i++) {
    const w = waiters.pop()!;
    try {
      await w.join();
    } catch (e) {
      if (e.message.includes("panicked while holding")) told++;
    }
  }
  try {
    await h.join();
  } catch (e) {
    console.log("holder", e.message);
  }
  console.log("told", told);
}
// case: lock_reentrant_deep
// panic: this lock is already held by an `update` running here
function main() {
  const l0 = new Lock(0);
  const l1 = new Lock(0);
  const l2 = new Lock(0);
  const l3 = new Lock(0);
  const l4 = new Lock(0);
  const l5 = new Lock(0);
  const l6 = new Lock(0);
  const l7 = new Lock(0);
  const l8 = new Lock(0);
  const l9 = new Lock(0);
  const l10 = new Lock(0);
  const l11 = new Lock(0);
  const l12 = new Lock(0);
  const l13 = new Lock(0);
  const l14 = new Lock(0);
  const l15 = new Lock(0);
  const l16 = new Lock(0);
  const r = l0.update((v0) => l1.update((v1) => l2.update((v2) => l3.update((v3) => l4.update((v4) => l5.update((v5) => l6.update((v6) => l7.update((v7) => l8.update((v8) => l9.update((v9) => l10.update((v10) => l11.update((v11) => l12.update((v12) => l13.update((v13) => l14.update((v14) => l15.update((v15) => l16.update((v16) => l16.update((w) => 1))))))))))))))))));
  console.log(r);
}
// case: lock_returns_reference
// error: closures returning references are not supported yet
function main() {
  const items = new Lock<i64[]>([]);
  const inside = items.update((xs) => xs);
}
// case: lock_update
// expect: 3 6
// expect: ab
// expect: 2
function add(lock: Ref<Lock<i64[]>>, n: i64) {
  lock.update((xs) => xs.push(n));
}

function main() {
  const items = new Lock<i64[]>([]);
  add(items, 1);
  add(items, 2);
  add(items, 3);
  const count = items.update((xs) => xs.length);
  const sum = items.update((xs) => {
    let s = 0;
    for (const x of xs) s += x;
    return s;
  });
  console.log(count, sum);
  const name = new Lock("a" + "");
  name.update((s) => {
    s += "b";
  });
  console.log(name.update((s) => s.slice(0, 2)));
  const extra = "unused" + "";
  const popped = items.update((xs) => xs.pop());
  console.log(popped! - 1);
}
// spec: memory.interior normative
// case: lock_update_replaces_receiver
// error: lock_update_replaces_receiver.fsh:4:21: error[E0203]: cannot mutably lend 'r' while 'r' is lent to 'update' for this call
function main() {
  let r = new Lock({ s: "a" + "b" });
  r.update((v) => { r = new Lock({ s: "q" + "" }); v.s = "x" + "y"; });
}
// case: lock_update_through_returned_reference
// error: lock_update_through_returned_reference.fsh:7:7: error[E0203]: cannot mutably lend 'l' while 'l' is lent to 'update' for this call
function pick(l: Ref<Lock<string[]>>): Ref<Lock<string[]>> { return l; }
function main() {
  let l = new Lock<string[]>(["a" + "b", "c" + "d"]);
  pick(l).update((v) => {
    for (const x of v) {
      l = new Lock<string[]>(["q" + "r"]);
      console.log(x);
    }
  });
}
// case: lock_update_through_method_reference
// error: lock_update_through_method_reference.fsh:8:29: error[E0203]: cannot mutably lend 'h' while 'h' is lent to 'update' for this call
class H {
  l: Lock<string[]> = new Lock<string[]>(["a" + "b"]);
  first(): Ref<Lock<string[]>> { return this.l; }
}
function main() {
  let h = new H();
  h.first().update((v) => { h = new H(); v.push("x" + "y"); });
  console.log(h.l.update((v) => v.length));
}
// case: lock_update_through_returned_field
// error: lock_update_through_returned_field.fsh:6:29: error[E0203]: cannot mutably lend 'h' while 'h' is lent to 'update' for this call
class H { l: Lock<string[]> = new Lock<string[]>(["a" + "b"]); }
function pick(h: Ref<H>): Ref<H> { return h; }
function main() {
  let h = new H();
  pick(h).l.update((v) => { h = new H(); v.push("x" + "y"); console.log(v.length); });
}
// case: lock_try
// expect: 1 true
// expect: held
// expect: 3
function main() {
  const n = new Lock<i64>(0);
  const got = n.tryLock((v) => {
    v += 1;
    return v + 0;
  });
  const ran = n.tryLock((v) => {
    v += 1;
  });
  if (got !== null) console.log(got, ran);
  const inner = n.update((v) => n.tryLock((w) => w + 1));
  if (inner === null) console.log("held");
  n.tryLock((v) => {
    v += 1;
  });
  console.log(n.update((v) => v + 0));
}
// case: lock_try_option
// error: 'tryLock' gives null when the lock is held, so its callback can't give 'i64 | null'
function main() {
  const n = new Lock<i64>(0);
  const got = n.tryLock((v): i64 | null => null);
}
// case: lock_const_field
// expect: 2 2 b
// expect: 1
class Names {
  n = 1;
  list: Lock<string[]> = new Lock<string[]>([]);
  read: RwLock<string[]> = new RwLock<string[]>([]);
  count: Cell<i64> = new Cell(0);
}
const names: Names = new Names();
function add(s: string) {
  names.list.update((l) => {
    l.push(s);
  });
  names.read.update((l) => {
    l.push(s);
  });
}
function main() {
  add("a");
  add("b");
  console.log(
    names.list.update((l) => l.length),
    names.read.read((l) => l.length),
    names.list.update((l) => l[1].clone()),
  );
  names.count.set(1);
  console.log(names.count.get());
}
// case: lock_wider_union
// expect: 2 2 2 2
class Names {
  list: Lock<string[]> = new Lock<string[]>([]);
  count: Cell<i64> = new Cell(0);
}
const kept: Names = new Names();
function named(x: Ref<Names | string>) {
  if (typeof x === "string") return;
  x.list.update((l) => {
    l.push("a");
  });
  x.count.set(x.count.get() + 1);
}
function maybe(x: Ref<Names | null>) {
  if (x === null) return;
  x.list.update((l) => {
    l.push("b");
  });
  x.count.set(x.count.get() + 1);
}
function main() {
  const own = new Names();
  named(own);
  maybe(own);
  named(kept);
  maybe(kept);
  console.log(
    own.list.update((l) => l.length),
    own.count.get(),
    kept.list.update((l) => l.length),
    kept.count.get(),
  );
}
// case: lock_const_fixed_loop
// expect: 1 1
class Names {
  each: FixedArray<Lock<string[]>, 2> = [
    new Lock<string[]>([]),
    new Lock<string[]>([]),
  ];
}
const names: Names = new Names();
function main() {
  for (const l of names.each)
    l.update((q) => {
      q.push("a");
    });
  console.log(
    names.each[0].update((q) => q.length),
    names.each[1].update((q) => q.length),
  );
}

// case: lock_enum_nullable_ref
// expect: 21
enum Opt<V> {
  Some(V, Lock<string[]>),
  None,
}
function add(c: Ref<Lock<string[]>>): void {
  c.update((l) => {
    l.push("a long string that lives on the heap for sure");
  });
}
function bump(o: Ref<Opt<string> | null>): void {
  if (o === null) return;
  match (o) {
    case Some(_x, c) => add(c),
    case None => {},
  }
}
function main(): void {
  const o: Opt<string> = Opt.Some(
    "i",
    new Lock<string[]>(["first long string that lives on the heap"]),
  );
  for (let i: i64 = 0; i < 20; i++) bump(o);
  const n = match (o) {
    case Some(_x, c) => c.update((l) => l.length),
    case None => 0,
  };
  console.log(n);
}
// case: cell_enum_nullable_ref
// expect: 5
enum Held<V> {
  One(V, Cell<i64>),
  Empty,
}
function inc(o: Ref<Held<string> | null>): void {
  if (o === null) return;
  match (o) {
    case One(_x, c) => c.set(c.get() + 1),
    case Empty => {},
  }
}
function main(): void {
  const h: Held<string> = Held.One("k", new Cell<i64>(0));
  for (let i: i64 = 0; i < 5; i++) inc(h);
  const n = match (h) {
    case One(_x, c) => c.get(),
    case Empty => -1,
  };
  console.log(n);
}
// case: lock_contention
// expect: 1600 1600 0 0
// Concurrent update() calls across spawned tasks exclude one another and lose no updates.
type Pair = { a: i64; b: i64 };
type State = { lock: Lock<Pair>; inside: Atomic<i64>; overlap: Atomic<i64>; torn: Atomic<i64> };
async function worker(s: shared<State>): Promise<void> {
  await yieldNow();
  for (let n = 0; n < 200; n++) {
    s.lock.update((p) => {
      if (s.inside.add(1) !== 0) s.overlap.add(1);
      if (p.a !== p.b) s.torn.add(1);
      p.a += 1;
      for (let k = 0; k < 50; k++) {}
      p.b += 1;
      s.inside.sub(1);
    });
    if (n % 25 === 0) await yieldNow();
  }
}
async function main(): Promise<void> {
  const s = shared({
    lock: new Lock<Pair>({ a: 0, b: 0 }),
    inside: new Atomic(0),
    overlap: new Atomic(0),
    torn: new Atomic(0),
  });
  let handles: JoinHandle<void>[] = [];
  for (let i = 0; i < 8; i++) handles.push(spawn(worker(s.clone())));
  while (handles.length > 0) await handles.pop()!;
  const [a, b] = s.lock.update((p): [i64, i64] => [p.a, p.b]);
  console.log(a, b, s.overlap.load(), s.torn.load());
}
