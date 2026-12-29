// std:kv: a durable key-value store in one file, its changes kept whole across a crash.
// case: kv_basic
// Strings and byte arrays as keys and values, each read back as it was given, kept after closing.
// expect: green yellow true
// expect: true true false false
// expect: green true
// expect: 3 3
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  {
    using store = KvStore.open(path);
    store.put("apple", "red");
    store.put("banana", "yellow");
    store.put([0 as u8, 255 as u8], [1 as u8, 2 as u8, 3 as u8]);
    store.put("apple", "green");
    console.log(store.get("apple"), store.get("banana"), store.get("cherry") === null);
    console.log(store.has("banana"), store.delete("banana"), store.delete("banana"), store.has("banana"));
  }
  using store = KvStore.open(path);
  console.log(store.get("apple"), store.get("banana") === null);
  const bytes = store.get([0 as u8, 255 as u8]);
  if (bytes !== null && typeof bytes !== "string") console.log(bytes.length, bytes[2]);
  rmSync(dir, { recursive: true });
}
// case: kv_range
// Keys come back sorted by their bytes, bounded by start and end, a prefix, reversed and limited.
// expect: team:1 team:2 user:1 user:2 user:3 user:4 user:5 zeta
// expect: user:1 user:2 user:3 user:4 user:5
// expect: user:5 user:4
// expect: team:2 user:1 user:2
// expect: zeta
// expect: 1
import { KvStore, type KvEntry } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function keys(entries: Ref<KvEntry[]>): string {
  let out: string[] = [];
  for (const e of entries) out.push(typeof e.key === "string" ? e.key.clone() : "?");
  return out.join(" ");
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  using store = KvStore.open(join(dir, "store"));
  for (const k of ["user:3", "zeta", "team:2", "user:1", "user:5", "team:1", "user:4", "user:2"]) store.put(k, k + "!");
  console.log(keys(store.range()));
  console.log(keys(store.range({ prefix: "user:" })));
  console.log(keys(store.range({ prefix: "user:", reverse: true, limit: 2 })));
  console.log(keys(store.range({ start: "team:2", end: "user:3" })));
  console.log(keys(store.range({ start: "user:9" })));
  console.log(store.range({ prefix: "z" }).length);
  rmSync(dir, { recursive: true });
}
// case: kv_update
// update commits what its function changed when it returns, and keeps none of it when it throws;
// view reads the last commit.
// expect: 1
// expect: true 2
// expect: rolled back: no
// expect: 2 true
// expect: 1
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

class Refused {
  constructor(public reason: string) {}
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  using store = KvStore.open(join(dir, "store"));
  store.update((tx) => {
    tx.put("a", "1");
    tx.put("b", "2");
    console.log(tx.get("a"));
    tx.delete("a");
  });
  console.log(store.get("a") === null, store.get("b"));
  try {
    store.update((tx) => {
      tx.put("b", "changed");
      tx.put("c", "3");
      throw new Refused("no");
    });
  } catch (e) {
    if (e instanceof Refused) console.log("rolled back:", e.reason);
  }
  console.log(store.get("b"), store.get("c") === null);
  console.log(store.view((tx) => tx.range({ prefix: "b" }).length));
  rmSync(dir, { recursive: true });
}
// case: kv_many
// Thousands of keys split the tree over many pages, and a value larger than a page spans several.
// expect: 5000 value-1234
// expect: 100000 3
// expect: 2501 true true
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function key(i: i64): string {
  return "key" + String(i).padStart(6, "0");
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  {
    using store = KvStore.open(path);
    store.update((tx) => {
      for (let i = 0; i < 5000; i++) tx.put(key(i * 7 % 5000), "value-" + String(i * 7 % 5000));
    });
    let big: u8[] = [];
    for (let i = 0; i < 100000; i++) big.push((i % 13) as u8);
    store.put("big", big);
  }
  using store = KvStore.open(path);
  console.log(store.range({ prefix: "key" }).length, store.get(key(1234)));
  const big = store.get("big");
  if (big !== null && typeof big !== "string") console.log(big.length, big[99999]);
  store.update((tx) => {
    for (let i = 0; i < 5000; i += 2) tx.delete(key(i));
  });
  console.log(store.range().length, store.get(key(2)) === null, store.get(key(3)) !== null);
  rmSync(dir, { recursive: true });
}
// case: kv_crash
// A writer killed with SIGKILL at any moment leaves a store whose keys all hold one transaction's
// value: a commit is kept whole or lost whole.
// expect: consistent 6 of 6
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";

