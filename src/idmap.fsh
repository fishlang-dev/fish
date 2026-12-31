// The tables behind the compiler's tables keyed by node or by type.

// Where an id's search starts in an index of `slots`, a power of two. The ids of one body run
// together, so the multiplication spreads neighbours apart.
function slotOf(id: usize, slots: usize): usize {
  return ((id * 2654435769) >> 16) & (slots - 1);
}

// At most this many ids are searched in order, with no index.
const UNINDEXED: usize = 8;

// A `Set` of node or type ids, from 1 and within 32 bits, in the order they were added, as `Set`
// gives them, each at a place counted from 1. A build holds millions of ids in such tables: each
// costs a `Map` or `Set` about 64 bytes before what its arrays keep spare, and this 8 to 16.
export class IdSet {
  // An index, then each id. A slot of the index holds an id's place, or 0 where it is free; there
  // are none while the ids are few.
  private words: u32[] = [];
  private count: usize = 0;

  get size(): usize {
    return this.count;
  }

  // The place of `id`, or 0.
  find(id: usize): usize {
    const slots = this.words.length - this.count;
    if (slots === 0) {
      for (let i: usize = 0; i < this.count; i++)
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

  has(id: usize): boolean {
    return this.find(id) !== 0;
  }

  // The place of `id`, the last one when it is new.
  add(this: Mut<this>, id: usize): usize {
    const place = this.find(id);
    if (place !== 0) return place;
    const slots = this.words.length - this.count;
    this.words.push(id as u32);
    this.count++;
    // Filled to three quarters at most.
    if (this.count > UNINDEXED) {
      if (this.count * 4 > slots * 3) this.index(slots);
      else this.enter(this.count, slots);
    }
    return this.count;
  }

  // Puts the id at `place` in the index.
  private enter(this: Mut<this>, place: usize, slots: usize): void {
    let at = slotOf(this.words[slots + place - 1]! as usize, slots);
    while (this.words[at]! !== 0) at = (at + 1) & (slots - 1);
    this.words[at] = place as u32;
  }

  // Makes the index again, sized to the ids, in place of the one of `old` slots.
  private index(this: Mut<this>, old: usize): void {
    let slots: usize = 0;
    if (this.count > UNINDEXED) {
      slots = 16;
      while (this.count * 4 > slots * 3) slots *= 2;
    }
    let words = new Array<u32>(slots + this.count).fill(0);
    for (let i: usize = 0; i < this.count; i++)
      words[slots + i] = this.words[old + i]!;
    this.words = words;
    if (slots > 0)
      for (let place: usize = 1; place <= this.count; place++)
        this.enter(place, slots);
  }

  // Takes `id` out, moving each later one down a place, and gives the place it had, or 0.
  remove(this: Mut<this>, id: usize): usize {
    const place = this.find(id);
    if (place === 0) return 0;
    const slots = this.words.length - this.count;
    if (slots === 0) {
      this.words.splice((place - 1) as i64, 1);
      this.count--;
      return place;
    }
    if (place === this.count) {
      this.words.pop();
      this.count--;
      if (this.count <= UNINDEXED) {
        this.index(slots);
        return place;
      }
      const mask = slots - 1;
      let at = slotOf(id, slots);
      while ((this.words[at]! as usize) !== place) at = (at + 1) & mask;
      let hole = at;
      let cur = (hole + 1) & mask;
      while (true) {
        const p = this.words[cur]! as usize;
        if (p === 0) break;
        const home = slotOf(this.words[slots + p - 1]! as usize, slots);
        if (((hole + slots - home) & mask) < ((cur + slots - home) & mask)) {
          this.words[hole] = p as u32;
          hole = cur;
        }
        cur = (cur + 1) & mask;
      }
      this.words[hole] = 0;
      return place;
    }
    this.words.splice((slots + place - 1) as i64, 1);
    this.count--;
    if (this.count <= UNINDEXED) {
      this.index(slots);
      return place;
    }
    for (let i: usize = 0; i < slots; i++) this.words[i] = 0;
    for (let p: usize = 1; p <= this.count; p++) this.enter(p, slots);
    return place;
  }

  // Takes out every id but the first `count`.
  keep(this: Mut<this>, count: usize): void {
    if (count >= this.count) return;
    const slots = this.words.length - this.count;
    this.words.splice((slots + count) as i64);
    this.count = count;
    this.index(slots);
  }

  at(place: usize): usize {
    return this.words[this.words.length - this.count + place - 1]! as usize;
  }

  ids(): usize[] {
    let out: usize[] = [];
    for (let place: usize = 1; place <= this.count; place++)
      out.push(this.at(place));
    return out;
  }
}

// A `Map` from such ids, giving its entries in the order they were first stored.
export class IdMap<V> {
  private keyed = new IdSet();
  private held: V[] = [];

  get size(): usize {
    return this.keyed.size;
  }

  get(id: usize): V | undefined {
    const place = this.keyed.find(id);
    if (place === 0) return undefined;
    return this.held[place - 1]!.clone() as V;
  }

  has(id: usize): boolean {
    return this.keyed.has(id);
  }

  set(this: Mut<this>, id: usize, value: V): void {
    const place = this.keyed.add(id);
    if (place > this.held.length) this.held.push(value);
    else this.held[place - 1] = value;
  }

  delete(this: Mut<this>, id: usize): boolean {
    const place = this.keyed.remove(id);
    if (place > 0) this.held.splice((place - 1) as i64, 1);
    return place > 0;
  }

  ids(): usize[] {
    return this.keyed.ids();
  }
}
