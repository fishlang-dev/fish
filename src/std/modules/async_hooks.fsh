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

type ScopeIds = {
  executionId: i64;
  triggerId: i64;
};

type HookState = {
  nextId: i64;
  scopes: Map<i64, ScopeIds>;
  snapshots: Map<i64, i64>;
  swept: i64;
};

const HOOK_STATE = new Lock<HookState>({
  nextId: 1,
  scopes: new Map<i64, ScopeIds>(),
  snapshots: new Map<i64, i64>(),
  swept: 0,
});

function currentScopeIds(): ScopeIds {
  let id = unsafe { fsh_rt_context_get() };
  return HOOK_STATE.update((s): ScopeIds => {
    while (id !== 0) {
      const found = s.scopes.get(id);
      if (found !== undefined) {
        return { executionId: found.executionId, triggerId: found.triggerId };
      }
      id = unsafe { fsh_rt_context_parent(id) };
    }
    return { executionId: 1, triggerId: 0 };
  });
}

// The async ID of the current execution context (1 at the root).
export function executionAsyncId(): i64 {
  return currentScopeIds().executionId;
}

// The async ID of the resource that triggered the current execution context (0 at the root).
export function triggerAsyncId(): i64 {
  return currentScopeIds().triggerId;
}

// Captures the current runtime context chain by creating a retained child context and
// restoring the task's active context without releasing the captured child.
function captureContext(): i64 {
  const prev = unsafe { fsh_rt_context_get() };
  const child = unsafe { fsh_rt_context_enter() };
  unsafe {
    fsh_rt_context_enter();
    fsh_rt_context_leave(prev);
  }
  return child;
}

// Releases a previously captured context without altering the caller's active context.
function releaseContext(ctx: i64): void {
  if (ctx === 0) return;
  const prev = unsafe { fsh_rt_context_get() };
  unsafe {
    fsh_rt_context_enter();
    fsh_rt_context_leave(ctx);
    fsh_rt_context_leave(prev);
  }
}

export type AsyncResourceOptions = {
  triggerAsyncId?: i64;
  requireManualDestroy?: boolean;
};

type EnteredScope = {
  prev: i64;
  scopeCtx: i64;
};

function registerResource(
  type: string,
  trigger: i64,
): { id: i64; triggerId: i64 } throws TypeError | RangeError {
  if (type.length === 0) {
    throw new TypeError("AsyncResource type must be a non-empty string");
  }
  if (trigger < -1) {
    throw new RangeError(
      `Invalid triggerAsyncId: ${String(trigger)}; must be >= -1`,
    );
  }
  const resolvedTrigger = trigger === -1 ? executionAsyncId() : trigger;
  const snapshotCtx = captureContext();
  const id = HOOK_STATE.update((s): i64 => {
    s.nextId += 1;
    const allocated = s.nextId;
    s.snapshots.set(allocated, snapshotCtx);
    return allocated;
  });
  return { id, triggerId: resolvedTrigger };
}

function registerBoundResource(
  type: string,
): { id: i64; triggerId: i64 } throws TypeError {
  if (type.length === 0) {
    throw new TypeError("AsyncResource type must be a non-empty string");
  }
  const resolvedTrigger = executionAsyncId();
  const snapshotCtx = captureContext();
  const id = HOOK_STATE.update((s): i64 => {
    s.nextId += 1;
    const allocated = s.nextId;
    s.snapshots.set(allocated, snapshotCtx);
    return allocated;
  });
  return { id, triggerId: resolvedTrigger };
}

function enterResourceScope(id: i64, triggerId: i64): EnteredScope {
  return HOOK_STATE.update((s): EnteredScope => {
    const prev = unsafe { fsh_rt_context_get() };
    const snap = s.snapshots.get(id);
    const target: i64 = snap !== undefined ? snap : 0;
    unsafe {
      fsh_rt_context_enter();
      fsh_rt_context_leave(target);
    }
    const scopeCtx = unsafe { fsh_rt_context_enter() };
    s.scopes.set(scopeCtx, { executionId: id, triggerId });
    return { prev, scopeCtx };
  });
}

function leaveResourceScope(prev: i64, scopeCtx: i64): void {
  unsafe {
    fsh_rt_context_leave(prev);
  }
  const live = unsafe { fsh_rt_context_live(scopeCtx) } !== 0;
  HOOK_STATE.update((s) => {
    if (!live) s.scopes.delete(scopeCtx);
    if ((s.scopes.size as i64) <= s.swept * 2 + 8) return;
    let dead: i64[] = [];
    for (const k of s.scopes.keys())
      if (unsafe { fsh_rt_context_live(k) } === 0) dead.push(k);
    for (const k of dead) s.scopes.delete(k);
    s.swept = s.scopes.size as i64;
  });
}

