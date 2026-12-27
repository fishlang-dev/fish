// Settings a cache takes, as lru-cache's do: the most entries it keeps, past which the least
// recently used goes, and how many milliseconds an entry lives; 0 means no limit for either.
export type CacheOptions = { max?: i64; ttl?: i64 };

type CacheEntry<V> = { value: V; expires: i64 };
// A key being loaded by getOrSetAsync: done closes when that load ends, either way; gen tells a
// waiter whether the load it waited on is the one still recorded, so it takes over a dropped one.
type CacheLoad = { gen: i64; done: Channel<boolean> };
type CacheState<K, V> = {
  entries: Map<K, CacheEntry<V>>;
  loads: Map<K, CacheLoad>;
  gen: i64;
  sweepAt: usize;
};
// A value the cache held, wrapped so one that is itself null isn't taken for a miss.
type CacheHit<V> = { value: V };
// What a getOrSetAsync caller found: the value, or the load to wait for, or neither, when it loads.
type CacheLook<V> = { hit: CacheHit<V> | undefined; wait: CacheLoad | null };

// Closes a load's channel when the load ends, finished or dropped, so its waiters wake.
class CacheLoadDone {
  private done: Channel<boolean>;
  constructor(done: Channel<boolean>) {
    this.done = done;
  }
  [Symbol.dispose](): void {
    this.done.close();
  }
}

// Values by key in process memory, as lru-cache's LRUCache keeps them: past max entries the least
// recently read or written goes, and an entry older than its ttl is gone. Reads hand out clones;
// share one between tasks with shared(). getOrSet and getOrSetAsync run one load per key at a time,
// so callers missing the same key together wait for the first's value rather than load it again.
export class Cache<K, V> {
  private state: Lock<CacheState<K, V>> = new Lock<CacheState<K, V>>({
    entries: new Map<K, CacheEntry<V>>(),
    loads: new Map<K, CacheLoad>(),
    gen: 0,
    sweepAt: 1024,
  });
  readonly max: i64;
  readonly ttl: i64;
  constructor(options?: CacheOptions) {
    const max =
      options === undefined || options.max === undefined ? 0 : options.max;
    const ttl =
      options === undefined || options.ttl === undefined ? 0 : options.ttl;
    this.max = max < 0 ? 0 : max;
    this.ttl = ttl < 0 ? 0 : ttl;
  }

  // The key's value, now the most recently used, or undefined when it is absent or expired.
  get(key: K): V | undefined {
    const now = Date.now();
    const had = this.state.update((s): CacheHit<V> | undefined =>
      Cache.read(s, key, now),
    );
    return had === undefined ? undefined : had.value;
  }

  // Whether the key holds a live value; it doesn't count as a use.
  has(key: K): boolean {
    const now = Date.now();
    return this.state.update((s): boolean => {
      const e = s.entries.get(key);
      return e !== undefined && (e.expires === 0 || e.expires > now);
    });
  }

  // Stores the value as the most recently used, living ttl milliseconds, the cache's by default.
  set(key: K, value: V, options?: { ttl?: i64 }): void {
    const ttl =
      options === undefined || options.ttl === undefined
        ? this.ttl
        : options.ttl;
    const max = this.max;
    const now = Date.now();
    this.state.update((s) => {
      Cache.store(s, key, value, ttl, max, now);
    });
  }

  delete(key: K): boolean {
    return this.state.update((s) => s.entries.delete(key));
  }

  clear(): void {
    this.state.update((s) => {
      s.entries.clear();
    });
  }

  // Entries held, expired ones not yet dropped included.
  get size(): usize {
    return this.state.update((s) => s.entries.size);
  }

  // The key's value, or what loader gives, stored first. The loader runs under the cache's lock, so
  // it runs once however many callers miss together, and mustn't use the cache itself.
  // ponytail: one lock for every key, so a slow loader stalls the whole cache; use getOrSetAsync then.
  getOrSet(key: K, loader: () => V): V {
    const ttl = this.ttl;
    const max = this.max;
    const now = Date.now();
    return this.state.update((s): V => {
      const had = Cache.read(s, key.clone(), now);
      if (had !== undefined) return had.value;
      const value = loader();
      Cache.store(s, key, value.clone(), ttl, max, now);
      return value;
    });
  }

  // The key's value, or what pending gives once awaited, stored first. A promise runs only once
  // awaited, so pass the load unstarted, as in 'cache.getOrSetAsync(id, loadUser(id))': it runs
  // only on a miss, and while one caller's load runs, others missing the key wait for its value
  // instead of running theirs. A load dropped before it ends hands the key to a waiter's own load.
  async getOrSetAsync(key: K, pending: Promise<V>): Promise<V> {
    while (true) {
      const now = Date.now();
      const look = this.state.update((s): CacheLook<V> => {
        const had = Cache.read(s, key.clone(), now);
        if (had !== undefined) return { hit: had, wait: null };
        const load = s.loads.get(key.clone());
        if (load !== undefined)
          return {
            hit: undefined,
            wait: { gen: load.gen, done: load.done.clone() },
          };
        s.gen += 1;
        s.loads.set(key.clone(), { gen: s.gen, done: new Channel<boolean>(1) });
        return { hit: undefined, wait: null };
      });
      const hit = look.hit;
      if (hit !== undefined) return hit.value;
      const wait = look.wait;
      if (wait === null) break;
      await wait.done.receive();
      // The load waited on was dropped: the first waiter back takes the key over.
      const gen = wait.gen;
      this.state.update((s) => {
        const load = s.loads.get(key.clone());
        if (load !== undefined && load.gen === gen) s.loads.delete(key.clone());
      });
    }
    const done = this.state.update((s) =>
      s.loads.get(key.clone())!.done.clone(),
    );
    using _closed = new CacheLoadDone(done);
    const value = await pending;
    const ttl = this.ttl;
    const max = this.max;
    const now = Date.now();
    const kept = value.clone();
    this.state.update((s) => {
      s.loads.delete(key.clone());
      Cache.store(s, key.clone(), kept, ttl, max, now);
    });
    return value;
  }

  private static read<K, V>(
    s: Mut<CacheState<K, V>>,
    key: K,
    now: i64,
  ): CacheHit<V> | undefined {
    const e = s.entries.get(key.clone());
    if (e === undefined) return undefined;
    if (e.expires !== 0 && e.expires <= now) {
      s.entries.delete(key);
      return undefined;
    }
    // Set again to move it last in the Map's order, which is least to most recently used.
    const entry = s.entries.get(key.clone())!.clone();
    s.entries.delete(key.clone());
    const value = entry.value.clone();
    s.entries.set(key, entry);
    return { value };
  }

  private static store<K, V>(
    s: Mut<CacheState<K, V>>,
    key: K,
    value: V,
    ttl: i64,
    max: i64,
    now: i64,
  ): void {
    s.entries.delete(key.clone());
    s.entries.set(key, { value, expires: ttl > 0 ? now + ttl : 0 });
    if (s.entries.size >= s.sweepAt) {
      let stale: K[] = [];
      for (const [k, e] of s.entries) {
        if (e.expires !== 0 && e.expires <= now) stale.push(k.clone());
      }
      for (const k of stale) s.entries.delete(k.clone());
      s.sweepAt = s.entries.size * 2 < 1024 ? 1024 : s.entries.size * 2;
    }
    while (max > 0 && s.entries.size > (max as usize)) {
      let oldest: K | undefined = undefined;
      for (const k of s.entries.keys()) {
        oldest = k.clone();
        break;
      }
      if (oldest === undefined) break;
      s.entries.delete(oldest);
    }
  }
}
