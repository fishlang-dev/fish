// A Map many tasks read and write at once: its entries are spread over shards by their key's
// hash, each under a lock of its own, so tasks working in different shards never wait for one
// another. Nothing is lent out past a shard's lock: 'get' gives a clone, and 'with' and 'update'
// run a callback on the value while the lock is held, which can't 'await'.
class ConcurrentMap<K, V> {
  private shards: RwLock<Map<K, V>>[] = [];
  constructor(options?: { shards?: i64 }) {
    const n =
      options === undefined || options.shards === undefined
        ? 16
        : options.shards;
    // Fewer than one shard is one.
    for (let i = 0; i < n || i === 0; i++)
      this.shards.push(new RwLock(new Map<K, V>()));
  }
  private shardOf(k: Ref<K>): usize {
    return (__keyHash(k.clone()) % (this.shards.length as u64)) as usize;
  }
  get(k: K): V | undefined {
    return this.shards[this.shardOf(k)].read((m): V | undefined => {
      const found = m.get(k);
      if (found === undefined) return undefined;
      return found.clone();
    });
  }
  has(k: K): boolean {
    return this.shards[this.shardOf(k)].read((m) => m.has(k));
  }
  set(k: K, v: V): void {
    this.shards[this.shardOf(k)].update((m) => {
      m.set(k, v);
    });
  }
  delete(k: K): boolean {
    return this.shards[this.shardOf(k)].update((m) => m.delete(k));
  }
  // Every shard's count, each read under its own lock, so not one moment's.
  get size(): usize {
    let n: usize = 0;
    for (const s of this.shards) n += s.read((m) => m.size);
    return n;
  }
  // What 'fn' gives from the key's value, read in place, or undefined when the key is absent.
  with<R>(k: K, fn: (v: Ref<V>) => R): R | undefined {
    return this.shards[this.shardOf(k)].read((m): R | undefined => {
      const found = m.get(k);
      if (found === undefined) return undefined;
      return fn(found);
    });
  }
  // Changes the key's value in place; false when the key is absent.
  update(k: K, fn: (v: Mut<V>) => void): boolean {
    return this.shards[this.shardOf(k)].update((m) =>
      m.update(k, (v) => fn(v)),
    );
  }
  // Changes the key's value in place, or adds 'value' when the key is absent, in one hold of the lock.
  upsert(k: K, value: V, fn: (v: Mut<V>) => void): void {
    this.shards[this.shardOf(k)].update((m) => {
      if (!m.update(k.clone(), (v) => fn(v))) m.set(k, value);
    });
  }
}
