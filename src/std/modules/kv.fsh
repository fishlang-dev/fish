import { closeSync, constants, fstatSync, fsyncSync, ftruncateSync, openSync, readSync, writeSync } from "std:fs";
import { crc32 } from "std:zlib";

// The data file is pages of PAGE bytes: page 0 the header, the rest B-tree nodes and the pages
// holding large values. A commit appends each page it changed to the log beside the file, then a
// commit record, syncs the log, writes the pages in place, syncs the file and empties the log. A
// crash anywhere leaves either an empty log, or one whose commit record says its pages can be
// written again; a log with no valid commit record at its end is dropped.
const PAGE: i64 = 4096;
const MAGIC = "fishkv01";
const LEAF: u8 = 1;
const BRANCH: u8 = 2;
const OVERFLOW: u8 = 3;
// The log's records: a page image, or the commit closing the pages before it.
const LOGGED_PAGE: u8 = 1;
const LOGGED_COMMIT: u8 = 2;
const RECORD: i64 = 16;
// A key this long or shorter fits three to a branch page, which every split needs.
const MAX_KEY: i64 = 1024;
// A key and value longer than this together keep the value in a chain of pages of its own.
const INLINE: i64 = 1024;
// LeafCell flags: the key or the value was given as a string, and the value lives in a page chain.
const KEY_TEXT: i64 = 1;
const VALUE_TEXT: i64 = 2;
const VALUE_CHAINED: i64 = 4;

export type KvOptions = { create?: boolean };

// Which keys range gives, compared by their bytes: from start, before end, beginning with prefix,
// last first when reverse, and at most limit of them.
export type KvRange = { start?: string | u8[]; end?: string | u8[]; prefix?: string | u8[]; reverse?: boolean; limit?: i64 };

// A key and its value, each a string when it was given as one.
export type KvEntry = { key: string | u8[]; value: string | u8[] };

class LeafCell {
  key: u8[];
  flags: i64;
  // The value's bytes, or for a chained value its first page then its length.
  body: u8[];
  constructor(key: u8[], flags: i64, body: u8[]) {
    this.key = key;
    this.flags = flags;
    this.body = body;
  }
}

// A page decoded. A leaf holds cells in key order; a branch holds one more child than keys, the
// child after keys[i] holding the keys at or after it.
class Node {
  leaf: boolean;
  cells: LeafCell[] = [];
  keys: u8[][] = [];
  children: i64[] = [];
  constructor(leaf: boolean) {
    this.leaf = leaf;
  }
}

class Split {
  key: u8[];
  right: i64;
  constructor(key: u8[], right: i64) {
    this.key = key;
    this.right = right;
  }
}

// A transaction: the pages it changed, kept until its store commits them, over the pages the
// last commit left on disk. update hands one out to change; view hands one out to read.
export class KvTx {
  #fd: i64;
  #root: i64;
  #pages: i64;
  #dirty: Map<i64, u8[]> = new Map();

  constructor(fd: i64, root: i64, pages: i64) {
    this.#fd = fd;
    this.#root = root;
    this.#pages = pages;
  }

  get(this: Ref<this>, key: string | u8[]): string | u8[] | null throws IoError {
    const k = bytesOf(key);
    let at = this.#root;
    while (true) {
      const node = this.#node(at);
      if (!node.leaf) {
        at = node.children[childFor(node.keys, k) as usize];
        continue;
      }
      const [i, found] = search(node.cells, k);
      if (!found) return null;
      return this.#value(node.cells[i as usize]);
    }
    return null;
  }

  has(this: Ref<this>, key: string | u8[]): boolean throws IoError {
    return this.get(key) !== null;
  }

