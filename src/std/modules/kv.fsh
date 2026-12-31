import {
  closeSync,
  constants,
  existsSync,
  FileLock,
  fstatSync,
  fsyncSync,
  ftruncateSync,
  lockFileSync,
  openSync,
  readSync,
  renameSync,
  unlinkSync,
  writeSync,
} from "std:fs";
import { crc32 } from "std:zlib";

declare function usleep(microseconds: u32): i32;

// The data file is pages of PAGE bytes: page 0 the header, the rest B-tree nodes, the pages
// holding large values and free pages. A commit appends each page it changed to the log beside
// the file, then a commit record, and syncs the log; until a checkpoint writes them into the file,
// a page's latest image is read from the log. A crash anywhere leaves a log whose committed
// transactions can be written into the file again, in order, up to the first record that is short
// or fails its checksum; the rest is dropped.
//
// Since commits only append to the log and the file changes only at a checkpoint, a snapshot (the
// log's positions of the pages committed so far, over the file) stays true while the writer
// commits, frees and reuses pages. A snapshot holds a shared flock on the log for its life, and a
// checkpoint, which writes the file and empties the log, runs only when it can lock the log
// exclusively. So that snapshots following one another can't hold checkpoints off for ever, a
// snapshot first passes a gate, a shared flock on the file itself, which a checkpoint closes while
// it waits a little for the open ones. One process writes at a time: a store open for writing
// holds <path>-lock.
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
// LeafCell flags: the key or the value was given as a string, the value lives in a page chain,
// and the cell carries an expiration timestamp in milliseconds since the Unix epoch.
const KEY_TEXT: i64 = 1;
const VALUE_TEXT: i64 = 2;
const VALUE_CHAINED: i64 = 4;
const HAS_EXPIRY: i64 = 8;
const MAX_I64: i64 = 9223372036854775807;
// How many entries compact copies per transaction.
const BATCH: i64 = 1000;
// How many milliseconds a checkpoint waits for open snapshots to close. A commit waits only once
// the log has doubled since its last try that gave up, so a snapshot held open for long costs the
// writer this wait a few times, not at every commit.
const PATIENCE: i64 = 200;

// checkpointPages: how many pages the log holds before a commit writes them into the file, as
// SQLite's wal_autocheckpoint counts them. readOnly: only read, beside a writer in this process or
// another, each read seeing the last commit. wait: when another writer has the store open, wait
// for it to close rather than throw EAGAIN.
export type KvOptions = {
  create?: boolean;
  checkpointPages?: i64;
  readOnly?: boolean;
  wait?: boolean;
};

// Which keys range gives, compared by their bytes: from start, before end, beginning with prefix,
// last first when reverse, and at most limit of them.
export type KvRange = {
  start?: string | u8[];
  end?: string | u8[];
  prefix?: string | u8[];
  reverse?: boolean;
  limit?: i64;
};

// Options for put: ttl is how many milliseconds the key lives before it expires.
export type KvPutOptions = {
  ttl?: i64;
};

// A key and its value, each a string when it was given as one.
export type KvEntry = { key: string | u8[]; value: string | u8[] };

class LiveEntry {
  key: string | u8[];
  value: string | u8[];
  expiresAt: i64;
  constructor(key: string | u8[], value: string | u8[], expiresAt: i64) {
    this.key = key;
    this.value = value;
    this.expiresAt = expiresAt;
  }
}

class LeafCell {
  key: u8[];
  flags: i64;
  // The value's bytes, or for a chained value its first page then its length.
  body: u8[];
  // Unix time in milliseconds when this entry expires, or 0 when it does not expire.
  expiresAt: i64;
  constructor(key: u8[], flags: i64, body: u8[], expiresAt: i64 = 0) {
    this.key = key;
    this.flags = flags;
    this.body = body;
    this.expiresAt = expiresAt;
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
  #nextExpiry: i64;
  #dirty: Map<i64, u8[]> = new Map();

  constructor(fd: i64, log: i64, logged: Ref<Map<i64, i64>>, head: Ref<u8[]>) {
    this.#fd = fd;
    this.#log = log;
    this.#logged = logged;
    this.#root = getInt(head, 8, 8);
    this.#pages = getInt(head, 16, 8);
    this.#free = getInt(head, 24, 8);
    this.#freed = getInt(head, 32, 8);
    this.#nextExpiry = getInt(head, 40, 8);
  }

  get(
    this: Ref<this>,
    key: string | u8[],
  ): string | u8[] | null throws IoError {
    return this.#getAt(bytesOf(key), Date.now());
  }

  #getAt(
    this: Ref<this>,
    k: Ref<u8[]>,
    now: i64,
  ): string | u8[] | null throws IoError {
    let at = this.#root;
    while (true) {
      const node = this.#node(at);
      if (!node.leaf) {
        at = node.children[childFor(node.keys, k) as usize];
        continue;
      }
      const [i, found] = search(node.cells, k);
      if (!found) return null;
      const cell: Ref<LeafCell> = node.cells[i as usize];
      if (isExpired(cell, now)) return null;
      return this.#value(cell);
    }
    return null;
  }

