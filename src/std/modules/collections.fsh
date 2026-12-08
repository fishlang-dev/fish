// Takes the element at i out of a, putting value in its place: a splice that replaces one element
// moves no other.
function exchange<T>(a: Mut<T[]>, i: usize, value: T): T {
  let out = a.splice(i as i64, 1, value);
  return out.pop()!;
}

// A double-ended queue: a ring buffer whose slots wrap around, so a push or pop at either end
// moves no other element.
export class Deque<T> {
  #slots: (T | undefined)[] = [];
  #head: usize = 0;
  #length: usize = 0;

  get length(): usize {
    return this.#length;
  }

  push(this: Mut<this>, value: T): void {
    if (this.#length === this.#slots.length) this.#grow();
    this.#slots[(this.#head + this.#length) % this.#slots.length] = value;
    this.#length += 1;
  }

  unshift(this: Mut<this>, value: T): void {
    if (this.#length === this.#slots.length) this.#grow();
    this.#head = (this.#head + this.#slots.length - 1) % this.#slots.length;
    this.#slots[this.#head] = value;
    this.#length += 1;
  }

  pop(this: Mut<this>): T | undefined {
    if (this.#length === 0) return undefined;
    this.#length -= 1;
    return this.#take((this.#head + this.#length) % this.#slots.length);
  }

  shift(this: Mut<this>): T | undefined {
    if (this.#length === 0) return undefined;
    const at = this.#head;
    this.#head = (this.#head + 1) % this.#slots.length;
    this.#length -= 1;
    return this.#take(at);
  }

  // The element at index i from the front, or from the back when i is negative, as Array's at.
  at(i: i64): Ref<T> | undefined {
    const n = this.#length as i64;
    const k = i < 0 ? i + n : i;
    if (k < 0 || k >= n) return undefined;
    const slot: Ref<T | undefined> = this.#slots[(this.#head + (k as usize)) % this.#slots.length];
    if (slot === undefined) return undefined;
    return slot;
  }

  forEach(f: (value: Ref<T>, index: usize) => void): void {
    for (let i: usize = 0; i < this.#length; i++) {
      const slot: Ref<T | undefined> = this.#slots[(this.#head + i) % this.#slots.length];
      if (slot !== undefined) f(slot, i);
    }
  }

  // Each element's clone, front to back: a generator can't lend them yet, which forEach does.
  *[Symbol.iterator](): Generator<T> {
    for (let i: usize = 0; i < this.#length; i++) {
      const slot: Ref<T | undefined> = this.#slots[(this.#head + i) % this.#slots.length];
      if (slot !== undefined) yield slot.clone();
    }
  }

  clear(this: Mut<this>): void {
    this.#slots = [];
    this.#head = 0;
    this.#length = 0;
  }

  #take(this: Mut<this>, at: usize): T | undefined {
    return exchange<T | undefined>(this.#slots, at, undefined);
  }

  // Doubles the room, laying the elements out from slot 0.
  #grow(this: Mut<this>): void {
    const room = this.#slots.length === 0 ? 4 : this.#slots.length * 2;
    let bigger: (T | undefined)[] = [];
    bigger.reserve(room as i64);
    for (let i: usize = 0; i < this.#length; i++) bigger.push(this.#take((this.#head + i) % this.#slots.length));
    while (bigger.length < room) bigger.push(undefined);
    this.#slots = bigger;
    this.#head = 0;
  }
}

// A binary heap: pop and peek give the element compare puts first, which is the one sort would
// put first, so `(a, b) => a - b` gives the smallest. push and pop are O(log n). A moving element
// is taken out of its slot once and the others shift into the hole it leaves.
export class PriorityQueue<T> {
  #slots: (T | undefined)[] = [];
  #compare: (a: Ref<T>, b: Ref<T>) => i64;

  constructor(compare: (a: Ref<T>, b: Ref<T>) => i64) {
    this.#compare = compare;
  }

  get length(): usize {
    return this.#slots.length;
  }

  push(this: Mut<this>, value: T): void {
    this.#slots.push(undefined);
    let i = this.#slots.length - 1;
    while (i > 0) {
      const parent = (i - 1) / 2;
      if (this.#compare(value, this.#slots[parent]!) >= 0) break;
      this.#slots[i] = this.#take(parent);
      i = parent;
    }
    this.#slots[i] = value;
  }

  pop(this: Mut<this>): T | undefined {
    if (this.#slots.length <= 1) return this.#slots.pop();
    const top = this.#take(0);
    const last = this.#slots.pop()!;
    const n = this.#slots.length;
    let i: usize = 0;
    while (true) {
      const left = 2 * i + 1;
      if (left >= n) break;
      const right = left + 1;
      const child = right < n && this.#compare(this.#slots[right]!, this.#slots[left]!) < 0 ? right : left;
      if (this.#compare(this.#slots[child]!, last) >= 0) break;
      this.#slots[i] = this.#take(child);
      i = child;
    }
    this.#slots[i] = last;
    return top;
  }

  // The element pop would give, left in place.
  peek(): Ref<T> | undefined {
    if (this.#slots.length === 0) return undefined;
    return this.#slots[0]!;
  }

  clear(this: Mut<this>): void {
    this.#slots = [];
  }

  #take(this: Mut<this>, at: usize): T | undefined {
    return exchange<T | undefined>(this.#slots, at, undefined);
  }
}
