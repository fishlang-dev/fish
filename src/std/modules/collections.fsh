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

// A B-tree's node: keys in order with their values, and between and around them, unless it is a
// leaf, one more child than keys.
class BTreeNode<K, V> {
  keys: K[] = [];
  values: V[] = [];
  children: BTreeNode<K, V>[] = [];
}

// Each node but the root holds DEGREE - 1 to 2 * DEGREE - 1 keys.
const DEGREE: usize = 16;

// Moves every element of from onto the end of to, in order.
function appendAll<T>(to: Mut<T[]>, from: T[]): void {
  let rest = from;
  rest.reverse();
  while (rest.length > 0) to.push(rest.pop()!);
}

function removeAt<T>(a: Mut<T[]>, i: usize): T {
  let out = a.splice(i as i64, 1);
  return out.pop()!;
}

// A map whose keys are kept in the order compare gives, in a B-tree: get, set and delete are
// O(log n), and iteration and range queries go in key order. compare gives a negative number
// when a goes first, as Array's sort comparator does. The root is held in a one-element array
// so each change takes it out, leaving `this` free to lend compare while the tree changes.
export class SortedMap<K, V> {
  #root: BTreeNode<K, V>[] = [new BTreeNode<K, V>()];
  #size: usize = 0;
  #compare: (a: Ref<K>, b: Ref<K>) => i64;

  constructor(compare: (a: Ref<K>, b: Ref<K>) => i64) {
    this.#compare = compare;
  }

  get size(): usize {
    return this.#size;
  }

  get(key: Ref<K>): Ref<V> | undefined {
    return this.#find(this.#root[0], key);
  }

  #find<A extends Lifetime>(node: Ref<BTreeNode<K, V>, A>, key: Ref<K>): Ref<V, A> | undefined {
    const i = this.#lowerBound(node, key);
    if (i < node.keys.length && this.#compare(node.keys[i], key) === 0) return node.values[i];
    if (node.children.length === 0) return undefined;
    return this.#find(node.children[i], key);
  }

  has(key: Ref<K>): boolean {
    return this.get(key) !== undefined;
  }

