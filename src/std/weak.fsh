// WeakMap and WeakSet, written over their keys' Rc as `WeakMap<Rc<K>, V>` and `WeakSet<Rc<K>>`
// and declared over what the Rc holds, so a key can be downgraded. An entry is found by its key's
// identity and holds a Weak to it, which keeps the block, and so the identity, from being reused.
// Once the key's last Rc is gone nothing can reach its entry, and `set` and `add` sweep such
// entries out, dropping their values, each time the collection has doubled since the last sweep.

// An Rc's identity: the address of the block its handle points at.
function __rcIdentity<K>(r: Ref<Rc<K>>): u64 {
  return unsafe { (ptrOf(r) as Ptr<u64>).read() };
}

// The size a weak collection sweeps at next: twice what the last sweep kept, and at least 8.
function __weakSweepAt(kept: usize): usize {
  return kept * 2 > 8 ? kept * 2 : 8;
}

type __WeakEntry<K, V> = { id: u64; key: Weak<K>; value: V };

// Entries in a dense array, each one's place kept by its key's identity; one removed takes the
// last one's place.
class WeakMap<K, V> {
  #places: Map<u64, usize> = new Map<u64, usize>();
  #entries: __WeakEntry<K, V>[] = [];
  #sweepAt: usize = 8;

  get(key: Ref<Rc<K>>): Ref<V> | undefined {
    const at = this.#places.get(__rcIdentity(key));
    if (at === undefined) return undefined;
    const entry: Ref<__WeakEntry<K, V>> = this.#entries[at];
    return entry.value;
  }
  has(key: Ref<Rc<K>>): boolean {
    return this.#places.has(__rcIdentity(key));
  }
  set(this: Mut<this>, key: Ref<Rc<K>>, value: V): void {
    const id = __rcIdentity(key);
    const at = this.#places.get(id);
    if (at !== undefined) {
      this.#entries[at].value = value;
      return;
    }
    if (this.#entries.length >= this.#sweepAt) this.#sweep();
    this.#places.set(id, this.#entries.length);
    this.#entries.push({ id, key: key.downgrade(), value });
  }
  delete(this: Mut<this>, key: Ref<Rc<K>>): boolean {
    const at = this.#places.get(__rcIdentity(key));
    if (at === undefined) return false;
    this.#remove(at);
    return true;
  }
  #remove(this: Mut<this>, at: usize): void {
    this.#places.delete(this.#entries[at].id);
    const last = this.#entries.pop()!;
    if (at === this.#entries.length) return;
    this.#places.set(last.id, at);
    this.#entries[at] = last;
  }
  // From the end, so an entry moved into a removed one's place was looked at already.
  #sweep(this: Mut<this>): void {
    for (let i = this.#entries.length; i > 0; i--) if (this.#entries[i - 1].key.upgrade() === null) this.#remove(i - 1);
    this.#sweepAt = __weakSweepAt(this.#entries.length);
  }
}

class WeakSet<K> {
  #keys: Map<u64, Weak<K>> = new Map<u64, Weak<K>>();
  #sweepAt: usize = 8;

  has(key: Ref<Rc<K>>): boolean {
    return this.#keys.has(__rcIdentity(key));
  }
  add(this: Mut<this>, key: Ref<Rc<K>>): void {
    const id = __rcIdentity(key);
    if (this.#keys.has(id)) return;
    if (this.#keys.size >= this.#sweepAt) this.#sweep();
    this.#keys.set(id, key.downgrade());
  }
  delete(this: Mut<this>, key: Ref<Rc<K>>): boolean {
    return this.#keys.delete(__rcIdentity(key));
  }
  #sweep(this: Mut<this>): void {
    let gone: u64[] = [];
    for (const [id, k] of this.#keys) if (k.upgrade() === null) gone.push(id);
    for (const id of gone) this.#keys.delete(id);
    this.#sweepAt = __weakSweepAt(this.#keys.size);
  }
}