  put(this: Mut<this>, key: string | u8[], value: string | u8[]): void throws IoError {
    const k = bytesOf(key);
    if (k.length as i64 > MAX_KEY) throw invalid("a key is at most " + String(MAX_KEY) + " bytes, not " + String(k.length));
    const v = bytesOf(value);
    let flags = (typeof key === "string" ? KEY_TEXT : 0) | (typeof value === "string" ? VALUE_TEXT : 0);
    let body: u8[] = [];
    if ((k.length + v.length) as i64 > INLINE) {
      body = new Array(16).fill(0 as u8);
      putInt(body, 0, this.#chain(v), 8);
      putInt(body, 8, v.length as i64, 8);
      flags = flags | VALUE_CHAINED;
    } else {
      body = v;
    }
    const split = this.#insert(this.#root, new LeafCell(k, flags, body));
    if (split !== null) {
      let root = new Node(false);
      root.children.push(this.#root);
      root.children.push(split.right);
      root.keys.push(split.key);
      const at = this.#allocate();
      this.#write(at, root);
      this.#root = at;
    }
  }

  // Whether the key was there to delete.
  delete(this: Mut<this>, key: string | u8[]): boolean throws IoError {
    const k = bytesOf(key);
    if (!this.has(k.clone())) return false;
    this.#remove(this.#root, k);
    while (true) {
      const top = this.#node(this.#root);
      if (top.leaf || top.children.length > 1) break;
      this.#root = top.children[0];
    }
    return true;
  }

  range(this: Ref<this>, options: KvRange = {}): KvEntry[] throws IoError {
    let lo: u8[] | null = options.start === undefined ? null : bytesOf(options.start);
    let hi: u8[] | null = options.end === undefined ? null : bytesOf(options.end);
    if (options.prefix !== undefined) {
      const p = bytesOf(options.prefix);
      if (lo === null || compare(lo, p) < 0) lo = p.clone();
      const after = successor(p);
      if (after !== null && (hi === null || compare(after, hi) < 0)) hi = after;
    }
    let out: KvEntry[] = [];
    const limit = options.limit ?? -1;
    if (limit === 0) return out;
    this.#collect(this.#root, lo, hi, options.reverse ?? false, limit, out);
    return out;
  }

  // The keys of node at, from lo up to hi, in order or reversed, until out holds limit.
  #collect(this: Ref<this>, at: i64, lo: Ref<u8[] | null>, hi: Ref<u8[] | null>, reverse: boolean, limit: i64, out: Mut<KvEntry[]>): void throws IoError {
    const node = this.#node(at);
    const n = (node.leaf ? node.cells.length : node.children.length) as i64;
    for (let j: i64 = 0; j < n; j++) {
      if (limit > 0 && (out.length as i64) >= limit) return;
      const i = reverse ? n - 1 - j : j;
      if (node.leaf) {
        const cell: Ref<LeafCell> = node.cells[i as usize];
        if (lo !== null && compare(cell.key, lo) < 0) continue;
        if (hi !== null && compare(cell.key, hi) >= 0) continue;
        const key: string | u8[] = (cell.flags & KEY_TEXT) !== 0 ? new TextDecoder().decode(cell.key) : cell.key.clone();
        out.push({ key, value: this.#value(cell) });
        continue;
      }
      // Child i holds the keys from keys[i - 1] up to keys[i].
      if (hi !== null && i > 0 && compare(node.keys[(i - 1) as usize], hi) >= 0) continue;
      if (lo !== null && i < (node.keys.length as i64) && compare(node.keys[i as usize], lo) <= 0) continue;
      this.#collect(node.children[i as usize], lo, hi, reverse, limit, out);
    }
  }

  #insert(this: Mut<this>, at: i64, cell: LeafCell): Split | null throws IoError {
    let node = this.#node(at);
    if (node.leaf) {
      const [i, found] = search(node.cells, cell.key);
      if (found) node.cells[i as usize] = cell;
      else node.cells.splice(i, 0, cell);
      if (size(node) <= PAGE) {
        this.#write(at, node);
        return null;
      }
      const m = middle(node);
      let right = new Node(true);
      right.cells = node.cells.splice(m);
      const key = right.cells[0].key.clone();
      const there = this.#allocate();
      this.#write(at, node);
      this.#write(there, right);
      return new Split(key, there);
    }
    const i = childFor(node.keys, cell.key);
    const split = this.#insert(node.children[i as usize], cell);
    if (split === null) return null;
    node.keys.splice(i, 0, split.key);
    node.children.splice(i + 1, 0, split.right);
    if (size(node) <= PAGE) {
      this.#write(at, node);
      return null;
    }
    const m = middle(node);
    let right = new Node(false);
    right.keys = node.keys.splice(m + 1);
    right.children = node.children.splice(m + 1);
    const key = node.keys.pop()!;
    const there = this.#allocate();
    this.#write(at, node);
    this.#write(there, right);
    return new Split(key, there);
  }

  // Removes key below at, giving whether at is left empty. An empty child is unlinked from its
  // branch unless it is the branch's last.
  #remove(this: Mut<this>, at: i64, key: Ref<u8[]>): boolean throws IoError {
    let node = this.#node(at);
    if (node.leaf) {
      const [i, found] = search(node.cells, key);
      if (found) {
        node.cells.splice(i, 1);
        this.#write(at, node);
      }
      return node.cells.length === 0;
    }
    const i = childFor(node.keys, key);
    if (!this.#remove(node.children[i as usize], key) || node.children.length < 2) return false;
    node.children.splice(i, 1);
    node.keys.splice(i === 0 ? 0 : i - 1, 1);
    this.#write(at, node);
    return false;
  }

  // ponytail: pages are only ever added, so a deleted or overwritten value's pages stay in the
  // file unused; reusing them needs a free list.
  #allocate(this: Mut<this>): i64 {
    const at = this.#pages;
    this.#pages = this.#pages + 1;
    return at;
  }

  // Writes value into a chain of new pages, giving the first.
  #chain(this: Mut<this>, value: Ref<u8[]>): i64 {
    const room = PAGE - 9;
    const count = ((value.length as i64) + room - 1) / room;
    const first = this.#pages;
    for (let i: i64 = 0; i < count; i++) {
      let page: u8[] = new Array(PAGE).fill(0 as u8);
      page[0] = OVERFLOW;
      putInt(page, 1, i + 1 < count ? first + i + 1 : 0, 8);
      const from = i * room;
      const to = Math.min(from + room, value.length as i64);
      for (let j = from; j < to; j++) page[(9 + j - from) as usize] = value[j as usize];
      const at = this.#allocate();
      this.#dirty.set(at, page);
    }
    return first;
  }