  set(this: Mut<this>, key: K, value: V): void {
    let root = this.#root.pop()!;
    if (root.keys.length === 2 * DEGREE - 1) {
      let top = new BTreeNode<K, V>();
      top.children.push(root);
      splitChild(top, 0);
      root = top;
    }
    if (this.#insert(root, key, value)) this.#size += 1;
    this.#root.push(root);
  }

  delete(this: Mut<this>, key: Ref<K>): boolean {
    let root = this.#root.pop()!;
    const removed = this.#remove(root, key);
    if (root.keys.length === 0 && root.children.length > 0) root = root.children.pop()!;
    this.#root.push(root);
    if (removed) this.#size -= 1;
    return removed;
  }

  clear(this: Mut<this>): void {
    this.#root = [new BTreeNode<K, V>()];
    this.#size = 0;
  }

  // The first key in order, or undefined when the map is empty.
  firstKey(): Ref<K> | undefined {
    return edgeKey(this.#root[0], false);
  }

  // The last key in order, or undefined when the map is empty.
  lastKey(): Ref<K> | undefined {
    return edgeKey(this.#root[0], true);
  }

  // Clones of the keys, the values and the entries in key order: a generator can't lend them yet,
  // which forEach does.
  keys(): K[] {
    let out: K[] = [];
    this.forEach((_value, key) => out.push(key.clone()));
    return out;
  }

  values(): V[] {
    let out: V[] = [];
    this.forEach((value, _key) => out.push(value.clone()));
    return out;
  }

  entries(): [K, V][] {
    let out: [K, V][] = [];
    this.forEach((value, key) => out.push([key.clone(), value.clone()]));
    return out;
  }

  *[Symbol.iterator](): Generator<[K, V]> {
    let all = this.entries();
    all.reverse();
    while (all.length > 0) yield all.pop()!;
  }

  // Each entry in key order.
  forEach(f: (value: Ref<V>, key: Ref<K>) => void): void {
    this.#walk(this.#root[0], undefined, undefined, f);
  }

  // Each entry whose key is at least low and below high, in key order.
  forRange(low: Ref<K>, high: Ref<K>, f: (value: Ref<V>, key: Ref<K>) => void): void {
    this.#walk(this.#root[0], low, high, f);
  }

  // In order, with a stack of the nodes above and the index of the key each is at.
  #walk(root: Ref<BTreeNode<K, V>>, low: Ref<K> | undefined, high: Ref<K> | undefined, f: (value: Ref<V>, key: Ref<K>) => void): void {
    let nodes: Ref<BTreeNode<K, V>>[] = [];
    let at: usize[] = [];
    nodes.push(root);
    while (true) {
      const n = nodes[nodes.length - 1];
      const i = low === undefined ? 0 : this.#lowerBound(n, low);
      at.push(i);
      if (n.children.length === 0) break;
      nodes.push(n.children[i]);
    }
    while (nodes.length > 0) {
      const top = nodes.length - 1;
      const n = nodes[top];
      const i = at[top];
      if (i === n.keys.length) {
        nodes.pop();
        at.pop();
        continue;
      }
      if (high !== undefined && this.#compare(n.keys[i], high) >= 0) return;
      f(n.values[i], n.keys[i]);
      at[top] = i + 1;
      if (n.children.length === 0) continue;
      nodes.push(n.children[i + 1]);
      at.push(0);
      while (true) {
        const d = nodes[nodes.length - 1];
        if (d.children.length === 0) break;
        nodes.push(d.children[0]);
        at.push(0);
      }
    }
  }

  // The first index in node whose key isn't below key.
  #lowerBound(node: Ref<BTreeNode<K, V>>, key: Ref<K>): usize {
    let lo: usize = 0;
    let hi = node.keys.length;
    while (lo < hi) {
      const mid = (lo + hi) / 2;
      if (this.#compare(node.keys[mid], key) < 0) lo = mid + 1;
      else hi = mid;
    }
    return lo;
  }

  // Puts key in node's subtree, which isn't full, splitting full children on the way down.
  // Whether the key is new.
  #insert(node: Mut<BTreeNode<K, V>>, key: K, value: V): boolean {
    let i = this.#lowerBound(node, key);
    if (i < node.keys.length && this.#compare(node.keys[i], key) === 0) {
      node.values[i] = value;
      return false;
    }
    if (node.children.length === 0) {
      node.keys.splice(i as i64, 0, key);
      node.values.splice(i as i64, 0, value);
      return true;
    }
    if (node.children[i].keys.length === 2 * DEGREE - 1) {
      splitChild(node, i);
      const c = this.#compare(key, node.keys[i]);
      if (c === 0) {
        node.values[i] = value;
        return false;
      }
      if (c > 0) i += 1;
    }
    return this.#insert(node.children[i], key, value);
  }

  // Takes key out of node's subtree, where node has at least DEGREE keys or is the root,
  // topping up each child before going down to it. Whether the key was there.
  #remove(node: Mut<BTreeNode<K, V>>, key: Ref<K>): boolean {
    let i = this.#lowerBound(node, key);
    const found = i < node.keys.length && this.#compare(node.keys[i], key) === 0;
    if (node.children.length === 0) {
      if (!found) return false;
      removeAt(node.keys, i);
      removeAt(node.values, i);
      return true;
    }
    if (found) {
      if (node.children[i].keys.length >= DEGREE) {
        const [k, v] = takeLast(node.children[i]);
        exchange(node.keys, i, k);
        exchange(node.values, i, v);
        return true;
      }
      if (node.children[i + 1].keys.length >= DEGREE) {
        const [k, v] = takeFirst(node.children[i + 1]);
        exchange(node.keys, i, k);
        exchange(node.values, i, v);
        return true;
      }
      merge(node, i);
      return this.#remove(node.children[i], key);
    }
    i = topUp(node, i);
    return this.#remove(node.children[i], key);
  }
}

// Splits node's full child at i around its middle key, which moves up into node.
function splitChild<K, V>(node: Mut<BTreeNode<K, V>>, i: usize): void {
  let right = new BTreeNode<K, V>();
  right.keys = node.children[i].keys.splice(DEGREE as i64);
  right.values = node.children[i].values.splice(DEGREE as i64);
  if (node.children[i].children.length > 0) right.children = node.children[i].children.splice(DEGREE as i64);
  const k = node.children[i].keys.pop()!;
  const v = node.children[i].values.pop()!;
  node.keys.splice(i as i64, 0, k);
  node.values.splice(i as i64, 0, v);
  node.children.splice((i + 1) as i64, 0, right);
}

// Joins node's child at i, the key between, and the child after into the child at i.
function merge<K, V>(node: Mut<BTreeNode<K, V>>, i: usize): void {
  let right = removeAt(node.children, i + 1);
  node.children[i].keys.push(removeAt(node.keys, i));
  node.children[i].values.push(removeAt(node.values, i));
  appendAll(node.children[i].keys, right.keys);
  appendAll(node.children[i].values, right.values);
  appendAll(node.children[i].children, right.children);
}

// Makes node's child at i hold at least DEGREE keys, from a sibling or by merging with one.
// Where the child is after.
function topUp<K, V>(node: Mut<BTreeNode<K, V>>, i: usize): usize {
  if (node.children[i].keys.length >= DEGREE) return i;
  if (i > 0 && node.children[i - 1].keys.length >= DEGREE) {
    const k = exchange(node.keys, i - 1, node.children[i - 1].keys.pop()!);
    const v = exchange(node.values, i - 1, node.children[i - 1].values.pop()!);
    node.children[i].keys.unshift(k);
    node.children[i].values.unshift(v);
    if (node.children[i - 1].children.length > 0) {
      const c = node.children[i - 1].children.pop()!;
      node.children[i].children.unshift(c);
    }
    return i;
  }
  if (i + 1 < node.children.length && node.children[i + 1].keys.length >= DEGREE) {
    const k = exchange(node.keys, i, node.children[i + 1].keys.shift()!);
    const v = exchange(node.values, i, node.children[i + 1].values.shift()!);
    node.children[i].keys.push(k);
    node.children[i].values.push(v);
    if (node.children[i + 1].children.length > 0) {
      const c = node.children[i + 1].children.shift()!;
      node.children[i].children.push(c);
    }
    return i;
  }
  if (i + 1 < node.children.length) {
    merge(node, i);
    return i;
  }
  merge(node, i - 1);
  return i - 1;
}

// Takes the last entry out of node's subtree, which has at least DEGREE keys.
function takeLast<K, V>(node: Mut<BTreeNode<K, V>>): [K, V] {
  if (node.children.length === 0) return [node.keys.pop()!, node.values.pop()!];
  const last = node.children.length - 1;
  const i = topUp(node, last);
  return takeLast(node.children[i]);
}

// Takes the first entry out of node's subtree, which has at least DEGREE keys.
function takeFirst<K, V>(node: Mut<BTreeNode<K, V>>): [K, V] {
  if (node.children.length === 0) return [node.keys.shift()!, node.values.shift()!];
  topUp(node, 0);
  return takeFirst(node.children[0]);
}


// The first or the last key under node, or undefined when it has none.
function edgeKey<K, V, A extends Lifetime>(node: Ref<BTreeNode<K, V>, A>, last: boolean): Ref<K, A> | undefined {
  if (node.children.length > 0) return edgeKey(node.children[last ? node.children.length - 1 : 0], last);
  if (node.keys.length === 0) return undefined;
  return node.keys[last ? node.keys.length - 1 : 0];
}

// A set whose values are kept in the order compare gives: a SortedMap of each value to nothing.
export class SortedSet<T> {
  #map: SortedMap<T, boolean>;

