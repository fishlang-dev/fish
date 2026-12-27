// What a pool makes its values with, as generic-pool's factory: create opens a new one, and
// validate, when given, says whether an idle one is still good before it is handed out. A value
// is destroyed by being dropped, so its own [Symbol.dispose] closes it.
export interface PoolFactory<T> {
  create(): Promise<T>;
  validate?(value: Ref<T>): Promise<boolean>;
}

// The most values out of the pool at once, 10 by default, and how many milliseconds one may sit
// idle before it is dropped instead of reused, 0 for no limit.
export type PoolOptions = { max?: i64; idleTimeout?: i64 };

type PoolIdle<T> = { value: T; since: i64 };
type PoolState<T> = { gate: Semaphore; idle: PoolIdle<T>[]; idleTimeout: i64 };

// Takes the idle values older than the timeout out of the pool, oldest first, for the caller to
// drop outside the lock.
function poolExpired<T>(
  idle: Mut<PoolIdle<T>[]>,
  timeout: i64,
  now: i64,
): PoolIdle<T>[] {
  let n = 0;
  if (timeout > 0) {
    while (n < idle.length && now - idle[n].since > timeout) n++;
  }
  return idle.splice(0, n as i64);
}

// A value taken from a pool, with its turn: dropping the guard, at the end of its scope or of a
// 'using', puts the value back as the most recently used idle one and frees the turn.
export class PoolGuard<T> {
  // One value until it goes back or is discarded; an array so it can be moved out.
  private held: T[];
  private state: shared<PoolState<T>>;
  private permit: Permit;

  constructor(value: T, state: shared<PoolState<T>>, permit: Permit) {
    this.held = [value];
    this.state = state;
    this.permit = permit;
  }

  get(this: Ref<this>): Ref<T> {
    return this.held[0];
  }

  mut(this: Mut<this>): Mut<T> {
    return this.held[0];
  }

  // Drops the value now instead of returning it, for one that broke; the turn frees with the guard.
  discard(this: Mut<this>): void {
    this.held.pop();
  }

  [Symbol.dispose](this: Mut<this>): void {
    if (this.held.length === 0) return;
    const value = this.held.pop() as T;
    const now = Date.now();
    const _stale = this.state.update((s): PoolIdle<T>[] => {
      s.idle.push({ value: value, since: now });
      return poolExpired(s.idle, s.idleTimeout, now);
    });
  }
}

// Reusable values, connections chiefly, as generic-pool keeps them: acquire hands out an idle one
// the factory validates, or creates one, with at most max out at once; past that a caller waits
// for a guard to drop. Clones share the pool.
// ponytail: idle values past the timeout are dropped when the pool is next used, not on a timer.
export class Pool<T> {
  private factory: Dyn<PoolFactory<T>>;
  private state: shared<PoolState<T>>;
  readonly max: i64;

  constructor(factory: Dyn<PoolFactory<T>>, options?: PoolOptions) {
    const max =
      options === undefined || options.max === undefined ? 10 : options.max;
    const idleTimeout =
      options === undefined || options.idleTimeout === undefined
        ? 0
        : options.idleTimeout;
    const most = max < 1 ? 1 : max;
    this.max = most;
    this.factory = factory;
    this.state = shared<PoolState<T>>({
      gate: new Semaphore(most),
      idle: [],
      idleTimeout: idleTimeout < 0 ? 0 : idleTimeout,
    });
  }

  // A value to use, waiting for a turn when max are out: the most recently returned idle one that
  // passes validate, or a new one from create. Idle ones failing validate are dropped.
  async acquire(this: Ref<this>): Promise<PoolGuard<T>> {
    const state = this.state.clone();
    const permit = await state.gate.acquire();
    while (true) {
      const now = Date.now();
      const _stale = state.update((s): PoolIdle<T>[] =>
        poolExpired(s.idle, s.idleTimeout, now),
      );
      const idle = state.update((s) => s.idle.pop());
      if (idle === null) break;
      let ok = true;
      if (this.factory.validate !== undefined)
        ok = await this.factory.validate(idle.value);
      if (ok) return new PoolGuard<T>(idle.value, state, permit);
    }
    const created = await this.factory.create();
    return new PoolGuard<T>(created, state, permit);
  }

  // Another handle on the same pool, sharing its values, turns and factory.
  clone(this: Ref<this>): Pool<T> {
    let p = new Pool<T>(this.factory.clone(), { max: this.max });
    p.state = this.state.clone();
    return p;
  }

  // Values waiting in the pool, expired ones not yet dropped included.
  get idle(): usize {
    return this.state.update((s) => s.idle.length);
  }

  // Turns free now: max less the guards out.
  get available(): i64 {
    return this.state.gate.available();
  }
}
