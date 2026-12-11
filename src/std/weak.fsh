// WeakMap and WeakSet, written over their keys' Rc as `WeakMap<Rc<K>, V>` and `WeakSet<Rc<K>>`
// and declared over what the Rc holds. An entry is found by its key's identity, and leaves, its
// value dropped, the moment the key's last strong Rc goes: the runtime runs `__weakGone` from its
// Rc release for every key a weak collection watches. The entry leaves before the key's block is
// freed, so the identity it is kept by can't be reused while it is there.

declare function fsh_rt_rc_watch(block: u64, gone: (block: u64) => void): void;

// An Rc's identity: the address of the block its handle points at.
function __rcIdentity<K>(r: Ref<Rc<K>>): u64 {
  return unsafe { (ptrOf(r) as Ptr<u64>).read() };
}

type __WeakEntry<V> = { id: u64; value: V };

// A weak collection's entries, in a dense array with each one's place kept by its key's identity;
// one removed takes the last one's place. Kept in an Rc, which the hooks of its keys reach
// through a Weak, and named by that Rc's identity.
class __WeakTable<V> {
  identity: u64 = 0;
  places: Map<u64, usize> = new Map<u64, usize>();
  entries: __WeakEntry<V>[] = [];

  // The key's entry taken out, for its caller to drop once the table is let go.
  take(this: Mut<this>, id: u64): __WeakEntry<V> | undefined {
    const at = this.places.get(id);
    if (at === undefined) return undefined;
    this.places.delete(id);
    const last = this.entries.pop()!;
    if (at === this.entries.length) return last;
    this.places.set(last.id, at);
    let out = this.entries.splice(at as i64, 1, last);
    return out.pop();
  }

  // The value put under the key, giving back the entry it replaces, or undefined for a new key.
  put(this: Mut<this>, id: u64, value: V): __WeakEntry<V> | undefined {
    const at = this.places.get(id);
    if (at !== undefined) {
      let out = this.entries.splice(at as i64, 1, { id, value });
      return out.pop();
    }
    this.places.set(id, this.entries.length);
    this.entries.push({ id, value });
    return undefined;
  }

  // A table let go stops watching its keys; its values are dropped after this.
  [Symbol.dispose]() {
    for (const e of this.entries) __weakUnwatch(e.id, this.identity);
  }
}

// What a weak collection does as a key it holds loses its last strong Rc.
interface __WeakHook {
  gone(key: u64): void;
}

// A Dyn of this holds a Weak, which the checker lets std's registry keep: a hook is made, run and
// dropped only on the thread its table and keys belong to.
class __WeakTableHook<V> {
  table: Weak<__WeakTable<V>>;
  constructor(table: Weak<__WeakTable<V>>) {
    this.table = table;
  }
  gone(key: u64): void {
    __weakTake(this.table, key);
  }
}

// The key's entry taken out of the table inside its update and dropped after it, since dropping
// its value can let another of the table's keys go.
function __weakTake<V>(table: Ref<Weak<__WeakTable<V>>>, key: u64): void {
  const t = table.upgrade();
  if (t === null) return;
  const _taken = t.update((held): __WeakEntry<V> | undefined => held.take(key));
}

type __WeakWatch = { table: u64; hook: Dyn<__WeakHook> };

// The watchers of each watched key by its identity. An Rc stays on one thread, so a key's
// watchers are added and run there; the lock only guards the map, and is never held while a hook
// runs, as a value a hook drops can let another watched key go.
const __weakWatchers = lazy(
  () => new Lock<Map<u64, __WeakWatch[]>>(new Map<u64, __WeakWatch[]>()),
);

// Run by the runtime as a watched key's last strong Rc goes, before its value is dropped.
function __weakGone(key: u64): void {
  const watchers = __weakWatchers.update((m): __WeakWatch[] => {
    const found = m.get(key);
    m.delete(key);
    if (found === undefined) return [];
    return found;
  });
  for (const w of watchers) w.hook.gone(key);
}

