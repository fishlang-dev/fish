// case: const_in_a_spawned_task
// error: const_in_a_spawned_task.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 8: this can run on another thread, beside the rest of the program, and reads it through 'w'
const N: Cell<i64> = new Cell<i64>(0);
async function w(): Promise<void> {
  N.set(N.get() + 1);
}
async function main(): Promise<void> throws TaskPanic {
  const t = spawn(w());
  await t.join();
  console.log(N.get());
}
// case: const_rc_in_a_spawned_task
// error: const_rc_in_a_spawned_task.fsh:8:13: error[E0303]: this can run beside another task, so it can't read 'X', whose 'Rc<D>' counts its owners without atomics; use a 'shared' value instead, or make one in each task
// note: 12: this can run on another thread, beside the rest of the program, and reads it through 'w'
class D {
  n: i64 = 1;
}
const X: Rc<D> = new Rc(new D());
async function w(): Promise<void> {
  const o = X.clone();
  console.log(o.n);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_cell_in_a_class
// error: const_cell_in_a_class.fsh:8:3: error[E0303]: this can run beside another task, so it can't read 'X', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 11: this can run on another thread, beside the rest of the program, and reads it through 'w'
class H {
  c: Cell<i64> = new Cell<i64>(0);
}
const X = new H();
async function w(): Promise<void> {
  X.c.set(2);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_functions
// error: const_through_functions.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 14: this can run on another thread, beside the rest of the program, and reads it through 'w -> via -> bump'
const N: Cell<i64> = new Cell<i64>(0);
function bump(): void {
  N.set(N.get() + 1);
}
function via(): void {
  bump();
}
async function w(): Promise<void> {
  via();
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_a_getter
// error: const_through_a_getter.fsh:6:12: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 14: this can run on another thread, beside the rest of the program, and reads it through 'w -> K.get n'
const N: Cell<i64> = new Cell<i64>(0);
class K {
  get n(): i64 {
    return N.get();
  }
}
async function w(): Promise<void> {
  const k = new K();
  console.log(k.n);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_a_setter
// error: const_through_a_setter.fsh:7:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 15: this can run on another thread, beside the rest of the program, and reads it through 'w -> K.set n'
const N: Cell<i64> = new Cell<i64>(0);
class K {
  v: i64 = 0;
  set n(x: i64) {
    N.set(x);
  }
}
async function w(): Promise<void> {
  let k = new K();
  k.n = 3;
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_a_closure_given_to_a_task
// error: const_through_a_closure_given_to_a_task.fsh:10:7: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 9: this can run on another thread, beside the rest of the program, and reads it through 'run'
const N: Cell<i64> = new Cell<i64>(0);
async function run(f: () => void): Promise<void> {
  f();
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(
    run(() => {
      N.set(1);
    }),
  ).join();
}
// case: const_through_a_generic
// error: const_through_a_generic.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 12: this can run on another thread, beside the rest of the program, and reads it through 'w -> g'
const N: Cell<i64> = new Cell<i64>(0);
function g<T>(x: T): T {
  N.set(1);
  return x;
}
async function w(): Promise<void> {
  console.log(g(3));
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_an_interface
// error: const_through_an_interface.fsh:9:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 19: this can run on another thread, beside the rest of the program, and reads it through 'w -> go -> K.hit'
const N: Cell<i64> = new Cell<i64>(0);
interface Hit {
  hit(): void;
}
class K implements Hit {
  hit(): void {
    N.set(1);
  }
}
function go(h: Hit): void {
  h.hit();
}
async function w(): Promise<void> {
  go(new K());
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_a_dyn
// error: const_through_a_dyn.fsh:9:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 17: this can run on another thread, beside the rest of the program, and reads it through 'w -> K.hit'
const N: Cell<i64> = new Cell<i64>(0);
interface Hit {
  hit(): void;
}
class K implements Hit {
  hit(): void {
    N.set(1);
  }
}
async function w(hs: Dyn<Hit>[]): Promise<void> {
  for (const h of hs) h.hit();
}
async function main(): Promise<void> throws TaskPanic {
  const hs: Dyn<Hit>[] = [new K()];
  await spawn(w(hs)).join();
}
// case: const_through_a_stored_callable
// error: const_through_a_stored_callable.fsh:11:7: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 14: this can run on another thread, beside the rest of the program, and reads it through 'w'
const N: Cell<i64> = new Cell<i64>(0);
type F = { f: () => void };
async function w(o: F): Promise<void> {
  o.f();
}
async function main(): Promise<void> throws TaskPanic {
  const o: F = {
    f: () => {
      N.set(1);
    },
  };
  await spawn(w(o)).join();
}
// case: const_through_a_default
// error: const_through_a_default.fsh:4:21: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 11: this can run on another thread, beside the rest of the program, and reads it through 'w -> d'
const N: Cell<i64> = new Cell<i64>(0);
function d(x: i64 = N.get()): i64 {
  return x;
}
async function w(): Promise<void> {
  console.log(d());
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_a_disposer
// error: const_through_a_disposer.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 11: this can run on another thread, beside the rest of the program, and reads it through 'K.[Symbol.dispose]'
const N: Cell<i64> = new Cell<i64>(0);
class K {
  [Symbol.dispose](): void {
    N.set(1);
  }
}
async function w(k: K): Promise<void> {}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w(new K())).join();
}
// case: const_in_a_static_field
// error: const_in_a_static_field.fsh:7:3: error[E0303]: this can run beside another task, so it can't read 'S.n', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 10: this can run on another thread, beside the rest of the program, and reads it through 'w'
class S {
  static readonly n: Cell<i64> = new Cell<i64>(0);
}
async function w(): Promise<void> {
  S.n.set(1);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_lazy
// error: const_lazy.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 8: this can run on another thread, beside the rest of the program, and reads it through 'w'
const N = lazy(() => new Cell<i64>(0));
async function w(): Promise<void> {
  N.set(1);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_through_another_const
// error: const_through_another_const.fsh:4:22: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 9: this can run on another thread, beside the rest of the program, and reads it through 'w -> M'
const N: Cell<i64> = new Cell<i64>(0);
const M = lazy(() => N.get() + 1);
async function w(): Promise<void> {
  console.log(M);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_in_blocking_work
// error: const_in_blocking_work.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 5: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> throws TaskPanic {
  const r = await spawnBlocking(() => {
    N.set(1);
    return 1;
  }).join();
  console.log(r);
}
// case: const_in_a_timer
// error: const_in_a_timer.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 5: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
function main(): void {
  setTimeout(() => {
    N.set(1);
  }, 1);
}
// case: const_in_an_async_timer
// error: const_in_an_async_timer.fsh:7:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 5: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  setTimeout(async () => {
    await sleep(1);
    N.set(1);
  }, 1);
  await sleep(5);
}
// case: const_in_a_task_group
// error: const_in_a_task_group.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 9: this can run on another thread, beside the rest of the program, and reads it through 'w'
const N: Cell<i64> = new Cell<i64>(0);
async function w(): Promise<void> {
  N.set(1);
}
async function main(): Promise<void> {
  await taskGroup(async (g) => {
    g.spawn(w());
  });
}
// case: const_in_an_abort_listener
// error: const_in_an_abort_listener.fsh:7:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 6: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  const s = AbortSignal.timeout(1);
  s.addEventListener("abort", () => {
    N.set(1);
  });
  await sleep(5);
}
// case: const_in_a_signal_listener
// error: const_in_a_signal_listener.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 5: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  process.on("SIGUSR1", () => {
    N.set(1);
  });
  await sleep(5);
}
// case: const_in_a_parallel_map
// error: const_in_a_parallel_map.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 5: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> throws TaskPanic {
  const ys = await parallel([1, 2, 3]).map((x) => {
    N.set(x);
    return x;
  });
  console.log(ys.length);
}
// case: const_in_a_route
// error: const_in_a_route.fsh:7:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 6: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  let app = new Router();
  app.get("/", async (r) => {
    N.set(1);
    return new Response("a");
  });
  spawn(serve({ port: 0 }, app.handler()));
  await sleep(1);
}
// case: const_through_an_async_generator
// error: const_through_an_async_generator.fsh:5:9: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 11: this can run on another thread, beside the rest of the program, and reads it through 'w -> g'
const N: Cell<i64> = new Cell<i64>(0);
async function* g(): AsyncGenerator<i64> {
  yield N.get();
}
async function w(): Promise<void> {
  for await (const x of g()) console.log(x);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_in_a_promise_given_to_a_task
// error: const_in_a_promise_given_to_a_task.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 12: this can run on another thread, beside the rest of the program, and reads it through 'w -> a'
const N: Cell<i64> = new Cell<i64>(0);
async function a(): Promise<void> {
  N.set(1);
}
async function w(p: Promise<void>): Promise<void> {
  await p;
}
async function main(): Promise<void> throws TaskPanic {
  const p = a();
  await spawn(w(p)).join();
}
// case: const_through_equals
// error: const_through_equals.fsh:7:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 17: this can run on another thread, beside the rest of the program, and reads it through 'K.equals'
const N: Cell<i64> = new Cell<i64>(0);
class K {
  v: i64 = 0;
  equals(o: Ref<K>): boolean {
    N.set(1);
    return this.v === o.v;
  }
}
async function w(): Promise<void> {
  const a = new K();
  const b = new K();
  console.log(a === b);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_in_an_async_callback_giving_nothing
// error: const_in_an_async_callback_giving_nothing.fsh:9:7: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 7: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
type F = { f: () => void };
async function main(): Promise<void> {
  const o: F = {
    f: async () => {
      await sleep(1);
      N.set(1);
    },
  };
  o.f();
  await sleep(5);
}
// case: const_in_an_actor
// error: const_in_an_actor.fsh:7:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 4: this can run on another thread, beside the rest of the program, and reads it through 'Q state.hit'
const N: Cell<i64> = new Cell<i64>(0);
@actor
class Q {
  hit(): i64 {
    N.set(1);
    return 1;
  }
}
async function main(): Promise<void> {
  const q = new Q();
  console.log(await q.hit());
}
// case: const_in_a_supervised_task
// error: const_in_a_supervised_task.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 4: this can run on another thread, beside the rest of the program, and reads it through 'w'
const N: Cell<i64> = new Cell<i64>(0);
async function w(): Promise<void> {
  N.set(1);
}
async function main(): Promise<void> throws TaskPanic {
  await supervise(() => w(), { restart: "never" });
}
// case: const_in_a_disposer_of_a_tasks_result
// error: const_in_a_disposer_of_a_tasks_result.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 13: this can run on another thread, beside the rest of the program, and reads it through 'w -> K.[Symbol.dispose]'
const N: Cell<i64> = new Cell<i64>(0);
class K {
  [Symbol.dispose](): void {
    N.set(1);
  }
}
async function w(): Promise<K> {
  return new K();
}
async function main(): Promise<void> {
  spawn(w());
  await sleep(2);
}
// case: const_in_a_panic_hook
// error: const_in_a_panic_hook.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 5: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
function main(): void {
  setPanicHook((i) => {
    N.set(1);
  });
  setTimeout(() => {
    const xs: i64[] = [];
    console.log(xs[xs.length]);
  }, 1);
}
// case: const_through_an_array_of_callables
// error: const_through_an_array_of_callables.fsh:11:9: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 9: this can run on another thread, beside the rest of the program, and reads it through 'w'
const N: Cell<i64> = new Cell<i64>(0);
async function w(o: (() => void)[]): Promise<void> {
  for (const f of o) f();
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(
    w([
      () => {
        N.set(1);
      },
    ]),
  ).join();
}
// case: const_through_a_race
// error: const_through_a_race.fsh:5:3: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 10: this can run on another thread, beside the rest of the program, and reads it through 'a'
const N: Cell<i64> = new Cell<i64>(0);
async function a(): Promise<i64> {
  N.set(1);
  return 1;
}
async function main(): Promise<void> throws TaskPanic {
  const t = spawn(
    (async () => {
      const x = await Promise.race([a(), a()]);
      console.log(x);
    })(),
  );
  await t.join();
}
// case: const_through_using
// error: const_through_using.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 13: this can run on another thread, beside the rest of the program, and reads it through 'K.[Symbol.dispose]'
const N: Cell<i64> = new Cell<i64>(0);
class K {
  [Symbol.dispose](): void {
    N.set(1);
  }
}
async function w(): Promise<void> {
  using k = new K();
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_without_tasks
// expect: 1 1
const N: Cell<i64> = new Cell<i64>(0);
class D {
  n: i64 = 1;
}
const X: Rc<D> = new Rc(new D());
function main(): void {
  N.set(N.get() + 1);
  console.log(N.get(), X.clone().n);
}
// case: const_in_mains_own_task
// expect: 3
const N: Cell<i64> = new Cell<i64>(0);
async function w(): Promise<void> {
  N.set(N.get() + 1);
}
async function main(): Promise<void> {
  await w();
  await Promise.all([w(), w()]);
  console.log(N.get());
}
// case: const_beside_tasks_not_reading_it
// expect: 2
const N: Cell<i64> = new Cell<i64>(0);
async function w(): Promise<i64> {
  return 2;
}
async function main(): Promise<void> throws TaskPanic {
  N.set(await spawn(w()).join());
  console.log(N.get());
}
// case: const_beside_timers_not_reading_it
// expect: t
// expect: 3
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  setTimeout(() => {
    console.log("t");
  }, 1);
  setTimeout(async () => {
    await sleep(1);
  }, 1);
  N.set(3);
  await sleep(20);
  console.log(N.get());
}
// case: const_that_tasks_may_share
// expect: 1 1
// expect: 1
class D {
  n: i64 = 1;
}
const A = new Atomic(0);
const L = new Lock({ n: 0 });
const S = shared(new D());
const P = { a: 1, b: ["x"] };
async function w(): Promise<void> {
  A.add(1);
  console.log(P.b.length, S.clone().n);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
  console.log(A.load());
}
// case: const_in_a_callback_only_main_calls
// expect: 1
// expect: 5
const N: Cell<i64> = new Cell<i64>(0);
function each(xs: i64[], f: (x: i64) => void): void {
  for (const x of xs) f(x);
}
async function w(): Promise<void> {
  each([1], (x) => {
    console.log(x);
  });
}
async function main(): Promise<void> throws TaskPanic {
  each([5], (x) => {
    N.set(x);
  });
  await spawn(w()).join();
  console.log(N.get());
}
// case: const_in_a_disposer_only_main_runs
// expect: w
// expect: 1
const N: Cell<i64> = new Cell<i64>(0);
class K {
  [Symbol.dispose](): void {
    N.set(1);
  }
}
async function w(): Promise<void> {
  console.log("w");
}
async function main(): Promise<void> throws TaskPanic {
  {
    const k = new K();
  }
  await spawn(w()).join();
  console.log(N.get());
}
// case: const_in_a_promise_only_main_awaits
// expect: t
const N: Cell<i64> = new Cell<i64>(0);
async function a(): Promise<void> {
  N.set(1);
}
async function main(): Promise<void> {
  const p: Promise<void> = a();
  setTimeout(async () => {
    await sleep(1);
    console.log("t");
  }, 1);
  await p;
  await sleep(10);
}
// case: const_in_a_callable_only_main_calls
// expect: t
const N: Cell<i64> = new Cell<i64>(0);
type F = { f: () => void };
async function main(): Promise<void> {
  const o: F = {
    f: () => {
      N.set(1);
    },
  };
  setTimeout(() => {
    console.log("t");
  }, 1);
  o.f();
  await sleep(10);
}
// case: const_in_a_command_beside_a_file_read
// expect: true
// expect: 1
import { readFile } from "node:fs/promises";
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  const commands = new Map<string, () => void>([
    [
      "add",
      () => {
        N.set(N.get() + 1);
      },
    ],
  ]);
  const add = commands.get("add");
  if (add !== undefined) add();
  try {
    const text = await readFile("/etc/hosts", "utf8");
    console.log(text.length > 0);
  } catch (e) {
    console.log("no file");
  }
  console.log(N.get());
}
// case: const_in_an_async_command_beside_a_timer
// expect: t
// expect: 1
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  const commands = new Map<string, () => Promise<void>>([
    [
      "add",
      async () => {
        N.set(N.get() + 1);
      },
    ],
  ]);
  setTimeout(async () => {
    console.log("t");
  }, 1);
  const add = commands.get("add");
  if (add !== undefined) await add();
  await sleep(10);
  console.log(N.get());
}
// case: const_in_a_callback_of_a_type_a_task_calls
// expect: task
// expect: 1
const N: Cell<i64> = new Cell<i64>(0);
async function w(f: () => void): Promise<void> {
  f();
}
async function main(): Promise<void> throws TaskPanic {
  const mine: (() => void)[] = [
    () => {
      N.set(1);
    },
  ];
  await spawn(w(() => console.log("task"))).join();
  for (const f of mine) f();
  console.log(N.get());
}
// case: const_in_an_exit_listener_without_tasks
// expect: 0
// expect: 1
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  process.on("exit", (_code) => {
    N.set(1);
    console.log(N.get());
  });
  console.log(N.get());
}
// case: const_in_an_abort_listener_without_tasks
// expect: 1
const N: Cell<i64> = new Cell<i64>(0);
async function main(): Promise<void> {
  const c = new AbortController();
  c.signal.addEventListener("abort", () => {
    N.set(1);
  });
  c.abort();
  console.log(N.get());
}
// case: const_in_an_exit_listener_a_task_runs
// error: const_in_an_exit_listener_a_task_runs.fsh:9:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
// note: 8: this can run on another thread, beside the rest of the program
const N: Cell<i64> = new Cell<i64>(0);
async function w(): Promise<void> {
  process.exit(0);
}
async function main(): Promise<void> throws TaskPanic {
  process.on("exit", (_code) => {
    N.set(1);
  });
  await spawn(w()).join();
}
// case: const_through_a_callable_another_function_adds
// error: const_through_a_callable_another_function_adds.fsh:6:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
type Hooks = { all: (() => void)[] };
const N: Cell<i64> = new Cell<i64>(0);
function add(hooks: Mut<Hooks>): void {
  hooks.all.push(() => {
    N.set(1);
  });
}
async function w(hooks: Hooks): Promise<void> {
  for (const f of hooks.all) f();
}
async function main(): Promise<void> throws TaskPanic {
  let hooks: Hooks = { all: [] };
  add(hooks);
  await spawn(w(hooks)).join();
}
// case: const_through_a_callable_sent_on_a_channel
// error: const_through_a_callable_sent_on_a_channel.fsh:11:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task
const N: Cell<i64> = new Cell<i64>(0);
async function w(c: Channel<() => void>): Promise<void> {
  const f = await c.receive();
  if (f !== undefined) f();
}
async function main(): Promise<void> {
  const c = new Channel<() => void>(2);
  spawn(w(c.clone()));
  await c.send(() => {
    N.set(1);
  });
  await sleep(1);
}
// case: const_of_a_std_class_in_a_task
// error: const_of_a_std_class_in_a_task.fsh:5:15: error[E0303]: this can run beside another task, so it can't read 'SEEN', whose type 'PersistentList<i64>' only one thread may use; make one in each task
import { PersistentList } from "std:collections";
const SEEN = new PersistentList<i64>();
async function w(): Promise<void> {
  console.log(SEEN.length);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_holding_a_std_class_in_a_task
// error: const_holding_a_std_class_in_a_task.fsh:8:15: error[E0303]: this can run beside another task, so it can't read 'S', whose 'PersistentList<i64>' only one thread may use; make one in each task
import { PersistentList } from "std:collections";
class State {
  seen: PersistentList<i64> = new PersistentList<i64>();
}
const S = new State();
async function w(): Promise<void> {
  console.log(S.seen.length);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_in_a_callable_given_to_a_setter
// error: const_in_a_callable_given_to_a_setter.fsh:18:5: error[E0303]: this can run beside another task, so it can't read 'N', whose 'Cell<i64>' changes without a lock
const N: Cell<i64> = new Cell<i64>(0);
class Hooks {
  private list: (() => void)[] = [];
  set hook(f: () => void) {
    this.list.push(f);
  }
  run(): void {
    for (const f of this.list) f();
  }
}
async function w(h: Hooks): Promise<void> {
  h.run();
}
async function main(): Promise<void> throws TaskPanic {
  let h = new Hooks();
  h.hook = () => {
    N.set(1);
  };
  await spawn(w(h)).join();
}
