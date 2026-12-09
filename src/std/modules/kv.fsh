import { closeSync, constants, existsSync, fstatSync, fsyncSync, ftruncateSync, openSync, readSync, renameSync, unlinkSync, writeSync } from "std:fs";
import { crc32 } from "std:zlib";

// The data file is pages of PAGE bytes: page 0 the header, the rest B-tree nodes, the pages
// holding large values and free pages. A commit appends each page it changed to the log beside
// the file, then a commit record, and syncs the log; until a checkpoint writes them into the file,
// a page's latest image is read from the log. A crash anywhere leaves a log whose committed
// transactions can be written into the file again, in order, up to the first record that is short
// or fails its checksum; the rest is dropped.
const PAGE: i64 = 4096;
const MAGIC = "fishkv01";
const LEAF: u8 = 1;
const BRANCH: u8 = 2;
const OVERFLOW: u8 = 3;
// A page no tree uses, holding the next free page; the header holds the first.
const FREE: u8 = 4;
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
// How many entries compact copies per transaction.
const BATCH: i64 = 1000;

// checkpointPages: how many pages the log holds before a commit writes them into the file, as
// SQLite's wal_autocheckpoint counts them.
export type KvOptions = { create?: boolean; checkpointPages?: i64 };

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
// last commit left in the log or the file. update hands one out to change; view hands one out to
// read.
export class KvTx {
  #fd: i64;
  #log: i64;
  // Where in the log each page's latest committed image starts.
  #logged: Ref<Map<i64, i64>>;
  #root: i64;
  #pages: i64;
  #free: i64;
  #freed: i64;
  #dirty: Map<i64, u8[]> = new Map();

  constructor(fd: i64, log: i64, logged: Ref<Map<i64, i64>>, head: Ref<u8[]>) {
    this.#fd = fd;
    this.#log = log;
    this.#logged = logged;
    this.#root = getInt(head, 8, 8);
    this.#pages = getInt(head, 16, 8);
    this.#free = getInt(head, 24, 8);
    this.#freed = getInt(head, 32, 8);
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
      const old = this.#root;
      this.#root = top.children[0];
      this.#release(old);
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
      if (found) {
        this.#releaseChain(node.cells[i as usize]);
        node.cells[i as usize] = cell;
      } else {
        node.cells.splice(i, 0, cell);
      }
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
  // branch and freed unless it is the branch's last.
  #remove(this: Mut<this>, at: i64, key: Ref<u8[]>): boolean throws IoError {
    let node = this.#node(at);
    if (node.leaf) {
      const [i, found] = search(node.cells, key);
      if (found) {
        this.#releaseChain(node.cells[i as usize]);
        node.cells.splice(i, 1);
        this.#write(at, node);
      }
      return node.cells.length === 0;
    }
    const i = childFor(node.keys, key);
    if (!this.#remove(node.children[i as usize], key) || node.children.length < 2) return false;
    this.#release(node.children[i as usize]);
    node.children.splice(i, 1);
    node.keys.splice(i === 0 ? 0 : i - 1, 1);
    this.#write(at, node);
    return false;
  }

  // A page for the transaction to fill: the first free one, else one past the end of the file.
  // Pages change in place under the log, so a page freed by this transaction or an earlier one is
  // safe to reuse at once.
  #allocate(this: Mut<this>): i64 throws IoError {
    const at = this.#free;
    if (at === 0) {
      const end = this.#pages;
      this.#pages = end + 1;
      return end;
    }
    this.#free = getInt(this.#page(at), 1, 8);
    this.#freed = this.#freed - 1;
    return at;
  }

  #release(this: Mut<this>, at: i64): void {
    let page: u8[] = new Array(PAGE).fill(0 as u8);
    page[0] = FREE;
    putInt(page, 1, this.#free, 8);
    this.#dirty.set(at, page);
    this.#free = at;
    this.#freed = this.#freed + 1;
  }

  // Frees the pages holding cell's value, when it has them.
  #releaseChain(this: Mut<this>, cell: Ref<LeafCell>): void throws IoError {
    if ((cell.flags & VALUE_CHAINED) === 0) return;
    let at = getInt(cell.body, 0, 8);
    while (at !== 0) {
      const next = getInt(this.#page(at), 1, 8);
      this.#release(at);
      at = next;
    }
  }