  #value(this: Ref<this>, cell: Ref<LeafCell>): string | u8[] throws IoError {
    let bytes: u8[] = [];
    if ((cell.flags & VALUE_CHAINED) === 0) {
      bytes = cell.body.clone();
    } else {
      let at = getInt(cell.body, 0, 8);
      const length = getInt(cell.body, 8, 8);
      while (at !== 0) {
        const page = this.#page(at);
        const take = Math.min(PAGE - 9, length - (bytes.length as i64));
        for (let j: i64 = 0; j < take; j++) bytes.push(page[(9 + j) as usize]);
        at = getInt(page, 1, 8);
      }
    }
    if ((cell.flags & VALUE_TEXT) !== 0) return new TextDecoder().decode(bytes);
    return bytes;
  }

  #node(this: Ref<this>, at: i64): Node throws IoError {
    return decode(this.#page(at));
  }

  #write(this: Mut<this>, at: i64, node: Ref<Node>): void {
    this.#dirty.set(at, encode(node));
  }

  #page(this: Ref<this>, at: i64): u8[] throws IoError {
    const dirty = this.#dirty.get(at);
    if (dirty !== undefined) return dirty.clone();
    return readPage(this.#fd, at);
  }

  // Starts an empty tree in a new file.
  __fresh(this: Mut<this>): void {
    this.#root = this.#allocate();
    this.#write(this.#root, new Node(true));
  }

  __root(this: Ref<this>): i64 {
    return this.#root;
  }

  __pages(this: Ref<this>): i64 {
    return this.#pages;
  }

  // The pages the transaction changed, and the header recording its root and page count, which
  // the store commits; the transaction is spent by it.
  __changes(this: Mut<this>): Map<i64, u8[]> {
    let changes: Map<i64, u8[]> = new Map();
    if (this.#dirty.size === 0) return changes;
    changes.set(0, header(this.#root, this.#pages));
    for (const [at, page] of this.#dirty) changes.set(at, page.clone());
    return changes;
  }
}

// A durable, transactional key-value store in one file, as bbolt and LMDB keep one: a B-tree of
// keys sorted by their bytes, changed in transactions that a crash either keeps whole or loses
// whole. One writer at a time, which update's Mut borrow holds; a reader sees the last commit.
// Its calls block, as std:sqlite's synchronous ones do: async code runs them in spawnBlocking.
export class KvStore {
  #fd: i64 = -1;
  #log: i64 = -1;
  #root: i64 = 0;
  #pages: i64 = 0;
  // Why the store can no longer be used: a commit that reached the log but not the file, which
  // opening the file again finishes.
  #broken: string | null = null;

  // Opens the store at path, creating it unless options.create is false, and finishes any commit a
  // crash interrupted. The log is path with "-wal" added.
  static open(path: string, options: KvOptions = {}): KvStore throws IoError {
    const flags = constants.O_RDWR | ((options.create ?? true) ? constants.O_CREAT : 0);
    let store = new KvStore();
    store.#fd = openSync(path, flags, 0o644);
    try {
      store.#log = openSync(path + "-wal", constants.O_RDWR | constants.O_CREAT, 0o644);
      replay(store.#fd, store.#log);
      if (fstatSync(store.#fd).size === 0) {
        let tx = new KvTx(store.#fd, 0, 1);
        tx.__fresh();
        store.#commit(tx);
      } else {
        const head = readPage(store.#fd, 0);
        if (new TextDecoder().decode(head.slice(0, 8)) !== MAGIC) throw invalid(path + " is not a key-value store");
        store.#root = getInt(head, 8, 8);
        store.#pages = getInt(head, 16, 8);
      }
    } catch (e) {
      store.close();
      throw e;
    }
    return store;
  }

  get(this: Ref<this>, key: string | u8[]): string | u8[] | null throws IoError {
    return this.view((tx) => tx.get(key));
  }

  has(this: Ref<this>, key: string | u8[]): boolean throws IoError {
    return this.view((tx) => tx.has(key));
  }

  range(this: Ref<this>, options: KvRange = {}): KvEntry[] throws IoError {
    return this.view((tx) => tx.range(options));
  }

  put(this: Mut<this>, key: string | u8[], value: string | u8[]): void throws IoError {
    let tx = this.#begin();
    tx.put(key, value);
    this.#commit(tx);
  }

  delete(this: Mut<this>, key: string | u8[]): boolean throws IoError {
    let tx = this.#begin();
    const had = tx.delete(key);
    this.#commit(tx);
    return had;
  }

  // Runs fn in a transaction and commits what it changed when it returns. If it throws, nothing it
  // did is kept and the error passes on.
  update<E = never>(this: Mut<this>, fn: (tx: Mut<KvTx>) => void throws E): void throws E | IoError {
    let tx = this.#begin();
    fn(tx);
    this.#commit(tx);
  }

  // Runs fn over the last commit, giving what it returns.
  view<T = void, E = never>(this: Ref<this>, fn: (tx: Ref<KvTx>) => T throws E): T throws E | IoError {
    this.#usable();
    const tx = new KvTx(this.#fd, this.#root, this.#pages);
    return fn(tx);
  }

  close(this: Mut<this>): void throws IoError {
    const fd = this.#fd;
    const log = this.#log;
    this.#fd = -1;
    this.#log = -1;
    if (log >= 0) closeSync(log);
    if (fd >= 0) closeSync(fd);
  }

  [Symbol.dispose](this: Mut<this>): void {
    try {
      this.close();
    } catch (e) {
    }
  }

  #usable(this: Ref<this>): void throws IoError {
    if (this.#fd < 0) throw invalid("the key-value store is closed");
    const broken = this.#broken;
    if (broken !== null) throw invalid(broken);
  }

  #begin(this: Mut<this>): KvTx throws IoError {
    this.#usable();
    return new KvTx(this.#fd, this.#root, this.#pages);
  }

  #commit(this: Mut<this>, tx: Mut<KvTx>): void throws IoError {
    const changes = tx.__changes();
    if (changes.size === 0) return;
    ftruncateSync(this.#log, 0);
    let log: u8[] = [];
    for (const [at, page] of changes) {
      let head: u8[] = new Array(RECORD).fill(0 as u8);
      head[0] = LOGGED_PAGE;
      putInt(head, 8, at, 8);
      let record = head.concat(page);
      const sum = checksum(record);
      putInt(record, 4, sum, 4);
      log = log.concat(record);
    }
    let commit: u8[] = new Array(RECORD).fill(0 as u8);
    commit[0] = LOGGED_COMMIT;
    putInt(commit, 8, changes.size as i64, 8);
    const sum = checksum(commit);
    putInt(commit, 4, sum, 4);
    log = log.concat(commit);
    writeAll(this.#log, log, 0);
    fsyncSync(this.#log);
    this.#root = tx.__root();
    this.#pages = tx.__pages();
    try {
      for (const [at, page] of changes) writeAll(this.#fd, page, at * PAGE);
      fsyncSync(this.#fd);
      ftruncateSync(this.#log, 0);
    } catch (e) {
      this.#broken = "a commit was logged but not written to the file; open the store again to finish it (" + e.message + ")";
      throw e;
    }
  }
}

// Writes the pages of the log's last committed transaction into the file, then empties the log.
// Reading stops at the first record that is short or fails its checksum, as a crash leaves the
// end of the log.
function replay(fd: i64, log: i64): void throws IoError {
  const length = fstatSync(log).size;
  if (length === 0) return;
  let bytes: u8[] = new Array(length).fill(0 as u8);
  let got: i64 = 0;
  while (got < length) {
    const n = readSync(log, bytes, got, length - got, got);
    if (n === 0) break;
    got = got + n;
  }
  let pending: i64[] = [];
  let at: i64 = 0;
  while (at + RECORD <= got) {
    const kind = bytes[at as usize];
    const size = kind === LOGGED_PAGE ? RECORD + PAGE : RECORD;
    if ((kind !== LOGGED_PAGE && kind !== LOGGED_COMMIT) || at + size > got) break;
    const record = bytes.slice(at, at + size);
    if (checksum(record) !== getInt(record, 4, 4)) break;
    if (kind === LOGGED_COMMIT) {
      if (getInt(record, 8, 8) === pending.length as i64) {
        for (const p of pending) writeAll(fd, bytes.slice(p + RECORD, p + RECORD + PAGE), getInt(bytes, p + 8, 8) * PAGE);
        fsyncSync(fd);
      }
      break;
    }
    pending.push(at);
    at = at + size;
  }
  ftruncateSync(log, 0);
  fsyncSync(log);
}

function readPage(fd: i64, at: i64): u8[] throws IoError {
  let page: u8[] = new Array(PAGE).fill(0 as u8);
  let got: i64 = 0;
  while (got < PAGE) {
    const n = readSync(fd, page, got, PAGE - got, at * PAGE + got);
    if (n === 0) break;
    got = got + n;
  }
  return page;
}

function writeAll(fd: i64, bytes: Ref<u8[]>, position: i64): void throws IoError {
  let done: i64 = 0;
  const length = bytes.length as i64;
  while (done < length) done = done + writeSync(fd, bytes, done, length - done, position + done);
}

// The CRC-32 of a log record with its checksum field read as zero.
function checksum(record: Ref<u8[]>): i64 {
  let copy = record.clone();
  putInt(copy, 4, 0, 4);
  return crc32(copy);
}

function header(root: i64, pages: i64): u8[] {
  let page: u8[] = new Array(PAGE).fill(0 as u8);
  put(page, 0, new TextEncoder().encode(MAGIC));
  putInt(page, 8, root, 8);
  putInt(page, 16, pages, 8);
  return page;
}

function invalid(message: string): IoError {
  let e = new IoError(message);
  e.code = "EINVAL";
  return e;
}

function bytesOf(data: Ref<string | u8[]>): u8[] {
  if (typeof data === "string") return new TextEncoder().encode(data);
  return data.clone();
}

// Orders a and b by their bytes, a shorter prefix first.
function compare(a: Ref<u8[]>, b: Ref<u8[]>): i64 {
  const n = Math.min(a.length as i64, b.length as i64);
  for (let i: i64 = 0; i < n; i++) {
    if (a[i as usize] !== b[i as usize]) return (a[i as usize] as i64) - (b[i as usize] as i64);
  }
  return (a.length as i64) - (b.length as i64);
}

// The first key after every key beginning with p, or null when there is none.
function successor(p: Ref<u8[]>): u8[] | null {
  let out = p.clone();
  while (out.length > 0) {
    const last = out.pop()!;
    if (last !== 255) {
      out.push(last + 1);
      return out;
    }
  }
  return null;
}

// Where key is or would go among cells, and whether it is there.
function search(cells: Ref<LeafCell[]>, key: Ref<u8[]>): [i64, boolean] {
  let lo: i64 = 0;
  let hi = cells.length as i64;
  while (lo < hi) {
    const mid = (lo + hi) / 2;
    const c = compare(cells[mid as usize].key, key);
    if (c === 0) return [mid, true];
    if (c < 0) lo = mid + 1;
    else hi = mid;
  }
  return [lo, false];
}

// The child of a branch whose keys hold key: the number of separators at or before it.
function childFor(keys: Ref<u8[][]>, key: Ref<u8[]>): i64 {
  let lo: i64 = 0;
  let hi = keys.length as i64;
  while (lo < hi) {
    const mid = (lo + hi) / 2;
    if (compare(keys[mid as usize], key) <= 0) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

function cellSize(cell: Ref<LeafCell>): i64 {
  return 7 + (cell.key.length as i64) + (cell.body.length as i64);
}

function size(node: Ref<Node>): i64 {
  let total: i64 = node.leaf ? 3 : 11;
  if (node.leaf) {
    for (const cell of node.cells) total = total + cellSize(cell);
  } else {
    for (const key of node.keys) total = total + 10 + (key.length as i64);
  }
  return total;
}

// Where to split an overfull node so each half holds about half its bytes: the first cell of the
// right leaf, or the key a branch moves up.
function middle(node: Ref<Node>): i64 {
  const half = size(node) / 2;
  const n = (node.leaf ? node.cells.length : node.keys.length) as i64;
  let total: i64 = 0;
  for (let i: i64 = 0; i < n; i++) {
    total = total + (node.leaf ? cellSize(node.cells[i as usize]) : 10 + (node.keys[i as usize].length as i64));
    if (total >= half) return Math.max(1, Math.min(i, n - 2));
  }
  return n / 2;
}

function encode(node: Ref<Node>): u8[] {
  let page: u8[] = new Array(PAGE).fill(0 as u8);
  let at: i64 = 3;
  if (node.leaf) {
    page[0] = LEAF;
    putInt(page, 1, node.cells.length as i64, 2);
    for (const cell of node.cells) {
      page[at as usize] = cell.flags as u8;
      putInt(page, at + 1, cell.key.length as i64, 2);
      putInt(page, at + 3, cell.body.length as i64, 4);
      at = put(page, at + 7, cell.key);
      at = put(page, at, cell.body);
    }
    return page;
  }
  page[0] = BRANCH;
  putInt(page, 1, node.keys.length as i64, 2);
  putInt(page, 3, node.children[0], 8);
  at = 11;
  for (let i: i64 = 0; i < (node.keys.length as i64); i++) {
    putInt(page, at, node.keys[i as usize].length as i64, 2);
    at = put(page, at + 2, node.keys[i as usize]);
    putInt(page, at, node.children[(i + 1) as usize], 8);
    at = at + 8;
  }
  return page;
}

function decode(page: Ref<u8[]>): Node {
  const count = getInt(page, 1, 2);
  if (page[0] === LEAF) {
    let node = new Node(true);
    let at: i64 = 3;
    for (let i: i64 = 0; i < count; i++) {
      const flags = page[at as usize] as i64;
      const keyLength = getInt(page, at + 1, 2);
      const bodyLength = getInt(page, at + 3, 4);
      at = at + 7;
      const key = page.slice(at, at + keyLength);
      const body = page.slice(at + keyLength, at + keyLength + bodyLength);
      node.cells.push(new LeafCell(key, flags, body));
      at = at + keyLength + bodyLength;
    }
    return node;
  }
  assert(page[0] === BRANCH, "the key-value store's file is corrupt: a tree page of kind " + String(page[0]));
  let node = new Node(false);
  node.children.push(getInt(page, 3, 8));
  let at: i64 = 11;
  for (let i: i64 = 0; i < count; i++) {
    const keyLength = getInt(page, at, 2);
    node.keys.push(page.slice(at + 2, at + 2 + keyLength));
    at = at + 2 + keyLength;
    node.children.push(getInt(page, at, 8));
    at = at + 8;
  }
  return node;
}

function put(page: Mut<u8[]>, at: i64, bytes: Ref<u8[]>): i64 {
  for (let i: i64 = 0; i < (bytes.length as i64); i++) page[(at + i) as usize] = bytes[i as usize];
  return at + (bytes.length as i64);
}

function putInt(bytes: Mut<u8[]>, at: i64, value: i64, width: i64): void {
  for (let i: i64 = 0; i < width; i++) bytes[(at + i) as usize] = ((value >> (8 * i)) & 0xff) as u8;
}

function getInt(bytes: Ref<u8[]>, at: i64, width: i64): i64 {
  let value: i64 = 0;
  for (let i: i64 = 0; i < width; i++) value = value | ((bytes[(at + i) as usize] as i64) << (8 * i));
  return value;
}