  constructor(compare: (a: Ref<T>, b: Ref<T>) => i64) {
    this.#map = new SortedMap<T, boolean>(compare);
  }

  get size(): usize {
    return this.#map.size;
  }

  add(this: Mut<this>, value: T): void {
    this.#map.set(value, true);
  }

  has(value: Ref<T>): boolean {
    return this.#map.has(value);
  }

  delete(this: Mut<this>, value: Ref<T>): boolean {
    return this.#map.delete(value);
  }

  clear(this: Mut<this>): void {
    this.#map.clear();
  }

  first(): Ref<T> | undefined {
    return this.#map.firstKey();
  }

  last(): Ref<T> | undefined {
    return this.#map.lastKey();
  }

  forEach(f: (value: Ref<T>) => void): void {
    this.#map.forEach((_present, value) => f(value));
  }

  // Each value at least low and below high, in order.
  forRange(low: Ref<T>, high: Ref<T>, f: (value: Ref<T>) => void): void {
    this.#map.forRange(low, high, (_present, value) => f(value));
  }

  values(): T[] {
    return this.#map.keys();
  }

  *[Symbol.iterator](): Generator<T> {
    let all = this.#map.keys();
    all.reverse();
    while (all.length > 0) yield all.pop()!;
  }
}

// A set of small non-negative integers, one bit each in 64-bit words, growing to hold the largest
// set. union and intersection combine whole words at a time.
export class BitSet {
  #words: u64[] = [];

  // The number of bits set.
  get size(): usize {
    let n: usize = 0;
    for (const w of this.#words) {
      let rest = w;
      while (rest !== 0) {
        rest &= rest - 1;
        n += 1;
      }
    }
    return n;
  }

  set(this: Mut<this>, bit: usize): void {
    const at = bit / 64;
    while (this.#words.length <= at) this.#words.push(0);
    this.#words[at] |= (1 as u64) << ((bit % 64) as u64);
  }

  clear(this: Mut<this>, bit: usize): void {
    const at = bit / 64;
    if (at < this.#words.length) this.#words[at] &= ~((1 as u64) << ((bit % 64) as u64));
  }

  has(bit: usize): boolean {
    const at = bit / 64;
    return at < this.#words.length && (this.#words[at] & ((1 as u64) << ((bit % 64) as u64))) !== 0;
  }

  // The bits set in this or other, as a new set.
  union(other: Ref<BitSet>): BitSet {
    let out = new BitSet();
    const n = this.#words.length > other.#words.length ? this.#words.length : other.#words.length;
    for (let i: usize = 0; i < n; i++) {
      const a = i < this.#words.length ? this.#words[i] : 0;
      const b = i < other.#words.length ? other.#words[i] : 0;
      out.#words.push(a | b);
    }
    return out;
  }

  // The bits set in both this and other, as a new set.
  intersection(other: Ref<BitSet>): BitSet {
    let out = new BitSet();
    const n = this.#words.length < other.#words.length ? this.#words.length : other.#words.length;
    for (let i: usize = 0; i < n; i++) out.#words.push(this.#words[i] & other.#words[i]);
    return out;
  }

  // The bits set, lowest first.
  *[Symbol.iterator](): Generator<usize> {
    for (let i: usize = 0; i < this.#words.length; i++) {
      for (let b: usize = 0; b < 64; b++) {
        if ((this.#words[i] & ((1 as u64) << (b as u64))) !== 0) yield i * 64 + b;
      }
    }
  }
}