  // Writes value into a chain of pages, giving the first.
  #chain(this: Mut<this>, value: Ref<u8[]>): i64 throws IoError {
    const room = PAGE - 9;
    const count = ((value.length as i64) + room - 1) / room;
    let ats: i64[] = [];
    for (let i: i64 = 0; i < count; i++) ats.push(this.#allocate());
    for (let i: i64 = 0; i < count; i++) {
      let page: u8[] = new Array(PAGE).fill(0 as u8);
      page[0] = OVERFLOW;
      putInt(page, 1, i + 1 < count ? ats[(i + 1) as usize] : 0, 8);
      const from = i * room;
      const to = Math.min(from + room, value.length as i64);
      for (let j = from; j < to; j++) page[(9 + j - from) as usize] = value[j as usize];
      this.#dirty.set(ats[i as usize], page);
    }
    return ats[0];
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
    const logged = this.#logged.get(at);
    if (logged !== undefined) return readPage(this.#log, logged);
    return readPage(this.#fd, at * PAGE);
  }

  // Starts an empty tree in a new file.
  __fresh(this: Mut<this>): void throws IoError {
    this.#root = this.#allocate();
    this.#write(this.#root, new Node(true));
  }

  // The pages the transaction changed, and the header recording its root, page count and free
  // list, which the store commits; the transaction is spent by it.
  __changes(this: Mut<this>): Map<i64, u8[]> {
    let changes: Map<i64, u8[]> = new Map();
    if (this.#dirty.size === 0) return changes;
    changes.set(0, header(this.#root, this.#pages, this.#free, this.#freed));
    for (const [at, page] of this.#dirty) changes.set(at, page.clone());
    return changes;
  }
}

// A durable, transactional key-value store in one file, as bbolt and LMDB keep one: a B-tree of
// keys sorted by their bytes, changed in transactions that a crash either keeps whole or loses
// whole. One writer at a time, which update's Mut borrow holds; a reader sees the last commit.
// Its calls block, as std:sqlite's synchronous ones do: async code runs them in spawnBlocking.
export class KvStore {
  #path: string = "";
  #fd: i64 = -1;
  #log: i64 = -1;
  // The last commit's header page: its root, page count and free list.
  #head: u8[] = [];
  // Where in the log each page's latest image starts, and where the log ends.
  #logged: Map<i64, i64> = new Map();
  #logEnd: i64 = 0;
  #checkpointPages: i64 = 1000;
  // Why the store can no longer be used: a commit or checkpoint that failed partway, which
  // opening the file again finishes or drops.
  #broken: string | null = null;

  // Opens the store at path, creating it unless options.create is false, and finishes any commit
  // or checkpoint a crash interrupted. The log is path with "-wal" added.
  static open(path: string, options: KvOptions = {}): KvStore throws IoError {
    let store = new KvStore();
    store.#path = path;
    store.#checkpointPages = Math.max(1, options.checkpointPages ?? 1000);
    store.#load(options.create ?? true);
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
    this.#usable();
    let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
    tx.put(key, value);
    const changes = tx.__changes();
    this.#commit(changes);
  }

  delete(this: Mut<this>, key: string | u8[]): boolean throws IoError {
    this.#usable();
    let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
    const had = tx.delete(key);
    const changes = tx.__changes();
    this.#commit(changes);
    return had;
  }

  // Runs fn in a transaction and commits what it changed when it returns. If it throws, nothing it
  // did is kept and the error passes on.
  update<E = never>(this: Mut<this>, fn: (tx: Mut<KvTx>) => void throws E): void throws E | IoError {
    this.#usable();
    let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
    fn(tx);
    const changes = tx.__changes();
    this.#commit(changes);
  }

  // Runs fn over the last commit, giving what it returns.
  view<T = void, E = never>(this: Ref<this>, fn: (tx: Ref<KvTx>) => T throws E): T throws E | IoError {
    this.#usable();
    const tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
    return fn(tx);
  }

  // Writes the pages the log holds into the file and empties the log. Commits run one when the log
  // holds checkpointPages pages, and close runs one.
  checkpoint(this: Mut<this>): void throws IoError {
    this.#usable();
    if (this.#logEnd === 0) return;
    try {
      for (const [at, position] of this.#logged) writeAll(this.#fd, readPage(this.#log, position), at * PAGE);
      fsyncSync(this.#fd);
      ftruncateSync(this.#log, 0);
    } catch (e) {
      this.#broken = "a checkpoint failed partway; open the store again to finish it (" + e.message + ")";
      throw e;
    }
    this.#logged = new Map();
    this.#logEnd = 0;
  }

  // Rewrites the store into as few pages as its keys need, dropping the free ones: every entry is
  // copied in key order into a new file beside it, which then replaces it. A crash before the
  // replacement leaves the store as it was.
  compact(this: Mut<this>): void throws IoError {
    this.checkpoint();
    const temp = this.#path + ".compact";
    for (const leftover of [temp, temp + "-wal"]) if (existsSync(leftover)) unlinkSync(leftover);
    {
      using copy = KvStore.open(temp);
      let after: u8[] | null = null;
      while (true) {
        const batch = after === null ? this.range({ limit: BATCH }) : this.range({ start: after.clone(), limit: BATCH });
        if (batch.length === 0) break;
        let last = bytesOf(batch[batch.length - 1].key);
        last.push(0);
        after = last;
        copy.update((tx) => {
          for (const e of batch) tx.put(copyOf(e.key), copyOf(e.value));
        });
      }
      copy.close();
    }
    unlinkSync(temp + "-wal");
    renameSync(temp, this.#path);
    this.close();
    this.#load(false);
  }

  close(this: Mut<this>): void throws IoError {
    try {
      if (this.#fd >= 0 && this.#broken === null) this.checkpoint();
    } finally {
      const fd = this.#fd;
      const log = this.#log;
      this.#fd = -1;
      this.#log = -1;
      if (log >= 0) closeSync(log);
      if (fd >= 0) closeSync(fd);
    }
  }

  [Symbol.dispose](this: Mut<this>): void {
    try {
      this.close();
    } catch (e) {
    }
  }

  #load(this: Mut<this>, create: boolean): void throws IoError {
    this.#fd = openSync(this.#path, constants.O_RDWR | (create ? constants.O_CREAT : 0), 0o644);
    this.#logged = new Map();
    this.#logEnd = 0;
    this.#broken = null;
    try {
      this.#log = openSync(this.#path + "-wal", constants.O_RDWR | constants.O_CREAT, 0o644);
      replay(this.#fd, this.#log);
      if (fstatSync(this.#fd).size === 0) {
        this.#head = header(0, 1, 0, 0);
        let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
        tx.__fresh();
        const changes = tx.__changes();
        this.#commit(changes);
        this.checkpoint();
      } else {
        const head = readPage(this.#fd, 0);
        if (new TextDecoder().decode(head.slice(0, 8)) !== MAGIC) throw invalid(this.#path + " is not a key-value store");
        this.#head = head;
      }
    } catch (e) {
      this.close();
      throw e;
    }
  }

  #usable(this: Ref<this>): void throws IoError {
    if (this.#fd < 0) throw invalid("the key-value store is closed");
    const broken = this.#broken;
    if (broken !== null) throw invalid(broken);
  }

  // Appends changes to the log as one transaction and syncs it, then checkpoints when the log has
  // grown past checkpointPages.
  #commit(this: Mut<this>, changes: Map<i64, u8[]>): void throws IoError {
    if (changes.size === 0) return;
    let position = this.#logEnd;
    let placed: [i64, i64][] = [];
    try {
      for (const [at, page] of changes) {
        let head: u8[] = new Array(RECORD).fill(0 as u8);
        head[0] = LOGGED_PAGE;
        putInt(head, 8, at, 8);
        let record = head.concat(page);
        const sum = checksum(record);
        putInt(record, 4, sum, 4);
        writeAll(this.#log, record, position);
        placed.push([at, position + RECORD]);
        position = position + RECORD + PAGE;
      }
      let commit: u8[] = new Array(RECORD).fill(0 as u8);
      commit[0] = LOGGED_COMMIT;
      putInt(commit, 8, changes.size as i64, 8);
      const sum = checksum(commit);
      putInt(commit, 4, sum, 4);
      writeAll(this.#log, commit, position);
      fsyncSync(this.#log);
    } catch (e) {
      // What reached the log may or may not hold a whole commit; opening again decides.
      this.#broken = "a commit failed while writing the log; open the store again (" + e.message + ")";
      throw e;
    }
    this.#logEnd = position + RECORD;
    for (const [at, start] of placed) this.#logged.set(at, start);
    const head = changes.get(0);
    if (head !== undefined) this.#head = head.clone();
    if (this.#logEnd >= this.#checkpointPages * (RECORD + PAGE)) this.checkpoint();
  }
}

// Writes the log's committed transactions into the file in order, then empties the log. Reading
// stops at the first record that is short or fails its checksum, as a crash leaves the end of the
// log, and drops the pages after the last commit record.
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
  let applied = false;
  let at: i64 = 0;
  while (at + RECORD <= got) {
    const kind = bytes[at as usize];
    const size = kind === LOGGED_PAGE ? RECORD + PAGE : RECORD;
    if ((kind !== LOGGED_PAGE && kind !== LOGGED_COMMIT) || at + size > got) break;
    const record = bytes.slice(at, at + size);
    if (checksum(record) !== getInt(record, 4, 4)) break;
    at = at + size;
    if (kind === LOGGED_PAGE) {
      pending.push(at - size);
      continue;
    }
    if (getInt(record, 8, 8) !== pending.length as i64) break;
    for (const p of pending) writeAll(fd, bytes.slice(p + RECORD, p + RECORD + PAGE), getInt(bytes, p + 8, 8) * PAGE);
    pending = [];
    applied = true;
  }
  if (applied) fsyncSync(fd);
  ftruncateSync(log, 0);
  fsyncSync(log);
}

// The page at a byte position of fd, zeros past its end.
function readPage(fd: i64, position: i64): u8[] throws IoError {
  let page: u8[] = new Array(PAGE).fill(0 as u8);
  let got: i64 = 0;
  while (got < PAGE) {
    const n = readSync(fd, page, got, PAGE - got, position + got);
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

function header(root: i64, pages: i64, free: i64, freed: i64): u8[] {
  let page: u8[] = new Array(PAGE).fill(0 as u8);
  put(page, 0, new TextEncoder().encode(MAGIC));
  putInt(page, 8, root, 8);
  putInt(page, 16, pages, 8);
  putInt(page, 24, free, 8);
  putInt(page, 32, freed, 8);
  return page;
}

function copyOf(data: Ref<string | u8[]>): string | u8[] {
  if (typeof data === "string") return data.clone();
  return data.clone();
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
