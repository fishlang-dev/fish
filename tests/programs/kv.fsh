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
