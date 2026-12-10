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