function runInIdScope<R = void>(id: i64, triggerId: i64, fn: () => R): R {
  const entered = enterResourceScope(id, triggerId);
  try {
    return fn();
  } finally {
    leaveResourceScope(entered.prev, entered.scopeCtx);
  }
}

function runInIdScopeThrows<R = void, E = Error>(
  id: i64,
  triggerId: i64,
  fn: () => R throws E,
): R throws E {
  const entered = enterResourceScope(id, triggerId);
  try {
    return fn();
  } finally {
    leaveResourceScope(entered.prev, entered.scopeCtx);
  }
}

function runInIdScope1<A, R = void>(
  id: i64,
  triggerId: i64,
  fn: (a: A) => R,
  a: A,
): R {
  const entered = enterResourceScope(id, triggerId);
  try {
    return fn(a);
  } finally {
    leaveResourceScope(entered.prev, entered.scopeCtx);
  }
}

function runInIdScope2<A, B, R = void>(
  id: i64,
  triggerId: i64,
  fn: (a: A, b: B) => R,
  a: A,
  b: B,
): R {
  const entered = enterResourceScope(id, triggerId);
  try {
    return fn(a, b);
  } finally {
    leaveResourceScope(entered.prev, entered.scopeCtx);
  }
}

function runInIdScope3<A, B, C, R = void>(
  id: i64,
  triggerId: i64,
  fn: (a: A, b: B, c: C) => R,
  a: A,
  b: B,
  c: C,
): R {
  const entered = enterResourceScope(id, triggerId);
  try {
    return fn(a, b, c);
  } finally {
    leaveResourceScope(entered.prev, entered.scopeCtx);
  }
}

function destroyResource(id: i64): void {
  HOOK_STATE.update((s) => {
    const ctx = s.snapshots.get(id);
    if (ctx === undefined) return;
    s.snapshots.delete(id);
    releaseContext(ctx);
  });
}

class ResourceHandle {
  id: i64;
  triggerId: i64;

  constructor(id: i64, triggerId: i64) {
    this.id = id;
    this.triggerId = triggerId;
  }

  [Symbol.dispose](): void {
    destroyResource(this.id);
  }
}

function enterHandleScope(handle: Ref<shared<ResourceHandle>>): EnteredScope {
  return enterResourceScope(handle.id, handle.triggerId);
}

function makeBound0<R = void>(
  handle: shared<ResourceHandle>,
  fn: () => R,
): () => R {
  return (): R => {
    const entered = enterHandleScope(handle);
    try {
      return fn();
    } finally {
      leaveResourceScope(entered.prev, entered.scopeCtx);
    }
  };
}

function makeBoundThrows<R = void, E = Error>(
  handle: shared<ResourceHandle>,
  fn: () => R throws E,
): () => R throws E {
  return (): R throws E => {
    const entered = enterHandleScope(handle);
    try {
      return fn();
    } finally {
      leaveResourceScope(entered.prev, entered.scopeCtx);
    }
  };
}

function makeBound1<A, R = void>(
  handle: shared<ResourceHandle>,
  fn: (a: A) => R,
): (a: A) => R {
  return (a: A): R => {
    const entered = enterHandleScope(handle);
    try {
      return fn(a);
    } finally {
      leaveResourceScope(entered.prev, entered.scopeCtx);
    }
  };
}

function makeBound2<A, B, R = void>(
  handle: shared<ResourceHandle>,
  fn: (a: A, b: B) => R,
): (a: A, b: B) => R {
  return (a: A, b: B): R => {
    const entered = enterHandleScope(handle);
    try {
      return fn(a, b);
    } finally {
      leaveResourceScope(entered.prev, entered.scopeCtx);
    }
  };
}

function makeBound3<A, B, C, R = void>(
  handle: shared<ResourceHandle>,
  fn: (a: A, b: B, c: C) => R,
): (a: A, b: B, c: C) => R {
  return (a: A, b: B, c: C): R => {
    const entered = enterHandleScope(handle);
    try {
      return fn(a, b, c);
    } finally {
      leaveResourceScope(entered.prev, entered.scopeCtx);
    }
  };
}

// Node's AsyncResource: captures the current AsyncLocalStorage context snapshot and async IDs
// at construction time and restores them whenever runInAsyncScope or a bound callback executes.
export class AsyncResource {
  private handle: shared<ResourceHandle>;