  has(this: Ref<this>, key: string | u8[]): boolean throws IoError {
    return this.get(key) !== null;
  }

  put(
    this: Mut<this>,
    key: string | u8[],
    value: string | u8[],
    options: KvPutOptions = {},
  ): void throws IoError {
    const k = bytesOf(key);
    if ((k.length as i64) > MAX_KEY)
      throw invalid(
        "a key is at most " +
          String(MAX_KEY) +
          " bytes, not " +
          String(k.length),
      );
    const now = Date.now();
    let expiresAt: i64 = 0;
    if (options.ttl !== undefined) {
      const ttl = options.ttl;
      if (ttl <= 0)
        throw invalid("ttl must be positive, not " + String(ttl));
      expiresAt = ttl > MAX_I64 - now ? MAX_I64 : now + ttl;
    }
    this.#reclaimIfDue(now);
    this.__putAt(key, value, expiresAt);
  }

  __putAt(
    this: Mut<this>,
    key: string | u8[],
    value: string | u8[],
    expiresAt: i64,
  ): void throws IoError {
    const k = bytesOf(key);
    if ((k.length as i64) > MAX_KEY)
      throw invalid(
        "a key is at most " +
          String(MAX_KEY) +
          " bytes, not " +
          String(k.length),
      );
    const v = bytesOf(value);
    let flags =
      (typeof key === "string" ? KEY_TEXT : 0) |
      (typeof value === "string" ? VALUE_TEXT : 0) |
      (expiresAt > 0 ? HAS_EXPIRY : 0);
    let body: u8[] = [];
    if (((k.length + v.length) as i64) > INLINE) {
      body = new Array(16).fill(0 as u8);
      putInt(body, 0, this.#chain(v), 8);
      putInt(body, 8, v.length as i64, 8);
      flags = flags | VALUE_CHAINED;
    } else {
      body = v;
    }
    if (
      expiresAt > 0 &&
      (this.#nextExpiry === 0 || expiresAt < this.#nextExpiry)
    )
      this.#nextExpiry = expiresAt;
    const split = this.#insert(
      this.#root,
      new LeafCell(k, flags, body, expiresAt),
    );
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
    const now = Date.now();
    const k = bytesOf(key);
    const live = this.#getAt(k, now) !== null;
    this.#reclaimIfDue(now);
    if (!live) return false;
    this.#remove(this.#root, k);
    this.#collapseRoot();
    return true;
  }

  range(this: Ref<this>, options: KvRange = {}): KvEntry[] throws IoError {
    let lo: u8[] | null =
      options.start === undefined ? null : bytesOf(options.start);
    let hi: u8[] | null =
      options.end === undefined ? null : bytesOf(options.end);
    if (options.prefix !== undefined) {
      const p = bytesOf(options.prefix);
      if (lo === null || compare(lo, p) < 0) lo = p.clone();
      const after = successor(p);
      if (after !== null && (hi === null || compare(after, hi) < 0)) hi = after;
    }
    let out: KvEntry[] = [];
    const limit = options.limit ?? -1;
    if (limit === 0) return out;
    this.#collect(
      this.#root,
      lo,
      hi,
      options.reverse ?? false,
      limit,
      Date.now(),
      out,
    );
    return out;
  }

  __liveRange(
    this: Ref<this>,
    start: Ref<u8[] | null>,
    limit: i64,
    now: i64,
  ): LiveEntry[] throws IoError {
    let out: LiveEntry[] = [];
    if (limit === 0) return out;
    this.#collectLive(this.#root, start, limit, now, out);
    return out;
  }