function text(v: Ref<string | u8[] | null>): string {
  return v === null ? "" : typeof v === "string" ? v.clone() : "bytes";
}

function writer(path: string): void throws IoError {
  using store = KvStore.open(path);
  for (let n = 1; ; n++) {
    store.update((tx) => {
      const v = String(n).padStart(8, "0");
      for (const k of ["a", "b", "c", "d"]) tx.put(k, v.repeat(200));
      for (let i = 0; i < 20; i++) tx.put("f" + String((n * 31 + i) % 5000).padStart(5, "0"), v);
    });
  }
}

function main(): void throws IoError {
  if (process.argv.length > 2) {
    writer(process.argv[2]);
    return;
  }
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  let consistent = 0;
  for (let run = 0; run < 6; run++) {
    const delay = "0." + String(20 + run * 7);
    spawnSync("sh", ["-c", "\"$0\" \"$1\" & sleep " + delay + "; kill -9 $!; wait $! 2>/dev/null", process.execPath, path]);
    using store = KvStore.open(path);
    const a = text(store.get("a"));
    let same = a.length === 1600;
    for (const k of ["b", "c", "d"]) if (text(store.get(k)) !== a) same = false;
    if (same) consistent++;
  }
  console.log("consistent", consistent, "of 6");
  rmSync(dir, { recursive: true });
}
// case: kv_torn_log
// A log with no valid commit record, as a crash mid-append leaves it, is dropped when the store opens.
// expect: kept 0
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  {
    using store = KvStore.open(path);
    store.put("a", "kept");
  }
  let torn: u8[] = [];
  for (let i = 0; i < 5000; i++) torn.push((i % 7 === 0 ? 1 : i % 251) as u8);
  writeFileSync(path + "-wal", torn);
  using store = KvStore.open(path);
  console.log(store.get("a"), statSync(path + "-wal").size);
  rmSync(dir, { recursive: true });
}
// case: kv_errors
// A missing store with create false, a file that isn't a store, and a key too long are refused.
// expect: ENOENT
// expect: EINVAL true
// expect: a key is at most 1024 bytes, not 2000
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  try {
    KvStore.open(join(dir, "missing"), { create: false });
  } catch (e) {
    console.log(e.code);
  }
  writeFileSync(join(dir, "notes.txt"), "hello");
  try {
    KvStore.open(join(dir, "notes.txt"));
  } catch (e) {
    console.log(e.code, e.message.endsWith("notes.txt is not a key-value store"));
  }
  using store = KvStore.open(join(dir, "store"));
  try {
    store.put("k".repeat(2000), "v");
  } catch (e) {
    console.log(e.message);
  }
  rmSync(dir, { recursive: true });
}
// case: kv_reuse
// Pages an overwritten or deleted value held are freed and reused, so rewriting the same values
// again and again leaves the file the size it was.
// expect: true
// expect: 100000 20
// expect: 200 vvvv
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function big(n: i64): u8[] {
  let v: u8[] = [];
  for (let i = 0; i < 100000; i++) v.push(((i + n) % 251) as u8);
  return v;
}

function key(i: i64): string {
  return "key" + String(i).padStart(4, "0");
}