  constructor(
    type: string,
    triggerAsyncIdOrOptions?: i64 | AsyncResourceOptions,
  ) throws TypeError | RangeError {
    let trigger: i64 = -1;
    if (triggerAsyncIdOrOptions !== undefined) {
      if (typeof triggerAsyncIdOrOptions === "number") {
        trigger = triggerAsyncIdOrOptions;
      } else if (triggerAsyncIdOrOptions.triggerAsyncId !== undefined) {
        trigger = triggerAsyncIdOrOptions.triggerAsyncId!;
      }
    }
    const created = registerResource(type, trigger);
    this.handle = shared<ResourceHandle>(
      new ResourceHandle(created.id, created.triggerId),
    );
  }

  asyncId(): i64 {
    return this.handle.id;
  }

  triggerAsyncId(): i64 {
    return this.handle.triggerId;
  }

  runInAsyncScope<R = void>(fn: () => R): R {
    return runInIdScope<R>(this.handle.id, this.handle.triggerId, fn);
  }

  runInAsyncScopeThrows<R = void, E = Error>(
    fn: () => R throws E,
  ): R throws E {
    return runInIdScopeThrows<R, E>(this.handle.id, this.handle.triggerId, fn);
  }

  runInAsyncScope1<A, R = void>(fn: (a: A) => R, a: A): R {
    return runInIdScope1<A, R>(this.handle.id, this.handle.triggerId, fn, a);
  }

  runInAsyncScope2<A, B, R = void>(fn: (a: A, b: B) => R, a: A, b: B): R {
    return runInIdScope2<A, B, R>(
      this.handle.id,
      this.handle.triggerId,
      fn,
      a,
      b,
    );
  }

  runInAsyncScope3<A, B, C, R = void>(
    fn: (a: A, b: B, c: C) => R,
    a: A,
    b: B,
    c: C,
  ): R {
    return runInIdScope3<A, B, C, R>(
      this.handle.id,
      this.handle.triggerId,
      fn,
      a,
      b,
      c,
    );
  }

  bind<R = void>(fn: () => R): () => R {
    return makeBound0<R>(this.handle.clone(), fn);
  }

  bindThrows<R = void, E = Error>(fn: () => R throws E): () => R throws E {
    return makeBoundThrows<R, E>(this.handle.clone(), fn);
  }

  bind1<A, R = void>(fn: (a: A) => R): (a: A) => R {
    return makeBound1<A, R>(this.handle.clone(), fn);
  }

  bind2<A, B, R = void>(fn: (a: A, b: B) => R): (a: A, b: B) => R {
    return makeBound2<A, B, R>(this.handle.clone(), fn);
  }

  bind3<A, B, C, R = void>(fn: (a: A, b: B, c: C) => R): (a: A, b: B, c: C) => R {
    return makeBound3<A, B, C, R>(this.handle.clone(), fn);
  }

  static bind<R = void>(
    fn: () => R,
    type: string = "bound-anonymous-fn",
  ): (() => R) throws TypeError {
    const created = registerBoundResource(type);
    const handle = shared<ResourceHandle>(
      new ResourceHandle(created.id, created.triggerId),
    );
    return makeBound0<R>(handle, fn);
  }

  static bind1<A, R = void>(
    fn: (a: A) => R,
    type: string = "bound-anonymous-fn",
  ): ((a: A) => R) throws TypeError {
    const created = registerBoundResource(type);
    const handle = shared<ResourceHandle>(
      new ResourceHandle(created.id, created.triggerId),
    );
    return makeBound1<A, R>(handle, fn);
  }

  static bind2<A, B, R = void>(
    fn: (a: A, b: B) => R,
    type: string = "bound-anonymous-fn",
  ): ((a: A, b: B) => R) throws TypeError {
    const created = registerBoundResource(type);
    const handle = shared<ResourceHandle>(
      new ResourceHandle(created.id, created.triggerId),
    );
    return makeBound2<A, B, R>(handle, fn);
  }

  static bind3<A, B, C, R = void>(
    fn: (a: A, b: B, c: C) => R,
    type: string = "bound-anonymous-fn",
  ): ((a: A, b: B, c: C) => R) throws TypeError {
    const created = registerBoundResource(type);
    const handle = shared<ResourceHandle>(
      new ResourceHandle(created.id, created.triggerId),
    );
    return makeBound3<A, B, C, R>(handle, fn);
  }

  emitDestroy(): Ref<this> {
    destroyResource(this.handle.id);
    return this;
  }
}
