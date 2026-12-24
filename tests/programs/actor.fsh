// case: actor_calls_one_at_a_time
// expect: 15
// expect: 2
// expect: x y
@actor
class Counter {
  count: i64;
  private names: string[] = [];
  constructor(start: i64) {
    this.count = start;
  }
  increment(by: i64): i64 {
    this.count += by;
    return this.count;
  }
  add(name: string): void {
    this.names.push(name);
  }
  async later(name: string): Promise<i64> {
    // Another call can't run while this one waits: the state is this call's until it ends.
    await sleep(1);
    this.names.push(name);
    return this.size();
  }
  listed(): string {
    return this.names.join(" ");
  }
  private size(): i64 {
    return this.names.length as i64;
  }
}

async function main() {
  const c = new Counter(5);
  let tasks: JoinHandle<i64>[] = [];
  for (let i = 0; i < 10; i++) {
    const h = c.clone();
    tasks.push(spawn((async () => await h.increment(1))()));
  }
  while (tasks.length > 0) {
    const t = tasks.pop()!;
    await t;
  }
  console.log(await c.increment(0));
  await c.add("x");
  console.log(await c.later("y"));
  console.log(await c.listed());
}

// case: actor_exported_with_await_inside
// expect: 3
@actor
export class Total {
  sum: i64 = 0;
  async add(n: i64): Promise<void> {
    await sleep(1);
    this.sum += n;
  }
  get(): i64 {
    return this.sum;
  }
}

async function main() {
  const t = new Total();
  const ta = t.clone();
  const tb = t.clone();
  const a = spawn((async () => { await ta.add(1); })());
  const b = spawn((async () => { await tb.add(2); })());
  await a;
  await b;
  console.log(await t.get());
}

// case: actor_unmarked_return
// error: write what 'get' gives, as in 'get(): i64'
@actor
class A {
  n: i64 = 0;
  get() {
    return this.n;
  }
}

// case: actor_borrowed_argument
// error: an '@actor' method takes its arguments owned, not as a 'Ref'
@actor
class A {
  n: i64 = 0;
  read(xs: Ref<i64[]>): i64 {
    return xs.length as i64;
  }
}

// case: actor_static_member
// error: an '@actor' class holds fields, a constructor and methods it runs on its task
@actor
class A {
  static count: i64 = 0;
}

// case: actor_on_function
// error: '@actor' takes no arguments and applies to a class
@actor
function f(): void {}

// case: actor_generic
// error: an '@actor' class is a named class without type parameters
@actor
class A<T> {
  items: T[] = [];
}

// case: actor_call_panics
// expect: 5
// expect: a call to this actor panicked, which ended it: attempt to divide by zero
// expect: a call to this actor panicked, which ended it: attempt to divide by zero
// expect: a call to this actor panicked, which ended it: attempt to divide by zero
// expect: other 10
// A call that panics ends the actor: it, one waiting its turn and a later one, giving a value or
// nothing, panic in their callers. Another actor goes on.
@actor
class Divider {
  n: i64 = 10;
  by(d: i64): i64 {
    return this.n / d;
  }
  async slowly(d: i64): Promise<i64> {
    await sleep(5);
    return this.n / d;
  }
  set(n: i64): void {
    this.n = n;
  }
}

async function made(call: Promise<void>): Promise<void> {
  await call;
}

async function told(call: Promise<void>): Promise<string> {
  try {
    await spawn(made(call)).join();
    return "no panic";
  } catch (e) {
    return e.message;
  }
}

async function main() {
  const d = new Divider();
  console.log(await d.by(2));
  const a = d.clone();
  const b = d.clone();
  const both = await Promise.all([
    told((async () => { await a.slowly(0); })()),
    told((async () => { await b.slowly(0); })()),
  ]);
  for (const m of both) console.log(m);
  const c = d.clone();
  console.log(await told((async () => { await c.set(1); })()));
  const other = new Divider();
  console.log("other", await other.by(1));
}

// case: actor_call_panics_main
// panic: a call to this actor panicked, which ended it: no name
@actor
class Names {
  add(name: string): void {
    if (name === "") panic("no name");
  }
}

async function main() {
  const n = new Names();
  await n.add("a");
  await n.add("");
}

// case: actor_call_beside_panic
// expect: 0 calls that ran were told they panicked
// A call that finished gives its value however close a panic follows it.
const ran = new Atomic(0);
const told = new Atomic(0);
@actor
class Racer {
  boom(): void {
    panic("x");
  }
  ok(): i64 {
    ran.add(1);
    return 1;
  }
}

async function ok(r: Racer): Promise<void> {
  const v = await r.ok();
  told.add(v);
}

async function boom(r: Racer): Promise<void> {
  await r.boom();
}

async function main() {
  for (let i = 0; i < 400; i++) {
    const r = new Racer();
    let hs: JoinHandle<void>[] = [];
    for (let k = 0; k < 9; k++) hs.push(k === 4 ? spawn(boom(r.clone())) : spawn(ok(r.clone())));
    while (hs.length > 0) {
      try {
        await hs.pop()!.join();
      } catch (_e) {}
    }
  }
  console.log(ran.load() - told.load(), "calls that ran were told they panicked");
}

// case: actor_aborted_caller
// expect: a call to this actor panicked, which ended it: late
// expect: a call to this actor panicked, which ended it: late
// The caller whose call panics is gone by then; one waiting its turn and a later one are told.
@actor
class Late {
  async fail(): Promise<void> {
    await sleep(20);
    panic("late");
  }
  ok(): i64 {
    return 1;
  }
}

async function fail(l: Late): Promise<void> {
  await l.fail();
}

async function ok(l: Late): Promise<i64> {
  return await l.ok();
}

async function told(l: Late): Promise<string> {
  try {
    return String(await spawn(ok(l)).join());
  } catch (e) {
    return e.message;
  }
}

async function main() {
  const l = new Late();
  const h = spawn(fail(l.clone()));
  await sleep(5);
  h.abort();
  console.log(await told(l.clone()));
  console.log(await told(l));
}