function rewrite(path: string, round: i64): void throws IoError {
  using store = KvStore.open(path);
  store.put("big", big(round));
  store.update((tx) => {
    for (let i = 0; i < 200; i++) tx.delete(key(i));
  });
  store.update((tx) => {
    for (let i = 0; i < 200; i++) tx.put(key(i), (round % 2 === 0 ? "v" : "w").repeat(1500));
  });
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  rewrite(path, 0);
  rewrite(path, 1);
  const first = statSync(path).size;
  for (let round = 2; round < 21; round++) rewrite(path, round);
  console.log(statSync(path).size === first);
  using store = KvStore.open(path);
  const b = store.get("big");
  if (b !== null && typeof b !== "string") console.log(b.length, b[0]);
  const last = store.get(key(199));
  console.log(store.range().length - 1, typeof last === "string" ? last.slice(0, 4) : "?");
  rmSync(dir, { recursive: true });
}
// case: kv_checkpoint
// A commit goes to the log alone and is read back from it; a checkpoint writes the log into the
// file and empties it, on its own once the log holds checkpointPages pages, and when closing.
// expect: true true one
// expect: 0 one
// expect: true
// expect: 0 30
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  {
    using store = KvStore.open(path);
    const size = statSync(path).size;
    store.put("k", "one");
    console.log(statSync(path).size === size, statSync(path + "-wal").size > 0, store.get("k"));
    store.checkpoint();
    console.log(statSync(path + "-wal").size, store.get("k"));
  }
  using store = KvStore.open(path, { checkpointPages: 8 });
  let bounded = true;
  for (let i = 0; i < 30; i++) {
    store.put("n" + String(i), String(i));
    if (statSync(path + "-wal").size > 12 * (4096 + 16)) bounded = false;
  }
  console.log(bounded);
  store.close();
  console.log(statSync(path + "-wal").size, KvStore.open(path).range({ prefix: "n" }).length);
  rmSync(dir, { recursive: true });
}
// case: kv_checkpoint_interrupted
// A checkpoint stopped partway leaves the file holding some pages of the log and not others, one
// of them torn; opening the store writes the log's commits into it again.
// expect: torn true
// expect: new x 302 0
import { KvStore } from "std:kv";
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  let before: u8[] = [];
  let log: u8[] = [];
  {
    using store = KvStore.open(path);
    store.put("a", "old");
    store.checkpoint();
    before = readFileSync(path);
    store.update((tx) => {
      for (let i = 0; i < 300; i++) tx.put("key" + String(i).padStart(4, "0"), "new".repeat(100));
      tx.put("a", "new");
    });
    store.put("b", "x");
    log = readFileSync(path + "-wal");
  }
  const after = readFileSync(path);
  const half = (after.length as i64) / 2 + 100;
  let torn = after.slice(0, half);
  if ((before.length as i64) > half) torn = torn.concat(before.slice(half));
  console.log("torn", torn.length !== after.length || torn.some((b, i) => b !== after[i as usize]));
  writeFileSync(path, torn);
  writeFileSync(path + "-wal", log);
  using store = KvStore.open(path);
  console.log(store.get("a"), store.get("b"), store.range().length, statSync(path + "-wal").size);
  rmSync(dir, { recursive: true });
}
// case: kv_crash_reuse
// A writer killed with SIGKILL while it frees and reuses pages, and while frequent checkpoints run,
// leaves a store whose keys all hold one transaction's value, in a file that did not keep growing.
// expect: consistent 6 of 6
// expect: bounded true
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";

function text(v: Ref<string | u8[] | null>): string {
  return v === null ? "" : typeof v === "string" ? v.clone() : "bytes";
}

