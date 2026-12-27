// Conflict-free replicated data types, imported as std:crdt: counters, a map and text that reach
// the same value on every replica however often and in whatever order replicas merge one
// another's state. Each replica is named by a string unique among the replicas; state() gives a
// plain value JSON.stringify can send, and from(replica, state) makes a replica from one received.

export class CrdtError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "CrdtError";
  }
}

export type ReplicaCount = { replica: string; count: i64 };
export type CounterState = { counts: ReplicaCount[] };
export type PNCounterState = { up: CounterState; down: CounterState };

// A counter that only grows: each replica counts its own increments, and the value is their sum.
export class GCounter {
  readonly replica: string;
  #counts: Map<string, i64> = new Map<string, i64>();

  constructor(replica: string) {
    this.replica = replica;
  }

  static from(replica: string, state: Ref<CounterState>): GCounter {
    let c = new GCounter(replica);
    for (const e of state.counts) c.#counts.set(e.replica.clone(), e.count);
    return c;
  }

  get value(): i64 {
    let sum = 0;
    for (const [_r, n] of this.#counts) sum += n;
    return sum;
  }

  // Panics on a negative amount: a GCounter only grows.
  increment(this: Mut<this>, by: i64 = 1): void {
    assert(
      by >= 0,
      `a GCounter only grows, so it can't be incremented by ${by}; use a PNCounter`,
    );
    this.#counts.set(
      this.replica.clone(),
      (this.#counts.get(this.replica) ?? 0) + by,
    );
  }

  // Takes each replica's larger count, so merging twice, or merging an older state, changes nothing.
  merge(this: Mut<this>, other: Ref<GCounter>): void {
    for (const [r, n] of other.#counts) {
      if (n > (this.#counts.get(r) ?? 0)) this.#counts.set(r.clone(), n);
    }
  }

  state(): CounterState {
    let counts: ReplicaCount[] = [];
    for (const [r, n] of this.#counts)
      counts.push({ replica: r.clone(), count: n });
    return { counts };
  }
}

// A counter that goes up and down: two GCounters, the value being increments less decrements.
export class PNCounter {
  readonly replica: string;
  #up: GCounter;
  #down: GCounter;

  constructor(replica: string) {
    this.replica = replica;
    this.#up = new GCounter(replica.clone());
    this.#down = new GCounter(replica.clone());
  }

  static from(replica: string, state: Ref<PNCounterState>): PNCounter {
    let c = new PNCounter(replica.clone());
    c.#up = GCounter.from(replica.clone(), state.up);
    c.#down = GCounter.from(replica, state.down);
    return c;
  }

  get value(): i64 {
    return this.#up.value - this.#down.value;
  }

  increment(this: Mut<this>, by: i64 = 1): void {
    if (by >= 0) this.#up.increment(by);
    else this.#down.increment(-by);
  }

  decrement(this: Mut<this>, by: i64 = 1): void {
    this.increment(-by);
  }

  merge(this: Mut<this>, other: Ref<PNCounter>): void {
    this.#up.merge(other.#up);
    this.#down.merge(other.#down);
  }

  state(): PNCounterState {
    return { up: this.#up.state(), down: this.#down.state() };
  }
}

// When a write happened: a Lamport clock, ties between replicas broken by replica name.
export type Stamp = { clock: i64; replica: string };

function later(a: Ref<Stamp>, b: Ref<Stamp>): boolean {
  return a.clock > b.clock || (a.clock === b.clock && a.replica > b.replica);
}

export type LWWEntry<V> = { key: string; stamp: Stamp; value: V };
export type LWWRemoval = { key: string; stamp: Stamp };
export type LWWMapState<V> = {
  clock: i64;
  entries: LWWEntry<V>[];
  removed: LWWRemoval[];
};

// A map from strings whose every key holds the last write to it, set or delete, by Lamport clock.
// A deleted key keeps its stamp, so an older set merged in later doesn't bring it back.
export class LWWMap<V> {
  readonly replica: string;
  #clock: i64 = 0;
  #values: Map<string, V> = new Map<string, V>();
  #stamps: Map<string, Stamp> = new Map<string, Stamp>();

  constructor(replica: string) {
    this.replica = replica;
  }

  static from<V>(replica: string, state: Ref<LWWMapState<V>>): LWWMap<V> {
    let m = new LWWMap<V>(replica);
    m.#clock = state.clock;
    for (const e of state.entries) {
      m.#values.set(e.key.clone(), e.value.clone());
      m.#stamps.set(e.key.clone(), e.stamp.clone());
    }
    for (const r of state.removed)
      m.#stamps.set(r.key.clone(), r.stamp.clone());
    return m;
  }

  get(key: string): V | undefined {
    return this.#values.get(key);
  }

  has(key: string): boolean {
    return this.#values.has(key);
  }

  get size(): usize {
    return this.#values.size;
  }

  keys(): string[] {
    let out: string[] = [];
    for (const [k, _v] of this.#values) out.push(k.clone());
    out.sort();
    return out;
  }

  set(this: Mut<this>, key: string, value: V): void {
    const stamp = this.#tick();
    this.#stamps.set(key.clone(), stamp);
    this.#values.set(key, value);
  }

  delete(this: Mut<this>, key: string): boolean {
    const stamp = this.#tick();
    this.#stamps.set(key.clone(), stamp);
    return this.#values.delete(key);
  }

  // Takes each key whose write in other is later than this one's.
  merge(this: Mut<this>, other: Ref<LWWMap<V>>): void {
    if (other.#clock > this.#clock) this.#clock = other.#clock;
    for (const [k, stamp] of other.#stamps) {
      const mine = this.#stamps.get(k);
      if (mine !== undefined && !later(stamp, mine)) continue;
      this.#stamps.set(k.clone(), stamp.clone());
      const value = other.#values.get(k);
      if (value !== undefined || other.#values.has(k))
        this.#values.set(k.clone(), value as V);
      else this.#values.delete(k);
    }
  }

  state(): LWWMapState<V> {
    let entries: LWWEntry<V>[] = [];
    let removed: LWWRemoval[] = [];
    for (const [k, stamp] of this.#stamps) {
      const value = this.#values.get(k);
      if (value !== undefined || this.#values.has(k))
        entries.push({
          key: k.clone(),
          stamp: stamp.clone(),
          value: value as V,
        });
      else removed.push({ key: k.clone(), stamp: stamp.clone() });
    }
    return { clock: this.#clock, entries, removed };
  }

  #tick(this: Mut<this>): Stamp {
    this.#clock += 1;
    return { clock: this.#clock, replica: this.replica.clone() };
  }
}

// One code point of a Text: its id, the id of the character it was typed after (clock 0 for the
// start), and whether it has been deleted. Deleted characters stay, as places to insert after.
export type TextItem = {
  id: Stamp;
  after: Stamp;
  char: string;
  deleted: boolean;
};
export type TextState = { clock: i64; items: TextItem[] };

function key(id: Ref<Stamp>): string {
  return `${id.clock}@${id.replica}`;
}

// Text edited on many replicas at once, as an RGA: each character remembers the one it was typed
// after, and characters typed after the same one at once are ordered by id, later first. Indices
// count code points, so no edit splits a surrogate pair.
// ponytail: finding an index or an id scans the items, O(n) per edit; index them when documents grow large.
export class Text {
  readonly replica: string;
  #clock: i64 = 0;
  #items: TextItem[] = [];
  #ids: Set<string> = new Set<string>();

  constructor(replica: string) {
    this.replica = replica;
  }

  static from(replica: string, state: Ref<TextState>): Text {
    let t = new Text(replica);
    t.#clock = state.clock;
    for (const item of state.items) {
      t.#ids.add(key(item.id));
      t.#items.push(item.clone());
    }
    return t;
  }

  get length(): usize {
    let n: usize = 0;
    for (const item of this.#items) if (!item.deleted) n += 1;
    return n;
  }

  toString(): string {
    let out = "";
    for (const item of this.#items) if (!item.deleted) out += item.char;
    return out;
  }

  // Inserts text before the code point at index; index may be the length, to append.
  insert(this: Mut<this>, index: usize, text: string): void throws CrdtError {
    const length = this.length;
    if (index > length)
      throw new CrdtError(
        `can't insert at ${index} in text of length ${length}`,
      );
    let after: Stamp = { clock: 0, replica: "" };
    if (index > 0) after = this.#items[this.#visible(index - 1)].id.clone();
    for (const ch of text) {
      this.#clock += 1;
      const id: Stamp = { clock: this.#clock, replica: this.replica.clone() };
      this.#integrate({ id: id.clone(), after, char: ch, deleted: false });
      after = id;
    }
  }

  // Deletes count code points from index on.
  delete(
    this: Mut<this>,
    index: usize,
    count: usize = 1,
  ): void throws CrdtError {
    const length = this.length;
    if (index > length || count > length - index)
      throw new CrdtError(
        `can't delete ${count} at ${index} in text of length ${length}`,
      );
    for (let i: usize = 0; i < count; i++) {
      const at = this.#visible(index);
      this.#items[at].deleted = true;
    }
  }

  // Adds the characters other has that this doesn't, and its deletions. Other's items are in
  // document order, so each comes after the character it was typed after.
  merge(this: Mut<this>, other: Ref<Text>): void {
    if (other.#clock > this.#clock) this.#clock = other.#clock;
    for (const item of other.#items) {
      if (!this.#ids.has(key(item.id))) this.#integrate(item.clone());
      else if (item.deleted) {
        const at = this.#find(item.id);
        this.#items[at].deleted = true;
      }
    }
  }

  state(): TextState {
    return { clock: this.#clock, items: this.#items.clone() };
  }

  // The array index of the visible code point at index, which must exist.
  #visible(index: usize): usize {
    let seen: usize = 0;
    for (let i: usize = 0; i < this.#items.length; i++) {
      if (this.#items[i].deleted) continue;
      if (seen === index) return i;
      seen += 1;
    }
    return this.#items.length;
  }

  #find(id: Ref<Stamp>): usize {
    for (let i: usize = 0; i < this.#items.length; i++) {
      const it: Ref<Stamp> = this.#items[i].id;
      if (it.clock === id.clock && it.replica === id.replica) return i;
    }
    return this.#items.length;
  }

  // Places item just after the character it was typed after, past any typed after that one at
  // once with a later id, and their own followers, whose clocks are later still.
  #integrate(this: Mut<this>, item: TextItem): void {
    let at: usize = item.after.clock === 0 ? 0 : this.#find(item.after) + 1;
    while (at < this.#items.length && later(this.#items[at].id, item.id))
      at += 1;
    this.#ids.add(key(item.id));
    this.#items.splice(at as i64, 0, item);
  }
}