function __weakWatch<V>(key: u64, table: Ref<Rc<__WeakTable<V>>>): void {
  const watch: __WeakWatch = {
    table: __rcIdentity(table),
    hook: new __WeakTableHook<V>(table.downgrade()),
  };
  __weakWatchers.update((m) => {
    const found = m.get(key);
    let all: __WeakWatch[] = [];
    if (found !== undefined) all = found;
    all.push(watch);
    m.set(key, all);
  });
  unsafe {
    fsh_rt_rc_watch(key, __weakGone);
  }
}

function __weakUnwatch(key: u64, table: u64): void {
  __weakWatchers.update((m) => {
    const found = m.get(key);
    if (found === undefined) return;
    const kept = found.filter((w) => w.table !== table);
    if (kept.length === 0) m.delete(key);
    else m.set(key, kept);
  });
}

function __weakTable<V>(): Rc<__WeakTable<V>> {
  const table = new Rc(new __WeakTable<V>());
  const identity = __rcIdentity(table);
  table.update((t) => {
    t.identity = identity;
  });
  return table;
}

// A value put under a key: a new key starts being watched, and a value replaced is dropped after
// the table's update.
function __weakPut<V>(table: Ref<Rc<__WeakTable<V>>>, id: u64, value: V): void {
  const replaced = table.update((t): __WeakEntry<V> | undefined =>
    t.put(id, value),
  );
  if (replaced === undefined) __weakWatch(id, table);
}

function __weakDelete<V>(table: Ref<Rc<__WeakTable<V>>>, id: u64): boolean {
  const taken = table.update((t): __WeakEntry<V> | undefined => t.take(id));
  if (taken === undefined) return false;
  __weakUnwatch(id, __rcIdentity(table));
  return true;
}

// The entries of a table, copied into a new one watching the same keys.
function __weakCopy<V>(table: Ref<Rc<__WeakTable<V>>>): Rc<__WeakTable<V>> {
  const out = __weakTable<V>();
  let entries = table.read((t): __WeakEntry<V>[] => t.entries.clone());
  while (entries.length > 0) {
    const e = entries.pop()!;
    __weakPut(out, e.id, e.value);
  }
  return out;
}

class WeakMap<K, V> {
  #table: Rc<__WeakTable<V>> = __weakTable<V>();

  // A copy of the key's value, as Map's `get` gives.
  get(key: Ref<Rc<K>>): V | undefined {
    const id = __rcIdentity(key);
    return this.#table.read((t): V | undefined => {
      const at = t.places.get(id);
      if (at === undefined) return undefined;
      return t.entries[at].value.clone();
    });
  }
  has(key: Ref<Rc<K>>): boolean {
    const id = __rcIdentity(key);
    return this.#table.read((t) => t.places.has(id));
  }
  set(this: Mut<this>, key: Ref<Rc<K>>, value: V): void {
    __weakPut(this.#table, __rcIdentity(key), value);
  }
  delete(this: Mut<this>, key: Ref<Rc<K>>): boolean {
    return __weakDelete(this.#table, __rcIdentity(key));
  }
  // A copy holds entries of its own rather than sharing the table. Its type is written over the
  // key's Rc, as every use of WeakMap is.
  clone(): WeakMap<Rc<K>, V> {
    let out = new WeakMap<Rc<K>, V>();
    out.#table = __weakCopy(this.#table);
    return out;
  }
}

class WeakSet<K> {
  #table: Rc<__WeakTable<boolean>> = __weakTable<boolean>();

  has(key: Ref<Rc<K>>): boolean {
    const id = __rcIdentity(key);
    return this.#table.read((t) => t.places.has(id));
  }
  add(this: Mut<this>, key: Ref<Rc<K>>): void {
    __weakPut(this.#table, __rcIdentity(key), true);
  }
  delete(this: Mut<this>, key: Ref<Rc<K>>): boolean {
    return __weakDelete(this.#table, __rcIdentity(key));
  }
  clone(): WeakSet<Rc<K>> {
    let out = new WeakSet<Rc<K>>();
    out.#table = __weakCopy(this.#table);
    return out;
  }
}