function writer(path: string): void throws IoError {
  using store = KvStore.open(path, { checkpointPages: 16 });
  for (let n = 1; ; n++) {
    store.update((tx) => {
      const v = String(n).padStart(8, "0");
      for (const k of ["a", "b", "c", "d"]) {
        if (n % 3 === 0) tx.delete(k);
        tx.put(k, v.repeat(300));
      }
      for (let i = 0; i < 20; i++) {
        const f = "f" + String((n * 31 + i) % 500).padStart(5, "0");
        if (n % 2 === 0) tx.delete(f);
        else tx.put(f, v.repeat((i * 10) as usize));
      }
    });
  }
}

function main(): void throws IoError {
  if (process.argv.length > 2) {
    writer(process.argv[2]);
    return;
  }
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  let consistent = 0;
  for (let run = 0; run < 6; run++) {
    const delay = "0." + String(20 + run * 7);
    spawnSync("sh", ["-c", "\"$0\" \"$1\" & sleep " + delay + "; kill -9 $!; wait $! 2>/dev/null", process.execPath, path]);
    using store = KvStore.open(path);
    const a = text(store.get("a"));
    // On a busy machine the first writer can be killed before its first transaction.
    let same = a.length === 2400 || (run === 0 && a === "");
    for (const k of ["b", "c", "d"]) if (text(store.get(k)) !== a) same = false;
    if (same) consistent++;
  }
  console.log("consistent", consistent, "of 6");
  console.log("bounded", statSync(path).size < 400 * 4096);
  rmSync(dir, { recursive: true });
}
// case: kv_compact
// compact rewrites the store into as few pages as its keys need, keeping every entry, and leaves
// nothing beside it.
// expect: true
// expect: 100 value-30 true
// expect: false 100
import { KvStore } from "std:kv";
import { existsSync, mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function key(i: i64): string {
  return "key" + String(i).padStart(5, "0");
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  {
    using store = KvStore.open(path);
    store.update((tx) => {
      for (let i = 0; i < 3000; i++) tx.put(key(i), "value-" + String(i).repeat(i % 50 === 0 ? 400 : 1));
    });
    store.update((tx) => {
      for (let i = 0; i < 3000; i++) if (i % 30 !== 0) tx.delete(key(i));
    });
    store.checkpoint();
    const before = statSync(path).size;
    store.compact();
    console.log(statSync(path).size * 4 < before);
    const v = store.get(key(1500));
    console.log(store.range().length, store.get(key(30)), typeof v === "string" && v.length === 1606);
  }
  using store = KvStore.open(path);
  console.log(existsSync(path + ".compact"), store.range({ prefix: "key" }).length);
  rmSync(dir, { recursive: true });
}
// case: kv_snapshot
// timeout: 60
// A snapshot keeps reading the commit it was taken at while the writer goes on, freeing and
// reusing pages; checkpoints wait for it to close, and compaction is refused while it is open.
// expect: 1 1 2
// expect: 51 false
// expect: false true EBUSY
// expect: 1 1 2
// expect: true 0 51
// expect: the snapshot is closed
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  using store = KvStore.open(path, { checkpointPages: 4 });
  store.put("a", "1");
  store.put("b", "1");
  let snap = store.snapshot();
  console.log(snap.get("a"), snap.get("b"), snap.range().length);
  for (let i = 0; i < 50; i++) {
    store.update((tx) => {
      tx.put("a", String(i).repeat(2000));
      tx.delete("b");
      tx.put("x" + String(i), "y".repeat(1500));
    });
  }
  console.log(store.range().length, store.has("b"));
  let refused = "";
  try {
    store.compact();
  } catch (e) {
    refused = e.code;
  }
  console.log(store.checkpoint(), statSync(path + "-wal").size > 0, refused);
  console.log(snap.get("a"), snap.view((tx) => tx.get("b")), snap.range().length);
  snap.close();
  console.log(store.checkpoint(), statSync(path + "-wal").size, store.range().length);
  try {
    snap.get("a");
  } catch (e) {
    console.log(e.message);
  }
  rmSync(dir, { recursive: true });
}
// case: kv_read_only
// One process writes a store at a time: a second writer is refused, in this process and in
// another, until the first closes. A read-only store reads beside the writer, each read seeing
// the last commit, and refuses writes.
// expect: EAGAIN true
// expect: child EAGAIN
// expect: one 1
// expect: two 2
// expect: the key-value store was opened read-only
// expect: ENOENT
// expect: reopened two
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";