  // The keys of node at, from lo up to hi, in order or reversed, until out holds limit.
  #collect(
    this: Ref<this>,
    at: i64,
    lo: Ref<u8[] | null>,
    hi: Ref<u8[] | null>,
    reverse: boolean,
    limit: i64,
    now: i64,
    out: Mut<KvEntry[]>,
  ): void throws IoError {
    const node = this.#node(at);
    const n = (node.leaf ? node.cells.length : node.children.length) as i64;
    for (let j: i64 = 0; j < n; j++) {
      if (limit > 0 && (out.length as i64) >= limit) return;
      const i = reverse ? n - 1 - j : j;
      if (node.leaf) {
        const cell: Ref<LeafCell> = node.cells[i as usize];
        if (lo !== null && compare(cell.key, lo) < 0) continue;
        if (hi !== null && compare(cell.key, hi) >= 0) continue;
        if (isExpired(cell, now)) continue;
        const key: string | u8[] =
          (cell.flags & KEY_TEXT) !== 0
            ? new TextDecoder().decode(cell.key)
            : cell.key.clone();
        out.push({ key, value: this.#value(cell) });
        continue;
      }
      // Child i holds the keys from keys[i - 1] up to keys[i].
      if (hi !== null && i > 0 && compare(node.keys[(i - 1) as usize], hi) >= 0)
        continue;
      if (
        lo !== null &&
        i < (node.keys.length as i64) &&
        compare(node.keys[i as usize], lo) <= 0
      )
        continue;
      this.#collect(
        node.children[i as usize],
        lo,
        hi,
        reverse,
        limit,
        now,
        out,
      );
    }
  }

  #collectLive(
    this: Ref<this>,
    at: i64,
    lo: Ref<u8[] | null>,
    limit: i64,
    now: i64,
    out: Mut<LiveEntry[]>,
  ): void throws IoError {
    const node = this.#node(at);
    const n = (node.leaf ? node.cells.length : node.children.length) as i64;
    for (let i: i64 = 0; i < n; i++) {
      if (limit > 0 && (out.length as i64) >= limit) return;
      if (node.leaf) {
        const cell: Ref<LeafCell> = node.cells[i as usize];
        if (lo !== null && compare(cell.key, lo) < 0) continue;
        if (isExpired(cell, now)) continue;
        const key: string | u8[] =
          (cell.flags & KEY_TEXT) !== 0
            ? new TextDecoder().decode(cell.key)
            : cell.key.clone();
        out.push(new LiveEntry(key, this.#value(cell), cell.expiresAt));
        continue;
      }
      if (
        lo !== null &&
        i < (node.keys.length as i64) &&
        compare(node.keys[i as usize], lo) <= 0
      )
        continue;
      this.#collectLive(node.children[i as usize], lo, limit, now, out);
    }
  }

  #reclaimIfDue(this: Mut<this>, now: i64): void throws IoError {
    if (this.#nextExpiry === 0 || this.#nextExpiry > now) return;
    const [_empty, next] = this.#prune(this.#root, now, true);
    this.#nextExpiry = next;
    this.#collapseRoot();
  }

  #collapseRoot(this: Mut<this>): void throws IoError {
    while (true) {
      const top = this.#node(this.#root);
      if (top.leaf || top.children.length > 1) break;
      const old = this.#root;
      this.#root = top.children[0];
      this.#release(old);
    }
  }

  // Drops every expired cell below at, releasing its overflow pages and any empty subtrees, and
  // returns whether at became empty (for a non-root node) along with the earliest remaining expiry.
  #prune(
    this: Mut<this>,
    at: i64,
    now: i64,
    isRoot: boolean,
  ): [boolean, i64] throws IoError {
    let node = this.#node(at);
    if (node.leaf) {
      let hasExpired = false;
      let minExpiry: i64 = 0;
      for (const cell of node.cells) {
        if (isExpired(cell, now)) {
          hasExpired = true;
        } else if (
          cell.expiresAt !== 0 &&
          (minExpiry === 0 || cell.expiresAt < minExpiry)
        ) {
          minExpiry = cell.expiresAt;
        }
      }
      if (!hasExpired) return [false, minExpiry];
      let kept: LeafCell[] = [];
      for (const cell of node.cells) {
        if (isExpired(cell, now)) {
          this.#releaseChain(cell);
        } else {
          kept.push(
            new LeafCell(
              cell.key.clone(),
              cell.flags,
              cell.body.clone(),
              cell.expiresAt,
            ),
          );
        }
      }
      node.cells = kept;
      if (node.cells.length > 0 || isRoot) this.#write(at, node);
      return [!isRoot && node.cells.length === 0, minExpiry];
    }
    let minExpiry: i64 = 0;
    let changed = false;
    for (let i = (node.children.length as i64) - 1; i >= 0; i--) {
      const [childEmpty, childMin] = this.#prune(
        node.children[i as usize],
        now,
        false,
      );
      if (childMin !== 0 && (minExpiry === 0 || childMin < minExpiry))
        minExpiry = childMin;
      if (childEmpty) {
        if (node.children.length >= 2) {
          this.#release(node.children[i as usize]);
          node.children.splice(i, 1);
          node.keys.splice(i === 0 ? 0 : i - 1, 1);
          changed = true;
        } else {
          this.#release(node.children[0]);
          if (isRoot) {
            this.#write(at, new Node(true));
            return [false, 0];
          }
          return [true, 0];
        }
      }
    }
    if (changed) this.#write(at, node);
    return [false, minExpiry];
  }

  #insert(
    this: Mut<this>,
    at: i64,
    cell: LeafCell,
  ): Split | null throws IoError {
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
    if (
      !this.#remove(node.children[i as usize], key) ||
      node.children.length < 2
    )
      return false;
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
      for (let j = from; j < to; j++)
        page[(9 + j - from) as usize] = value[j as usize];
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
    return committed(this.#fd, this.#log, this.#logged, at);
  }

  // Starts an empty tree in a new file.
  __fresh(this: Mut<this>): void throws IoError {
    this.#root = this.#allocate();
    this.#write(this.#root, new Node(true));
  }

  // The pages the transaction changed, and the header recording its root, page count, free
  // list and earliest expiry, which the store commits; the transaction is spent by it.
  __changes(this: Mut<this>): Map<i64, u8[]> {
    let changes: Map<i64, u8[]> = new Map();
    if (this.#dirty.size === 0) return changes;
    changes.set(
      0,
      header(
        this.#root,
        this.#pages,
        this.#free,
        this.#freed,
        this.#nextExpiry,
      ),
    );
    for (const [at, page] of this.#dirty) changes.set(at, page.clone());
    return changes;
  }
}

// A read-only view of one commit, from KvStore's snapshot(), that stays as it is while the store
// goes on writing, in this process or another, until it is closed. While one is open the log is
// not written into the file, so it grows: close a snapshot when done with it.
export class KvSnapshot {
  #lock: FileLock | null = null;
  #fd: i64 = -1;
  #log: i64 = -1;
  #logged: Map<i64, i64> = new Map();
  #head: u8[] = [];

  // A snapshot of the store at path: over the writer's own index of its log when given one, else
  // over the log's committed pages as they are read now.
  static __open(
    path: string,
    logged: Ref<Map<i64, i64>> | null,
    head: Ref<u8[]>,
  ): KvSnapshot throws IoError {
    let snap = new KvSnapshot();
    // Locked first, so no checkpoint or compaction changes the files between the reads below. The
    // writer's own snapshots skip the gate: its checkpoints never wait while they are taken.
    if (logged === null) {
      using gate = lockFileSync(path, { shared: true });
      snap.#lock = lockFileSync(path + "-wal", { shared: true });
    } else {
      snap.#lock = lockFileSync(path + "-wal", { shared: true });
    }
    snap.#fd = openSync(path, constants.O_RDONLY);
    snap.#log = openSync(path + "-wal", constants.O_RDONLY);
    if (logged !== null) {
      snap.#logged = logged.clone();
      snap.#head = head.clone();
      return snap;
    }
    const [found, _end] = scan(snap.#log);
    snap.#head = committed(snap.#fd, snap.#log, found, 0);
    snap.#logged = found;
    if (new TextDecoder().decode(snap.#head.slice(0, 8)) !== MAGIC)
      throw invalid(path + " is not a key-value store");
    return snap;
  }

  get(
    this: Ref<this>,
    key: string | u8[],
  ): string | u8[] | null throws IoError {
    return this.view((tx) => tx.get(key));
  }

  has(this: Ref<this>, key: string | u8[]): boolean throws IoError {
    return this.view((tx) => tx.has(key));
  }

  range(this: Ref<this>, options: KvRange = {}): KvEntry[] throws IoError {
    return this.view((tx) => tx.range(options));
  }

  view<T = void, E = never>(
    this: Ref<this>,
    fn: (tx: Ref<KvTx>) => T throws E,
  ): T throws E | IoError {
    const tx = this.__tx();
    return fn(tx);
  }

  // A transaction reading the snapshot.
  __tx(this: Ref<this>): KvTx throws IoError {
    if (this.#fd < 0) throw invalid("the snapshot is closed");
    return new KvTx(this.#fd, this.#log, this.#logged, this.#head);
  }

  close(this: Mut<this>): void throws IoError {
    const fd = this.#fd;
    const log = this.#log;
    this.#fd = -1;
    this.#log = -1;
    try {
      if (log >= 0) closeSync(log);
      if (fd >= 0) closeSync(fd);
    } finally {
      this.#lock = null;
    }
  }

  [Symbol.dispose](this: Mut<this>): void {
    try {
      this.close();
    } catch (e) {}
  }
}

// A durable, transactional key-value store in one file, as bbolt and LMDB keep one: a B-tree of
// keys sorted by their bytes, changed in transactions that a crash either keeps whole or loses
// whole. One writer at a time, in this process or any other, and update's Mut borrow holds the
// writer to one transaction at a time; a reader sees the last commit, and a snapshot keeps seeing
// the commit it was taken at. Its calls block, as std:sqlite's synchronous ones do: async code
// runs them in spawnBlocking.
export class KvStore {
  #path: string = "";
  #fd: i64 = -1;
  #log: i64 = -1;
  #readOnly: boolean = false;
  #closed: boolean = false;
  // Held while the store is open for writing.
  #writer: FileLock | null = null;
  // The last commit's header page: its root, page count and free list.
  #head: u8[] = [];
  // Where in the log each page's latest image starts, and where the log ends.
  #logged: Map<i64, i64> = new Map();
  #logEnd: i64 = 0;
  #checkpointPages: i64 = 1000;
  // How long the log grows before a commit's checkpoint waits for snapshots to close.
  #patientAt: i64 = 0;
  // Why the store can no longer be used: a commit or checkpoint that failed partway, which
  // opening the file again finishes or drops.
  #broken: string | null = null;

  // Opens the store at path, creating it unless options.create is false or options.readOnly is
  // true, and finishes any commit or checkpoint a crash interrupted. The log is path with "-wal"
  // added. A store open for writing throws EAGAIN while another one, in this process or another,
  // has it open for writing, or with options.wait waits for that one to close.
  static open(path: string, options: KvOptions = {}): KvStore throws IoError {
    let store = new KvStore();
    store.#path = path;
    store.#checkpointPages = Math.max(1, options.checkpointPages ?? 1000);
    store.#readOnly = options.readOnly ?? false;
    const create = (options.create ?? true) && !store.#readOnly;
    // Missing is reported before any lock file is made beside it.
    if (!create) closeSync(openSync(path, constants.O_RDONLY));
    if (store.#readOnly) {
      let first = store.snapshot();
      first.close();
      return store;
    }
    store.#writer = lockWriter(path, options.wait ?? false);
    store.#load(create);
    return store;
  }

  get(
    this: Ref<this>,
    key: string | u8[],
  ): string | u8[] | null throws IoError {
    return this.view((tx) => tx.get(key));
  }

  has(this: Ref<this>, key: string | u8[]): boolean throws IoError {
    return this.view((tx) => tx.has(key));
  }

  range(this: Ref<this>, options: KvRange = {}): KvEntry[] throws IoError {
    return this.view((tx) => tx.range(options));
  }

  put(
    this: Mut<this>,
    key: string | u8[],
    value: string | u8[],
    options: KvPutOptions = {},
  ): void throws IoError {
    this.#writable();
    let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
    tx.put(key, value, options);
    const changes = tx.__changes();
    this.#commit(changes);
  }

  delete(this: Mut<this>, key: string | u8[]): boolean throws IoError {
    this.#writable();
    let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
    const had = tx.delete(key);
    const changes = tx.__changes();
    this.#commit(changes);
    return had;
  }

  // Runs fn in a transaction and commits what it changed when it returns. If it throws, nothing it
  // did is kept and the error passes on.
  update<E = never>(
    this: Mut<this>,
    fn: (tx: Mut<KvTx>) => void throws E,
  ): void throws E | IoError {
    this.#writable();
    let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
    fn(tx);
    const changes = tx.__changes();
    this.#commit(changes);
  }

  // Runs fn over the last commit, giving what it returns.
  view<T = void, E = never>(
    this: Ref<this>,
    fn: (tx: Ref<KvTx>) => T throws E,
  ): T throws E | IoError {
    this.#usable();
    // A read-only store reads a snapshot taken for the call.
    const snap = this.#readOnly ? this.snapshot() : null;
    const tx =
      snap === null
        ? new KvTx(this.#fd, this.#log, this.#logged, this.#head)
        : snap.__tx();
    return fn(tx);
  }

  // The last commit, kept readable as it is until the snapshot is closed, whatever is written
  // after it. On a read-only store this reads the log, so a snapshot read many times is cheaper
  // than as many calls on the store.
  snapshot(this: Ref<this>): KvSnapshot throws IoError {
    this.#usable();
    if (this.#readOnly) return KvSnapshot.__open(this.#path, null, this.#head);
    return KvSnapshot.__open(this.#path, this.#logged, this.#head);
  }

  // Writes the pages the log holds into the file and empties the log, giving whether it could: it
  // can't while a snapshot, in this process or another, reads them where they are, and it waits a
  // little for those to close. Commits run one when the log holds checkpointPages pages, until one
  // can, and close runs one.
  checkpoint(this: Mut<this>): boolean throws IoError {
    return this.#checkpoint(PATIENCE);
  }

  #checkpoint(this: Mut<this>, patience: i64): boolean throws IoError {
    this.#writable();
    if (this.#logEnd === 0) return true;
    const readers = lockReaders(this.#path, patience);
    if (readers === null) return false;
    try {
      for (const [at, position] of this.#logged)
        writeAll(this.#fd, readPage(this.#log, position), at * PAGE);
      fsyncSync(this.#fd);
      ftruncateSync(this.#log, 0);
    } catch (e) {
      this.#broken =
        "a checkpoint failed partway; open the store again to finish it (" +
        e.message +
        ")";
      throw e;
    }
    this.#logged = new Map();
    this.#logEnd = 0;
    this.#patientAt = this.#checkpointPages * (RECORD + PAGE);
    return true;
  }

  // Rewrites the store into as few pages as its keys need, dropping the free ones: every entry is
  // copied in key order into a new file beside it, which then replaces it. A crash before the
  // replacement leaves the store as it was. It throws EBUSY while a snapshot is open, since the log
  // must be empty for the file to be replaced under it.
  compact(this: Mut<this>): void throws IoError {
    if (!this.checkpoint()) {
      let busy = new IoError(
        "the key-value store can't be compacted while a snapshot of it is open",
      );
      busy.code = "EBUSY";
      throw busy;
    }
    const temp = this.#path + ".compact";
    for (const leftover of [temp, temp + "-wal", temp + "-lock"])
      if (existsSync(leftover)) unlinkSync(leftover);
    {
      using copy = KvStore.open(temp);
      const now = Date.now();
      let after: u8[] | null = null;
      while (true) {
        const batch = this.view((tx) => tx.__liveRange(after, BATCH, now));
        if (batch.length === 0) break;
        let last = bytesOf(batch[batch.length - 1].key);
        last.push(0);
        after = last;
        copy.update((tx) => {
          for (const e of batch)
            tx.__putAt(copyOf(e.key), copyOf(e.value), e.expiresAt);
        });
      }
      copy.close();
    }
    unlinkSync(temp + "-wal");
    unlinkSync(temp + "-lock");
    renameSync(temp, this.#path);
    // The writer lock stays held throughout, so no other writer opens the file in between.
    this.#closeFiles();
    this.#load(false);
  }

  // Checkpoints, unless a snapshot is still open, which leaves the log for the next open, and
  // releases the store to other writers.
  close(this: Mut<this>): void throws IoError {
    try {
      if (this.#fd >= 0 && this.#broken === null) this.#checkpoint(0);
    } finally {
      this.#closed = true;
      try {
        this.#closeFiles();
      } finally {
        this.#writer = null;
      }
    }
  }

  [Symbol.dispose](this: Mut<this>): void {
    try {
      this.close();
    } catch (e) {}
  }

  #closeFiles(this: Mut<this>): void throws IoError {
    const fd = this.#fd;
    const log = this.#log;
    this.#fd = -1;
    this.#log = -1;
    if (log >= 0) closeSync(log);
    if (fd >= 0) closeSync(fd);
  }

  #load(this: Mut<this>, create: boolean): void throws IoError {
    this.#broken = null;
    try {
      this.#fd = openSync(
        this.#path,
        constants.O_RDWR | (create ? constants.O_CREAT : 0),
        0o644,
      );
      this.#log = openSync(
        this.#path + "-wal",
        constants.O_RDWR | constants.O_CREAT,
        0o644,
      );
      // The log's committed transactions are kept and what follows the last commit record cut off;
      // a snapshot open in another process reads nothing past it.
      const [found, end] = scan(this.#log);
      const length = fstatSync(this.#log).size;
      if (length > end) ftruncateSync(this.#log, end);
      if (length > 0) fsyncSync(this.#log);
      this.#logged = found;
      this.#logEnd = end;
      this.#patientAt = this.#checkpointPages * (RECORD + PAGE);
      if (end === 0 && fstatSync(this.#fd).size === 0) {
        this.#head = header(0, 1, 0, 0);
        let tx = new KvTx(this.#fd, this.#log, this.#logged, this.#head);
        tx.__fresh();
        const changes = tx.__changes();
        this.#commit(changes);
        this.#checkpoint(0);
      } else {
        const head = committed(this.#fd, this.#log, this.#logged, 0);
        if (new TextDecoder().decode(head.slice(0, 8)) !== MAGIC)
          throw invalid(this.#path + " is not a key-value store");
        this.#head = head;
        this.#checkpoint(0);
      }
    } catch (e) {
      // Closed without a checkpoint: what failed may be that the file is not a store.
      this.#broken = e.message.clone();
      this.close();
      throw e;
    }
  }

  #usable(this: Ref<this>): void throws IoError {
    if (this.#closed) throw invalid("the key-value store is closed");
    const broken = this.#broken;
    if (broken !== null) throw invalid(broken);
  }

  #writable(this: Ref<this>): void throws IoError {
    this.#usable();
    if (this.#readOnly)
      throw invalid("the key-value store was opened read-only");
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
      this.#broken =
        "a commit failed while writing the log; open the store again (" +
        e.message +
        ")";
      throw e;
    }
    this.#logEnd = position + RECORD;
    for (const [at, start] of placed) this.#logged.set(at, start);
    const head = changes.get(0);
    if (head !== undefined) this.#head = head.clone();
    const due = this.#checkpointPages * (RECORD + PAGE);
    if (this.#logEnd < due) return;
    const patient = this.#logEnd >= this.#patientAt;
    if (!this.#checkpoint(patient ? PATIENCE : 0) && patient)
      this.#patientAt = this.#logEnd * 2;
  }
}

function lockWriter(path: string, wait: boolean): FileLock throws IoError {
  try {
    return lockFileSync(path + "-lock", { wait });
  } catch (e) {
    if (e.code !== "EAGAIN") throw e;
    let busy = new IoError(
      path +
        " is open for writing elsewhere; open it with readOnly to read beside that writer, or with wait to wait for it",
    );
    busy.code = "EAGAIN";
    throw busy;
  }
}

// The log locked against snapshots, for a checkpoint to change what they read, or null when the
// open ones have not closed after patience milliseconds. The gate is shut meanwhile, so no new one
// opens; a snapshot only holds the gate while it locks the log, so shutting it waits little.
function lockReaders(
  path: string,
  patience: i64,
): FileLock | null throws IoError {
  using gate = lockFileSync(path);
  for (let waited: i64 = 0; ; waited++) {
    try {
      return lockFileSync(path + "-wal", { wait: false });
    } catch (e) {
      if (e.code !== "EAGAIN") throw e;
    }
    if (waited >= patience) return null;
    unsafe {
      usleep(1000);
    }
  }
  return null;
}

// Where each page's latest committed image starts in the log, and where the last commit record
// ends. Reading stops at the first record that is short or fails its checksum, as a crash leaves
// the end of the log, and the pages after the last commit record are left out.
function scan(log: i64): [Map<i64, i64>, i64] throws IoError {
  let logged: Map<i64, i64> = new Map();
  const length = fstatSync(log).size;
  if (length === 0) return [logged, 0];
  let bytes: u8[] = new Array(length).fill(0 as u8);
  let got: i64 = 0;
  while (got < length) {
    const n = readSync(log, bytes, got, length - got, got);
    if (n === 0) break;
    got = got + n;
  }
  let pending: i64[] = [];
  let end: i64 = 0;
  let at: i64 = 0;
  while (at + RECORD <= got) {
    const kind = bytes[at as usize];
    const size = kind === LOGGED_PAGE ? RECORD + PAGE : RECORD;
    if ((kind !== LOGGED_PAGE && kind !== LOGGED_COMMIT) || at + size > got)
      break;
    const record = bytes.slice(at, at + size);
    if (checksum(record) !== getInt(record, 4, 4)) break;
    at = at + size;
    if (kind === LOGGED_PAGE) {
      pending.push(at - size);
      continue;
    }
    if (getInt(record, 8, 8) !== (pending.length as i64)) break;
    for (const p of pending) logged.set(getInt(bytes, p + 8, 8), p + RECORD);
    pending = [];
    end = at;
  }
  return [logged, end];
}

// Page at as the last commit left it: its latest image in the log, else the file's.
function committed(
  fd: i64,
  log: i64,
  logged: Ref<Map<i64, i64>>,
  at: i64,
): u8[] throws IoError {
  const position = logged.get(at);
  if (position !== undefined) return readPage(log, position);
  return readPage(fd, at * PAGE);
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

function writeAll(
  fd: i64,
  bytes: Ref<u8[]>,
  position: i64,
): void throws IoError {
  let done: i64 = 0;
  const length = bytes.length as i64;
  while (done < length)
    done = done + writeSync(fd, bytes, done, length - done, position + done);
}

// The CRC-32 of a log record with its checksum field read as zero.
function checksum(record: Ref<u8[]>): i64 {
  let copy = record.clone();
  putInt(copy, 4, 0, 4);
  return crc32(copy);
}

function header(
  root: i64,
  pages: i64,
  free: i64,
  freed: i64,
  nextExpiry: i64 = 0,
): u8[] {
  let page: u8[] = new Array(PAGE).fill(0 as u8);
  put(page, 0, new TextEncoder().encode(MAGIC));
  putInt(page, 8, root, 8);
  putInt(page, 16, pages, 8);
  putInt(page, 24, free, 8);
  putInt(page, 32, freed, 8);
  putInt(page, 40, nextExpiry, 8);
  return page;
}

function isExpired(cell: Ref<LeafCell>, now: i64): boolean {
  return cell.expiresAt !== 0 && cell.expiresAt <= now;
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
    if (a[i as usize] !== b[i as usize])
      return (a[i as usize] as i64) - (b[i as usize] as i64);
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
  const head: i64 = (cell.flags & HAS_EXPIRY) !== 0 ? 15 : 7;
  return head + (cell.key.length as i64) + (cell.body.length as i64);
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
    total =
      total +
      (node.leaf
        ? cellSize(node.cells[i as usize])
        : 10 + (node.keys[i as usize].length as i64));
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
      at = at + 7;
      if ((cell.flags & HAS_EXPIRY) !== 0) {
        putInt(page, at, cell.expiresAt, 8);
        at = at + 8;
      }
      at = put(page, at, cell.key);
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
      let expiresAt: i64 = 0;
      if ((flags & HAS_EXPIRY) !== 0) {
        expiresAt = getInt(page, at, 8);
        at = at + 8;
      }
      const key = page.slice(at, at + keyLength);
      const body = page.slice(at + keyLength, at + keyLength + bodyLength);
      node.cells.push(new LeafCell(key, flags, body, expiresAt));
      at = at + keyLength + bodyLength;
    }
    return node;
  }
  assert(
    page[0] === BRANCH,
    "the key-value store's file is corrupt: a tree page of kind " +
      String(page[0]),
  );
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
  for (let i: i64 = 0; i < (bytes.length as i64); i++)
    page[(at + i) as usize] = bytes[i as usize];
  return at + (bytes.length as i64);
}

function putInt(bytes: Mut<u8[]>, at: i64, value: i64, width: i64): void {
  for (let i: i64 = 0; i < width; i++)
    bytes[(at + i) as usize] = ((value >> (8 * i)) & 0xff) as u8;
}

function getInt(bytes: Ref<u8[]>, at: i64, width: i64): i64 {
  let value: i64 = 0;
  for (let i: i64 = 0; i < width; i++)
    value = value | ((bytes[(at + i) as usize] as i64) << (8 * i));
  return value;
}
