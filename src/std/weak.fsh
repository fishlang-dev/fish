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

// WeakRef, written over its target's Rc as `WeakRef<Rc<T>>` and declared over what the Rc holds.
// `deref()` gives a strong `Rc<T>` while at least one strong handle is alive, or `undefined` once
// the last strong `Rc<T>` has dropped. The underlying `Weak<T>` keeps the control block alive
// until the `WeakRef` itself drops, so `deref()` never reads freed memory.
class WeakRef<T> {
  #inner: Weak<T>;

  constructor(target: Ref<Rc<T>>) {
    this.#inner = target.downgrade();
  }

  deref(): Rc<T> | undefined {
    const got = this.#inner.upgrade();
    if (got === null) return undefined;
    return got;
  }
}

// Deterministic finalization over Rc targets.
//
// Unlike a garbage-collected FinalizationRegistry, Fish's FinalizationRegistry runs registered
// cleanup callbacks deterministically at the moment the last strong `Rc<T>` to a target drops:
// `fsh_rt_rc_release` sets the strong count to 0 and invokes `__weakGone`, which runs every
// registered callback for that target synchronously in registration order with its `heldValue`,
// before the control block is freed.
//
// Because the strong count is already 0 when cleanup runs, any `WeakRef` or `Weak` to the target
// already yields `undefined` / `null`, and the callback receives only `heldValue` (never the
// target), so it cannot resurrect or touch the dropped value.

type __FinalizationEntry<H> = {
  target: u64;
  token: u64;
  held: H;
};

// Keeps the cleanup closure behind its own Rc so it can be called under `read` (which permits
// nested reads) after releasing the table's `update` lock. That allows a cleanup callback to
// register or unregister entries on the same registry, or drop another watched Rc, without a
// re-entrant borrow panic.
class __FinalizationCallback<H> {
  fn: (heldValue: H) => void;
  constructor(fn: (heldValue: H) => void) {
    this.fn = fn;
  }
}

class __FinalizationTable<H> {
  identity: u64 = 0;
  cleanup: Rc<__FinalizationCallback<H>>;
  entries: __FinalizationEntry<H>[] = [];
  targetCounts: Map<u64, usize> = new Map<u64, usize>();
  tokenCounts: Map<u64, usize> = new Map<u64, usize>();

  constructor(cleanup: (heldValue: H) => void) {
    this.cleanup = new Rc(new __FinalizationCallback<H>(cleanup));
  }

  // Adds a registration, reporting whether `target` and `token` (when non-zero and distinct from
  // `target`) are newly watched by this table.
  add(
    this: Mut<this>,
    target: u64,
    held: H,
    token: u64,
  ): { watchTarget: boolean; watchToken: boolean } {
    const targetWatched =
      this.targetCounts.has(target) || this.tokenCounts.has(target);
    const tokenWatched =
      token === 0 ||
      token === target ||
      this.targetCounts.has(token) ||
      this.tokenCounts.has(token);
    this.entries.push({ target, token, held });
    const prevTarget = this.targetCounts.get(target) ?? 0;
    this.targetCounts.set(target, prevTarget + 1);
    if (token !== 0 && token !== target) {
      const prevToken = this.tokenCounts.get(token) ?? 0;
      this.tokenCounts.set(token, prevToken + 1);
    }
    return { watchTarget: !targetWatched, watchToken: !tokenWatched };
  }

  // Extracts all held values registered for `key` (in registration order) and clears `key` where
  // it was used as an unregister token for other targets. Returns any distinct token identities
  // that no longer need watching, plus a clone of the cleanup Rc so callbacks run outside update.
  takeGone(this: Mut<this>, key: u64): {
    held: H[];
    unwatch: u64[];
    cleanup: Rc<__FinalizationCallback<H>>;
  } {
    this.targetCounts.delete(key);
    this.tokenCounts.delete(key);
    let held: H[] = [];
    let unwatch: u64[] = [];
    let kept: __FinalizationEntry<H>[] = [];
    let old = this.entries.splice(0);
    old.reverse();
    while (old.length > 0) {
      const e = old.pop()!;
      if (e.target === key) {
        if (e.token !== 0 && e.token !== key) {
          const left = (this.tokenCounts.get(e.token) ?? 1) - 1;
          if (left === 0) {
            this.tokenCounts.delete(e.token);
            if (!this.targetCounts.has(e.token)) unwatch.push(e.token);
          } else {
            this.tokenCounts.set(e.token, left);
          }
        }
        held.push(e.held);
      } else if (e.token === key) {
        kept.push({ target: e.target, token: 0, held: e.held });
      } else {
        kept.push(e);
      }
    }
    this.entries = kept;
    return { held, unwatch, cleanup: this.cleanup.clone() };
  }

