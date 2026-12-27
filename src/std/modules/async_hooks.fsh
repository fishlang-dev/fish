declare function fsh_rt_context_get(): i64;
declare function fsh_rt_context_enter(): i64;
declare function fsh_rt_context_leave(saved: i64): void;
declare function fsh_rt_context_parent(id: i64): i64;
declare function fsh_rt_context_live(id: i64): i32;

// Node's AsyncLocalStorage: a value for the code a 'run' calls, and every task spawned under it,
// which keeps it across its awaits. Each run is a context of the task's, made under the one it ran
// in, so a store a nested run doesn't set is still seen; the runtime holds a context while a task
// runs in it, and the stores here are kept by context until nothing does. The checker refuses a
// store type that neither copies nor is shared, since 'getStore' gives a copy. It hands an async
// arrow's Promise to __runAsync or __runAsyncVoid, which await it inside the run, and refuses any
// other callback giving a Promise, which would run only once awaited, after the run had ended.
export class AsyncLocalStorage<T> {
  private held: Lock<{ stores: Map<i64, T>; swept: i64 }>;
  constructor() {
    this.held = new Lock<{ stores: Map<i64, T>; swept: i64 }>({
      stores: new Map<i64, T>(),
      swept: 0,
    });
  }
  run<R = void>(store: T, fn: () => R): R {
    const saved = unsafe { fsh_rt_context_get() };
    const id = this.enter(store);
    // Returned straight from the call, since a callback giving nothing has no value to hold.
    try {
      return fn();
    } finally {
      this.leave(saved, id);
    }
  }
  // 'run' given an async callback, its Promise awaited in the store's context. Runs awaited
  // together in one task, as by Promise.all, take turns in the task's one context.
  // ponytail: such interleaving is caught only when a run ends in another's context; give each
  // child of a combined await a context of its own if spawning each run proves too awkward.
  async __runAsync<R>(store: T, job: Promise<R>): Promise<R> {
    const saved = unsafe { fsh_rt_context_get() };
    const id = this.enter(store);
    const out = await job;
    this.ended(saved, id);
    return out;
  }
  async __runAsyncVoid(store: T, job: Promise<void>): Promise<void> {
    const saved = unsafe { fsh_rt_context_get() };
    const id = this.enter(store);
    await job;
    this.ended(saved, id);
  }
  private ended(saved: i64, id: i64): void {
    assert(
      unsafe { fsh_rt_context_get() } === id,
      "AsyncLocalStorage runs awaited together in one task, as by Promise.all, would see each other's stores; spawn each one as a task of its own",
    );
    this.leave(saved, id);
  }
  private enter(store: T): i64 {
    const id = unsafe { fsh_rt_context_enter() };
    this.held.update((s) => {
      s.stores.set(id, store);
    });
    return id;
  }
  private leave(saved: i64, id: i64): void {
    unsafe {
      fsh_rt_context_leave(saved);
    }
    const live = unsafe { fsh_rt_context_live(id) } !== 0;
    this.held.update((s) => {
      if (!live) s.stores.delete(id);
      // A store a spawned task still held at the run's end goes once the table has doubled since
      // the last look, so the looking stays in proportion to the runs.
      if ((s.stores.size as i64) <= s.swept * 2 + 8) return;
      let dead: i64[] = [];
      for (const k of s.stores.keys())
        if (unsafe { fsh_rt_context_live(k) } === 0) dead.push(k);
      for (const k of dead) s.stores.delete(k);
      s.swept = s.stores.size as i64;
    });
  }
  // A copy of the store of the innermost run of this storage that the current code is under.
  getStore(): T | undefined {
    let id = unsafe { fsh_rt_context_get() };
    return this.held.update((s): T | undefined => {
      while (id !== 0) {
        const v = s.stores.get(id);
        if (v !== null) return v.clone();
        // A run whose store is null hides the one around it.
        if (s.stores.has(id)) return undefined;
        id = unsafe { fsh_rt_context_parent(id) };
      }
      return undefined;
    });
  }
}