function main(): void throws IoError {
  if (process.argv.length > 2) {
    try {
      KvStore.open(process.argv[2]);
      console.log("child opened");
    } catch (e) {
      console.log("child", e.code);
    }
    return;
  }
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  {
    using store = KvStore.open(path);
    store.put("k", "one");
    try {
      KvStore.open(path);
    } catch (e) {
      console.log(e.code, e.message.includes("is open for writing elsewhere"));
    }
    process.stdout.write(new TextDecoder().decode(spawnSync(process.execPath, [path]).stdout));
    using reader = KvStore.open(path, { readOnly: true });
    console.log(reader.get("k"), reader.range().length);
    store.put("k", "two");
    store.put("n", "2");
    console.log(reader.get("k"), reader.get("n"));
    try {
      reader.put("k", "three");
    } catch (e) {
      console.log(e.message);
    }
    try {
      KvStore.open(join(dir, "missing"), { readOnly: true });
    } catch (e) {
      console.log(e.code);
    }
  }
  using store = KvStore.open(path);
  console.log("reopened", store.get("k"));
  rmSync(dir, { recursive: true });
}
// case: kv_readers_beside_writer
// Readers in another process take snapshots while a writer commits, frees and reuses pages with
// a checkpoint due at almost every commit, then is killed: every snapshot holds one transaction's
// value, and the store opens whole afterwards.
// expect: reader consistent true advanced true
// expect: after consistent true
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";

function text(v: Ref<string | u8[] | null>): string {
  return v === null ? "" : typeof v === "string" ? v.clone() : "bytes";
}

function writer(path: string): void throws IoError {
  using store = KvStore.open(path, { checkpointPages: 4, wait: true });
  for (let n = 1; ; n++) {
    store.update((tx) => {
      const v = String(n).padStart(8, "0");
      for (const k of ["a", "b", "c", "d"]) {
        if (n % 3 === 0) tx.delete(k);
        tx.put(k, v.repeat(300));
      }
      for (let i = 0; i < 10; i++) tx.put("f" + String((n * 7 + i) % 300), v.repeat((i * 20) as usize));
    });
  }
}

function reader(path: string): void throws IoError {
  using store = KvStore.open(path, { readOnly: true });
  let consistent = true;
  let seen = new Set<string>();
  for (let i = 0; i < 20000 && (i < 200 || seen.size < 3); i++) {
    using snap = store.snapshot();
    const a = text(snap.get("a"));
    for (const k of ["b", "c", "d"]) if (text(snap.get(k)) !== a) consistent = false;
    if (text(snap.get("a")) !== a) consistent = false;
    seen.add(a);
  }
  console.log("reader consistent", consistent, "advanced", seen.size >= 3);
}

function main(): void throws IoError {
  if (process.argv.length > 3) {
    if (process.argv[2] === "write") writer(process.argv[3]);
    else reader(process.argv[3]);
    return;
  }
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));
  const path = join(dir, "store");
  {
    using store = KvStore.open(path);
    store.update((tx) => {
      for (const k of ["a", "b", "c", "d"]) tx.put(k, "start");
    });
  }
  const script = "\"$0\" write \"$1\" & w=$!; \"$0\" read \"$1\"; kill -9 $w; wait $w 2>/dev/null";
  process.stdout.write(new TextDecoder().decode(spawnSync("sh", ["-c", script, process.execPath, path]).stdout));
  using store = KvStore.open(path);
  const a = text(store.get("a"));
  let same = a.length === 2400;
  for (const k of ["b", "c", "d"]) if (text(store.get(k)) !== a) same = false;
  console.log("after consistent", same);
  rmSync(dir, { recursive: true });
}
// case: kv_crash_checks
// A logged page with a zeroed sector before a good commit record is rejected by its checksum,
// a commit record with the wrong page count is rejected even with a valid checksum, and a store
// whose commit failed refuses further operations until reopened.
// expect: torn kept
// expect: count kept
// expect: failed true
// expect: broken true
import { KvStore } from "std:kv";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { crc32 } from "std:zlib";