  // Removes all registrations matching `token`, returning whether any were removed, the dropped
  // held values (to drop outside the table lock), and any identities that no longer need watching.
  unregister(
    this: Mut<this>,
    token: u64,
  ): { removed: boolean; dropped: H[]; unwatch: u64[] } {
    let removed = false;
    let dropped: H[] = [];
    let unwatch: u64[] = [];
    let kept: __FinalizationEntry<H>[] = [];
    let old = this.entries.splice(0);
    old.reverse();
    while (old.length > 0) {
      const e = old.pop()!;
      if (e.token === token) {
        removed = true;
        const leftTarget = (this.targetCounts.get(e.target) ?? 1) - 1;
        if (leftTarget === 0) {
          this.targetCounts.delete(e.target);
          if (!this.tokenCounts.has(e.target)) unwatch.push(e.target);
        } else {
          this.targetCounts.set(e.target, leftTarget);
        }
        if (e.token !== e.target) {
          const leftToken = (this.tokenCounts.get(token) ?? 1) - 1;
          if (leftToken === 0) {
            this.tokenCounts.delete(token);
            if (!this.targetCounts.has(token)) unwatch.push(token);
          } else {
            this.tokenCounts.set(token, leftToken);
          }
        }
        dropped.push(e.held);
      } else {
        kept.push(e);
      }
    }
    this.entries = kept;
    return { removed, dropped, unwatch };
  }

  // Dropping the registry stops watching all remaining targets and tokens before dropping entries.
  [Symbol.dispose]() {
    for (const [id, _] of this.targetCounts) __weakUnwatch(id, this.identity);
    for (const [id, _] of this.tokenCounts) __weakUnwatch(id, this.identity);
  }
}

// Hook kept in `__weakWatchers` for a FinalizationRegistry. Like `__WeakTableHook`, it is made,
// run and dropped only on the thread its registry and Rc targets belong to.
class __FinalizationHook<H> {
  table: Weak<__FinalizationTable<H>>;
  constructor(table: Weak<__FinalizationTable<H>>) {
    this.table = table;
  }
  gone(key: u64): void {
    __finalizationGone(this.table, key);
  }
}

function __finalizationGone<H>(
  table: Ref<Weak<__FinalizationTable<H>>>,
  key: u64,
): void {
  const t = table.upgrade();
  if (t === null) return;
  const tableId = __rcIdentity(t);
  const taken = t.update((held) => held.takeGone(key));
  for (const id of taken.unwatch) __weakUnwatch(id, tableId);
  let values = taken.held;
  values.reverse();
  while (values.length > 0) {
    const v = values.pop()!;
    taken.cleanup.read((c) => {
      (c.fn)(v);
    });
  }
}

function __finalizationWatch<H>(
  key: u64,
  table: Ref<Rc<__FinalizationTable<H>>>,
): void {
  const watch: __WeakWatch = {
    table: __rcIdentity(table),
    hook: new __FinalizationHook<H>(table.downgrade()),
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

function __finalizationTable<H>(
  cleanup: (heldValue: H) => void,
): Rc<__FinalizationTable<H>> {
  const table = new Rc(new __FinalizationTable<H>(cleanup));
  const identity = __rcIdentity(table);
  table.update((t) => {
    t.identity = identity;
  });
  return table;
}

function __finalizationRegister<H>(
  table: Ref<Rc<__FinalizationTable<H>>>,
  target: u64,
  held: H,
  token: u64,
): void {
  const added = table.update((t) => t.add(target, held, token));
  if (added.watchTarget) __finalizationWatch(target, table);
  if (added.watchToken) __finalizationWatch(token, table);
}

function __finalizationUnregister<H>(
  table: Ref<Rc<__FinalizationTable<H>>>,
  token: u64,
): boolean {
  const tableId = __rcIdentity(table);
  const res = table.update((t) => t.unregister(token));
  for (const id of res.unwatch) __weakUnwatch(id, tableId);
  return res.removed;
}

class FinalizationRegistry<H> {
  #table: Rc<__FinalizationTable<H>>;

  constructor(cleanup: (heldValue: H) => void) {
    this.#table = __finalizationTable<H>(cleanup);
  }

  register<T, U = i64>(
    target: Ref<Rc<T>>,
    heldValue: H,
    unregisterToken?: Ref<Rc<U>> | null,
  ): void {
    const targetId = __rcIdentity(target);
    const tokenId =
      unregisterToken === null ? 0 : __rcIdentity(unregisterToken);
    __finalizationRegister(this.#table, targetId, heldValue, tokenId);
  }

  unregister<U>(unregisterToken: Ref<Rc<U>>): boolean {
    return __finalizationUnregister(this.#table, __rcIdentity(unregisterToken));
  }
}
