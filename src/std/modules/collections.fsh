import { replace } from "std:mem";

// In this file an element known to be there is taken with 'as T' and never with '!', which would
// panic on one that is null, as a T may be.

// A place in a ring or a heap, undefined while empty. The element is wrapped, so one that is itself
// null is told apart from an empty place.
type Slot<T> = { value: T };

function takeSlot<T>(slots: Mut<(Slot<T> | undefined)[]>, at: usize): Slot<T> {
  return replace<Slot<T> | undefined>(slots[at], undefined)!;
}

// A double-ended queue: a ring buffer whose slots wrap around, so a push or pop at either end
// moves no other element.
export class Deque<T> {
  #slots: (Slot<T> | undefined)[] = [];
  #head: usize = 0;
  #length: usize = 0;

  get length(): usize {
    return this.#length;
  }

  push(this: Mut<this>, value: T): void {
    if (this.#length === this.#slots.length) this.#grow();
    this.#slots[(this.#head + this.#length) % this.#slots.length] = {
      value,
    };
    this.#length += 1;
  }

  unshift(this: Mut<this>, value: T): void {
    if (this.#length === this.#slots.length) this.#grow();
    this.#head = (this.#head + this.#slots.length - 1) % this.#slots.length;
    this.#slots[this.#head] = { value };
    this.#length += 1;
  }

  pop(this: Mut<this>): T | undefined {
    if (this.#length === 0) return undefined;
    this.#length -= 1;
    const at = (this.#head + this.#length) % this.#slots.length;
    return takeSlot<T>(this.#slots, at).value;
  }

  shift(this: Mut<this>): T | undefined {
    if (this.#length === 0) return undefined;
    const at = this.#head;
    this.#head = (this.#head + 1) % this.#slots.length;
    this.#length -= 1;
    return takeSlot<T>(this.#slots, at).value;
  }

  // The element at index i from the front, or from the back when i is negative, as Array's at.
  at(i: i64): Ref<T> | undefined {
    const n = this.#length as i64;
    const k = i < 0 ? i + n : i;
    if (k < 0 || k >= n) return undefined;
    const slot: Ref<Slot<T> | undefined> =
      this.#slots[(this.#head + (k as usize)) % this.#slots.length];
    if (slot === undefined) return undefined;
    return slot.value;
  }

  forEach(f: (value: Ref<T>, index: usize) => void): void {
    for (let i: usize = 0; i < this.#length; i++) {
      const slot: Ref<Slot<T> | undefined> =
        this.#slots[(this.#head + i) % this.#slots.length];
      if (slot !== undefined) f(slot.value, i);
    }
  }

  // Each element's clone, front to back: a generator can't lend them yet, which forEach does.
  *[Symbol.iterator](): Generator<T> {
    for (let i: usize = 0; i < this.#length; i++) {
      const slot: Ref<Slot<T> | undefined> =
        this.#slots[(this.#head + i) % this.#slots.length];
      if (slot !== undefined) yield slot.value.clone();
    }
  }

  clear(this: Mut<this>): void {
    this.#slots = [];
    this.#head = 0;
    this.#length = 0;
  }

  // Doubles the room, laying the elements out from slot 0.
  #grow(this: Mut<this>): void {
    const room = this.#slots.length === 0 ? 4 : this.#slots.length * 2;
    let bigger: (Slot<T> | undefined)[] = [];
    bigger.reserve(room as i64);
    for (let i: usize = 0; i < this.#length; i++) {
      const at = (this.#head + i) % this.#slots.length;
      bigger.push(takeSlot<T>(this.#slots, at));
    }
    while (bigger.length < room) bigger.push(undefined);
    this.#slots = bigger;
    this.#head = 0;
  }
}

// A binary heap: pop and peek give the element compare puts first, which is the one sort would
// put first, so `(a, b) => a - b` gives the smallest. push and pop are O(log n). A moving element
// is taken out of its slot once and the others shift into the hole it leaves.
export class PriorityQueue<T> {
  #slots: (Slot<T> | undefined)[] = [];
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
      if (this.#compare(value, this.#slots[parent]!.value) >= 0) break;
      this.#slots[i] = takeSlot<T>(this.#slots, parent);
      i = parent;
    }
    this.#slots[i] = { value };
  }

  pop(this: Mut<this>): T | undefined {
    if (this.#slots.length === 0) return undefined;
    const last = this.#slots.pop()!;
    if (this.#slots.length === 0) return last.value;
    const top = takeSlot<T>(this.#slots, 0);
    const n = this.#slots.length;
    let i: usize = 0;
    while (true) {
      const left = 2 * i + 1;
      if (left >= n) break;
      const right = left + 1;
      const child =
        right < n &&
        this.#compare(this.#slots[right]!.value, this.#slots[left]!.value) < 0
          ? right
          : left;
      if (this.#compare(this.#slots[child]!.value, last.value) >= 0) break;
      this.#slots[i] = takeSlot<T>(this.#slots, child);
      i = child;
    }
    this.#slots[i] = last;
    return top.value;
  }

  // The element pop would give, left in place.
  peek(): Ref<T> | undefined {
    if (this.#slots.length === 0) return undefined;
    return this.#slots[0]!.value;
  }

  clear(this: Mut<this>): void {
    this.#slots = [];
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
  while (rest.length > 0) to.push(rest.pop() as T);
}

function removeAt<T>(a: Mut<T[]>, i: usize): T {
  let out = a.splice(i as i64, 1);
  return out.pop() as T;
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

  #find<A extends Lifetime>(
    node: Ref<BTreeNode<K, V>, A>,
    key: Ref<K>,
  ): Ref<V, A> | undefined {
    const i = this.#lowerBound(node, key);
    if (i < node.keys.length && this.#compare(node.keys[i], key) === 0)
      return node.values[i];
    if (node.children.length === 0) return undefined;
    return this.#find(node.children[i], key);
  }

  has(key: Ref<K>): boolean {
    return this.#holds(this.#root[0], key);
  }

  #holds(node: Ref<BTreeNode<K, V>>, key: Ref<K>): boolean {
    const i = this.#lowerBound(node, key);
    if (i < node.keys.length && this.#compare(node.keys[i], key) === 0)
      return true;
    return node.children.length > 0 && this.#holds(node.children[i], key);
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
    if (root.keys.length === 0 && root.children.length > 0)
      root = root.children.pop()!;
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
    this.#walk(this.#root[0], undefined, f);
  }

  // Each entry whose key is at least low and below high, in key order.
  forRange(
    low: Ref<K>,
    high: Ref<K>,
    f: (value: Ref<V>, key: Ref<K>) => void,
  ): void {
    this.#walk(this.#root[0], { low, high }, f);
  }

  // In order, with a stack of the nodes above and the index of the key each is at.
  #walk(
    root: Ref<BTreeNode<K, V>>,
    range: { low: Ref<K>; high: Ref<K> } | undefined,
    f: (value: Ref<V>, key: Ref<K>) => void,
  ): void {
    let nodes: Ref<BTreeNode<K, V>>[] = [];
    let at: usize[] = [];
    nodes.push(root);
    while (true) {
      const n = nodes[nodes.length - 1];
      const i = range === undefined ? 0 : this.#lowerBound(n, range.low);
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
      if (range !== undefined && this.#compare(n.keys[i], range.high) >= 0)
        return;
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
    const found =
      i < node.keys.length && this.#compare(node.keys[i], key) === 0;
    if (node.children.length === 0) {
      if (!found) return false;
      removeAt(node.keys, i);
      removeAt(node.values, i);
      return true;
    }
    if (found) {
      if (node.children[i].keys.length >= DEGREE) {
        const [k, v] = takeLast(node.children[i]);
        node.keys[i] = k;
        node.values[i] = v;
        return true;
      }
      if (node.children[i + 1].keys.length >= DEGREE) {
        const [k, v] = takeFirst(node.children[i + 1]);
        node.keys[i] = k;
        node.values[i] = v;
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
  if (node.children[i].children.length > 0)
    right.children = node.children[i].children.splice(DEGREE as i64);
  const k = node.children[i].keys.pop() as K;
  const v = node.children[i].values.pop() as V;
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
    const lastKey = node.children[i - 1].keys.pop() as K;
    const lastValue = node.children[i - 1].values.pop() as V;
    const k = replace<K>(node.keys[i - 1], lastKey);
    const v = replace<V>(node.values[i - 1], lastValue);
    node.children[i].keys.unshift(k);
    node.children[i].values.unshift(v);
    if (node.children[i - 1].children.length > 0) {
      const c = node.children[i - 1].children.pop()!;
      node.children[i].children.unshift(c);
    }
    return i;
  }
  if (
    i + 1 < node.children.length &&
    node.children[i + 1].keys.length >= DEGREE
  ) {
    const firstKey = node.children[i + 1].keys.shift() as K;
    const firstValue = node.children[i + 1].values.shift() as V;
    const k = replace<K>(node.keys[i], firstKey);
    const v = replace<V>(node.values[i], firstValue);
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
  if (node.children.length === 0)
    return [node.keys.pop() as K, node.values.pop() as V];
  const last = node.children.length - 1;
  const i = topUp(node, last);
  return takeLast(node.children[i]);
}

// Takes the first entry out of node's subtree, which has at least DEGREE keys.
function takeFirst<K, V>(node: Mut<BTreeNode<K, V>>): [K, V] {
  if (node.children.length === 0)
    return [node.keys.shift() as K, node.values.shift() as V];
  topUp(node, 0);
  return takeFirst(node.children[0]);
}

// The first or the last key under node, or undefined when it has none.
function edgeKey<K, V, A extends Lifetime>(
  node: Ref<BTreeNode<K, V>, A>,
  last: boolean,
): Ref<K, A> | undefined {
  if (node.children.length > 0)
    return edgeKey(node.children[last ? node.children.length - 1 : 0], last);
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
    while (all.length > 0) yield all.pop() as T;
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
    if (at < this.#words.length)
      this.#words[at] &= ~((1 as u64) << ((bit % 64) as u64));
  }

  has(bit: usize): boolean {
    const at = bit / 64;
    return (
      at < this.#words.length &&
      (this.#words[at] & ((1 as u64) << ((bit % 64) as u64))) !== 0
    );
  }

  // The bits set in this or other, as a new set.
  union(other: Ref<BitSet>): BitSet {
    let out = new BitSet();
    const n =
      this.#words.length > other.#words.length
        ? this.#words.length
        : other.#words.length;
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
    const n =
      this.#words.length < other.#words.length
        ? this.#words.length
        : other.#words.length;
    for (let i: usize = 0; i < n; i++)
      out.#words.push(this.#words[i] & other.#words[i]);
    return out;
  }

  // The bits set, lowest first.
  *[Symbol.iterator](): Generator<usize> {
    for (let i: usize = 0; i < this.#words.length; i++) {
      for (let b: usize = 0; b < 64; b++) {
        if ((this.#words[i] & ((1 as u64) << (b as u64))) !== 0)
          yield i * 64 + b;
      }
    }
  }
}

// Persistent collections are tries of nodes held in Rcs: an update copies the nodes on one path
// from the root and shares every other node with the version it came from, so clone() is a count.
const TRIE_BITS: usize = 5;
const TRIE_MASK: usize = 31;

// A list trie's node: elements in a leaf, up to 32 children otherwise.
class PersistentListNode<T> {
  children: Rc<PersistentListNode<T>>[] = [];
  values: T[] = [];
}

function listRead<T>(
  node: Ref<Rc<PersistentListNode<T>>>,
  shift: usize,
  i: usize,
): T {
  if (shift === 0) return node.values[i & TRIE_MASK].clone();
  return listRead<T>(
    node.children[(i >> shift) & TRIE_MASK],
    shift - TRIE_BITS,
    i,
  );
}

// A copy of node with index i, inside it or one past its end, holding value.
function listPut<T>(
  node: Ref<Rc<PersistentListNode<T>>>,
  shift: usize,
  i: usize,
  value: T,
): PersistentListNode<T> {
  let out = new PersistentListNode<T>();
  const at = (i >> shift) & TRIE_MASK;
  if (shift === 0) {
    out.values = node.values.clone();
    if (at === out.values.length) out.values.push(value);
    else out.values[at] = value;
    return out;
  }
  out.children = node.children.clone();
  if (at === out.children.length)
    out.children.push(listPath<T>(shift - TRIE_BITS, value));
  else
    out.children[at] = new Rc(
      listPut<T>(node.children[at], shift - TRIE_BITS, i, value),
    );
  return out;
}

// A new branch down to a leaf holding only value.
function listPath<T>(shift: usize, value: T): Rc<PersistentListNode<T>> {
  let node = new PersistentListNode<T>();
  if (shift === 0) node.values.push(value);
  else node.children.push(listPath<T>(shift - TRIE_BITS, value));
  return new Rc(node);
}

// An immutable list: push and set give a new list sharing all but one path of nodes with this
// one, in O(log32 n), and get is O(log32 n). It holds Rcs, so it stays on one thread.
export class PersistentList<T> {
  #root: Rc<PersistentListNode<T>> = new Rc(new PersistentListNode<T>());
  #length: usize = 0;
  #shift: usize = 0;

  get length(): usize {
    return this.#length;
  }

  // A clone of the element at i, or undefined past the end.
  get(i: usize): T | undefined {
    if (i >= this.#length) return undefined;
    return listRead<T>(this.#root, this.#shift, i);
  }

  push(value: T): PersistentList<T> {
    let out = new PersistentList<T>();
    out.#length = this.#length + 1;
    if (this.#length === (TRIE_MASK + 1) << this.#shift) {
      let top = new PersistentListNode<T>();
      top.children.push(this.#root.clone());
      top.children.push(listPath<T>(this.#shift, value));
      out.#root = new Rc(top);
      out.#shift = this.#shift + TRIE_BITS;
      return out;
    }
    out.#root = new Rc(
      listPut<T>(this.#root, this.#shift, this.#length, value),
    );
    out.#shift = this.#shift;
    return out;
  }

  set(i: usize, value: T): PersistentList<T> {
    if (i >= this.#length)
      panic(
        `index out of bounds: the len is ${this.#length} but the index is ${i}`,
      );
    let out = new PersistentList<T>();
    out.#root = new Rc(listPut<T>(this.#root, this.#shift, i, value));
    out.#length = this.#length;
    out.#shift = this.#shift;
    return out;
  }

  // Clones of the elements, in order.
  toArray(): T[] {
    let out: T[] = [];
    for (let i: usize = 0; i < this.#length; i++)
      out.push(listRead<T>(this.#root, this.#shift, i));
    return out;
  }

  forEach(f: (value: Ref<T>, index: usize) => void): void {
    const all = this.toArray();
    for (let i: usize = 0; i < all.length; i++) f(all[i], i);
  }

  *[Symbol.iterator](): Generator<T> {
    let all = this.toArray();
    all.reverse();
    while (all.length > 0) yield all.pop() as T;
  }
}

// A map trie's node: up to MAP_LEAF entries in a leaf, kept in a Map so keys compare as Map's
// do, or 32 children chosen by the next five bits of a key's hash.
class PersistentMapNode<K, V> {
  children: Rc<PersistentMapNode<K, V>>[] = [];
  entries: Map<K, V> = new Map<K, V>();
}

const MAP_LEAF: usize = 8;
// A leaf this deep takes every key that reaches it, since a hash has no more bits to split on.
const MAP_DEEPEST: usize = 60;

function mapHash<K>(key: Ref<K>): u64 {
  return __keyHash(key.clone());
}

function mapSlot(hash: u64, shift: usize): usize {
  return ((hash >> (shift as u64)) & (TRIE_MASK as u64)) as usize;
}

function mapGet<K, V>(
  node: Ref<Rc<PersistentMapNode<K, V>>>,
  hash: u64,
  shift: usize,
  key: Ref<K>,
): V | undefined {
  if (node.children.length > 0)
    return mapGet<K, V>(
      node.children[mapSlot(hash, shift)],
      hash,
      shift + TRIE_BITS,
      key,
    );
  const found = node.entries.get(key.clone());
  if (found === undefined) return undefined;
  return found.clone();
}

function mapHas<K, V>(
  node: Ref<Rc<PersistentMapNode<K, V>>>,
  hash: u64,
  shift: usize,
  key: Ref<K>,
): boolean {
  if (node.children.length > 0)
    return mapHas<K, V>(
      node.children[mapSlot(hash, shift)],
      hash,
      shift + TRIE_BITS,
      key,
    );
  return node.entries.has(key.clone());
}

// A copy of node with key holding value, a full leaf split 32 ways.
function mapPut<K, V>(
  node: Ref<Rc<PersistentMapNode<K, V>>>,
  hash: u64,
  shift: usize,
  key: K,
  value: V,
): PersistentMapNode<K, V> {
  let out = new PersistentMapNode<K, V>();
  if (node.children.length > 0) {
    const at = mapSlot(hash, shift);
    out.children = node.children.clone();
    out.children[at] = new Rc(
      mapPut<K, V>(node.children[at], hash, shift + TRIE_BITS, key, value),
    );
    return out;
  }
  out.entries = node.entries.clone();
  out.entries.set(key, value);
  if (out.entries.size <= MAP_LEAF || shift >= MAP_DEEPEST) return out;
  let parts: PersistentMapNode<K, V>[] = [];
  for (let i: usize = 0; i <= TRIE_MASK; i++)
    parts.push(new PersistentMapNode<K, V>());
  out.entries.forEach((v, k) => {
    parts[mapSlot(mapHash<K>(k), shift)].entries.set(k.clone(), v.clone());
  });
  let split = new PersistentMapNode<K, V>();
  parts.reverse();
  while (parts.length > 0) split.children.push(new Rc(parts.pop()!));
  return split;
}

// A copy of node without key, which it holds.
// ponytail: emptied leaves stay split; merge them back if maps that shrink a lot matter.
function mapDelete<K, V>(
  node: Ref<Rc<PersistentMapNode<K, V>>>,
  hash: u64,
  shift: usize,
  key: Ref<K>,
): PersistentMapNode<K, V> {
  let out = new PersistentMapNode<K, V>();
  if (node.children.length > 0) {
    const at = mapSlot(hash, shift);
    out.children = node.children.clone();
    out.children[at] = new Rc(
      mapDelete<K, V>(node.children[at], hash, shift + TRIE_BITS, key),
    );
    return out;
  }
  out.entries = node.entries.clone();
  out.entries.delete(key.clone());
  return out;
}

function mapGather<K, V>(
  node: Ref<Rc<PersistentMapNode<K, V>>>,
  out: Mut<[K, V][]>,
): void {
  for (let i: usize = 0; i < node.children.length; i++)
    mapGather<K, V>(node.children[i], out);
  node.entries.forEach((v, k) => out.push([k.clone(), v.clone()]));
}

// An immutable map, a hash trie: set and delete give a new map sharing all but one path of nodes
// with this one, and get is O(log32 n). Keys compare as Map's do; iteration goes in the trie's
// order, not the order keys were set. It holds Rcs, so it stays on one thread.
export class PersistentMap<K, V> {
  #root: Rc<PersistentMapNode<K, V>> = new Rc(new PersistentMapNode<K, V>());
  #size: usize = 0;

  get size(): usize {
    return this.#size;
  }

  // A clone of the key's value, or undefined when it is absent.
  get(key: K): V | undefined {
    return mapGet<K, V>(this.#root, mapHash<K>(key), 0, key);
  }

  has(key: K): boolean {
    return mapHas<K, V>(this.#root, mapHash<K>(key), 0, key);
  }

  set(key: K, value: V): PersistentMap<K, V> {
    const hash = mapHash<K>(key);
    let out = new PersistentMap<K, V>();
    out.#size = mapHas<K, V>(this.#root, hash, 0, key)
      ? this.#size
      : this.#size + 1;
    out.#root = new Rc(mapPut<K, V>(this.#root, hash, 0, key, value));
    return out;
  }

  delete(key: K): PersistentMap<K, V> {
    const hash = mapHash<K>(key);
    let out = new PersistentMap<K, V>();
    if (!mapHas<K, V>(this.#root, hash, 0, key)) {
      out.#root = this.#root.clone();
      out.#size = this.#size;
      return out;
    }
    out.#root = new Rc(mapDelete<K, V>(this.#root, hash, 0, key));
    out.#size = this.#size - 1;
    return out;
  }

  // Clones of the entries, keys and values, in the trie's order.
  entries(): [K, V][] {
    let out: [K, V][] = [];
    mapGather<K, V>(this.#root, out);
    return out;
  }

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

  forEach(f: (value: Ref<V>, key: Ref<K>) => void): void {
    for (const [key, value] of this.entries()) f(value, key);
  }

  *[Symbol.iterator](): Generator<[K, V]> {
    let all = this.entries();
    all.reverse();
    while (all.length > 0) yield all.pop()!;
  }
}