function putLE(buf: Mut<u8[]>, at: i64, value: i64, width: i64): void {
  for (let i: i64 = 0; i < width; i++) buf[(at + i) as usize] = ((value >> (i * 8)) & 0xff) as u8;
}

function childFailCommit(path: string): void throws IoError {
  using store = KvStore.open(path, { checkpointPages: 100 });
  let failed = false;
  try {
    store.put("big", "x".repeat(40000));
  } catch (_e) {
    failed = true;
  }
  console.log("failed", failed);
  let broken = false;
  try {
    store.get("a");
  } catch (e) {
    broken = e.message.includes("a commit failed while writing the log");
  }
  console.log("broken", broken);
}

function main(): void throws IoError {
  if (process.argv.length > 2) {
    childFailCommit(process.argv[2]);
    return;
  }
  const dir = mkdtempSync(join(tmpdir(), "fish-kv-"));

  // 1. Torn sector in a logged page before a valid commit record.
  const tornPath = join(dir, "torn");
  {
    using store = KvStore.open(tornPath);
    store.put("a", "kept");
  }
  const tornBase = readFileSync(tornPath);
  let walBytes: u8[] = [];
  {
    using store = KvStore.open(tornPath, { checkpointPages: 100 });
    store.put("a", "lost");
    walBytes = readFileSync(tornPath + "-wal");
  }
  // Zero one 512-byte sector inside the first logged page (past its 16-byte header).
  let corrupted = walBytes.clone();
  for (let i: usize = 16; i < 528; i++) corrupted[i] = 0 as u8;
  writeFileSync(tornPath, tornBase);
  writeFileSync(tornPath + "-wal", corrupted);
  {
    using store = KvStore.open(tornPath);
    console.log("torn", store.get("a"));
  }

  // 2. Valid checksum on a commit record whose page count does not match pending pages.
  const countPath = join(dir, "count");
  {
    using store = KvStore.open(countPath);
    store.put("a", "kept");
  }
  const countBase = readFileSync(countPath);
  let countWal: u8[] = [];
  {
    using store = KvStore.open(countPath, { checkpointPages: 100 });
    store.put("a", "lost");
    countWal = readFileSync(countPath + "-wal");
  }
  // Rewrite the final 16-byte commit record with an inflated page count and valid CRC-32.
  const commitAt = (countWal.length as i64) - 16;
  let commit = countWal.slice(commitAt, commitAt + 16);
  putLE(commit, 8, 99, 8);
  putLE(commit, 4, 0, 4);
  const sum = crc32(commit.clone());
  putLE(commit, 4, sum, 4);
  for (let i: i64 = 0; i < 16; i++) countWal[(commitAt + i) as usize] = commit[i as usize];
  writeFileSync(countPath, countBase);
  writeFileSync(countPath + "-wal", countWal);
  {
    using store = KvStore.open(countPath);
    console.log("count", store.get("a"));
  }

  // 3. Refusal after a failed commit (RLIMIT_FSIZE causes EFBIG on WAL write).
  const failPath = join(dir, "fail");
  {
    using store = KvStore.open(failPath);
    store.put("a", "kept");
  }
  const res = spawnSync("sh", ["-c", 'trap "" XFSZ; ulimit -f 16; "$0" "$1"', process.execPath, failPath]);
  process.stdout.write(new TextDecoder().decode(res.stdout));

  rmSync(dir, { recursive: true });
}
