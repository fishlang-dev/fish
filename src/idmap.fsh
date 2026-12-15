// The table behind the compiler's tables keyed by node or by type.

// Where an id's search starts in an index of `slots`, a power of two. The ids of one body run
// together, so the multiplication spreads neighbours apart.
function slotOf(id: usize, slots: usize): usize {
  return ((id * 2654435769) >> 16) & (slots - 1);
}

// At most this many entries are searched in order, with no index.
const UNINDEXED: usize = 8;

// A `Map` from node or type ids, from 1 and within 32 bits, giving its entries in the order they
// were first stored, as `Map` does. A build holds millions of entries: each costs a `Map` about 64
// bytes before what its arrays keep spare, and this 8 to 16 and the value's own size.
export class IdMap<V> {
  // An index, then each entry's id. A slot of the index holds an entry's place from 1, or 0 where
  // it is free; there are none while the entries are few.
  private words: u32[] = [];
  private held: V[] = [];

  get size(): usize {
    return this.held.length;
  }

  // The place of `id` from 1, or 0.
  private find(id: usize): usize {
    const n = this.held.length;
    const slots = this.words.length - n;
    if (slots === 0) {
      for (let i: usize = 0; i < n; i++)
        if ((this.words[i]! as usize) === id) return i + 1;
      return 0;
    }
    let at = slotOf(id, slots);
    while (true) {
      const place = this.words[at]! as usize;
      if (place === 0) return 0;
      if ((this.words[slots + place - 1]! as usize) === id) return place;
      at = (at + 1) & (slots - 1);
    }
  }

  get(id: usize): V | undefined {
    const place = this.find(id);
    if (place === 0) return undefined;
    return this.held[place - 1]!.clone() as V;
  }

  has(id: usize): boolean {
    return this.find(id) !== 0;
  }

  set(this: Mut<this>, id: usize, value: V): void {
    const place = this.find(id);
    if (place !== 0) {
      this.held[place - 1] = value;
      return;
    }
    this.words.push(id as u32);
    this.held.push(value);
    const n = this.held.length;
    if (n <= UNINDEXED) return;
    const slots = this.words.length - n;
    // Filled to three quarters at most.
    if (n * 4 > slots * 3) this.index(slots);
    else this.enter(n, slots);
  }

  // Puts the entry at `place` in the index.
  private enter(this: Mut<this>, place: usize, slots: usize): void {
    let at = slotOf(this.words[slots + place - 1]! as usize, slots);
    while (this.words[at]! !== 0) at = (at + 1) & (slots - 1);
    this.words[at] = place as u32;
  }

  // Makes the index again, sized to the entries, in place of the one of `old` slots.
  private index(this: Mut<this>, old: usize): void {
    const n = this.held.length;
    let slots: usize = 0;
    if (n > UNINDEXED) {
      slots = 16;
      while (n * 4 > slots * 3) slots *= 2;
    }
    let words = new Array<u32>(slots).fill(0);
    for (let i: usize = 0; i < n; i++) words.push(this.words[old + i]!);
    this.words = words;
    if (slots > 0)
      for (let place: usize = 1; place <= n; place++) this.enter(place, slots);
  }

  delete(this: Mut<this>, id: usize): boolean {
    const place = this.find(id);
    if (place === 0) return false;
    const slots = this.words.length - this.held.length;
    this.words.splice((slots + place - 1) as i64, 1);
    this.held.splice((place - 1) as i64, 1);
    this.index(slots);
    return true;
  }

  // The ids held, in the order they were first stored.
  ids(): usize[] {
    let out: usize[] = [];
    for (const id of this.keys()) out.push(id);
    return out;
  }

  *keys(): IterableIterator<usize> {
    for (let i: usize = 0; i < this.held.length; i++)
      yield this.words[this.words.length - this.held.length + i]! as usize;
  }

  *values(): IterableIterator<V> {
    for (let i: usize = 0; i < this.held.length; i++)
      yield this.held[i]!.clone() as V;
  }
}
